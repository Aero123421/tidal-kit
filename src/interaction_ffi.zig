//! Pointer-free control state shared by native hosts and WebAssembly.
const std = @import("std");
const core = @import("core.zig");
const draw = @import("abi_draw.zig");
const event = @import("abi_input.zig").eventWithPixels;
const Context = @import("ffi.zig").Context;
const Slider = @import("slider.zig");
const PaneMap = @import("pane_map.zig");
const failed = std.math.maxInt(u32);
const Pair = ?*align(1) [2]f64;

const Pane = extern struct {
    area: draw.Rect,
    width: u32,
    height: u32,

    fn decode(raw: ?*const Pane) ?PaneMap {
        const p = raw orelse return null;
        return PaneMap.init(p.area.area(), .{ .w = p.width, .h = p.height }) catch null;
    }
};

fn validPoint(x: f64, y: f64) bool {
    return @abs(x) <= 0x1p40 and @abs(y) <= 0x1p40;
}

export fn tidal_pane_project(raw: ?*const Pane, x: f64, y: f64, out: Pair) u32 {
    const map = Pane.decode(raw) orelse return 0;
    if (!validPoint(x, y)) return 0;
    const p = map.project(.{ .x = x, .y = y });
    (out orelse return 0).* = .{ p.x, p.y };
    return 1;
}

export fn tidal_pane_unproject(raw: ?*const Pane, x: f64, y: f64, mode: u32, out: Pair) u32 {
    const map = Pane.decode(raw) orelse return 0;
    if (!validPoint(x, y) or mode > 2) return 0;
    const p = map.unproject(.{ .x = x, .y = y }, @enumFromInt(mode)) orelse return 0;
    (out orelse return 0).* = .{ p.x, p.y };
    return 1;
}

export fn tidal_pane_pointer(raw: ?*const Pane, words: ?*const [6]u32, pixel: ?*const [4]u32, mode: u32, out: Pair) u32 {
    const ev = event(words, pixel) orelse return 0;
    if (ev != .mouse) return 0;
    const p = ev.mouse.position();
    return tidal_pane_unproject(raw, p.x, p.y, mode, out);
}

fn validRect(r: draw.Rect) bool {
    const bound = core.Grid.max_axis;
    return r.x <= bound and r.y <= bound and r.w <= bound - r.x and r.h <= bound - r.y and r.w * r.h <= core.Grid.max_cells;
}

const State = extern struct {
    area: draw.Rect,
    maximum: u32,
    value: u32,
    page: u32,
    axis: u32,
    dragging: u32,
    saved: u32 = 0,
    origin: u32 = 0,
    pixel_scale: u32 = 0,

    fn decode(self: State) ?Slider {
        if (!validRect(self.area) or self.axis > 1 or self.dragging > 1 or self.page == 0) return null;
        var s = Slider.init(self.maximum, self.value, self.page) catch return null;
        s.area = self.area.area();
        s.axis = @enumFromInt(self.axis);
        if (self.dragging == 1) {
            if (s.area.w == 0 or s.area.h == 0 or self.pixel_scale > 65535 or self.saved > self.maximum) return null;
            const length = if (s.axis == .horizontal) self.area.w else self.area.h;
            const units = length * @max(1, self.pixel_scale);
            if (units < 2 or self.origin >= units) return null;
            s.drag = .{ .saved = self.saved, .origin = self.origin, .pixel_scale = @intCast(self.pixel_scale) };
        } else if (self.saved != 0 or self.origin != 0 or self.pixel_scale != 0) return null;
        return s;
    }

    fn encode(s: Slider) State {
        var result = State{
            .area = draw.Rect.fromRect(s.area),
            .maximum = s.maximum,
            .value = s.value,
            .page = s.page,
            .axis = @intFromEnum(s.axis),
            .dragging = @intFromBool(s.dragging()),
        };
        if (s.drag) |d| {
            result.saved = d.saved;
            result.origin = d.origin;
            result.pixel_scale = d.pixel_scale;
        }
        return result;
    }
};

export fn tidal_slider_init(state: ?*State, maximum: u32, value: u32, page: u32) u32 {
    const s = Slider.init(maximum, value, page) catch return 0;
    (state orelse return 0).* = State.encode(s);
    return 1;
}

export fn tidal_slider_set(state: ?*State, value: u32) u32 {
    const target = state orelse return 0;
    var s = target.decode() orelse return 0;
    s.set(value) catch return 0;
    target.* = State.encode(s);
    return 1;
}

export fn tidal_slider_sync(state: ?*State, raw: ?*const draw.Rect, axis: u32) u32 {
    const target = state orelse return failed;
    const area = raw orelse return failed;
    if (axis > 1 or !validRect(area.*)) return failed;
    var s = target.decode() orelse return failed;
    const r = s.sync(area.area(), @enumFromInt(axis));
    target.* = State.encode(s);
    return @intFromEnum(r);
}

export fn tidal_slider_cancel(state: ?*State) u32 {
    const target = state orelse return failed;
    var s = target.decode() orelse return failed;
    const r = s.cancel();
    target.* = State.encode(s);
    return @intFromEnum(r);
}

export fn tidal_slider_event(state: ?*State, words: ?*const [6]u32, pixel: ?*const [4]u32) u32 {
    const target = state orelse return failed;
    const ev = event(words, pixel) orelse return failed;
    var s = target.decode() orelse return failed;
    const r = s.handle(ev);
    target.* = State.encode(s);
    return @intFromEnum(r);
}

export fn tidal_slider_draw(state: ?*State, ctx: ?*Context, raw: ?*const draw.Rect, axis: u32, focused: u32, theme: ?*const draw.Theme) u32 {
    const target = state orelse return failed;
    const c = draw.canvas(ctx, raw) orelse return failed;
    if (axis > 1 or focused > 1) return failed;
    var s = target.decode() orelse return failed;
    const r = s.draw(c, @enumFromInt(axis), focused == 1, draw.theme(theme));
    target.* = State.encode(s);
    return @intFromEnum(r);
}

fn eventWords(raw: [6]u32) [6]u32 {
    var result: [6]u32 = undefined;
    for (raw, 0..) |word, i| result[i] = std.mem.nativeToLittle(u32, word);
    return result;
}

test "shared geometry distinguishes misses and invalid records without touching output" {
    const t = std.testing;
    const map = Pane{ .area = .{ .x = 5, .y = 1, .w = 12, .h = 6 }, .width = 120, .height = 126 };
    var out = [_]f64{ 42, 84 };
    const event_words = eventWords(.{ 2, 0, 0, 0, 7, 1 });
    try t.expectEqual(0, tidal_pane_pointer(&map, &event_words, &.{ 69, 24, 10, 21 }, 1, &out));
    try t.expectEqual(0, tidal_pane_pointer(&map, &event_words, &.{ 75, 24, 0, 21 }, 1, &out));
    try t.expectEqual(0, tidal_pane_unproject(&map, 0, 1, 1, &out));
    try t.expectEqual(0, tidal_pane_unproject(&map, 5, 7, 1, &out));
    try t.expectEqual(0, tidal_pane_unproject(&map, 5, 7, 9, &out));
    try t.expectEqual(0, tidal_pane_project(&map, std.math.inf(f64), 7, &out));
    try t.expectEqual([_]f64{ 42, 84 }, out);
    try t.expectEqual(1, tidal_pane_pointer(&map, &event_words, &.{ 75, 24, 10, 21 }, 1, &out));
    try t.expectApproxEqAbs(25.5, out[0], 1e-10);
    try t.expectApproxEqAbs(3.5, out[1], 1e-10);
    try t.expectEqual(1, tidal_pane_project(&map, out[0], out[1], &out));
    try t.expectApproxEqAbs(7.55, out[0], 1e-10);
    try t.expectApproxEqAbs(24.5 / 21.0, out[1], 1e-10);
}

test "slider ABI rejects corrupt or inconsistent state, including mid-drag" {
    const t = std.testing;
    const area = draw.Rect{ .x = 0, .y = 0, .w = 11, .h = 1 };
    var s: State = undefined;
    try t.expectEqual(1, tidal_slider_init(&s, Slider.limit, 23, 1));
    try t.expectEqual(0, tidal_slider_sync(&s, &area, 0));
    const initial = s;
    try t.expectEqual(0, tidal_slider_set(&s, Slider.limit + 1));
    try t.expectEqual(failed, tidal_slider_sync(&s, &area, 2));
    try t.expectEqual(failed, tidal_slider_event(&s, null, null));
    try t.expectEqualDeep(initial, s);
    try t.expectEqual(1, tidal_slider_event(&s, &eventWords(.{ 2, 0, 0, 0, 10, 0 }), null));
    try t.expectEqual(Slider.limit, s.value);
    const dragging = s;
    try t.expectEqual(failed, tidal_slider_event(&s, &eventWords(.{ 2, 0, 2, 0, 4, 0 }), &.{ 8, 12, 8, 16 }));
    try t.expectEqualDeep(dragging, s);
    try t.expectEqual(3, tidal_slider_cancel(&s));
    try t.expectEqualDeep(initial, s);
    inline for (.{ "axis", "maximum", "page", "pixel_scale", "origin", "saved", "dragging" }) |name| {
        var invalid = dragging;
        @field(invalid, name) = failed;
        const unchanged = invalid;
        try t.expectEqual(failed, tidal_slider_cancel(&invalid));
        try t.expectEqualDeep(unchanged, invalid);
    }
}

const Gesture = @import("gesture.zig");

const GestureState = extern struct {
    area: draw.Rect,
    repeat_ms: u32,
    slop_px: u32,
    held: u32,
    dragging: u32,
    clicks: u32,
    // Eleven reserved words. Keep four-byte alignment even on 64-bit hosts.
    x: u32 = 0,
    y: u32 = 0,
    mods: u32 = 0,
    pixel: [4]u32 = @splat(0),
    released_lo: u32 = 0,
    released_hi: u32 = 0,
    padding: [2]u32 = @splat(0),

    fn decode(s: GestureState) ?Gesture {
        if (!validRect(s.area) or s.slop_px > 65535 or s.held > 1 or s.dragging > 1 or
            s.clicks > 3 or s.padding[0] != 0 or s.padding[1] != 0) return null;
        var g = Gesture{
            .area = s.area.area(),
            .repeat_ms = s.repeat_ms,
            .slop_px = @intCast(s.slop_px),
            .held = s.held == 1,
            .dragging = s.dragging == 1,
            .clicks = s.clicks,
            .released_ms = (@as(u64, s.released_hi) << 32) | s.released_lo,
        };
        const cell_only = std.mem.allEqual(u32, &s.pixel, 0);
        if (g.dragging != (g.held and g.clicks == 0)) return null;
        if (!g.held and g.clicks == 0) {
            if (!cell_only or s.x != 0 or s.y != 0 or s.mods != 0 or g.released_ms != 0) return null;
            return g;
        }
        if (g.held and g.released_ms != 0) return null;
        if (s.x < s.area.x or s.x - s.area.x >= s.area.w or s.y < s.area.y or s.y - s.area.y >= s.area.h) return null;
        const press = eventWords(.{ 2, 0, 0, s.mods, s.x, s.y });
        g.origin = (event(&press, if (cell_only) null else &s.pixel) orelse return null).mouse;
        return g;
    }

    fn encode(g: Gesture) GestureState {
        const m = g.origin;
        const mods = m.mods;
        return .{
            .area = draw.Rect.fromRect(g.area),
            .repeat_ms = g.repeat_ms,
            .slop_px = g.slop_px,
            .held = @intFromBool(g.held),
            .dragging = @intFromBool(g.dragging),
            .clicks = g.clicks,
            .x = @intCast(m.x),
            .y = @intCast(m.y),
            .mods = @as(u32, @intFromBool(mods.ctrl)) | (@as(u32, @intFromBool(mods.alt)) << 1) | (@as(u32, @intFromBool(mods.shift)) << 2),
            .pixel = if (m.pixel) |p| .{ p.x, p.y, p.cell_w, p.cell_h } else @splat(0),
            .released_lo = @truncate(g.released_ms),
            .released_hi = @intCast(g.released_ms >> 32),
        };
    }
};

comptime {
    std.debug.assert(@sizeOf(GestureState) == 80 and @alignOf(GestureState) == 4);
}

export fn tidal_gesture_init(state: ?*GestureState, repeat_ms: u32, slop_px: u32) u32 {
    if (slop_px > 65535) return 0;
    (state orelse return 0).* = GestureState.encode(.{ .repeat_ms = repeat_ms, .slop_px = @intCast(slop_px) });
    return 1;
}

export fn tidal_gesture_sync(state: ?*GestureState, raw: ?*const draw.Rect) u32 {
    const target = state orelse return failed;
    const area = raw orelse return failed;
    if (!validRect(area.*)) return failed;
    var g = target.decode() orelse return failed;
    const r = g.sync(area.area());
    target.* = GestureState.encode(g);
    return @intFromEnum(r);
}

export fn tidal_gesture_cancel(state: ?*GestureState) u32 {
    const target = state orelse return failed;
    var g = target.decode() orelse return failed;
    const r = g.cancel();
    target.* = GestureState.encode(g);
    return @intFromEnum(r);
}

export fn tidal_gesture_event(state: ?*GestureState, words: ?*const [6]u32, pixel: ?*const [4]u32, now_ms: u64) u32 {
    const target = state orelse return failed;
    const ev = event(words, pixel) orelse return failed;
    var g = target.decode() orelse return failed;
    const r = g.handle(ev, now_ms);
    target.* = GestureState.encode(g);
    return @intFromEnum(r);
}

test "gesture ABI preserves exact timestamps across words and rejects wraparound" {
    const t = std.testing;
    const area = draw.Rect{ .x = 5, .y = 2, .w = 1, .h = 1 };
    const down = eventWords(.{ 2, 0, 0, 7, 5, 2 });
    const up = eventWords(.{ 2, 3, 1, 0, 5, 2 });
    const px = [4]u32{ 55, 44, 10, 20 };
    const end = std.math.maxInt(u64);
    var s: GestureState = undefined;
    try t.expectEqual(1, tidal_gesture_init(&s, std.math.maxInt(u32), 65535));
    try t.expectEqual(0, tidal_gesture_sync(&s, &area));
    const initial = s;
    const cases = [_]struct { press: u64, release: u64, count: u32 }{
        .{ .press = 0, .release = 1, .count = 1 },
        .{ .press = 0x100000000, .release = 0x100000000, .count = 2 }, // exactly UINT32_MAX later
        .{ .press = 0x200000000, .release = end, .count = 1 }, // one beyond the window
        .{ .press = end, .release = end, .count = 2 },
        .{ .press = 0, .release = 1, .count = 1 }, // clock moved backwards
    };
    for (cases) |case| {
        try t.expectEqual(1, tidal_gesture_event(&s, &down, &px, case.press));
        try t.expectEqual(case.count, s.clicks);
        try t.expectEqual(3, tidal_gesture_event(&s, &up, &px, case.release));
        try t.expectEqual(case.release, s.decode().?.released_ms);
    }
    try t.expectEqual(1, tidal_gesture_event(&s, &down, &px, 2));
    const drag = eventWords(.{ 2, 0, 2, 0, 7, 2 });
    const outside = [4]u32{ 75, 44, 10, 20 };
    try t.expectEqual(2, tidal_gesture_event(&s, &drag, &outside, 3));
    try t.expect(s.dragging == 1 and s.held == 1 and s.clicks == 0);
    try t.expectEqual(4, tidal_gesture_event(&s, &up, &px, 4));
    try t.expectEqualDeep(initial, s);
    try t.expectEqual(1, tidal_gesture_event(&s, &down, null, 5));
    try t.expectEqual(5, tidal_gesture_cancel(&s));
    try t.expectEqualDeep(initial, s);
}

test "gesture ABI rejects invalid events, geometry and unused state without mutation" {
    const t = std.testing;
    var s: GestureState = undefined;
    const down = eventWords(.{ 2, 0, 0, 0, 5, 2 });
    const area = draw.Rect{ .x = 5, .y = 2, .w = 1, .h = 1 };
    try t.expectEqual(0, tidal_gesture_init(null, 0, 0));
    try t.expectEqual(1, tidal_gesture_init(&s, 400, 0));
    try t.expectEqual(0, tidal_gesture_sync(&s, &area));
    const initial = s;
    s.mods = 1;
    try t.expectEqual(failed, tidal_gesture_cancel(&s));
    s = initial;
    try t.expectEqual(1, tidal_gesture_event(&s, &down, &.{ 55, 44, 10, 20 }, 0));
    const held = s;
    try t.expectEqual(0, tidal_gesture_init(&s, 400, 65536));
    try t.expectEqual(failed, tidal_gesture_sync(&s, null));
    try t.expectEqual(failed, tidal_gesture_sync(&s, &.{ .x = failed, .y = 2, .w = 1, .h = 1 }));
    try t.expectEqual(failed, tidal_gesture_event(&s, null, null, 0));
    try t.expectEqual(failed, tidal_gesture_event(&s, &eventWords(.{ 2, 0, 1, 8, 5, 2 }), null, 0));
    try t.expectEqual(failed, tidal_gesture_event(&s, &down, &.{ 45, 44, 10, 20 }, 0));
    try t.expectEqualDeep(held, s);
    inline for (.{ "slop_px", "held", "dragging", "clicks", "mods", "x", "y", "released_hi", "released_lo" }) |name| {
        var invalid = held;
        @field(invalid, name) = failed;
        const unchanged = invalid;
        try t.expectEqual(failed, tidal_gesture_cancel(&invalid));
        try t.expectEqualDeep(unchanged, invalid);
    }
    s.pixel[2] = 0;
    try t.expectEqual(failed, tidal_gesture_cancel(&s));
    s = held;
    s.dragging = 1;
    try t.expectEqual(failed, tidal_gesture_cancel(&s));
    s = held;
    s.padding[1] = 1;
    try t.expectEqual(failed, tidal_gesture_cancel(&s));
}

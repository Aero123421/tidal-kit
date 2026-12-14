//! Native-endian, pointer-free trace records shared by C and WebAssembly.
//! Construct checked geometry and local brush state before touching a canvas.
const std = @import("std");
const core = @import("core.zig");
const ffi = @import("ffi.zig");
const draw = @import("abi_draw.zig");
const abi = @import("abi_input.zig");
const trace = @import("trace.zig");
const Brush = trace.Brush;
const Rect = draw.Rect;
const Range = extern struct { first: u32, end: u32 };
const failed = std.math.maxInt(u32);
const max_samples = 1 << 20;

fn valid(area: Rect, count: u32) bool {
    const limit = core.Grid.max_axis;
    return count <= max_samples and area.x <= limit and area.w <= limit - area.x and
        area.y <= limit and area.h <= limit - area.y and area.w * area.h <= core.Grid.max_cells;
}

fn extent(raw: anytype) error{Invalid}!?trace.Extent {
    if (raw.has_extent == 0) return null;
    if (raw.has_extent != 1 or !std.math.isFinite(raw.min) or !std.math.isFinite(raw.max) or raw.min > raw.max)
        return error.Invalid;
    return .{ .min = raw.min, .max = raw.max };
}

const Plot = extern struct {
    area: Rect,
    count: u32,
    has_extent: u32,
    min: f32,
    max: f32,

    fn decode(raw: ?*const Plot) ?trace.Plot {
        const p = raw orelse return null;
        if (!valid(p.area, p.count)) return null;
        return trace.Plot.init(p.area.area(), p.count, extent(p) catch return null);
    }

    fn encode(p: trace.Plot) Plot {
        return .{
            .area = Rect.fromRect(p.area),
            .count = @intCast(p.count),
            .has_extent = @intFromBool(p.extent != null),
            .min = if (p.extent) |e| e.min else 0,
            .max = if (p.extent) |e| e.max else 0,
        };
    }
};

const Options = extern struct {
    fg: u32 = 0,
    bg: u32 = 0,
    attrs: u32 = 0,
    selected_fg: u32 = 0,
    selected_bg: u32 = 0,
    selected_attrs: u32 = 0,
    first: u32 = 0,
    end: u32 = 0,
    has_extent: u32 = 0,
    min: f32 = 0,
    max: f32 = 0,

    fn decode(raw: ?*const Options, count: u32) ?trace.Options {
        const o = raw orelse return .{};
        if (o.first > o.end or (o.attrs | o.selected_attrs) > 63 or
            (o.fg | o.bg | o.selected_fg | o.selected_bg) > 0xffffff) return null;
        return .{
            .style = ffi.style(o.fg, o.bg, o.attrs),
            .selected = ffi.style(o.selected_fg, o.selected_bg, o.selected_attrs),
            .highlight = .{ .first = @min(o.first, count), .end = @min(o.end, count) },
            .extent = extent(o) catch return null,
        };
    }
};

// A cursor must be one of the two selected endpoints. Recover direction
// without exposing the internal anchor or embedding a Zig optional in C.
const Selection = extern struct {
    first: u32 = 0,
    end: u32 = 0,
    cursor: u32 = 0,

    fn decode(s: Selection, count: u32) error{Invalid}!@FieldType(Brush, "ends") {
        if (s.first == 0 and s.end == 0 and s.cursor == 0) return null;
        if (s.first >= s.end or s.end > count or (s.cursor != s.first and s.cursor != s.end - 1)) return error.Invalid;
        return .{ .anchor = if (s.cursor == s.first) s.end - 1 else s.first, .head = s.cursor };
    }

    fn encode(value: @FieldType(Brush, "ends")) Selection {
        const s = value orelse return .{};
        return .{ .first = @intCast(@min(s.anchor, s.head)), .end = @intCast(@max(s.anchor, s.head) + 1), .cursor = @intCast(s.head) };
    }
};

const State = extern struct {
    current: Selection = .{},
    dragging: u32 = 0,
    area: Rect = std.mem.zeroes(Rect),
    count: u32 = 0,
    saved: Selection = .{},
    origin: Range = .{ .first = 0, .end = 0 },
    pixel_width: u32 = 0,
    reserved: u32 = 0,

    fn decode(s: State) ?Brush {
        if (!valid(s.area, s.count) or s.dragging > 1 or s.reserved != 0) return null;
        var b = Brush{ .plot = trace.Plot.init(s.area.area(), s.count, null) };
        b.ends = s.current.decode(s.count) catch return null;
        const saved = s.saved.decode(s.count) catch return null;
        const r = s.origin;
        if (s.dragging == 0) {
            if (saved != null or r.first != 0 or r.end != 0 or s.pixel_width != 0) return null;
        } else {
            const ends = b.ends orelse return null;
            if (s.area.w == 0 or s.area.h == 0 or s.pixel_width == 1 or s.pixel_width > 65535 or
                r.first >= r.end or r.first < s.current.first or r.end > s.current.end or
                (ends.anchor != r.first and ends.anchor != r.end - 1)) return null;
            b.drag = .{
                .saved = saved,
                .origin = .{ .first = r.first, .end = r.end },
                .pixel_width = @intCast(s.pixel_width),
            };
        }
        return b;
    }

    fn encode(b: Brush) State {
        var s = State{ .current = Selection.encode(b.ends), .area = Rect.fromRect(b.plot.area), .count = @intCast(b.plot.count) };
        if (b.drag) |d| {
            s.dragging = 1;
            s.saved = Selection.encode(d.saved);
            s.origin = .{ .first = @intCast(d.origin.first), .end = @intCast(d.origin.end) };
            s.pixel_width = d.pixel_width;
        }
        return s;
    }
};

comptime {
    std.debug.assert(@sizeOf(Plot) == 32 and @sizeOf(Options) == 44 and @sizeOf(State) == 64);
}

export fn tidal_trace_draw(ctx: ?*ffi.Context, area: ?*const Rect, raw: ?[*]const f32, count: u32, options: ?*const Options, state: ?*State, out: ?*Plot) u32 {
    const dest = out orelse return 0;
    if (!valid((area orelse return 0).*, count)) return 0;
    const c = draw.canvas(ctx, area) orelse return 0;
    const opts = Options.decode(options, count) orelse return 0;
    const values: []const f32 = if (count == 0) &.{} else (raw orelse return 0)[0..count];
    const plot = if (state) |s| blk: {
        var b = s.decode() orelse return 0;
        const p = b.draw(c, values, opts);
        s.* = State.encode(b);
        break :blk p;
    } else trace.draw(c, values, opts);
    dest.* = Plot.encode(plot);
    return 1;
}

export fn tidal_trace_hit(raw: ?*const Plot, x: u32, y: u32, dots: u32, out: ?*Range) u32 {
    const p = Plot.decode(raw) orelse return 0;
    const r = (switch (dots) {
        0 => p.at(x, y),
        1 => p.dotAt(x, y),
        else => return 0,
    }) orelse return 0;
    (out orelse return 0).* = .{ .first = @intCast(r.first), .end = @intCast(r.end) };
    return 1;
}

export fn tidal_trace_band(raw: ?*const Plot, first: u32, end: u32, out: ?*Rect) u32 {
    const p = Plot.decode(raw) orelse return 0;
    const r = p.selection(.{ .first = first, .end = end }) orelse return 0;
    (out orelse return 0).* = Rect.fromRect(r);
    return 1;
}

export fn tidal_trace_dot(raw: ?*const Plot, index: u32, value: f32, out: ?*[2]u32) u32 {
    const p = Plot.decode(raw) orelse return 0;
    const d = p.dot(index, value) orelse return 0;
    (out orelse return 0).* = .{ @intCast(d.x), @intCast(d.y) };
    return 1;
}

export fn tidal_trace_value(raw: ?*const Plot, y: u32, dots: u32, out: ?*f32) u32 {
    const p = Plot.decode(raw) orelse return 0;
    const v = (switch (dots) {
        0 => p.valueAt(y),
        1 => p.valueAtDot(y),
        else => return 0,
    }) orelse return 0;
    (out orelse return 0).* = v;
    return 1;
}

export fn tidal_brush_sync(state: ?*State, area: ?*const Rect, count: u32) u32 {
    const s = state orelse return 0;
    const a = area orelse return 0;
    if (!valid(a.*, count)) return 0;
    var b = s.decode() orelse return 0;
    _ = b.sync(trace.Plot.init(a.area(), count, null));
    s.* = State.encode(b);
    return 1;
}

export fn tidal_brush_set(state: ?*State, first: u32, end: u32) u32 {
    return tidal_brush_set_directional(state, first, end, 0);
}

export fn tidal_brush_set_directional(state: ?*State, first: u32, end: u32, reverse: u32) u32 {
    const s = state orelse return 0;
    if (first > end or reverse > 1) return 0;
    var b = s.decode() orelse return 0;
    b.setDirectional(.{ .first = first, .end = end }, reverse != 0);
    s.* = State.encode(b);
    return 1;
}

export fn tidal_brush_cancel(state: ?*State) u32 {
    const s = state orelse return failed;
    var b = s.decode() orelse return failed;
    const result = b.cancel();
    s.* = State.encode(b);
    return @intFromEnum(result);
}

export fn tidal_brush_event(state: ?*State, words: ?*const [6]u32, pixel: ?*const [4]u32) u32 {
    const s = state orelse return failed;
    const ev = abi.eventWithPixels(words, pixel) orelse return failed;
    var b = s.decode() orelse return failed;
    const result = b.handle(ev);
    s.* = State.encode(b);
    return @intFromEnum(result);
}

fn eventWords(raw: [6]u32) [6]u32 {
    var result: [6]u32 = undefined;
    for (raw, 0..) |word, i| result[i] = std.mem.nativeToLittle(u32, word);
    return result;
}

test "trace ABI clipped drawing, hit geometry and brush preview agree with Zig" {
    const t = std.testing;
    var ctx = ffi.Context{
        .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 8, 6),
        .output = std.ArrayList(u8).init(t.allocator),
    };
    defer ctx.renderer.deinit();
    defer ctx.output.deinit();
    var expected = try core.Grid.init(t.allocator, 8, 6);
    defer expected.deinit();
    const a = Rect{ .x = 2, .y = 1, .w = 12, .h = 8 };
    const samples = [_]f32{ 0, -1, 0, 1, std.math.nan(f32), 0, 1, -1 } ** 3;
    const opts = Options{ .fg = 0x3377ff, .attrs = 1, .selected_fg = 4, .selected_bg = 16, .selected_attrs = 16, .end = failed };
    var out: Plot = undefined;
    var state = State{};
    try t.expectEqual(1, tidal_trace_draw(&ctx, &a, &samples, samples.len, &opts, &state, &out));
    try t.expectEqual(1, tidal_brush_set(&state, 16, failed));
    try t.expectEqual(samples.len, state.current.end);
    const press = eventWords(.{ 2, 0, 0, 0, 3, 2 });
    const px = [4]u32{ 39, 40, 10, 20 };
    try t.expectEqual(1, tidal_brush_event(&state, &press, &px));
    try t.expectEqualDeep(Selection{ .first = 6, .end = 8, .cursor = 7 }, state.current);
    try t.expectEqual(1, tidal_trace_draw(&ctx, &a, &samples, samples.len, &opts, &state, &out));
    const p = trace.draw(expected.canvas().view(a.area()), &samples, .{
        .style = .{ .fg = 0x3377ff, .attrs = .{ .bold = true } },
        .selected = .{ .fg = 4, .bg = 16, .attrs = .{ .reverse = true } },
        .highlight = .{ .first = 6, .end = 8 },
    });
    try t.expectEqualDeep(Plot.encode(p), out);
    try t.expectEqualDeep(expected.cells, ctx.renderer.grid.cells);
    var row: f32 = undefined;
    var hit: Range = undefined;
    var band: Rect = undefined;
    var point: [2]u32 = undefined;
    try t.expectEqual(1, tidal_trace_hit(&out, 3, 2, 0, &hit));
    try t.expectEqualDeep(Range{ .first = 4, .end = 8 }, hit);
    try t.expectEqual(1, tidal_trace_hit(&out, 7, 8, 1, &hit));
    try t.expectEqualDeep(Range{ .first = 6, .end = 8 }, hit);
    try t.expectEqual(1, tidal_trace_band(&out, 7, 9, &band));
    try t.expectEqualDeep(Rect{ .x = 3, .y = 1, .w = 2, .h = 5 }, band);
    try t.expectEqual(1, tidal_trace_dot(&out, 23, -1, &point));
    try t.expectEqualDeep([2]u32{ 15, 23 }, point);
    try t.expectEqual(1, tidal_trace_value(&out, 23, 1, &row));
    try t.expectEqual(-1, row);
    try t.expectEqual(3, tidal_brush_cancel(&state));
    try t.expectEqual(16, state.current.first);
    try t.expectEqual(1, tidal_trace_draw(&ctx, &a, null, 0, null, &state, &out));
    try t.expectEqual(0, out.has_extent);
    try t.expectEqual(0, state.current.end);
}

test "trace ABI rejects malformed input before drawing or writing a result" {
    const t = std.testing;
    var ctx = ffi.Context{
        .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 1, 1),
        .output = std.ArrayList(u8).init(t.allocator),
    };
    defer ctx.renderer.deinit();
    defer ctx.output.deinit();
    const area = Rect{ .x = 0, .y = 0, .w = 1, .h = 1 };
    const sample = [_]f32{1};
    ctx.renderer.canvas().put(0, 0, 'X', .{});
    ctx.renderer.grid.markClean();
    const original = Plot.encode(trace.Plot.init(area.area(), 3, null));
    var out = original;
    var state = State{};
    for ([_]Options{
        .{ .first = 2, .end = 1 },                      .{ .has_extent = 2 },                           .{ .has_extent = 1, .min = 1, .max = 0 },
        .{ .has_extent = 1, .max = std.math.inf(f32) }, .{ .has_extent = 1, .min = std.math.nan(f32) }, .{ .bg = 0x1000000 },
        .{ .selected_fg = failed },                     .{ .attrs = 64 },                               .{ .selected_attrs = 128 },
    }) |opts| {
        try t.expectEqual(0, tidal_trace_draw(&ctx, &area, &sample, 1, &opts, null, &out));
        try t.expectEqual(0, tidal_trace_draw(&ctx, &area, &sample, 1, &opts, &state, &out));
    }
    try t.expectEqual(0, tidal_trace_draw(&ctx, &area, &sample, 1, null, &state, null));
    try t.expectEqual(0, tidal_trace_draw(&ctx, &area, null, 1, null, &state, &out));
    try t.expectEqual(0, tidal_trace_draw(&ctx, &area, &sample, max_samples + 1, null, &state, &out));
    try t.expectEqualDeep(State{}, state);
    state.dragging = 1;
    try t.expectEqual(0, tidal_trace_draw(&ctx, &area, &sample, 1, null, &state, &out));
    try t.expectEqualDeep(original, out);
    try t.expectEqual('X', ctx.renderer.canvas().get(0, 0).cp);
    try t.expectEqual(0, ctx.renderer.grid.rows.hi);
    var hit = Range{ .first = 33, .end = 44 };
    var band = area;
    var point = [2]u32{ 11, 22 };
    var row: f32 = 99;
    out.area.w = failed;
    try t.expectEqual(0, tidal_trace_hit(&out, 0, 0, 0, &hit));
    out = original;
    out.has_extent = 1;
    out.min = std.math.nan(f32);
    try t.expectEqual(0, tidal_trace_hit(&out, 0, 0, 0, &hit));
    try t.expectEqual(0, tidal_trace_hit(&original, 0, 0, 2, &hit));
    try t.expectEqual(0, tidal_trace_band(&original, 4, 8, &band));
    try t.expectEqual(0, tidal_trace_dot(&original, 0, 1, &point));
    try t.expectEqual(0, tidal_trace_value(&original, 0, 0, &row));
    try t.expectEqualDeep(Range{ .first = 33, .end = 44 }, hit);
    try t.expectEqualDeep(area, band);
    try t.expectEqualDeep([2]u32{ 11, 22 }, point);
    try t.expectEqual(99, row);
}

test "trace ABI checks every word of a live brush and pixel units atomically" {
    const t = std.testing;
    var s = State{};
    const area = Rect{ .x = 2, .y = 1, .w = 8, .h = 1 };
    try t.expectEqual(1, tidal_brush_sync(&s, &area, max_samples));
    try t.expectEqual(1, tidal_brush_set(&s, 0, 64));
    const press = eventWords(.{ 2, 0, 0, 0, 4, 1 });
    const px = [4]u32{ 32, 16, 8, 16 };
    try t.expectEqual(1, tidal_brush_event(&s, &press, &px));
    const before = s;
    for (0..16) |i| {
        var raw: [16]u32 = @bitCast(before);
        raw[i] = failed;
        var corrupt: State = @bitCast(raw);
        try t.expectEqual(failed, tidal_brush_event(&corrupt, &press, null));
        try t.expectEqual(failed, tidal_brush_cancel(&corrupt));
        try t.expectEqual(0, tidal_brush_set(&corrupt, 0, 1));
        try t.expectEqual(0, tidal_brush_sync(&corrupt, &area, 1));
        try t.expectEqualDeep(raw, @as([16]u32, @bitCast(corrupt)));
    }
    for ([_][4]u32{ .{ 31, 16, 8, 16 }, .{ 32, 15, 8, 16 }, .{ 32, 16, 0, 0 }, .{ 32, 16, 8, 65536 } }) |bad|
        try t.expectEqual(failed, tidal_brush_event(&s, &press, &bad));
    try t.expectEqual(failed, tidal_brush_event(&s, &eventWords(.{ 1, 1, 0, 0, 0, 0 }), &px));
    try t.expectEqual(failed, tidal_brush_event(&s, &eventWords(.{ 2, 0, 0, 8, 4, 1 }), null));
    try t.expectEqual(0, tidal_brush_set(&s, 3, 2));
    try t.expectEqual(0, tidal_brush_sync(&s, &.{ .x = 8192, .y = 0, .w = 1, .h = 0 }, 0));
    try t.expectEqual(0, tidal_brush_sync(&s, &.{ .x = 0, .y = 0, .w = 1024, .h = 1025 }, 1));
    try t.expectEqualDeep(before, s);
    try t.expectEqual(2, tidal_brush_event(&s, &eventWords(.{ 2, 0, 1, 0, 4, 1 }), &px));
    try t.expectEqual(0, s.dragging);
}

test "reverse brush rebase extends the earlier end" {
    const t = std.testing;
    var s = std.mem.zeroes(State);
    const r = Rect{ .x = 0, .y = 0, .w = 10, .h = 4 };
    try t.expectEqual(1, tidal_brush_sync(&s, &r, 12));
    try t.expectEqual(1, tidal_brush_set_directional(&s, 4, 9, 1));
    try t.expectEqual(4, s.current.cursor);
    const before = s;
    try t.expectEqual(0, tidal_brush_set_directional(&s, 5, 8, 2));
    try t.expectEqualDeep(before, s);
    const shift_left = eventWords(.{ 1, 7, 0, 4, 0, 0 });
    try t.expectEqual(2, tidal_brush_event(&s, &shift_left, null));
    try t.expectEqualDeep(Selection{ .first = 3, .end = 9, .cursor = 3 }, s.current);
    try t.expectEqual(1, tidal_brush_set(&s, 4, 9));
    try t.expectEqual(8, s.current.cursor);
}

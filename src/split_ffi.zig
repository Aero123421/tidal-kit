//! A pointer-free snapshot of the split controller for C and WebAssembly.
//! Decode into checked Zig types before acting on caller-owned memory.
const std = @import("std");
const Split = @import("split.zig");
const core = @import("core.zig");
const abi = @import("abi_input.zig");
const failed = std.math.maxInt(u32);
const limit = core.Grid.max_axis;

const Rect = extern struct {
    x: u32 = 0,
    y: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    fn valid(r: Rect) bool {
        return r.x <= limit and r.w <= limit - r.x and r.y <= limit and r.h <= limit - r.y;
    }

    fn area(r: Rect) core.Rect {
        return .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
    }

    fn from(r: core.Rect) Rect {
        return .{ .x = @intCast(r.x), .y = @intCast(r.y), .w = @intCast(r.w), .h = @intCast(r.h) };
    }
};

fn options(axis: u32, first: u32, second: u32, percent: u32, narrow: u32) ?Split.Options {
    if (axis > 1 or narrow > 1 or first == 0 or first > limit or second == 0 or second > limit or percent == 0 or percent >= 100) return null;
    return .{
        .axis = if (axis == 0) .horizontal else .vertical,
        .min_first = @intCast(first),
        .min_second = @intCast(second),
        .initial_percent = @intCast(percent),
        .narrow = if (narrow == 0) .first else .second,
    };
}

const State = extern struct {
    position: u32 = 0,
    dragging: u32 = 0,
    area: Rect = .{},
    flags: u32 = 0,
    first: u32 = 0,
    second: u32 = 0,
    percent: u32 = 0,
    painted: u32 = 0,
    origin: u32 = 0,

    fn decode(self: State) ?Split {
        if (self.position > 9999) return null;
        if (self.percent == 0) {
            if (!std.meta.eql(self, State{ .position = self.position })) return null;
            return .{ .position = @intCast(self.position) };
        }
        const opts = options(self.flags & 1, self.first, self.second, self.percent, self.flags >> 1) orelse return null;
        if (!self.area.valid() or self.dragging > 1 or self.painted > limit or self.origin > 9999) return null;
        return .{
            .area = self.area.area(),
            .options = opts,
            .position = @intCast(self.position),
            .painted = self.painted,
            .drag_origin = if (self.dragging == 1) @intCast(self.origin) else null,
        };
    }

    fn encode(split: Split) State {
        const o = split.options;
        return .{
            .position = split.position,
            .dragging = @intFromBool(split.dragging()),
            .area = Rect.from(split.area),
            .flags = @as(u32, @intFromBool(o.axis == .vertical)) | (@as(u32, @intFromBool(o.narrow == .second)) << 1),
            .first = o.min_first,
            .second = o.min_second,
            .percent = o.initial_percent,
            .painted = @intCast(split.painted),
            .origin = split.drag_origin orelse 0,
        };
    }
};

comptime {
    std.debug.assert(@sizeOf(State) == 12 * @sizeOf(u32));
}

export fn tidal_split_layout(state: ?*State, area: ?*const Rect, axis: u32, first: u32, second: u32, percent: u32, narrow: u32, out: ?*[3]Rect) u32 {
    const s = state orelse return 0;
    const r = area orelse return 0;
    const dest = out orelse return 0;
    if (!r.valid()) return 0;
    const opts = options(axis, first, second, percent, narrow) orelse return 0;
    var split = s.decode() orelse return 0;
    const parts = split.layout(r.area(), opts);
    dest.* = .{ Rect.from(parts.first), Rect.from(parts.divider), Rect.from(parts.second) };
    s.* = State.encode(split);
    return 1;
}

export fn tidal_split_event(state: ?*State, words: ?*const [6]u32, focused: u32) u32 {
    if (focused > 1) return failed;
    const s = state orelse return failed;
    const event = abi.eventFromWords(words) orelse return failed;
    var split = s.decode() orelse return failed;
    if (s.percent == 0) return 0;
    const consumed = split.handle(event, focused == 1);
    s.* = State.encode(split);
    return @intFromBool(consumed);
}

test "split validates input before committing to caller-owned memory" {
    const t = std.testing;
    var state = State{};
    const rect = Rect{ .x = 5, .y = 2, .w = 41, .h = 10 };
    var out: [3]Rect = undefined;
    const arrow = [6]u32{ std.mem.nativeToLittle(u32, 1), std.mem.nativeToLittle(u32, @intFromEnum(@import("input.zig").Code.right)), 0, std.mem.nativeToLittle(u32, 4), 0, 0 };
    try t.expectEqual(0, tidal_split_event(&state, &arrow, 1));
    try t.expectEqual(1, tidal_split_layout(&state, &rect, 0, 8, 12, 40, 1, &out));
    try t.expectEqual(21, out[1].x);
    try t.expectEqual(0, tidal_split_event(&state, &arrow, 0));
    try t.expectEqual(1, tidal_split_event(&state, &arrow, 1));
    try t.expectEqual(5250, state.position);
    const before = state;
    const old = out;
    try t.expectEqual(0, tidal_split_layout(&state, &.{ .x = 8192, .w = 1 }, 0, 1, 1, 50, 0, &out));
    try t.expectEqual(0, tidal_split_layout(&state, &rect, 0, failed, 1, 50, 0, &out));
    try t.expectEqual(0, tidal_split_layout(&state, &rect, 0, 1, 1, 100, 0, &out));
    try t.expectEqual(failed, tidal_split_event(&state, null, 1));
    try t.expectEqual(failed, tidal_split_event(&state, &arrow, 2));
    try t.expectEqualDeep(before, state);
    try t.expectEqualDeep(old, out);
    state.position = 10000;
    try t.expectEqual(failed, tidal_split_event(&state, &arrow, 0));
}

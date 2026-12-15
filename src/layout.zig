//! Compose clipped views of the same grid. Coordinates and sizes are in cells.
//! Layout only computes geometry. Painting and event routing remain explicit.
const std = @import("std");
const Canvas = @import("core.zig").Canvas;

pub const Axis = enum { horizontal, vertical };
pub const Point = struct { x: usize, y: usize };
pub const Popup = @import("popup.zig");
pub const placePopup = Popup.place;
pub const Tiles = @import("tiles.zig");
pub const TrackSpec = @import("arrange.zig").TrackSpec;
pub const Arrangement = @import("arrange.zig").Arrangement;
pub const arrange = @import("arrange.zig").arrange;
const packing = @import("layout_flow.zig");
pub const FlowOptions = packing.Options;
pub const FlowItem = packing.Item;
pub const FlowResult = packing.Result;
pub const flow = packing.flow;

test {
    _ = Tiles;
    _ = arrange;
}

pub const Track = union(enum) {
    /// Columns or rows. Earlier fixed tracks take precedence if over budget.
    fixed: usize,
    /// Percentage of the entire gap-free extent. Combined requests cap at 100.
    percent: u8,
    /// Relative weight in the remaining space. Zero takes no space.
    flex: u16,
};

/// Largest uniform gap up to the requested size that leaves room for fixed
/// tracks and a budget of one cell per nonzero percentage or flexible track.
/// The normal split rules still determine each track's share of that budget.
pub fn compactGap(extent: usize, requested: usize, tracks: []const Track) usize {
    if (tracks.len < 2 or requested == 0) return 0;
    var spare = extent;
    for (tracks) |track| {
        spare -|= switch (track) {
            .fixed => |n| n,
            .percent => |p| @intFromBool(p != 0),
            .flex => |weight| @intFromBool(weight != 0),
        };
    }
    return @min(requested, spare / (tracks.len - 1));
}

/// Split left-to-right or top-to-bottom. Reserve gutters first, fixed sizes
/// second, percentages third. Flexible tracks consume any remaining cells.
/// For example, &.{ .{.fixed=16}, .{.flex=1} } creates a sidebar and body.
pub fn split(c: Canvas, axis: Axis, gap: usize, comptime tracks: []const Track) [tracks.len]Canvas {
    var out: [tracks.len]Canvas = undefined;
    _ = splitInto(c, axis, gap, tracks, &out) catch unreachable;
    return out;
}

/// Runtime equivalent of split using caller-owned storage. Returns just the
/// initialized prefix of output. Errors leave the output unchanged.
pub fn splitInto(c: Canvas, axis: Axis, gap: usize, tracks: []const Track, output: []Canvas) error{OutputTooSmall}![]Canvas {
    if (output.len < tracks.len) return error.OutputTooSmall;
    const out = output[0..tracks.len];
    const extent = if (axis == .horizontal) c.w else c.h;
    const available = extent -| (gap *| (tracks.len -| 1));

    // The maximum grid axis is 8192. A product of that extent, a u16
    // weight and the number of tracks fits in u128 on 32/64-bit systems.
    var fixed: usize = 0;
    var percent: usize = 0;
    var weight: u128 = 0;
    for (tracks) |track| switch (track) {
        .fixed => |n| fixed = @min(available, fixed +| n),
        .percent => |p| percent = @min(100, percent + p),
        .flex => |n| weight += n,
    };
    const percent_budget = @min(available - fixed, available * percent / 100);
    const flex_budget = available - fixed - percent_budget;

    // Round cumulative boundaries, so adjacent fractions never lose a cell.
    var taken_percent: usize = 0;
    var taken_weight: u128 = 0;
    var percent_edge: usize = 0;
    var flex_edge: usize = 0;
    var offset: usize = 0;
    for (tracks, out) |track, *view| {
        const size = switch (track) {
            .fixed => |n| blk: {
                const width = @min(n, fixed);
                fixed -= width;
                break :blk width;
            },
            .percent => |p| blk: {
                taken_percent = @min(100, taken_percent + p);
                const edge = @min(percent_budget, available * taken_percent / 100);
                const width = edge - percent_edge;
                percent_edge = edge;
                break :blk width;
            },
            .flex => |n| blk: {
                if (n == 0) break :blk @as(usize, 0);
                taken_weight += n;
                const edge: usize = @intCast(taken_weight * flex_budget / weight);
                const width = edge - flex_edge;
                flex_edge = edge;
                break :blk width;
            },
        };
        view.* = switch (axis) {
            .horizontal => c.view(.{ .x = offset, .w = size, .h = c.h }),
            .vertical => c.view(.{ .y = offset, .w = c.w, .h = size }),
        };
        offset = @min(extent, (offset + size) +| gap);
    }
    return out;
}

/// Center a clipped view. Odd spare cells land at the right and bottom.
pub fn center(c: Canvas, w: usize, h: usize) Canvas {
    return c.view(.{
        .x = (c.w -| w) / 2,
        .y = (c.h -| h) / 2,
        .w = @min(c.w, w),
        .h = @min(c.h, h),
    });
}

/// Hit-test an absolute zero-based grid point, e.g. a terminal mouse event.
/// Returns local coordinates inside the view, or null outside it.
pub fn local(c: Canvas, x: usize, y: usize) ?Point {
    if (x < c.ox or y < c.oy or x - c.ox >= c.w or y - c.oy >= c.h) return null;
    return .{ .x = x - c.ox, .y = y - c.oy };
}

const expect = std.testing.expect;
const Grid = @import("core.zig").Grid;

test "mixed tracks, gutters, center and nested hit tests" {
    var grid = try Grid.init(std.testing.allocator, 50, 12);
    defer grid.deinit();
    const inside = center(grid.canvas(), 46, 9);
    const v = split(inside, .horizontal, 2, &.{
        .{ .fixed = 10 }, .{ .flex = 1 }, .{ .percent = 25 }, .{ .flex = 3 },
    });
    try expect(v[0].w == 10 and v[1].w == 5 and v[2].w == 10 and v[3].w == 15);
    try expect(v[3].ox == 33 and v[3].oy == 1);
    const body = split(v[3], .vertical, 1, &.{ .{ .fixed = 2 }, .{ .flex = 1 } })[1];
    try expect(body.h == 6 and body.oy == 4);
    try std.testing.expectEqual(Point{ .x = 14, .y = 5 }, local(body, 47, 9).?);
    try expect(local(body, 48, 9) == null and local(body, 47, 10) == null);
    try expect(local(body, 32, 4) == null and local(body, 33, 3) == null);
    try expect(local(body, std.math.maxInt(usize), 4) == null);
    body.put(1, 1, 'x', .{});
    try expect(grid.canvas().get(34, 5).cp == 'x');
}

test "cumulative rounding and priority on a narrow grid" {
    var grid = try Grid.init(std.testing.allocator, 7, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const p = split(c, .horizontal, 0, &.{ .{ .percent = 50 }, .{ .percent = 50 } });
    try expect(p[0].w == 3 and p[1].w == 4);
    const f = split(c, .horizontal, 0, &.{ .{ .flex = 1 }, .{ .flex = 1 }, .{ .flex = 1 } });
    try expect(f[0].w == 2 and f[1].w == 2 and f[2].w == 3);
    const a = split(c, .horizontal, 1, &.{ .{ .percent = 255 }, .{ .flex = 0 }, .{ .fixed = 4 } });
    try expect(a[0].w == 1 and a[1].w == 0 and a[2].w == 4);
    try expect(local(a[1], a[1].ox, 0) == null);
}

test "runtime layout, tiny views and saturated dimensions" {
    var grid = try Grid.init(std.testing.allocator, 5, 3);
    defer grid.deinit();
    const max = std.math.maxInt(usize);
    const c = center(grid.canvas(), max, max);
    try expect(c.w == 5 and c.h == 3);
    const tracks = [_]Track{ .{ .fixed = max }, .{ .fixed = max }, .{ .flex = 65535 } };
    var out: [4]Canvas = undefined;
    out[0] = c;
    try std.testing.expectError(error.OutputTooSmall, splitInto(c, .vertical, 0, &tracks, out[0..2]));
    try expect(out[0].h == 3);
    const views = try splitInto(c, .vertical, max, &tracks, &out);
    try expect(views.len == 3);
    for (views) |v| try expect(v.h == 0 and v.oy <= c.h);
    _ = try splitInto(c, .vertical, 0, &tracks, &out);
    try expect(out[0].h == 3 and out[1].h == 0 and out[2].h == 0);
    const empty = split(c, .horizontal, max, &.{});
    try expect(empty.len == 0);
}

/// Rectangular grid with independent column and row tracks. All views borrow c.
/// Fewer cells than tracks yield empty trailing rectangles.
pub fn gridViews(c: Canvas, gap_x: usize, gap_y: usize, comptime columns: []const Track, comptime rows: []const Track) [rows.len][columns.len]Canvas {
    var result: [rows.len][columns.len]Canvas = undefined;
    for (split(c, .vertical, gap_y, rows), 0..) |r, i| result[i] = split(r, .horizontal, gap_x, columns);
    return result;
}

/// Flow chips with measured widths. Retains no storage. Caller can pass
/// ui.width(label)+2 for each item to size the chip to its text.
pub const Wrap = struct {
    c: Canvas,
    gap_x: usize = 1,
    gap_y: usize = 0,
    x: usize = 0,
    y: usize = 0,
    row_h: usize = 0,
    pub fn next(self: *Wrap, w: usize, h: usize) Canvas {
        if (self.x > 0 and (self.x >= self.c.w or w > self.c.w - self.x)) {
            self.x = 0;
            self.y +|= self.row_h +| self.gap_y;
            self.row_h = 0;
        }
        const v = self.c.view(.{ .x = self.x, .y = self.y, .w = w, .h = h });
        self.row_h = @max(self.row_h, h);
        self.x +|= w +| self.gap_x;
        return v;
    }
};
test "grid compartments and intrinsic wrap stay clipped" {
    var grid = try @import("core.zig").Grid.init(std.testing.allocator, 12, 4);
    defer grid.deinit();
    const areas = gridViews(grid.canvas(), 2, 0, &.{ .{ .flex = 1 }, .{ .flex = 1 } }, &.{ .{ .fixed = 1 }, .{ .flex = 1 } });
    try expect(areas[1][1].ox == 7 and areas[1][1].oy == 1 and areas[1][1].w == 5);
    var wrap = Wrap{ .c = grid.canvas(), .gap_x = 1 };
    try expect(wrap.next(6, 2).ox == 0 and wrap.next(5, 1).ox == 7);
    try expect(wrap.next(15, 2).oy == 2);
    try expect(wrap.next(8, 2).h == 0);
}

test "compact gaps budget mixed tracks without changing explicit split priorities" {
    const max = std.math.maxInt(usize);
    const tracks = [_]Track{ .{ .fixed = 3 }, .{ .percent = 25 }, .{ .flex = 1 }, .{ .flex = 0 }, .{ .percent = 0 } };
    try expect(compactGap(13, max, &tracks) == 2);
    try expect(compactGap(12, max, &tracks) == 1);
    try expect(compactGap(13, 1, &tracks) == 1);
    try expect(compactGap(0, max, &tracks) == 0);
    try expect(compactGap(max, max, &.{ .{ .fixed = max }, .{ .fixed = 1 } }) == 0);
    try expect(compactGap(10, 2, &.{}) == 0 and compactGap(10, 2, tracks[0..1]) == 0);

    var grid = try Grid.init(std.testing.allocator, 4, 1);
    defer grid.deinit();
    const pair = &[_]Track{ .{ .fixed = 2 }, .{ .fixed = 2 } };
    const explicit = split(grid.canvas(), .horizontal, 1, pair);
    try expect(explicit[0].w == 2 and explicit[1].w == 1);
}

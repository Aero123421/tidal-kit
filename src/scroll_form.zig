//! Whole-child vertical windows. A hidden row is measured against the real
//! viewport for keyboard registration, never painted into a virtual grid.
const layout = @import("layout.zig");
const Canvas = @import("core.zig").Canvas;

/// Keep one value per scrolling column. The half-open range [first, end)
/// contains direct child indices from the last draw, including decorations.
pub const Scroll = struct {
    first: usize = 0,
    end: usize = 0,
};

pub const Options = struct {
    gap: usize = 0,
};

pub const Column = struct {
    state: *Scroll,
    options: Options,
};

/// Position the smallest possible distance from the previous start while
/// showing the entire requested row. Backfill after growing or deleting rows.
fn window(heights: []const usize, rows: usize, start: usize, reveal: ?usize) Scroll {
    var first = @min(start, heights.len);
    if (reveal) |i| {
        first = @min(first, i);
        var total: usize = 0;
        for (heights[first .. i + 1]) |n| total += n;
        while (total > rows) : (first += 1) total -= heights[first];
    }
    var left = rows;
    var end = first;
    while (end < heights.len and heights[end] <= left) : (end += 1) left -= heights[end];
    if (end == heights.len) {
        while (first > 0 and heights[first - 1] <= left) {
            first -= 1;
            left -= heights[first];
        }
    }
    return .{ .first = first, .end = end };
}

/// Normalize each positive flex track to one row plus its weighted share of
/// leftover space. Percentages refer to the viewport. Saturate before adding:
/// the sum fits even on 32-bit hosts (at most 64 children of 8192 rows).
pub fn place(comptime max_children: usize, c: Canvas, column: Column, tracks: []layout.Track, areas: []Canvas, reveal: ?usize) Scroll {
    if (c.w == 0 or c.h == 0) {
        @memset(areas, c);
        const first = @min(column.state.first, tracks.len);
        return .{ .first = first, .end = first };
    }
    var storage: [max_children]usize = undefined;
    const heights = storage[0..tracks.len];
    var needed: usize = 0;
    var flexible: usize = 0;
    for (tracks, heights) |*track, *height| {
        height.* = switch (track.*) {
            .fixed => |n| @min(n, c.h),
            .percent => |p| if (p == 0) 0 else @min(c.h, @max(1, c.h * p / 100)),
            .flex => |weight| if (weight == 0) 0 else 1,
        };
        if (track.* == .flex) flexible += height.* else track.* = .{ .fixed = height.* };
        needed += height.*;
    }
    const gap = layout.compactGap(c.h, column.options.gap, tracks);
    if (needed <= c.h and flexible != 0) {
        const spare = c.view(.{ .w = c.w, .h = c.h - flexible });
        _ = layout.splitInto(spare, .vertical, gap, tracks, areas) catch unreachable;
        for (areas, tracks, heights) |area, track, *height| {
            if (track == .flex) height.* += area.h;
        }
    }
    const range = window(heights, c.h, column.state.first, reveal);
    var y: usize = 0;
    for (areas, heights, 0..) |*area, height, i| {
        const visible = i >= range.first and i < range.end;
        area.* = c.view(.{ .y = if (visible) y else 0, .w = c.w, .h = height });
        if (visible) y += height + gap;
    }
    return range;
}

//! Whole-child vertical windows. A hidden row is measured against the real
//! viewport for keyboard registration, never painted into a virtual grid.
const layout = @import("layout.zig");
const Canvas = @import("core.zig").Canvas;

// Only the branch containing the most recently revealed control needs
// a bookmark. Both indices fit one byte under the view child limit.
pub const max_depth = 24;
const PathItem = struct { child: u8 = 0, first: u8 = 0 };
pub const Path = [max_depth]PathItem;

/// Keep one value per scrolling column. The half-open range [first, end)
/// contains direct child indices from the last draw, including decorations.
pub const Scroll = struct {
    first: usize = 0,
    end: usize = 0,
    /// Internal positions for nested groups. Keep the value between draws.
    nested: Path = @splat(.{}),
};

pub const Options = struct {
    gap: usize = 0,
};

pub const Column = struct {
    state: *Scroll,
    options: Options,
};

pub const Range = struct { first: usize = 0, end: usize = 0 };
pub const Request = struct { first: usize = 0, reveal: ?usize = null };

/// Position the smallest possible distance from the previous start while
/// showing the entire requested row. Backfill after growing or deleting rows.
pub fn window(heights: []const usize, rows: usize, start: usize, reveal: ?usize) Range {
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
pub fn place(comptime max_children: usize, c: Canvas, gap_rows: usize, tracks: []layout.Track, areas: []Canvas, request: Request) Range {
    if (c.w == 0 or c.h == 0) {
        @memset(areas, c);
        const first = @min(request.first, tracks.len);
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
    const gap = layout.compactGap(c.h, gap_rows, tracks);
    if (needed <= c.h and flexible != 0) {
        const spare = c.view(.{ .w = c.w, .h = c.h - flexible });
        _ = layout.splitInto(spare, .vertical, gap, tracks, areas) catch unreachable;
        for (areas, tracks, heights) |area, track, *height| {
            if (track == .flex) height.* += area.h;
        }
    }
    const range = window(heights, c.h, request.first, request.reveal);
    var y: usize = 0;
    for (areas, heights, 0..) |*area, height, i| {
        const visible = i >= range.first and i < range.end;
        area.* = c.view(.{ .y = if (visible) y else 0, .w = c.w, .h = height });
        if (visible) y += height + gap;
    }
    return range;
}

pub fn clipped(tracks: []const layout.Track, areas: []const Canvas) bool {
    for (tracks, areas) |track, area| {
        const requested: usize = switch (track) {
            .fixed => |n| n,
            .percent => |p| @intFromBool(p != 0),
            .flex => |weight| @intFromBool(weight != 0),
        };
        if (area.h < requested) return true;
    }
    return false;
}

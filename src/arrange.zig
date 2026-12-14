//! Responsive track layout in absolute cells. No grid, drawing or allocation.
const std = @import("std");
const core = @import("core.zig");
const Axis = @import("layout.zig").Axis;
const Rect = core.Rect;
const limit = core.Grid.max_axis;

test {
    _ = @import("arrange_test.zig");
}

pub const capacity = 64;
pub const Error = error{ InvalidBounds, InvalidGap, InvalidTrack, InvalidCount };

pub const TrackSpec = struct {
    /// Zero requests one cell. Each visible track has positive size.
    min: usize = 1,
    /// Zero leaves the maximum unconstrained.
    max: usize = 0,
    /// Relative share of space beyond the minima. Zero requests weight 1.
    weight: u16 = 1,
    /// Required when zero. Among optional tracks, larger values win.
    priority: u8 = 0,

    pub fn fixed(cells: usize) TrackSpec {
        std.debug.assert(cells > 0);
        return .{ .min = cells, .max = cells };
    }

    fn minimum(t: TrackSpec) usize {
        return @max(1, t.min);
    }

    fn maximum(t: TrackSpec) usize {
        return if (t.max == 0) limit else t.max;
    }

    fn share(t: TrackSpec) usize {
        return @max(1, t.weight);
    }
};

pub const Arrangement = struct {
    /// One rectangle per input in order. Hidden tracks have a zero rectangle.
    rects: [capacity]Rect = @splat(.{}),
    count: usize,
    /// At least one track is visible and all required minima fit.
    fits: bool = false,
    shown: usize = 0,
    gap: usize = 0,
    /// Unused space at the end, or the entire extent if nothing fits.
    spare: usize,

    pub fn items(self: *const Arrangement) []const Rect {
        return self.rects[0..self.count];
    }

    /// Index in the original tracks. Gutters and trailing space miss.
    pub fn hit(self: *const Arrangement, x: usize, y: usize) ?usize {
        for (self.items(), 0..) |r, i| {
            if (x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h) return i;
        }
        return null;
    }
};

/// Choose the visible tracks first, so gaps never obscure a required action.
/// Optional tracks of equal priority are admitted in declaration order.
/// Use a compact layout when fits is false. Invalid parameters are errors.
pub fn arrange(bounds: Rect, axis: Axis, gap: usize, tracks: []const TrackSpec) Error!Arrangement {
    if (tracks.len == 0 or tracks.len > capacity) return error.InvalidCount;
    if (bounds.x > limit or bounds.y > limit or bounds.w > limit - bounds.x or bounds.h > limit - bounds.y)
        return error.InvalidBounds;
    if (gap > limit) return error.InvalidGap;
    const extent = if (axis == .horizontal) bounds.w else bounds.h;
    var result = Arrangement{ .count = tracks.len, .spare = extent };
    var order: [capacity]usize = undefined;
    var optional: usize = 0;
    var required: usize = 0;
    var sizes: [capacity]usize = @splat(0);
    for (tracks, 0..) |t, i| {
        if (t.max > limit or t.minimum() > t.maximum()) return error.InvalidTrack;
        if (t.priority == 0) {
            sizes[i] = t.minimum();
            required += sizes[i];
        } else {
            var at = optional;
            while (at > 0 and tracks[order[at - 1]].priority < t.priority) : (at -= 1)
                order[at] = order[at - 1];
            order[at] = i;
            optional += 1;
        }
    }
    if (bounds.w == 0 or bounds.h == 0 or required > extent) return result;
    result.shown = tracks.len - optional;
    var left = extent - required;
    for (order[0..optional]) |i| {
        const n = tracks[i].minimum();
        if (n > left) continue;
        sizes[i] = n;
        result.shown += 1;
        left -= n;
    }
    if (result.shown == 0) return result;
    result.fits = true;
    if (result.shown > 1) {
        result.gap = @min(gap, left / (result.shown - 1));
        left -= result.gap * (result.shown - 1);
    }
    result.spare = distribute(tracks, sizes[0..tracks.len], left);
    var offset: usize = 0;
    for (sizes[0..tracks.len], 0..) |n, i| {
        if (n == 0) continue;
        result.rects[i] = switch (axis) {
            .horizontal => .{ .x = bounds.x + offset, .y = bounds.y, .w = n, .h = bounds.h },
            .vertical => .{ .x = bounds.x, .y = bounds.y + offset, .w = bounds.w, .h = n },
        };
        offset += n + result.gap;
    }
    return result;
}

// D'Hondt on the extra cells. The next cell goes to the largest
// weight / (extras + 1). Ties go to the first track. With the same
// visible tracks and gap, gaining a cell cannot shrink another pane.
// Batch all guaranteed floor shares, then award < tracks.len cells.
// Every product is bounded by 8192 * 65535, even on wasm32.
fn distribute(tracks: []const TrackSpec, sizes: []usize, available: usize) usize {
    var left = available;
    var weight: usize = 0;
    for (tracks, sizes) |t, n| {
        if (n != 0 and n < t.maximum()) weight += t.share();
    }
    // Remove tracks capped at or below their guaranteed share. Removing
    // one such track cannot decrease any other track's quota.
    while (left != 0 and weight != 0) {
        const previous = weight;
        for (tracks, sizes) |t, *n| {
            if (n.* == 0 or n.* == t.maximum()) continue;
            const room = t.maximum() - n.*;
            if (room <= left * t.share() / weight) {
                n.* += room;
                left -= room;
                weight -= t.share();
            }
        }
        if (previous == weight) break;
    }
    if (left == 0 or weight == 0) return left;

    const budget = left;
    for (tracks, sizes) |t, *n| {
        if (n.* == 0 or n.* == t.maximum()) continue;
        const extra = budget * t.share() / weight;
        n.* += extra;
        left -= extra;
    }
    std.debug.assert(left < tracks.len);
    while (left > 0) : (left -= 1) {
        var winner: ?usize = null;
        var best_weight: usize = 0;
        var best_cost: usize = 1;
        for (tracks, sizes, 0..) |t, n, i| {
            if (n == 0 or n == t.maximum()) continue;
            const cost = n - t.minimum() + 1;
            if (t.share() * best_cost > best_weight * cost) {
                winner = i;
                best_weight = t.share();
                best_cost = cost;
            }
        }
        sizes[winner.?] += 1;
    }
    return 0;
}

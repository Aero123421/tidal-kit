//! Bounded cell-space visibility for an image underneath later widgets.
//! No pixel copies, grid-sized masks, or per-frame allocation.
const std = @import("std");
const core = @import("core.zig");

pub const limit = 16;
pub const Storage = [limit]core.Rect;

/// Merge runs with identical edges on consecutive rows. The result contains
/// disjoint visible rectangles relative to c. Null requests cell fallback
/// for fragmented masks. A completely covered pane returns an empty slice.
/// Never change the grid until the entire mask has been classified.
pub fn split(c: core.Canvas, marker: core.Cell, storage: *Storage) ?[]const core.Rect {
    var count: usize = 0;
    for (0..c.h) |y| {
        const start = (c.oy + y) * c.grid.w + c.ox;
        const row = c.grid.cells[start..][0..c.w];
        var x: usize = 0;
        while (x < row.len) {
            if (!row[x].eql(marker)) {
                x += 1;
                continue;
            }
            const first = x;
            x += 1;
            while (x < row.len and row[x].eql(marker)) x += 1;
            for (storage[0..count]) |*r| {
                if (r.x == first and r.w == x - first and r.y + r.h == y) {
                    r.h += 1;
                    break;
                }
            } else {
                if (count == limit) return null;
                storage[count] = .{ .x = first, .y = y, .w = x - first, .h = 1 };
                count += 1;
            }
        }
    }
    return storage[0..count];
}

test "all four by four masks cover precisely the visible cells once" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 7, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 4, .h = 4 });
    const marker = core.Cell{ .style = .{ .fg = 3, .attrs = .{ ._pad = 1 } } };
    var storage: Storage = undefined;
    for (0..65536) |mask| {
        for (0..16) |i| grid.cells[(1 + i / 4) * grid.w + 2 + i % 4] =
            if (mask >> @intCast(i) & 1 == 1) marker else .{};
        const rects = split(c, marker, &storage).?;
        var rebuilt: u16 = 0;
        for (rects) |r| {
            try t.expect(r.w > 0 and r.h > 0 and r.x + r.w <= 4 and r.y + r.h <= 4);
            for (r.y..r.y + r.h) |y| for (r.x..r.x + r.w) |x| {
                const bit = @as(u16, 1) << @intCast(4 * y + x);
                try t.expect(rebuilt & bit == 0);
                rebuilt |= bit;
            };
        }
        try t.expectEqual(mask, rebuilt);
        if (mask == 65535) try t.expectEqual(1, rects.len);
    }
}

test "a fragmentation overflow leaves every marker for the cell renderer" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, limit * 2 + 1, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const marker = core.Cell{ .style = .{ .fg = 2, .attrs = .{ ._pad = 1 } } };
    for (0..limit + 1) |i| c.fill(.{ .x = i * 2, .w = 1, .h = 2 }, ' ', marker.style);
    var storage: Storage = undefined;
    try t.expect(split(c, marker, &storage) == null);
    for (0..c.w) |x| try t.expect(c.get(x, 1).eql(marker) == (x % 2 == 0));
    const exact = split(c.view(.{ .w = c.w - 1, .h = c.h }), marker, &storage).?;
    try t.expectEqual(limit, exact.len);
    for (exact) |r| try t.expectEqual(2, r.h);
}

/// The presenter can be used independently. Validate before writing anything.
pub fn valid(parts: []const core.Rect, cols: usize, rows: usize) bool {
    if (parts.len > limit) return false;
    for (parts, 0..) |r, i| {
        if (r.w == 0 or r.h == 0 or r.w > cols -| r.x or r.h > rows -| r.y) return false;
        for (parts[0..i]) |other| {
            const clip = other.intersect(r);
            if (clip.w != 0 and clip.h != 0) return false;
        }
    }
    return true;
}

pub fn same(a: []const core.Rect, b: []const core.Rect) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| if (!std.meta.eql(left, right)) return false;
    return true;
}

pub fn whole(parts: []const core.Rect, area: core.Rect) bool {
    return parts.len == 1 and parts[0].w == area.w and parts[0].h == area.h;
}

/// Translate a pane's visible rectangles to one tile's local coordinates.
/// A full pane has no input cuts. A covered tile has no output pieces.
/// Collapse a partition covering the entire tile into a single placement.
pub fn tile(area: core.Rect, visible: []const core.Rect, out: *Storage) []const core.Rect {
    var cells: usize = 0;
    var n: usize = 0;
    for (visible) |r| {
        const clip = area.intersect(r);
        if (clip.w == 0 or clip.h == 0) continue;
        out[n] = .{ .x = clip.x - area.x, .y = clip.y - area.y, .w = clip.w, .h = clip.h };
        cells += clip.w * clip.h;
        n += 1;
    }
    if (visible.len == 0 or cells == area.w * area.h) {
        out[0] = .{ .w = area.w, .h = area.h };
        return out[0..1];
    }
    return out[0..n];
}

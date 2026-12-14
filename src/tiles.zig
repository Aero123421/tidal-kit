//! Row-major layout for a virtual grid of cards or thumbnails. A page
//! describes only the visible window. Layout, lookup, hit testing and key
//! movement each take constant space and time regardless of item count.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const Rect = core.Rect;
const limit = core.Grid.max_axis;
const Tiles = @This();

area: Rect,
count: usize,
/// Visible item range [first, end). All indices refer to the host's data.
first: usize,
end: usize,
/// Capacity stays constant when filtering items or visiting a short last row.
columns: usize,
rows: usize,
gap_x: usize,
gap_y: usize,

pub const Options = struct {
    min_width: usize,
    min_height: usize,
    gap_x: usize = 0,
    gap_y: usize = 0,
    /// Zero leaves the number of columns or rows unconstrained.
    max_columns: usize = 0,
    max_rows: usize = 0,
    /// Start from the row containing this item, clamped to the last page.
    first: usize = 0,
    /// Scroll the fewest additional rows needed to show this item.
    reveal: ?usize = null,
};

fn fit(length: usize, minimum: usize, gap: usize, maximum: usize) usize {
    const slots = (length + gap) / (std.math.clamp(minimum, 1, limit) + gap);
    return @max(1, if (maximum == 0) slots else @min(slots, maximum));
}

/// Bounds use absolute cells, clipped to the grid's maximum coordinate space.
/// Keep the returned first index for the next layout, even if the number of
/// columns changes. On an empty surface preserve the previous anchor in the
/// caller. A nonempty surface always has at least one slot.
pub fn init(bounds: Rect, count: usize, opts: Options) Tiles {
    const area = bounds.intersect(.{ .w = limit, .h = limit });
    var result = Tiles{
        .area = area,
        .count = count,
        .first = 0,
        .end = 0,
        .columns = 0,
        .rows = 0,
        .gap_x = @min(limit, opts.gap_x),
        .gap_y = @min(limit, opts.gap_y),
    };
    if (area.w == 0 or area.h == 0) return result;
    const columns = fit(area.w, opts.min_width, result.gap_x, opts.max_columns);
    const rows = fit(area.h, opts.min_height, result.gap_y, opts.max_rows);
    result.columns = columns;
    result.rows = rows;
    if (count == 0) return result;
    // Keep the last row number rather than rounding count up. This also
    // works when the item count is the largest representable index.
    const last = (count - 1) / columns;
    var top = @min(opts.first / columns, last -| (rows - 1));
    if (opts.reveal) |item| {
        const row = @min(item, count - 1) / columns;
        top = std.math.clamp(top, row -| (rows - 1), row);
    }
    result.first = top * columns;
    result.end = @min(count, result.first +| columns * rows);
    return result;
}

const Span = struct { start: usize, size: usize };

// Include a virtual trailing gap so the last tile ends exactly at the
// edge. Use cumulative rounding to share leftover cells between tiles.
fn span(length: usize, gap: usize, n: usize, slot: usize) Span {
    const padded = length + gap;
    const start = padded * slot / n;
    return .{ .start = start, .size = padded * (slot + 1) / n - gap - start };
}

/// Full rectangle for a visible item, in the same space as area.
pub fn rect(self: Tiles, index: usize) ?Rect {
    if (index < self.first or index >= self.end) return null;
    const at = index - self.first;
    const x = span(self.area.w, self.gap_x, self.columns, at % self.columns);
    const y = span(self.area.h, self.gap_y, self.rows, at / self.columns);
    return .{ .x = self.area.x + x.start, .y = self.area.y + y.start, .w = x.size, .h = y.size };
}

fn slotAt(length: usize, gap: usize, n: usize, offset: usize) ?usize {
    if (offset >= length) return null;
    // Last boundary <= offset, including uneven columns. Reject the gap.
    const slot = ((offset + 1) * n - 1) / (length + gap);
    if (offset >= (slot + 1) * (length + gap) / n - gap) return null;
    return slot;
}

/// Absolute pointer coordinates. Gutters and unused slots do not hit an item.
pub fn hit(self: Tiles, x: usize, y: usize) ?usize {
    if (self.first == self.end or x < self.area.x or y < self.area.y) return null;
    const col = slotAt(self.area.w, self.gap_x, self.columns, x - self.area.x) orelse return null;
    const row = slotAt(self.area.h, self.gap_y, self.rows, y - self.area.y) orelse return null;
    const offset = row * self.columns + col;
    return if (offset < self.end - self.first) self.first + offset else null;
}

/// Keyboard movement in the whole data set. The index need not currently
/// be visible. Pass the new index to reveal on the next draw. No wrapping.
pub fn step(self: Tiles, index: usize, code: input.Code) ?usize {
    if (index >= self.count or self.columns == 0) return null;
    const col = index % self.columns;
    const row = index / self.columns;
    const last = (self.count - 1) / self.columns;
    const next = switch (code) {
        .home => 0,
        .end => self.count - 1,
        .left => if (col > 0) index - 1 else return null,
        .right => if (col + 1 < self.columns and index + 1 < self.count) index + 1 else return null,
        .up, .down, .page_up, .page_down => blk: {
            const delta = if (code == .up or code == .down) 1 else self.rows;
            const dest = if (code == .up or code == .page_up) row -| delta else @min(last, row +| delta);
            break :blk @min(dest * self.columns +| col, self.count - 1);
        },
        else => return null,
    };
    return if (next == index) null else next;
}

test "resize keeps the selected item on screen without moving all rows" {
    const t = std.testing;
    var opts = Options{ .min_width = 10, .min_height = 3, .gap_x = 2, .gap_y = 1, .first = 15, .reveal = 20 };
    const wide = init(.{ .x = 3, .y = 2, .w = 35, .h = 7 }, 45, opts);
    try t.expect(wide.columns == 3 and wide.rows == 2 and wide.first == 15 and wide.end == 21);
    try t.expectEqual(Rect{ .x = 27, .y = 6, .w = 11, .h = 3 }, wide.rect(20).?);
    try t.expect(wide.hit(26, 6) == null and wide.hit(27, 5) == null and wide.hit(37, 8) == 20);
    const small = init(.{ .w = 9, .h = 1 }, 45, opts);
    try t.expect(small.first == 20 and small.end == 21 and small.columns == 1);
    try t.expectEqual(Rect{ .w = 9, .h = 1 }, small.rect(20).?);
    opts.first = small.first;
    const back = init(wide.area, 45, opts);
    try t.expect(back.first == 18 and back.rect(20) != null);
    opts.max_columns = 2;
    opts.max_rows = 1;
    const capped = init(wide.area, 3, opts);
    try t.expect(capped.columns == 2 and capped.rows == 1 and capped.first == 2 and capped.end == 3);
    try t.expect(capped.hit(37, 8) == null and capped.hit(3, 2) == 2);
}

test "step across pages, stop at edges, clamp a short final row" {
    const t = std.testing;
    const p = init(.{ .w = 30, .h = 10 }, 11, .{ .min_width = 10, .min_height = 5 });
    try t.expect(p.step(2, .right) == null and p.step(3, .left) == null);
    try t.expect(p.step(4, .left) == 3 and p.step(4, .right) == 5);
    try t.expect(p.step(2, .up) == null and p.step(10, .down) == null);
    try t.expect(p.step(2, .page_down) == 8 and p.step(8, .page_up) == 2);
    try t.expect(p.step(8, .down) == 10 and p.step(5, .page_down) == 10);
    try t.expect(p.step(10, .page_up) == 4 and p.step(4, .page_up) == 1);
    try t.expect(p.step(0, .end) == 10 and p.step(10, .home) == 0);
    try t.expect(p.step(11, .home) == null and p.step(0, .home) == null and p.step(0, .tab) == null);
    try t.expect(init(.{}, 11, .{ .min_width = 1, .min_height = 1 }).step(1, .right) == null);
}

test "axes and item counts at integer limits" {
    const t = std.testing;
    const max = std.math.maxInt(usize);
    const p = init(.{ .w = max, .h = max }, max, .{ .min_width = 1, .min_height = 1, .first = max });
    try t.expect(p.area.w == limit and p.area.h == limit and p.end == max);
    try t.expect(p.rect(max) == null and p.rect(max - 1).?.x == limit - 2);
    try t.expect(p.hit(limit - 1, limit - 1) == null and p.hit(limit - 2, limit - 1) == max - 1);
    try t.expect(p.step(max - limit - 1, .page_down) == max - 1);
    try t.expect(p.step(max - 1, .right) == null and p.step(max - 1, .down) == null);
    const one = init(p.area, max, .{ .min_width = max, .min_height = 0, .gap_y = max, .reveal = max });
    try t.expect(one.first == max - 1 and one.end == max);
    try t.expect(one.hit(max, 0) == null and one.step(max - 1, .page_down) == null);
    try t.expectEqual(p.area, one.rect(max - 1).?);
    const empty = init(.{ .x = max, .w = max, .h = 1 }, max, .{ .min_width = 1, .min_height = 1 });
    try t.expect(empty.columns == 0 and empty.end == 0 and empty.hit(max, 0) == null);
}

test "every occupied cell maps back to its unique item through uneven spacing" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(0xab1e560);
    const random = prng.random();
    for (0..3000) |_| {
        const area = Rect{ .x = random.int(u3), .y = random.int(u3), .w = random.int(u5), .h = random.int(u4) };
        const count = if (random.boolean()) @as(usize, random.int(u8)) else std.math.maxInt(usize);
        const reveal = if (random.boolean()) random.int(usize) else null;
        const p = init(area, count, .{
            .min_width = 1 + @as(usize, random.int(u3)),
            .min_height = 1 + @as(usize, random.int(u2)),
            .max_columns = if (random.boolean()) 0 else random.int(u3),
            .max_rows = if (random.boolean()) 0 else random.int(u2),
            .gap_x = random.int(u2),
            .gap_y = random.int(u2),
            .first = random.int(usize),
            .reveal = reveal,
        });
        if (area.w != 0 and area.h != 0 and count != 0) {
            try t.expect(p.first < p.end and p.end <= count and p.first % p.columns == 0);
            if (reveal) |item| try t.expect(p.rect(@min(item, count - 1)) != null);
        }
        var expected = [_]?usize{null} ** (32 * 16);
        for (p.first..p.end) |i| {
            const cell = p.rect(i).?;
            try t.expect(cell.w > 0 and cell.h > 0);
            try t.expectEqual(cell, cell.intersect(area));
            for (cell.y..cell.y + cell.h) |y| {
                for (cell.x..cell.x + cell.w) |x| {
                    const offset = (y - area.y) * 32 + (x - area.x);
                    try t.expect(expected[offset] == null);
                    expected[offset] = i;
                }
            }
        }
        for (0..area.h + 1) |y| {
            for (0..area.w + 1) |x| try t.expectEqual(expected[y * 32 + x], p.hit(area.x + x, area.y + y));
        }
    }
}

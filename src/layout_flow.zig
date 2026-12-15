//! Greedy packing of already measured controls. The view tree and portable
//! layout share line breaks, line heights, alignment and gap compaction.
const core = @import("core.zig");
const Rect = core.Rect;
const limit = core.Grid.max_axis;
pub const capacity = @import("arrange.zig").capacity;

pub const Options = struct {
    gap: usize = 1,
    /// Preferred space between lines. Shrinks before clipping rows.
    row_gap: usize = 0,
    /// Position each line independently.
    alignment: @import("widgets.zig").Align = .left,
};

pub const Item = struct {
    width: usize,
    height: usize = 1,
};

pub const Result = struct {
    rects: [capacity]Rect = @splat(.{}),
    count: usize,
    /// Occupied height in cells, including the actual gaps between lines.
    height: usize = 0,
    /// Visible lines and items include partially clipped ones.
    lines: usize = 0,
    shown: usize = 0,
    row_gap: usize = 0,

    /// Absolute rectangles in input order. Hidden items get a zero rectangle.
    pub fn items(self: *const Result) []const Rect {
        return self.rects[0..self.count];
    }

    pub fn hit(self: *const Result, x: usize, y: usize) ?usize {
        for (self.items(), 0..) |r, i| {
            if (x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h) return i;
        }
        return null;
    }
};

// Keep child indices so a scrolling view can select a window of complete
// lines. Non-scrolling callers stop as soon as the next line is invisible.
pub const Rows = struct {
    starts: [capacity + 1]u8 = undefined,
    heights: [capacity]usize = undefined,
    widths: [capacity]u16 = undefined,
    count: usize = 0,
    top: usize = 0,

    /// Positive, pre-clamped item size. Return the unaligned column.
    pub fn append(self: *Rows, i: usize, w: usize, h: usize, width: usize, gap: usize) usize {
        const x = if (self.count == 0) 0 else @as(usize, self.widths[self.count - 1]) +| gap;
        if (x == 0 or x > width - w) {
            const line = self.count;
            self.starts[line] = if (line == 0) 0 else @intCast(i);
            if (line != 0) self.top += self.heights[line - 1];
            self.heights[line] = h;
            self.widths[line] = @intCast(w);
            self.count += 1;
            return 0;
        }
        const line = self.count - 1;
        self.heights[line] = @max(self.heights[line], h);
        self.widths[line] = @intCast(x + w);
        return x;
    }

    pub fn finish(self: *Rows, count: usize, height: usize, preferred: usize) struct { height: usize, gap: usize } {
        self.starts[self.count] = @intCast(count);
        if (self.count == 0) return .{ .height = 0, .gap = 0 };
        const rows = @min(height, self.top + self.heights[self.count - 1]);
        const breaks = self.count - 1;
        const gap = if (breaks == 0) 0 else @min(preferred, (height - rows) / breaks);
        return .{ .height = rows + gap * breaks, .gap = gap };
    }

    pub fn offset(self: *const Rows, line: usize, width: usize, options: Options) usize {
        const spare = width - self.widths[line];
        return switch (options.alignment) {
            .left => 0,
            .center => spare / 2,
            .right => spare,
        };
    }
};

/// Wrap 1..64 items in declaration order, top-aligned on each line. Zero
/// dimensions omit an item and its gap. An overwide item fills its own line.
/// Bounds, sizes and gaps must fit within the grid's 8192-cell axis limit.
pub fn flow(bounds: Rect, options: Options, items: []const Item) error{ InvalidBounds, InvalidGap, InvalidSize, InvalidCount }!Result {
    if (items.len == 0 or items.len > capacity) return error.InvalidCount;
    if (bounds.x > limit or bounds.y > limit or bounds.w > limit - bounds.x or bounds.h > limit - bounds.y)
        return error.InvalidBounds;
    if (options.gap > limit or options.row_gap > limit) return error.InvalidGap;
    for (items) |item| if (item.width > limit or item.height > limit) return error.InvalidSize;

    var result = Result{ .count = items.len };
    var rows = Rows{};
    for (items, 0..) |item, i| {
        const w = @min(bounds.w, item.width);
        const h = @min(bounds.h, item.height);
        if (w == 0 or h == 0) continue;
        const x = rows.append(i, w, h, bounds.w, options.gap);
        if (rows.top >= bounds.h) break;
        result.rects[i] = .{ .x = x, .w = w, .h = @min(h, bounds.h - rows.top) };
        result.shown += 1;
        result.lines = rows.count;
    }
    const measure = rows.finish(items.len, bounds.h, options.row_gap);
    result.height = measure.height;
    result.row_gap = measure.gap;
    var y = bounds.y;
    for (0..result.lines) |line| {
        const dx = bounds.x + rows.offset(line, bounds.w, options);
        for (result.rects[rows.starts[line]..rows.starts[line + 1]]) |*r| {
            if (r.w == 0) continue;
            r.x += dx;
            r.y = y;
        }
        y += rows.heights[line] + measure.gap;
    }
    return result;
}

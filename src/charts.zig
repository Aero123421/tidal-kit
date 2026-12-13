//! Draw paired magnitudes around one horizontal axis. No retained model,
//! allocation or terminal I/O. The returned geometry supports hit testing.
const std = @import("std");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const Canvas = core.Canvas;
const Color = core.Color;
const Rect = core.Rect;

/// Both values are unsigned magnitudes, e.g. lines added and lines removed.
pub const Bar = struct {
    up: usize = 0,
    down: usize = 0,
    muted: bool = false,
};

pub const Scale = enum {
    linear,
    logarithmic,

    fn measure(self: Scale, n: usize) f64 {
        const v: f64 = @floatFromInt(n);
        return if (self == .linear) v else @log2(1 + v);
    }
};

pub const Options = struct {
    theme: widgets.Theme = widgets.Theme.dusk,
    up: Color = 0x72e5bc,
    down: Color = 0xff9195,
    /// A source index, not a screen column.
    selected: ?usize = null,
    scale: Scale = .linear,
    /// Use explicit glyphs for both directions when color is unavailable.
    monochrome: bool = false,
};

pub const Range = struct { first: usize, end: usize };

pub const Plot = struct {
    area: Rect = .{},
    count: usize = 0,
    columns: usize = 0,
    /// Absolute grid row of the horizontal axis.
    axis: usize = 0,
    /// Largest displayed totals, after grouping.
    peak_up: usize = 0,
    peak_down: usize = 0,

    /// Build hit regions for a clipped grid area. Invalid dimensions
    /// produce an empty plot, matching a hidden view.
    pub fn init(area: Rect, count: usize) Plot {
        if (area.x +| area.w > core.Grid.max_axis or area.y +| area.h > core.Grid.max_axis or
            area.w * area.h > core.Grid.max_cells) return .{};
        return .{ .area = area, .count = count, .columns = if (area.h == 0) 0 else @min(area.w, count) };
    }

    fn range(self: Plot, i: usize) Range {
        const ratio = self.count / self.columns;
        const extra = self.count % self.columns;
        const first = i * ratio + @min(i, extra);
        return .{ .first = first, .end = first + ratio + @as(usize, @intFromBool(i < extra)) };
    }

    /// Half-open source range under an absolute grid coordinate. Adjacent
    /// columns are combined when there are more values than cells.
    pub fn at(self: Plot, x: usize, y: usize) ?Range {
        const a = self.area;
        if (self.columns == 0 or x < a.x or y < a.y or x - a.x >= a.w or y - a.y >= a.h) return null;
        return self.range(((x - a.x + 1) * self.columns - 1) / a.w);
    }

    /// Absolute rectangle occupied by a source item, including the gap
    /// after a wide bar. Overfull columns share the same hit target.
    pub fn band(self: Plot, index: usize) ?Rect {
        if (index >= self.count or self.columns == 0) return null;
        const ratio = self.count / self.columns;
        const extra = self.count % self.columns;
        const large = extra * ratio + extra;
        const i = if (index < large) index / (ratio + 1) else extra + (index - large) / ratio;
        const x = i * self.area.w / self.columns;
        return .{ .x = self.area.x + x, .y = self.area.y, .w = (i + 1) * self.area.w / self.columns - x, .h = self.area.h };
    }
};

fn aggregate(bars: anytype, indices: Range, comptime read: fn (@TypeOf(bars[0])) Bar) Bar {
    var result = Bar{ .muted = true };
    for (bars[indices.first..indices.end]) |raw| {
        const bar = read(raw);
        result.up +|= bar.up;
        result.down +|= bar.down;
        result.muted = result.muted and bar.muted;
    }
    return result;
}

/// Same scale for both directions. A nonzero sample always occupies at
/// least one eighth of a cell when its side has room. A single row still
/// provides an axis with a selection marker and hit targets.
pub fn divergingBars(c: Canvas, bars: []const Bar, opts: Options) Plot {
    return divergingBarsFrom(c, bars, opts, identity);
}

fn identity(bar: Bar) Bar {
    return bar;
}

/// Draw a slice of application records without allocating an intermediate
/// bar array. The reader must return the same sample on both passes.
pub fn divergingBarsFrom(c: Canvas, bars: anytype, opts: Options, comptime read: fn (@TypeOf(bars[0])) Bar) Plot {
    const Reader = struct {
        fn sum(values: @TypeOf(bars), indices: Range) Bar {
            return aggregate(values, indices, read);
        }
    };
    return divergingRanges(c, bars.len, opts, bars, Reader.sum);
}

/// Query an index once per visible column on each of two passes.
/// Return the combined magnitudes over [first, end). A caller with prefix
/// totals can plot millions of records in time proportional to the width.
/// The range reported by Plot.at is exactly the one supplied here.
pub fn divergingRanges(c: Canvas, count: usize, opts: Options, ctx: anytype, comptime read: fn (@TypeOf(ctx), Range) Bar) Plot {
    c.clear(opts.theme.normal());
    var plot = Plot.init(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h }, count);
    if (plot.columns == 0) return plot;
    for (0..plot.columns) |i| {
        const sample = read(ctx, plot.range(i));
        plot.peak_up = @max(plot.peak_up, sample.up);
        plot.peak_down = @max(plot.peak_down, sample.down);
    }
    const up = opts.scale.measure(plot.peak_up);
    const down = opts.scale.measure(plot.peak_down);
    const rows = c.h - 1;
    var axis = if (up + down > 0)
        @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(rows)) * up / (up + down))))
    else
        rows / 2;
    if (up > 0 and down > 0 and rows >= 2) axis = std.math.clamp(axis, 1, rows - 1);
    plot.axis = c.oy + axis;
    const units = @min(factor(axis, up), factor(rows - axis, down));
    const t = opts.theme;
    c.fill(.{ .y = axis, .w = c.w, .h = 1 }, '─', .{ .fg = t.edge, .bg = t.bg });
    for (0..plot.columns) |i| {
        const indices = plot.range(i);
        const bar = read(ctx, indices);
        const b = plot.band(indices.first).?;
        const x = b.x - c.ox;
        const w = b.w - @intFromBool(b.w >= 3);
        const active = if (opts.selected) |index| index >= indices.first and index < indices.end else false;
        const bg = if (active) t.selected else t.bg;
        if (active) c.fill(.{ .x = x, .w = w, .h = c.h }, ' ', .{ .bg = bg });
        const col = c.view(.{ .x = x, .w = w, .h = c.h });
        const center = (w - 1) / 2;
        const muted = bar.muted and !active;
        if (active or bar.muted or bar.up +| bar.down == 0) {
            col.fill(.{ .y = axis, .w = w, .h = 1 }, '─', .{ .fg = if (active) t.accent else t.edge, .bg = bg });
            col.put(center, axis, if (active) '◆' else if (bar.muted) 'x' else '·', .{
                .fg = if (active) t.accent else t.muted,
                .bg = bg,
                .attrs = .{ .bold = active },
            });
        }
        // Adjacent two-cell bars have no gap. A short tick on the axis
        // keeps equal-height neighbors distinguishable without splitting them.
        if (c.w / plot.columns == 2 and !active and !bar.muted and bar.up +| bar.down != 0)
            col.put(0, axis, '┼', .{ .fg = core.mix(t.edge, t.muted, 0.4), .bg = bg });
        if (active and w >= 3) {
            for (0..c.h) |y| {
                if (y != axis) col.put(center, y, '│', .{ .fg = core.mix(t.accent, bg, 0.5), .bg = bg });
            }
        }
        for ([_]usize{ bar.up, bar.down }, 0..) |value, direction| {
            if (value == 0) continue;
            const below = direction == 1;
            const space = if (below) rows - axis else axis;
            if (space == 0) continue;
            const extent: usize = @intFromFloat(@round(opts.scale.measure(value) * units));
            const amount = std.math.clamp(extent, 1, space * 8);
            const tint = if (below) opts.down else opts.up;
            const tip = if (muted) core.mix(tint, bg, 0.62) else tint;
            for (0..(amount + 7) / 8) |j| {
                const y = if (below) axis + j + 1 else axis - j - 1;
                const height: u21 = @intCast(@min(8, amount - 8 * j));
                const top = (j + 1) * 8 >= amount;
                const intensity = @as(f32, @floatFromInt(j * 8)) / @as(f32, @floatFromInt(amount));
                const fg = if (top) (if (active) t.accent else tip) else core.mix(bg, tip, 0.28 + intensity * 0.55);
                // There is no upper three-eighths glyph. Reverse the two
                // paints and use the lower five-eighths block instead.
                const invert = below and height != 8 and !opts.monochrome;
                const cp = if (opts.monochrome and below and height != 8)
                    @as(u21, '▀')
                else if (invert)
                    '█' - height
                else
                    '▁' + height - 1;
                col.fill(.{ .y = y, .w = w, .h = 1 }, cp, .{
                    .fg = if (invert) bg else fg,
                    .bg = if (invert) fg else bg,
                    .attrs = .{ .bold = active },
                });
                if (active and w >= 3 and !top) col.put(center, y, '│', .{ .fg = t.accent, .bg = fg });
            }
        }
    }
    return plot;
}

fn factor(rows: usize, max: f64) f64 {
    return if (max == 0 or rows == 0) std.math.inf(f64) else @as(f64, @floatFromInt(rows * 8)) / max;
}

test "every source item has a hit target after grouping, offset and resizes" {
    const t = std.testing;
    var g = try core.Grid.init(t.allocator, 91, 20);
    defer g.deinit();
    const data = [_]Bar{ .{ .up = 7 }, .{ .up = 8, .down = 20 }, .{ .down = 2, .muted = true }, .{}, .{ .up = 12 }, .{ .down = 2 }, .{ .down = 2 } };
    for (0..88) |w| {
        const c = g.canvas().view(.{ .x = 3, .y = 1, .w = w, .h = w % 18 });
        const plot = divergingBars(c, &data, .{ .selected = 3, .monochrome = w % 2 == 1 });
        try t.expect(plot.at(2, 2) == null and plot.at(3 + w, 2) == null);
        try t.expect(plot.at(3, 0) == null and plot.at(3, c.h + 1) == null);
        if (c.h == 0 or w == 0) {
            try t.expect(plot.band(3) == null);
            continue;
        }
        try t.expect(plot.axis >= 1 and plot.axis <= c.h);
        for (0..data.len) |i| {
            const b = plot.band(i).?;
            try t.expect(b.w != 0);
            for (b.x..b.x + b.w) |x| {
                const range = plot.at(x, plot.axis).?;
                try t.expect(range.first <= i and i < range.end);
            }
        }
        const selected = plot.band(3).?;
        try t.expect(g.canvas().get(selected.x + (selected.w - 1 - @as(usize, @intFromBool(selected.w >= 3))) / 2, plot.axis).cp == '◆');
    }
}

test "shared scale, saturation, binary-only data and full block directions" {
    const t = std.testing;
    var g = try core.Grid.init(t.allocator, 12, 10);
    defer g.deinit();
    const c = g.canvas();
    const opts = Options{};
    const plot = divergingBars(c, &.{ .{ .up = 8, .down = 1 }, .{ .up = 2 }, .{} }, opts);
    try t.expectEqual(8, plot.axis);
    try t.expectEqual('█', c.get(0, 0).cp);
    try t.expectEqual('█', c.get(0, 9).cp);
    try t.expectEqual(opts.up, c.get(0, 0).style.fg);
    try t.expectEqual(opts.down, c.get(0, 9).style.fg);
    try t.expectEqual('·', c.get(9, 8).cp);
    const half = divergingBars(c, &.{ .{ .up = 10, .down = 5 }, .{ .down = 2 } }, opts);
    try t.expectEqual(6, half.axis);
    try t.expectEqual(opts.down, c.get(6, 8).style.bg);
    try t.expectEqual('▆', c.get(6, 8).cp);
    const narrow = c.view(.{ .w = 1, .h = 5 });
    const max = std.math.maxInt(usize);
    try t.expect(Plot.init(.{ .w = max, .h = 1 }, 2).band(1) == null);
    try t.expect(Plot.init(.{ .x = max, .w = 2, .h = 1 }, 2).at(max, 0) == null);
    try t.expectEqual(0, Plot.init(.{ .w = 1, .h = 1 }, max).band(max - 1).?.x);
    const large = divergingBars(narrow, &.{ .{ .up = max, .down = 1 }, .{ .up = max } }, .{ .scale = .logarithmic });
    try t.expectEqual(max, large.peak_up);
    try t.expectEqual(1, large.peak_down);
    const mono = divergingBars(c, &.{ .{ .down = 9 }, .{ .down = 4 } }, .{ .monochrome = true });
    try t.expectEqual(0, mono.axis);
    for (1..10) |y| try t.expectEqual('█', c.get(0, y).cp);
    try t.expectEqual(0, divergingBars(c, &.{}, opts).columns);
    try t.expectEqual(4, divergingBars(c, &.{.{}}, opts).axis);
}

test "a range source reads two summaries per column regardless of record count" {
    const Reader = struct {
        ranges: [26]Range = undefined,
        calls: usize = 0,
        fn read(self: *@This(), items: Range) Bar {
            self.ranges[self.calls] = items;
            self.calls += 1;
            return .{ .up = items.end - items.first, .down = @intFromBool(items.first == 0) };
        }
    };
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 20, 8);
    defer grid.deinit();
    var reader = Reader{};
    const c = grid.canvas().view(.{ .x = 1, .y = 2, .w = 13, .h = 5 });
    const plot = divergingRanges(c, std.math.maxInt(usize), .{}, &reader, Reader.read);
    try t.expectEqual(26, reader.calls);
    var first: usize = 0;
    for (0..13) |i| {
        const bucket = plot.at(i + 1, plot.axis).?;
        try t.expectEqual(bucket, reader.ranges[i]);
        try t.expectEqual(bucket, reader.ranges[i + 13]);
        try t.expectEqual(first, bucket.first);
        first = bucket.end;
    }
    try t.expectEqual(std.math.maxInt(usize), first);
    _ = divergingRanges(c, 0, .{}, &reader, Reader.read);
    try t.expectEqual(26, reader.calls);
}

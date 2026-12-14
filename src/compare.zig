//! Exact comparisons of two borrowed RGB images aligned at their top left.
//! The lightest entry point is Pair.measure(). Index also locates changes
//! without a per-pixel mask or an allocation. Thresholds reuses one scan for
//! many tolerance settings. All coordinates are zero-based.
const std = @import("std");
const core = @import("core.zig");
const image = @import("image.zig");
const Color = core.Color;
const Rect = core.Rect;
pub const Point = image.Viewport.Pixel;

pub const Sample = struct {
    before: ?Color,
    after: ?Color,

    /// Largest absolute channel difference, or null without a common pixel.
    pub fn delta(s: Sample) ?u8 {
        const a = s.before orelse return null;
        const b = s.after orelse return null;
        return @max(distance(@truncate(a), @truncate(b)), distance(@truncate(a >> 8), @truncate(b >> 8)), distance(@truncate(a >> 16), @truncate(b >> 16)));
    }

    pub fn changed(s: Sample, threshold: u8) bool {
        const d = s.delta() orelse return s.before != s.after;
        return d > threshold;
    }

    fn distance(a: u8, b: u8) u8 {
        return @max(a, b) - @min(a, b);
    }
};

pub const Stats = struct {
    /// Number of source coordinates present in at least one image.
    pixels: usize = 0,
    /// Includes the unpaired pixels, regardless of threshold.
    changed: usize = 0,
    unpaired: usize = 0,
    /// Maximum absolute channel difference over common coordinates only.
    max_delta: u8 = 0,
    /// Smallest half-open rectangle containing all changes.
    bounds: ?Rect = null,
};

pub const Pair = struct {
    before: image.Image,
    after: image.Image,

    pub fn size(p: Pair) image.Viewport.Size {
        return .{ .w = @max(p.before.w, p.after.w), .h = @max(p.before.h, p.after.h) };
    }

    pub fn sample(p: Pair, x: usize, y: usize) Sample {
        return .{
            .before = if (x < p.before.w and y < p.before.h) p.before.pixel(x, y) else null,
            .after = if (x < p.after.w and y < p.after.h) p.after.pixel(x, y) else null,
        };
    }

    /// Compare complete images without allocating, scaling or color conversion.
    /// A common pixel changes iff at least one channel differs by more than
    /// threshold. Missing rows and columns are always changes.
    pub fn measure(p: Pair, threshold: u8) Stats {
        return p.scan(threshold, null);
    }

    // Specialize the optional output so measure and Index pay no cost
    // for the histogram and per-tile maxima used by Thresholds.
    fn scan(p: Pair, threshold: u8, output: anytype) Stats {
        const common_w = @min(p.before.w, p.after.w);
        const common_h = @min(p.before.h, p.after.h);
        const pixels = p.before.w * p.before.h + p.after.w * p.after.h - common_w * common_h;
        var stats = Stats{ .pixels = pixels, .unpaired = pixels - common_w * common_h };
        const extent = p.size();
        var x0 = extent.w;
        var y0 = extent.h;
        var x1: usize = 0;
        var y1: usize = 0;
        for (0..extent.h) |y| {
            const w = if (y >= p.before.h) p.after.w else if (y >= p.after.h) p.before.w else extent.w;
            var start: usize = 0;
            if (y < common_h) {
                const a = p.before.bytes[y * p.before.w * 3 ..][0 .. common_w * 3];
                const b = p.after.bytes[y * p.after.w * 3 ..][0 .. common_w * 3];
                if (std.mem.eql(u8, a, b)) start = common_w;
            }
            for (start..w) |x| {
                var delta: u16 = 256; // Unpaired pixels exceed every u8 threshold.
                if (x < common_w and y < common_h) {
                    const d = p.sample(x, y).delta().?;
                    stats.max_delta = @max(stats.max_delta, d);
                    if (d <= threshold) continue;
                    delta = d;
                }
                stats.changed += 1;
                x0 = @min(x0, x);
                x1 = @max(x1, x + 1);
                y0 = @min(y0, y);
                y1 = y + 1;
                if (@TypeOf(output) == *Tiles) output.set(block(x, y));
                if (@TypeOf(output) == *Thresholds) output.record(x, y, delta);
            }
        }
        if (stats.changed > 0) stats.bounds = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
        return stats;
    }

    /// Render a single row of a diagnostic mask into caller-owned RGB24
    /// storage. Unchanged pixels are dimmed. Extra areas are distinguished
    /// from a change of color, even when the pixel is black.
    pub fn differenceRow(p: Pair, y: usize, threshold: u8, palette: Palette, rgb: []u8) !void {
        if (y >= p.size().h or rgb.len != p.size().w * 3) return error.InvalidRow;
        for (0..p.size().w) |x| {
            const color = palette.color(p.sample(x, y), threshold);
            rgb[x * 3 ..][0..3].* = .{ @truncate(color >> 16), @truncate(color >> 8), @truncate(color) };
        }
    }
};

pub const Palette = struct {
    background: Color = 0x121923,
    unchanged: Color = 0x526174,
    changed: Color = 0xffd54a,
    removed: Color = 0xff607a,
    added: Color = 0x48e4c2,

    pub fn color(p: Palette, sample: Sample, threshold: u8) Color {
        const prior = sample.before orelse return if (sample.after == null) p.background else p.added;
        if (sample.after == null) return p.removed;
        if (sample.changed(threshold)) return p.changed;
        const y = ((prior >> 16) & 255) * 54 + ((prior >> 8) & 255) * 183 + (prior & 255) * 19;
        return core.mix(p.background, p.unchanged, @as(f32, @floatFromInt(y)) / 65280);
    }
};

const side = 32;
const stride = 8192 / side;
const Tiles = std.StaticBitSet(stride * stride);

fn block(x: usize, y: usize) usize {
    return y / side * stride + x / side;
}

/// 8 KiB of change flags, independent of image size. Keep both image byte
/// slices valid and unchanged until done with this index.
pub const Index = struct {
    pair: Pair,
    threshold: u8,
    stats: Stats,
    tiles: Tiles,

    pub fn init(pair: Pair, threshold: u8) Index {
        var tiles = Tiles.initEmpty();
        const stats = pair.scan(threshold, &tiles);
        return .{ .pair = pair, .threshold = threshold, .stats = stats, .tiles = tiles };
    }

    /// Visit one changed source pixel in each 32 × 32 block, in reading
    /// order. Pass null initially. Wrap around, or return null if identical.
    pub fn next(index: *const Index, from: ?Point, reverse: bool) ?Point {
        if (index.stats.changed == 0) return null;
        const extent = index.pair.size();
        const n = ((extent.h + side - 1) / side) * stride;
        var i: usize = if (reverse) 0 else n - 1;
        if (from) |p| {
            if (p.x < extent.w and p.y < extent.h) i = block(p.x, p.y);
        }
        for (0..n) |_| {
            i = if (reverse) (if (i == 0) n else i) - 1 else if (i + 1 == n) 0 else i + 1;
            if (!index.tiles.isSet(i)) continue;
            const left = (i % stride) * side;
            const top = (i / stride) * side;
            for (top..@min(top + side, extent.h)) |y| {
                for (left..@min(left + side, extent.w)) |x| {
                    if (index.pair.sample(x, y).changed(index.threshold)) return .{ .x = x, .y = y };
                }
            }
        }
        return null;
    }
};

/// Reuse a single comparison when adjusting the threshold interactively.
/// Keep both images valid and immutable while using this cache or any Index
/// it returns. The cache owns one allocation of 3 KiB plus two bytes per
/// 32 × 32 tile in the bounding image (at most 131 KiB in total).
pub const Thresholds = struct {
    allocator: std.mem.Allocator,
    pair: Pair,
    stats: Stats,
    columns: usize,
    storage: []align(@alignOf(Bucket)) u8,

    // Each Image has at most 2^24 pixels and axes up to 8192.
    const Bucket = struct {
        count: u32 = 0,
        left: u16 = 8192,
        top: u16 = 8192,
        right: u16 = 0,
        bottom: u16 = 0,

        fn merge(self: *Bucket, other: Bucket) void {
            self.count += other.count;
            self.left = @min(self.left, other.left);
            self.top = @min(self.top, other.top);
            self.right = @max(self.right, other.right);
            self.bottom = @max(self.bottom, other.bottom);
        }
    };
    const header_size = @sizeOf([256]Bucket);

    fn buckets(self: *const Thresholds) *[256]Bucket {
        return std.mem.bytesAsValue([256]Bucket, self.storage[0..header_size]);
    }

    fn maxima(self: *const Thresholds) []u16 {
        return std.mem.bytesAsSlice(u16, self.storage[header_size..]);
    }

    /// One linear pass over the images plus initialization of the tile grid.
    pub fn init(allocator: std.mem.Allocator, pair: Pair) !Thresholds {
        const size = pair.size();
        const columns = (size.w + side - 1) / side;
        const rows = (size.h + side - 1) / side;
        var self = Thresholds{
            .allocator = allocator,
            .pair = pair,
            .stats = undefined,
            .columns = columns,
            .storage = try allocator.alignedAlloc(u8, @alignOf(Bucket), header_size + columns * rows * @sizeOf(u16)),
        };
        const histogram = self.buckets();
        @memset(histogram, .{});
        @memset(self.maxima(), 0);
        self.stats = pair.scan(0, &self);
        // Bucket d - 1 initially holds exactly delta d. Fold backwards so
        // bucket t describes every pixel with delta strictly above t.
        var i: usize = 255;
        while (i > 0) : (i -= 1) histogram[i - 1].merge(histogram[i]);
        return self;
    }

    pub fn deinit(self: *Thresholds) void {
        self.allocator.free(self.storage);
        self.* = undefined;
    }

    fn record(self: *Thresholds, x: usize, y: usize, delta: u16) void {
        const peak = &self.maxima()[y / side * self.columns + x / side];
        peak.* = @max(peak.*, delta);
        self.buckets()[delta - 1].merge(.{
            .count = 1,
            .left = @intCast(x),
            .top = @intCast(y),
            .right = @intCast(x + 1),
            .bottom = @intCast(y + 1),
        });
    }

    /// O(number of tiles), without allocation or reading image bytes.
    /// The returned Index is independent of this cache and may outlive it.
    pub fn index(self: *const Thresholds, threshold: u8) Index {
        const bucket = self.buckets()[threshold];
        var stats = self.stats;
        stats.changed = bucket.count;
        stats.bounds = if (bucket.count == 0) null else .{
            .x = bucket.left,
            .y = bucket.top,
            .w = bucket.right - bucket.left,
            .h = bucket.bottom - bucket.top,
        };
        var tiles = Tiles.initEmpty();
        if (stats.changed != 0) {
            var rows = std.mem.window(u16, self.maxima(), self.columns, self.columns);
            var start: usize = 0;
            while (rows.next()) |row| : (start += stride) {
                for (row, 0..) |peak, x| {
                    if (peak > threshold) tiles.set(start + x);
                }
            }
        }
        return .{ .pair = self.pair, .threshold = threshold, .stats = stats, .tiles = tiles };
    }
};

const t = std.testing;

test "union area, missing black pixels and threshold boundaries" {
    const pair = Pair{
        .before = try image.Image.init(2, 1, &.{ 0, 20, 25, 0, 0, 0 }),
        .after = try image.Image.init(1, 2, &.{ 8, 9, 35, 0, 0, 0 }),
    };
    try t.expectEqual(Stats{ .pixels = 3, .changed = 3, .unpaired = 2, .max_delta = 11, .bounds = .{ .w = 2, .h = 2 } }, pair.measure(10));
    try t.expectEqual(2, pair.measure(11).changed);
    try t.expectEqual(2, pair.measure(255).changed);
    try t.expect(!pair.sample(1, 1).changed(0));
    try t.expect(pair.sample(0, 1).delta() == null);
    var row: [6]u8 = undefined;
    try pair.differenceRow(1, 0, .{ .added = 0xff, .background = 0 }, &row);
    try t.expectEqualSlices(u8, &.{ 0, 0, 255, 0, 0, 0 }, &row);
    try t.expectError(error.InvalidRow, pair.differenceRow(0, 0, .{}, row[1..]));
}

test "subtle changes across blocks, exact bounds, both directions and wrap" {
    const w = 103;
    const h = 34;
    const before = [_]u8{0} ** (w * h * 3);
    var after = before;
    const a = Point{ .x = 9, .y = 2 };
    const b = Point{ .x = 102, .y = 33 };
    after[3 * (a.y * w + a.x)] = 1;
    after[3 * (a.y * w + a.x + 1)] = 1;
    after[3 * (b.y * w + b.x) + 2] = 1;
    const pair = Pair{ .before = try image.Image.init(w, h, &before), .after = try image.Image.init(w, h, &after) };
    const index = Index.init(pair, 0);
    try t.expectEqual(pair.measure(0), index.stats);
    try t.expectEqual(Rect{ .x = 9, .y = 2, .w = 94, .h = 32 }, index.stats.bounds.?);
    try t.expectEqual(3, index.stats.changed);
    try t.expectEqual(a, index.next(null, false).?);
    try t.expectEqual(b, index.next(a, false).?);
    try t.expectEqual(a, index.next(b, false).?);
    try t.expectEqual(b, index.next(a, true).?);
    const unchanged = Index.init(pair, 1);
    try t.expect(unchanged.next(null, true) == null);
    try t.expect(unchanged.stats.bounds == null);
}

pub const Mode = enum { wipe, difference, before, after };

pub const Options = struct {
    mode: Mode = .wipe,
    /// Horizontal wipe position, in display pixels. Defaults to half width.
    divider: ?usize = null,
    palette: Palette = .{},
    background: Color = 0x091c24,
};

/// Paint into a disjoint RGB24 destination matching view.target. In the
/// difference view, preserve even isolated changes when reducing an image.
/// At magnification >= 1, sample exact source pixels for color inspection.
pub fn paint(index: *const Index, view: image.Viewport, surface: @import("raster.zig").Surface, options: Options) !void {
    if (!std.meta.eql(index.pair.size(), view.source) or surface.w != view.target.w or surface.h != view.target.h) return error.InvalidSize;
    const pair = index.pair;
    for ([_][]const u8{ pair.before.bytes, pair.after.bytes }) |bytes| {
        const a = @intFromPtr(bytes.ptr);
        const b = @intFromPtr(surface.bytes.ptr);
        if (a < b + surface.bytes.len and b < a + bytes.len) return error.AliasedLayer;
    }
    const split = @min(surface.w, options.divider orelse surface.w / 2);
    if (view.scale() < 1 and options.mode != .difference) {
        const r = @import("raster.zig");
        const offset = view.project(.{ .x = 0, .y = 0 });
        const canvas = surface.canvas();
        canvas.clear(options.background);
        for ([_]image.Image{ pair.before, pair.after }, 0..) |im, i| {
            if ((options.mode == .before and i == 1) or (options.mode == .after and i == 0)) continue;
            const start = if (options.mode == .wipe and i == 1) split else 0;
            const end = if (options.mode == .wipe and i == 0) split else surface.w;
            if (end <= start) continue;
            const clip = r.Rect{ .x = @floatFromInt(start), .y = 0, .w = @floatFromInt(end - start), .h = @floatFromInt(surface.h) };
            try canvas.clip(clip).composite(im, .{
                .x = @floatCast(offset.x),
                .y = @floatCast(offset.y),
                .w = @floatCast(num(im.w) * view.scale()),
                .h = @floatCast(num(im.h) * view.scale()),
            }, 0, 255);
        }
        return;
    }
    for (0..surface.h) |y| {
        for (0..surface.w) |x| {
            var color = options.background;
            if (view.pixelAt(.{ .x = num(x) + 0.5, .y = num(y) + 0.5 })) |p| {
                const sample = pair.sample(p.x, p.y);
                color = switch (options.mode) {
                    .before => sample.before orelse options.background,
                    .after => sample.after orelse options.background,
                    .wipe => (if (x < split) sample.before else sample.after) orelse options.background,
                    .difference => options.palette.color(sample, index.threshold),
                };
            }
            put(surface, x, y, color);
        }
    }
    if (options.mode != .difference or view.scale() >= 1) return;
    // A nearest sample alone can hide a one-pixel regression. Project every
    // changed coordinate in nonempty blocks into its display pixel.
    var it = index.tiles.iterator(.{});
    while (it.next()) |i| {
        const left = i % stride * side;
        const top = i / stride * side;
        const upper = view.project(.{ .x = num(left), .y = num(top) });
        const lower = view.project(.{ .x = num(left + side), .y = num(top + side) });
        if (upper.x >= num(surface.w) or upper.y >= num(surface.h) or lower.x <= 0 or lower.y <= 0) continue;
        for (top..@min(top + side, view.source.h)) |y| {
            for (left..@min(left + side, view.source.w)) |x| {
                const sample = pair.sample(x, y);
                if (!sample.changed(index.threshold)) continue;
                const p = view.project(.{ .x = num(x) + 0.5, .y = num(y) + 0.5 });
                if (p.x < 0 or p.y < 0 or p.x >= num(surface.w) or p.y >= num(surface.h)) continue;
                put(surface, @intFromFloat(p.x), @intFromFloat(p.y), options.palette.color(sample, index.threshold));
            }
        }
    }
}

fn num(value: usize) f64 {
    return @floatFromInt(value);
}

fn put(surface: @import("raster.zig").Surface, x: usize, y: usize, color: Color) void {
    surface.bytes[3 * (y * surface.w + x) ..][0..3].* = .{ @truncate(color >> 16), @truncate(color >> 8), @truncate(color) };
}

test "a corner change survives reduction and an anchored zoom samples exact colors" {
    const raster = @import("raster.zig");
    const before = [_]u8{0} ** (40 * 40 * 3);
    var after = before;
    after[0] = 128;
    const a = try image.Image.init(40, 40, &before);
    const b = try image.Image.init(40, 40, &after);
    const idx = Index.init(.{ .before = a, .after = b }, 0);
    var buffer: [3 * 3 * 3]u8 = undefined;
    const dest = try raster.Surface.init(3, 3, &buffer);
    var view = try image.Viewport.init(idx.pair.size(), .{ .w = 3, .h = 3 });
    try paint(&idx, view, dest, .{ .mode = .difference, .palette = .{ .changed = 0xabcdef } });
    try t.expectEqual(0xabcdef, dest.image().pixel(0, 0));
    try paint(&idx, view, dest, .{});
    try t.expectEqual(0, dest.image().pixel(1, 1));
    view.zoomAt(40, .{ .x = 0, .y = 0 });
    try paint(&idx, view, dest, .{});
    try t.expectEqual(0, dest.image().pixel(0, 0));
    try t.expectEqual(0x800000, dest.image().pixel(2, 2));
}

fn expectThresholds(pair: Pair) !void {
    var cache = try Thresholds.init(t.allocator, pair);
    defer cache.deinit();
    // Visit thresholds out of order, including 0 and 255.
    for (0..256) |i| {
        const threshold: u8 = @truncate(i * 73);
        const expected = Index.init(pair, threshold);
        const actual = cache.index(threshold);
        try t.expectEqual(expected.threshold, actual.threshold);
        try t.expectEqual(expected.stats, actual.stats);
        try t.expect(expected.tiles.eql(actual.tiles));
        for ([_]bool{ false, true }) |reverse| {
            var point: ?Point = null;
            for (0..expected.tiles.count() + 1) |_| {
                const next = actual.next(point, reverse);
                try t.expectEqual(expected.next(point, reverse), next);
                point = next;
            }
        }
    }
}

test "threshold cache matches every direct index, tile and navigation step" {
    const w = 65;
    const h = 33;
    const before = [_]u8{0} ** (w * h * 3);
    var after = before;
    const a = try image.Image.init(w, h, &before);
    const b = try image.Image.init(w, h, &after);
    try expectThresholds(.{ .before = a, .after = b });
    for (0..256) |i| after[3 * i + i % 3] = @intCast(i);
    after[3 * (31 * w + 31)] = 254;
    after[3 * (32 * w + 32) + 1] = 255;
    after[3 * (32 * w + 64) + 2] = 1;
    try expectThresholds(.{ .before = b, .after = a });
    // Neither image covers the bottom-right corner of their bounding box.
    const tall = try image.Image.init(31, 49, before[0 .. 31 * 49 * 3]);
    try expectThresholds(.{ .before = tall, .after = b });
    try expectThresholds(.{ .before = b, .after = tall });
}

test "threshold cache allocates once and the index can outlive it" {
    const a = try image.Image.init(1, 1, &.{ 255, 0, 0 });
    const b = try image.Image.init(2, 1, &.{ 0, 0, 0, 0, 0, 0 });
    const pair = Pair{ .before = a, .after = b };
    try t.expectError(error.OutOfMemory, Thresholds.init(t.failing_allocator, pair));
    var allocator = t.FailingAllocator.init(t.allocator, .{ .fail_index = 1 });
    var cache = try Thresholds.init(allocator.allocator(), pair);
    const index = cache.index(255);
    cache.deinit();
    try t.expectEqual(1, index.stats.changed);
    try t.expectEqual(Point{ .x = 1, .y = 0 }, index.next(null, false).?);
}

test "threshold cache covers the final row and column at maximum extent" {
    const bytes = [_]u8{0} ** (8192 * 3);
    const pair = Pair{
        .before = try image.Image.init(8192, 1, &bytes),
        .after = try image.Image.init(1, 8192, &bytes),
    };
    var cache = try Thresholds.init(t.allocator, pair);
    defer cache.deinit();
    const actual = cache.index(255);
    try t.expectEqual(pair.measure(255), actual.stats);
    try t.expectEqual(2 * stride - 1, actual.tiles.count());
    try t.expect(actual.tiles.isSet(block(8191, 0)));
    try t.expect(actual.tiles.isSet(block(0, 8191)));
    try t.expect(!actual.tiles.isSet(block(8191, 8191)));
}

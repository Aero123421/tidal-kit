//! One draw pass of embedded graphics. Copy the source while it is borrowed.
//! Reserve cells until the last widget has painted. Present only the visible
//! parts of a pane, using cell rendering when the cuts are too complex.
const std = @import("std");
const core = @import("core.zig");
const image = @import("image.zig");
const raster = @import("raster.zig");
const visibility = @import("image_visibility.zig");

pub const capacity = 8;
pub const max_pixels = 1024 * 1024;
const max_axis = 4096;
// A scaled placement must still match a headless cell snapshot exactly.
// Cache at most 768 KiB of single-width glyphs per scaled slot (512 × 128).
const max_preview = 65536;
const Glyph = struct { cp: u21, fg: core.Color, bg: core.Color };

pub const Size = struct { w: usize, h: usize };
pub const Placement = struct {
    area: core.Rect,
    source: image.Image,
    /// Relative cell rectangles. Empty means the whole image is visible.
    visible: []const core.Rect = &.{},
};

const ScaleKey = struct {
    digest: u64,
    source: Size,
    dest: Size,
    view: Size,
    options: image.Options,
    deferred: bool,
};

const Entry = struct {
    scaled: ?ScaleKey = null,
    area: core.Rect,
    size: Size,
    options: image.Options,
    marker: core.Cell,
    regions: visibility.Storage = undefined,
    done: bool = false,
    // Kept per slot so a later image allocation cannot move an earlier RGB view.
    storage: std.ArrayListUnmanaged(u8) = .empty,
    preview: std.ArrayListUnmanaged(Glyph) = .empty,
    // Non-empty only for an upgrade of already painted cells.
    saved: std.ArrayListUnmanaged(core.Cell) = .empty,
};

pub const Queue = struct {
    allocator: std.mem.Allocator,
    screen: Size = .{ .w = 0, .h = 0 },
    entries: [capacity]Entry = undefined,
    used: usize = 0,
    initialized: usize = 0,
    // One large Wasm upload may occupy this slot through the end of a
    // frame. The normal caller-owned draw path still copies immediately.
    source: std.ArrayListUnmanaged(u8) = .empty,
    source_busy: bool = false,
    source_revision: u64 = 0,
    // Drawing to an off-screen canvas in the same callback must never
    // reserve cells on the live screen. This identity is not dereferenced.
    grid_id: usize = 0,
    active: bool = false,
    measured: bool = false,
    /// The transport cannot scale pictures. Stage only exact, whole-cell
    /// pixel rectangles and keep the last SIXEL band off the scroll edge.
    exact: bool = false,
    // Used only by the native pull API to discard unfinished draws when
    // an application closes a session and later reuses its surface.
    ticket: u64 = 0,

    pub fn deinit(q: *Queue) void {
        q.source.deinit(q.allocator);
        for (q.entries[0..q.initialized]) |*e| {
            e.storage.deinit(q.allocator);
            e.preview.deinit(q.allocator);
            e.saved.deinit(q.allocator);
        }
        q.* = undefined;
    }

    pub fn begin(q: *Queue, grid: *core.Grid, extent: ?Size) void {
        q.finish(grid);
        q.grid_id = @intFromPtr(grid);
        q.measured = extent != null;
        q.exact = false;
        q.screen = extent orelse .{ .w = grid.w * 8, .h = grid.h * 16 };
        q.active = true;
    }

    /// The caller is about to replace the entire grid.
    pub fn discard(q: *Queue) void {
        q.used = 0;
        q.source_busy = false;
    }

    /// A single upload buffer replaces the temporary Wasm allocation.
    /// Write the bytes once, then leave them unchanged until finish/discard.
    /// Later draws use normal staging. No pointer into JS memory is retained.
    pub fn reserveSource(q: *Queue, n: usize, reuse: bool) ?[]u8 {
        if (!q.active or q.source_busy or q.used >= capacity or n == 0 or n > 3 * 8388608) return null;
        if (reuse and n != q.source.items.len) return null;
        q.source.ensureTotalCapacityPrecise(q.allocator, n) catch return null;
        if (!reuse) q.source_revision +%= 1;
        q.source.items.len = n;
        q.source_busy = true;
        return q.source.items;
    }

    fn eligible(q: *const Queue, c: core.Canvas) bool {
        return q.used < capacity and q.canPresent(c);
    }

    fn canPresent(q: *const Queue, c: core.Canvas) bool {
        if (!q.active or q.grid_id != @intFromPtr(c.grid)) return false;
        if (!q.exact) return true;
        if (!q.measured or q.screen.w % c.grid.w != 0 or q.screen.h % c.grid.h != 0) return false;
        const cw = q.screen.w / c.grid.w;
        const ch = q.screen.h / c.grid.h;
        if (cw == 0 or cw > 256 or ch == 0 or ch > 256) return false;
        if ((c.grid.h - c.oy - c.h) * ch < 6) return false;
        const w = cw * c.w;
        const h = ch * c.h;
        return w <= max_axis and h <= max_axis and w * h <= max_pixels;
    }

    pub fn draw(q: *Queue, c: core.Canvas, im: image.Image, options: image.Options) void {
        if (c.w == 0 or c.h == 0) return;
        if (q.eligible(c) and !options.monochrome and options.mode != .mono and q.stage(c, im, options)) return;
        im.drawTo(c, options);
    }

    fn nextEntry(q: *Queue) *Entry {
        const e = &q.entries[q.used];
        if (q.used == q.initialized) {
            e.storage = .empty;
            e.preview = .empty;
            e.saved = .empty;
            e.scaled = null;
            q.initialized += 1;
        }
        return e;
    }

    /// Offer an optional RGB replacement for a complete region of text.
    /// Draw the readable cells first. Even on success they remain in the
    /// grid until presentation, so a later overlay cancels the whole upgrade.
    /// Both inputs are copied. False leaves the grid and queue order intact.
    pub fn overCells(q: *Queue, c: core.Canvas, im: image.Image, background: core.Color) bool {
        if (c.w == 0 or c.h == 0 or c.ox +| c.w > c.grid.w or c.oy +| c.h > c.grid.h or
            !q.eligible(c) or c.w * c.h > max_preview) return false;
        if (im.w == 0 or im.h == 0 or im.w > max_axis or im.h > max_axis or im.w * im.h > max_pixels or
            im.bytes.len != im.w * im.h * 3 or im.w % c.w != 0 or im.h % c.h != 0) return false;
        const size = Size{ .w = im.w, .h = im.h };
        if (q.exact and !std.meta.eql(q.pixels(c.grid, c.w, c.h), size)) return false;
        const area = core.Rect{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
        for (q.entries[0..q.used]) |*prior| {
            if (prior.saved.items.len != 0 and overlaps(area, prior.area)) return false;
        }
        for (0..c.h) |y| {
            const cells = row(c, y);
            if (cells[0].cp == 0 or cells[c.w - 1].tail.wide) return false;
            for (cells) |cell| if (cell.style.attrs._pad != 0) return false;
        }

        const e = q.nextEntry();
        // Keep the previous scale cache valid until both allocations succeed.
        e.saved.ensureTotalCapacityPrecise(q.allocator, c.w * c.h) catch return false;
        e.storage.ensureTotalCapacityPrecise(q.allocator, im.bytes.len) catch return false;
        e.scaled = null;
        e.saved.items.len = c.w * c.h;
        for (0..c.h) |y| @memcpy(e.saved.items[y * c.w ..][0..c.w], row(c, y));
        e.storage.items.len = im.bytes.len;
        @memcpy(e.storage.items, im.bytes);
        e.size = size;
        e.area = area;
        e.options = .{ .background = background & 0xffffff };
        e.done = false;
        q.used += 1;
        return true;
    }

    fn stage(q: *Queue, c: core.Canvas, im: image.Image, options: image.Options) bool {
        const native = q.pixels(c.grid, c.w, c.h);
        const size = if (q.exact) native else transferSize(native, im, options.fit);
        const e = q.nextEntry();
        const length = size.w * size.h * 3;
        e.storage.ensureTotalCapacityPrecise(q.allocator, length) catch return false;
        e.storage.items.len = length;
        if (im.w == size.w and im.h == size.h) {
            e.scaled = null;
            @memcpy(e.storage.items, im.bytes);
        } else {
            if (c.w * c.h > max_preview) return false;
            // Label-only redraws should not repeat a full bilinear resample.
            // A caller may modify the same source allocation between frames.
            const deferred = q.source_busy and im.bytes.len == q.source.items.len and im.bytes.ptr == q.source.items.ptr;
            const key = ScaleKey{
                .digest = if (deferred) q.source_revision else std.hash.Wyhash.hash(0, im.bytes),
                .source = .{ .w = im.w, .h = im.h },
                .dest = size,
                .view = .{ .w = c.w, .h = c.h },
                .options = options,
                .deferred = deferred,
            };
            if (e.scaled == null or !std.meta.eql(e.scaled.?, key)) {
                e.scaled = null;
                const surface = raster.Surface.init(size.w, size.h, e.storage.items) catch return false;
                const dest = surface.canvas();
                dest.clear(options.background);
                const rect = fitted(size, im, options.fit);
                if (!rect.valid()) return false;
                dest.composite(im, rect, 0, 255) catch return false;
                // Sampling the fitted image again would shift block edges
                // and tint letterboxes. Sample the caller's original once.
                // If the original will still be here at resolution, an
                // unobstructed pane needs no area-filtered cell pass at all.
                if (!key.deferred) tryPreview(e, q.allocator, c, im, options) catch return false;
                e.scaled = key;
            }
        }
        e.saved.clearRetainingCapacity();
        e.size = size;
        e.area = .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
        // This internal tag never reaches the renderer. Include a slot id so
        // a second image may overlap or completely replace the first.
        e.marker = .{ .style = .{ .fg = @intCast(q.used), .bg = options.background & 0xffffff, .attrs = .{ ._pad = 1 } } };
        e.options = options;
        e.done = false;
        q.used += 1;
        c.fill(c.bounds(), ' ', e.marker.style);
        return true;
    }

    pub fn pixels(q: *const Queue, grid: *const core.Grid, w: usize, h: usize) Size {
        return .{
            .w = @max(1, (q.screen.w * w + grid.w / 2) / grid.w),
            .h = @max(1, (q.screen.h * h + grid.h / 2) / grid.h),
        };
    }

    /// Consume a slot once. Never retain a returned view across a new frame.
    pub fn take(q: *Queue, grid: *core.Grid, index: usize, allow_pixels: bool) ?Placement {
        return q.consume(grid, index, allow_pixels, false);
    }

    /// The presenter can crop cached images at integral source pixels.
    /// Both the image and rectangles borrow this slot until the next begin.
    pub fn takeVisible(q: *Queue, grid: *core.Grid, index: usize, allow_pixels: bool) ?Placement {
        return q.consume(grid, index, allow_pixels, true);
    }

    fn consume(q: *Queue, grid: *core.Grid, index: usize, allow_pixels: bool, crop: bool) ?Placement {
        if (q.grid_id != @intFromPtr(grid) or index >= q.used) return null;
        const e = &q.entries[index];
        if (e.done) return null;
        e.done = true;
        const c = grid.canvas().view(e.area);
        // Never map the old preview stride or transfer size to a replacement
        // grid that no longer contains the complete destination.
        if (c.w != e.area.w or c.h != e.area.h) return null;
        const im = image.Image{ .w = e.size.w, .h = e.size.h, .bytes = e.storage.items };
        if (e.saved.items.len != 0) {
            if (!allow_pixels or !q.canPresent(c)) return null;
            if (q.exact and !std.meta.eql(q.pixels(grid, c.w, c.h), e.size)) return null;
            // A caret can arrive after staging without changing a cell.
            // Do not release its input anchor by clearing the underlay.
            if (grid.text_cursor) |pos| {
                if (grid.editor_cursor_width != 0 and overlaps(e.area, .{
                    .x = pos.x,
                    .y = pos.y,
                    .w = grid.editor_cursor_width,
                    .h = 1,
                })) return null;
            }
            // A later pane may already have consumed its markers, leaving
            // blank cells indistinguishable from the original background.
            for (q.entries[index + 1 .. q.used]) |*later| if (overlaps(e.area, later.area)) return null;
            for (0..c.h) |y| {
                for (row(c, y), e.saved.items[y * c.w ..][0..c.w]) |cell, before|
                    if (!cell.eql(before)) return null;
            }
            // Changing the matte would erase cached SIXEL pixels with spaces.
            c.fill(c.bounds(), ' ', .{ .bg = if (q.exact) 0 else e.options.background });
            return .{ .area = e.area, .source = im };
        }
        if (allow_pixels) {
            // The exact transport writes every pixel itself. Keep the cell
            // underlay stable across changes of the host's matte color.
            const bg = if (q.exact) 0 else e.marker.style.bg;
            if (uncovered(c, e.marker)) {
                c.fill(c.bounds(), ' ', .{ .bg = bg });
                return .{ .area = e.area, .source = im };
            }
            if (crop and im.w % c.w == 0 and im.h % c.h == 0) {
                if (visibility.split(c, e.marker, &e.regions)) |regions| {
                    if (regions.len == 0) return null;
                    for (regions) |r| c.fill(r, ' ', .{ .bg = bg });
                    return .{ .area = e.area, .source = im, .visible = regions };
                }
            }
        }
        q.fallback(c, e, im);
        return null;
    }

    fn fallback(q: *const Queue, c: core.Canvas, e: *const Entry, im: image.Image) void {
        if (e.scaled) |key| {
            if (key.deferred) {
                const original = image.Image{ .w = key.source.w, .h = key.source.h, .bytes = q.source.items };
                return original.paint(c, e.options, e.marker);
            }
            for (e.preview.items, 0..) |glyph, i| {
                const x = i % c.w;
                const y = i / c.w;
                if (c.get(x, y).eql(e.marker))
                    c.put(x, y, glyph.cp, .{ .fg = glyph.fg, .bg = glyph.bg });
            }
        } else im.paint(c, e.options, e.marker);
    }

    /// Only an active presenter with queued pixels needs a scratch grid.
    /// A preview must preserve markers, cached pixels and the next transfer.
    pub fn preview(q: *const Queue, grid: *const core.Grid) !?core.Grid {
        if (q.grid_id != @intFromPtr(grid) or q.used == 0) return null;
        var copy = try core.Grid.init(q.allocator, grid.w, grid.h);
        @memcpy(copy.cells, grid.cells);
        for (q.entries[0..q.used]) |*e| {
            if (e.done or e.saved.items.len != 0) continue;
            const c = copy.canvas().view(e.area);
            if (c.w != e.area.w or c.h != e.area.h) continue;
            q.fallback(c, e, .{ .w = e.size.w, .h = e.size.h, .bytes = e.storage.items });
        }
        return copy;
    }

    pub fn finish(q: *Queue, grid: *core.Grid) void {
        for (0..q.used) |i| _ = q.take(grid, i, false);
        q.discard();
        q.active = false;
    }
};

fn overlaps(a: core.Rect, b: core.Rect) bool {
    const common = a.intersect(b);
    return common.w != 0 and common.h != 0;
}

fn row(c: core.Canvas, y: usize) []const core.Cell {
    const start = (c.oy + y) * c.grid.w + c.ox;
    return c.grid.cells[start..][0..c.w];
}

fn tryPreview(e: *Entry, a: std.mem.Allocator, c: core.Canvas, im: image.Image, options: image.Options) !void {
    const len = c.w * c.h;
    try e.preview.ensureTotalCapacityPrecise(a, len);
    e.preview.items.len = len;
    im.drawTo(c, options);
    for (e.preview.items, 0..) |*glyph, i| {
        const cell = c.get(i % c.w, i / c.w);
        glyph.* = .{ .cp = cell.cp, .fg = cell.style.fg, .bg = cell.style.bg };
    }
}

fn uncovered(c: core.Canvas, marker: core.Cell) bool {
    for (0..c.h) |y| {
        for (row(c, y)) |cell| if (!cell.eql(marker)) return false;
    }
    return true;
}

fn f(n: usize) f64 {
    return @floatFromInt(n);
}

fn transferSize(dest: Size, im: image.Image, fit: image.Fit) Size {
    // Let the terminal scale smaller images when the aspect ratio permits.
    // Do not enlarge 16 × 16 icons into megabytes of wire traffic.
    if ((fit == .stretch or im.w * dest.h == im.h * dest.w) and
        im.w <= dest.w and im.h <= dest.h and im.w <= max_axis and im.h <= max_axis and im.w * im.h <= max_pixels)
        return .{ .w = im.w, .h = im.h };
    return bounded(dest);
}

fn bounded(dest: Size) Size {
    if (dest.w <= max_axis and dest.h <= max_axis and dest.w * dest.h <= max_pixels) return dest;
    const scale = @min(1, f(max_axis) / f(@max(dest.w, dest.h)), @sqrt(f(max_pixels) / (f(dest.w) * f(dest.h))));
    const w = @max(1, @as(usize, @intFromFloat(f(dest.w) * scale)));
    const h = @max(1, @as(usize, @intFromFloat(f(dest.h) * scale)));
    return .{ .w = w, .h = @min(h, max_pixels / w) };
}

/// Read-only. Keep geometry identical for headless screens, the native pull
/// loop and the matching Wasm build. No terminal queries or reservations.
pub fn measure(queue: ?*const Queue, c: core.Canvas, mono: bool) ?image.Metrics {
    if (c.w == 0 or c.h == 0) return null;
    if (!mono) {
        if (queue) |q| {
            if (q.eligible(c)) {
                const dest = q.pixels(c.grid, c.w, c.h);
                const size = bounded(dest);
                return .{
                    .w = dest.w,
                    .h = dest.h,
                    .raster_w = size.w,
                    .raster_h = size.h,
                    .kind = if (q.measured) .measured else .estimated,
                };
            }
        }
    }
    const size = bounded(.{ .w = c.w * 4, .h = c.h * 8 });
    return .{ .w = c.w * 8, .h = c.h * 16, .raster_w = size.w, .raster_h = size.h, .kind = .cells };
}

fn fitted(dest: Size, im: image.Image, fit: image.Fit) raster.Rect {
    const sx = f(dest.w) / f(im.w);
    const sy = f(dest.h) / f(im.h);
    const scale = if (fit == .cover) @max(sx, sy) else @min(sx, sy);
    const w = if (fit == .stretch) f(dest.w) else f(im.w) * scale;
    const h = if (fit == .stretch) f(dest.h) else f(im.h) * scale;
    return .{ .x = @floatCast((f(dest.w) - w) / 2), .y = @floatCast((f(dest.h) - h) / 2), .w = @floatCast(w), .h = @floatCast(h) };
}

const t = std.testing;
const red_blue = [_]u8{ 255, 0, 0, 0, 0, 255 };

test "a borrowed image may change after drawing, and RGB bytes stay bounded" {
    var g = try core.Grid.init(t.allocator, 5, 3);
    defer g.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    q.begin(&g, .{ .w = 50, .h = 60 });
    var bytes = red_blue;
    const contents = try image.Image.init(2, 1, &bytes);
    const c = g.canvas().view(.{ .x = 1, .y = 1, .w = 5, .h = 1 });
    q.draw(c, contents, .{});
    @memset(&bytes, 0);
    const placement = q.take(&g, 0, true).?;
    try t.expectEqual(core.Rect{ .x = 1, .y = 1, .w = 4, .h = 1 }, placement.area);
    try t.expectEqualSlices(u8, &red_blue, placement.source.bytes);
    try t.expectEqual(@as(?Placement, null), q.take(&g, 0, true));
    q.finish(&g);
    try t.expect(!q.active and q.initialized == 1);
    for ([_]Size{ .{ .w = 1, .h = 65535 }, .{ .w = 65535, .h = 1 }, .{ .w = 65535, .h = 65535 } }) |extent| {
        const size = transferSize(extent, contents, .contain);
        try t.expect(size.w > 0 and size.h > 0 and size.w <= max_axis and size.h <= max_axis);
        try t.expect(size.w * size.h <= max_pixels);
    }
}

test "overlapping later text and image panes only replace the cells they cover" {
    var g = try core.Grid.init(t.allocator, 8, 2);
    defer g.deinit();
    const c = g.canvas();
    const im = try image.Image.init(2, 1, &red_blue);
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    q.begin(&g, null);
    q.draw(c, im, .{ .fit = .stretch, .mode = .half });
    _ = c.text(1, 0, "青", .{});
    q.draw(c.view(.{ .x = 5, .y = 1, .w = 3, .h = 1 }), im, .{ .fit = .stretch });
    try t.expect(q.take(&g, 0, true) == null);
    try t.expectEqual('青', c.get(1, 0).cp);
    try t.expectEqual(0, c.get(2, 0).cp);
    try t.expectEqual('▀', c.get(4, 0).cp);
    try t.expectEqual(0xff0000, c.get(0, 0).style.fg);
    try t.expectEqual(0xff, c.get(7, 0).style.bg);
    try t.expect(q.take(&g, 1, true) != null);
    q.finish(&g);
    for (g.cells) |cell| try t.expectEqual(0, cell.style.attrs._pad);
}

test "contain and cover respect measured cell proportions" {
    var g = try core.Grid.init(t.allocator, 1, 1);
    defer g.deinit();
    const im = try image.Image.init(2, 1, &red_blue);
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    q.begin(&g, .{ .w = 4, .h = 6 });
    q.draw(g.canvas(), im, .{ .background = 0x114477 });
    const contained = q.take(&g, 0, true).?.source;
    try t.expectEqual(0x114477, contained.pixel(0, 0));
    try t.expectEqual(0x114477, contained.pixel(3, 5));
    try t.expectEqual(0xff0000, contained.pixel(0, 2));
    try t.expectEqual(0xff, contained.pixel(3, 3));
    q.begin(&g, .{ .w = 4, .h = 6 });
    q.draw(g.canvas(), im, .{ .fit = .cover, .background = 0x114477 });
    const covered = q.take(&g, 0, true).?.source;
    try t.expect(covered.pixel(0, 0) != 0x114477);
    try t.expect(covered.pixel(3, 5) != 0x114477);
    try t.expect(covered.pixel(0, 0) != covered.pixel(3, 5));
}

test "the ninth pane, monochrome and allocation failures fall back to cells" {
    var g = try core.Grid.init(t.allocator, capacity + 2, 1);
    defer g.deinit();
    const im = try image.Image.init(2, 1, &red_blue);
    var fail = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var q = Queue{ .allocator = fail.allocator() };
    defer q.deinit();
    q.begin(&g, null);
    q.draw(g.canvas(), im, .{ .fit = .stretch, .mode = .half });
    try t.expectEqual(0, q.used);
    try t.expectEqual('▀', g.canvas().get(0, 0).cp);
    q.allocator = t.allocator;
    for (0..capacity + 1) |x| {
        q.draw(g.canvas().view(.{ .x = x, .w = 1, .h = 1 }), im, .{ .fit = .stretch, .mode = .half });
    }
    try t.expectEqual(capacity, q.used);
    try t.expectEqual('▀', g.canvas().get(capacity, 0).cp);
    q.finish(&g);
    q.begin(&g, null);
    q.draw(g.canvas(), im, .{ .monochrome = true });
    try t.expectEqual(0, q.used);
    for (g.cells) |cell| try t.expect(cell.cp < 128 and cell.style.attrs._pad == 0);
}

test "cached scaling follows in-place edits and leaves secondary canvases alone" {
    var g = try core.Grid.init(t.allocator, 1, 1);
    defer g.deinit();
    var other = try core.Grid.init(t.allocator, 1, 1);
    defer other.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    var bytes = red_blue;
    const im = try image.Image.init(2, 1, &bytes);
    for ([_]u8{ 230, 230, 45 }) |value| {
        bytes[0] = value;
        q.begin(&g, .{ .w = 4, .h = 6 });
        q.draw(other.canvas(), im, .{ .mode = .half, .fit = .stretch });
        try t.expectEqual(0, q.used);
        try t.expectEqual('▀', other.canvas().get(0, 0).cp);
        q.draw(g.canvas(), im, .{});
        const item = q.take(&g, 0, true).?;
        try t.expectEqual(@as(u32, value) << 16, item.source.pixel(0, 2));
    }
}

test "overlay fallback and snapshots sample original colors and geometry" {
    var g = try core.Grid.init(t.allocator, 5, 3);
    defer g.deinit();
    var expected = try core.Grid.init(t.allocator, g.w, g.h);
    defer expected.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    const im = try image.Image.init(2, 2, &.{ 255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255 });
    for ([_]image.Fit{ .contain, .cover, .stretch }) |fit| {
        for ([_]image.Mode{ .half, .quadrants }) |mode| {
            for ([_]bool{ false, true }) |overlay| {
                const opts = image.Options{ .fit = fit, .mode = mode, .background = 0x124934 };
                im.drawTo(expected.canvas(), opts);
                q.begin(&g, .{ .w = 55, .h = 51 });
                q.draw(g.canvas(), im, opts);
                if (overlay) {
                    g.canvas().put(0, 0, 'A', .{});
                    expected.canvas().put(0, 0, 'A', .{});
                }
                var copy = (try q.preview(&g)).?;
                defer copy.deinit();
                for (copy.cells, expected.cells) |a, b| try t.expect(a.eql(b));
                if (overlay) try t.expect(q.take(&g, 0, true) == null);
                q.finish(&g);
                for (g.cells, expected.cells) |a, b| try t.expect(a.eql(b));
            }
        }
    }
}

test "a dimmed dialog over an inset picture preserves RGB outside the panel and wide text inside" {
    const scene = @import("scene.zig");
    var grid = try core.Grid.init(t.allocator, 25, 10);
    defer grid.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    const bytes = [_]u8{ 0xdf, 0xe8, 0xeb } ** (20 * 8);
    const im = try image.Image.init(20, 8, &bytes);
    const screen = grid.canvas();
    const where = core.Rect{ .x = 3, .y = 1, .w = 20, .h = 8 };
    const inset = screen.view(where);
    for ([_]bool{ true, false }) |graphics| {
        q.begin(&grid, .{ .w = 25, .h = 10 });
        screen.put(0, 0, 'a', .{ .fg = 0xffffff });
        q.draw(inset, im, .{ .fit = .stretch, .mode = .half });
        const panel = scene.modal(inset, "Help", .{ .width = 8, .height = 4, .dim = 0.6 });
        _ = panel.body.text(0, 0, "地図", .{});
        if (graphics) {
            const placement = q.takeVisible(&grid, 0, true).?;
            try t.expectEqual(where, placement.area);
            try t.expectEqualSlices(u8, &bytes, placement.source.bytes);
            try t.expectEqualSlices(core.Rect, &.{
                .{ .x = 0, .y = 0, .w = 20, .h = 2 },
                .{ .x = 0, .y = 2, .w = 6, .h = 4 },
                .{ .x = 14, .y = 2, .w = 6, .h = 4 },
                .{ .x = 0, .y = 6, .w = 20, .h = 2 },
            }, placement.visible);
        } else {
            try t.expect(q.takeVisible(&grid, 0, false) == null);
            try t.expectEqual('▀', inset.get(0, 0).cp);
            try t.expectEqual(0xdfe8eb, inset.get(0, 0).style.fg);
        }
        try t.expectEqual('a', screen.get(0, 0).cp);
        try t.expectEqual(0xffffff, screen.get(0, 0).style.fg);
        try t.expectEqual('地', inset.get(7, 3).cp);
        try t.expectEqual(0, inset.get(8, 3).cp);
        try t.expectEqual('図', inset.get(9, 3).cp);
        for (grid.cells) |cell| try t.expectEqual(0, cell.style.attrs._pad);
        q.finish(&grid);
    }
}

test "skip stale panes instead of sampling an old preview into another grid" {
    var grid = try core.Grid.init(t.allocator, 8, 4);
    defer grid.deinit();
    var other = try core.Grid.init(t.allocator, 8, 4);
    defer other.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    const im = try image.Image.init(2, 1, &red_blue);
    for ([_]bool{ true, false }) |graphics| {
        q.begin(&grid, .{ .w = 80, .h = 84 });
        q.draw(grid.canvas().view(.{ .x = 3, .w = 5, .h = 4 }), im, .{ .fit = .contain });
        try t.expect(q.takeVisible(&other, 0, graphics) == null);
        try t.expect(!q.entries[0].done);
        const old = grid;
        grid = try core.Grid.init(t.allocator, 2, 2);
        defer {
            grid.deinit();
            grid = old;
        }
        try t.expect(q.takeVisible(&grid, 0, graphics) == null);
        q.finish(&grid);
        for (grid.cells) |cell| try t.expect(cell.eql(.{}));
    }
}

test "exact panes require measured cells, one spare band and a full-size transfer" {
    var g = try core.Grid.init(t.allocator, 16, 12);
    defer g.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    const im = try image.Image.init(2, 1, &red_blue);
    const c = g.canvas().view(.{ .x = 4, .y = 9, .w = 4, .h = 2 });
    for ([_]?Size{
        null, // no measurement
        .{ .w = 159, .h = 72 }, // fractional cell
        .{ .w = 160, .h = 60 }, // five spare pixels
        .{ .w = 16 * 257, .h = 72 }, // implausible cell width
        .{ .w = 160, .h = 12 * 257 },
        .{ .w = 0, .h = 72 },
    }) |screen| {
        q.begin(&g, screen);
        q.exact = true;
        try t.expectEqual(.cells, measure(&q, c, false).?.kind);
        q.draw(c, im, .{ .fit = .stretch, .mode = .half });
        try t.expectEqual(0, q.used);
        try t.expectEqual('▀', c.get(0, 0).cp);
    }
    q.begin(&g, .{ .w = 160, .h = 72 });
    q.exact = true;
    const size = measure(&q, c, false).?;
    try t.expectEqual(.measured, size.kind);
    try t.expectEqual(40, size.raster_w);
    try t.expectEqual(12, size.raster_h);
    q.draw(c, im, .{ .fit = .stretch });
    const pixels = q.take(&g, 0, true).?.source;
    try t.expectEqual(size.raster_w, pixels.w);
    try t.expectEqual(size.raster_h, pixels.h);
    try t.expectEqualSlices(u8, red_blue[0..3], pixels.bytes[0..3]);
    try t.expectEqualSlices(u8, red_blue[3..6], pixels.bytes[pixels.bytes.len - 3 ..]);

    // An ordinary frame on the same surface can send the small source
    // unscaled again, even when it touches the bottom row.
    q.begin(&g, null);
    try t.expect(!q.exact);
    q.draw(g.canvas(), im, .{ .fit = .stretch });
    try t.expectEqualSlices(u8, &red_blue, q.take(&g, 0, true).?.source.bytes);
}

test "overCells snapshots exact text and rejects partial glyphs and later edits" {
    var g = try core.Grid.init(t.allocator, 8, 4);
    defer g.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    const area = core.Rect{ .x = 1, .y = 1, .w = 4, .h = 2 };
    const c = g.canvas().view(area);
    var bytes = [_]u8{0x13} ** (4 * 2 * 3);
    const im = try image.Image.init(4, 2, &bytes);
    const style = core.Style{ .fg = 0x123456, .attrs = .{ .bold = true } };
    _ = c.text(0, 0, "青e\u{301}A", style);
    _ = c.text(0, 1, "B 地", style);
    const before = g.cells[0..32].*;
    try t.expect(!q.overCells(c, im, 0));
    q.begin(&g, null);
    try t.expect(!q.overCells(c.view(.{ .x = 1, .w = 2, .h = 1 }), im, 0));
    try t.expect(!q.overCells(c.view(.{ .y = 1, .x = 1, .w = 2, .h = 1 }), im, 0));
    try t.expect(q.overCells(c, im, 0xabcdef));
    try t.expect(!q.overCells(c, im, 0));
    try t.expectEqual(1, q.used);
    var snapshot = (try q.preview(&g)).?;
    defer snapshot.deinit();
    try t.expectEqualSlices(core.Cell, &before, snapshot.cells);
    try t.expect(q.takeVisible(&g, 0, false) == null);
    try t.expectEqualSlices(core.Cell, &before, g.cells);

    for (0..3) |edit| {
        q.begin(&g, null);
        try t.expect(q.overCells(c, im, 0));
        switch (edit) {
            0 => c.put(0, 1, 'B', .{ .fg = style.fg }),
            1 => _ = c.text(2, 0, "e\u{300}", style),
            else => c.put(3, 1, 'X', style),
        }
        const after = g.cells[0..32].*;
        try t.expect(q.takeVisible(&g, 0, true) == null);
        try t.expectEqualSlices(core.Cell, &after, g.cells);
        @memcpy(g.cells, &before);
    }
    q.begin(&g, null);
    try t.expect(q.overCells(c, im, 0xabcdef));
    @memset(&bytes, 0);
    const placement = q.takeVisible(&g, 0, true).?;
    try t.expectEqual(area, placement.area);
    try t.expectEqual(0, placement.visible.len);
    try t.expectEqual(0x131313, placement.source.pixel(0, 0));
    for (0..c.h) |y| for (row(c, y)) |cell| try t.expect(cell.eql(.{ .style = .{ .bg = 0xabcdef } }));
    try t.expect(q.take(&g, 0, true) == null);
}

test "overCells permits only complete cell ratios, respects SIXEL and keeps panes distinct" {
    var g = try core.Grid.init(t.allocator, 4, 3);
    defer g.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    const c = g.canvas().view(.{ .w = 2, .h = 1 });
    const small = try image.Image.init(2, 1, &red_blue);
    const native = try image.Image.init(4, 6, &([_]u8{5} ** 72));
    q.begin(&g, .{ .w = 8, .h = 18 });
    q.exact = true;
    try t.expect(!q.overCells(c, small, 0));
    try t.expect(!q.overCells(g.canvas().view(.{ .y = 2, .w = 2, .h = 1 }), native, 0));
    try t.expect(q.overCells(c, native, 1));
    try t.expect(q.take(&g, 0, true) != null);
    q.begin(&g, null);
    try t.expect(!q.overCells(c, .{ .w = 1, .h = 2, .bytes = &red_blue }, 0));
    try t.expect(!q.overCells(c, .{ .w = 2, .h = 2, .bytes = &red_blue }, 0));
    try t.expect(!q.overCells(c, .{ .w = std.math.maxInt(usize), .h = 2, .bytes = &red_blue }, 0));
    try t.expect(!q.overCells(c.view(.{}), small, 0));
    q.draw(c, small, .{ .fit = .stretch });
    try t.expect(!q.overCells(c, small, 0)); // marker
    const next = g.canvas().view(.{ .x = 2, .w = 2, .h = 1 });
    try t.expect(q.overCells(next, small, 0));
    q.draw(next, small, .{ .fit = .stretch });
    try t.expect(q.take(&g, 2, true) != null);
    try t.expect(q.take(&g, 1, true) == null); // later pane consumed first
    try t.expect(q.take(&g, 0, true) != null);
}

test "overCells reuses the same slot for scaled, animated and ordinary frames" {
    var g = try core.Grid.init(t.allocator, 2, 1);
    defer g.deinit();
    var fail = t.FailingAllocator.init(t.allocator, .{});
    var q = Queue{ .allocator = fail.allocator() };
    defer q.deinit();
    const c = g.canvas();
    const im = try image.Image.init(2, 1, &red_blue);
    const screen = Size{ .w = 4, .h = 6 };
    for (0..2) |_| {
        q.begin(&g, screen);
        q.draw(c, im, .{});
        try t.expect(q.entries[0].scaled != null);
        const scaled = q.take(&g, 0, true).?.source;
        try t.expectEqual(0xff0000, scaled.pixel(0, 2));
        var bytes = red_blue;
        for ([_]u8{ 33, 33, 99 }) |value| {
            bytes[0] = value;
            q.begin(&g, screen);
            _ = c.text(0, 0, "AB", .{});
            try t.expect(q.overCells(c, try image.Image.init(2, 1, &bytes), 0));
            try t.expect(q.entries[0].scaled == null);
            try t.expectEqual(value, q.take(&g, 0, true).?.source.bytes[0]);
            fail.fail_index = fail.alloc_index;
        }
        q.begin(&g, screen);
        q.draw(c, im, .{ .fit = .stretch, .mode = .half });
        try t.expect(q.take(&g, 0, false) == null);
        try t.expectEqual('▀', c.get(0, 0).cp);
    }
}

test "overCells allocation failures preserve prior slots, fallback text and scale cache" {
    var g = try core.Grid.init(t.allocator, 4, 1);
    defer g.deinit();
    const first = g.canvas().view(.{ .w = 2, .h = 1 });
    const second = g.canvas().view(.{ .x = 2, .w = 2, .h = 1 });
    const small = try image.Image.init(2, 1, &red_blue);
    const large = try image.Image.init(8, 8, &([_]u8{77} ** 192));
    for (0..2) |allocation| {
        var fail = t.FailingAllocator.init(t.allocator, .{});
        var q = Queue{ .allocator = fail.allocator() };
        defer q.deinit();
        const screen = Size{ .w = 8, .h = 6 };
        q.begin(&g, screen);
        try t.expect(q.overCells(first, small, 0));
        q.draw(second, small, .{});
        q.begin(&g, screen);
        try t.expect(q.overCells(first, small, 0));
        _ = second.text(0, 0, "AB", .{});
        const before = g.cells[0..4].*;
        fail.fail_index = fail.alloc_index + allocation;
        fail.resize_fail_index = fail.resize_index;
        try t.expect(!q.overCells(second, large, 0));
        try t.expectEqualSlices(core.Cell, &before, g.cells);
        try t.expectEqual(1, q.used);
        try t.expect(q.entries[1].scaled != null);
        q.draw(second, small, .{});
        try t.expectEqual(0xff0000, q.take(&g, 1, true).?.source.pixel(0, 2));
        try t.expectEqualSlices(u8, &red_blue, q.take(&g, 0, true).?.source.bytes);
    }
}

test "overCells preserves an inset editor caret and presents adjacent slots at capacity" {
    var g = try core.Grid.init(t.allocator, 2 * (capacity + 1), 2);
    defer g.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    const im = try image.Image.init(2, 1, &red_blue);
    const line = g.canvas().view(.{ .y = 1, .w = g.w, .h = 1 });
    q.begin(&g, null);
    for (0..capacity + 1) |i| {
        const c = line.view(.{ .x = i * 2, .w = 2, .h = 1 });
        c.put(0, 0, '青', .{});
        try t.expectEqual(i < capacity, q.overCells(c, im, @intCast(i)));
    }
    line.setEditorCursor(2, 0);
    for (0..capacity) |i| {
        const placement = q.take(&g, i, true);
        try t.expectEqual(i != 1, placement != null);
    }
    try t.expectEqual(2, g.editor_cursor_width);
    try t.expectEqual(core.Grid.TextCursor{ .x = 2, .y = 1 }, g.text_cursor.?);
    try t.expectEqual('青', line.get(2, 0).cp);
    try t.expectEqual('青', line.get(capacity * 2, 0).cp);
}

test "a retained upload defers fallback until occlusion and never aliases later panes" {
    var grid = try core.Grid.init(t.allocator, 9, 5);
    defer grid.deinit();
    var reference = try core.Grid.init(t.allocator, grid.w, grid.h);
    defer reference.deinit();
    var q = Queue{ .allocator = t.allocator };
    defer q.deinit();
    try t.expect(q.reserveSource(12, false) == null);
    const first = [_]u8{ 240, 0, 0, 0, 231, 0, 0, 0, 195, 240, 218, 0 };
    const second = [_]u8{ 0, 118, 0, 210, 33, 0, 24, 0, 195, 20, 218, 30 };
    const options = image.Options{ .fit = .contain, .background = 0x232423 };
    for ([_]bool{ false, true, false, true }, 0..) |reuse, index| {
        q.begin(&grid, .{ .w = 45, .h = 50 });
        try t.expect(q.reserveSource(13, true) == null);
        const bytes = q.reserveSource(first.len, reuse).?;
        const expected = if (index < 2) first else second;
        if (!reuse) @memcpy(bytes, &expected);
        try t.expectEqualSlices(u8, &expected, bytes);
        try t.expect(q.reserveSource(66, false) == null);
        const im = try image.Image.init(2, 2, bytes);
        q.draw(grid.canvas(), im, options);
        try t.expectEqual(0, q.entries[0].preview.items.len);
        try t.expect(q.entries[0].scaled.?.deferred);
        im.drawTo(reference.canvas(), options);
        grid.canvas().put(2, 1, 'A', .{});
        reference.canvas().put(2, 1, 'A', .{});
        var snapshot = (try q.preview(&grid)).?;
        defer snapshot.deinit();
        for (snapshot.cells, reference.cells) |a, b| try t.expect(a.eql(b));
        try t.expect(q.take(&grid, 0, true) == null);
        q.finish(&grid);
        for (grid.cells, reference.cells) |a, b| try t.expect(a.eql(b));
    }
    // Switching to caller memory must build an independent cell preview,
    // even when its pixels and geometry match the previous frame.
    q.begin(&grid, .{ .w = 45, .h = 50 });
    var mutable = second;
    const im = try image.Image.init(2, 2, &mutable);
    q.draw(grid.canvas(), im, options);
    im.drawTo(reference.canvas(), options);
    @memset(&mutable, 0);
    q.finish(&grid);
    for (grid.cells, reference.cells) |a, b| try t.expect(a.eql(b));
}

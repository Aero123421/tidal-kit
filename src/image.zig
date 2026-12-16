//! Borrowed RGB24 image. No files, probing or implicit graphics sequences.
//! Pixel encoders are explicit and must be sent to a terminal that supports them.
const std = @import("std");
const core = @import("core.zig");
pub const Viewport = @import("viewport.zig");
pub const PaneMap = @import("pane_map.zig");
test {
    _ = Viewport;
    _ = PaneMap;
}
pub const Fit = enum { contain, stretch, cover };
pub const Mode = enum { quadrants, half, mono };

/// Use the same image in a text pane, an indexed terminal or a monochrome log.
/// Set monochrome from the output device, independently of the preferred mode.
pub const Options = struct {
    fit: Fit = .contain,
    mode: Mode = .quadrants,
    background: core.Color = 0,
    monochrome: bool = false,
};

/// Resolution for an optional image over existing terminal text. Both
/// dimensions are integral multiples of the corresponding cell count.
pub const OverlaySize = struct {
    w: usize,
    h: usize,
    cell_w: usize,
    cell_h: usize,
};

/// A target for the next image, before any later overlays or fallback.
/// The display extent can be large. Allocate only the bounded raster and
/// use stretch when rendering procedural graphics to this exact aspect.
pub const Metrics = struct {
    w: usize,
    h: usize,
    raster_w: usize,
    raster_h: usize,
    kind: enum(u32) { cells = 0, estimated = 1, measured = 2 },

    /// Use the final clipped rectangle and allocate the bounded raster.
    pub fn paneMap(self: Metrics, area: core.Rect) !PaneMap {
        return PaneMap.init(area, .{ .w = self.raster_w, .h = self.raster_h });
    }

    /// Preserve the same layout across text and graphics. Rounding the
    /// cell size handles windows with a few extra pixels at their edges.
    pub fn overlaySize(self: Metrics, columns: usize, rows: usize) ?OverlaySize {
        if (self.kind == .cells or columns == 0 or rows == 0 or columns > 65536 / rows) return null;
        if (self.w != self.raster_w or self.h != self.raster_h or self.w > 4096 or self.h > 4096) return null;
        const cw = (self.w + columns / 2) / columns;
        const ch = (self.h + rows / 2) / rows;
        if (cw == 0 or ch == 0) return null;
        const w = cw * columns;
        const h = ch * rows;
        if (w > 4096 or h > 4096 or w * h > 1024 * 1024) return null;
        return .{ .w = w, .h = h, .cell_w = cw, .cell_h = ch };
    }
};

pub const Image = struct {
    w: usize,
    h: usize,
    bytes: []const u8,
    pub fn init(w: usize, h: usize, bytes: []const u8) !Image {
        if (w == 0 or h == 0 or w > 8192 or h > 8192 or w * h > 16777216 or bytes.len != w * h * 3) return error.InvalidImage;
        return .{ .w = w, .h = h, .bytes = bytes };
    }
    pub fn pixel(im: Image, x: usize, y: usize) core.Color {
        if (x >= im.w or y >= im.h) return 0;
        const b = im.bytes[(y * im.w + x) * 3 ..][0..3];
        return (@as(u32, b[0]) << 16) | (@as(u32, b[1]) << 8) | b[2];
    }
    fn sample(im: Image, x: usize, y: usize, w: usize, h: usize, fit: Fit, bg: u32) u32 {
        if (fit == .stretch) return im.pixel(x * im.w / w, y * im.h / h);
        const sw = @as(f64, @floatFromInt(w)) / @as(f64, @floatFromInt(im.w));
        const sh = @as(f64, @floatFromInt(h)) / @as(f64, @floatFromInt(im.h));
        const s = if (fit == .cover) @max(sw, sh) else @min(sw, sh);
        const px = sampleAxis(x, w, im.w, s) orelse return bg;
        const py = sampleAxis(y, h, im.h, s) orelse return bg;
        return im.pixel(px, py);
    }

    fn sampleAxis(pos: usize, dest: usize, source: usize, scale: f64) ?usize {
        const extent: f64 = @floatFromInt(source);
        // A hairline fitted between two sample centers would otherwise
        // disappear. Pick one deterministic central sample, including when
        // the destination has an even number of rows or columns.
        if (extent * scale <= 1) return if (pos == (dest - 1) / 2) source / 2 else null;
        const nominal = @as(f64, @floatFromInt(pos)) + 0.5 - @as(f64, @floatFromInt(dest)) / 2;
        const value = nominal / scale + extent / 2;
        return if (value >= 0 and value < extent) @intFromFloat(value) else null;
    }
    /// Draw into a clipped view. The default area filter preserves fine details.
    /// Use .half for animation, .mono for output without color information.
    pub fn drawTo(im: Image, c: core.Canvas, options: Options) void {
        im.paint(c, options, null);
    }

    /// Resolve a partially obscured pane without overwriting later widgets.
    /// The optional mask is one exact cell value, not a color key.
    pub fn paint(im: Image, c: core.Canvas, options: Options, mask: ?core.Cell) void {
        if (c.w == 0 or c.h == 0) return;
        const bg = options.background & 0xffffff;
        const fit = options.fit;
        switch (if (options.monochrome) Mode.mono else options.mode) {
            inline else => |mode| {
                const m = if (mode == .quadrants) Quadrants.Mapping.init(im, c.w, c.h, fit);
                for (0..c.h) |row| {
                    for (0..c.w) |col| {
                        if (mask) |cell| if (!c.get(col, row).eql(cell)) continue;
                        if (mode == .quadrants) {
                            const x = @as(i64, @intCast(col * 2)) - m.dx;
                            const y = @as(i64, @intCast(row * 2)) - m.dy;
                            const cell = Quadrants.choose(.{
                                Quadrants.sample(im, m, x, y, bg),
                                Quadrants.sample(im, m, x + 1, y, bg),
                                Quadrants.sample(im, m, x, y + 1, bg),
                                Quadrants.sample(im, m, x + 1, y + 1, bg),
                            }, bg);
                            c.put(col, row, cell.cp, cell.style);
                        } else {
                            const top = im.sample(col, 2 * row, c.w, 2 * c.h, fit, bg);
                            const bottom = im.sample(col, 2 * row + 1, c.w, 2 * c.h, fit, bg);
                            if (mode == .half) {
                                c.put(col, row, '▀', .{ .fg = top, .bg = bottom });
                            } else {
                                const ramp = " .:-=+*#%@";
                                const sum = luminance(top) + luminance(bottom);
                                c.put(col, row, ramp[sum * ramp.len / (512 * 256)], .{});
                            }
                        }
                    }
                }
            },
        }
    }

    fn luminance(rgb: u32) u32 {
        return ((rgb >> 16) & 255) * 54 + ((rgb >> 8) & 255) * 183 + (rgb & 255) * 19;
    }

    /// Portable, participates in normal frame diffing. A cell represents two pixels.
    pub fn draw(im: Image, c: core.Canvas, fit: Fit, bg: core.Color) void {
        im.drawTo(c, .{ .fit = fit, .mode = .half, .background = bg });
    }

    /// Area-filtered text preview. Approximates four regions with two
    /// colors per cell. No heap allocations. Redraw only on image or
    /// geometry changes if the host keeps the underlying grid.
    pub fn drawQuadrants(im: Image, c: core.Canvas, fit: Fit, bg: core.Color) void {
        im.drawTo(c, .{ .fit = fit, .mode = .quadrants, .background = bg });
    }

    /// Map two vertical samples to a luminance glyph for monochrome outputs.
    pub fn drawMono(im: Image, c: core.Canvas, fit: Fit, bg: core.Color) void {
        im.drawTo(c, .{ .fit = fit, .mode = .mono, .background = bg });
    }
    /// Direct transmission only, quiet mode, cursor position preserved.
    pub fn kitty(im: Image, writer: anytype, id: u32, cols: u16, rows: u16) !void {
        if (id == 0 or cols == 0 or rows == 0) return error.InvalidPlacement;
        var offset: usize = 0;
        var buf: [4096]u8 = undefined;
        while (offset < im.bytes.len) {
            const chunk = im.bytes[offset..][0..@min(3072, im.bytes.len - offset)];
            try writer.writeAll("\x1b_G");
            if (offset == 0) try writer.print("a=T,f=24,s={d},v={d},i={d},c={d},r={d},C=1,", .{ im.w, im.h, id, cols, rows });
            offset += chunk.len;
            try writer.writeAll(if (offset == im.bytes.len) "q=2,m=0;" else "q=2,m=1;");
            try writer.writeAll(std.base64.standard.Encoder.encode(&buf, chunk));
            try writer.writeAll("\x1b\\");
        }
    }
    pub fn removeKitty(writer: anytype, id: u32) !void {
        if (id == 0) return error.InvalidPlacement;
        try writer.print("\x1b_Ga=d,d=I,i={d},q=2;\x1b\\", .{id});
    }
    fn index(rgb: u32) u4 {
        const luma = ((rgb >> 16) * 3 + ((rgb >> 8) & 255) * 6 + (rgb & 255)) / 10;
        return @intCast(((rgb >> 21) & 4) | ((rgb >> 14) & 2) | ((rgb >> 7) & 1) | if (luma > 164) @as(u32, 8) else 0);
    }
    /// Fixed 16-color palette, bands of six scanlines. Pass a buffered writer.
    pub fn sixel(im: Image, writer: anytype) !void {
        try writer.print("\x1bP0;0;0q\"1;1;{d};{d}", .{ im.w, im.h });
        for (0..16) |k| {
            const lo: usize = if (k >= 8) 32 else 0;
            const hi: usize = if (k >= 8) 100 else 72;
            try writer.print("#{d};2;{d};{d};{d}", .{ k, if (k & 4 != 0) hi else lo, if (k & 2 != 0) hi else lo, if (k & 1 != 0) hi else lo });
        }
        var band: [6][8192]u4 = undefined;
        var y: usize = 0;
        while (y < im.h) : (y += 6) {
            if (y > 0) try writer.writeByte('-');
            var used: u16 = 0;
            const limit = @min(6, im.h - y);
            for (0..limit) |i| for (0..im.w) |x| {
                const k = index(im.pixel(x, y + i));
                band[i][x] = k;
                used |= @as(u16, 1) << k;
            };
            while (used != 0) {
                const k: u4 = @intCast(@ctz(used));
                used &= used - 1;
                try writer.print("#{d}", .{k});
                var prev: u8 = 0;
                var run: usize = 0;
                for (0..im.w) |x| {
                    var bits: u8 = 0;
                    for (0..limit) |i| if (band[i][x] == k) {
                        bits |= @as(u8, 1) << @intCast(i);
                    };
                    if (run > 0 and (prev != bits or run == 255)) {
                        try sendRun(writer, prev, run);
                        run = 0;
                    }
                    prev = bits;
                    run += 1;
                }
                if (prev != 0) try sendRun(writer, prev, run);
                if (used != 0) try writer.writeByte('$');
            }
        }
        try writer.writeAll("\x1b\\");
    }
    fn sendRun(writer: anytype, bits: u8, n: usize) !void {
        if (n >= 4) {
            try writer.print("!{d}", .{n});
            try writer.writeByte(63 + bits);
        } else for (0..n) |_| try writer.writeByte(63 + bits);
    }
};
test "image bounds, half-block layout, sixel bands" {
    var g = try core.Grid.init(std.testing.allocator, 2, 1);
    defer g.deinit();
    const raw = [_]u8{ 255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255 };
    try std.testing.expectError(error.InvalidImage, Image.init(1024, 4096, &raw));
    const im = try Image.init(2, 2, &raw);
    im.draw(g.canvas(), .contain, 0);
    const left = g.canvas().get(0, 0);
    try std.testing.expect(left.style.fg == 0xff0000 and left.style.bg == 0x0000ff);
    var buf: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    const square = try Image.init(8, 7, &([_]u8{255} ** (8 * 7 * 3)));
    try square.sixel(stream.writer());
    try std.testing.expect(std.mem.endsWith(u8, stream.getWritten(), "#15!8~-#15!8@\x1b\\"));
}
test "kitty chunks are bounded and only include encoded pixel data" {
    var raw = [_]u8{27} ** (1025 * 3);
    const im = try Image.init(1025, 1, &raw);
    var buf: [4800]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try im.kitty(stream.writer(), 27, 20, 1);
    const b = stream.getWritten();
    const start = std.mem.indexOfScalar(u8, b, ';').? + 1;
    const tail = std.mem.indexOfPos(u8, b, start, "\x1b\\").?;
    try std.testing.expect(tail - start == 4096);
    try std.testing.expect(std.mem.endsWith(u8, b, "\x1b_Gq=2,m=0;Gxsb\x1b\\"));
    try Image.removeKitty(stream.writer(), 27);
}

test "mono image preserves black and white without color sequences" {
    var g = try core.Grid.init(std.testing.allocator, 2, 1);
    defer g.deinit();
    const im = try Image.init(2, 1, &.{ 0, 0, 0, 255, 255, 255 });
    im.drawMono(g.canvas(), .stretch, 0);
    try std.testing.expect(g.canvas().get(0, 0).cp == ' ' and g.canvas().get(1, 0).cp == '@');
}

/// A terminal cell has a single foreground and a single background color.
/// Filter an RGB24 image to a 2 × 2 grid per cell, then choose the best
/// two-color partition. A font with single-column Block Elements is needed.
const Quadrants = struct {
    const blocks = [_]u21{ ' ', '▘', '▝', '▀', '▖', '▌', '▞', '▛', '▗', '▚', '▐', '▜', '▄', '▙', '▟', '█' };
    const Color = [3]i32;
    // .cover can extend well beyond the visible grid. Use wide coordinates
    // even on wasm32, and only visit pixels inside the visible crop.
    const Mapping = struct {
        w: u64,
        h: u64,
        dx: i64,
        dy: i64,
        fn init(im: Image, cols: usize, rows: usize, fit: Fit) Mapping {
            const w = 2 * cols;
            const h = 2 * rows;
            const scaled_w = (4 * rows * im.w + im.h / 2) / im.h;
            const scaled_h = (cols * im.h + im.w / 2) / im.w;
            const width = switch (fit) {
                .stretch => w,
                .contain => @max(1, @min(w, scaled_w)),
                .cover => @max(w, scaled_w),
            };
            const height = switch (fit) {
                .stretch => h,
                .contain => @max(1, @min(h, scaled_h)),
                .cover => @max(h, scaled_h),
            };
            return .{
                .w = width,
                .h = height,
                .dx = @divFloor(@as(i64, @intCast(w)) - @as(i64, @intCast(width)), 2),
                .dy = @divFloor(@as(i64, @intCast(h)) - @as(i64, @intCast(height)), 2),
            };
        }
    };
    inline fn float(n: anytype) f64 {
        return @floatFromInt(n);
    }

    fn sample(im: Image, m: Mapping, x: i64, y: i64, bg: core.Color) Color {
        if (x < 0 or y < 0 or x >= m.w or y >= m.h)
            return .{ @intCast(bg >> 16 & 255), @intCast(bg >> 8 & 255), @intCast(bg & 255) };

        // The sample footprint is exactly im.w × im.h integer subunits.
        // Endpoint weights avoid the bias of rounding off edge pixels.
        const x0 = @as(u64, @intCast(x)) * im.w;
        const y0 = @as(u64, @intCast(y)) * im.h;
        const x1 = x0 + im.w;
        const y1 = y0 + im.h;
        const left: usize = @intCast(x0 / m.w);
        const top: usize = @intCast(y0 / m.h);
        const right: usize = @intCast((x1 + m.w - 1) / m.w);
        const bottom: usize = @intCast((y1 + m.h - 1) / m.h);
        if (right == left + 1 and bottom == top + 1) {
            const rgb = im.bytes[(top * im.w + left) * 3 ..][0..3];
            return .{ rgb[0], rgb[1], rgb[2] };
        }
        // Only the outer columns can have partial coverage. With just one
        // column, first accounts for both edges and last goes unused.
        const columns = right - left;
        const first = @min(x1, (left + 1) * m.w) - x0;
        const last = x1 - (right - 1) * m.w;
        // Flat backgrounds dominate screenshots. Stop checking on the first
        // different pixel, before paying for any weighted moments.
        const start = (top * im.w + left) * 3;
        const solid = im.bytes[start..][0..3].*;
        flat: {
            for (top..bottom) |j| {
                const pos = (j * im.w + left) * 3;
                for (std.mem.bytesAsSlice([3]u8, im.bytes[pos..][0 .. columns * 3])) |rgb| {
                    if (!std.mem.eql(u8, &rgb, &solid)) break :flat;
                }
            }
            return .{ solid[0], solid[1], solid[2] };
        }
        var sums: [3]u64 = @splat(0);
        var moment: u64 = 0;
        var lo: u32 = 65536;
        var hi: u32 = 0;
        var dark = im.bytes[0..3];
        var light = dark;
        for (top..bottom) |j| {
            const dy = @min(y1, (j + 1) * m.h) - @max(y0, j * m.h);
            const pos = (j * im.w + left) * 3;
            const pixels = std.mem.bytesAsSlice([3]u8, im.bytes[pos..][0 .. columns * 3]);
            for (pixels, 0..) |*rgb, i| {
                const dx = if (i == 0) first else if (i + 1 == columns) last else m.w;
                // Weights sum to im.w * im.h (at most 2^24), and luma
                // is below 2^16. Both accumulators fit in 56 bits.
                const weight = dx * dy;
                inline for (0..3) |c| sums[c] +%= weight *% rgb[c];
                const luma = @as(u32, rgb[0]) * 54 + @as(u32, rgb[1]) * 183 + @as(u32, rgb[2]) * 19;
                moment +%= weight *% (luma * luma);
                if (luma < lo) {
                    lo = luma;
                    dark = rgb;
                }
                if (luma > hi) {
                    hi = luma;
                    light = rgb;
                }
            }
        }
        const area = im.w * im.h;
        var result: Color = undefined;
        // Boost contrast for fine strokes. Match ImageDeck's estimates.
        // The amount vanishes at equal coverage and is bounded for outliers.
        if (hi - lo >= 24 * 256 and area > m.w * m.h) {
            const range = float(hi - lo);
            const mean = float(sums[0] * 54 + sums[1] * 183 + sums[2] * 19) / float(area);
            const sigma = @sqrt(@max(0, float(moment) / float(area) - mean * mean));
            const bias = (2 * mean - float(lo + hi)) / range;
            const edge = if (bias > 0) dark else light;
            const gain = @min(0.16, @abs(bias) * sigma * 0.65 / range);
            inline for (0..3) |c| {
                const avg = float(sums[c]) / float(area);
                result[c] = @intFromFloat(avg + (float(edge[c]) - avg) * gain + 0.5);
            }
        } else {
            inline for (0..3) |c| result[c] = @intCast((sums[c] + area / 2) / area);
        }
        return result;
    }

    inline fn average(total: Color, count: i32) core.Color {
        var rgb: core.Color = 0;
        inline for (total) |v| rgb = (rgb << 8) | @as(u32, @intCast(@divTrunc(v + @divTrunc(count, 2), count)));
        return rgb;
    }
    fn choose(points: [4]Color, background: core.Color) core.Cell {
        var sum: Color = @splat(0);
        for (points) |rgb| {
            inline for (0..3) |c| sum[c] += rgb[c];
        }
        // Maximize between-group variance. Ignoring symmetric foreground
        // and background permutations leaves just seven partitions.
        var best: i32 = 0;
        var mask: u4 = 0;
        var fg: u32 = 0;
        var bg: u32 = 0;
        // Specialize the channel indices and divisors for each partition.
        inline for ([_]u4{ 1, 2, 4, 8, 3, 5, 9 }, 0..) |bits, i| {
            const single = i < 4;
            const j = if (single) i else i - 3;
            const n: i32 = if (single) 1 else 2;
            var front: Color = undefined;
            var back: Color = undefined;
            var variance: i32 = 0;
            inline for (0..3) |c| {
                front[c] = points[j][c] + (if (single) 0 else points[0][c]);
                back[c] = sum[c] - front[c];
                const d = 4 * front[c] - n * sum[c];
                variance += d * d;
            }
            const score = variance * (if (single) @as(i32, 4) else 3);
            if (score > best) {
                best = score;
                mask = bits;
                fg = average(front, n);
                bg = average(back, 4 - n);
            }
        }
        if (mask == 0) {
            fg = average(sum, 4);
            bg = fg;
        } else if (fg == background) {
            mask = ~mask;
            std.mem.swap(u32, &fg, &bg);
        }
        return .{ .cp = blocks[mask], .style = .{ .fg = fg, .bg = bg } };
    }
};
test "quadrant blocks exactly reproduce all 16 two-color patterns" {
    var g = try core.Grid.init(std.testing.allocator, 1, 1);
    defer g.deinit();
    var data: [12]u8 = undefined;
    const im = try Image.init(2, 2, &data);
    for (0..16) |mask| {
        for (0..4) |i| @memset(data[i * 3 ..][0..3], if (mask >> @intCast(i) & 1 == 1) 0 else 255);
        im.drawQuadrants(g.canvas(), .stretch, 0xffffff);
        const cell = g.canvas().get(0, 0);
        const bits = std.mem.indexOfScalar(u21, &Quadrants.blocks, cell.cp).?;
        for (0..4) |i| {
            const actual = if (bits >> @intCast(i) & 1 == 1) cell.style.fg else cell.style.bg;
            try std.testing.expectEqual(im.pixel(i % 2, i / 2), actual);
        }
    }
}

test "quadrants integrate fractional edges, reduce checkerboards and crop at center" {
    var g = try core.Grid.init(std.testing.allocator, 1, 1);
    defer g.deinit();
    var pixels: [8 * 8 * 3]u8 = @splat(255);
    for (0..4) |i| @memset(pixels[i * 9 ..][0..3], 0);
    const im = try Image.init(3, 4, pixels[0..36]);
    im.drawQuadrants(g.canvas(), .stretch, 0xffffff);
    const fractional = g.canvas().get(0, 0);
    try std.testing.expect(fractional.cp == '▌' and fractional.style.bg == 0xffffff);
    try std.testing.expectEqual(0x666666, fractional.style.fg);
    im.drawQuadrants(g.canvas(), .cover, 0);
    try std.testing.expectEqual(0xffffff, g.canvas().get(0, 0).style.bg);
    try std.testing.expectEqual(' ', g.canvas().get(0, 0).cp);

    for (0..64) |i| @memset(pixels[3 * i ..][0..3], if ((i + i / 8) % 2 == 1) 255 else 0);
    const checker = try Image.init(8, 8, &pixels);
    checker.drawQuadrants(g.canvas(), .stretch, 0);
    try std.testing.expectEqual(0x808080, g.canvas().get(0, 0).style.bg);
    try std.testing.expectEqual(' ', g.canvas().get(0, 0).cp);
}

test "quadrant weights match counting individual subunits across scales" {
    // Limit contrast to isolate area averaging from the fine-stroke boost.
    var pixels: [7 * 5 * 3]u8 = undefined;
    for (&pixels, 0..) |*v, i| v.* = @intCast(122 + (i * 11) % 23);
    const im = try Image.init(7, 5, &pixels);
    for (1..12) |w| {
        for (1..10) |h| {
            const m = Quadrants.Mapping{ .w = w, .h = h, .dx = 0, .dy = 0 };
            for (0..w) |x| {
                for (0..h) |y| {
                    var sum: Quadrants.Color = @splat(0);
                    for (0..im.h) |dy| {
                        const row = (y * im.h + dy) / h;
                        for (0..im.w) |dx| {
                            const col = (x * im.w + dx) / w;
                            inline for (0..3) |k| sum[k] += pixels[(row * im.w + col) * 3 + k];
                        }
                    }
                    const area: i32 = @intCast(im.w * im.h);
                    for (&sum) |*v| v.* = @divTrunc(v.* + @divTrunc(area, 2), area);
                    try std.testing.expectEqual(sum, Quadrants.sample(im, m, @intCast(x), @intCast(y), 0));
                }
            }
        }
    }
}

test "quadrants retain the first contrasting edge and partition on ties" {
    // 61 * 54 == 18 * 183. Both dark pixels have identical luma.
    var pixels = [_]u8{ 61, 0, 0, 0, 18, 0 } ++ [_]u8{255} ** 18;
    const im = try Image.init(4, 2, &pixels);
    const m = Quadrants.Mapping{ .w = 1, .h = 1, .dx = 0, .dy = 0 };
    try std.testing.expectEqual(Quadrants.Color{ 179, 166, 164 }, Quadrants.sample(im, m, 0, 0, 0));
    for (&pixels) |*v| v.* = 255 - v.*;
    try std.testing.expectEqual(Quadrants.Color{ 76, 89, 91 }, Quadrants.sample(im, m, 0, 0, 0));

    const cell = Quadrants.choose(.{ .{ 255, 0, 0 }, .{ 0, 255, 0 }, .{ 0, 0, 255 }, .{ 0, 0, 0 } }, 0);
    try std.testing.expectEqual('▘', cell.cp);
    try std.testing.expectEqual(0xff0000, cell.style.fg);
    try std.testing.expectEqual(0x005555, cell.style.bg);
}

test "quadrants honor empty and nested views and extreme aspect ratios" {
    var g = try core.Grid.init(std.testing.allocator, 7, 1);
    defer g.deinit();
    const canvas = g.canvas();
    canvas.fill(canvas.bounds(), '.', .{});
    const data = [_]u8{255} ** (8192 * 3);
    const tall = try Image.init(1, 8192, &data);
    tall.drawQuadrants(canvas.view(.{ .w = 0, .h = 1 }), .stretch, 0);
    tall.drawQuadrants(canvas.view(.{ .x = 1, .w = 5, .h = 1 }), .contain, 0x123456);
    for (0..7) |i| {
        const cell = canvas.get(i, 0);
        switch (i) {
            0, 6 => try std.testing.expectEqual('.', cell.cp),
            3 => try std.testing.expect(cell.cp == '▌' and cell.style.fg == 0xffffff and cell.style.bg == 0x123456),
            else => try std.testing.expect(cell.cp == ' ' and cell.style.bg == 0x123456),
        }
    }
    var column = try core.Grid.init(std.testing.allocator, 1, 8192);
    defer column.deinit();
    const wide = try Image.init(8192, 1, &data);
    wide.drawQuadrants(column.canvas(), .cover, 0);
    for (column.cells) |cell| try std.testing.expectEqual(0xffffff, cell.style.bg);
}

test "thin images remain visible in half-block and mono contain previews" {
    const a = std.testing.allocator;
    const white = [_]u8{255} ** (96 * 3);
    var g = try core.Grid.init(a, 8, 4);
    defer g.deinit();
    for ([_]Image{ try Image.init(96, 1, &white), try Image.init(1, 96, &white) }) |im| {
        im.drawMono(g.canvas(), .contain, 0);
        var visible: usize = 0;
        for (g.cells) |cell| visible += @intFromBool(cell.cp != ' ');
        try std.testing.expectEqual(if (im.h == 1) @as(usize, 8) else 4, visible);
        im.draw(g.canvas(), .contain, 0);
        visible = 0;
        for (g.cells) |cell| {
            visible += @intFromBool(cell.style.fg == 0xffffff);
            visible += @intFromBool(cell.style.bg == 0xffffff);
        }
        try std.testing.expectEqual(8, visible);
    }
}

test "quadrant solid samples check all rows and preserve the last contrasting pixel" {
    var pixels: [3 * 5 * 3]u8 = @splat(0);
    const im = try Image.init(3, 5, &pixels);
    const m = Quadrants.Mapping{ .w = 1, .h = 1, .dx = 0, .dy = 0 };
    try std.testing.expectEqual(Quadrants.Color{ 0, 0, 0 }, Quadrants.sample(im, m, 0, 0, 0xffffff));
    pixels[pixels.len - 1] = 255;
    // Pure blue is below the luma contrast threshold, so use the exact mean.
    try std.testing.expectEqual(Quadrants.Color{ 0, 0, 17 }, Quadrants.sample(im, m, 0, 0, 0xffffff));
}

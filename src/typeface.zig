//! Single-line text for RGB surfaces. Inter and the optional fixed-pitch
//! Noto Sans Mono outlines are licensed under OFL 1.1 (see NOTICE).
//! No font parsing, heap allocations, mutable global state or file I/O.
const std = @import("std");
const raster = @import("raster.zig");
const Canvas = raster.Canvas;
pub const PackedAtlas = @import("packed_atlas.zig");

pub const Style = struct {
    /// Pixels per em. Accepted range 1..256.
    size: f32 = 16,
    /// 0xRRGGBB
    color: u32 = 0xffffff,
    alpha: u8 = 255,
    bold: bool = false,
    /// Additional pixels between adjacent glyphs. Accepted range -64..64.
    tracking: f32 = 0,
    /// Optional coverage atlas for scalars absent from the built-in face.
    fallback: ?Fallback = null,
};

/// An externally rasterized, single-channel, tightly packed alpha glyph.
/// All coordinates are in output pixels. Top is measured from the top of the em.
/// The borrowed mask must remain valid until the next lookup.
pub const Mask = struct {
    bytes: []const u8,
    w: usize,
    h: usize,
    left: i32 = 0,
    top: i32 = 0,
    advance: f32,

    fn valid(m: Mask) bool {
        return m.w <= 512 and m.h <= 512 and m.w * m.h == m.bytes.len and
            m.left >= -512 and m.left <= 512 and m.top >= -512 and m.top <= 512 and
            m.advance >= 0 and m.advance <= 512;
    }
};

pub const Fallback = struct {
    context: *const anyopaque,
    lookup: *const fn (context: *const anyopaque, scalar: u21, size: f32, bold: bool) ?Mask,
};

/// Top of the em line box, not the baseline. Returns the logical advance in pixels.
pub fn text(c: Canvas, x: f32, y: f32, str: []const u8, s: Style) f32 {
    if (!std.math.isFinite(x) or !std.math.isFinite(y)) return 0;
    return layout(c, x, y, str, s, null, proportional(s), null);
}

/// The same kerning, tracking and fallback decisions as text().
pub fn width(str: []const u8, s: Style) f32 {
    return layout(null, 0, 0, str, s, null, proportional(s), null);
}

fn proportional(s: Style) Face {
    return if (s.bold) semibold else regular;
}

/// Fixed-pitch outlines for drawing on a terminal grid. Each built-in
/// character advances one column. Coverage masks keep their native size
/// and are centered within the scalar's columns. As with proportional
/// text, check metrics for missing glyphs before committing a frame.
pub const Mono = struct {
    /// Pixels per column (1..256). Set Style.size to the desired em height.
    pitch: f32,
    /// Slant the built-in outlines. External masks are supplied as-is.
    oblique: bool = false,

    fn face(s: Style) Face {
        return if (s.bold) Face.init(@embedFile("fonts/mono-700.bin")) else Face.init(@embedFile("fonts/mono-400.bin"));
    }

    pub fn text(mono: Mono, c: Canvas, x: f32, y: f32, str: []const u8, s: Style) f32 {
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return 0;
        return layout(c, x, y, str, s, null, face(s), mono);
    }

    pub fn metrics(mono: Mono, str: []const u8, s: Style) Metrics {
        return measure(str, s, face(s), mono);
    }
};

/// Single-line geometry at (0,0), independent of opacity and clipping.
/// Bounds enclose outline control points and the rectangles of raster masks.
/// Space contributes to advance. Without ink all four edges are zero.
pub const Metrics = extern struct {
    advance: f32 = 0,
    baseline: f32 = 0,
    left: f32 = 0,
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    /// External masks found at this size.
    fallback: u32 = 0,
    /// Scalars drawn as the replacement glyph.
    missing: u32 = 0,

    fn include(self: *Metrics, x: f32, y: f32) void {
        self.left = @min(self.left, x);
        self.top = @min(self.top, y);
        self.right = @max(self.right, x);
        self.bottom = @max(self.bottom, y);
    }
};

/// Use width for just the advance. This also visits the glyph outlines.
/// Mask positions round to full pixels. Leave a pixel of padding when positioning.
pub fn metrics(str: []const u8, s: Style) Metrics {
    return measure(str, s, proportional(s), null);
}

fn measure(str: []const u8, s: Style, face: Face, grid: ?Mono) Metrics {
    var m = Metrics{ .left = std.math.inf(f32), .top = std.math.inf(f32), .right = -std.math.inf(f32), .bottom = -std.math.inf(f32) };
    m.advance = layout(null, 0, 0, str, s, &m, face, grid);
    if (m.left > m.right) {
        m.left = 0;
        m.right = 0;
        m.top = 0;
        m.bottom = 0;
    }
    return m;
}

/// Draw pixels returned by an external shaper or coverage atlas.
pub fn mask(c: Canvas, x: f32, y: f32, m: Mask, color: u32, alpha: u8) void {
    if (!m.valid() or !visible(c, x, y, 1024) or alpha == 0) return;
    const px: i32 = @as(i32, @intFromFloat(@round(x))) + m.left;
    const py: i32 = @as(i32, @intFromFloat(@round(y))) + m.top;
    for (0..m.h) |j| {
        for (0..m.w) |i| {
            const a = (@as(u16, m.bytes[j * m.w + i]) * alpha + 127) / 255;
            if (a != 0) c.pixel(px + @as(i32, @intCast(i)), py + @as(i32, @intCast(j)), color, @intCast(a));
        }
    }
}

fn asFloat(u: anytype) f32 {
    return @floatFromInt(u);
}

fn visible(c: Canvas, x: f32, y: f32, margin: f32) bool {
    return x + margin >= asFloat(c.bounds.x0) and y + margin >= asFloat(c.bounds.y0) and
        x - margin <= asFloat(c.bounds.x1) and y - margin <= asFloat(c.bounds.y1);
}

fn layout(target: ?Canvas, x: f32, y: f32, str: []const u8, s: Style, bounds: ?*Metrics, f: Face, grid: ?Mono) f32 {
    if (!(s.size >= 1 and s.size <= 256 and s.tracking >= -64 and s.tracking <= 64)) return 0;
    if (grid) |m| if (!(m.pitch >= 1 and m.pitch <= 256)) return 0;
    if (bounds) |b| b.baseline = s.size * 0.864;
    const shape = Shape.init(s.size, grid);
    var remaining = str;
    var pen: f32 = 0;
    var prev: ?usize = null;
    while (remaining.len != 0) {
        if (remaining.len != str.len) pen += s.tracking;
        const cp = next(&remaining);
        const id = f.lookup(cp);
        if (id == f.count - 1 and cp >= 0xa0 and cp != 0xfffd) {
            if (s.fallback) |fallback| {
                if (fallback.lookup(fallback.context, cp, s.size, s.bold)) |m| {
                    if (m.valid()) {
                        const advance = if (grid) |mo| mo.pitch * asFloat(@import("unicode.zig").cellWidth(cp)) else m.advance;
                        const origin = pen + (advance - m.advance) * 0.5;
                        if (target) |c| mask(c, x + origin, y, m, s.color, s.alpha);
                        if (bounds) |b| {
                            b.fallback +|= 1;
                            if (m.w != 0 and m.h != 0) {
                                const left = @round(origin) + asFloat(m.left);
                                const top = asFloat(m.top);
                                b.include(left, top);
                                b.include(left + asFloat(m.w), top + asFloat(m.h));
                            }
                        }
                        pen += advance;
                        prev = null;
                        continue;
                    }
                }
            }
        }
        const entry = f.entry(id);
        if (prev) |row| {
            const adjustment: i8 = @bitCast(f.kern[row + entry[8]]);
            pen += asFloat(adjustment) * s.size / 256;
        }
        prev = @as(usize, entry[7]) * f.cols;
        if (bounds) |b| {
            if (id == f.count - 1) b.missing +|= 1;
            const outline = f.ink[read16(entry, 4)..];
            for (0..entry[6]) |i| {
                const p = shape.pointAt(outline, i, pen, b.baseline);
                b.include(p.x, p.y);
            }
        }
        if (target) |c| {
            const margin = if (grid) |m| @max(m.pitch, s.size * 2 + 2) else s.size * 2 + 2;
            if (entry[6] > 0 and s.alpha > 0 and visible(c, x + pen, y, margin))
                paint(c, x + pen, y, f.ink[read16(entry, 4)..], entry[6], s, shape);
        }
        pen += if (grid) |m| m.pitch else asFloat(read16(entry, 2)) * s.size / 2048;
    }
    return pen;
}

// Malformed sequences consume one byte.
fn next(bytes: *[]const u8) u21 {
    const b = bytes.*;
    bytes.* = b[1..];
    if (b[0] < 0x80) return b[0];
    const n = std.unicode.utf8ByteSequenceLength(b[0]) catch return 0xfffd;
    if (b.len < n) return 0xfffd;
    const cp = std.unicode.utf8Decode(b[0..n]) catch return 0xfffd;
    bytes.* = b[n..];
    return cp;
}

const regular = Face.init(@embedFile("fonts/ui-400.bin"));
const semibold = Face.init(@embedFile("fonts/ui-600.bin"));

fn read16(bytes: []const u8, at: usize) usize {
    return std.mem.readInt(u16, bytes[at..][0..2], .little);
}

// Private immutable tables generated by fonts/generate.py. The first 95
// entries are printable ASCII. Each record holds a scalar, advance, byte
// offset, point count and two indices into the compact kerning matrix.
const Face = struct {
    count: usize,
    cols: usize,
    index: []const u8,
    kern: []const u8,
    ink: []const u8,

    fn init(bytes: []const u8) Face {
        const n = read16(bytes, 0);
        const offset = 4 + n * 9;
        const end = offset + @as(usize, bytes[2]) * bytes[3];
        return .{
            .count = n,
            .cols = bytes[3],
            .index = bytes[4..offset],
            .kern = bytes[offset..end],
            .ink = bytes[end..],
        };
    }

    fn entry(f: Face, id: usize) []const u8 {
        return f.index[id * 9 ..][0..9];
    }

    fn lookup(f: Face, cp: u21) usize {
        if (cp >= ' ' and cp <= '~') return cp - ' ';
        var lo: usize = 95;
        var hi = f.count;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const code = read16(f.entry(mid), 0);
            if (code == cp) return mid;
            if (code < cp) lo = mid + 1 else hi = mid;
        }
        return f.count - 1;
    }
};

const Point = struct {
    x: f32,
    y: f32,
    control: bool = false,
    last: bool = false,

    fn midpoint(a: Point, b: Point) Point {
        return .{ .x = (a.x + b.x) * 0.5, .y = (a.y + b.y) * 0.5 };
    }
};

// Coverage is the prefix sum of signed edge areas in each scanline.
// A narrow strip keeps stack use independent of font size. Inter outlines
// contain quadratic curves and implied midpoints between consecutive controls.
const Strip = struct {
    deltas: []f32,
    stride: usize,
    y: usize,
    h: usize,

    fn outline(strip: Strip, points: []const Point) void {
        var i: usize = 0;
        while (i < points.len) {
            const first = points[i];
            var last = first;
            var control: ?Point = null;
            i += 1;
            while (!points[i - 1].last) : (i += 1) {
                const p = points[i];
                if (p.control) {
                    if (control) |q| {
                        const mid = q.midpoint(p);
                        strip.curve(last, q, mid);
                        last = mid;
                    }
                    control = p;
                } else {
                    if (control) |q| strip.curve(last, q, p) else strip.line(last, p);
                    last = p;
                    control = null;
                }
            }
            if (control) |q| strip.curve(last, q, first) else strip.line(last, first);
        }
    }

    fn curve(strip: Strip, a: Point, q: Point, b: Point) void {
        if (@max(a.y, q.y, b.y) <= asFloat(strip.y) or @min(a.y, q.y, b.y) >= asFloat(strip.y + strip.h)) return;
        // At most 1/16 px deviation from the quadratic on either axis.
        const ax = a.x - 2 * q.x + b.x;
        const ay = a.y - 2 * q.y + b.y;
        const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(@sqrt(4 * @max(@abs(ax), @abs(ay)))))));
        const dt = 1.0 / asFloat(steps);
        var p = a;
        for (1..steps) |i| {
            const t = asFloat(i) * dt;
            const to = Point{
                .x = a.x + t * (2 * (q.x - a.x) + t * ax),
                .y = a.y + t * (2 * (q.y - a.y) + t * ay),
            };
            strip.line(p, to);
            p = to;
        }
        strip.line(p, b);
    }

    fn line(strip: Strip, p: Point, q: Point) void {
        const a = if (p.y < q.y) p else q;
        const b = if (p.y < q.y) q else p;
        const y0 = @max(a.y, asFloat(strip.y));
        const y1 = @min(b.y, asFloat(strip.y + strip.h));
        if (y1 <= y0) return;
        const sign: f32 = if (p.y < q.y) 1 else -1;
        const slope = (b.x - a.x) / (b.y - a.y);
        var row = @as(usize, @intFromFloat(y0));
        var top = y0;
        var xt = a.x + (top - a.y) * slope;
        while (top < y1) : (row += 1) {
            const bottom = @min(y1, asFloat(row + 1));
            const xb = a.x + (bottom - a.y) * slope;
            const dy = sign * (bottom - top);
            const left = @min(xt, xb);
            const right = @max(xt, xb);
            const first: usize = @intFromFloat(left);
            const end: usize = @intFromFloat(right);
            const diff = strip.deltas[(row - strip.y) * strip.stride ..][0..strip.stride];
            if (first == end) {
                const w = (left + right) * 0.5 - asFloat(first);
                diff[first] += dy * (1 - w);
                diff[first + 1] += dy * w;
            } else {
                const k = dy / (right - left);
                for (first..end + 1) |i| {
                    const u = @max(left, asFloat(i));
                    const v = @min(right, asFloat(i + 1));
                    const w = (u + v) * 0.5 - asFloat(i);
                    const delta = k * (v - u);
                    diff[i] += delta * (1 - w);
                    diff[i + 1] += delta * w;
                }
            }
            top = bottom;
            xt = xb;
        }
    }
};

/// The same transform bounds and rasterizes an outline. The Noto subset
/// occupies 600 units per 1000 em. Center it in wide columns and reserve
/// the side bearings for the slant in oblique runs.
const Shape = struct {
    sx: f32,
    sy: f32,
    offset: f32 = 0,
    shear: f32 = 0,

    fn init(size: f32, grid: ?Mono) Shape {
        const scale = size / 1024;
        const mono = grid orelse return .{ .sx = scale, .sy = scale };
        const w = @min(size * 0.6, mono.pitch);
        const shear: f32 = if (mono.oblique) 0.18 * w else 0;
        return .{
            .sx = (w - 1.26 * shear) / (1024 * 0.6),
            .sy = scale,
            .offset = (mono.pitch - w) / 2 + 0.25 * shear,
            .shear = shear / 1024,
        };
    }

    fn pointAt(self: Shape, bytes: []const u8, i: usize, x: f32, baseline: f32) Point {
        const bits = std.mem.readInt(u24, bytes[i * 3 ..][0..3], .little);
        const up = asFloat((bits >> 11) & 2047) - 384;
        return .{
            .x = x + (asFloat(bits & 2047) - 256) * self.sx + self.offset + up * self.shear,
            .y = baseline - up * self.sy,
            .control = bits & 0x400000 != 0,
            .last = bits & 0x800000 != 0,
        };
    }
};

fn paint(c: Canvas, x: f32, y: f32, bytes: []const u8, count: usize, s: Style, shape: Shape) void {
    var storage: [96]Point = undefined;
    const points = storage[0..count];
    const baseline = y + s.size * 0.864;
    var left = x;
    var right = x;
    var top = baseline;
    var bottom = baseline;
    for (points, 0..) |*pt, i| {
        pt.* = shape.pointAt(bytes, i, x, baseline);
        left = @min(left, pt.x);
        right = @max(right, pt.x);
        top = @min(top, pt.y);
        bottom = @max(bottom, pt.y);
    }
    left = @floor(left) - 1;
    top = @floor(top);
    if (left >= asFloat(c.bounds.x1) or top >= asFloat(c.bounds.y1) or right <= asFloat(c.bounds.x0) or bottom <= asFloat(c.bounds.y0)) return;
    for (points) |*pt| {
        pt.x -= left;
        pt.y -= top;
    }
    const px: i32 = @intFromFloat(left);
    const py: i32 = @intFromFloat(top);
    const stride = 2 + @as(usize, @intFromFloat(@ceil(right) - left));
    const rows: usize = @intFromFloat(@ceil(bottom) - top);
    var scratch: [3072]f32 = undefined;
    const chunk = scratch.len / stride;
    var start: usize = 0;
    while (start < rows) : (start += chunk) {
        const n = @min(chunk, rows - start);
        const strip = Strip{ .deltas = scratch[0 .. n * stride], .stride = stride, .y = start, .h = n };
        @memset(strip.deltas, 0);
        strip.outline(points);
        for (0..n) |dy| {
            var sum: f32 = 0;
            for (strip.deltas[dy * stride ..][0..stride], 0..) |delta, dx| {
                sum += delta;
                const a: u8 = @intFromFloat(@min(1, @abs(sum)) * asFloat(s.alpha) + 0.5);
                if (a != 0) c.pixel(px + @as(i32, @intCast(dx)), py + @as(i32, @intCast(dy + start)), s.color, a);
            }
        }
    }
}

test "kerning and tracking at fractional sizes" {
    const t = std.testing;
    try t.expect(width("AV", .{}) < width("A", .{}) + width("V", .{}));
    try t.expect(width("iii", .{}) < width("WWW", .{}));
    try t.expectEqual(width("UI", .{}) + 2, width("UI", .{ .tracking = 2 }));
    var dst: [256 * 128 * 3]u8 = @splat(0);
    const surface = try raster.Surface.init(256, 128, &dst);
    const msg = "Tidal Kit ↗";
    const style = Style{ .bold = true, .size = 34.8, .tracking = -0.3 };
    try t.expectEqual(width(msg, style), text(surface.canvas(), 4.5, 2.8, msg, style));
    try t.expect(std.mem.indexOfNone(u8, &dst, &.{ 0, 255 }) != null);
}

/// Borrowed, fixed-size alpha atlas. Keep the atlas and its data alive
/// through all draws. Glyphs must be sorted by scalar, without duplicates.
/// This atlas matches one size and uses the same masks for both weights.
pub const Atlas = struct {
    pub const Glyph = struct { scalar: u21, mask: Mask };
    size: f32,
    glyphs: []const Glyph,

    pub fn fallback(a: *const Atlas) Fallback {
        return .{ .context = a, .lookup = find };
    }

    fn find(ctx: *const anyopaque, scalar: u21, size: f32, _: bool) ?Mask {
        const a: *const Atlas = @ptrCast(@alignCast(ctx));
        if (size != a.size) return null;
        var lo: usize = 0;
        var hi = a.glyphs.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const glyph = a.glyphs[mid];
            if (glyph.scalar == scalar) return glyph.mask;
            if (glyph.scalar < scalar) lo = mid + 1 else hi = mid;
        }
        return null;
    }
};

test "embedded outline records are complete, ordered and draw at all sizes" {
    const t = std.testing;
    var dst: [320 * 310 * 3]u8 = @splat(0);
    const c = (try raster.Surface.init(320, 310, &dst)).canvas();
    for ([_]Face{ regular, semibold }, 0..) |face, n| {
        try t.expectEqual(222, face.count);
        for (0..face.count) |i| {
            const data = face.entry(i);
            const cp: u21 = @intCast(read16(data, 0));
            try t.expectEqual(i, face.lookup(cp));
            try t.expect(data[6] <= 96);
            try t.expect(@as(usize, data[7]) * face.cols + face.cols <= face.kern.len);
            try t.expect(data[8] < face.cols);
            const offset = read16(data, 4);
            const end = offset + @as(usize, data[6]) * 3;
            try t.expect(end <= face.ink.len);
            if (data[6] > 0) try t.expect(face.ink[end - 1] & 128 != 0);
            var buf: [4]u8 = undefined;
            const count = try std.unicode.utf8Encode(cp, &buf);
            const msg = buf[0..count];
            const style = Style{ .size = if (i % 2 == 0) 15.5 else 29, .bold = n == 1 };
            try t.expectEqual(width(msg, style), text(c, 18.25, 26.5, msg, style));
        }
        for ([_]f32{ 1, 8.25, 53.3, 256 }) |sz| {
            for ([_][]const u8{ "@", "g", "É", "¿", "Å", "Æ", "↗" }) |msg| {
                _ = text(c, 0, 13.125, msg, .{ .size = sz, .bold = n == 1 });
            }
        }
    }
}

test "unavailable characters, controls, malformed utf8 and bounded coordinates" {
    const t = std.testing;
    var dst: [8 * 8 * 3]u8 = @splat(0);
    const c = (try raster.Surface.init(8, 8, &dst)).canvas();
    for ([_][]const u8{ "海", "\x1b", "\xff", "\x00", "\n" }) |m| {
        try t.expectEqual(width("�", .{}), width(m, .{}));
    }
    try t.expectEqual(0, text(c, std.math.nan(f32), 0, "A", .{}));
    try t.expectEqual(0, text(c, 0, 0, "A", .{ .size = std.math.inf(f32) }));
    try t.expectEqual(0, text(c, 0, 0, "A", .{ .tracking = std.math.nan(f32) }));
    _ = text(c, 0, 0, "Aa", .{ .alpha = 0 });
    _ = text(c, std.math.floatMax(f32), 0, "Aa", .{});
    _ = text(c, 0, 0, "A", .{ .size = 257 });
    try t.expect(std.mem.allEqual(u8, &dst, 0));
}

test "fixed-size external coverage, atlas lifetimes and clipping" {
    const t = std.testing;
    var dst: [8 * 8 * 3]u8 = @splat(0);
    const c = (try raster.Surface.init(8, 8, &dst)).canvas();
    const a = Atlas{ .size = 12, .glyphs = &.{
        .{ .scalar = '月', .mask = .{ .w = 2, .h = 2, .bytes = &.{ 255, 128, 64, 0 }, .advance = 7.5 } },
        .{ .scalar = '海', .mask = .{ .w = 2, .h = 1, .bytes = &.{ 255, 255 }, .advance = 8 } },
    } };
    const style = Style{ .fallback = a.fallback(), .size = 12, .tracking = 1 };
    try t.expectEqual(16.5, width("海月", style));
    try t.expectEqual(7.5, text(c.clip(.{ .x = 1, .y = 0, .w = 1, .h = 2 }), 0, 0, "月", style));
    try t.expectEqual(0, dst[0]);
    try t.expectEqual(128, dst[3]);
    try t.expectEqual(width("�", .{}), width("海", .{ .fallback = a.fallback() }));
    mask(c, 0, 0, .{ .bytes = &.{}, .w = std.math.maxInt(usize), .h = 1, .advance = 3 }, 0xffffff, 255);
    try t.expectEqual(0, dst[0]);
}

test "metrics distinguish visible ink, advance, overhangs, external masks and substitutions" {
    const t = std.testing;
    const space = metrics("   ", .{});
    try t.expect(space.advance > 0);
    try t.expectEqual(0, space.left);
    try t.expectEqual(0, space.right);
    try t.expectEqual(0, space.top);
    try t.expectEqual(0, space.bottom);
    try t.expectEqual(16 * @as(f32, 0.864), space.baseline);
    const pair = metrics("AV", .{ .size = 26.25, .bold = true, .alpha = 0 });
    try t.expect(pair.right > pair.left and pair.top < pair.bottom);
    try t.expectEqual(width("AV", .{ .size = 26.25, .bold = true }), pair.advance);
    try t.expectEqual(0, pair.missing);
    const bad = metrics("X", .{ .tracking = std.math.inf(f32) });
    try t.expectEqual(Metrics{}, bad);

    const atlas = Atlas{ .size = 16, .glyphs = &.{
        .{ .scalar = '月', .mask = .{ .bytes = &.{}, .w = 0, .h = 0, .advance = 6 } },
        .{ .scalar = '海', .mask = .{ .bytes = &.{ 200, 1 }, .w = 1, .h = 2, .left = -3, .top = -1, .advance = 9.5 } },
    } };
    const style = Style{ .fallback = atlas.fallback(), .tracking = 1.25 };
    const labels = metrics("海月海", style);
    try t.expectEqual(3, labels.fallback);
    try t.expectEqual(-3, labels.left);
    try t.expectEqual(16, labels.right);
    try t.expectEqual(-1, labels.top);
    try t.expectEqual(1, labels.bottom);
    try t.expectEqual(27.5, labels.advance);
    try t.expectEqual(0, labels.missing);
    try t.expectEqual(3, metrics("空\xff\n", style).missing);
    const overlap = metrics("ii", .{ .tracking = -32 });
    try t.expect(overlap.left < overlap.advance and overlap.advance < 0 and overlap.right > 0);
}

test "visible pixels of every built-in shape stay inside its outline bounds" {
    const t = std.testing;
    const w = 96;
    const h = 84;
    var dst: [w * h * 3]u8 = undefined;
    const c = (try raster.Surface.init(w, h, &dst)).canvas();
    for ([_]Face{ regular, semibold }, 0..) |face, n| {
        for (0..face.count) |i| {
            var buf: [4]u8 = undefined;
            const len = try std.unicode.utf8Encode(@intCast(read16(face.entry(i), 0)), &buf);
            const msg = buf[0..len];
            const style = Style{ .size = 39.75, .bold = n == 1 };
            const m = metrics(msg, style);
            @memset(&dst, 0);
            try t.expectEqual(m.advance, text(c, 18, 16, msg, style));
            for (0..w * h) |j| {
                if (dst[3 * j] == 0) continue;
                const x = asFloat(j % w) - 18;
                const y = asFloat(j / w) - 16;
                try t.expect(x < m.right and y < m.bottom and x + 1 > m.left and y + 1 > m.top);
            }
        }
    }
}

test {
    _ = PackedAtlas;
}

test "mono outlines preserve the terminal pitch, baseline and cell edges at either weight" {
    const t = std.testing;
    var dst: [64 * 48 * 3]u8 = @splat(0);
    const c = (try raster.Surface.init(64, 48, &dst)).canvas();
    for ([_]bool{ false, true }) |bold| {
        const style = Style{ .size = 18, .bold = bold };
        const face = Mono.face(style);
        try t.expectEqual(regular.count, face.count);
        for ([_]bool{ false, true }) |oblique| {
            const face_grid = Mono{ .pitch = 10, .oblique = oblique };
            for (0..face.count) |i| {
                const data = face.entry(i);
                const cp: u21 = @intCast(read16(data, 0));
                try t.expectEqual(i, face.lookup(cp));
                try t.expectEqual(i, regular.lookup(cp));
                try t.expect(data[6] <= 96);
                try t.expect(read16(data, 4) + @as(usize, data[6]) * 3 <= face.ink.len);
                var buf: [4]u8 = undefined;
                const count = try std.unicode.utf8Encode(cp, &buf);
                const msg = buf[0..count];
                const m = face_grid.metrics(msg, style);
                try t.expect(m.left >= 0 and m.right <= 10);
                try t.expectEqual(10, m.advance);
                try t.expectEqual(m.advance, face_grid.text(c, 10, 4, msg, style));
            }
            try t.expectEqual(60, face_grid.metrics("iiiiWW", style).advance);
            try t.expectEqual(60, face_grid.text(c, 0, 0, "←→AB↗↘", style));
        }
    }
    for ([_]f32{ 0, -1, 257, std.math.inf(f32), std.math.nan(f32) }) |pitch| {
        const bad = Mono{ .pitch = pitch };
        try t.expectEqual(0, bad.text(c, 0, 0, "Q", .{}));
        try t.expectEqual(Metrics{}, bad.metrics("Q", .{}));
    }
}

test "mono centers a CJK coverage mask inside two columns and advances by cell width" {
    const t = std.testing;
    var bytes: [40 * 21 * 3]u8 = @splat(0);
    const surface = try raster.Surface.init(40, 21, &bytes);
    const grid = Mono{ .pitch = 10 };
    const atlas = Atlas{ .size = 18, .glyphs = &.{
        .{ .scalar = '字', .mask = .{ .bytes = &.{255}, .w = 1, .h = 1, .advance = 2, .top = 8 } },
    } };
    const style = Style{ .size = 18, .fallback = atlas.fallback(), .color = 0xabcdef };
    const result = grid.metrics(" 字 ", style);
    try t.expectEqual(1, result.fallback);
    try t.expectEqual(19, result.left);
    try t.expectEqual(40, result.advance);
    try t.expectEqual(result.advance, grid.text(surface.canvas(), 0, 0, " 字 ", style));
    try t.expectEqual(0xabcdef, surface.image().pixel(19, 8));
}

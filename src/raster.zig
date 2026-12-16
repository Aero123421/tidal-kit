//! Software compositing with caller-owned RGB24 storage. Coordinates are
//! absolute pixels. A pixel's center lies at (x+0.5,y+0.5). Colors are sRGB
//! 0xRRGGBB, with separate straight opacity in 0...255. No hidden allocation.
const std = @import("std");
const mix = @import("core.zig").mix;
const Image = @import("image.zig").Image;
const Viewport = @import("viewport.zig");
const sampler = @import("raster_sample.zig");
const Gradient = @import("gradient.zig");
pub const Sampling = sampler.Sampling;
pub const max_blur = 256;
pub const max_coordinate = 1048576;

pub const Surface = struct {
    w: usize,
    h: usize,
    bytes: []u8,

    /// Borrow a tightly packed, row-major RGB24 buffer. Initialize the buffer
    /// before blending or reading. clear() with no clip initializes all bytes.
    pub fn init(w: usize, h: usize, bytes: []u8) !Surface {
        _ = try Image.init(w, h, bytes);
        return .{ .w = w, .h = h, .bytes = bytes };
    }

    pub fn image(s: Surface) Image {
        return .{ .w = s.w, .h = s.h, .bytes = s.bytes };
    }

    pub fn canvas(s: Surface) Canvas {
        return .{ .surface = s, .bounds = .{ .x1 = s.w, .y1 = s.h } };
    }

    inline fn at(s: Surface, x: usize, y: usize) *[3]u8 {
        return s.bytes[(y * s.w + x) * 3 ..][0..3];
    }

    inline fn row(s: Surface, x: usize, end: usize, y: usize) []u8 {
        return s.bytes[(y * s.w + x) * 3 .. (y * s.w + end) * 3];
    }
};

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn valid(r: Rect) bool {
        return r.w > 0 and r.h > 0 and finite(r.w) and finite(r.h) and finite(r.x) and finite(r.y);
    }
};

/// Integer clipping rectangle, lower bounds inclusive and upper exclusive.
pub const Bounds = struct {
    x0: usize = 0,
    y0: usize = 0,
    x1: usize = 0,
    y1: usize = 0,

    pub fn empty(b: Bounds) bool {
        return b.x0 >= b.x1 or b.y0 >= b.y1;
    }

    fn area(b: Bounds, left: f32, top: f32, right: f32, bottom: f32) Bounds {
        if (b.empty()) return .{};
        const a = Bounds{
            .x0 = limit(@floor(left), b.x0, b.x1),
            .x1 = limit(@ceil(right), b.x0, b.x1),
            .y0 = limit(@floor(top), b.y0, b.y1),
            .y1 = limit(@ceil(bottom), b.y0, b.y1),
        };
        return if (a.empty()) .{} else a;
    }

    fn intersect(b: Bounds, r: Rect) Bounds {
        if (!r.valid()) return .{};
        return b.area(r.x, r.y, r.x + r.w, r.y + r.h);
    }
};

inline fn asFloat(v: usize) f32 {
    return @floatFromInt(v);
}
inline fn finite(v: f32) bool {
    return @abs(v) <= max_coordinate;
}
inline fn limit(value: f32, lo: usize, hi: usize) usize {
    if (!(value > asFloat(lo))) return lo;
    if (value >= asFloat(hi)) return hi;
    return @intFromFloat(value);
}
inline fn scale(alpha: u8, coverage: f32) u8 {
    if (!(coverage > 0)) return 0;
    if (coverage >= 1) return alpha;
    return @intFromFloat(coverage * @as(f32, @floatFromInt(alpha)) + 0.5);
}
inline fn unpack(rgb: u32) [3]u8 {
    return .{ @truncate(rgb >> 16), @truncate(rgb >> 8), @truncate(rgb) };
}
inline fn lerp(a: u8, b: u8, alpha: u8) u8 {
    return @intCast((@as(u32, a) * (255 - alpha) + @as(u32, b) * alpha + 127) / 255);
}
inline fn over(dst: *[3]u8, color: [3]u8, alpha: u8) void {
    if (alpha == 0) return;
    if (alpha == 255) {
        dst.* = color;
        return;
    }
    inline for (0..3) |i| dst[i] = lerp(dst[i], color[i], alpha);
}

// The numerator is at most 255*255. Adding 128, then the high byte and
// shifting gives rounded division by 255, with every intermediate < 65536.
// Wrapping operators avoid vector overflow checks in ReleaseSafe.
const Lanes = @Vector(16, u16);
const Bytes = @Vector(16, u8);
inline fn blend16(to: *[16]u8, src: Bytes, alpha: u8) void {
    const fg: Lanes = @intCast(src);
    const bg: Lanes = @intCast(@as(Bytes, to.*));
    const a: Lanes = @splat(alpha);
    const b: Lanes = @splat(255 - alpha);
    const num = fg *% a +% bg *% b +% @as(Lanes, @splat(128));
    to.* = @as(Bytes, @truncate((num +% (num >> @splat(8))) >> @splat(8)));
}

fn overlay(to: []u8, from: []const u8, alpha: u8) void {
    if (alpha == 255) {
        @memcpy(to, from);
        return;
    }
    var i: usize = 0;
    while (i + 16 <= to.len) : (i += 16) blend16(to[i..][0..16], from[i..][0..16].*, alpha);
    while (i < to.len) : (i += 1) to[i] = lerp(to[i], from[i], alpha);
}

fn span(bytes: []u8, color: [3]u8, alpha: u8) void {
    if (bytes.len == 0 or alpha == 0) return;
    if (alpha == 255) {
        if (color[0] == color[1] and color[1] == color[2]) {
            @memset(bytes, color[0]);
            return;
        }
        const run = color ** 8;
        var off: usize = 0;
        while (off + run.len <= bytes.len) : (off += run.len) bytes[off..][0..run.len].* = run;
        if (off != bytes.len) @memcpy(bytes[off..], run[0 .. bytes.len - off]);
    } else {
        var off: usize = 0;
        const run = color ** 16;
        while (off + 48 <= bytes.len) : (off += 48) {
            inline for (0..3) |j| blend16(bytes[off + j * 16 ..][0..16], run[j * 16 ..][0..16].*, alpha);
        }
        while (off < bytes.len) : (off += 3) {
            inline for (0..3) |i| bytes[off + i] = lerp(bytes[off + i], color[i], alpha);
        }
    }
}

const Rounded = struct {
    left: f32,
    right: f32,
    top: f32,
    bottom: f32,
    radius: f32,
    fn init(r: Rect, radius: f32) Rounded {
        const rad = @max(0, @min(radius, r.w * 0.5, r.h * 0.5));
        return .{ .left = r.x + rad, .right = r.x + r.w - rad, .top = r.y + rad, .bottom = r.y + r.h - rad, .radius = rad };
    }
    inline fn dy(s: Rounded, y: f32) f32 {
        return @max(s.top - y, y - s.bottom);
    }
    inline fn distance(s: Rounded, x: f32, y: f32) f32 {
        const d = @max(s.left - x, x - s.right);
        return (if (d > 0 and y > 0) @sqrt(d * d + y * y) else @max(d, y)) - s.radius;
    }
};
pub const Canvas = struct {
    surface: Surface,
    bounds: Bounds,

    /// Restrict writes to pixels whose centers fall inside r, without
    /// changing the coordinate system. Child clips cannot escape the parent.
    pub fn clip(c: Canvas, r: Rect) Canvas {
        var next = c;
        if (!r.valid()) {
            next.bounds = .{};
            return next;
        }
        next.bounds = c.bounds.area(@ceil(r.x - 0.5), @ceil(r.y - 0.5), @ceil(r.x + r.w - 0.5), @ceil(r.y + r.h - 0.5));
        return next;
    }

    /// Replace all RGB values within the current clip.
    pub fn clear(c: Canvas, rgb: u32) void {
        const a = c.bounds;
        if (a.empty()) return;
        const s = c.surface;
        const first = s.row(a.x0, a.x1, a.y0);
        span(first, unpack(rgb), 255);
        for (a.y0 + 1..a.y1) |y| @memcpy(s.row(a.x0, a.x1, y), first);
    }

    /// Blend a single integer-addressed pixel within the current clip.
    pub inline fn pixel(c: Canvas, x: i32, y: i32, rgb: u32, alpha: u8) void {
        const a = c.bounds;
        if (x < a.x0 or y < a.y0 or x >= a.x1 or y >= a.y1) return;
        over(c.surface.at(@intCast(x), @intCast(y)), unpack(rgb), alpha);
    }

    /// Rounded rectangle with an optional corner radius.
    pub fn rect(c: Canvas, r: Rect, radius: f32, rgb: u32, alpha: u8) void {
        c.gradient(r, radius, rgb, rgb, alpha);
    }

    /// Vertical gradient. Integer-aligned first and last rows use the exact
    /// endpoints. Clipping does not alter interpolation.
    pub fn gradient(c: Canvas, r: Rect, radius: f32, top: u32, bottom: u32, alpha: u8) void {
        if (alpha == 0 or !finite(radius)) return;
        const a = c.bounds.intersect(r);
        if (a.empty()) return;
        const shape = Rounded.init(r, radius);
        // The middle of each row is a constant-coverage span.
        const left = limit(@ceil(shape.left + 0.5), a.x0, a.x1);
        const right = limit(@floor(shape.right - 0.5), left, a.x1);
        const step = 1 / @max(1, r.h - 1);
        for (a.y0..a.y1) |y| {
            const dy = shape.dy(asFloat(y) + 0.5);
            const color = unpack(if (top == bottom) top else mix(top, bottom, (asFloat(y) - r.y) * step));
            for (a.x0..left) |x| over(c.surface.at(x, y), color, scale(alpha, 0.5 - shape.distance(asFloat(x) + 0.5, dy)));
            if (right > left) span(c.surface.row(left, right, y), color, scale(alpha, 0.5 + shape.radius - dy));
            for (right..a.x1) |x| over(c.surface.at(x, y), color, scale(alpha, 0.5 - shape.distance(asFloat(x) + 0.5, dy)));
        }
    }

    /// Paint an absolute gradient through a rounded rectangle. Clipping
    /// never restarts a gradient, even across separate draws.
    pub fn paintRect(c: Canvas, r: Rect, radius: f32, paint: *const Gradient, alpha: u8) void {
        if (alpha == 0 or !finite(radius)) return;
        const a = c.bounds.intersect(r);
        if (a.empty()) return;
        const shape = Rounded.init(r, radius);
        for (a.y0..a.y1) |y| {
            const cy = asFloat(y) + 0.5;
            const dy = shape.dy(cy);
            // A vertical linear gradient needs just one lookup per row.
            const uniform = paint.kind == .linear and paint.dx == 0;
            const row_color = if (uniform) paint.sample(asFloat(a.x0) + 0.5, cy) else undefined;
            for (a.x0..a.x1) |x| {
                const cx = asFloat(x) + 0.5;
                const coverage = 0.5 - shape.distance(cx, dy);
                if (coverage <= 0) continue;
                const sample = if (uniform) row_color else paint.sample(cx, cy);
                over(c.surface.at(x, y), unpack(sample.color), scale(sample.opacity(alpha), coverage));
            }
        }
    }

    /// Inset stroke. If the stroke covers the entire shape this is a fill.
    pub fn border(c: Canvas, r: Rect, radius: f32, thickness: f32, rgb: u32, alpha: u8) void {
        if (alpha == 0 or !finite(radius) or !(thickness > 0) or !finite(thickness)) return;
        const a = c.bounds.intersect(r);
        if (a.empty()) return;
        if (thickness * 2 >= @min(r.w, r.h)) return c.rect(r, radius, rgb, alpha);
        const shape = Rounded.init(r, radius);
        const color = unpack(rgb);
        const middle = @max(shape.radius, thickness) + 1;
        const left = limit(@ceil(r.x + middle), a.x0, a.x1);
        const right = limit(@floor(r.x + r.w - middle), left, a.x1);
        for (a.y0..a.y1) |y| {
            const dy = shape.dy(asFloat(y) + 0.5);
            var x = a.x0;
            while (x < a.x1) {
                if (x == left and right > left and dy < shape.radius - thickness - 0.5) {
                    x = right;
                    continue;
                }
                const d = shape.distance(asFloat(x) + 0.5, dy);
                const coverage = @max(0, @min(1, 0.5 - d)) - @max(0, @min(1, 0.5 - d - thickness));
                over(c.surface.at(x, y), color, scale(alpha, coverage));
                x += 1;
            }
        }
    }

    /// Fill a disc with one antialiased sample per perimeter pixel.
    pub fn circle(c: Canvas, cx: f32, cy: f32, r: f32, rgb: u32, alpha: u8) void {
        if (alpha == 0 or !finite(cx) or !finite(cy) or !(r > 0) or !finite(r)) return;
        const a = c.bounds.area(cx - r, cy - r, cx + r, cy + r);
        const color = unpack(rgb);
        for (a.y0..a.y1) |y| {
            const dy = asFloat(y) + 0.5 - cy;
            const out2 = (r + 0.5) * (r + 0.5) - dy * dy;
            if (out2 <= 0) continue;
            const out = @sqrt(out2);
            const inner = if (r > 0.5) @sqrt(@max(0, (r - 0.5) * (r - 0.5) - dy * dy)) else 0;
            const x0 = limit(@floor(cx - out), a.x0, a.x1);
            const x1 = limit(@ceil(cx + out), x0, a.x1);
            const left = limit(@ceil(cx - inner), x0, x1);
            const right = limit(@floor(cx + inner), left, x1);
            for (x0..left) |x| {
                const dx = asFloat(x) + 0.5 - cx;
                over(c.surface.at(x, y), color, scale(alpha, @min(2 * r, r + 0.5 - @sqrt(dx * dx + dy * dy))));
            }
            if (right > left) span(c.surface.row(left, right, y), color, alpha);
            for (right..x1) |x| {
                const dx = asFloat(x) + 0.5 - cx;
                over(c.surface.at(x, y), color, scale(alpha, @min(2 * r, r + 0.5 - @sqrt(dx * dx + dy * dy))));
            }
        }
    }

    /// Stroke with round end caps. Scan only the band intersecting each row.
    pub fn line(c: Canvas, x0: f32, y0: f32, x1: f32, y1: f32, thickness: f32, rgb: u32, alpha: u8) void {
        if (alpha == 0 or !finite(x0) or !finite(x1) or !finite(y0) or !finite(y1) or !(thickness > 0) or !finite(thickness)) return;
        const r = thickness * 0.5;
        const a = c.bounds.area(@min(x0, x1) - r, @min(y0, y1) - r, @max(x0, x1) + r, @max(y0, y1) + r);
        if (a.empty()) return;
        const vx = x1 - x0;
        const vy = y1 - y0;
        const len2 = vx * vx + vy * vy;
        if (len2 < 0.000001) return c.circle(x0, y0, r, rgb, alpha);
        const inv = 1 / len2;
        const color = unpack(rgb);
        const narrow = @abs(vy) > 0.001;
        const slope = if (narrow) vx / vy else 0;
        const span_x = if (narrow) (r + 0.5) * @sqrt(len2) / @abs(vy) else 0;
        for (a.y0..a.y1) |y| {
            const py = asFloat(y) + 0.5 - y0;
            const mid = x0 + py * slope;
            const left = if (narrow) limit(@floor(mid - span_x), a.x0, a.x1) else a.x0;
            const right = if (narrow) limit(@ceil(mid + span_x), left, a.x1) else a.x1;
            for (left..right) |x| {
                const px = asFloat(x) + 0.5 - x0;
                const t = @max(0, @min(1, (px * vx + py * vy) * inv));
                const dx = px - t * vx;
                const dy = py - t * vy;
                over(c.surface.at(x, y), color, scale(alpha, @min(2 * r, r + 0.5 - @sqrt(dx * dx + dy * dy))));
            }
        }
    }

    /// Soft radial color with cubic falloff in squared distance.
    pub fn glow(c: Canvas, cx: f32, cy: f32, r: f32, rgb: u32, alpha: u8) void {
        if (alpha == 0 or !finite(cx) or !finite(cy) or !(r > 0.0001) or !finite(r)) return;
        const a = c.bounds.area(cx - r, cy - r, cx + r, cy + r);
        const inv = 1 / (r * r);
        const color = unpack(rgb);
        for (a.y0..a.y1) |y| {
            const dy = asFloat(y) + 0.5 - cy;
            const edge = 1 - dy * dy * inv;
            if (edge <= 0) continue;
            for (a.x0..a.x1) |x| {
                const dx = asFloat(x) + 0.5 - cx;
                const t = edge - dx * dx * inv;
                if (t > 0) over(c.surface.at(x, y), color, scale(alpha, t * t * t));
            }
        }
    }

    /// Soft signed-distance shadow. Offset r to move the shadow.
    pub fn shadow(c: Canvas, r: Rect, radius: f32, softness: f32, rgb: u32, alpha: u8) void {
        if (alpha == 0 or !r.valid() or !finite(radius) or !finite(softness)) return;
        const blur = @min(softness, max_blur);
        if (blur <= 0.5) return c.rect(r, radius, rgb, alpha);
        const a = c.bounds.area(r.x - blur, r.y - blur, r.x + r.w + blur, r.y + r.h + blur);
        const shape = Rounded.init(r, radius);
        const color = unpack(rgb);
        const inv = 0.5 / blur;
        const inset = @max(0, blur - shape.radius);
        const left = limit(@ceil(shape.left + inset), a.x0, a.x1);
        const right = limit(@floor(shape.right - inset), left, a.x1);
        for (a.y0..a.y1) |y| {
            const dy = shape.dy(asFloat(y) + 0.5);
            for (a.x0..left) |x| over(c.surface.at(x, y), color, shadowAlpha(alpha, shape.distance(asFloat(x) + 0.5, dy) * inv));
            if (right > left) span(c.surface.row(left, right, y), color, shadowAlpha(alpha, (dy - shape.radius) * inv));
            for (right..a.x1) |x| over(c.surface.at(x, y), color, shadowAlpha(alpha, shape.distance(asFloat(x) + 0.5, dy) * inv));
        }
    }

    inline fn shadowAlpha(alpha: u8, d: f32) u8 {
        const t = @min(1, 0.5 - d);
        return if (t > 0) scale(alpha, t * t * (3 - 2 * t)) else 0;
    }

    fn copyLayer(c: Canvas, source: Image, a: Bounds, r: Rect, radius: f32, alpha: u8) void {
        const shape = Rounded.init(r, radius);
        const left = limit(@ceil(shape.left), a.x0, a.x1);
        const right = limit(@floor(shape.right), left, a.x1);
        const src_x: usize = @intFromFloat(asFloat(a.x0) - r.x);
        const src_y: usize = @intFromFloat(asFloat(a.y0) - r.y);
        for (a.y0..a.y1) |y| {
            const dy = shape.dy(asFloat(y) + 0.5);
            const row_start = ((src_y + y - a.y0) * source.w + src_x) * 3;
            const input = source.bytes[row_start..][0 .. (a.x1 - a.x0) * 3];
            const output = c.surface.row(a.x0, a.x1, y);
            if (dy <= 0) {
                overlay(output, input, alpha);
                continue;
            }
            for (a.x0..left) |x| over(c.surface.at(x, y), input[(x - a.x0) * 3 ..][0..3].*, scale(alpha, 0.5 - shape.distance(asFloat(x) + 0.5, dy)));
            const first = (left - a.x0) * 3;
            const last = (right - a.x0) * 3;
            if (last > first) overlay(output[first..last], input[first..last], alpha);
            for (right..a.x1) |x| over(c.surface.at(x, y), input[(x - a.x0) * 3 ..][0..3].*, scale(alpha, 0.5 - shape.distance(asFloat(x) + 0.5, dy)));
        }
    }

    /// Draw a fitted, zoomable image at an integer origin. A pixel is covered
    /// precisely when the inverse projection of its center hits the image.
    /// The letterbox stays untouched. Auto averages the covered source area
    /// when shrinking and uses the exact source pixel when magnifying.
    pub fn drawView(c: Canvas, source: Image, view: Viewport, x: i32, y: i32, sampling: Sampling, alpha: u8) !void {
        if (!view.valid() or source.w != view.source.w or source.h != view.source.h) return error.InvalidView;
        if (@abs(x) > max_coordinate or @abs(y) > max_coordinate) return error.InvalidPosition;
        _ = try Image.init(source.w, source.h, source.bytes);
        if (overlap(c.surface.bytes, source.bytes)) return error.AliasedLayer;
        if (alpha == 0) return;
        const area = c.clip(.{
            .x = @floatFromInt(x),
            .y = @floatFromInt(y),
            .w = @floatFromInt(view.target.w),
            .h = @floatFromInt(view.target.h),
        }).bounds;
        const magnification = view.scale();
        for (area.y0..area.y1) |dy| {
            const py = @as(f64, @floatFromInt(dy)) - @as(f64, @floatFromInt(y)) + 0.5;
            for (area.x0..area.x1) |dx| {
                const px = @as(f64, @floatFromInt(dx)) - @as(f64, @floatFromInt(x)) + 0.5;
                const p = view.sourceAt(.{ .x = px, .y = py }) orelse continue;
                over(c.surface.at(dx, dy), sampler.sample(source, p, magnification, sampling), alpha);
            }
        }
    }

    /// Bilinear resampling plus an optional rounded mask and layer opacity.
    /// The source is borrowed and must be disjoint from the destination.
    pub fn composite(c: Canvas, source: Image, r: Rect, radius: f32, alpha: u8) !void {
        const a = c.bounds.intersect(r);
        if (a.empty() or alpha == 0 or !finite(radius) or r.w < 0.0001 or r.h < 0.0001) return;
        _ = try Image.init(source.w, source.h, source.bytes);
        if (overlap(c.surface.bytes, source.bytes)) return error.AliasedLayer;
        if (r.w == asFloat(source.w) and r.h == asFloat(source.h) and @floor(r.x) == r.x and @floor(r.y) == r.y)
            return c.copyLayer(source, a, r, radius, alpha);
        if (radius == 0 and alpha == 255 and @floor(r.x) == r.x and @floor(r.y) == r.y and
            @floor(r.w) == r.w and @floor(r.h) == r.h)
            return c.scaleOpaque(source, a, r);
        c.scaleMasked(source, a, r, radius, alpha);
    }

    // Opaque integer rectangles completely cover every clipped pixel.
    // Share horizontal coordinates across rows in bounded strips. Keep
    // the same two rounded lerps as the antialiased path.
    fn scaleOpaque(c: Canvas, source: Image, a: Bounds, r: Rect) void {
        const sx = asFloat(source.w) / r.w;
        const sy = asFloat(source.h) / r.h;
        const Tap = struct { left: u16, right: u16, fx: u8 };
        var taps: [256]Tap = undefined;
        var x0 = a.x0;
        while (x0 < a.x1) {
            const x1 = @min(x0 + taps.len, a.x1);
            const strip = taps[0 .. x1 - x0];
            for (strip, x0..) |*tap, x| {
                const u = @min(asFloat(source.w - 1), @max(0, (asFloat(x) + 0.5 - r.x) * sx - 0.5));
                const left: usize = @intFromFloat(u);
                tap.* = .{
                    .left = @intCast(left * 3),
                    .right = @intCast(@min(left + 1, source.w - 1) * 3),
                    .fx = scale(255, u - asFloat(left)),
                };
            }
            const stride = source.w * 3;
            for (a.y0..a.y1) |y| {
                const v = @min(asFloat(source.h - 1), @max(0, (asFloat(y) + 0.5 - r.y) * sy - 0.5));
                const top: usize = @intFromFloat(v);
                const bottom = @min(top + 1, source.h - 1);
                const fy = scale(255, v - asFloat(top));
                const t = source.bytes[top * stride ..][0..stride];
                const b = source.bytes[bottom * stride ..][0..stride];
                const dest = std.mem.bytesAsSlice([3]u8, c.surface.row(x0, x1, y));
                for (strip, dest) |tap, *out| {
                    const tl = t[tap.left..][0..3];
                    const tr = t[tap.right..][0..3];
                    const bl = b[tap.left..][0..3];
                    const br = b[tap.right..][0..3];
                    inline for (0..3) |i| out[i] = lerp(lerp(tl[i], tr[i], tap.fx), lerp(bl[i], br[i], tap.fx), fy);
                }
            }
            x0 = x1;
        }
    }

    fn scaleMasked(c: Canvas, source: Image, a: Bounds, r: Rect, radius: f32, alpha: u8) void {
        const shape = Rounded.init(r, radius);
        const sx = asFloat(source.w) / r.w;
        const sy = asFloat(source.h) / r.h;
        for (a.y0..a.y1) |y| {
            const py = asFloat(y) + 0.5;
            const dy = shape.dy(py);
            const v = @min(asFloat(source.h - 1), @max(0, (py - r.y) * sy - 0.5));
            const top: usize = @intFromFloat(v);
            const bottom = @min(top + 1, source.h - 1);
            const fy = scale(255, v - asFloat(top));
            for (a.x0..a.x1) |x| {
                const px = asFloat(x) + 0.5;
                const opacity = scale(alpha, 0.5 - shape.distance(px, dy));
                if (opacity == 0) continue;
                const u = @min(asFloat(source.w - 1), @max(0, (px - r.x) * sx - 0.5));
                const left: usize = @intFromFloat(u);
                const right = @min(left + 1, source.w - 1);
                const fx = scale(255, u - asFloat(left));
                const tl = texel(source, left, top);
                const tr = texel(source, right, top);
                const bl = texel(source, left, bottom);
                const br = texel(source, right, bottom);
                var color: [3]u8 = undefined;
                inline for (0..3) |i| color[i] = lerp(lerp(tl[i], tr[i], fx), lerp(bl[i], br[i], fx), fy);
                over(c.surface.at(x, y), color, opacity);
            }
        }
    }

    /// Required bytes for the horizontal pass, including clipped vertical
    /// sampling margins. Never exceeds the size of the surface.
    pub fn glassBytes(c: Canvas, r: Rect, blur: usize) usize {
        const a = c.bounds.intersect(r);
        const amount: usize = @min(blur, max_blur);
        return (a.x1 - a.x0) * (@min(c.surface.h, a.y1 + amount) - (a.y0 -| amount)) * 3;
    }

    /// Blur the backdrop and tint it with the provided opacity. Alpha zero
    /// shows the blurred backdrop alone. No readback or allocation is needed.
    pub fn glass(c: Canvas, r: Rect, radius: f32, blur: usize, tint: u32, alpha: u8, scratch: []u8) !void {
        return c.glassFrom(c.surface.image(), r, radius, blur, tint, alpha, scratch);
    }

    /// Separable moving-window box blur. The first pass reads all required
    /// source samples before any surface writes. The clip restricts output,
    /// not sampling, so partial repaints match the uncropped glass.
    pub fn glassFrom(c: Canvas, source: Image, r: Rect, radius: f32, blur: usize, tint: u32, alpha: u8, scratch: []u8) !void {
        const a = c.bounds.intersect(r);
        if (a.empty() or !finite(radius)) return;
        const s = c.surface;
        if (source.w != s.w or source.h != s.h or source.bytes.len != s.bytes.len) return error.InvalidImage;
        const need = c.glassBytes(r, blur);
        if (scratch.len < need) return error.ScratchTooSmall;
        const temp = scratch[0..need];
        if (overlap(temp, s.bytes) or overlap(temp, source.bytes)) return error.AliasedScratch;
        const amount: usize = @min(blur, max_blur);
        const y0 = a.y0 -| amount;
        const y1 = @min(s.h, a.y1 + amount);
        const stride = 3 * (a.x1 - a.x0);
        const full = Divider.init(2 * amount + 1);
        for (y0..y1) |y| {
            const start = (y - y0) * stride;
            var sum: Sum = .{};
            for (a.x0 -| amount..@min(s.w, a.x0 + amount + 1)) |x| sum.add(texel(source, x, y));
            for (a.x0..a.x1) |x| {
                const n = @min(s.w, x + amount + 1) - (x -| amount);
                const divider = if (n == full.count) full else Divider.init(n);
                temp[start + (x - a.x0) * 3 ..][0..3].* = sum.mean(divider);
                if (x >= amount) sum.sub(texel(source, x - amount, y));
                if (x + amount + 1 < s.w) sum.add(texel(source, x + amount + 1, y));
            }
        }

        const shape = Rounded.init(r, radius);
        const color = unpack(tint);
        // Tile the vertical pass so neighboring samples hit the same cache line.
        const block = 64;
        var start = a.x0;
        while (start < a.x1) : (start += block) {
            const cols = @min(block, a.x1 - start);
            const off = 3 * (start - a.x0);
            var sums: [block]Sum = @splat(.{});
            for (y0..@min(s.h, a.y0 + amount + 1)) |y| {
                const data = temp[(y - y0) * stride + off ..];
                for (0..cols) |i| sums[i].add(data[3 * i ..][0..3].*);
            }
            for (a.y0..a.y1) |y| {
                const dy = shape.dy(asFloat(y) + 0.5);
                const n = @min(s.h, y + amount + 1) - (y -| amount);
                const divider = if (n == full.count) full else Divider.init(n);
                for (0..cols) |i| {
                    const x = start + i;
                    const mask = scale(255, 0.5 - shape.distance(asFloat(x) + 0.5, dy));
                    if (mask > 0) {
                        var value = sums[i].mean(divider);
                        over(&value, color, alpha);
                        over(s.at(x, y), value, mask);
                    }
                }
                if (y >= amount) {
                    const data = temp[(y - amount - y0) * stride + off ..];
                    for (0..cols) |i| sums[i].sub(data[3 * i ..][0..3].*);
                }
                if (y + amount + 1 < y1) {
                    const data = temp[(y + amount + 1 - y0) * stride + off ..];
                    for (0..cols) |i| sums[i].add(data[3 * i ..][0..3].*);
                }
            }
        }
    }
};

inline fn texel(src: Image, x: usize, y: usize) [3]u8 {
    return src.bytes[(y * src.w + x) * 3 ..][0..3].*;
}
fn overlap(a: []const u8, b: []const u8) bool {
    const left = @intFromPtr(a.ptr);
    const right = @intFromPtr(b.ptr);
    return if (left <= right) (right - left) < a.len else (left - right) < b.len;
}
// The maximum sum + count/2 is below 2^18. Multiplying by a Q32
// reciprocal rounded up introduces less than 2^-14 of positive bias,
// smaller than 1/513, the smallest nonzero fractional step here.
const Divider = struct {
    count: u32,
    reciprocal: u64,
    fn init(n: usize) Divider {
        const count: u32 = @intCast(n);
        return .{ .count = count, .reciprocal = ((@as(u64, 1) << 32) + count - 1) / count };
    }
};

const Sum = struct {
    channels: [3]u32 = @splat(0),
    inline fn add(sum: *Sum, p: [3]u8) void {
        inline for (0..3) |i| sum.channels[i] += p[i];
    }
    inline fn sub(sum: *Sum, p: [3]u8) void {
        inline for (0..3) |i| sum.channels[i] -= p[i];
    }
    inline fn mean(sum: Sum, divider: Divider) [3]u8 {
        var out: [3]u8 = undefined;
        inline for (0..3) |i| out[i] = @intCast(((sum.channels[i] + divider.count / 2) * divider.reciprocal) >> 32);
        return out;
    }
};

test "raster includes all canvas operations" {
    std.testing.refAllDecls(Canvas);
    std.testing.refAllDecls(Surface);
}

const expect = std.testing.expect;
const eq = std.testing.expectEqual;
const expectError = std.testing.expectError;

test "surface storage is exact and clipping keeps global pixel centers" {
    var bytes: [17 * 11 * 3]u8 = undefined;
    try expectError(error.InvalidImage, Surface.init(17, 11, bytes[0 .. bytes.len - 1]));
    try expectError(error.InvalidImage, Surface.init(17, 10, &bytes));
    try expectError(error.InvalidImage, Surface.init(0, 11, &bytes));
    try expectError(error.InvalidImage, Surface.init(std.math.maxInt(usize), 1, &bytes));
    const s = try Surface.init(17, 11, &bytes);
    const c = s.canvas();
    c.clear(0xff07132e);
    const a = c.clip(.{ .x = 1.5, .y = 1.75, .w = 12, .h = 6.5 });
    const b = a.clip(.{ .x = -80, .y = 4, .w = 100, .h = 11 });
    b.clear(0xffac61);
    try eq(Bounds{ .x0 = 1, .x1 = 13, .y0 = 4, .y1 = 8 }, b.bounds);
    b.pixel(-1, 6, 0, 255);
    b.pixel(4, 5, 0xff0805, 0);
    c.clip(.{ .x = 99, .y = 8, .w = 3, .h = 5 }).clear(0xffffff);
    for (0..11) |y| for (0..17) |x| {
        const fill = x >= 1 and x < 13 and y >= 4 and y < 8;
        try eq(if (fill) @as(u32, 0xffac61) else 0x07132e, s.image().pixel(x, y));
    };
}

test "vector spans agree with scalar alpha for unaligned and short rows" {
    var input: [147]u8 = undefined;
    var initial: [147]u8 = undefined;
    var rng = std.Random.DefaultPrng.init(99171);
    rng.random().bytes(&input);
    rng.random().bytes(&initial);
    for (0..256) |n| {
        const alpha: u8 = @intCast(n);
        var other = initial;
        var tinted = initial;
        const color = unpack(0xdb0768);
        overlay(other[3..], input[3..], alpha);
        span(tinted[3..], color, alpha);
        for (3..input.len) |i| {
            try eq(lerp(initial[i], input[i], alpha), other[i]);
            try eq(lerp(initial[i], color[i % 3], alpha), tinted[i]);
        }
    }
}

test "rounded masks, gradient, border, glow, shadows and round caps" {
    var bytes: [80 * 64 * 3]u8 = undefined;
    const s = try Surface.init(80, 64, &bytes);
    const c = s.canvas();
    const im = s.image();
    c.clear(0);
    const box = Rect{ .x = 5, .y = 5, .w = 70, .h = 50 };
    c.gradient(box, 12, 0x882244, 0xcc4477, 255);
    try eq(0, im.pixel(5, 5));
    try eq(0x882244, im.pixel(40, 5));
    try eq(0xcc4477, im.pixel(40, 54));
    const before = im.pixel(40, 30);
    c.border(box, 12, 2, 0xabcdef, 255);
    try eq(0xabcdef, im.pixel(40, 6));
    try eq(0xabcdef, im.pixel(5, 30));
    try eq(before, im.pixel(40, 30));
    c.clear(0);
    c.glow(40.5, 30.5, 20, 0xff0000, 255);
    try eq(0xff0000, im.pixel(40, 30));
    try expect(im.pixel(40, 40) < im.pixel(40, 35));
    try eq(0, im.pixel(40, 50));
    c.clear(0);
    c.shadow(box, 8, 5, 0x909090, 255);
    try expect(im.pixel(40, 4) > 0 and im.pixel(40, 4) < im.pixel(40, 5));
    try eq(0x909090, im.pixel(40, 30));
    c.clear(0);
    c.line(3.5, 7.5, 56.5, 7.5, 1, 0xff00ff, 255);
    try eq(0xff00ff, im.pixel(3, 7));
    try eq(0xff00ff, im.pixel(27, 7));
    try eq(0xff00ff, im.pixel(56, 7));
    try eq(0, im.pixel(56, 8));
    c.line(2.5, 2.5, 2.5, 2.5, 2, 0xffffff, 255);
    try eq(0xffffff, im.pixel(2, 2));
    try eq(0x808080, im.pixel(2, 3));
    try eq(0, im.pixel(2, 4));
}

test "scaled layers interpolate and refuse overlapping storage" {
    const src = try Image.init(2, 1, &.{ 255, 0, 0, 0, 0, 255 });
    var bytes: [3 * 3]u8 = undefined;
    const s = try Surface.init(3, 1, &bytes);
    const c = s.canvas();
    const r = Rect{ .x = 0, .y = 0, .w = 3, .h = 1 };
    c.clear(0);
    try c.composite(src, r, 0, 255);
    try eq(0xff0000, s.image().pixel(0, 0));
    try eq(0x7f0080, s.image().pixel(1, 0));
    try eq(0x0000ff, s.image().pixel(2, 0));
    const before = bytes;
    try expectError(error.AliasedLayer, c.composite(s.image(), r, 0, 255));
    try expectError(error.AliasedLayer, c.composite(try Image.init(2, 1, bytes[3..]), r, 0, 255));
    try eq(before, bytes);
}

test "native layers respect translated cropped source and rounded opacity" {
    var from: [54 * 14 * 3]u8 = undefined;
    var bytes: [48 * 10 * 3]u8 = undefined;
    const src = try Surface.init(54, 14, &from);
    const dest = try Surface.init(48, 10, &bytes);
    const box = Rect{ .x = -3, .y = 2, .w = 54, .h = 14 };
    var rng = std.Random.DefaultPrng.init(92);
    rng.random().bytes(&from);
    rng.random().bytes(&bytes);
    const before = bytes;
    const shape = Rounded.init(box, 6);
    try dest.canvas().clip(.{ .x = 1, .y = 0, .w = 44, .h = 9 }).composite(src.image(), box, 6, 164);
    for (0..10) |y| for (0..48) |x| {
        var expected = before[(y * 48 + x) * 3 ..][0..3].*;
        if (y >= 2 and y < 9 and x >= 1 and x < 45) {
            const mask = 0.5 - shape.distance(asFloat(x) + 0.5, shape.dy(asFloat(y) + 0.5));
            over(&expected, src.at(x + 3, y - 2).*, scale(164, mask));
        }
        try eq(expected, dest.at(x, y).*);
    };
}

test "separable blur is stable at edges, across tiles, clip windows and aliases" {
    const w = 79;
    const h = 21;
    var orig: [w * h * 3]u8 = undefined;
    var rng = std.Random.DefaultPrng.init(12547);
    rng.random().bytes(&orig);
    var scratch: [orig.len]u8 = undefined;
    const rect = Rect{ .x = 0, .y = 0, .w = w, .h = h };
    const src = try Image.init(w, h, &orig);
    for ([_]usize{ 0, 1, 4, std.math.maxInt(usize) }) |amount| {
        var bytes = orig;
        const s = try Surface.init(w, h, &bytes);
        try s.canvas().glass(rect, 0, amount, 0, 0, &scratch);
        const blur: usize = @min(amount, max_blur);
        // Slow direct convolution for selected pixels across both tile edges.
        for ([_]usize{ 0, 1, 6, 10, h - 1 }) |y| for ([_]usize{ 0, 4, 42, 63, 64, w - 1 }) |x| {
            var col = [_]u32{0} ** 3;
            const x0 = x -| blur;
            const x1 = @min(w, x + blur + 1);
            const y0 = y -| blur;
            const y1 = @min(h, y + blur + 1);
            const nx: u32 = @intCast(x1 - x0);
            const ny: u32 = @intCast(y1 - y0);
            for (y0..y1) |row| {
                var sums = [_]u32{0} ** 3;
                for (x0..x1) |i| {
                    const input = texel(src, i, row);
                    for (0..3) |j| sums[j] += input[j];
                }
                for (0..3) |j| col[j] += (sums[j] + nx / 2) / nx;
            }
            for (0..3) |j| try eq((col[j] + ny / 2) / ny, s.at(x, y)[j]);
        };
        var out: [orig.len]u8 = @splat(0);
        const clipped = (try Surface.init(w, h, &out)).canvas().clip(.{ .x = 3, .y = 5, .w = 70, .h = 10 });
        const need = clipped.glassBytes(rect, amount);
        try expect(need < scratch.len);
        try clipped.glassFrom(src, rect, 0, amount, 0, 0, scratch[0..need]);
        for (0..h) |y| for (0..w) |x| {
            const expected = if (x >= 3 and x < 73 and y >= 5 and y < 15) s.at(x, y).* else [3]u8{ 0, 0, 0 };
            try eq(expected, clipped.surface.at(x, y).*);
        };
    }
}

test "glass validates all storage before changing display" {
    var bytes = [_]u8{64} ** (32 * 12 * 3);
    const c = (try Surface.init(32, 12, &bytes)).canvas();
    const r = Rect{ .x = 4, .y = 3, .w = 15, .h = 4 };
    const before = bytes;
    var scratch: [bytes.len]u8 = undefined;
    const need = c.glassBytes(r, 2);
    try eq(15 * 8 * 3, need);
    try expectError(error.ScratchTooSmall, c.glass(r, 2, 2, 0xff00ff, 128, scratch[0 .. need - 1]));
    try expectError(error.AliasedScratch, c.glass(r, 2, 2, 0xff00ff, 128, bytes[3..]));
    try expectError(error.InvalidImage, c.glassFrom(try Image.init(1, 1, &.{ 1, 2, 3 }), r, 2, 2, 0xff00ff, 128, &scratch));
    try eq(before, bytes);
    try c.glass(r, 2, 2, 0xff00ff, 128, scratch[0..need]);
    try eq(0xa020a0, c.surface.image().pixel(10, 5));
}

test "extreme coordinates and invalid geometry do not write outside the clip" {
    var bytes = [_]u8{131} ** (9 * 14 * 3);
    const c = (try Surface.init(9, 14, &bytes)).canvas();
    const before = bytes;
    c.pixel(std.math.minInt(i32), std.math.maxInt(i32), 0xffffff, 255);
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32), std.math.floatMax(f32), -std.math.floatMax(f32) }) |invalid| {
        const r = Rect{ .x = 0, .y = 0, .w = invalid, .h = 10 };
        c.clip(r).clear(1);
        c.rect(r, 0, 2, 255);
        c.gradient(r, 0, 3, 4, 255);
        c.border(r, 0, 2, 5, 255);
        c.circle(invalid, 1, 40, 6, 255);
        c.line(0, 0, invalid, 1, 10, 7, 255);
        c.shadow(r, 2, 5, 8, 255);
        c.glow(0, 0, invalid, 9, 255);
        try c.composite(c.surface.image(), r, 0, 255);
        try c.glass(r, 0, 1, 1, 255, &.{});
        try eq(0, c.glassBytes(r, std.math.maxInt(usize)));
    }
    try eq(before, bytes);
    const clipped = c.clip(.{ .x = 3, .y = 4, .w = 2, .h = 5 });
    clipped.circle(0, 0, max_coordinate, 0xff0000, 255);
    clipped.line(-max_coordinate, 5, max_coordinate, 5, 1, 0x00ff00, 255);
    for (0..14) |y| for (0..9) |x| {
        const inside = x >= 3 and x < 5 and y >= 4 and y < 9;
        try eq(inside, c.surface.image().pixel(x, y) != 0x838383);
    };
}

test "drawView and picking agree through clipping, resizing and offscreen origins" {
    var data: [17 * 13 * 3]u8 = undefined;
    for (0..17 * 13) |i| {
        data[3 * i ..][0..3].* = .{ @intCast(i % 17), @intCast(i / 17), @intCast(i) };
    }
    const source = try Image.init(17, 13, &data);
    var storage: [29 * 21 * 3]u8 = undefined;
    const dest = try Surface.init(29, 21, &storage);
    const c = dest.canvas().clip(.{ .x = 2, .y = 3, .w = 20, .h = 17 });
    var v = try Viewport.init(.{ .w = 17, .h = 13 }, .{ .w = 29, .h = 21 });
    var prng = std.Random.DefaultPrng.init(2958801);
    const rng = prng.random();
    const bg = 0xd5f0de;
    for (0..512) |i| {
        const origin_x = 10 * rng.float(f64);
        const origin_y = 10 * rng.float(f64);
        try v.resize(.{ .w = rng.intRangeAtMost(usize, 1, 50), .h = rng.intRangeAtMost(usize, 1, 30) });
        v.zoomAt(if (i % 4 == 0) 1 else 8 * rng.float(f64), .{ .x = origin_x, .y = origin_y });
        v.drag(.{ .x = origin_x - 5, .y = origin_y - 5 });
        const left = rng.intRangeAtMost(i32, -12, 14);
        const top = rng.intRangeAtMost(i32, -9, 13);
        dest.canvas().clear(bg);
        try c.drawView(source, v, left, top, .nearest, 255);
        for (0..21) |y| {
            for (0..29) |x| {
                const local = Viewport.Position{
                    .x = @as(f64, @floatFromInt(@as(i32, @intCast(x)) - left)) + 0.5,
                    .y = @as(f64, @floatFromInt(@as(i32, @intCast(y)) - top)) + 0.5,
                };
                const hit = if (x >= 2 and x < 22 and y >= 3 and y < 20) v.pixelAt(local) else null;
                const want = if (hit) |p| source.pixel(p.x, p.y) else bg;
                try eq(want, dest.image().pixel(x, y));
            }
        }
    }

    dest.canvas().clear(bg);
    const snapshot = storage;
    const same = try Viewport.init(.{ .w = dest.w, .h = dest.h }, v.target);
    try expectError(error.AliasedLayer, c.drawView(dest.image(), same, 1, 2, .auto, 255));
    try expectError(error.InvalidView, c.drawView(source, same, 1, 2, .auto, 255));
    try expectError(error.InvalidPosition, c.drawView(source, v, std.math.minInt(i32), 2, .auto, 255));
    try c.drawView(source, v, -max_coordinate, max_coordinate, .linear, 255);
    try c.drawView(source, v, 1, 2, .linear, 0);
    try std.testing.expectEqualSlices(u8, &snapshot, &storage);
}

test "opaque scaled strips match the masked bilinear path across clips and edges" {
    var rng = std.Random.DefaultPrng.init(0xae02);
    var source: [777 * 29 * 3]u8 = undefined;
    rng.random().bytes(&source);
    var actual: [529 * 17 * 3]u8 = undefined;
    var expected: [actual.len]u8 = undefined;
    const dest = try Surface.init(529, 17, &actual);
    const reference = try Surface.init(529, 17, &expected);
    const clips = [_]Rect{
        .{ .x = 0, .y = 0, .w = 529, .h = 17 },
        .{ .x = 6, .y = 3, .w = 515, .h = 11 },
    };
    const boxes = [_]Rect{
        .{ .x = -11, .y = -4, .w = 560, .h = 22 },
        .{ .x = 8, .y = 1, .w = 512, .h = 14 },
        .{ .x = 9, .y = 5, .w = 1, .h = 1 },
    };
    for ([_]usize{ 1, 53, 777 }) |w| {
        for ([_]usize{ 1, 29 }) |h| {
            const im = try Image.init(w, h, source[0 .. w * h * 3]);
            for (clips) |clip| {
                for (boxes) |r| {
                    rng.random().bytes(&actual);
                    expected = actual;
                    const c = reference.canvas().clip(clip);
                    c.scaleMasked(im, c.bounds.intersect(r), r, 0, 255);
                    try dest.canvas().clip(clip).composite(im, r, 0, 255);
                    try std.testing.expectEqualSlices(u8, &expected, &actual);
                }
            }
        }
    }
}

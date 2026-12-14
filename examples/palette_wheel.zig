//! A hue wheel whose rim follows the continuous sRGB gamut at this
//! lightness. Pointer input and painting use the same measured transform.
const std = @import("std");
const ui = @import("tidal");
const Seed = @import("palette_value.zig").Seed;
const Wheel = @This();
const Point = ui.image.PaneMap.Position;
const tau: f64 = std.math.tau;
const Surface = ui.raster.Surface;
pub const paper = 0x191b20;
const white = 0xfcf9f1;
const shadow = 0x19191d;

map: ui.image.PaneMap,
radius: f64,
pixels: bool,
mono: bool,

fn f(i: anytype) f64 {
    return @floatFromInt(i);
}

fn small(v: f64) f32 {
    return @floatCast(v);
}

fn dot(v: f64) i32 {
    return @intFromFloat(@floor(v));
}

const Ring = struct {
    radius: f64,
    font: ?ui.typeface.Style = null,

    fn fit(size: ui.image.Viewport.Size) Ring {
        const diameter = f(@min(size.w, size.h));
        if (diameter < 180) return .{ .radius = diameter * 0.426 };
        const font = ui.typeface.Style{ .size = small(@max(10, diameter * 0.030)), .color = 0xc5c6cb };
        // Reserve both long horizontal labels together. A resize must never
        // drop only 180° or crop the bottom of 270°.
        const side: f64 = ui.typeface.width("180", font);
        const outer = @min(f(size.w) / 2 - side, f(size.h) / 2 - font.size) - 11;
        return .{ .radius = outer / (1 + 11.0 / 170.0), .font = font };
    }
};

pub fn init(c: ui.Canvas, frame: ui.app.Frame) ?Wheel {
    const metrics = frame.measureImage(c) orelse return null;
    const mono = frame.mode == .mono;
    const pixels = !mono and metrics.kind != .cells and metrics.raster_w >= 96 and metrics.raster_h >= 96;
    // Bound both the cold paint and the memory used by each of the two
    // RGB surfaces. Never allocate a full-resolution desktop-sized image.
    const w = if (pixels) metrics.raster_w else c.w * 2;
    const h = if (pixels) metrics.raster_h else c.h * 4;
    const max_size = if (pixels) @as(usize, 720) else 512;
    const scale = @max(@max(w, h), max_size);
    const size = ui.image.Viewport.Size{
        .w = if (mono) w else @max(1, w * max_size / scale),
        .h = if (mono) h else @max(1, h * max_size / scale),
    };
    if (@min(size.w, size.h) < 8) return null;
    const diameter = f(@min(size.w, size.h));
    return .{
        .map = ui.image.PaneMap.init(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h }, size) catch return null,
        .radius = if (pixels) Ring.fit(size).radius else diameter * 0.439,
        .pixels = pixels,
        .mono = mono,
    };
}

fn center(w: Wheel) Point {
    return .{ .x = f(w.map.raster.w) * 0.5, .y = f(w.map.raster.h) * 0.5 };
}

fn polar(w: Wheel, h: f64, r: f64) Point {
    const angle = h * (tau / 360);
    const o = w.center();
    return .{ .x = o.x + @cos(angle) * r, .y = o.y - @sin(angle) * r };
}

pub fn location(w: Wheel, seed: Seed) Point {
    return w.polar(seed.hue, w.radius * seed.radius);
}

fn distance(a: Point, b: Point) f64 {
    return @sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y));
}

pub fn contains(w: Wheel, position: Point) bool {
    return distance(position, w.center()) <= w.radius + if (w.pixels) @as(f64, 9) else 1.5;
}

/// Preserve the precise starting color on grab, including in a coarse cell.
pub fn grab(w: Wheel, seed: Seed, p: Point) bool {
    if (w.pixels and distance(w.location(seed), p) <= 10) return true;
    const a = w.map.project(p);
    const b = w.map.project(w.location(seed));
    return @floor(a.x) == @floor(b.x) and @floor(a.y) == @floor(b.y);
}

pub fn pick(w: Wheel, seed: Seed, p: Point) Seed {
    const o = w.center();
    const x = p.x - o.x;
    const y = o.y - p.y;
    const len = @sqrt(x * x + y * y);
    const neutral = len < if (w.pixels) @as(f64, 2.5) else 1.3;
    const hue = if (neutral) seed.hue else std.math.atan2(y, x) * (360 / tau);
    return seed.change(seed.light, hue, if (neutral) 0 else @min(len / w.radius, 1));
}

// Only the radius varies by hue. At one fixed lightness half-degree
// interpolation makes the expensive gamut search independent of image size.
// The final picked color always uses the exact boundary, not this table.
const Boundary = struct {
    const n = 720;
    v: [n + 1]f64,

    fn init(light: f64) Boundary {
        var table: Boundary = undefined;
        for (0..n) |i| table.v[i] = ui.color.Oklch.maxChroma(light, f(i) * (360.0 / f(n)));
        table.v[n] = table.v[0];
        return table;
    }

    fn sample(b: *const Boundary, x: f64, y: f64) f64 {
        const angle = std.math.atan2(y, x) * (f(n) / tau);
        const pos = if (angle < 0) angle + n else angle;
        const i = @min(n - 1, @as(usize, @intFromFloat(pos)));
        return b.v[i] + (b.v[i + 1] - b.v[i]) * (pos - f(i));
    }
};

fn paint(w: Wheel, buf: Surface, light: f64) void {
    const o = w.center();
    const boundary = Boundary.init(light);
    const r = w.radius;
    const c = buf.canvas();
    c.clear(paper);
    // Supersampling the boundary analytically avoids stair steps while
    // leaving every interior pixel at the requested OKLab lightness.
    const first: usize = @intFromFloat(@max(0, @floor(o.x - r - 1)));
    const end: usize = @min(buf.w, @as(usize, @intFromFloat(@ceil(o.x + r + 1))));
    for (0..buf.h) |iy| {
        const y = o.y - f(iy) - 0.5;
        if (@abs(y) > r + 0.5) continue;
        for (first..end) |ix| {
            const x = f(ix) + 0.5 - o.x;
            const sq = x * x + y * y;
            if (sq >= (r + 0.5) * (r + 0.5)) continue;
            const factor = boundary.sample(x, y) / r;
            const rgb = ui.color.oklab(light, x * factor, y * factor);
            const color = if (sq <= (r - 0.5) * (r - 0.5)) rgb else ui.mix(paper, rgb, small(r + 0.5 - @sqrt(sq)));
            const i = (iy * buf.w + ix) * 3;
            buf.bytes[i..][0..3].* = .{ @truncate(color >> 16), @truncate(color >> 8), @truncate(color) };
        }
    }
    if (!w.pixels) return;
    const unit = r / 170;
    for (0..72) |i| {
        const major = i % 6 == 0;
        const hue = f(i) * 5;
        const a = w.polar(hue, r + 4 * unit);
        const b = w.polar(hue, r + (if (major) @as(f64, 11) else 6.5) * unit);
        c.line(small(a.x), small(a.y), small(b.x), small(b.y), @max(1, small(unit * 1.35)), if (major) 0xe0ded9 else 0x84858c, 255);
    }
    if (Ring.fit(w.map.raster).font) |style| {
        for ([_][]const u8{ "0", "90", "180", "270" }, 0..) |name, i| {
            const half = ui.typeface.width(name, style) * 0.5;
            const offset: f64 = if (i % 2 == 0) half else style.size * 0.5;
            const at = w.polar(f(i) * 90, r + 11 * unit + 4 + offset);
            _ = ui.typeface.text(c, small(at.x) - half, small(at.y) - style.size * 0.5, name, style);
        }
    }
}

fn mark(w: Wheel, buf: Surface, seed: Seed) void {
    const c = buf.canvas();
    const p = w.location(seed);
    const unit = std.math.clamp(w.radius / 170, 0.55, 1.4);
    const at = w.polar(seed.hue, w.radius + 7 * unit);
    c.circle(small(at.x), small(at.y), small(4.5 * unit), shadow, 255);
    c.circle(small(at.x), small(at.y), small(3 * unit), white, 255);
    // Double outline stays visible on the lightness extremes.
    c.circle(small(p.x), small(p.y + unit), small(10.5 * unit), shadow, 168);
    c.circle(small(p.x), small(p.y), small(9.75 * unit), shadow, 255);
    c.circle(small(p.x), small(p.y), small(8.5 * unit), white, 255);
    c.circle(small(p.x), small(p.y), small(6 * unit), seed.rgb, 255);
}

fn wire(w: Wheel, c: ui.Canvas, seed: Seed) void {
    c.clear(.{});
    const p = ui.graphics.Pixels.braille(c);
    const o = w.center();
    p.circle(dot(o.x), dot(o.y), dot(w.radius), white);
    const a = w.polar(seed.hue, w.radius);
    p.line(dot(o.x), dot(o.y), dot(a.x), dot(a.y), white);
    for (0..24) |i| {
        const b = w.polar(f(i) * 15, w.radius * 0.5);
        p.plot(dot(b.x), dot(b.y), white);
    }
}

fn markCell(w: Wheel, c: ui.Canvas, seed: Seed, mode: ui.renderer.Mode) void {
    const p = w.map.project(w.location(seed));
    const x = @as(usize, @intFromFloat(p.x)) -| c.ox;
    const y = @as(usize, @intFromFloat(p.y)) -| c.oy;
    if (w.mono) {
        c.put(x, y, '+', .{ .attrs = .{ .bold = true, .reverse = true } });
    } else c.put(x, y, '◉', .{ .bg = seed.rgb, .fg = ui.color.ink(seed.rgb, 0, 0xffffff, mode), .attrs = .{ .bold = true } });
}

pub const Cache = struct {
    memory: std.ArrayListUnmanaged(u8) = .empty,
    layer: ?ui.Layer = null,
    last: ?Wheel = null,
    light: f64 = -1,

    pub fn deinit(cache: *Cache, a: std.mem.Allocator) void {
        cache.memory.deinit(a);
        if (cache.layer) |*layer| layer.deinit();
        cache.* = .{};
    }

    pub fn draw(cache: *Cache, a: std.mem.Allocator, w: Wheel, c: ui.Canvas, seed: Seed, frame: ui.app.Frame) !void {
        if (w.mono) {
            w.wire(c, seed);
            w.markCell(c, seed, frame.mode);
            return;
        }
        const size = w.map.raster;
        const bytes = size.w * size.h * 3;
        const cold = cache.last == null or !std.meta.eql(cache.last.?, w) or cache.light != seed.light;
        if (cold) {
            cache.last = null;
            if (cache.layer) |*saved| saved.deinit();
            cache.layer = null;
            try cache.memory.resize(a, if (w.pixels) 2 * bytes else bytes);
            const buf = try Surface.init(size.w, size.h, cache.memory.items[0..bytes]);
            w.paint(buf, seed.light);
            if (!w.pixels) {
                buf.image().drawTo(c, .{ .fit = .stretch, .background = paper });
                // A very large screen may be backed by far more cells than
                // the source raster. Only cache normal-sized cell previews.
                if (c.w * c.h <= 32768) cache.layer = ui.Layer.capture(a, c) catch null;
            }
            cache.last = w;
            cache.light = seed.light;
        }
        if (w.pixels) {
            const overlay = try Surface.init(size.w, size.h, cache.memory.items[bytes..]);
            @memcpy(overlay.bytes, cache.memory.items[0..bytes]);
            w.mark(overlay, seed);
            frame.image(c, overlay.image(), .{ .fit = .stretch, .background = paper });
        } else {
            if (!cold) {
                if (cache.layer) |layer| {
                    layer.draw(c, .{});
                } else {
                    const buf = try Surface.init(size.w, size.h, cache.memory.items);
                    buf.image().drawTo(c, .{ .fit = .stretch, .background = paper });
                }
            }
            w.markCell(c, seed, frame.mode);
        }
    }
};

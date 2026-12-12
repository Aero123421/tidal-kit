//! Two CPU-rendered animated backdrops. Inputs are normalized to the frame.
//! No image assets, allocator or mutable global state.
const std = @import("std");
const limit = 8192;

inline fn f(i: anytype) f32 {
    return @floatFromInt(i);
}
inline fn sat(x: f32) f32 {
    @setFloatMode(.optimized);
    return @min(1, @max(0, x));
}
inline fn sq(x: f32) f32 {
    return x * x;
}
inline fn smooth(x: f32) f32 {
    const z = sat(x);
    return z * z * (3 - 2 * z);
}
inline fn hash(index: usize) u32 {
    var v: u32 = @truncate(index);
    v = (v ^ (v >> 16)) *% 0x7feb352d;
    v = (v ^ (v >> 15)) *% 0x846ca68b;
    return v ^ (v >> 16);
}
inline fn rand(index: usize) f32 {
    return f(hash(index) >> 8) * (1.0 / 16777216.0);
}
inline fn channel(x: f32) u8 {
    @setFloatMode(.optimized);
    return @intFromFloat(@max(0, @min(x, 255)));
}
const Screen = struct {
    pixels: []u8,
    w: usize,
    h: usize,
    t: f32,
    energy: f32,
    inline fn put(self: Screen, x: usize, y: usize, r: f32, g: f32, b: f32) void {
        const p = self.pixels[(y * self.w + x) * 3 ..][0..3];
        p.* = .{ channel(r), channel(g), channel(b) };
    }
    fn particle(self: Screen, x: f32, y: f32, r: f32, color: [3]f32, intensity: f32) void {
        const left = @max(0, @floor(x - 2.5 * r));
        const right = @min(f(self.w), @ceil(x + 2.5 * r));
        const top = @max(0, @floor(y - 2.5 * r));
        const bottom = @min(f(self.h), @ceil(y + 2.5 * r));
        if (left >= right or top >= bottom) return;
        const inv = 1 / (r * r);
        for (@as(usize, @intFromFloat(top))..@as(usize, @intFromFloat(bottom))) |yy| {
            for (@as(usize, @intFromFloat(left))..@as(usize, @intFromFloat(right))) |xx| {
                const d = (sq(f(xx) - x) + sq(f(yy) - y)) * inv;
                const w = intensity / sq(1 + d);
                const p = self.pixels[(yy * self.w + xx) * 3 ..][0..3];
                inline for (0..3) |k| p[k] = channel(f(p[k]) + w * color[k]);
            }
        }
    }
};

/// Paint an RGB24 surface. 1 is Silk, 2 is Alpine.
/// Invalid dimensions leave the destination untouched.
pub fn render(bytes: []u8, w: usize, h: usize, scene: u8, time: f32, energy: f32) void {
    if (w == 0 or h == 0 or w > limit or h > limit or w * h > 16777216 or bytes.len != w * h * 3) return;
    const s = Screen{ .w = w, .h = h, .pixels = bytes, .t = if (!std.math.isFinite(time)) 0 else if (@abs(time) < 1048576) time else @mod(time, 1048576), .energy = if (std.math.isFinite(energy)) sat(energy) else 0 };
    if (scene == 1) silk(s) else alpine(s);
}
const Strand = struct { x: f32, z: f32, fuzz: f32, gain: f32 };
const fiber_count = 100;
const fibers = blk: {
    @setEvalBranchQuota(80000);
    var out: [fiber_count]Strand = undefined;
    for (&out, 0..) |*p, i| {
        const q = ((f(i) + 0.64 * rand(5 * i + 3)) / fiber_count - 0.5) * 2;
        p.* = .{ .x = q, .z = 0.33 * @sin(4.02 * q - 0.25) + 0.13 * @sin(6.7 * q + 0.2), .fuzz = rand(i + 5912) - 0.5, .gain = (0.19 + 1.55 * sq(rand(i + 83))) * (0.25 + 0.75 * sq(@cos(q * 1.4))) };
    }
    break :blk out;
};
// Filmic transfer for strand density. Dither before lookup for dark gradients.
const ember = blk: {
    @setEvalBranchQuota(80000);
    var table: [1024][3]u8 = undefined;
    for (&table, 0..) |*p, i| {
        const l = f(i) / 110;
        p.* = .{ channel(625 * l / (1 + 2.24 * l)), channel(93 * l / (1 + 0.29 * l)), channel(66 * l / (1 + 1.58 * l) + 163 * sq(l) / (24 + sq(l))) };
    }
    break :blk table;
};

/// Project three sheets of luminous threads along a twisting spine.
/// Along each transverse slice, crossing density yields the bright creases.
/// A pair of recursive filters spreads the light above and below.
fn silk(s: Screen) void {
    @setFloatMode(.optimized);
    const t = s.t;
    const h = f(s.h);
    const e = s.energy;
    const drift = @sin(t * 0.41);
    const amp = 0.72 + 0.45 * e;
    var light: [limit]f32 = undefined;
    var vignette: [limit]u8 = undefined;
    for (0..s.h) |i| {
        const v = f(i) / h;
        vignette[i] = channel(255 * smooth((0.95 - v) * 4.6) * smooth((v + 0.02) * 5) + 0.5);
    }
    var bloom: [limit]f32 = undefined;
    const k = @min(0.7, 13 / h);
    const spread = @min(0.8, 130 / h);
    const density = h / 515;
    for (0..s.w) |x| {
        @memset(light[0..s.h], 0);
        const u = (f(x) + 0.5) / f(s.w);
        const envelope = smooth((u - 0.18) * 2.85);
        const prime = (u - 0.619) * 11.15 - 0.66 * drift;
        const sway = @sin((u - 0.25) * 5.1 - 0.59 * @sin(0.51 * t));
        const depth = @cos(prime * 0.68 - t * 0.58);
        const a = 0.037 * @sin(1.8 * prime + t * 0.73);
        const main = 0.543 + 0.043 * sway - amp * (0.20 * @cos(prime) + a);
        const b = 0.31 + 0.32 * e;
        const fade = (0.026 + 0.98 * envelope) * (0.52 + 0.48 * smooth((1.22 - u) * 2.7));
        const crests = sq(0.5 + 0.5 * @cos(prime * 0.81 + t * 1.3));
        for (0..3) |layer| {
            const j = f(layer);
            const rot = (u - 0.4) * 11.0 + 0.96 * t + 1.06 * j + 0.34 * depth;
            const cs = @cos(rot);
            const sn = @sin(rot);
            const warp = @cos(10.8 * u - t * 0.54 - 1.9 * j);
            const radi = amp * (0.204 + 0.074 * @sin(10.2 * u + j + 0.61 * t));
            const base = switch (layer) {
                0 => main,
                1 => 0.475 - amp * (0.18 * @cos(1.065 * prime - 0.58) - 0.033 * warp),
                else => 0.428 + amp * 0.173 * @sin(prime * 0.72 + 0.81 - 0.44 * drift),
            };
            const gain = density * fade * switch (layer) {
                0 => @as(f32, 0.88) + b * crests,
                1 => @as(f32, 0.45) + 0.12 * warp,
                else => @as(f32, 0.26) + 0.10 * depth,
            };
            const flutter = 0.023 + 0.015 * @cos(22 * u - 2 * t + j);
            for (fibers) |p| {
                const vz = p.z + 0.52 * warp * sq(p.x) + p.fuzz * flutter;
                const yy = cs * p.x - sn * vz;
                const z = cs * vz + sn * p.x;
                const scale = 1.0 / (1 - 0.29 * z - 0.065 * depth);
                const pos = (base + radi * scale * yy) * h;
                if (pos < 0 or pos >= h - 1) continue;
                const i: usize = @intFromFloat(pos);
                const part = pos - f(i);
                const c = gain * p.gain * sq(scale);
                light[i] += c * (1 - part);
                light[i + 1] += c * part;
            }
        }
        var hi: f32 = 0;
        var lo: f32 = 0;
        for (0..s.h) |i| {
            hi += (light[i] - hi) * spread;
            lo += (hi - lo) * k;
            bloom[i] = hi * 0.94 + lo * 0.56;
        }
        hi = 0;
        lo = 0;
        const power = (0.84 + 0.30 * e) * (0.65 + 0.35 * sway) / 255;
        const dx = 1 + sq((u - 0.58) * 3.3);
        var n = hash(x);
        const inv = 1 / h;
        const warmth = 0.48 + 0.51 * @cos(10 * u - 6 + drift * 2.2);
        var y = s.h;
        while (y > 0) {
            y -= 1;
            hi += (light[y] - hi) * spread;
            lo += (hi - lo) * k;
            const v = f(y) * inv;
            const back = 1 / (dx + sq((v - 0.42) * 2.8));
            const a1 = hi * 0.94 + lo * 0.56 + bloom[y];
            const mask = f(vignette[y]);
            const l = (a1 + light[y] * 0.96) * power * mask;
            n = n *% 1664525 +% 1013904223;
            const dither = f(n >> 24) * (4.2 / 255.0) - 1.6;
            const color = ember[@as(usize, @intFromFloat(@min(1023, 110 * l + f(n & 255) / 256)))];
            const r = 9 + 28 * back + f(color[0]);
            const g = 5 + 5 * back + f(color[1]) * (0.61 + 0.64 * warmth);
            const blue = 13 + 14 * back + f(color[2]) * (1.21 - 0.53 * warmth);
            s.put(x, y, r + dither, g + dither, blue + dither);
        }
    }
    for (0..@min(800, s.w * s.h / 165)) |i| {
        const f1 = rand(i + 1);
        const x = @mod(rand(747 * i + 18) + t * (0.009 + 0.014 * f1), 1);
        const y = rand(843 * i + 21) + 0.033 * @sin(0.52 * t + 15 * x + 32 * f1);
        const lightness = sq(sq(f1)) * sq(smooth(1.7 * x)) * smooth(y * 4) * smooth((1 - y) * 4);
        const gain = 0.42 + 0.23 * @cos(5 * t + f(i) * 0.72);
        s.particle(x * f(s.w), y * h, 0.48 + density * 0.8 * sq(f1), .{ 255, 135, 79 }, gain * lightness);
    }
}

// A compact depth basis shared by every column. Rotate each Fourier pair
// with one phase per column rather than recomputing trig on the whole grid.
const Oscillator = struct {
    cs: f32,
    sn: f32,
    fn init(phase: f32) Oscillator {
        return .{ .cs = @cos(phase), .sn = @sin(phase) };
    }
    inline fn at(a: Oscillator, b: Oscillator) f32 {
        return a.cs * b.cs - a.sn * b.sn;
    }
};
const slices = 154;
const ridges = blk: {
    @setEvalBranchQuota(80000);
    var bands: [slices][5]Oscillator = undefined;
    for (&bands, 0..) |*line, i| {
        const z = f(i) / (slices - 1);
        line.* = .{ Oscillator.init(21 * z), Oscillator.init(-39 * z), Oscillator.init(78 * z), Oscillator.init(137 * z), Oscillator.init(22 * z) };
    }
    break :blk bands;
};

/// Sweep an orthographic terrain from the near edge into the distance.
/// Each pixel is painted only once, occluded slopes are skipped. A lavender
/// moon and its penumbra rise behind the silhouette.
fn alpine(s: Screen) void {
    @setFloatMode(.optimized);
    const t = s.t;
    const h = f(s.h);
    const w = f(s.w);
    const e = s.energy;
    const inv = 1 / h;
    const pan = 0.028 * @sin(t * 0.34);
    const aspect = w / h;
    const scale = 0.71 + 0.395 * e;
    const lunar_y = 0.343 + 0.014 * @sin(0.32 * t);
    const lunar_size = @min(0.206, aspect * 0.18);
    const limb = 1 / lunar_size;
    var adjacent: [slices]f32 = @splat(0);
    for (0..s.w) |x| {
        const u = (f(x) + 0.5) / w;
        const sky_x = (u - 0.688 + 0.27 * pan) * aspect;
        const dx = sq(sky_x);
        const center = u - 0.644 - pan;
        const lateral = center + 0.027 * @cos(20 * u - t * 0.7) + 0.013 * @cos(46 * u + 0.89 * t);
        const a = Oscillator.init(18 * center + t * 0.62);
        const b = Oscillator.init(33 * center + 0.3 * @sin(51 * u) + t * 0.92);
        const c = Oscillator.init(-61 * center + @sin(u * 17) - t * 1.66);
        const d = Oscillator.init(118 * center + @cos(u * 23) + t * 1.35);
        const pulse = Oscillator.init(7.2 * u - t);
        const mountain = 0.46 * scale / (1 + sq(6.84 * lateral));
        const neighbor = 0.366 * scale / (1 + sq(8.15 * (lateral + 0.196)));
        const satellite = 0.30 * scale / (1 + sq(8.42 * (lateral - 0.239)));
        const ridge = 0.62 + 0.055 * @cos(14.8 * u + 0.71 * t) + 0.029 * @sin(31.6 * u - 0.56 * t);
        const front = 0.38 + 0.17 * @sin(9.71 * u + 0.39 * t);
        const rear = 0.70 + 0.10 * @cos(11.35 * u - 0.71 * t);
        const exposure = 0.09 + 0.91 * smooth((u - 0.1) * 2.25);
        const radiance = exposure * (1 - 0.42 * smooth((u - 0.85) * 6.8));
        const cast = 0.5 + 0.5 * @cos(14 * u - 7 + pan * 25);
        var n = hash(x);
        var top = s.h;
        var prev = h * 1.08;
        for (ridges, 0..) |row, i| {
            const z = f(i) / (slices - 1);
            const macro = mountain / (1 + sq((ridge - z) * 8.6)) + neighbor / (1 + sq((front - z) * 9.3)) + satellite / (1 + sq((rear - z) * 7.5));
            const wave = a.at(row[0]) * 0.115 + b.at(row[1]) * 0.057 + c.at(row[2]) * 0.028 + d.at(row[3]) * 0.012;
            const swell = macro + (macro + 0.225) * (0.72 + e * 0.61) * wave;
            // Compress the tallest crests to preserve a band of sky.
            const elev = swell / (1 + 0.44 * @max(0, swell));
            const alt = 1.06 - 0.512 * z - elev;
            const y = h * alt;
            const slope = (prev - y) * inv * 142;
            const dx_abs = @min(8, @abs(adjacent[i] - y));
            adjacent[i] = y;
            defer prev = y;
            if (y >= f(top) or top == 0) continue;
            const edge: usize = @intFromFloat(@max(0, y));
            const facing = 1 / (1 + 0.36 * sq(slope - 0.5));
            const ambient = sq(z);
            const key = smooth(elev * 2.25);
            const mask = smooth((0.92 - alt) * 3.6) * radiance;
            const haze = ambient * (0.72 + 0.28 * cast);
            const sun = mask * (0.19 + 0.7 * key + 0.51 * facing + 0.27 * wave);
            const ridge_light = sun * (0.59 + 0.4 * pulse.at(row[4])) * (0.68 + 0.52 * cast);
            const r = 9 + mask * (98 * haze + 20 * key) + 65 * ridge_light;
            const g = 9 + mask * (69 * haze + 24 * key) + 42 * ridge_light;
            const blue = 24 + mask * (165 * haze + 66 * key) + 127 * ridge_light;
            // Project one contour stroke. Steep sections cover a broader
            // vertical span per column, so widen the filter there.
            const width = 1 / (1 + 0.48 * dx_abs);
            const edge_tint = (84 + 88 * key) * sun * (0.3 + 0.7 * width);
            while (top > edge) {
                top -= 1;
                n = n *% 1664525 +% 1013904223;
                const dither = f(n >> 24) * (4.5 / 255.0) - 1.75;
                const band = @max(0, 1 - @abs((f(top) + 0.5 - y) * width - 0.5));
                const lit = band * edge_tint;
                s.put(x, top, r + lit + dither, g + 0.84 * lit + dither, blue + 1.09 * lit + dither);
            }
        }
        while (top > 0) {
            top -= 1;
            const v = (f(top) + 0.5) * inv;
            const rr = dx + sq(v - lunar_y);
            const dist = @sqrt(rr) - lunar_size;
            const ring = 1 / (1 + sq(dist * 44));
            const body = sat(0.5 - dist * h);
            const shade = 1 / (1 + rr * 9);
            const dark = smooth((v + 0.05) * 3.25);
            const haze = (0.4 + 0.60 * dark) * shade;
            const moon = body * (0.76 - 0.36 * (v - lunar_y) * limb);
            n = n *% 1664525 +% 1013904223;
            const dither = f(n >> 24) * (4.5 / 255.0) - 1.50;
            const r = 6 + 103 * haze + 85 * ring + 156 * moon;
            const g = 6 + 69 * haze + 52 * ring + 146 * moon;
            const blue = 22 + 180 * haze + 80 * ring + 107 * moon;
            s.put(x, top, r + dither, g + dither, blue + dither);
        }
    }
    for (0..@min(1500, s.w * s.h / 225)) |i| {
        const k = rand(533 * i + 61);
        const x = @mod(rand(79 * i + 1287) + t * k * 0.0018, 1);
        const y = rand(87 * i + 124) * 0.71;
        const outside = smooth(55 * (sq(aspect * (x - 0.688 + 0.27 * pan)) + sq(y - lunar_y) - sq(lunar_size)));
        const fall = smooth((0.62 - y) * 4) * outside;
        const gain = (0.6 + 0.32 * @sin(1.84 * t + f(i))) * sq(k) * fall;
        s.particle(x * w, y * h, (0.48 + 0.65 * sq(sq(k))) * @min(1.6, 0.5 + h / 1400), .{ 177, 189, 255 }, gain);
    }
}

test "fields fully repaint the destination, animate and respond to energy" {
    const w = 94;
    const h = 57;
    var a: [3 * w * h]u8 = @splat(0);
    var b: [a.len]u8 = @splat(255);
    for ([_]u8{ 1, 2 }) |scene| {
        render(&a, w, h, scene, 4, 0.5);
        render(&b, w, h, scene, 4, 0.5);
        try std.testing.expectEqualSlices(u8, &a, &b);
        render(&b, w, h, scene, 4.25, 0.5);
        try std.testing.expect(!std.mem.eql(u8, &a, &b));
        render(&b, w, h, scene, 4, 0.95);
        try std.testing.expect(!std.mem.eql(u8, &a, &b));
    }
    render(&a, w, h, 1, 1, 0.5);
    render(&b, w, h, 2, 1, 0.5);
    try std.testing.expect(!std.mem.eql(u8, &a, &b));
}

test "fields handle thin strips, isolated pixels and nonfinite animation controls" {
    var storage: [40 * 30 * 3 + 2]u8 = @splat(0x4b);
    for ([_]u8{ 1, 2 }) |scene| {
        for ([_][2]usize{ .{ 1, 1 }, .{ 1, 17 }, .{ 40, 1 }, .{ 40, 30 } }) |size| {
            const w = size[0];
            const h = size[1];
            const span = storage[1..][0 .. w * h * 3];
            const guard = storage[span.len + 1];
            render(span, w, h, scene, std.math.inf(f32), std.math.nan(f32));
            render(span, w, h, scene, -std.math.floatMax(f32), -17);
            render(span, w, h, scene, 317.25, 1024);
            try std.testing.expectEqual(@as(u8, 0x4b), storage[0]);
            try std.testing.expectEqual(guard, storage[span.len + 1]);
        }
    }
    @memset(&storage, 31);
    render(&storage, 40, 30, 1, 1, 1);
    render(&storage, 0, 0, 2, 1, 1);
    render(&storage, std.math.maxInt(usize), 40, 1, 1, 1);
    try std.testing.expect(std.mem.allEqual(u8, &storage, 31));
}

// A luminous torus knot made of moving, additive silk filaments.
const std = @import("std");
const Point = struct { x: f32, y: f32 };
const C = struct {
    r: f32,
    g: f32,
    b: f32,
    fn mix(a: C, b: C, k: f32) C {
        return .{ .r = a.r + (b.r - a.r) * k, .g = a.g + (b.g - a.g) * k, .b = a.b + (b.b - a.b) * k };
    }
    fn scale(c: C, v: f32) C {
        return .{ .r = c.r * v, .g = c.g * v, .b = c.b * v };
    }
};
fn rgb(r: f32, g: f32, b: f32) C {
    return .{ .r = r, .g = g, .b = b };
}
fn f(i: usize) f32 {
    return @floatFromInt(i);
}
fn byte(x: f32) u8 {
    return @intFromFloat(@min(255, @max(0, x)));
}
fn hash(i: u32) f32 {
    var v = i *% 2654435761;
    v = (v ^ (v >> 16)) *% 2246822519;
    return @as(f32, @floatFromInt(v ^ (v >> 13))) * (1.0 / 4294967296.0);
}
const Img = struct {
    data: []u8,
    w: usize,
    h: usize,
    inline fn add(m: Img, x: i32, y: i32, c: C, k: f32) void {
        if (x < 0 or y < 0 or x >= m.w or y >= m.h) return;
        const i = (@as(usize, @intCast(y)) * m.w + @as(usize, @intCast(x))) * 3;
        m.data[i] +|= byte(c.r * k);
        m.data[i + 1] +|= byte(c.g * k);
        m.data[i + 2] +|= byte(c.b * k);
    }
    inline fn dot(m: Img, x: f32, y: f32, c: C) void {
        const ix: i32 = @intFromFloat(@floor(x));
        const iy: i32 = @intFromFloat(@floor(y));
        const u = x - @floor(x);
        const v = y - @floor(y);
        m.add(ix, iy, c, (1 - u) * (1 - v));
        m.add(ix + 1, iy, c, u * (1 - v));
        m.add(ix, iy + 1, c, (1 - u) * v);
        m.add(ix + 1, iy + 1, c, u * v);
    }
    fn segment(m: Img, p: Point, q: Point, c: C) void {
        const dx = q.x - p.x;
        const dy = q.y - p.y;
        const dist = @max(@abs(dx), @abs(dy));
        if (dist < 0.001) return;
        const n: usize = @intFromFloat(@ceil(dist));
        const weight = 1 / f(n);
        const tint = c.scale(@max(0.16, dist * weight));
        var x = p.x;
        var y = p.y;
        for (0..n) |_| {
            m.dot(x, y, tint);
            x += dx * weight;
            y += dy * weight;
        }
    }
};
pub fn render(data: []u8, w: usize, h: usize, time: f32, energy: f32) void {
    if (w == 0 or h == 0 or w > 8192 or h > 8192 or data.len != w * h * 3) return;
    const m = Img{ .data = data, .w = w, .h = h };
    const s = @min(f(w) * 0.117, f(h) * 0.146);
    const cx = if (f(w) > f(h) * 1.15) f(w) * 0.607 else f(w) * 0.53;
    const cy = f(h) * 0.45;
    const phase = time * 0.51;
    const dx = 1 / (s * 3.0);
    for (0..h) |y| {
        const v = (f(y) - cy) * dx;
        const b = (v + 0.6) * (v + 0.6);
        const k = (v - 0.5) * (v - 0.5);
        for (0..w) |x| {
            const u = (f(x) - cx) * dx;
            const teal = 1.0 / (1 + 3.3 * ((u - 0.42) * (u - 0.42) + b));
            const violet = 1.0 / (1 + 3.6 * ((u + 0.40) * (u + 0.40) + k));
            const i = (y * w + x) * 3;
            const noise = hash(@intCast(i)) * 2.8;
            data[i] = byte(3 + 3 * teal + 10 * violet + noise);
            data[i + 1] = byte(7 + 32 * teal + 9 * violet + noise);
            data[i + 2] = byte(15 + 34 * teal + 37 * violet + noise);
        }
    }
    const ax = 0.34 + 0.38 * @sin(0.4 * phase);
    const ay = 0.24 * @cos(phase * 0.66) - 0.16;
    const angle = 0.86 + phase * 0.24;
    const steps = @min(320, @max(72, w / 2));
    const wires = @min(100, @max(14, w / 11));
    const density = @max(0.32, @min(1.28, s / 102 * f(114) / f(wires)));
    var trace: [128]Point = undefined;
    for (0..steps + 1) |i| {
        const t = 2.0 * std.math.pi * f(i) / f(steps);
        const a = 2 * t + angle;
        const phi = 3 * t + 0.20 * @sin(phase);
        const r = 1.72 + 0.92 * @cos(phi);
        const z = 1.08 * @sin(phi);
        const x = r * @cos(a);
        const y = r * @sin(a);
        const ry = @cos(ax) * y - @sin(ax) * z;
        const rz = @sin(ax) * y + @cos(ax) * z;
        const rx = x * @cos(ay) - rz * @sin(ay);
        const depth = x * @sin(ay) + rz * @cos(ay);
        const pers = 1 + depth * 0.074;
        const wave = s * (0.52 + 0.15 * @sin(5 * t + phase * 1.4) + energy * 0.50 - 0.14);
        const tilt = 1.7 * @sin(2 * t - phase) + t * 2;
        const px = cx + s * pers * rx;
        const py = cy + s * pers * ry;
        const ux = wave * @cos(a + 0.5 * @sin(tilt));
        const uy = wave * @sin(a + 0.5 * @sin(tilt));
        const vx = wave * 0.38 * @cos(a + tilt + 1.6);
        const vy = wave * 0.67 * @sin(a + tilt + 1.6);
        const tone = 0.52 + 0.44 * @sin(2 * t + 0.9 + phase * 0.3);
        const start = rgb(115, 53, 250).mix(rgb(23, 130, 255), tone);
        const end = rgb(40, 124, 250).mix(rgb(34, 255, 194), tone);
        const intensity = (1.08 + 0.28 * depth) * (0.90 + 0.17 * @sin(4 * t + phase * 1.4));
        for (0..wires) |j| {
            const u = f(j) / f(wires - 1);
            const e = 2 * u - 1;
            const twist = t * 3.0 + phase * 0.94 + e * 1.5;
            const f1 = e * (1 + 0.30 * @sin(twist)) + 0.17 * @sin(twist + 2.1 * e);
            const f2 = 0.73 * @cos(twist + e * 2.6) + 0.22 * @sin(twist * 2 - 3 * e);
            const p = Point{ .x = px + ux * f1 + vx * f2, .y = py + uy * f1 + vy * f2 };
            const lit = 0.5 + 0.5 * @cos(t * 3 - 4 * u + phase * 1.4);
            const gleam = lit * lit * lit * lit;
            const c = start.mix(end, u * 0.75 + 0.25 * gleam).mix(rgb(203, 251, 255), gleam * 0.53);
            var weight = (0.10 + 0.23 * gleam) * (0.6 + hash(@intCast(j)) * 0.65);
            if (j % 13 == 0 or j == wires - 1) weight *= 2.3;
            if (i != 0) m.segment(trace[j], p, c.scale(density * intensity * weight));
            trace[j] = p;
        }
    }
    for (0..@min(2400, w * 2)) |i| {
        const n: u32 = @intCast(i * 5);
        const a = hash(n) * 6.28 + phase * (0.04 + hash(n + 1) * 0.2);
        const radius = (hash(n + 2) * 2.8 + 1.08) * s;
        const tint = rgb(75, 137, 255).mix(rgb(116, 255, 227), hash(n + 4));
        const fade = hash(n + 3);
        const gain = (0.4 + 0.3 * @sin(phase * 2 + f(i))) * fade * fade * fade;
        m.dot(cx + radius * @cos(a), cy + radius * @sin(a) * 0.88, tint.scale(gain));
    }
}
test "orbit varies with time" {
    var data: [80 * 48 * 3]u8 = undefined;
    render(&data, 80, 48, 0, 0.6);
    const first = std.hash.Wyhash.hash(0, &data);
    render(&data, 80, 48, 1, 0.6);
    try std.testing.expect(first != std.hash.Wyhash.hash(0, &data));
}

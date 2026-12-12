const ui = @import("tidal");
const mix = ui.mix;
fn f(x: anytype) f32 {
    return @floatFromInt(x);
}
const logo = [_][]const u8{
    "11111 111 11110 01110 10000",
    "00100 010 10001 10001 10000",
    "00100 010 10001 11111 10000",
    "00100 010 10001 10001 10000",
    "00100 111 11110 10001 11111",
};
pub fn draw(c: ui.Canvas, t: f32, colors: [3]u32) void {
    const n = c.w;
    const height = c.h;
    if (n < 48 or height < 10 or height > 64) return;
    const bg = 0x0b0e18;
    const sun = f(n) * 0.776;
    const radius = @min(f(n) * 0.126, f(height) * 0.72);
    const horizon = f(height) * 0.61;
    for (0..n) |x| {
        const dx = f(x) - sun;
        for (0..height) |y| {
            const dy = (f(y) - horizon + radius * 0.28) * 2;
            const d = @sqrt(dx * dx + dy * dy);
            const bloom = @max(0, 1 - d / (radius * 2.4));
            const sky = mix(bg, colors[2], bloom * bloom * 0.24);
            const seed = (x * 1723 + y * 11939 + x * y * 233) % 257;
            if (d < radius and f(y) < horizon + 0.5) {
                const p = (dy / radius + 1) * 0.5;
                const shade = mix(0xffe6ae, colors[2], p * 1.55);
                const stripe: u21 = if (p > 0.52) '▀' else if (p > 0.37) '▆' else '█';
                c.put(x, y, stripe, .{ .fg = shade, .bg = sky });
            } else if (seed < 9 and f(y) < horizon) {
                c.put(x, y, if (seed == 1) '✦' else '·', .{ .fg = mix(sky, colors[1], 0.48 + 0.36 * @sin(t * 1.8 + f(x + y))), .bg = sky });
            } else c.put(x, y, ' ', .{ .fg = 0xf2f1fc, .bg = sky });
        }
    }
    const scale: usize = if (n >= 91) 2 else 1;
    const lx = (n * 60 / 100 - 27 * scale) / 2;
    for (logo, 0..) |line, j| for (line, 0..) |bit, i| {
        if (bit == '1') c.fill(.{ .x = lx + i * scale, .y = 1 + j, .w = scale, .h = 1 }, '█', .{ .fg = mix(0xf2f1fc, colors[1], f(j) * 0.11 + 0.06 * @sin(f(i) * 0.22 - t)), .bg = bg });
    };
    // Sample a moving surface at two by four subpixels per terminal cell.
    const bits = [2][4]u8{ .{ 1, 2, 4, 64 }, .{ 8, 16, 32, 128 } };
    for (0..n) |x| {
        var dots = [_]u8{0} ** 64;
        var tint = [_]u32{0} ** 64;
        for (0..2) |sub| {
            const u = (f(x) + f(sub) * 0.5) / f(n);
            for (0..15) |k| {
                const z = f(k) / 14;
                const a = @sin(u * 12 - t * 0.85 + z * 3.9);
                const b = @sin(u * 20 + t * 0.73 - z * 5.3);
                const v = horizon + (f(height) - horizon) * (z * 0.73 + 0.14) + (a * 1.04 + b * 0.6 + @sin(u * 33 + z * 4 + t) * 0.35) * (0.65 + z * 0.72);
                if (v < 6 or v >= f(height)) continue;
                const py: usize = @intFromFloat(v * 4);
                dots[py / 4] |= bits[sub][py % 4];
                const wash = mix(colors[1], colors[2], @max(0, 1 - @abs(u - 0.776) * 5) * 1.25);
                tint[py / 4] = mix(bg, mix(wash, colors[0], z * z), 0.38 + 0.55 * (0.5 + 0.5 * @sin(z * 16 + u * 6 - t)));
            }
        }
        for (0..height) |y| if (dots[y] != 0) {
            c.put(x, y, 0x2800 + @as(u21, dots[y]), .{ .fg = tint[y], .bg = bg });
        };
    }
}

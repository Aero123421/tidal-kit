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
const narrow_logo = [_][]const u8{
    "111 111 110 010 100",
    "010 010 101 101 100",
    "010 010 101 111 100",
    "010 010 101 101 100",
    "010 111 110 101 111",
};
const bg = ui.diff.Theme.dusk.base.bg;
const strand = 8;

// Signed displacement from the undisturbed waterline, in terminal rows.
fn displacement(u: f32, t: f32, z: f32) f32 {
    const a = @sin(u * 12 - t * 0.85 + z * 3.9);
    const b = @sin(u * 20 + t * 0.73 - z * 5.3);
    return (a * 1.04 + b * 0.6 + @sin(u * 33 + z * 4 + t) * 0.35) * (0.65 + z * 0.72);
}

/// Upward displacement in Braille dots at the left subpixel of column x.
pub fn sample(x: usize, width: usize, t: f32) f32 {
    return -4 * displacement(f(x) / f(width), t, f(strand) / 14);
}

pub fn draw(c: ui.Canvas, t: f32, colors: [3]u32, probe: usize) void {
    const n = c.w;
    const height = c.h;
    if (n < 36 or height < 9 or height > 64) return;
    const sun = f(n) * 0.776;
    const horizon = @max(6, f(height) * 0.54);
    const radius = @min(f(n) * 0.126, (horizon - 0.8) / 0.78);
    for (0..n) |x| {
        const dx = f(x) - sun;
        for (0..height) |y| {
            const dy = (f(y) - horizon + radius * 0.28) * 2;
            const d = @sqrt(dx * dx + dy * dy);
            const bloom = @max(0, 1 - d / (radius * 2.4));
            const fade = @min(1, @max(0, (horizon + 1 - f(y)) * 0.33));
            const sky = mix(bg, colors[2], bloom * bloom * 0.24 * fade);
            const seed = (x * 1723 + y * 11939 + x * y * 233) % 257;
            if (d < radius and f(y) < horizon - 0.5) {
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
    const word = if (n < 48) &narrow_logo else &logo;
    const lx = (n * 60 / 100 - word[0].len * scale) / 2;
    const ly = if (height == 9) 0 else @max(1, height / 4 -| 2);
    for (word.*, 0..) |line, j| for (line, 0..) |bit, i| {
        if (bit == '1') c.fill(.{ .x = lx + i * scale, .y = ly + j, .w = scale, .h = 1 }, '█', .{ .fg = mix(0xf2f1fc, colors[1], f(j) * 0.19 + 0.06 * @sin(f(i) * 0.22 - t)), .bg = bg });
    };
    // Sample a moving surface at two by four subpixels per terminal cell.
    const bits = [2][4]u8{ .{ 1, 2, 4, 64 }, .{ 8, 16, 32, 128 } };
    for (0..n) |x| {
        var dots = [_]u8{0} ** 64;
        var tint = [_]u32{0} ** 64;
        for (0..2) |sub| {
            const u = (f(x) + f(sub) * 0.5) / f(n);
            const wash = mix(colors[1], colors[2], @max(0, 1 - @abs(u - 0.776) * 5) * 1.25);
            for (0..15) |k| {
                const z = f(k) / 14;
                const v = horizon + (f(height) - horizon) * (z * 0.73 + 0.14) + displacement(u, t, z);
                if (v < f(ly + 5) or v >= f(height)) continue;
                const py: usize = @intFromFloat(v * 4);
                dots[py / 4] |= bits[sub][py % 4];
                tint[py / 4] = mix(bg, mix(wash, colors[0], z * z), 0.55 + 0.45 * (0.5 + 0.5 * @sin(z * 16 + u * 6 - t)));
            }
        }
        for (0..height) |y| if (dots[y] != 0) {
            c.put(x, y, 0x2800 + @as(u21, dots[y]), .{ .fg = tint[y], .bg = bg });
        };
    }
    const waterline = horizon + (f(height) - horizon) * (f(strand) / 14 * 0.73 + 0.14);
    const level = waterline - sample(probe, n, t) * 0.25;
    const py: usize = @intFromFloat(@min(f(height - 1), level));
    c.put(probe, py, '◆', .{ .fg = 0xffffff, .bg = bg, .attrs = .{ .bold = true } });
    for (py + 1..height) |y| c.put(probe, y, '┊', .{ .fg = colors[0], .bg = bg });
}

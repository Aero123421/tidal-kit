//! Draw at 160 by 72 samples. Each terminal cell holds a pair of colors.
//! All the scenery, including the lettering, is drawn with half-block primitives.
const ui = @import("tidal");
const Pixels = ui.graphics.Pixels;
pub const columns = 160;
pub const rows = 36;
pub const frames = 48;

const ink = 0x101b38;
const rock = 0x233258;
const slate = 0x3f4874;
const ochre = 0xe87548;
const paper = 0xfff3ce;
const foam = 0xb0e5d9;
const Point = [2]i32;

fn i(n: usize) i32 {
    return @intCast(n);
}

// Straight segments between hand-placed points give the capes their stepped edges.
fn ridge(p: Pixels, profile: []const Point, bottom: i32, color: u32) void {
    for (profile[0 .. profile.len - 1], profile[1..]) |a, b| {
        var x = a[0];
        while (x < b[0]) : (x += 1) {
            const y = a[1] + @divFloor((b[1] - a[1]) * (x - a[0]), b[0] - a[0]);
            p.fillRect(x, y, 1, bottom - y, color);
        }
    }
}

fn sky(p: Pixels) void {
    const stops = [_]u32{ 0x294f86, 0x587da9, 0xbe8ca1, 0xff9669, 0xffc462, 0xffdf8b };
    for (0..45) |y| {
        const color = ui.graphics.ramp(&stops, @as(f32, @floatFromInt(y)) / 44);
        p.fillRect(0, i(y), columns, 1, color);
    }
    // West-facing banks of cloud. Flat bases and backlit edges.
    ridge(p, &.{ .{ 74, 15 }, .{ 79, 14 }, .{ 83, 14 }, .{ 87, 12 }, .{ 91, 12 }, .{ 96, 9 }, .{ 98, 9 }, .{ 102, 6 }, .{ 108, 6 }, .{ 112, 10 }, .{ 115, 10 }, .{ 118, 13 }, .{ 133, 14 } }, 16, 0xffbb8c);
    ridge(p, &.{ .{ 75, 16 }, .{ 84, 15 }, .{ 87, 14 }, .{ 92, 14 }, .{ 95, 12 }, .{ 98, 12 }, .{ 102, 8 }, .{ 108, 8 }, .{ 111, 11 }, .{ 115, 12 }, .{ 119, 14 }, .{ 127, 17 } }, 17, 0xb07991);
    p.fillRect(83, 17, 30, 1, 0xe28c83);
    p.fillRect(70, 15, 9, 1, 0xffbd90);
    p.fillRect(92, 20, 14, 1, 0xffc485);
    ridge(p, &.{ .{ 127, 20 }, .{ 136, 17 }, .{ 140, 16 }, .{ 144, 11 }, .{ 148, 11 }, .{ 152, 7 }, .{ 155, 7 }, .{ 160, 3 } }, 21, 0xffb481);
    ridge(p, &.{ .{ 131, 21 }, .{ 137, 18 }, .{ 141, 18 }, .{ 145, 13 }, .{ 149, 13 }, .{ 154, 9 }, .{ 158, 9 }, .{ 160, 7 } }, 22, 0x88678a);
    p.fillRect(146, 22, 14, 2, 0xb86679);
    p.fillRect(136, 24, 15, 1, 0xffc280);
    p.fillRect(0, 25, 17, 1, 0xffac79);
    p.fillRect(22, 27, 19, 1, 0xffcc85);
    p.fillRect(43, 27, 3, 1, 0xffcc85);
    p.fillRect(6, 28, 8, 1, 0xffb87c);
    p.fillRect(12, 29, 7, 1, 0xffb87c);
    p.fillRect(39, 32, 10, 1, 0xffc583);
    p.fillRect(103, 36, 9, 1, 0xffdb80);
    p.fillRect(55, 24, 21, 1, 0xffbf7c);
    p.fillRect(63, 25, 10, 1, 0xffbf7c);
    p.disc(87, 35, 11, 0xffdf7c);
    p.disc(87, 35, 10, 0xfff4b5);
    p.fillRect(65, 34, 16, 1, 0xffdb80);
    p.fillRect(93, 31, 14, 1, 0xffc96d);
    p.fillRect(95, 32, 8, 1, 0xffc96d);
    p.fillRect(75, 40, 34, 1, 0xffe187);
    ridge(p, &.{ .{ 0, 33 }, .{ 13, 30 }, .{ 20, 32 }, .{ 29, 30 }, .{ 42, 36 }, .{ 46, 35 }, .{ 58, 39 }, .{ 62, 38 }, .{ 68, 40 }, .{ 80, 43 }, .{ 87, 45 } }, 45, 0xdc7972);
    ridge(p, &.{ .{ 0, 29 }, .{ 7, 32 }, .{ 11, 32 }, .{ 20, 36 }, .{ 26, 35 }, .{ 38, 40 }, .{ 47, 41 }, .{ 58, 44 }, .{ 72, 45 } }, 45, 0x9e5974);
    ridge(p, &.{ .{ 0, 33 }, .{ 9, 37 }, .{ 17, 38 }, .{ 24, 41 }, .{ 32, 42 }, .{ 38, 44 }, .{ 47, 45 } }, 45, 0x534773);
    ridge(p, &.{ .{ 88, 45 }, .{ 103, 40 }, .{ 109, 41 }, .{ 120, 36 } }, 45, 0xc76f68);
    // The last light picks out a few ledges on the far shore.
    p.line(28, 30, 40, 35, 0xff996b);
    p.line(40, 37, 45, 38, 0xf48a62);
    p.line(7, 32, 14, 35, 0xda7270);
    p.line(25, 35, 34, 38, 0xf48a62);
    p.line(30, 39, 37, 40, 0xc76467);
    p.line(2, 34, 9, 37, 0x79476a);
    p.line(0, 35, 11, 41, 0x403e65);
    p.line(17, 38, 20, 39, 0x77426a);
    for ([_]i32{ 1, 5, 6, 10, 14, 20, 21, 23, 30, 34 }) |x|
        p.plot(x, 43, if (@mod(x, 3) == 0) paper else ochre);
}

fn sea(p: Pixels, t: usize) void {
    const colors = [_]u32{ 0xe99774, 0x99758b, 0x4d6e96, 0x276189, 0x174571, 0x123059 };
    // Only the wave crests and slivers of reflected sun change on each draw.
    for (0..27) |k| {
        const y = 45 + i(k);
        const color = ui.graphics.ramp(&colors, @as(f32, @floatFromInt(k)) / 26);
        p.fillRect(0, y, columns, 1, color);
        const phase = (t + k * 7) % 16;
        const lift = i(@min(phase, 16 - phase));
        const x = 87 + @divFloor((lift - 4) * (i(k) + 3), 16);
        const r = 11 - i(k / 4) + i((k * 7) % 5) - 2;
        p.fillRect(x - r - 4, y, 2 * r + 8, 1, if (k < 8) 0xffb154 else if (k < 14) 0xf9895c else 0xc77576);
        p.fillRect(x - r + 2, y, 2 * r - 3, 1, if (k < 6) 0xfff8a6 else if (k < 16) 0xffce6d else 0xff9956);
        if (k % 3 != 1) p.fillRect(x - 5 + lift, y, 5, 1, paper);
        for (0..9) |j| {
            const seed = k * 51 + j * 29 + j * k * 7;
            const u = i(seed % 132) + (if (j % 2 == 0) lift else -lift);
            const cold = if (k < 8) @as(u32, 0xb86a78) else 0x254778;
            p.fillRect(u, y, 2 + i(seed % 8), 1, if (seed % 4 == 0) ui.mix(color, foam, 0.46) else if (u > 69 and u < 100) color else ui.mix(cold, color, 0.54));
        }
    }
}

fn pine(p: Pixels, x: i32, y: i32, h: i32) void {
    p.line(x, y - h, x, y, ink);
    var n: i32 = 2;
    while (n < h - 1) : (n += 1) {
        const w = @divTrunc(n, 4) + @mod(n, 3) - 1;
        p.line(x - w, y - h + n + 1, x + w, y - h + n, ink);
    }
}

fn headland(p: Pixels) void {
    // Broken strata and the path up from the water.
    ridge(p, &.{ .{ 96, 61 }, .{ 99, 57 }, .{ 103, 57 }, .{ 105, 51 }, .{ 110, 49 }, .{ 113, 42 }, .{ 117, 40 }, .{ 119, 37 }, .{ 132, 36 }, .{ 143, 38 }, .{ 153, 35 }, .{ 160, 35 } }, 72, ink);
    ridge(p, &.{ .{ 99, 57 }, .{ 103, 56 }, .{ 106, 51 }, .{ 111, 49 }, .{ 114, 42 }, .{ 119, 39 }, .{ 128, 37 }, .{ 139, 41 }, .{ 152, 36 }, .{ 160, 39 } }, 52, rock);
    ridge(p, &.{ .{ 105, 52 }, .{ 111, 48 }, .{ 114, 42 }, .{ 120, 37 }, .{ 127, 37 }, .{ 131, 40 }, .{ 139, 39 }, .{ 145, 40 }, .{ 157, 35 }, .{ 160, 36 } }, 44, slate);
    p.line(119, 38, 134, 37, ochre);
    p.line(114, 42, 121, 38, 0xffb45b);
    p.line(112, 47, 115, 42, ochre);
    p.line(108, 50, 112, 48, 0xb65a54);
    p.line(104, 55, 108, 50, slate);
    p.line(116, 47, 119, 42, 0x98525d);
    p.line(118, 46, 121, 41, ink);
    p.line(107, 55, 115, 48, rock);
    p.line(128, 41, 150, 40, ink);
    p.line(131, 43, 159, 42, ink);
    p.line(122, 45, 128, 41, 0x2e3963);
    p.line(113, 52, 118, 49, 0x854760);
    p.line(117, 55, 131, 46, 0x363c6a);
    p.line(119, 55, 130, 49, 0x303661);
    p.line(128, 46, 136, 45, slate);
    p.line(144, 37, 159, 37, 0x543355);
    for (0..5) |n| p.fillRect(107 + 4 * i(n), 46 - 2 * i(n), 1, 3, ink);
    p.line(107, 46, 123, 38, ink);
    for (0..6) |n| pine(p, 145 + 3 * i(n), 39 - i(n / 2), 8 + i((n * 5) % 9));
    // Keeper's cottage.
    p.fillRect(131, 33, 13, 5, 0xc26a52);
    p.fillRect(132, 33, 5, 5, 0xffcb80);
    p.fillRect(140, 28, 2, 4, rock);
    ridge(p, &.{ .{ 129, 34 }, .{ 133, 29 }, .{ 142, 29 }, .{ 146, 34 } }, 34, ink);
    ridge(p, &.{ .{ 130, 34 }, .{ 134, 30 }, .{ 138, 34 } }, 34, 0xffcb80);
    p.fillRect(133, 34, 2, 4, rock);
    p.fillRect(139, 34, 3, 2, paper);
    // Tower, red band, balcony and lantern.
    for (0..20) |k| {
        const r = 3 + i(k / 7);
        const y = 18 + i(k);
        const stripe = k >= 6 and k <= 11;
        p.fillRect(124 - r, y, 2 * r + 1, 1, ink);
        p.fillRect(124 - r, y, r + 3, 1, if (stripe) 0xbb3a42 else 0xb07d82);
        p.fillRect(124 - r, y, r, 1, if (stripe) 0xf34b28 else 0xffc17e);
        p.fillRect(124 - r, y, 2, 1, if (stripe) 0xff8443 else paper);
    }
    for ([_]i32{ 21, 26, 31 }) |y| p.fillRect(123, y, 1, 2, ink);
    p.fillRect(122, 34, 3, 4, rock);
    p.fillRect(119, 37, 11, 1, ink);
    p.line(123, 19, 121, 19, ochre);
    p.fillRect(119, 18, 11, 2, ink);
    p.fillRect(117, 17, 15, 1, ink);
    p.fillRect(117, 14, 15, 1, ink);
    for (0..8) |n| p.fillRect(117 + 2 * i(n), 15, 1, 2, ink);
    p.fillRect(120, 10, 9, 7, ink);
    p.fillRect(121, 11, 7, 4, 0xff792f);
    p.fillRect(121, 11, 5, 4, 0xffda65);
    p.fillRect(122, 11, 2, 4, 0xfffee0);
    p.fillRect(126, 11, 1, 5, ink);
    p.fillRect(118, 9, 13, 1, ink);
    ridge(p, &.{ .{ 119, 9 }, .{ 124, 5 }, .{ 130, 9 } }, 9, ink);
    p.line(119, 9, 123, 6, ochre);
    p.line(124, 2, 124, 5, ink);
    p.fillRect(125, 2, 4, 1, 0xfa5941);
    p.fillRect(125, 3, 2, 1, 0xfa5941);
}

fn shore(p: Pixels, t: usize) void {
    ridge(p, &.{ .{ 0, 49 }, .{ 11, 52 }, .{ 15, 56 }, .{ 22, 57 }, .{ 26, 62 }, .{ 32, 62 }, .{ 39, 69 }, .{ 54, 72 } }, 72, ink);
    ridge(p, &.{ .{ 0, 49 }, .{ 12, 52 }, .{ 14, 57 }, .{ 21, 57 }, .{ 24, 62 }, .{ 27, 64 } }, 58, rock);
    p.line(0, 49, 10, 51, slate);
    p.line(12, 53, 16, 57, slate);
    p.line(17, 57, 22, 57, 0xc47a72);
    p.line(24, 60, 26, 62, slate);
    // Foam at the base of the headland.
    for (0..14) |n| {
        const x = 100 - i(n * 39 % 54);
        const y = 61 + i(n * 13 % 11);
        const offset = i((t / 3 + n) % 4);
        p.fillRect(x - offset, y, 3 + i(n % 5), 1, if (n % 3 == 0) foam else 0x4994b0);
    }
    ridge(p, &.{ .{ 84, 72 }, .{ 93, 68 }, .{ 98, 68 }, .{ 102, 63 }, .{ 107, 63 }, .{ 110, 60 }, .{ 117, 59 }, .{ 126, 53 }, .{ 133, 51 }, .{ 138, 48 }, .{ 150, 48 }, .{ 160, 45 } }, 72, 0x0a162d);
    p.line(117, 59, 126, 53, rock);
    p.line(137, 49, 146, 48, slate);
    for (0..75) |n| {
        const x = if (n % 2 == 0) i(n * 37 % 38) else 159 - i(n * 19 % 52);
        const y = if (n % 2 == 0) 56 + @divFloor(x * 2, 5) else 56 + @divFloor((159 - x) * 2, 7);
        const tip = y - i(n * 13 % 10);
        const stem = x - 2 + i(n % 6);
        const tone = if (n % 3 == 0) @as(u32, 0x294560) else if (n % 3 == 1) @as(u32, 0x172f4a) else ink;
        p.line(x, y + 3, stem, tip, tone);
        if (n % 3 == 1) p.line(x, y - 2, x - 3, y - 4, rock);
        if (n % 4 == 1 or n % 7 == 0) {
            p.fillRect(stem - 1, tip, 2, 1, if (n % 3 == 0) 0xffa043 else 0xf04932);
            p.plot(stem - 1, tip + 1, 0x962f40);
        }
    }
}

fn sail(p: Pixels, t: usize) void {
    const y = 53 + @as(i32, @intFromBool(t % 16 > 8));
    const x = 48;
    p.line(x, y - 12, x, y, ink);
    p.fillRect(x - 3, y - 12, 3, 1, 0xf65231);
    p.plot(x - 1, y - 11, 0xf65231);
    for (0..9) |n| {
        p.fillRect(x + 1, y - 11 + i(n), 1 + i(n / 2), 1, paper);
        p.fillRect(x - i(n / 2), y - 10 + i(n), i(n / 2), 1, 0xfd9e5a);
    }
    p.fillRect(x - 6, y, 14, 1, ink);
    p.fillRect(x - 5, y, 10, 1, 0xc34636);
    p.fillRect(x - 5, y + 1, 11, 1, rock);
    p.fillRect(x - 4, y + 2, 8, 1, 0x20365a);
    p.fillRect(x - 8, y + 3, 19, 1, foam);
    p.fillRect(x - 4 + i(t % 4), y + 4, 9, 1, 0x8a7898);
    p.fillRect(x - 1, y + 6, 4, 1, slate);
}

fn gulls(p: Pixels, t: usize) void {
    for ([_]Point{ .{ 56, 31 }, .{ 63, 28 }, .{ 70, 30 }, .{ 96, 22 }, .{ 104, 24 } }, 0..) |pt, k| {
        const drift = (t + k * 2) % 48;
        const x = pt[0] + i(@min(drift, 48 - drift) / 5);
        const y = pt[1] - @as(i32, @intFromBool((t + k * 9) % 24 > 11));
        const flap = [_]i32{ 0, 0, 1, 2, 1, 0, 0, 0 };
        const wing = flap[(t / 2 + k) % 8];
        const tip = if (k == 1 or k == 3) @as(i32, 3) else 2;
        p.plot(x, y, ink);
        for ([_]i32{ -1, 1 }) |sign| {
            p.line(x + sign, y - 1, x + tip * sign, y - 1 + wing, ink);
        }
    }
}

const indices = [_]usize{ 0, 1, 2, 3, 4, 5, 1, 0 };

// Draw at the final resolution so a missing column cannot fuse two letters.
pub fn smallTitle(p: Pixels) void {
    const small = [_][5]u8{
        .{ 7, 2, 2, 2, 2 }, .{ 7, 2, 2, 2, 7 }, .{ 6, 5, 5, 5, 6 },
        .{ 2, 5, 7, 5, 5 }, .{ 4, 4, 4, 4, 7 }, .{ 5, 5, 6, 5, 5 },
    };
    const medium = [_][7]u8{
        .{ 31, 31, 4, 4, 4, 4, 4 },      .{ 31, 4, 4, 4, 4, 4, 31 },      .{ 30, 19, 17, 17, 17, 19, 30 },
        .{ 14, 27, 17, 31, 17, 17, 17 }, .{ 16, 16, 16, 16, 16, 16, 31 }, .{ 17, 18, 20, 24, 20, 18, 17 },
    };
    if (p.width() < 64) return;
    const narrow = p.width() < 96;
    const width: usize = if (narrow) 3 else 5;
    const gap: usize = if (p.width() >= 128) 2 else 1;
    const top = @divTrunc(p.height(), 7);
    for ([_]i32{ 1, 0 }) |dy| {
        for (indices, 0..) |idx, k| {
            const left = @divTrunc(p.width(), 18) + i(k * (width + gap)) + @as(i32, if (k >= 5) 3 else 0);
            const lines: []const u8 = if (narrow) &small[idx] else &medium[idx];
            for (lines, 0..) |line, y| for (0..width) |x| {
                if (line & (@as(u8, 1) << @intCast(width - x - 1)) != 0)
                    p.plot(left + i(x), top + i(y) + dy, if (dy == 0) paper else ink);
            };
        }
    }
}

fn title(p: Pixels) void {
    // Eleven scanlines per letter. Each bit is one half-block sample.
    const letters = [_][11]u8{
        .{ 254, 254, 254, 56, 56, 56, 56, 56, 56, 56, 56 },
        .{ 254, 254, 56, 56, 56, 56, 56, 56, 56, 254, 254 },
        .{ 252, 254, 231, 231, 231, 231, 231, 231, 231, 254, 252 },
        .{ 60, 126, 231, 231, 231, 255, 255, 231, 231, 231, 231 },
        .{ 224, 224, 224, 224, 224, 224, 224, 224, 224, 255, 255 },
        .{ 231, 231, 238, 252, 248, 248, 252, 238, 231, 231, 231 },
    };
    for ([_]Point{ .{ 1, 2 }, .{ 1, 1 }, .{ 0, 0 } }, 0..) |off, pass| {
        for (indices, 0..) |idx, k| {
            const left = 9 + i(k * 9) + @as(i32, if (k >= 5) 5 else 0);
            for (letters[idx], 0..) |line, y| for (0..8) |x| {
                if (line & (@as(u8, 128) >> @intCast(x)) == 0) continue;
                p.plot(left + i(x) + off[0], 10 + i(y) + off[1], switch (pass) {
                    0 => ink,
                    1 => 0xda5141,
                    else => paper,
                });
            };
        }
    }
}

pub fn draw(p: Pixels, frame: usize, lettering: bool) void {
    sky(p);
    sea(p, frame);
    headland(p);
    sail(p, frame);
    gulls(p, frame);
    shore(p, frame);
    if (lettering) title(p);
}

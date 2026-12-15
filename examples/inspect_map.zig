//! Two revisions of a fictional walking map. Both are rendered from scratch
//! here so the example has no network, fixture files or external art assets.
const std = @import("std");
const ui = @import("tidal");
const Canvas = ui.raster.Canvas;
const Point = struct { x: f32, y: f32 };
const ink = 0x12333b;
const paper = 0xfff9df;
const path = 0xd13e18;
pub const width = 1280;
pub const height = 544;

pub fn draw(first: ui.raster.Surface, second: ui.raster.Surface, lettering_inside: bool) void {
    std.debug.assert(first.w == width and first.h == height);
    std.debug.assert(second.w == width and second.h == height);
    relief(first.bytes);
    const a = first.canvas();
    if (lettering_inside) {
        label(a, 78, 375, "Ferry landing");
        label(a, 1042, 46, "East light");
        summit(a, 318, 96, "Pine Hill", "386 m");
        summit(a, 809, 76, "Saddle", "274 m");
        _ = ui.typeface.text(a, 711, 392, "ALDER INLET", .{ .size = 26, .tracking = 8, .color = 0xd2ece9 });
        scale(a, 54, 489);
    }
    @memcpy(second.bytes, first.bytes);
    trail(a, &old);
    trail(second.canvas(), &new);
}

fn summit(c: Canvas, x: f32, y: f32, name: []const u8, altitude: []const u8) void {
    c.line(x - 8, y + 6, x, y - 8, 3, ink, 255);
    c.line(x, y - 8, x + 8, y + 6, 3, ink, 255);
    c.line(x - 8, y + 6, x + 8, y + 6, 3, ink, 255);
    lettering(c, x + 18, y - 16, name, .{ .color = ink, .size = 22, .bold = true });
    lettering(c, x + 18, y + 10, altitude, .{ .color = ink, .size = 18 });
}

fn lettering(c: Canvas, x: f32, y: f32, title: []const u8, font: ui.typeface.Style) void {
    var halo = font;
    halo.color = paper;
    halo.alpha = 155;
    for ([_]Point{ .{ .x = -1.5, .y = 0 }, .{ .x = 1.5, .y = 0 }, .{ .x = 0, .y = -1.5 }, .{ .x = 0, .y = 1.5 } }) |d| {
        _ = ui.typeface.text(c, x + d.x, y + d.y, title, halo);
    }
    _ = ui.typeface.text(c, x, y, title, font);
}

fn label(c: Canvas, x: f32, y: f32, title: []const u8) void {
    const style = ui.typeface.Style{ .color = ink, .size = 24, .bold = true };
    const w = ui.typeface.width(title, style);
    c.rect(.{ .x = x - 10, .y = y - 6, .w = w + 20, .h = 39 }, 4, paper, 245);
    _ = ui.typeface.text(c, x, y, title, style);
}

fn scale(c: Canvas, x: f32, y: f32) void {
    c.line(x, y, x + 156, y, 5, paper, 255);
    c.line(x, y - 10, x, y, 4, paper, 255);
    c.line(x + 156, y - 10, x + 156, y, 4, paper, 255);
    _ = ui.typeface.text(c, x + 171, y - 18, "500 m", .{ .size = 19, .color = paper });
}

const approach = [_][2]f32{
    .{ 135, 345 }, .{ 144, 311 }, .{ 184, 290 }, .{ 192, 266 }, .{ 231, 263 }, .{ 259, 238 }, .{ 271, 236 }, .{ 294, 244 }, .{ 324, 217 }, .{ 365, 213 },
};
const old = [_][2]f32{
    .{ 393, 186 }, .{ 427, 189 }, .{ 463, 156 }, .{ 516, 155 }, .{ 570, 201 }, .{ 590, 205 }, .{ 654, 159 }, .{ 663, 134 }, .{ 707, 120 }, .{ 754, 148 }, .{ 795, 144 },
};
const new = [_][2]f32{
    .{ 400, 247 }, .{ 418, 283 }, .{ 446, 307 }, .{ 496, 320 }, .{ 548, 305 }, .{ 579, 274 }, .{ 613, 253 }, .{ 649, 266 }, .{ 705, 233 }, .{ 754, 231 }, .{ 806, 180 },
};
const finish = [_][2]f32{
    .{ 838, 165 }, .{ 885, 178 }, .{ 921, 156 }, .{ 962, 159 }, .{ 990, 126 }, .{ 1025, 112 }, .{ 1051, 124 }, .{ 1074, 107 }, .{ 1115, 105 },
};

fn trail(c: Canvas, section: *const [old.len][2]f32) void {
    // Rounded joins, a light casing for contrast and a fine center stroke.
    const track = approach ++ section.* ++ finish;
    for ([_]f32{ 14, 8 }, [_]u32{ paper, path }) |thickness, color| {
        for (track[0 .. track.len - 1], track[1..]) |a, b| c.line(a[0], a[1], b[0], b[1], thickness, color, 255);
    }
    for ([_]usize{ 0, track.len - 1 }) |i| {
        const x = track[i][0];
        const y = track[i][1];
        c.circle(x, y, 17, paper, 255);
        c.circle(x, y, 13, ink, 255);
        c.circle(x, y, 6, paper, 255);
    }
}

fn peak(x: f32, y: f32, cx: f32, cy: f32, w: f32, h: f32) f32 {
    const dx = (x - cx) / w;
    const dy = (y - cy) / h;
    return @exp(-(dx * dx + dy * dy));
}

// Center each interval on its contour, including underwater. Map heights
// are small enough for the integer product to be exact in f32, avoiding
// a general floating-point remainder for every pixel.
fn contour(z: f32, interval: f32) f32 {
    const shifted = z + interval / 2;
    const lower = @floor(shifted / interval) * interval;
    return @abs((shifted - lower) - interval / 2);
}

test "contour distance matches centered remainder above and below sea level" {
    for ([_]f32{ 12, 20, 100 }) |interval| {
        for (0..8193) |i| {
            const z = @as(f32, @floatFromInt(i)) / 8 - 512;
            const half = interval / 2;
            try std.testing.expectEqual(@abs(@mod(z + half, interval) - half), contour(z, interval));
        }
    }
}

fn relief(rgb: []u8) void {
    const stride = width * 3;
    if (@import("builtin").single_threaded) return reliefBand(rgb, 0);
    const max_workers = 4;
    const count = std.math.clamp(std.Thread.getCpuCount() catch 1, 1, max_workers);
    var workers: [max_workers - 1]std.Thread = undefined;
    var started: usize = 0;
    defer for (workers[0..started]) |worker| worker.join();
    var start: usize = 0;
    for (1..count) |part| {
        const end = height * part / count;
        workers[started] = std.Thread.spawn(.{ .stack_size = 128 * 1024 }, reliefBand, .{ rgb[start * stride .. end * stride], start }) catch break;
        started += 1;
        start = end;
    }
    // The caller handles the last band, including any failed spawns.
    reliefBand(rgb[start * stride ..], start);
}

fn reliefBand(rgb: []u8, first_row: usize) void {
    // Warp a few ridges into one height field. Contours, depth lines,
    // shoreline and illumination all follow the same field. Recompute
    // one preceding row per band so shading is continuous at the join.
    var above: [width]f32 = @splat(0);
    for (first_row -| 1..first_row + rgb.len / (3 * width)) |row| {
        const y: f32 = @floatFromInt(row);
        var left: f32 = 0;
        for (0..width) |col| {
            const x: f32 = @floatFromInt(col);
            const u = x + 17 * @sin(y * 0.038 + x * 0.011) + 6 * @sin(x * 0.065 - y * 0.08);
            const v = y + 16 * @sin(x * 0.022 - y * 0.015) + 5 * @cos(x * 0.08 + y * 0.064);
            const coast = 354 - x * 0.14 - v + 40 * @sin(u * 0.014) + 39 * @sin(u * 0.006) +
                118 * peak(x, y, 487, 380, 147, 120) + 107 * peak(x, y, 700, 258, 180, 100) -
                30 * peak(x, y, 1227, 204, 102, 142);
            var ground = coast * 0.51;
            if (coast > 0) {
                const hills = 201 * peak(u, v, 325, 90, 168, 140) + 102 * peak(u, v, 810, 80, 111, 153) +
                    137 * peak(u, v, 56, 77, 172, 196) + 89 * peak(u, v, 1040, 28, 172, 183);
                ground += @min(1, coast * 0.012) * hills;
            }
            const islet = 50 - 0.62 * @sqrt((x - 1169) * (x - 1169) + 2.9 * (v - 390) * (v - 390));
            const z = @max(ground, islet);
            if (row < first_row) {
                above[col] = z;
                continue;
            }
            if (row == 0) above[col] = z;
            if (col == 0) left = z;
            const slope = @max(0.30, @abs(z - left) + @abs(z - above[col]));
            const sun = std.math.clamp((2 * z - above[col] - left) * 0.13, -0.23, 0.23);
            left = z;
            above[col] = z;
            var color: u32 = undefined;
            if (z < 0) {
                color = ui.mix(0x3c8992, 0x0f435c, -z / 58);
                const d = contour(z, 12);
                color = ui.mix(color, 0xa5dcd8, 0.24 * std.math.clamp(1.1 - d / slope, 0, 1) * @max(0, 1 + z * 0.011));
            } else {
                color = ui.mix(0xbccfa6, 0x6d9981, z / 175);
                if (z > 175) color = ui.mix(color, 0xefdda9, (z - 175) / 137);
                color = ui.mix(color, if (sun > 0) paper else 0x1b4d45, @abs(sun));
                const d = contour(z, 20);
                const major = contour(z, 100) < 10;
                color = ui.mix(color, 0x204b42, (if (major) @as(f32, 0.57) else 0.32) * std.math.clamp((if (major) @as(f32, 1.45) else 1.0) - d / slope, 0, 1));
            }
            color = ui.mix(color, paper, 2.1 - @abs(z) / slope);
            const i = 3 * ((row - first_row) * width + col);
            rgb[i..][0..3].* = .{ @truncate(color >> 16), @truncate(color >> 8), @truncate(color) };
        }
    }
}

test "terrain lighting at a band boundary matches a continuous pass" {
    const stride = width * 3;
    var whole: [6 * stride]u8 = undefined;
    var split: [6 * stride]u8 = undefined;
    reliefBand(&whole, 0);
    reliefBand(split[0 .. 3 * stride], 0);
    reliefBand(split[3 * stride ..], 3);
    try std.testing.expectEqualSlices(u8, &whole, &split);
}

/// On small displays, typeset labels directly in terminal cells instead of
/// baking sub-cell glyphs into the artwork. Never applied to supplied PNGs.
pub fn legend(c: ui.Canvas, view: ui.image.Viewport) void {
    if (c.w < 48 or c.h < 12 or view.zoom != 1) return;
    const Marker = struct { x: f64, y: f64, text: []const u8, water: bool = false };
    const places = [_]Marker{
        .{ .x = 388, .y = 101, .text = " Pine Hill " },
        .{ .x = 864, .y = 79, .text = " Saddle " },
        .{ .x = 1110, .y = 60, .text = " East light " },
        .{ .x = 154, .y = 389, .text = " Ferry landing " },
        .{ .x = 838, .y = 406, .text = " ALDER INLET ", .water = true },
    };
    for (places, 0..) |place, i| {
        if (c.w < 76 and i == 1) continue;
        const p = view.project(.{ .x = place.x, .y = place.y });
        const col: usize = @intFromFloat(p.x * @as(f64, @floatFromInt(c.w)) / @as(f64, @floatFromInt(view.target.w)));
        const row: usize = @intFromFloat(p.y * @as(f64, @floatFromInt(c.h)) / @as(f64, @floatFromInt(view.target.h)));
        const left = @min(c.w - place.text.len, col -| place.text.len / 2);
        const water = place.water;
        _ = c.text(left, row, place.text, .{ .fg = if (water) 0xd2ece9 else ink, .bg = if (water) 0x10465c else paper, .attrs = .{ .bold = true } });
    }
}

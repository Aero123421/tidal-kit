//! A progress indicator for the review queue. The boat's position is a
//! function of the viewed count. No timer, image assets or terminal probes.
const ui = @import("tidal");
const Pixels = ui.graphics.Pixels;
const ink = 0x151932;
const violet = 0x34365a;
const gold = 0xffd092;
const paper = 0xfff1cb;

fn fraction(i: i32, n: i32) f32 {
    return @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
}

fn sky(p: Pixels, horizon: i32, sun: i32, radius: i32) void {
    const w = p.width();
    const colors = [_]ui.Color{ 0x343c69, 0x786795, 0xcb7f91, 0xff9d78, 0xffce86 };
    var y: i32 = 0;
    while (y < horizon) : (y += 1)
        p.fillRect(0, y, w, 1, ui.graphics.ramp(&colors, fraction(y, horizon - 1)));
    p.fillRect(0, @divTrunc(horizon, 2), @divTrunc(w, 6), 1, 0xef987e);
    p.fillRect(@divTrunc(w, 7), horizon - radius - 2, @divTrunc(w, 5), 1, 0xffb085);
    p.fillRect(sun - 1, horizon - 2 * radius - 1, radius * 2, 1, 0xffa883);
    p.fillRect(w - @divTrunc(w, 5), horizon - radius - 2, @divTrunc(w, 5), 1, 0xffb079);
    // The extra half-pixel gives a five-pixel sun a rounded top.
    var dy = -radius;
    while (dy <= radius) : (dy += 1) {
        var dx = -radius;
        while (dx <= radius) : (dx += 1) {
            if (dx * dx + dy * dy <= radius * radius + radius - 1)
                p.plot(sun + dx, horizon - radius + dy - 1, 0xffedaa);
        }
    }
    p.fillRect(sun - radius - 2, horizon - 2, 3, 1, 0xffcc83);
    // First stars and the last rays catching two long clouds.
    p.plot(@divTrunc(w, 4), 1, paper);
    p.plot(@divTrunc(w, 2), 2, 0xffc4a6);
    if (radius > 2) {
        p.plot(w - 8, 1, gold);
        p.fillRect(@divTrunc(w, 3), 4, 6, 1, 0xd98d9b);
        p.fillRect(sun + radius, horizon - 3, radius + 1, 1, 0xffbc80);
    }
}

fn sea(p: Pixels, horizon: i32, sun: i32, radius: i32) void {
    const colors = [_]ui.Color{ 0xdb8991, 0x786999, 0x4b5e8e, 0x303e66, 0x202642 };
    const water = p.height() - horizon;
    var i: i32 = 0;
    while (i < water) : (i += 1) {
        const y = horizon + i;
        const tint = ui.graphics.ramp(&colors, fraction(i, water - 1));
        p.fillRect(0, y, p.width(), 1, tint);
        p.fillRect(@mod(i * 7, p.width()), y, radius, 1, ui.mix(tint, 0xb8cdff, 0.24));
        if (radius > 2) {
            p.fillRect(@mod(i * 13 + 22, p.width()), y, 3, 1, ui.mix(tint, 0x86d6ea, 0.16));
            p.fillRect(@mod(i * 11 + 42, p.width()), y, 1, 1, ui.mix(tint, gold, 0.39));
        }
        const r = @max(1, radius - @divTrunc(i, 3));
        const x = sun + @mod(i * 5 + 1, 3) - 1;
        p.fillRect(x - r - 1, y, r * 2 + 2, 1, ui.mix(0xff9771, tint, fraction(i, water)));
        p.fillRect(x - r, y, 2 * r - @mod(i, 2), 1, ui.mix(0xffefa7, tint, fraction(i, water)));
    }
}

// Heights sampled from west to east. The headlands frame the open water.
fn coast(p: Pixels, y: i32) void {
    const w = p.width();
    const skyline = [_]i32{ 5, 4, 3, 3, 4, 3, 2, 2, 1, 1, 0, 0, 0, 0, 1, 2, 2, 3, 2, 4 };
    for (0..@intCast(w)) |i| {
        const x: i32 = @intCast(i);
        const h = skyline[@intCast(@divTrunc(20 * x, w))];
        if (h > 0) p.fillRect(x, y - h, 1, h, 0x975575);
        const front = @max(0, 3 - @divTrunc(8 * x, w));
        if (front > 0) p.fillRect(x, y - front, 1, front, 0x69476b);
        const cliff = @max(0, 4 - @divTrunc(x + 1, 2));
        if (cliff > 0) p.fillRect(x, y - cliff, 1, cliff, violet);
        const east = @max(0, 5 - @divTrunc(w - x, 2));
        if (east > 0) p.fillRect(x, y + 1 - east, 1, east + 1, violet);
        const ledge = @max(0, 4 - @divTrunc(w - x - 1, 2));
        if (ledge > 0) p.fillRect(x, y + 1 - ledge, 1, ledge + 2, ink);
    }
    p.plot(2, y - 1, gold);
    p.plot(4, y - 1, 0xff9870);
    // Light at the end of the pier.
    const tower = w - 5;
    p.fillRect(tower, y - 5, 1, 5, paper);
    p.plot(tower, y - 3, 0xf3584a);
    p.fillRect(tower - 1, y - 6, 3, 2, ink);
    p.plot(tower, y - 7, ink);
    p.plot(tower, y - 5, 0xffd670);
}

fn boat(p: Pixels, x: i32, y: i32) void {
    p.fillRect(x, y - 6, 1, 6, ink);
    p.fillRect(x - 1, y - 6, 2, 1, 0xef5346);
    var i: i32 = 1;
    while (i <= 4) : (i += 1) {
        const k = @divTrunc(i + 1, 2);
        p.fillRect(x - k, y - 5 + i, k, 1, 0xffb275);
        p.fillRect(x + 1, y - 5 + i, k, 1, paper);
    }
    p.fillRect(x - 3, y, 7, 1, ink);
    p.fillRect(x - 2, y + 1, 4, 1, violet);
    p.fillRect(x - 5, y + 1, 3, 1, 0x98c6db);
}

/// Intended for 27–68 columns and 6–11 rows. A larger view is used
/// when the comparison is empty and the boat is already in port.
pub fn draw(c: ui.Canvas, viewed: usize, total: usize) void {
    if (c.w < 27 or c.h < 6) return;
    const p = Pixels.half(c);
    const horizon = @divTrunc(p.height() * 3, 5);
    const sun = @divTrunc(3 * p.width(), 5);
    const radius = @divTrunc(p.height(), 6);
    sky(p, horizon, sun, radius);
    sea(p, horizon, sun, radius);
    coast(p, horizon);
    const progress = if (total == 0) (c.w - 16) / 5 else (c.w - 16) * viewed / total;
    boat(p, @intCast(7 + progress), p.height() - 3);
}

//! The sample is generated locally from latitude. These are geometric
//! estimates on a level horizon in local solar time, never weather data.
const std = @import("std");
const ui = @import("tidal");
const Text = []const u8;
const Site = struct { name: Text, latitude: f64 };

pub const sites = [_]Site{
    .{ .name = "Longyearbyen", .latitude = 78.22 },
    .{ .name = "Tromsø", .latitude = 69.65 },
    .{ .name = "Reykjavík", .latitude = 64.15 },
    .{ .name = "Stockholm", .latitude = 59.33 },
    .{ .name = "London", .latitude = 51.51 },
    .{ .name = "Montréal", .latitude = 45.50 },
    .{ .name = "東京", .latitude = 35.68 },
    .{ .name = "Mumbai", .latitude = 19.08 },
    .{ .name = "Quito", .latitude = -0.18 },
    .{ .name = "Lima", .latitude = -12.05 },
    .{ .name = "São Paulo", .latitude = -23.55 },
    .{ .name = "Cape Town", .latitude = -33.92 },
    .{ .name = "Hobart", .latitude = -42.88 },
    .{ .name = "Ushuaia", .latitude = -54.80 },
    .{ .name = "McMurdo", .latitude = -77.85 },
};
pub const months = [_]Text{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
const days = [_]f64{ 15, 46, 74, 105, 135, 166, 196, 227, 258, 288, 319, 349 };
const rad = std.math.pi / 180.0;
const tau = std.math.tau;

pub const Day = struct {
    offset: f64,
    amplitude: f64,

    pub fn at(latitude: f64, month: usize) Day {
        const phi = latitude * rad;
        const declination = 23.44 * rad * @sin(tau * (days[month] - 80.0) / 365.0);
        return .{ .offset = @sin(phi) * @sin(declination), .amplitude = @cos(phi) * @cos(declination) };
    }

    /// Solar altitude, projected onto the vertical axis of a unit sphere.
    pub fn elevation(self: Day, phase: f64) f64 {
        return self.offset - self.amplitude * @cos(phase * tau);
    }

    pub fn hours(self: Day) f64 {
        const crossing = std.math.clamp(-self.offset / self.amplitude, -1, 1);
        return std.math.acos(crossing) * 48.0 / tau;
    }
};

pub fn generate(a: std.mem.Allocator, delimiter: u8) ![]u8 {
    var result = std.ArrayList(u8).init(a);
    errdefer result.deinit();
    const writer = result.writer();
    try writer.writeAll("Location");
    for (months) |month| try writer.print("{c}{s}", .{ delimiter, month });
    try writer.writeByte('\n');
    for (sites) |place| {
        try writer.writeAll(place.name);
        for (0..12) |j| {
            const daylight = Day.at(place.latitude, j).hours();
            try writer.print("{c}{d:.1}", .{ delimiter, daylight });
        }
        try writer.writeByte('\n');
    }
    return result.toOwnedSlice();
}

/// A time axis in native text sits below this raster. Color encodes sun
/// elevation. The line crosses the center rule at sunrise and sunset.
pub const Sky = struct {
    const Key = struct {
        w: usize,
        h: usize,
        day: Day,
    };
    pixels: std.ArrayList(u8),
    last: ?Key = null,

    pub fn init(a: std.mem.Allocator) Sky {
        return .{ .pixels = std.ArrayList(u8).init(a) };
    }

    pub fn deinit(self: *Sky) void {
        self.pixels.deinit();
    }

    pub fn draw(self: *Sky, day: Day, c: ui.Canvas, frame: ui.app.Frame) !void {
        const size = frame.measureImage(c) orelse return;
        if (size.kind == .cells) return cells(c, day, frame.mode);
        const key = Key{
            .w = @min(size.raster_w, 1536),
            .h = @min(size.raster_h, 160),
            .day = day,
        };
        try self.pixels.resize(3 * key.w * key.h);
        const surface = try ui.raster.Surface.init(key.w, key.h, self.pixels.items);
        if (self.last == null or !std.meta.eql(self.last.?, key)) {
            paint(surface, day);
            self.last = key;
        }
        frame.image(c, surface.image(), .{ .fit = .stretch });
    }
};

fn f(n: usize) f32 {
    return @floatFromInt(n);
}

// Keep the horizon and curve legible on a grid with only five rows.
// The glyphs carry the shape even if the terminal discards both colors.
fn cells(c: ui.Canvas, day: Day, mode: ui.renderer.Mode) void {
    const plot = ui.graphics.Pixels.braille(c);
    for (0..c.w) |x| {
        const phase = (@as(f64, @floatFromInt(x)) + 0.5) / @as(f64, @floatFromInt(c.w));
        const sine: f32 = @floatCast(day.elevation(phase));
        const sky = ui.color.ramp(&.{ 0x171933, 0x433568, 0x9d5d67, 0x336080, 0x1e476e }, 0.5 + 0.9 * sine);
        for (0..c.h) |y| {
            const position = (f(y) + 0.5) / f(c.h);
            const tone = ui.mix(sky, 0x101325, @max(0, (position - 0.45) * 1.5));
            c.put(x, y, if (y == c.h / 2) '┄' else ' ', .{ .bg = tone, .fg = 0xd5b589 });
        }
    }
    var prev: i32 = 0;
    const n: usize = @intCast(plot.width());
    for (0..n) |x| {
        const phase = (@as(f64, @floatFromInt(x)) + 0.5) / @as(f64, @floatFromInt(n));
        const scale: f64 = @floatFromInt(plot.height() - 1);
        const y: i32 = @intFromFloat(@round((0.5 - 0.395 * day.elevation(phase)) * scale));
        const px: i32 = @intCast(x);
        const ink = ui.color.ink(c.get(x / 2, @intCast(@divTrunc(y, 4))).style.bg, 0x050712, 0xfff4cd, mode);
        plot.line(@max(0, px - 1), if (x == 0) y else prev, px, y, ink);
        prev = y;
    }
    if (day.elevation(0.5) > 0) {
        const y: usize = @intFromFloat((0.5 - 0.395 * day.elevation(0.5)) * @as(f64, @floatFromInt(c.h)));
        c.put(c.w / 2, y, '●', .{ .fg = 0xffde82, .bg = c.get(c.w / 2, y).style.bg });
    }
}

fn paint(surface: ui.raster.Surface, day: Day) void {
    // Nonlinear stop spacing keeps astronomical twilight visible, even
    // when a summer night lasts only a few hours.
    const zenith = [_]u32{ 0x10132b, 0x201e46, 0x544679, 0x997096, 0x808fc7, 0x5485b9, 0x306ba4 };
    const ground = [_]u32{ 0x201d3e, 0x463c74, 0xe47e88, 0xffc477, 0xfed596, 0xaee6eb, 0x8acfea };
    const c = surface.canvas();
    const w = f(surface.w);
    const h = f(surface.h);
    const mid = h * 0.5;
    var last: f32 = 0;
    for (0..surface.w) |i| {
        const phase = (@as(f64, @floatFromInt(i)) + 0.5) / @as(f64, @floatFromInt(surface.w));
        const sine: f32 = @floatCast(day.elevation(phase));
        const t = std.math.clamp(0.5 + (sine / (0.36 + @abs(sine))) * 0.72, 0, 1);
        const top = ui.color.ramp(&zenith, t);
        const band = ui.color.ramp(&ground, t);
        for (0..surface.h) |j| {
            const y = (f(j) + 0.5) / h;
            var color = ui.mix(top, band, @min(1.0, 1.8 * y) * @min(1.0, 1.8 * y));
            if (y > 0.5) {
                const depth = 2 * y - 1;
                color = ui.mix(band, 0x14182e, 0.55 + 0.41 * @sqrt(depth));
            }
            const off = 3 * (j * surface.w + i);
            surface.bytes[off..][0..3].* = .{ @truncate(color >> 16), @truncate(color >> 8), @truncate(color) };
        }
    }
    const unit = @max(0.8, h / 54);
    for (1..8) |i| {
        const x = w * f(i) / 8;
        c.line(x, 0, x, h, unit * 0.65, 0xffffff, if (i % 2 == 0) 72 else 25);
    }
    c.line(0, mid, w, mid, unit, 0xffd79b, 205);
    for (0..surface.w + 1) |i| {
        const phase = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(surface.w));
        const sine: f32 = @floatCast(day.elevation(phase));
        const x = f(i);
        const y = mid - sine * (0.395 * h);
        if (i != 0) {
            c.line(x - 1, last, x, y, unit * 2.7, 0x26203f, 46);
            c.line(x - 1, last, x, y, unit * 1.28, if (sine < 0) 0xcabfeb else 0xffffdb, 231);
        }
        last = y;
    }
    if (day.hours() > 0 and day.hours() < 24) {
        const dx = w * @as(f32, @floatCast(day.hours())) / 48;
        for ([_]f32{ w / 2 - dx, w / 2 + dx }) |x| {
            c.glow(x, mid, unit * 14, 0xffc591, 140);
            c.circle(x, mid, unit * 2.1, 0xfff3be, 255);
        }
    }
    const peak = day.elevation(0.5);
    const center = mid - @as(f32, @floatCast(peak)) * (0.395 * h);
    if (peak > 0) {
        c.glow(w * 0.5, center, 0.38 * h, 0xffd075, 172);
        c.circle(w * 0.5, center, 0.071 * h, 0xffffe5, 255);
    }
}

test "sample day length uses the same two crossings as the sky" {
    const t = std.testing;
    const a = t.allocator;
    const raw = try generate(a, ',');
    defer a.free(raw);
    var d = try ui.records.Delimited.init(a, raw, .{ .ragged = .reject });
    defer d.deinit();
    try t.expect(d.row_count == sites.len + 1 and d.column_count == 13);
    for (sites, 0..) |site, row| {
        for (0..12) |m| {
            const day = Day.at(site.latitude, m);
            const n = day.hours();
            try t.expectApproxEqAbs(n, try std.fmt.parseFloat(f64, d.cell(row + 1, m + 1).?.raw()), 0.051);
            if (n > 0 and n < 24) {
                try t.expectApproxEqAbs(@as(f64, 0), day.elevation(0.5 - n / 48), 1e-9);
                try t.expectApproxEqAbs(@as(f64, 0), day.elevation(0.5 + n / 48), 1e-9);
            }
        }
    }
    for (0..12) |m| try t.expectApproxEqAbs(@as(f64, 12), Day.at(0, m).hours(), 1e-9);
    try t.expectEqual(24, Day.at(78, 5).hours());
    try t.expectEqual(0, Day.at(-78, 5).hours());
}

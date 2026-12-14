//! Allocation-free, immediate-mode graphics. All drawing is clipped to a local
//! Canvas. A subpixel surface is just another view of the same terminal cells.
const std = @import("std");
const core = @import("core.zig");
const Canvas = core.Canvas;
const Color = core.Color;
const Rect = core.Rect;

pub const Curve = enum { linear, smooth, sine, cubic_out, back_out };
pub const Point = struct { x: i32, y: i32 };
pub const Axis = enum { horizontal, vertical, diagonal, radial };

fn unit(t: f32) f32 {
    return if (!(t > 0)) 0 else @min(t, 1);
}

/// Normalized progress, clamped on input. Only back_out overshoots.
pub fn ease(curve: Curve, t: f32) f32 {
    const x = unit(t);
    const d = 1 - x;
    return switch (curve) {
        .linear => x,
        .smooth => x * x * (3 - 2 * x),
        .sine => 0.5 - 0.5 * @cos(std.math.pi * x),
        .cubic_out => 1 - d * d * d,
        .back_out => 1 + d * d * (1.70158 - 2.70158 * d),
    };
}

/// Smooth 0 → 1 → 0 over each cycle. For a 2s breath pass elapsed_seconds / 2.
pub fn pulse(cycles: f32) f32 {
    if (!std.math.isFinite(cycles)) return 0;
    return 0.5 - 0.5 * @cos(std.math.tau * @mod(cycles, 1));
}

/// Interpolate evenly spaced RGB stops. An empty ramp returns black.
pub fn ramp(colors: []const Color, t: f32) Color {
    if (colors.len == 0) return 0;
    if (colors.len == 1 or !(t > 0)) return colors[0];
    const last = colors.len - 1;
    if (t >= 1) return colors[last];
    const at = t * asFloat(last);
    const i = @min(@as(usize, @intFromFloat(at)), last - 1);
    return core.mix(colors[i], colors[i + 1], unit(at - asFloat(i)));
}

fn asFloat(value: usize) f32 {
    return @floatFromInt(value);
}

/// Paint cell backgrounds, replacing any previous text. The gradient is
/// evaluated across the original rectangle even when its far side is clipped.
/// A radial gradient goes from the center to the nearest edge on each axis.
pub fn gradient(canvas: Canvas, rect: Rect, from: Color, to: Color, axis: Axis) void {
    const area = canvas.bounds().intersect(rect);
    if (area.w == 0 or area.h == 0) return;
    const dx = if (rect.w > 1) 1 / asFloat(rect.w - 1) else 0;
    const dy = if (rect.h > 1) 1 / asFloat(rect.h - 1) else 0;
    for (area.y..area.y + area.h) |y| {
        const v = asFloat(y - rect.y) * dy;
        if (axis == .vertical) {
            canvas.fill(.{ .x = area.x, .y = y, .w = area.w, .h = 1 }, ' ', .{ .bg = core.mix(from, to, unit(v)) });
            continue;
        }
        for (area.x..area.x + area.w) |x| {
            const u = asFloat(x - rect.x) * dx;
            const t = switch (axis) {
                .horizontal => u,
                .vertical => unreachable,
                .diagonal => if (dx == 0 or dy == 0) u + v else (u + v) * 0.5,
                .radial => blk: {
                    const a = if (dx == 0) 0 else 2 * u - 1;
                    const b = if (dy == 0) 0 else 2 * v - 1;
                    break :blk @sqrt(a * a + b * b);
                },
            };
            canvas.put(x, y, ' ', .{ .bg = core.mix(from, to, unit(t)) });
        }
    }
}

/// A Braille cell has 2×4 dots sharing one foreground (the most recent color).
/// A half-block cell has 1×2 independently colored pixels. Plotting over text
/// replaces the glyph, retaining its background as the unpainted area.
pub const Pixels = struct {
    canvas: Canvas,
    mode: enum { braille, half },
    /// In Braille mode, preserve attributes and add these on each hit.
    /// The default (null) clears emphasis as usual.
    braille_add: ?core.Attrs = null,

    const Self = @This();
    const dots = [4][2]u8{ .{ 1, 8 }, .{ 2, 16 }, .{ 4, 32 }, .{ 64, 128 } };

    pub fn braille(canvas: Canvas) Self {
        return .{ .canvas = canvas, .mode = .braille };
    }

    pub fn half(canvas: Canvas) Self {
        return .{ .canvas = canvas, .mode = .half };
    }

    pub fn width(self: Self) i32 {
        const scale: usize = if (self.mode == .braille) 2 else 1;
        return @intCast(@min(self.canvas.w *| scale, std.math.maxInt(i32)));
    }

    pub fn height(self: Self) i32 {
        const scale: usize = if (self.mode == .braille) 4 else 2;
        return @intCast(@min(self.canvas.h *| scale, std.math.maxInt(i32)));
    }

    pub fn plot(self: Self, x: i32, y: i32, color: Color) void {
        if (x < 0 or y < 0 or x >= self.width() or y >= self.height()) return;
        self.paint(@intCast(x), @intCast(y), color);
    }

    fn paint(self: Self, x: usize, y: usize, color: Color) void {
        const c = self.canvas;
        if (self.mode == .braille) {
            self.addDots(x / 2, y / 4, dots[y & 3][x & 1], color);
        } else {
            const cell = c.get(x, y / 2);
            const s = cell.style;
            const top = if (cell.cp == '▀' or cell.cp == '█') s.fg else s.bg;
            const bottom = if (cell.cp == '▄' or cell.cp == '█') s.fg else s.bg;
            c.put(x, y / 2, '▀', .{
                .fg = if (y & 1 == 0) color else top,
                .bg = if (y & 1 == 0) bottom else color,
            });
        }
    }

    fn addDots(self: Self, x: usize, y: usize, mask: u8, color: Color) void {
        const cell = self.canvas.get(x, y);
        const bits: u8 = if ((cell.cp & 0x1fff00) == 0x2800) @truncate(cell.cp) else 0;
        var style = core.Style{ .fg = color, .bg = cell.style.bg };
        if (self.braille_add) |add| {
            style.attrs = @bitCast(@as(u8, @bitCast(cell.style.attrs)) | @as(u8, @bitCast(add)));
            style.attrs._pad = 0; // Never copy internal image markers.
        }
        // Keep the code point range visible to Canvas.put. Every dot
        // pattern is one printable column, even on the shared width path.
        const cp = 0x2800 | @as(u21, bits | mask);
        @call(.always_inline, Canvas.put, .{ self.canvas, x, y, cp, style });
    }

    pub fn line(self: Self, x0: i32, y0: i32, x1: i32, y1: i32, color: Color) void {
        self.segment(x0, y0, x1, y1, color);
    }

    // Clip the major axis before stepping, and skip directly to the matching
    // Bresenham error term. Even i32.min → i32.max costs at most one viewport.
    fn segment(self: Self, x0: i64, y0: i64, x1: i64, y1: i64, color: Color) void {
        const steep = @abs(y1 - y0) > @abs(x1 - x0);
        const flip = if (steep) y0 > y1 else x0 > x1;
        const start_u = if (steep) @min(y0, y1) else @min(x0, x1);
        const end_u = if (steep) @max(y0, y1) else @max(x0, x1);
        const a = if (steep) x0 else y0;
        const b = if (steep) x1 else y1;
        const v0 = if (flip) b else a;
        const v1 = if (flip) a else b;
        const major = if (steep) self.height() else self.width();
        const minor = if (steep) self.width() else self.height();
        const first = @max(0, start_u);
        const end = @min(end_u + 1, @as(i64, major));
        if (first >= end or @max(v0, v1) < 0 or @min(v0, v1) >= minor) return;
        const du: u64 = @intCast(@max(1, end_u - start_u));
        const dv = @abs(v1 - v0);
        const direction: i64 = if (v1 < v0) -1 else 1;
        const initial = @as(u64, @intCast(first - start_u)) * dv + du / 2;
        var v = v0 + direction * @as(i64, @intCast(initial / du));
        var err = initial % du;
        var u: i64 = first;
        while (u < end) : (u += 1) {
            if (v >= 0 and v < minor) {
                if (steep) self.paint(@intCast(v), @intCast(u), color) else self.paint(@intCast(u), @intCast(v), color);
            }
            err += dv;
            if (err >= du) {
                err -= du;
                v += direction;
            }
        }
    }

    const Cubic = struct {
        a: f64,
        b: f64,
        c: f64,
        d: f64,
        fn init(p: i64, q: i64, r: i64, s: i64) Cubic {
            return .{
                .a = @floatFromInt(s - p + 3 * (q - r)),
                .b = @floatFromInt(3 * (p - 2 * q + r)),
                .c = @floatFromInt(3 * (q - p)),
                .d = @floatFromInt(p),
            };
        }
        fn sample(self: Cubic, t: f64) i64 {
            return @intFromFloat(@round(((self.a * t + self.b) * t + self.c) * t + self.d));
        }
        fn acceleration(self: Cubic) f64 {
            return @max(@abs(2 * self.b), @abs(6 * self.a + 2 * self.b));
        }
    };

    /// Piecewise-linear cubic Bézier. Choose the segment count from a bound
    /// on the second derivative, targeting 0.5 pixel error before rounding.
    /// Extreme control-point distances cap at 1024 segments.
    pub fn bezier(self: Self, start: Point, ctrl1: Point, ctrl2: Point, finish: Point, color: Color) void {
        if (@min(start.x, ctrl1.x, ctrl2.x, finish.x) >= self.width() or
            @min(start.y, ctrl1.y, ctrl2.y, finish.y) >= self.height() or
            @max(start.x, ctrl1.x, ctrl2.x, finish.x) < 0 or
            @max(start.y, ctrl1.y, ctrl2.y, finish.y) < 0) return;
        const x = Cubic.init(start.x, ctrl1.x, ctrl2.x, finish.x);
        const y = Cubic.init(start.y, ctrl1.y, ctrl2.y, finish.y);
        const limit = @ceil(@sqrt(@max(x.acceleration(), y.acceleration()) * 0.25));
        const steps: usize = @intFromFloat(@max(1, @min(1024, limit)));
        const dt = 1 / @as(f64, @floatFromInt(steps));
        var px: i64 = start.x;
        var py: i64 = start.y;
        for (1..steps + 1) |step| {
            const t = dt * @as(f64, @floatFromInt(step));
            const qx = x.sample(t);
            const qy = y.sample(t);
            self.segment(px, py, qx, qy, color);
            px = qx;
            py = qy;
        }
    }

    pub fn rect(self: Self, x: i32, y: i32, w: i32, h: i32, color: Color) void {
        if (w <= 0 or h <= 0) return;
        const right = @as(i64, x) + w - 1;
        const bottom = @as(i64, y) + h - 1;
        self.segment(x, y, right, y, color);
        self.segment(x, y, x, bottom, color);
        self.segment(x, bottom, right, bottom, color);
        self.segment(right, y, right, bottom, color);
    }

    pub fn fillRect(self: Self, x: i32, y: i32, w: i32, h: i32, color: Color) void {
        if (w <= 0 or h <= 0) return;
        const left: usize = @intCast(@max(0, x));
        const top: usize = @intCast(@max(0, y));
        const right: usize = @intCast(@max(0, @min(@as(i64, x) + w, self.width())));
        const bottom: usize = @intCast(@max(0, @min(@as(i64, y) + h, self.height())));
        if (left >= right or top >= bottom) return;

        // Visit each cell once, including partially covered boundaries.
        if (self.mode == .half) {
            if (top % 2 != 0) {
                for (left..right) |col| self.paint(col, top, color);
            }
            if (bottom % 2 != 0) {
                for (left..right) |col| self.paint(col, bottom - 1, color);
            }
            const first = (top + 1) / 2;
            if (first < bottom / 2) self.canvas.fill(.{ .x = left, .y = first, .w = right - left, .h = bottom / 2 - first }, '▀', .{ .fg = color, .bg = color });
            return;
        }
        const row_masks = [5]u8{ 0, 0x09, 0x1b, 0x3f, 0xff };
        for (top / 4..(bottom + 3) / 4) |cy| {
            const rows = row_masks[@min(4, bottom - cy * 4)] ^ row_masks[top -| cy * 4];
            for (left / 2..(right + 1) / 2) |cx| {
                var mask = rows;
                if (cx * 2 < left) mask &= 0xb8;
                if (cx * 2 + 1 >= right) mask &= 0x47;
                self.addDots(cx, cy, mask, color);
            }
        }
    }

    pub fn circle(self: Self, cx: i32, cy: i32, radius: i32, color: Color) void {
        if (radius < 0) return;
        self.arc(cx, cy, radius, false, color);
        self.arc(cy, cx, radius, true, color);
    }

    // Scan each visible axis independently to keep the outline connected.
    fn arc(self: Self, cx: i64, cy: i64, r: i64, transpose: bool, color: Color) void {
        const w = if (transpose) self.height() else self.width();
        const h = if (transpose) self.width() else self.height();
        var x: i64 = @max(0, cx - r);
        const end = @min(cx + r + 1, w);
        while (x < end) : (x += 1) {
            const dy = extent(r, x - cx, true);
            inline for (.{ cy - dy, cy + dy }) |y| {
                if (y >= 0 and y < h) {
                    if (transpose) self.paint(@intCast(y), @intCast(x), color) else self.paint(@intCast(x), @intCast(y), color);
                }
            }
        }
    }

    fn extent(r: i64, d: i64, rounded: bool) i64 {
        const squared = r * r - d * d;
        const root = @sqrt(@as(f64, @floatFromInt(squared)));
        return @intFromFloat(if (rounded) @round(root) else root);
    }

    pub fn disc(self: Self, cx: i32, cy: i32, radius: i32, color: Color) void {
        if (radius < 0) return;
        const r: i64 = radius;
        var y: i64 = @max(0, cy - r);
        const end = @min(cy + r + 1, self.height());
        while (y < end) : (y += 1) {
            const dx = extent(r, y - cy, false);
            var x: i64 = @max(0, cx - dx);
            const right = @min(cx + dx + 1, self.width());
            while (x < right) : (x += 1) self.paint(@intCast(x), @intCast(y), color);
        }
    }
};

const eq = std.testing.expectEqual;

test "curves and color ramps have stable endpoints" {
    inline for (std.meta.tags(Curve)) |curve| {
        try std.testing.expectApproxEqAbs(@as(f32, 0), ease(curve, -1), 0.00001);
        try std.testing.expectApproxEqAbs(@as(f32, 1), ease(curve, 1.1), 0.00001);
    }
    try eq(@as(f32, 0), pulse(1));
    try eq(@as(f32, 1), pulse(-0.5));
    try eq(@as(f32, 0), pulse(std.math.inf(f32)));
    try eq(@as(Color, 0), ramp(&.{}, 0.5));
    try eq(@as(Color, 1), ramp(&.{1}, 0.5));
    try eq(@as(Color, 0x123456), ramp(&.{ 0xffffff, 0x123456, 0 }, 0.5));
    try eq(@as(Color, 1), ramp(&.{ 1, 2 }, std.math.nan(f32)));
    try eq(@as(Color, 2), ramp(&.{ 1, 2 }, 3));
}

test "gradients clip against views without rescaling" {
    var grid = try core.Grid.init(std.testing.allocator, 5, 3);
    defer grid.deinit();
    const c = grid.canvas();
    c.clear(.{ .bg = 3 });
    const sub = c.view(.{ .x = 1, .y = 0, .w = 3, .h = 3 });
    gradient(sub, .{ .w = 5, .h = 3 }, 0, 0xffffff, .horizontal);
    try eq(core.mix(0, 0xffffff, 0.5), c.get(3, 2).style.bg);
    try eq(@as(Color, 3), c.get(4, 2).style.bg);
    gradient(sub, sub.bounds(), 0, 1, .radial);
    try eq(@as(Color, 0), c.get(2, 1).style.bg);
    try eq(@as(Color, 1), c.get(1, 1).style.bg);
    gradient(sub, sub.bounds(), 0, 2, .vertical);
    try eq(@as(Color, 2), c.get(1, 2).style.bg);
    gradient(sub, .{ .w = 1, .h = 3 }, 1, 2, .diagonal);
    try eq(@as(Color, 1), c.get(1, 0).style.bg);
    try eq(@as(Color, 2), c.get(1, 2).style.bg);
}

test "Braille attribute composition is opt-in and never propagates image markers" {
    var grid = try core.Grid.init(std.testing.allocator, 2, 1);
    defer grid.deinit();
    const c = grid.canvas();
    c.clear(.{ .attrs = .{ .reverse = true, ._pad = 1 } });
    var px = Pixels.braille(c);
    px.plot(0, 0, 1);
    px.braille_add = .{ .bold = true };
    px.plot(2, 0, 1);
    try eq(core.Attrs{}, c.get(0, 0).style.attrs);
    try eq(core.Attrs{ .reverse = true, .bold = true }, c.get(1, 0).style.attrs);
}

test "Braille merges eight dots with background intact and half-blocks preserve both colors" {
    var grid = try core.Grid.init(std.testing.allocator, 1, 1);
    defer grid.deinit();
    const c = grid.canvas();
    c.clear(.{ .bg = 0xffcc88 });
    const b = Pixels.braille(c);
    try eq(@as(i32, 2), b.width());
    try eq(@as(i32, 4), b.height());
    b.plot(1, 3, 44);
    try eq(@as(u21, 0x2880), c.get(0, 0).cp);
    b.fillRect(-10, -10, 13, 15, 33);
    try eq(@as(u21, 0x28ff), c.get(0, 0).cp);
    try eq(@as(Color, 33), c.get(0, 0).style.fg);
    try eq(@as(Color, 0xffcc88), c.get(0, 0).style.bg);
    const h = Pixels.half(c);
    h.plot(0, 1, 0x0fee00);
    try eq(@as(Color, 0xffcc88), c.get(0, 0).style.fg);
    h.plot(0, 0, 12);
    try eq(@as(u21, '▀'), c.get(0, 0).cp);
    try eq(@as(Color, 12), c.get(0, 0).style.fg);
    try eq(@as(Color, 0x0fee00), c.get(0, 0).style.bg);
}

test "lines in both directions, clipping, steep and negative slopes" {
    var grid = try core.Grid.init(std.testing.allocator, 4, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const p = Pixels.half(c);
    const min = std.math.minInt(i32);
    const max = std.math.maxInt(i32);
    c.clear(.{});
    p.line(max, max, min, min, 99);
    try eq(@as(Color, 99), c.get(0, 0).style.fg);
    try eq(@as(Color, 99), c.get(3, 1).style.bg);
    p.line(6, -3, -2, 5, 23);
    try eq(@as(Color, 23), c.get(3, 0).style.fg);
    try eq(@as(Color, 23), c.get(0, 1).style.bg);
    p.line(1, 4, 0, 0, 77);
    try eq(@as(Color, 77), c.get(0, 0).style.bg);
    try eq(@as(Color, 77), c.get(1, 1).style.fg);
    p.line(3, 0, 3, 0, 34);
    try eq(@as(Color, 34), c.get(3, 0).style.fg);
    p.line(max, min, max, max, 0);
    p.line(min, max, max, max, 0);
    try eq(@as(Color, 34), c.get(3, 0).style.fg);
}

test "clipped disc and outline stay in bounds even with extreme radii" {
    var grid = try core.Grid.init(std.testing.allocator, 5, 3);
    defer grid.deinit();
    const c = grid.canvas();
    const p = Pixels.half(c);
    c.clear(.{});
    p.disc(2, 2, 2, 7);
    try eq(@as(Color, 7), c.get(2, 1).style.fg);
    try eq(@as(Color, 7), c.get(2, 0).style.fg);
    try eq(@as(u21, ' '), c.get(0, 0).cp);
    p.circle(2, 2, 2, 10);
    try eq(@as(Color, 7), c.get(2, 1).style.fg);
    try eq(@as(Color, 10), c.get(2, 0).style.fg);
    p.rect(-1, -1, 5, 6, 32);
    try eq(@as(Color, 32), c.get(3, 0).style.fg);
    try eq(@as(Color, 32), c.get(0, 2).style.fg);
    const max = std.math.maxInt(i32);
    const min = std.math.minInt(i32);
    p.circle(0, 0, max, 55);
    p.disc(min, 0, max, 55);
    p.rect(max, max, max, max, 55);
    p.fillRect(max, max, max, max, 55);
    try eq(@as(Color, 32), c.get(0, 2).style.fg);
}

test "cubic curves include endpoints and approach their control points" {
    var grid = try core.Grid.init(std.testing.allocator, 9, 5);
    defer grid.deinit();
    const c = grid.canvas();
    c.clear(.{});
    const p = Pixels.half(c);
    p.bezier(.{ .x = 0, .y = 0 }, .{ .x = 0, .y = 8 }, .{ .x = 8, .y = 8 }, .{ .x = 8, .y = 0 }, 45);
    try eq(@as(Color, 45), c.get(0, 0).style.fg);
    try eq(@as(Color, 45), c.get(4, 3).style.fg);
    try eq(@as(Color, 45), c.get(8, 0).style.fg);
}

test "pixel rectangle clipping matches pointwise rasterization" {
    var actual = try core.Grid.init(std.testing.allocator, 4, 4);
    defer actual.deinit();
    var reference = try core.Grid.init(std.testing.allocator, 4, 4);
    defer reference.deinit();
    for ([_]bool{ false, true }) |half_mode| {
        const a = if (half_mode) Pixels.half(actual.canvas()) else Pixels.braille(actual.canvas());
        const b = if (half_mode) Pixels.half(reference.canvas()) else Pixels.braille(reference.canvas());
        for (0..10) |i| {
            const begin: i32 = @as(i32, @intCast(i)) - 2;
            for (1..13) |size| {
                a.canvas.clear(.{ .bg = 0x123456 });
                b.canvas.clear(.{ .bg = 0x123456 });
                a.fillRect(begin, begin, @intCast(size), @intCast(size), 99);
                for (0..size) |y| {
                    for (0..size) |x| b.plot(begin + @as(i32, @intCast(x)), begin + @as(i32, @intCast(y)), 99);
                }
                for (0..4) |y| {
                    for (0..4) |x| try std.testing.expectEqualDeep(a.canvas.get(x, y), b.canvas.get(x, y));
                }
            }
        }
    }
}

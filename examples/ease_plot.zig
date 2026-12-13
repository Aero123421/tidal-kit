//! One transform for the curve, its two handles and the time cursor.
//! The same geometry works on a Braille grid or a measured RGB surface.
const std = @import("std");
const ui = @import("tidal");
const Curve = @import("ease_curve.zig");
const Plot = @This();
const Point = ui.image.Viewport.Position;
const Mouse = ui.input.Mouse;
const Raster = ui.raster.Canvas;
const Color = u32;

pub const paper: Color = 0xf6f4eb;
pub const ink: Color = 0x232631;
pub const muted: Color = 0x636675;
pub const blue: Color = 0x244ced;
pub const red: Color = 0xc33b19;
const light: Color = 0xd8d7cd;
const guide: Color = 0x919597;

map: ui.image.PaneMap,
left: f64,
zero: f64,
dx: f64,
dy: f64,
radius: f64,
rgb: bool,
time_labels: bool,
value_labels: bool,

fn f(n: anytype) f64 {
    return @floatFromInt(n);
}

fn small(n: f64) f32 {
    return @floatCast(n);
}

fn rounded(n: f64) i32 {
    return @intFromFloat(@round(n));
}

pub fn init(c: ui.Canvas, size: ui.image.Viewport.Size, rgb: bool) !Plot {
    const map = try ui.image.PaneMap.init(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h }, size);
    const width = f(size.w);
    const height = f(size.h);
    const radius = if (rgb) std.math.clamp(@min(width / 32, height / 19), 7, 15) else @as(f64, 1.8);
    const value_labels = c.w >= 48 and c.h >= 9;
    const left: f64 = if (rgb) @min(width / 5, 3.6 * radius) else if (value_labels) 11 else 5;
    const right = if (rgb) 1.8 * radius else @as(f64, 5);
    const vertical = if (rgb) radius + 6 else @as(f64, 2.5);
    const dx = width - left - right;
    const time_labels = rgb and width >= 21 * radius and height >= 16 * radius;
    const bottom = if (time_labels) 1.45 * radius else 0;
    const dy = (height - 2 * vertical - bottom) * 0.5;
    if (dx < 1 or dy < 1) return error.TooSmall;
    return .{
        .map = map,
        .left = left,
        .zero = vertical + 1.5 * dy,
        .dx = dx,
        .dy = dy,
        .radius = radius,
        .rgb = rgb,
        .time_labels = time_labels,
        .value_labels = if (rgb) dy >= 3 * radius else value_labels,
    };
}

pub fn point(p: Plot, time: f64, value: f64) Point {
    return .{ .x = p.left + p.dx * time, .y = p.zero - p.dy * value };
}

pub fn handle(p: Plot, value: Curve.Point) Point {
    return p.point(Curve.unit(value.x), Curve.unit(value.y));
}

pub fn hit(p: Plot, at: Point, control: Curve.Point) ?f64 {
    const h = p.handle(control);
    const dx = at.x - h.x;
    const dy = at.y - h.y;
    const d2 = dx * dx + dy * dy;
    const radius = p.radius + if (p.rgb) @as(f64, 6) else 2;
    return if (d2 <= radius * radius) d2 else null;
}

pub fn timeAt(p: Plot, at: Point) u32 {
    return @intFromFloat(@round(std.math.clamp((at.x - p.left) / p.dx, 0, 1) * 1000));
}

pub fn move(p: Plot, start: Curve.Point, origin: Point, to: Point, snap: bool) Curve.Point {
    const quant: f64 = if (snap) 10 else 1000;
    const x = Curve.unit(start.x) + (to.x - origin.x) / p.dx;
    const y = Curve.unit(start.y) - (to.y - origin.y) / p.dy;
    if (std.meta.eql(origin, to)) return start;
    return .{
        .x = @intFromFloat(@round(std.math.clamp(x, 0, 1) * quant) * (1000 / quant)),
        .y = @intFromFloat(@round(std.math.clamp(y, -0.5, 1.5) * quant) * (1000 / quant)),
    };
}

fn line(c: Raster, a: Point, b: Point, width: f32, color: Color) void {
    c.line(small(a.x), small(a.y), small(b.x), small(b.y), width, color, 255);
}

fn disc(c: Raster, center: Point, r: f64, color: Color) void {
    c.circle(small(center.x), small(center.y), small(r), color, 255);
}

fn dashed(c: Raster, a: Point, b: Point, width: f32, color: Color, step: f64) void {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const n: usize = @max(1, @as(usize, @intFromFloat(@round(@sqrt(dx * dx + dy * dy) / step))));
    for (0..n) |i| {
        const start = f(i) / f(n);
        const end = (f(i) + 0.46) / f(n);
        line(c, .{ .x = a.x + dx * start, .y = a.y + dy * start }, .{ .x = a.x + dx * end, .y = a.y + dy * end }, width, color);
    }
}

fn label(c: Raster, center: Point, text: []const u8, color: Color, em: f64, bold: bool) void {
    const style = ui.typeface.Style{ .size = small(em), .color = color, .bold = bold };
    const width = ui.typeface.width(text, style);
    _ = ui.typeface.text(c, small(center.x) - width * 0.5, small(center.y) - style.size * 0.5, text, style);
}

fn knob(p: Plot, c: Raster, pos: Point, name: []const u8, active: bool) void {
    disc(c, pos, p.radius + 3, paper);
    disc(c, pos, p.radius, red);
    if (!active) disc(c, pos, p.radius - 2, paper);
    label(c, pos, name, if (active) paper else red, p.radius * 1.05, true);
}

pub const State = struct {
    curve: Curve,
    selected: enum { a, b, none },
    progress: f64,
    duration: u32 = 480,
};

pub fn render(p: Plot, c: Raster, state: State) !void {
    c.clear(paper);
    const r = p.radius;
    const width = small(std.math.clamp(r / 11, 1, 1.5));
    const start = p.point(0, 0);
    const end = p.point(1, 1);
    const a = p.handle(state.curve.a);
    const b = p.handle(state.curve.b);
    const current = p.point(state.progress, state.curve.timing().at(state.progress));

    // Heavier rules at the limits of normal progress. The fine grid
    // continues past them, leaving room for anticipation and overshoot.
    for (0..11) |i| {
        const x = f(i) / 10;
        line(c, p.point(x, -0.5), p.point(x, 1.5), width, if (i % 5 == 0) 0xc9c8be else 0xe6e4da);
    }
    for (0..9) |i| {
        const y = f(i) / 4 - 0.5;
        line(c, p.point(0, y), p.point(1, y), width, if (i == 2 or i == 6) guide else light);
    }
    if (p.value_labels) for ([_][]const u8{ "0%", "50%", "100%" }, 0..) |text, i| {
        const pos = p.point(0, 0.5 * f(i));
        label(c, .{ .x = p.left * 0.45, .y = pos.y }, text, muted, r * 0.92, false);
    };
    if (p.time_labels) {
        // Times are aligned to the graph, independent of the output value
        // shown on the rail below it. Leave room for a handle at y = -0.5.
        for (0..3) |i| {
            var buf: [16]u8 = undefined;
            const ms = state.duration * @as(u32, @intCast(i));
            const text = if (ms % 2 == 0)
                std.fmt.bufPrint(&buf, "{d} ms", .{ms / 2}) catch unreachable
            else
                std.fmt.bufPrint(&buf, "{d}.5 ms", .{ms / 2}) catch unreachable;
            const x = p.point(0.5 * f(i), 0).x;
            const extent = f(p.map.raster.w);
            label(c, .{ .x = @min(x, extent - 2.6 * r), .y = f(p.map.raster.h) - 0.72 * r }, text, muted, r * 0.92, false);
        }
    }
    dashed(c, start, end, width, guide, r * 0.84);
    dashed(c, p.point(state.progress, -0.5), p.point(state.progress, 1.5), width, blue, r * 0.6);
    line(c, start, a, 1.6 * width, red);
    line(c, end, b, 1.6 * width, red);

    var vertices: [512]ui.vector.Vertex = undefined;
    var path = ui.vector.Path.init(&vertices);
    try path.moveTo(small(start.x), small(start.y));
    try path.cubicTo(small(a.x), small(a.y), small(b.x), small(b.y), small(end.x), small(end.y));
    try path.stroke(c, .{ .color = blue, .width = 3.2 * width });

    for (1..10) |i| {
        const t = f(i) / 10;
        const dot = p.point(t, state.curve.timing().at(t));
        disc(c, dot, 3.4 * width, blue);
        disc(c, dot, 1.4 * width, paper);
    }
    for ([_]Point{ start, end }) |endpoint| disc(c, endpoint, 4.5 * width, blue);
    disc(c, current, r * 0.66, paper);
    disc(c, current, r * 0.51, blue);
    disc(c, current, r * 0.18, paper);
    if (state.selected == .a) {
        p.knob(c, b, "B", false);
        p.knob(c, a, "A", true);
    } else {
        p.knob(c, a, "A", false);
        p.knob(c, b, "B", state.selected == .b);
    }
}

fn dots(pos: Point) ui.graphics.Point {
    return .{ .x = rounded(pos.x - 0.5), .y = rounded(pos.y - 0.5) };
}

fn cellLabel(c: ui.Canvas, pos: Point, cp: u21, color: Color, active: bool) void {
    c.put(@intFromFloat(pos.x / 2), @intFromFloat(pos.y / 4), cp, .{ .fg = color, .bg = paper, .attrs = .{ .bold = true, .reverse = active } });
}

pub fn cells(p: Plot, c: ui.Canvas, state: State, mono: bool) void {
    c.clear(.{ .fg = ink, .bg = paper });
    const pen = ui.graphics.Pixels.braille(c);
    const start = dots(p.point(0, 0));
    const end = dots(p.point(1, 1));
    const a = dots(p.handle(state.curve.a));
    const b = dots(p.handle(state.curve.b));
    if (p.value_labels) for ([_][]const u8{ "0%", "50%", "100%" }, 0..) |label_text, i| {
        const y: usize = @intFromFloat(p.point(0, 0.5 * f(i)).y / 4);
        _ = c.text(4 - label_text.len, y, label_text, .{ .fg = muted, .bg = paper });
    };
    if (!mono) {
        for (0..11) |i| {
            for (0..9) |j| {
                const d = dots(p.point(f(i) / 10, f(j) / 4 - 0.5));
                pen.plot(d.x, d.y, guide);
            }
        }
    }
    for ([_]i32{ start.y, end.y }) |y| {
        var x = start.x;
        while (x <= end.x) : (x += 4) pen.plot(x, y, guide);
    }
    pen.line(start.x, start.y, a.x, a.y, red);
    pen.line(end.x, end.y, b.x, b.y, red);
    pen.bezier(start, a, b, end, blue);
    const current = p.point(state.progress, state.curve.timing().at(state.progress));
    cellLabel(c, current, '*', blue, true);
    if (state.selected == .a) {
        cellLabel(c, p.handle(state.curve.b), 'B', red, false);
        cellLabel(c, p.handle(state.curve.a), 'A', red, true);
    } else {
        cellLabel(c, p.handle(state.curve.a), 'A', red, false);
        cellLabel(c, p.handle(state.curve.b), 'B', red, state.selected == .b);
    }
}

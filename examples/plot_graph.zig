//! Use the identical continuous geometry for the cursor, markers, selection
//! and line paths, in either measured image pixels or 2 × 4 Braille dots.
const std = @import("std");
const ui = @import("tidal");
const Axes = @import("plot_axes.zig");
const Model = @import("plot_model.zig");
const Spectrum = @import("plot_spectrum.zig");
const Graph = @This();
const Pixels = ui.graphics.Pixels;
const Raster = ui.raster.Canvas;
const Point = ui.Series.Point;

pub const paper = 0x10151f;
pub const ink = 0xf3f7fe;
pub const colors = [_]u32{ 0xffb570, 0x66efd4, 0xc2aeff, 0xff88ac };
const grid = 0x2a3646;
const band = 0x284254;

map: ui.image.PaneMap,
axes: Axes,
cw: f64,
ch: f64,
x_ticks: [16]f64 = undefined,
y_ticks: RowTicks = undefined,
nx: usize = 0,
ny: usize = 0,

pub fn f(v: anytype) f64 {
    return @floatFromInt(v);
}

fn small(v: f64) f32 {
    return @floatCast(v);
}

fn dot(v: f64) i32 {
    return @intFromFloat(@floor(v));
}

pub const RowTicks = [12]f64;

/// The left margin depends on the values, never on the current cursor.
pub fn rowTicks(axes: Axes, height: usize, buf: *RowTicks) []const f64 {
    const y = axes.y orelse return &.{};
    return y.ticks(buf[0..@min(buf.len, 1 + height / 2)]);
}

pub fn init(c: ui.Canvas, axes: Axes, w: usize, h: usize) Graph {
    const area = ui.Rect{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
    const cw = f(w) / f(c.w);
    const ch = f(h) / f(c.h);
    var g = Graph{
        .map = ui.image.PaneMap.init(area, .{ .w = w, .h = h }) catch unreachable,
        .axes = axes.project(cw / 2, f(w) - cw / 2, ch / 2, f(h) - ch / 2),
        .cw = cw,
        .ch = ch,
    };
    g.nx = g.axes.x.ticks(g.x_ticks[0..@min(g.x_ticks.len, 1 + c.w / 8)]).len;
    g.ny = rowTicks(g.axes, c.h, &g.y_ticks).len;
    return g;
}

pub fn column(g: *const Graph, value: f64) usize {
    return @intFromFloat(g.axes.x.project(value).? / g.cw);
}

pub fn row(g: *const Graph, value: f64) usize {
    return @intFromFloat(g.axes.y.?.project(value).? / g.ch);
}

/// Cache only reduced coordinates. Hover never scans the source and a
/// failed cache allocation simply streams the path on the current frame.
pub const Paths = struct {
    const Key = struct { state: Axes.State, axes: Axes };
    const Stroke = struct {
        points: std.ArrayListUnmanaged(Point) = .empty,
        valid: bool = false,
    };
    strokes: [4]Stroke = @splat(.{}),
    key: ?Key = null,

    pub fn deinit(paths: *Paths, a: std.mem.Allocator) void {
        for (&paths.strokes) |*s| s.points.deinit(a);
    }

    fn paint(paths: *Paths, m: *Model, axes: Axes, pen: anytype) void {
        const y = axes.y orelse return;
        const key = Key{ .state = m.state, .axes = axes };
        if (paths.key == null or !std.meta.eql(paths.key.?, key)) {
            paths.key = key;
            for (&paths.strokes) |*s| s.valid = false;
        }
        const x_index = m.src.series(m.state.rows);
        for (0..m.src.count) |i| {
            if (!m.state.shows(i)) continue;
            const s = &paths.strokes[i];
            var last: ?Point = null;
            if (s.valid) {
                for (s.points.items) |p| {
                    pen.segment(last, p, colors[i]);
                    last = p;
                }
                continue;
            }
            var it = x_index.points(m.src.at(i, m.state), axes.x, y).?;
            s.points.clearRetainingCapacity();
            s.valid = true;
            while (it.next()) |p| {
                if (s.valid) s.points.append(m.allocator, p) catch {
                    s.valid = false;
                };
                pen.segment(last, p, colors[i]);
                last = p;
            }
        }
    }
};

const StrokeRGB = struct {
    c: Raster,
    weight: f32,
    fn segment(self: StrokeRGB, last: ?Point, p: Point, color: u32) void {
        if (p.move) {
            self.c.circle(small(p.x), small(p.y), self.weight * 0.65, color, 255);
        } else {
            self.c.line(small(last.?.x), small(last.?.y), small(p.x), small(p.y), self.weight, color, 255);
        }
    }
};

const StrokeCells = struct {
    dots: Pixels,
    fn segment(self: StrokeCells, last: ?Point, p: Point, color: u32) void {
        if (p.move) {
            self.dots.plot(dot(p.x), dot(p.y), color);
        } else {
            self.dots.line(dot(last.?.x), dot(last.?.y), dot(p.x), dot(p.y), color);
        }
    }
};

fn xAt(g: *const Graph, m: *const Model, i: usize) f64 {
    return g.axes.x.project(m.src.xs[i]).?;
}

fn marker(g: *const Graph, m: *const Model, i: usize) ?f64 {
    if (!m.state.shows(i)) return null;
    return (g.axes.y orelse return null).project(m.src.ys[i][m.cursor]);
}

pub fn rgb(g: *const Graph, m: *Model, c: Raster) void {
    const width = g.map.raster.w;
    const height = g.map.raster.h;
    const w = small(f(width));
    const h = small(f(height));
    const weight = std.math.clamp(small(g.cw) * 0.2, 1.6, 3.2);
    c.clear(paper);
    if (m.src.spectrum) {
        for (0..width) |i| {
            const nm = g.axes.x.invert(f(i) + 0.5) orelse continue;
            const shade = Spectrum.visible(nm) orelse continue;
            const at = small(f(i));
            c.gradient(.{ .x = at, .y = 0, .w = 1, .h = h }, 0, paper, shade, 45);
            c.rect(.{ .x = at, .y = h - 2 * weight, .w = 1, .h = 2 * weight }, 0, shade, 255);
        }
    }
    if (m.drag()) |r| {
        const a = small(g.xAt(m, r.first));
        const b = small(g.xAt(m, r.end - 1));
        c.rect(.{ .x = a, .y = 0, .w = @max(1, b - a), .h = h }, 0, band, 175);
        c.line(a, 0, a, h, 1.5, ink, 180);
        c.line(b, 0, b, h, 1.5, ink, 180);
    }
    for (g.y_ticks[0..g.ny]) |v| {
        const y = small(g.axes.y.?.project(v).?);
        c.line(0, y, w, y, 1, grid, 235);
    }
    for (g.x_ticks[0..g.nx]) |v| {
        const x = small(g.axes.x.project(v).?);
        c.line(x, 0, x, h, 1, grid, 180);
    }
    const x = small(g.xAt(m, m.cursor));
    var at: f32 = 0;
    while (at < h) : (at += weight * 4.5) c.line(x, at, x, at + weight * 2, 1.3, ink, 165);
    m.paths.paint(m, g.axes, StrokeRGB{ .c = c, .weight = weight });
    for (0..m.src.count) |i| {
        const y = small(g.marker(m, i) orelse continue);
        c.circle(x, y, 2.8 * weight, paper, 255);
        c.circle(x, y, 2.05 * weight, colors[i], 255);
        c.circle(x, y, 0.92 * weight, paper, 255);
    }
}

pub fn cells(g: *const Graph, m: *Model, c: ui.Canvas, mono: bool) void {
    c.clear(.{ .bg = paper });
    if (m.src.spectrum and !mono) {
        for (0..c.w) |i| {
            const nm = g.axes.x.invert((f(i) + 0.5) * g.cw) orelse continue;
            const shade = Spectrum.visible(nm) orelse continue;
            c.fill(.{ .x = i, .w = 1, .h = c.h }, ' ', .{ .bg = ui.mix(paper, shade, 0.09) });
            c.put(i, c.h - 1, '▁', .{ .fg = shade, .bg = ui.mix(paper, shade, 0.09) });
        }
    }
    if (m.drag()) |r| {
        const left = g.column(m.src.xs[r.first]);
        const right = g.column(m.src.xs[r.end - 1]);
        const selection = c.view(.{ .x = left, .w = right - left + 1, .h = c.h });
        selection.restyle(.{ .bg = band, .add = .{ .reverse = mono } });
    }
    var dots = Pixels.braille(c);
    dots.braille_add = .{};
    m.paths.paint(m, g.axes, StrokeCells{ .dots = dots });
    const cx = dot(g.xAt(m, m.cursor));
    const col: usize = @intCast(@divTrunc(cx, 2));
    // A cell has only one foreground color. Don't add guide dots to the
    // data mask, where they would look like tiny spikes on a flat signal.
    for (0..c.h) |line| {
        if (c.get(col, line).cp == ' ') {
            const y: i32 = @intCast(line * 4);
            dots.plot(cx, y, 0x8a9cb0);
            dots.plot(cx, y + 2, 0x8a9cb0);
        }
    }
    if (!mono) {
        for (g.y_ticks[0..g.ny]) |v| {
            const y = dot(g.axes.y.?.project(v).?);
            var x: i32 = 1;
            while (x < dots.width()) : (x += 4) {
                if (c.get(@intCast(@divTrunc(x, 2)), @intCast(@divTrunc(y, 4))).cp == ' ') dots.plot(x, y, 0x435269);
            }
        }
    }
    for (0..m.src.count) |i| {
        const y = dot(g.marker(m, i) orelse continue);
        const line: usize = @intCast(@divTrunc(y, 4));
        const cp: u21 = if (mono) @intCast('1' + i) else '●';
        var style = c.get(col, line).style;
        style.fg = colors[i];
        style.attrs.bold = true;
        c.put(col, line, cp, style);
    }
}

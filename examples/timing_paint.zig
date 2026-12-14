//! Keep labels and controls as terminal text. Only the interior of the
//! plot changes medium when a terminal supports high-resolution graphics.
const std = @import("std");
const ui = @import("tidal");
const View = @import("timing_view.zig");
const Data = @import("timing_data.zig");
const Canvas = ui.Canvas;
const Plot = ui.trace.Plot;
const ink = 0xe7edf0;
const muted = 0xa4b6c2;
const paper = 0x101a22;
const rail = 0x192832;
const plot_bg = 0x0c151c;
const selected = 0x224b50;
const cool = 0x61ddd2;
const heat = 0xff9278;
const amber = 0xffcf80;
const Text = []const u8;

fn style(fg: u32, bg: u32, bold: bool) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = bold } };
}

fn rect(c: Canvas) ui.Rect {
    return .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
}

fn f(x: usize) f32 {
    return @floatFromInt(x);
}

fn ms(buf: *[24]u8, n: f64) Text {
    if (n == 0) return "0";
    if (n < 0.01) return "<0.01";
    if (n < 1000) return std.fmt.bufPrint(buf, "{d:.2}", .{n}) catch unreachable;
    if (n > 99999) return std.fmt.bufPrint(buf, "{e:.1}", .{n}) catch unreachable;
    return std.fmt.bufPrint(buf, "{d:.0}", .{n}) catch unreachable;
}

fn alignRight(c: Canvas, edge: usize, row: usize, s: Text, st: ui.Style) void {
    const width = ui.width(s);
    if (width <= edge) _ = c.text(edge - width, row, s, st);
}

fn heading(self: *View, c: Canvas) void {
    c.clear(style(ink, rail, false));
    _ = c.text(1, 0, "Timings", style(ink, rail, true));
    const scale: Text = if (self.scale == .linear) "Linear" else "Log";
    const label = if (c.w >= 38) " scale" else "";
    const left = c.w - 1 - scale.len - label.len;
    _ = c.text(left, 0, scale, style(cool, rail, true));
    _ = c.text(left + scale.len, 0, label, style(cool, rail, false));
    self.scale_area = .{ .x = c.ox + left, .y = c.oy, .w = scale.len + label.len, .h = 1 };
    var end = left - 2;
    var b: [24]u8 = undefined;
    var tmp: [64]u8 = undefined;
    const desc = std.fmt.bufPrint(&tmp, "Budget {s} ms", .{ms(&b, self.data.budget)}) catch unreachable;
    if (end >= 11 + desc.len) {
        alignRight(c, end, 0, desc, style(heat, rail, false));
        end -= 2 + desc.len;
    } else {
        alignRight(c, end, 0, "ms", style(muted, rail, false));
        return;
    }
    if (end > 13 and ui.width(self.name) <= end - 10)
        _ = c.text(10, 0, self.name, style(muted, rail, false));
}

fn ranks(self: *View, c: Canvas) void {
    c.clear(style(muted, rail, false));
    _ = c.text(2, 0, "Slowest", style(ink, rail, true));
    alignRight(c, c.w - 2, 0, "ms", style(muted, rail, false));
    const n = @min(self.slowest.len, c.h -| 3);
    const r = self.selection();
    const start: usize = 2;
    self.rank_area = .{ .x = c.ox, .y = c.oy + start, .w = c.w, .h = n };
    for (self.slowest.indices[0..n], 0..) |i, slot| {
        const v = self.data.values[i];
        const focused = self.brush.range() != null and i >= r.first and i < r.end;
        const bg: u32 = if (focused) selected else rail;
        const y = start + slot;
        if (focused) c.fill(.{ .y = y, .w = c.w, .h = 1 }, ' ', style(ink, bg, false));
        _ = c.print(1, y, "{s}{d}", .{ if (focused) @as(Text, "›") else " ", slot + 1 }, style(if (focused) amber else muted, bg, false));
        _ = c.print(5, y, "#{d}", .{i + 1}, style(ink, bg, focused));
        var b: [24]u8 = undefined;
        alignRight(c, c.w - 2, y, ms(&b, v), style(if (v > self.data.budget) heat else cool, bg, true));
    }
    if (n == 0) _ = c.text(2, 2, "No measurements", style(muted, rail, false));
    if (n > 0 and c.h >= n + 5) _ = c.text(2, c.h - 2, "1–9   jump to frame", style(muted, rail, false));
}

fn headingValue(buf: *[24]u8, val: f32) Text {
    if (@trunc(val) == val and val <= 99999) return std.fmt.bufPrint(buf, "{d:.0}", .{val}) catch unreachable;
    return ms(buf, val);
}

const Marks = struct {
    const Mark = struct { row: usize, value: f32, budget: bool };
    points: [12]Mark = undefined,
    len: usize = 0,
    max: f32,
    scale: Data.Scale,
    rows: usize,

    fn add(self: *Marks, val: f32, budget: bool) void {
        if (self.len == self.points.len or val < 0 or val > self.max) return;
        const ratio = self.scale.project(val) / self.scale.project(self.max);
        const y: usize = @intFromFloat(@round((1 - std.math.clamp(ratio, 0, 1)) * f(self.rows - 1)));
        for (self.points[0..self.len]) |p| {
            if (@max(y, p.row) - @min(y, p.row) < (if (self.rows >= 7) @as(usize, 2) else 1)) return;
        }
        self.points[self.len] = .{ .row = y, .value = val, .budget = budget };
        self.len += 1;
    }

    fn init(self: *View, h: usize) Marks {
        const peak = if (self.slowest.len == 0) 0 else self.data.values[self.slowest.indices[0]];
        var upper: f32 = 1;
        if (peak > 0) {
            if (self.scale == .log) {
                upper = 0.125;
                while (upper < peak) upper *= 2;
            } else {
                upper = @max(0.01, peak * 1.05);
            }
        }
        var marks = Marks{ .max = upper, .scale = self.scale, .rows = h };
        marks.add(upper, false);
        marks.add(0, false);
        marks.add(self.data.budget, true);
        if (self.scale == .linear) {
            for ([_]f32{ 0.5, 0.25, 0.75, 0.125, 0.375, 0.625, 0.875 }) |fraction|
                marks.add(upper * fraction, false);
        } else {
            var tick = upper * 0.5;
            while (tick >= 0.125) : (tick *= 0.5) marks.add(tick, false);
        }
        return marks;
    }
};

fn axis(c: Canvas, self: *View, area: ui.Rect, marks: Marks) void {
    const edge = area.x -| 1;
    var b: [24]u8 = undefined;
    for (marks.points[0..marks.len]) |p| {
        alignRight(c, edge, area.y + p.row, headingValue(&b, p.value), style(if (p.budget) heat else muted, paper, false));
    }
    const y = area.y + area.h;
    const start = self.window.first + 1;
    const left = c.print(area.x, y, "#{d}", .{start}, style(muted, paper, false));
    if (start == self.window.end) return;
    const last = std.fmt.bufPrint(&b, "#{d}", .{self.window.end}) catch unreachable;
    if (last.len + left + 1 <= area.w) alignRight(c, area.x + area.w, y, last, style(muted, paper, false));
    var middle: [32]u8 = undefined;
    const label = std.fmt.bufPrint(&middle, "{d} frames", .{self.window.end - self.window.first}) catch unreachable;
    if (area.w >= label.len + 2 * (@max(left, last.len) + 2))
        _ = c.text(area.x + (area.w - label.len) / 2, y, label, style(muted, paper, false));
}

fn cells(self: *View, lane: Canvas, p: Plot, mono: bool) void {
    const range = self.brush.range();
    var active = style(ink, selected, true);
    if (mono) active.attrs.reverse = true;
    _ = ui.trace.draw(lane, self.data.samples(self.window, self.scale), .{
        .style = style(cool, plot_bg, false),
        .extent = p.extent,
        .highlight = range,
        .selected = active,
    });
    const limit = self.scale.project(self.data.budget);
    const height = p.extent.?.max;
    const row: ?usize = if (limit <= height)
        @intFromFloat(@round((1 - limit / height) * f(lane.h - 1)))
    else
        null;
    for (0..lane.h) |y| {
        const hot = p.valueAt(p.area.y + y).? > limit;
        if (!hot and y != row) continue;
        for (0..lane.w) |x| {
            const old = lane.get(x, y);
            var st = old.style;
            if (old.cp != ' ' and old.cp != 0x2800) {
                if (hot) {
                    st.fg = heat;
                    st.attrs.bold = true;
                    lane.put(x, y, old.cp, st);
                }
            } else if (y == row and x % 2 == 0) {
                st.fg = heat;
                lane.put(x, y, '·', st);
            }
        }
    }
}

fn pixels(self: *View, c: Canvas, frame: ui.app.Frame, p: Plot, marks: Marks, w: usize, h: usize) !void {
    const size = w * h * 3;
    try self.pixels.ensureTotalCapacityPrecise(self.allocator, size);
    self.pixels.items.len = size;
    const surface = try ui.raster.Surface.init(w, h, self.pixels.items);
    const layer = surface.canvas();
    const full = ui.raster.Rect{ .x = 0, .y = 0, .w = f(w), .h = f(h) };
    const signal = p.raster(.{ .w = w, .h = h }) orelse return error.BadScale;
    const limit = self.scale.project(self.data.budget);
    const ceiling = p.extent.?.max;
    const hot: f32 = if (limit <= ceiling) 0.5 + (1 - limit / ceiling) * f(h - 1) else 0;
    layer.clear(plot_bg);
    if (hot > 0) layer.rect(.{ .x = 0, .y = 0, .w = full.w, .h = hot }, 0, 0x422729, 105);
    for (marks.points[0..marks.len]) |m| {
        if (m.budget) continue;
        const y = 0.5 + (1 - self.scale.project(m.value) / ceiling) * f(h - 1);
        layer.line(0, y, full.w, y, 1, 0x233944, 220);
    }
    if (hot > 0) {
        var x: f32 = 0;
        while (x < full.w) : (x += 9) layer.line(x, hot, x + 4, hot, 1, heat, 165);
    }
    const selected_range = self.brush.range();
    if (selected_range) |range| {
        const band = p.selection(range).?;
        const x = f(band.x - p.area.x) * full.w / f(c.w);
        const width = f(band.w) * full.w / f(c.w);
        layer.rect(.{ .x = x, .y = 0, .w = width, .h = full.h }, 0, selected, 200);
        for ([_]f32{ x + 0.5, x + width - 0.5 }) |edge_x|
            layer.line(edge_x, 0, edge_x, full.h, 1, amber, 240);
    }
    const samples = self.data.samples(self.window, self.scale);
    try signal.draw(layer, samples, .{ .color = cool, .thickness = 1.75 });
    if (hot > 0) {
        const above = layer.clip(.{ .x = 0, .y = 0, .w = full.w, .h = hot });
        try signal.draw(above, samples, .{ .color = heat, .thickness = 1.75 });
    }
    for (self.slowest.indices[0..self.slowest.len]) |i| {
        if (self.data.values[i] <= self.data.budget) break;
        const j = i - self.window.first;
        if (signal.point(j, samples[j])) |pt| {
            layer.circle(pt.x, pt.y, 4, plot_bg, 255);
            layer.circle(pt.x, pt.y, 2.5, heat, 255);
        }
    }
    if (self.brush.cursor()) |i| {
        if (signal.point(i, samples[i])) |pt| {
            layer.circle(pt.x, pt.y, 6, plot_bg, 255);
            layer.circle(pt.x, pt.y, 4.5, amber, 255);
            layer.circle(pt.x, pt.y, 2, plot_bg, 255);
        }
    }
    frame.image(c, surface.image(), .{ .fit = .stretch });
}

fn plot(self: *View, c: Canvas, frame: ui.app.Frame, marks: Marks) void {
    const p = Plot.init(rect(c), self.window.end - self.window.first, .{ .min = 0, .max = self.scale.project(marks.max) });
    _ = self.brush.sync(p);
    if (frame.measureImage(c)) |m| {
        if (m.kind != .cells) {
            pixels(self, c, frame, p, marks, m.raster_w, m.raster_h) catch return cells(self, c, p, frame.mode == .mono);
            return;
        }
    }
    cells(self, c, p, frame.mode == .mono);
}

const Line = struct {
    c: Canvas,
    x: usize = 1,
    y: usize,

    fn add(self: *Line, fg: u32, bold: bool, comptime format: []const u8, args: anytype) void {
        var buf: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, format, args) catch return;
        if (self.x + ui.width(s) + 1 > self.c.w) return;
        self.x += self.c.text(self.x, self.y, s, style(fg, paper, bold)) + 3;
    }
};

fn stats(self: *View, c: Canvas) void {
    const s = self.summary();
    var line = Line{ .c = c, .y = 0 };
    const selecting = self.brush.range() != null;
    const badge: Text = if (self.brush.dragging()) "Drag " else if (selecting) "Selected " else "";
    if (s.first == s.last) {
        line.add(amber, true, "#{d}", .{s.first});
    } else if (c.w >= 38) {
        line.add(if (selecting) amber else ink, true, "{s}#{d}–{d}", .{ badge, s.first, s.last });
    } else line.add(amber, true, "#{d}–{d}", .{ s.first, s.last });
    var b: [24]u8 = undefined;
    if (s.max_ms) |peak| {
        if (s.first != s.last) {
            line.add(ink, true, "Peak {s} ms", .{ms(&b, peak)});
            if (c.h > 1 or c.w >= 81) line.add(muted, false, "at #{d}", .{s.peak.?});
        } else line.add(if (s.over > 0) heat else cool, true, "{s} ms", .{ms(&b, peak)});
    } else line.add(muted, true, "No data", .{});
    if (c.h > 1) line = .{ .c = c, .y = 1 };
    if (s.first == s.last and s.count == 1) {
        const diff = @as(f64, s.max_ms.?) - s.budget_ms;
        if (diff == 0) {
            line.add(cool, false, "At budget", .{});
        } else {
            const side: Text = if (diff > 0) "over" else "under";
            line.add(if (diff > 0) heat else cool, false, "{s} ms {s} budget", .{ ms(&b, @abs(diff)), side });
        }
        return;
    }
    if (s.count > 1) {
        line.add(muted, false, "Mean {s} ms", .{ms(&b, s.mean_ms.?)});
        if (s.p95_ms) |v| line.add(muted, false, "p95 {s} ms", .{ms(&b, v)});
    }
    if (s.count > 0) line.add(if (s.over > 0) heat else cool, false, "{d} over budget", .{s.over});
    if (s.missing > 0) line.add(amber, false, "{d} missing", .{s.missing});
}

fn footer(c: Canvas) void {
    const text = style(muted, rail, false);
    c.clear(text);
    const row = c.view(c.bounds().inset(1, 0));
    _ = ui.hints.draw(row, &.{
        .{ .key = "←→", .label = "move", .priority = 6 },
        .{ .key = "Shift", .label = "extend", .priority = 3 },
        .{ .key = "[ ]", .label = "slow", .priority = 2 },
        .{ .key = "z", .label = "zoom", .priority = 5 },
        .{ .key = "0", .label = "reset", .priority = 4 },
        .{ .key = "l", .label = "scale" },
        .{ .key = "Enter", .label = "JSON", .priority = 8 },
        .{ .key = "?", .label = "keys", .compact = "", .priority = 7 },
        .{ .key = "q", .label = "quit", .priority = 9 },
    }, .{ .gap = 3, .key = style(ink, rail, true), .label = text }) catch unreachable;
}

pub fn frameView(self: *View, c: Canvas, frame: ui.app.Frame) void {
    c.clear(style(ink, paper, false));
    const roomy = c.h >= 13;
    const rail_width: usize = if (c.w >= 88 and c.h >= 14) 23 else 0;
    const top: usize = if (roomy) 2 else 1;
    const bottom: usize = if (roomy) 6 else if (c.h >= 9) 4 else 3;
    const gap: usize = if (c.w >= 39) 7 else 0;
    const area = ui.Rect{ .x = gap, .y = top, .w = c.w - gap - rail_width - 1, .h = c.h - top - bottom };
    const marks = Marks.init(self, area.h);
    heading(self, c.view(.{ .w = c.w, .h = 1 }));
    plot(self, c.view(area), frame, marks);
    axis(c, self, area, marks);
    if (rail_width > 0) ranks(self, c.view(.{ .x = c.w - rail_width, .y = top, .w = rail_width, .h = area.h + 1 }));
    const lines: usize = if (bottom > 3) 2 else 1;
    stats(self, c.view(.{ .y = c.h - lines - @as(usize, if (roomy) 2 else 1), .w = c.w, .h = lines }));
    footer(c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 }));
}

pub const shortcuts = [_]Text{
    "←→   move one frame",
    "Shift + ←→   extend",
    "Home / End   limits",
    "PgUp / PgDn   10%",
    "Drag   select range",
    "z   zoom to selection",
    "+ / - or wheel   zoom",
    "0   fit all frames",
    "a   clear selection",
    "1–9   go to slow frame",
    "[ ]   over budget",
    "l   linear / log scale",
    "Enter   export JSON",
    "Esc   undo / back",
    "q   quit without JSON",
};

pub fn notice(self: *View, c: Canvas) void {
    c.clear(style(ink, paper, false));
    if (!self.visible) {
        const message = "24 × 6 minimum  q quit";
        const bold = style(ink, paper, true);
        if (c.w >= ui.width(message)) {
            _ = c.text(0, 0, message, bold);
        } else {
            @import("size_notice.zig").draw(c, bold, &.{ "24 × 6 minimum", "24 × 6 min", "24 × 6", "24×6" }, bold, &.{ "q quit", "q" });
        }
        return;
    }
    const cols: usize = if (c.w >= 52 and c.h < shortcuts.len + 2) 2 else 1;
    const per = @min(c.h - 2, (shortcuts.len + cols - 1) / cols);
    self.help_page = @min(shortcuts.len, per * cols);
    self.help_offset = @min(self.help_offset, shortcuts.len - self.help_page);
    const end = self.help_offset + self.help_page;
    const scroll = self.help_page < shortcuts.len;
    if (scroll) {
        _ = c.print(1, 0, "Shortcuts   {d}–{d}/{d}", .{ self.help_offset + 1, end, shortcuts.len }, style(cool, paper, true));
    } else {
        _ = c.text(1, 0, "Timings   Shortcuts", style(cool, paper, true));
    }
    for (shortcuts[self.help_offset..end], 0..) |s, i| {
        const x = 1 + (i / per) * (c.w / cols);
        const row = 1 + i % per;
        const split = std.mem.indexOf(u8, s, "   ").?;
        const n = c.text(x, row, s[0..split], style(ink, paper, true));
        _ = c.text(x + n, row, s[split..], style(muted, paper, false));
    }
    const hint: Text = if (scroll) "↑↓ scroll    Esc back" else "Esc   back    q   quit";
    _ = c.text(1, c.h - 1, hint, style(amber, paper, false));
}

//! Keep controls as selectable terminal text. Only the drawing surface
//! changes medium. Both versions use Plot for geometry and hit testing.
const std = @import("std");
const ui = @import("tidal");
const Model = @import("ease_model.zig");
const Curve = @import("ease_curve.zig");
const Plot = @import("ease_plot.zig");
const Canvas = ui.Canvas;
const Color = u32;
const Text = []const u8;
const ink = Plot.ink;
const paper = Plot.paper;
const muted: Color = 0xb5b5c1;
const white: Color = 0xfffdf8;
const black: Color = 0x15171f;
const accent: Color = 0xff956f;
const accent_light: Color = 0xa5bcff;
const selected: Color = 0x433335;
const theme = ui.widgets.Theme{ .bg = ink, .fg = white, .muted = 0x868996, .accent = accent_light, .selected = selected };

pub const help_lines = [_]Text{
    "Edit a CSS timing curve",
    "",
    "A, B        Select a control point",
    "Arrows      Move by 0.01",
    "Shift+←↑↓→  Move by 0.1",
    "Alt+←↑↓→    Move by 0.001",
    "1 to 6      Apply a preset",
    "Tab         Next control",
    "D / T       Duration / time",
    "Arrows      One slider step",
    "PgUp/PgDn   One larger step",
    "Home/End    Slider limits",
    "Space       Play from 0 or pause",
    "[ and ]     Step by 10% of time",
    "u / U       Undo / redo",
    "r           Reset curve and time",
    "Enter       Print CSS and quit",
    "q           Quit without printing",
    "",
    "Drag A or B. Hold Shift to snap.",
    "Drag the graph to scrub time.",
    "Esc cancels a drag.",
    "Dots mark equal time intervals.",
    "The track shows their positions.",
};

fn style(fg: Color, bg: Color, bold: bool) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = bold } };
}

fn box(c: Canvas) ui.Rect {
    return .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
}

fn bar(c: Canvas, y: usize) Canvas {
    return c.view(.{ .y = y, .w = c.w, .h = 1 });
}

fn heading(m: *Model, c: Canvas) void {
    c.clear(style(white, black, false));
    var buf: [64]u8 = undefined;
    const curve = m.curve.css(&buf);
    var temp: [76]u8 = undefined;
    const value = std.fmt.bufPrint(&temp, "{d}ms {s}", .{ m.settings().duration, curve }) catch unreachable;
    const label: Text = if (c.w >= value.len + 12) " Easing   " else "";
    const x = c.text(0, 0, label, style(accent, black, true));
    if (c.w >= x + value.len) {
        _ = c.text(x, 0, value, style(white, black, true));
    } else if (c.w >= curve.len) {
        _ = c.text(x, 0, curve, style(white, black, true));
    } else {
        _ = c.print(0, 0, " Easing   {d}ms", .{m.settings().duration}, style(white, black, true));
    }
    const hint = "Enter  export CSS";
    if (m.layout.plot == null or c.w < x + value.len + 4 + hint.len) return;
    const target = c.view(.{ .x = c.w - hint.len - 2, .w = hint.len, .h = 1 });
    m.layout.shortcuts.set(.css, box(target));
    _ = target.text(0, 0, hint, style(accent_light, black, true));
    if (m.pressed == .css) target.restyle(.{ .add = .{ .underline = true, .reverse = true } });
}

fn footer(m: *Model, c: Canvas) void {
    c.clear(style(white, black, false));
    const row = c.view(c.bounds().inset(1, 0));
    const items = std.EnumArray(Model.Shortcut, ui.hints.Item).init(.{
        .tab = .{ .key = "Tab", .label = "focus", .priority = 3 },
        .play = .{ .key = "Space", .label = if (m.playing) "pause" else "play", .priority = 2 },
        .css = .{ .key = if (m.layout.shortcuts.get(.css).w == 0) "Enter" else "", .label = "CSS", .priority = 4 },
        .help = .{ .key = "?", .label = "keys", .compact = "", .priority = 3 },
        .quit = .{ .key = "q", .label = "quit", .priority = 3 },
        .presets = .{ .key = "1-6", .label = "preset" },
        .history = .{ .key = "u/U", .label = "undo/redo" },
        .reset = .{ .key = "r", .label = "reset" },
    });
    const layout = ui.hints.draw(row, &items.values, .{
        .key = style(white, black, true),
        .label = style(muted, black, false),
        .gap = if (c.w >= 92) 3 else 2,
        .pressed = if (m.pressed) |item| @intFromEnum(item) else null,
    }) catch unreachable;
    for (std.enums.values(Model.Shortcut), layout.spans()) |item, span| {
        if (span.w != 0) m.layout.shortcuts.set(item, box(row.view(.{ .x = span.x, .w = span.w, .h = 1 })));
    }
}

fn controls(m: *const Model, c: Canvas, index: usize, compact: bool) void {
    const active = if (index == 0) m.focus == .a else m.focus == .b;
    const p = if (index == 0) m.curve.a else m.curve.b;
    const bg = if (active) selected else ink;
    c.clear(style(white, bg, false));
    var st = style(accent, bg, true);
    st.attrs.reverse = active;
    const pad: usize = if (compact) 0 else 1;
    _ = c.text(pad, 0, if (index == 0) " A " else " B ", st);
    if (compact) {
        _ = c.print(4, 0, "{d:.3} {d:.3}", .{ Curve.unit(p.x), Curve.unit(p.y) }, style(white, bg, active));
        return;
    }
    _ = c.text(6, 0, "x", style(muted, bg, false));
    _ = c.print(8, 0, "{d:.3}", .{Curve.unit(p.x)}, style(white, bg, active));
    _ = c.text(17, 0, "y", style(muted, bg, false));
    _ = c.print(19, 0, "{d:.3}", .{Curve.unit(p.y)}, style(white, bg, active));
}

fn knobLabel(c: Canvas, name: Text, value: Text, active: bool) void {
    _ = c.text(1, 0, name, style(if (active) accent_light else muted, ink, active));
    if (c.w >= value.len + name.len + 4)
        _ = c.text(c.w - 2 - value.len, 0, value, style(white, ink, true));
}

// Complete the layout before drawing any labels. Resizing a captured
// control can roll its preview back to the last committed value.
fn measure(side: Canvas, track: Canvas, wide: bool) Model.Layout {
    var layout = Model.Layout{};
    const y: usize = if (track.h >= 4) 1 else 0;
    layout.play = box(track.view(.{ .x = 1, .y = y, .w = 7, .h = 1 }));
    if (!wide) {
        const col = side.w / 2;
        for (0..2) |i| layout.handles[i] = box(side.view(.{ .x = i * col, .w = col, .h = 1 }));
        layout.duration = box(side.view(.{ .x = 8, .y = 1, .w = col - 9, .h = 1 }));
        layout.time = box(side.view(.{ .x = col + 6, .y = 1, .w = col - 7, .h = 1 }));
        return layout;
    }
    const gap: usize = if (side.h >= 21) 1 else 0;
    for (0..2) |i| layout.handles[i] = box(bar(side, gap + 1 + i));
    const start = gap + 5;
    layout.duration = box(side.view(.{ .x = 2, .y = start, .w = side.w - 4, .h = 1 }));
    const pos = start + 2 + gap;
    layout.time = box(side.view(.{ .x = 2, .y = pos, .w = side.w - 4, .h = 1 }));
    for (0..layout.choices.len) |i| layout.choices[i] = box(bar(side, pos + 2 + gap + i));
    return layout;
}

fn region(c: Canvas, r: ui.Rect) Canvas {
    return c.view(.{ .x = r.x - c.ox, .y = r.y - c.oy, .w = r.w, .h = r.h });
}

fn panel(m: *const Model, c: Canvas, wide: bool) void {
    const layout = m.layout;
    c.clear(style(white, ink, false));
    for (layout.handles, 0..) |r, i| controls(m, region(c, r), i, !wide);
    if (!wide) {
        _ = c.print(1, 1, "{d}ms", .{m.settings().duration}, style(white, ink, m.focus == .duration));
        _ = c.print(c.w / 2 + 1, 1, "{d:.0}%", .{100 * m.progress()}, style(white, ink, m.focus == .time));
        return;
    }
    const first = layout.handles[0].y - c.oy - 1;
    _ = c.text(1, first, "Control points", style(white, ink, true));
    _ = c.text(c.w - 8, first, "↑↓ ←→", style(muted, ink, false));
    var buf: [24]u8 = undefined;
    const duration = std.fmt.bufPrint(&buf, "{d} ms", .{m.settings().duration}) catch unreachable;
    knobLabel(bar(c, layout.duration.y - c.oy - 1), "Duration", duration, m.focus == .duration);
    const time = std.fmt.bufPrint(&buf, "{d:.1}%", .{m.progress() * 100}) catch unreachable;
    knobLabel(bar(c, layout.time.y - c.oy - 1), "Time", time, m.focus == .time);
    _ = c.text(1, layout.choices[0].y - c.oy - 1, "Presets", style(white, ink, true));
    for (Curve.presets, 0..) |preset, i| {
        const row = region(c, layout.choices[i]);
        const chosen = std.meta.eql(m.curve, preset.curve);
        const color = if (chosen) accent_light else muted;
        _ = row.print(2, 0, "{d}", .{i + 1}, style(color, ink, true));
        _ = row.text(5, 0, preset.name, style(if (chosen) white else muted, ink, chosen));
        if (chosen) _ = row.text(c.w - 4, 0, "●", style(color, ink, true));
    }
}

fn help(m: *Model, c: Canvas) void {
    m.sync(.{});
    c.clear(style(white, ink, false));
    m.help_page = @max(1, c.h -| 1);
    m.help_offset = @min(m.help_offset, help_lines.len -| m.help_page);
    for (help_lines[m.help_offset..], 0..) |text, i| {
        if (i == m.help_page) break;
        const block = c.view(.{ .x = (c.w -| 34) / 2, .y = i, .w = @min(34, c.w), .h = 1 });
        ui.widgets.label(block, text, .left, style(if (m.help_offset + i == 0) accent else white, ink, false));
    }
    if (c.h > 1) ui.widgets.label(bar(c, c.h - 1), "↑↓ scroll   Esc back", .center, style(accent_light, ink, true));
}

fn lane(m: *const Model, c: Canvas) void {
    c.clear(style(Plot.muted, paper, false));
    const y = m.layout.play.y - c.oy;
    const name: Text = if (m.playing) " Pause " else " Play  ";
    _ = region(c, m.layout.play).text(0, 0, name, style(paper, Plot.blue, true));
    const elapsed = @as(f64, @floatFromInt(m.settings().duration)) * m.progress();
    _ = c.print(10, y, "{d:.0} ms", .{elapsed}, style(ink, paper, true));
    var buf: [32]u8 = undefined;
    const pos = std.fmt.bufPrint(&buf, "Position  {d:.1}%", .{m.value() * 100}) catch unreachable;
    if (c.w >= pos.len + 20) _ = c.text(c.w - 2 - pos.len, y, pos, style(ink, paper, true));
    const l = bar(c, y + 1);
    if (l.h == 0) return;
    const span: f64 = @floatFromInt(c.w - 3);
    const current = m.value();
    const curve = m.curve.timing();
    // Keep the rail fixed through the whole motion, including overshoot.
    const limits = curve.range();
    const low = limits.min;
    const high = limits.max;
    for (1..c.w - 1) |i| l.put(i, 0, '─', style(0xb9bac0, paper, false));
    for (0..11) |i| {
        const v = curve.at(@as(f64, @floatFromInt(i)) / 10);
        const x: usize = @intFromFloat(@round(span * (v - low) / (high - low)));
        l.put(x + 1, 0, '○', style(ink, paper, true));
    }
    const x: usize = @intFromFloat(@round(span * std.math.clamp((current - low) / (high - low), 0, 1)));
    l.put(x + 1, 0, '●', style(Plot.blue, paper, true));
}

fn surface(m: *Model, w: usize, h: usize) !ui.raster.Surface {
    const size = w * h * 3;
    try m.pixels.ensureTotalCapacityPrecise(m.allocator, size);
    m.pixels.items.len = size;
    return ui.raster.Surface.init(w, h, m.pixels.items);
}

fn state(m: *const Model) Plot.State {
    return .{
        .curve = m.curve,
        .selected = if (m.focus == .a) .a else if (m.focus == .b) .b else .none,
        .progress = m.progress(),
        .duration = m.settings().duration,
    };
}

fn rgb(m: *Model, graph: Canvas, layout: Model.Layout, frame: ui.app.Frame) !void {
    const metrics = frame.measureImage(graph) orelse return error.Cells;
    const w = metrics.raster_w;
    const h = metrics.raster_h;
    if (metrics.kind == .cells or frame.mode == .mono or w < 120 or h < 80) return error.Cells;
    const buf = try surface(m, w, h);
    const plot = try Plot.init(graph, .{ .w = w, .h = h }, true);
    var regions = layout;
    regions.plot = plot;
    m.sync(regions);
    try plot.render(buf.canvas(), state(m));
    frame.image(graph, buf.image(), .{ .fit = .stretch });
}

pub fn fits(c: Canvas) bool {
    return c.w >= 34 and c.h >= 10;
}

pub fn draw(m: *Model, c: Canvas, frame: ui.app.Frame) void {
    if (m.help) return help(m, c);
    c.clear(style(white, ink, false));
    if (!fits(c)) {
        m.sync(.{});
        heading(m, bar(c, 0));
        if (c.h >= 2) ui.widgets.label(bar(c, 1), "Grow to 34 × 10", .left, style(accent, ink, true));
        if (c.h >= 3) ui.widgets.label(bar(c, 2), "q quit   ? keys", .left, style(muted, ink, false));
        return;
    }

    const wide = c.w >= 72 and c.h >= 17;
    const panel_w: usize = if (wide) @min(34, @max(28, c.w / 3)) else 0;
    const width = c.w - panel_w;
    const lane_h: usize = if (c.h >= 20) 4 else 2;
    const graph_h = c.h - 2 - lane_h - @as(usize, if (wide) 0 else 2);
    const graph = c.view(.{ .y = 1, .w = width, .h = graph_h });
    const track = c.view(.{ .y = 1 + graph_h, .w = width, .h = lane_h });
    const side = if (wide)
        c.view(.{ .x = width, .y = 1, .w = panel_w, .h = c.h - 2 })
    else
        c.view(.{ .y = c.h - 3, .w = width, .h = 2 });
    var layout = measure(side, track, wide);
    layout.bounds = box(c);
    layout.playing = m.playing;
    rgb(m, graph, layout, frame) catch {
        const plot = Plot.init(graph, .{ .w = 2 * graph.w, .h = 4 * graph.h }, false) catch {
            m.sync(.{});
            return;
        };
        layout.plot = plot;
        m.sync(layout);
        plot.cells(graph, state(m), frame.mode == .mono);
    };
    panel(m, side, wide);
    lane(m, track);
    heading(m, bar(c, 0));
    _ = m.duration.draw(region(c, layout.duration), .horizontal, m.focus == .duration, theme);
    _ = m.time.draw(region(c, layout.time), .horizontal, m.focus == .time, theme);
    footer(m, bar(c, c.h - 1));
}

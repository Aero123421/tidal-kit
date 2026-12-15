//! Let the terminal draw labels in the user's font, outside the pixel pane.
const std = @import("std");
const ui = @import("tidal");
const Model = @import("plot_model.zig");
const Graph = @import("plot_graph.zig");
const Text = []const u8;
const Canvas = ui.Canvas;
const paper = Graph.paper;
const ink = Graph.ink;
const panel = 0x19212e;
const gray = 0xa1afc2;
const aqua = 0x66efd4;
const label = ui.widgets.label;
const Number = ui.Scale.Label;
pub const Paths = Graph.Paths;

fn style(fg: u32, bg: u32, bold: bool) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = bold } };
}

fn line(c: Canvas, x: usize, y: usize, w: usize) Canvas {
    return c.view(.{ .x = x, .y = y, .w = w, .h = 1 });
}

fn area(c: Canvas) ui.Rect {
    return .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
}

// The example spectra are percentages. Reserve two decimal places even
// in a wide window. Real data uses the full available precision instead.
fn percent(buf: *[32]u8, x: f64) Text {
    if (x == 0) return "0";
    if (x >= 0.01) {
        const s = std.fmt.bufPrint(buf, "{d:.2}", .{x}) catch unreachable;
        return std.mem.trimRight(u8, std.mem.trimRight(u8, s, "0"), ".");
    }
    return std.fmt.bufPrint(buf, "{e:.2}", .{x}) catch unreachable;
}

// Two source rows can project to exactly the same point. Keep the record
// number visible at every usable size, including when the legend is full.
fn dataHeading(m: *const Model, c: Canvas) void {
    const row_width = "Row ".len + std.fmt.count("{d}", .{m.src.xs.len});
    const room = c.w - row_width - 3; // margins and one separating cell
    const value = m.src.xs[m.cursor];
    const exact = Number.fit(value, Number.capacity).?;
    const rounded = exact.len > room;
    const sample = if (rounded) Number.fit(value, room - 1) else exact;
    const text = if (sample) |*n| n.text() else "?";
    const x = c.w - 1 - text.len;
    const before = x - @as(usize, @intFromBool(rounded));
    const row = @min((c.w - row_width) / 2, before - row_width - 1);
    if (row >= 5) label(line(c, 1, 0, row - 3), m.src.names[0], .left, style(ink, paper, true));
    _ = c.print(row, 0, "Row {d}", .{m.cursor + 1}, style(aqua, paper, true));
    if (rounded and sample != null) c.put(before, 0, '≈', style(gray, paper, false));
    _ = c.text(x, 0, text, style(ink, paper, true));
}

fn heading(m: *const Model, c: Canvas) void {
    if (!m.src.spectrum) return dataHeading(m, c);
    var buf: [64]u8 = undefined;
    const sample = Number.fit(m.src.xs[m.cursor], Number.capacity).?;
    const readout = std.fmt.bufPrint(&buf, "{s} nm", .{sample.text()}) catch unreachable;
    const size = readout.len;
    const x = c.w - size - 1;
    _ = c.text(x, 0, readout, style(ink, paper, true));
    const title = if (x >= 26) "Blackbody spectra" else m.src.names[0];
    const title_w = @min(x - 3, @max(22, c.w / 2));
    label(line(c, 1, 0, title_w), title, .left, style(ink, paper, true));
    if (x >= 57) {
        const after = ui.width(title) + 4;
        label(line(c, after, 0, x - after - 2), "Radiance relative to each peak", .left, style(gray, paper, false));
    }
}

// Use the source headers, never the current readings, to decide where
// rows break. Four series wrap in pairs so the graph stays balanced.
const Legend = struct {
    columns: usize,
    name: usize = 2,

    fn plan(m: *const Model, width: usize) Legend {
        const n = m.src.count;
        if (m.src.spectrum) return .{ .columns = @min(n, @max(1, width / 19)) };
        var longest: usize = 2;
        for (m.src.names[1..][0..n]) |name| longest = @max(longest, ui.width(name));
        // Inset, shortcut, two spaces, trailing inset and twelve digits.
        const ideal = longest + 5 + 12;
        const columns: usize = if (width / n >= ideal) n else if (n >= 3 and width / 2 >= @min(ideal, 24)) 2 else 1;
        return .{ .columns = columns, .name = longest };
    }
};

fn legend(m: *const Model, c: Canvas, plan: Legend, layout: *Model.Layout) void {
    const columns = plan.columns;
    // Decorations can use spare cells only once every data column can
    // still fit its full caption and any finite number.
    const extra = c.w / columns >= plan.name + Number.capacity + 11;
    const rows = (m.src.count + columns - 1) / columns;
    for (0..rows) |j| line(c, 0, j, c.w).clear(style(gray, panel, false));
    for (0..m.src.count) |i| {
        const start = (i % columns) * c.w / columns;
        const end = (i % columns + 1) * c.w / columns;
        const cell = line(c, start, i / columns, end - start);
        layout.legend[i] = area(cell);
        const held = if (m.pressed) |hit| hit == .solo and hit.solo == i else false;
        const bg: u32 = if (held) 0x35485e else panel;
        const active = m.state.shows(i);
        const color: u32 = if (active) Graph.colors[i] else gray;
        var key_style = style(color, bg, true);
        key_style.attrs.reverse = held or m.state.solo == i;
        if (held) cell.clear(style(gray, bg, false));
        const decorated = if (m.src.spectrum) cell.w >= 26 else extra;
        const inset: usize = if (decorated) 2 else 1;
        const swatch = active and decorated;
        cell.put(inset, 0, @intCast('1' + i), key_style);
        if (swatch) _ = cell.text(inset + 2, 0, "─●─", style(color, bg, false));
        const left = inset + @as(usize, if (swatch) 6 else 2);
        const v = m.src.ys[i][m.cursor];
        const suffix: Text = if (m.src.spectrum) "%" else "";
        var num: [32]u8 = undefined;
        const space = cell.w - left - inset - 1;
        const caption = @min(plan.name, @max(2, space -| 12));
        const budget = space - caption;
        var fitted = if (active and !m.src.spectrum) Number.fit(v, budget) else null;
        if (fitted) |n| {
            if (n.rounded and n.len == budget) fitted = Number.fit(v, budget - 1);
        }
        const rounded = if (fitted) |n| n.rounded else false;
        const value: Text = if (!active) "off" else if (m.src.spectrum)
            percent(&num, v)
        else if (fitted) |*n|
            n.text()
        else if (!std.math.isFinite(v))
            "gap"
        else
            "?";
        const unit: Text = if (active) suffix else "";
        const size = value.len + unit.len + @intFromBool(rounded);
        const room = space >= size + 2;
        const gap = if (room) cell.w - size - inset else cell.w - 1;
        label(line(cell, left, 0, gap - left - 1), m.src.names[i + 1], .left, style(if (active) ink else gray, bg, active));
        if (room) _ = cell.print(gap, 0, "{s}{s}{s}", .{ if (rounded) "≈" else "", value, unit }, style(color, bg, false));
    }
}

fn margin(m: *const Model, width: usize, height: usize) usize {
    var result: usize = if (width >= 65) 9 else 6;
    var values: Graph.RowTicks = undefined;
    for (Graph.rowTicks(m.axes.?, height, &values)) |v| {
        const n = Number.fit(v, Number.capacity).?;
        result = @max(result, @as(usize, n.len) + 1);
    }
    return @min(result, width / 3);
}

fn ticks(c: Canvas, graph: Canvas, g: *const Graph) void {
    const sx = graph.ox - c.ox;
    const sy = graph.oy - c.oy;
    const s = style(gray, paper, false);
    var last_y: ?usize = null;
    var previous: Number = .{};
    for (g.y_ticks[0..g.ny]) |value| {
        const y = sy + g.row(value);
        if (last_y == y) continue;
        const name = Number.fit(value, sx - 1) orelse continue;
        if (std.mem.eql(u8, previous.text(), name.text())) continue;
        label(line(c, 0, y, sx - 1), name.text(), .right, s);
        previous = name;
        last_y = y;
    }
    var next: usize = 0;
    for (g.x_ticks[0..g.nx]) |value| {
        const name = Number.fit(value, Number.capacity).?;
        const at = sx + g.column(value);
        const start = @min(at -| name.len / 2, c.w - name.len);
        if (start < next) continue;
        _ = c.text(start, sy + graph.h, name.text(), s);
        next = start + name.len + 1;
    }
}

fn status(m: *const Model, c: Canvas) void {
    const s = style(gray, paper, false);
    if (m.positive_x_required) return label(c, "Log X needs positive values", .left, style(Graph.colors[0], paper, true));
    const range = m.drag() orelse m.state.rows;
    var buf: [96]u8 = undefined;
    var note = std.fmt.bufPrint(&buf, "Rows {d}–{d} / {d}", .{ range.first + 1, range.end, m.src.xs.len }) catch unreachable;
    if (ui.width(note) > c.w)
        note = std.fmt.bufPrint(&buf, "Rows {d}–{d}", .{ range.first + 1, range.end }) catch unreachable;
    const tail = if (m.drag() != null) "Release to zoom" else if (m.src.spectrum) "Wavelength (nm)" else "";
    const room = c.w -| (ui.width(note) + 2);
    if (room >= tail.len) label(line(c, 0, 0, room), tail, .left, s);
    const start = if (tail.len > 0) tail.len + 4 else 0;
    const guide = "Drag to zoom   ← → Inspect";
    if (m.drag() == null and room >= start + ui.width(guide)) _ = c.text(start, 0, guide, s);
    label(c, note, .right, if (m.drag() != null) style(aqua, paper, true) else s);
}

fn footer(m: *const Model, c: Canvas, layout: *Model.Layout) void {
    const Entry = struct { command: Model.Command, hint: ui.hints.Item };
    const keys = [_]Entry{
        .{ .command = .x, .hint = .{ .key = "x", .label = if (m.state.x == .log) "Log X" else "Linear X", .priority = 4 } },
        .{ .command = .y, .hint = .{ .key = "y", .label = if (m.state.y == .log) "Log Y" else "Linear Y", .priority = 3 } },
        .{ .command = .fit, .hint = .{ .key = "0", .label = "Fit", .priority = 6 } },
        .{ .command = .undo, .hint = .{ .key = "u", .label = "Undo", .priority = 2 } },
        .{ .command = .redo, .hint = .{ .key = "r", .label = "Redo", .priority = 1 } },
        .{ .command = .export_row, .hint = .{ .key = if (m.src.spectrum) "" else "e", .label = "Row", .priority = 10 } },
        .{ .command = .export_rows, .hint = .{ .key = "Enter", .label = if (m.src.spectrum) "Rows" else "Range", .priority = if (m.src.spectrum) 5 else 9 } },
        .{ .command = .keys, .hint = .{ .key = "?", .label = "Keys", .compact = if (m.src.spectrum) null else "", .priority = 8 } },
        .{ .command = .quit, .hint = .{ .key = "q", .label = "Quit", .priority = 7 } },
    };
    var items: [keys.len]ui.hints.Item = undefined;
    var opts = ui.hints.Options{ .key = style(aqua, panel, true), .label = style(ink, panel, false) };
    for (keys, 0..) |k, i| {
        items[i] = k.hint;
        if (m.pressed) |hit| {
            if (hit == .command and hit.command == k.command) opts.pressed = i;
        }
    }
    const spans = ui.hints.draw(c, &items, opts) catch unreachable;
    for (keys, spans.spans()) |k, slot| {
        if (slot.w > 0) layout.buttons.set(k.command, .{ .x = c.ox + slot.x, .y = c.oy, .w = slot.w, .h = 1 });
    }
}

fn help(m: *Model, c: Canvas) void {
    const lines = [_]Text{
        "← →         One sample",
        "Shift ← →   Ten samples",
        "Home End    First / last",
        "+ −         Zoom at cursor",
        "Wheel       Zoom at pointer",
        "Drag        Zoom to range",
        "Double click to zoom in",
        "PgUp PgDn   Pan half a page",
        "0           Fit all rows",
        "u r         Undo / redo",
        "1–4         Isolate a line",
        "a           Show all lines",
        "x y         Toggle log axes",
        "Log X needs all x > 0.",
        "Log Y skips y ≤ 0.",
        "Enter       Export window",
        "e           Export one row",
        "Pipe stdout for raw rows.",
        "Esc         Cancel or fit",
        "q           Exit",
    };
    const body = c.h -| 2;
    m.last_offset = lines.len -| body;
    m.offset = @min(m.offset, m.last_offset);
    label(c, "Plot controls", .center, style(aqua, paper, true));
    const w = @min(c.w, 30);
    for (lines[m.offset..][0..@min(lines.len - m.offset, body)], 0..) |text, i| {
        label(line(c, (c.w - w) / 2, i + 1, w), text, .left, style(ink, paper, false));
    }
    if (c.h >= 2) label(line(c, 0, c.h - 1, c.w), "↑ ↓ Scroll   ? Back", .center, style(gray, paper, false));
}

fn surface(m: *Model, graph: Canvas, frame: ui.app.Frame) ?ui.raster.Surface {
    const metrics = frame.measureImage(graph) orelse return null;
    if (metrics.kind == .cells or frame.mode == .mono or m.axes.?.y == null) return null;
    const w = metrics.raster_w;
    const h = metrics.raster_h;
    if (w < 120 or h < 64) return null;
    const size = w * h * 3;
    m.pixels.ensureTotalCapacityPrecise(m.allocator, size) catch return null;
    m.pixels.items.len = size;
    return ui.raster.Surface.init(w, h, m.pixels.items) catch null;
}

pub fn draw(m: *Model, c: Canvas, frame: ui.app.Frame) void {
    c.clear(style(ink, paper, false));
    if (m.help or c.w < 28 or c.h < 9) {
        m.publish(.{});
        if (m.help) return help(m, c);
        label(c, "Plot", .left, style(ink, paper, true));
        label(line(c, 0, 1, c.w), "Grow to 28 × 9", .left, style(gray, paper, false));
        label(line(c, 0, 2, c.w), "q Quit   ? Keys", .left, style(gray, paper, false));
        return;
    }
    var layout = Model.Layout{};
    const spacious = c.h >= 17;
    const plan = Legend.plan(m, c.w);
    const legend_h = (m.src.count + plan.columns - 1) / plan.columns;
    const top = if (spacious) @as(usize, 2) else 1;
    const start = top + legend_h + @intFromBool(spacious);
    const bottom: usize = if (spacious) 5 else 2;
    const height = c.h - start - bottom;
    const gutter = margin(m, c.w, height);
    const chart = c.view(.{ .x = gutter, .y = start, .w = c.w - gutter - 1, .h = height });
    const image = surface(m, chart, frame);
    const g = if (image) |s| Graph.init(chart, m.axes.?, s.w, s.h) else Graph.init(chart, m.axes.?, chart.w * 2, chart.h * 4);
    layout.graph = g.map;
    layout.axes = g.axes;
    // Resize may roll back a pending drag. Reconcile the cursor before
    // drawing even the first numeric readout, then publish button targets.
    m.publish(layout);
    heading(m, c);
    legend(m, c.view(.{ .y = top, .w = c.w, .h = legend_h }), plan, &m.layout);
    const bar = line(c, 0, c.h - 1, c.w);
    bar.clear(style(ink, panel, false));
    footer(m, line(bar, 1, 0, c.w - 2), &m.layout);
    if (image) |s| {
        g.rgb(m, s.canvas());
        frame.image(chart, s.image(), .{ .fit = .stretch });
    } else if (g.axes.y == null) {
        const note = if (m.state.y == .log) "No positive values" else "No samples";
        label(line(chart, 0, chart.h / 2, chart.w), note, .center, style(gray, paper, false));
    } else {
        g.cells(m, chart, frame.mode == .mono);
    }
    if (m.positive_x_required and !spacious)
        label(line(c, 0, c.h - 2, c.w), "Log X needs positive values", .center, style(Graph.colors[0], paper, true))
    else
        ticks(c, chart, &g);
    if (spacious) status(m, line(c, 1, c.h - 3, c.w - 2));
}

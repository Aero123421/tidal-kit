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

fn heading(m: *const Model, c: Canvas) void {
    if (m.positive_x_required and c.h < 17) {
        label(c, "Log X needs positive values", .center, style(Graph.colors[0], paper, true));
        return;
    }
    var buf: [64]u8 = undefined;
    const sample = Number.fit(m.src.xs[m.cursor], Number.capacity).?;
    const readout = if (m.src.spectrum)
        std.fmt.bufPrint(&buf, "{s} nm", .{sample.text()}) catch unreachable
    else
        sample.text();
    const size = readout.len;
    const x = c.w - size - 1;
    _ = c.text(x, 0, readout, style(ink, paper, true));
    const title = if (m.src.spectrum and x >= 26) "Blackbody spectra" else m.src.names[0];
    const title_w = @min(x - 3, @max(22, c.w / 2));
    label(line(c, 1, 0, title_w), title, .left, style(ink, paper, true));
    if (m.src.spectrum and x >= 57) {
        const after = ui.width(title) + 4;
        label(line(c, after, 0, x - after - 2), "Radiance relative to each peak", .left, style(gray, paper, false));
    }
}

fn legend(m: *const Model, c: Canvas, columns: usize, layout: *Model.Layout) void {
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
        const inset: usize = if (cell.w >= 26) 2 else 1;
        const swatch = active and cell.w >= 26;
        cell.put(inset, 0, @intCast('1' + i), key_style);
        if (swatch) _ = cell.text(inset + 2, 0, "─●─", style(color, bg, false));
        const left = inset + @as(usize, if (swatch) 6 else 2);
        const v = m.src.ys[i][m.cursor];
        const suffix: Text = if (m.src.spectrum) "%" else "";
        var num: [32]u8 = undefined;
        const fitted = if (active and !m.src.spectrum) Number.fit(v, cell.w -| (left + inset + 3)) else null;
        const value: Text = if (!active) "off" else if (m.src.spectrum)
            percent(&num, v)
        else if (fitted) |*n|
            n.text()
        else if (!std.math.isFinite(v))
            "gap"
        else
            "?";
        const unit: Text = if (active) suffix else "";
        const size = value.len + unit.len;
        const room = cell.w >= size + left + inset + 3;
        const gap = if (room) cell.w - size - inset else cell.w - 1;
        label(line(cell, left, 0, gap - left - 1), m.src.names[i + 1], .left, style(if (active) ink else gray, bg, active));
        if (room) _ = cell.print(gap, 0, "{s}{s}", .{ value, unit }, style(color, bg, false));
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
    const note = std.fmt.bufPrint(&buf, "Rows {d}–{d} / {d}", .{ range.first + 1, range.end, m.src.xs.len }) catch unreachable;
    const tail = if (m.drag() != null)
        "Release to zoom"
    else if (m.src.spectrum)
        "Wavelength (nm)"
    else
        std.fmt.bufPrint(buf[48..], "Row {d}", .{m.cursor + 1}) catch unreachable;
    const room = c.w -| (ui.width(note) + 2);
    if (room >= ui.width(tail)) label(line(c, 0, 0, room), tail, .left, s);
    if (m.drag() == null and room >= ui.width(tail) + 31) {
        const start = ui.width(tail) + 4;
        _ = c.text(start, 0, "Drag to zoom   ← → Inspect", s);
    }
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
        .{ .command = .export_rows, .hint = .{ .key = "Enter", .label = "Rows", .priority = 5 } },
        .{ .command = .keys, .hint = .{ .key = "?", .label = "Keys", .priority = 8 } },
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
    // Reserve " 1 2856 K 5.67e-5% " even at the peak. Moving the cursor
    // must not wrap the legend or shift the graph under the pointer.
    const slot: usize = if (m.src.spectrum) 19 else 15;
    const cols = @min(m.src.count, @max(1, c.w / slot));
    const legend_h = (m.src.count + cols - 1) / cols;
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
    legend(m, c.view(.{ .y = top, .w = c.w, .h = legend_h }), cols, &m.layout);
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
    ticks(c, chart, &g);
    if (spacious) status(m, line(c, 1, c.h - 3, c.w - 2));
}

//! All labels are terminal cells. Only the sun path uses optional pixels.
const std = @import("std");
const ui = @import("tidal");
const View = @import("sheet_view.zig");
const Table = @import("sheet_table.zig");
const sun = @import("sheet_sun.zig");
const Canvas = ui.Canvas;
const Text = []const u8;
const label = ui.widgets.label;
pub const max_width = 172;
const bg = 0x101523;
const paper = 0xf6f5ee;
const muted = 0xacbbd2;
const amber = 0xffcd81;
const mint = 0x97e4db;
const band = 0x1f2b40;
const theme = ui.widgets.Theme{
    .bg = bg,
    .fg = paper,
    .muted = muted,
    .edge = 0x334156,
    .accent = amber,
    .selected = band,
};

fn style(fg: u32, background: u32, bold: bool) ui.Style {
    return .{ .fg = fg, .bg = background, .attrs = .{ .bold = bold } };
}

fn line(c: Canvas, x: usize, y: usize) Canvas {
    return c.view(.{ .x = x, .y = y, .w = c.w -| x, .h = 1 });
}

fn fmt(buf: []u8, comptime pattern: Text, values: anytype) Text {
    return std.fmt.bufPrint(buf, pattern, values) catch "…";
}

// Distinguish valid multiline fields from damaged text in a one-line view.
// Never touch the borrowed value or scan beyond the visible prefix.
fn preview(self: *View, text: Text) Text {
    const buf = &self.storage.preview;
    const start = std.mem.indexOfAny(u8, text[0..@min(text.len, buf.len)], "\r\n\t") orelse return text;
    @memcpy(buf[0..start], text[0..start]);
    var pos = start;
    var i = start;
    while (i < text.len and pos + 3 <= buf.len) : (i += 1) {
        const b = text[i];
        if (b == '\r' or b == '\n' or b == '\t') {
            if (b == '\r' and i + 1 < text.len and text[i + 1] == '\n') i += 1;
            @memcpy(buf[pos..][0..3], if (b == '\t') "⇥" else "↵");
            pos += 3;
        } else {
            buf[pos] = b;
            pos += 1;
        }
    }
    return buf[0..pos];
}

fn textCell(self: *View, row: ?usize, col: usize) Text {
    const scratch = &self.storage.cell;
    const value = if (row) |i| self.table.value(i, col, scratch) orelse "" else self.table.heading(col, scratch);
    return preview(self, value);
}

pub fn heat(hours: f32) u32 {
    return ui.color.ramp(&.{ 0x272543, 0x384977, 0x39738d, 0x74b6bc, 0xede3a2, 0xffbb68, 0xfa8a52 }, hours / 24);
}

fn keyStyle() ui.Style {
    return style(amber, bg, true);
}

fn heatmap(self: *View, c: Canvas, frame: ui.app.Frame) void {
    const g = &self.grid;
    // Repeat one pattern of widths. Every consecutive window has
    // the same total, so panning never exposes half a trailing month.
    const bar: usize = @intFromBool(c.h <= g.rows and c.w >= 3);
    const available = c.w - bar;
    if (!self.manual and self.fitted != available) {
        const first = std.math.clamp(available / 3, 8, 15);
        const budget = available -| first;
        const count = std.math.clamp(budget / 6, 1, 12);
        const room = budget -| count;
        if (g.width(0).? != first) _ = g.setWidth(0, first);
        for (0..12) |j| {
            const w = std.math.clamp(room * (j + 1) / count - room * j / count, 4, 12);
            if (g.width(j + 1).? != w) _ = g.setWidth(j + 1, w);
        }
        self.fitted = available;
    }
    const f = g.begin(ui.data.area(c));
    const range = g.selection();
    const head = f.header.h;
    if (head != 0) line(c, 0, 0).clear(style(muted, band, true));
    for (f.spans) |span| {
        const col = span.column;
        const x = span.x - c.ox;
        const location = col == 0;
        if (head != 0) {
            const slot = line(c, x, 0).view(.{ .w = span.width, .h = 1 });
            const current = col == g.cursor.column;
            const sorted = if (g.sort) |s| s.column == col else false;
            var st = style(if (current or sorted) amber else paper, band, true);
            st.attrs.underline = current;
            const pad: usize = @intFromBool(location and span.width > 5) * @as(usize, 2);
            const width = span.width -| (pad + @as(usize, @intFromBool(sorted)));
            label(slot.view(.{ .x = pad, .w = width, .h = 1 }), if (location) "Location" else sun.months[col - 1], if (location) .left else .center, st);
            if (sorted) slot.put(span.width - 1, 0, if (g.sort.?.descending) '↓' else '↑', st);
            if (span.separator) |at| c.put(at - c.ox, 0, '│', style(0x637692, band, false));
        }
        for (f.first..f.end) |i| {
            const y = head + i - f.first;
            const cell = c.view(.{ .x = x, .y = y, .w = span.width, .h = 1 });
            const active = i == g.cursor.row;
            const selected = range.contains(i, col);
            const text = textCell(self, i, col);
            var st = style(if (active) amber else paper, if (active) band else bg, active);
            if (!location) {
                const num = std.fmt.parseFloat(f32, text) catch unreachable;
                const color = heat(num);
                st = style(ui.color.ink(color, 0x020510, 0xffffff, frame.mode), color, false);
                if (span.separator) |at| {
                    const next = if (col < 12) heat(std.fmt.parseFloat(f32, textCell(self, i, col + 1)) catch unreachable) else color;
                    c.put(at - c.ox, y, ' ', style(0, ui.mix(color, next, 0.5), false));
                }
            }
            if (selected) {
                st.attrs.underline = true;
                st.attrs.bold = true;
                if (active and col == g.cursor.column) {
                    st = style(if (location) amber else 0x0b0d18, if (location) bg else 0xffedba, true);
                    st.attrs.reverse = true;
                }
            }
            cell.clear(st);
            if (location and cell.w > 3) {
                if (active) cell.put(0, 0, '›', st);
                label(line(cell, 2, 0), text, .left, st);
            } else label(cell, text, .center, st);
        }
    }
    if (f.track.w != 0) ui.widgets.scrollbar(c.view(.{ .y = head, .w = c.w, .h = f.body.h }), g.rows, f.first, theme);
    if (!g.commit(f.ticket)) unreachable;
}

fn solar(self: *View, c: Canvas, frame: ui.app.Frame) void {
    const row = self.table.order.source(self.grid.cursor.row) - 1;
    const site = sun.sites[row];
    const month = self.grid.cursor.column -| 1;
    const day = sun.Day.at(site.latitude, month);
    const minutes: usize = @intFromFloat(@round(day.hours() * 60));
    const rise = (1440 - minutes) / 2;
    const set = rise + minutes;
    var tmp: [128]u8 = undefined;
    if (c.h < 5) {
        const args = .{ site.name, sun.months[month], minutes / 60, minutes % 60 };
        const full = fmt(&tmp, "Daylight   {s}   15 {s}   {d}h {d:0>2}m", args);
        if (ui.width(full) <= c.w) return label(c, full, .left, keyStyle());
        const short = fmt(&tmp, "{s}  15 {s}  {d}h {d:0>2}m", args);
        if (ui.width(short) <= c.w) return label(c, short, .left, keyStyle());
        label(c, fmt(&tmp, "{d}h {d:0>2}m  {s}", .{ minutes / 60, minutes % 60, sun.months[month] }), .left, keyStyle());
        return;
    }
    const plot_x: usize = if (c.w >= 62) 31 else 0;
    const info = c.view(.{ .w = if (plot_x > 0) plot_x else c.w, .h = c.h });
    label(line(info, 1, 0), "Daylight by latitude", .left, keyStyle());
    label(line(info, 1, 1), fmt(&tmp, "{s}  {d:.2}°{s}", .{ site.name, @abs(site.latitude), if (site.latitude < 0) "S" else "N" }), .left, style(paper, bg, true));
    label(line(info, 1, 3), fmt(&tmp, "15 {s}     {d} h {d:0>2} min", .{ sun.months[month], minutes / 60, minutes % 60 }), .left, style(mint, bg, true));
    const crossings = if (minutes == 0) "Polar night" else if (minutes == 1440) "Midnight sun" else fmt(&tmp, "Rise {d:0>2}:{d:0>2}   Set {d:0>2}:{d:0>2}", .{ rise / 60, rise % 60, set / 60, set % 60 });
    label(line(info, 1, 4), crossings, .left, style(muted, bg, false));
    if (plot_x == 0) return;
    const chart = c.view(.{ .x = plot_x, .w = c.w - plot_x, .h = c.h - 1 });
    self.sky.draw(day, chart, frame) catch {
        label(line(chart, 0, 0), "Sun path unavailable", .center, style(muted, bg, false));
        return;
    };
    const axis = line(c, plot_x, c.h - 1);
    const st = style(muted, bg, false);
    _ = axis.text(0, 0, "00", st);
    _ = axis.text(axis.w / 4 - 1, 0, "06", st);
    _ = axis.text(axis.w * 3 / 4 - 1, 0, "18", st);
    _ = axis.text(axis.w - 2, 0, "24", st);
    label(axis, if (axis.w >= 36) "solar noon" else "12", .center, st);
}

fn title(self: *View, c: Canvas) void {
    var tmp: [96]u8 = undefined;
    const args = .{ if (self.table.delimiter == ',') "CSV" else "TSV", self.grid.rows, self.grid.columns };
    const prefix = fmt(&tmp, " {s}   {d} rows   {d} columns    ", args);
    if (prefix.len > c.w) return label(c, fmt(&tmp, "{s}  {d} × {d}", args), .left, keyStyle());
    const start = c.text(0, 0, prefix, keyStyle());
    label(line(c, start, 0), self.options.name, .left, style(muted, bg, false));
}

fn status(self: *View, c: Canvas) void {
    const g = &self.grid;
    var tmp: [160]u8 = undefined;
    if (self.notice.len != 0) return label(c, self.notice, .left, keyStyle());
    if (self.pending != null) return label(c, "Sorting…   Esc cancels", .left, keyStyle());
    if (g.rows == 0) return label(c, "Header only", .left, keyStyle());
    const selection = g.selection();
    const count = (selection.row_end - selection.row_start) * (selection.column_end - selection.column_start);
    var a: [16]u8 = undefined;
    var b: [16]u8 = undefined;
    const start = Table.address(g.anchor, &a);
    const end = Table.address(g.cursor, &b);
    if (count > 1) {
        const range = fmt(&tmp, "{s}:{s}   {d} cells", .{ start, end, count });
        if (range.len > c.w) return label(c, fmt(&tmp, "{s}:{s}", .{ start, end }), .left, keyStyle());
        const x = c.text(0, 0, range, keyStyle()) + 3;
        if (self.table.stats(selection)) |st| {
            if (st.count != 0) {
                const avg = st.sum / @as(f64, @floatFromInt(st.count));
                const room = c.w -| x;
                var stats = fmt(&tmp, "{d} numbers   sum {d:.2}   mean {d:.2}   min {d:.2}   max {d:.2}", .{ st.count, st.sum, avg, st.low, st.high });
                if (stats.len > room) stats = fmt(&tmp, "sum {d:.2}  mean {d:.2}", .{ st.sum, avg });
                if (stats.len > room) stats = fmt(&tmp, "sum {d:.2}", .{st.sum});
                if (stats.len <= room) label(line(c, x, 0), stats, .left, style(mint, bg, false));
            }
        }
        return;
    }
    if (self.options.sample) {
        const description = if (c.w >= end.len + "   Day length in hours".len) "   Day length in hours" else if (c.w >= end.len + 7) "  Hours" else "";
        _ = c.text(0, 0, fmt(&tmp, "{s}{s}", .{ end, description }), keyStyle());
        if (c.w >= 58) {
            const n = @min(32, c.w - 40);
            const x = c.w - n - 9;
            _ = c.text(x, 0, "0 h", style(muted, bg, false));
            for (0..n) |i| {
                const shade = heat(24 * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n - 1)));
                c.put(x + i + 4, 0, '━', style(shade, bg, true));
            }
            _ = c.text(c.w - 4, 0, "24 h", style(muted, bg, false));
        }
        return;
    }
    const prefix = fmt(&tmp, "{s}   record {d}   ", .{ end, self.table.order.source(g.cursor.row) + 1 });
    const x = if (prefix.len + 4 <= c.w) c.text(0, 0, prefix, keyStyle()) else c.text(0, 0, end, keyStyle()) + 2;
    const value = self.table.value(g.cursor.row, g.cursor.column, &self.storage.cell);
    label(line(c, x, 0), if (value) |s| if (s.len != 0) preview(self, s) else "(empty)" else "(missing)", .left, style(paper, bg, false));
}

fn footer(self: *View, c: Canvas) void {
    // On one line, leave two thirds for the address and value preview.
    const shared = c.h == 1;
    const room = if (shared) (c.w + 2) / 3 else c.w;
    const action = if (self.options.emit) "Enter export" else "Enter inspect";
    var tmp: [144]u8 = undefined;
    const wide = fmt(&tmp, "Arrows move   Shift range   g go to   s sort   +/- width   {s}   ? help   q quit", .{action});
    const rows = [_]Text{
        wide,
        if (self.options.emit) "Shift range   g go to   s sort   Enter export   ? help   q quit" else "Shift range   g go to   s sort   Enter inspect   ? help   q quit",
        if (self.options.emit) "Shift range   s sort   Enter export   ? help   q quit" else "Shift range   s sort   Enter inspect   ? help   q quit",
        if (self.options.emit) "Enter export  ? help  q quit" else "Enter inspect  ? help  q quit",
    };
    // Enter and Go to require a row in a settled display order.
    const columns = [_]Text{ "←→ column   +/- width   ? help   q quit", "+/- width  ? help  q quit" };
    const options: []const Text = if (self.grid.rows == 0 or self.pending != null) &columns else &rows;
    const keys: Text = for (options) |s| {
        if (ui.width(s) <= room) break s;
    } else if (room >= 14) "? help  q quit" else if (room >= 6) "q quit" else "q";
    const x = if (shared) c.w - ui.width(keys) else 0;
    const width = if (shared) x -| 1 else c.w;
    if (width != 0) status(self, c.view(.{ .w = width, .h = 1 }));
    label(line(c, x, c.h - 1), keys, .left, style(muted, bg, false));
}

const help =
    \\Arrows             Move one cell
    \\Shift + arrows     Extend the selection
    \\Home / End         First / last row
    \\Page Up / Down     Move a page
    \\Ctrl + Left/Right  First / last column
    \\Ctrl + Home/End    Opposite corners
    \\g                  Go to B2 or select B2:D8
    \\s                  Sort the active column
    \\r                  Restore file order
    \\f                  Toggle the first pinned column
    \\- / +              Narrow / widen the column
    \\Space              Inspect the cell
    \\Esc                Cancel, then quit
    \\q                  Quit without output
    \\
    \\Click a heading to sort. Drag its divider to resize.
    \\Drag through cells to select. Esc cancels a drag.
    \\Numbers use finite decimals. Blank fields sort last.
    \\The first data cell is A1. A header has no row number.
    \\The sample estimates daylight on a level horizon.
;

fn modal(self: *View, c: Canvas) void {
    const help_visible = self.mode == .help;
    const current = self.grid.cursor;
    var tmp: [96]u8 = undefined;
    var addr: [16]u8 = undefined;
    const source = if (help_visible) null else self.table.data.cell(self.table.order.source(current.row), current.column);
    const heading = if (help_visible) "Sheet controls" else if (c.w >= 48)
        fmt(&tmp, "{s}    {s}    Tab switches view", .{ Table.address(current, &addr), if (self.raw) "CSV spelling" else "Value" })
    else
        fmt(&tmp, "{s}  {s}", .{ Table.address(current, &addr), if (self.raw) "Raw  Tab value" else "Value  Tab raw" });
    const text = if (help_visible) help else if (source) |field| blk: {
        const bytes = if (self.raw) field.raw() else field.value(&self.storage.cell) catch unreachable;
        break :blk if (bytes.len == 0) "(empty)" else bytes;
    } else "(missing)";
    const frame = c.view(.{ .x = (c.w -| 82) / 2, .w = @min(82, c.w), .h = c.h });
    const header: usize = @intFromBool(c.h >= 2);
    const foot: usize = @intFromBool(c.h >= 3);
    if (header != 0) label(line(frame, 0, 0), heading, .left, keyStyle());
    const pane = frame.view(.{ .y = header, .w = frame.w - @as(usize, @intFromBool(frame.w >= 4)), .h = c.h - header - foot });
    const body = ui.widgets.WrappedText{ .text = text, .wrap = if (help_visible) .word else .glyph };
    self.line_count = body.height(pane.w, std.math.maxInt(usize));
    self.screen_rows = pane.h;
    self.scroll.fit(self.line_count, pane.h);
    _ = body.draw(pane, self.scroll.first, theme.normal());
    if (frame.w >= 4) ui.widgets.scrollbar(frame.view(.{ .w = frame.w, .h = pane.h, .y = header }), self.line_count, self.scroll.first, theme);
    if (foot != 0) {
        const hint = if (frame.w >= 39) "Esc back    ↑↓ scroll    PgUp/PgDn page" else if (frame.w >= 19) "Esc back  ↑↓ scroll" else "Esc  ↑↓";
        label(line(frame, 0, frame.h - 1), hint, .left, style(muted, bg, false));
    }
}

pub fn draw(self: *View, c: Canvas, frame: ui.app.Frame) void {
    c.clear(theme.normal());
    if (c.w == 0 or c.h == 0) return;
    if (self.mode == .details or self.mode == .help) return modal(self, c);
    const narrow = c.w < 64;
    const margin: usize = @intFromBool(c.w >= 24);
    const inner = c.view(c.bounds().inset(@max(margin, (c.w -| max_width) / 2), 0));
    const bottom: usize = if (c.h >= 6) 2 else @intFromBool(c.h >= 2);
    const top: usize = if (self.options.sample and !narrow and c.h >= 16) 6 else @intFromBool(c.h >= 5);
    const mid = inner.view(.{ .y = top, .w = inner.w, .h = c.h - top - bottom });
    if (top != 0) {
        const area = inner.view(.{ .w = inner.w, .h = top });
        if (self.options.sample) solar(self, area, frame) else title(self, area);
    }
    if (self.options.sample) {
        heatmap(self, mid, frame);
    } else {
        _ = self.grid.draw(mid, .{ .theme = theme, .focused = self.mode == .grid }, self, textCell);
    }
    if (self.mode == .location) {
        if (self.notice.len != 0 and c.h >= 2) {
            const message = line(inner, 0, c.h - 2);
            message.clear(theme.normal());
            label(message, self.notice, .left, keyStyle());
        }
        const prompt = line(inner, 0, c.h - 1);
        prompt.clear(theme.normal());
        if (self.notice.len != 0 and c.h == 1) return label(prompt, self.notice, .left, keyStyle());
        const x = if (inner.w > 15) prompt.text(0, 0, "Go to  ", keyStyle()) else 0;
        self.prompt.draw(line(prompt, x, 0), "B2 or B2:D8", true, theme);
    } else if (bottom != 0) footer(self, inner.view(.{ .y = c.h - bottom, .w = inner.w, .h = bottom }));
}

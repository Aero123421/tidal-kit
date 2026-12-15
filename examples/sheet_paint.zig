//! All labels are terminal cells. Only the sun path uses optional pixels.
const std = @import("std");
const ui = @import("tidal");
const View = @import("sheet_view.zig");
const Table = @import("sheet_table.zig");
const find = @import("sheet_find_paint.zig");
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
    const value = if (row) |i| self.table.value(i, col, scratch) orelse return "—" else self.table.heading(col, scratch);
    if (value.len == 0) return "\"\"";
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
    const focused = frame.focused and (self.mode == .grid or self.mode == .results);
    const head = f.header.h;
    if (head != 0) line(c, 0, 0).clear(style(muted, band, true));
    for (f.spans) |span| {
        const col = span.column;
        const x = span.x - c.ox;
        const location = col == 0;
        if (head != 0) {
            const slot = line(c, x, 0).view(.{ .w = span.width, .h = 1 });
            const current = focused and col == g.cursor.column;
            const sorted = if (g.sort) |s| s.column == col else false;
            var st = style(if (current or sorted) amber else paper, band, true);
            st.attrs.underline = current;
            const pad: usize = @intFromBool(location and span.width > 5) * @as(usize, 2);
            const name = if (location) "Location" else sun.months[col - 1];
            const alignment: ui.widgets.Align = if (location) .left else .center;
            const heading = line(slot, pad, 0);
            if (sorted) sortedHeading(heading, name, alignment, g.sort.?.descending, st) else label(heading, name, alignment, st);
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
                if (focused and active and col == g.cursor.column) {
                    st = style(if (location) amber else 0x0b0d18, if (location) bg else 0xffedba, true);
                    st.attrs.reverse = true;
                }
            }
            cell.clear(st);
            if (location and cell.w > 3) {
                if (focused and active) cell.put(0, 0, '›', st);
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

fn sortedHeading(cell: Canvas, text: Text, alignment: ui.widgets.Align, descending: bool, st: ui.Style) void {
    if (cell.w == 0) return;
    const run = ui.widgets.fitLabel(text, cell.w - 1, alignment);
    _ = cell.text(run.x, 0, run.text, st);
    const x = run.x + run.cells;
    if (run.clipped) cell.put(x, 0, '…', st);
    cell.put(x + @as(usize, @intFromBool(run.clipped)), 0, if (descending) '↓' else '↑', st);
}

fn records(self: *View, c: Canvas, focused: bool) void {
    const g = &self.grid;
    // Give long names spare cells only after reserving every column.
    // If they cannot all fit, let DataGrid pan at the sampled minima.
    const bar = c.w >= 3 and g.rows > @max(1, c.h -| 1);
    const available = c.w - @as(usize, @intFromBool(bar));
    if (!self.manual and !g.dragging() and self.fitted != available and g.columns <= self.storage.tracks.len) {
        const tracks = self.storage.tracks[0..g.columns];
        const plan = ui.layout.arrange(.{ .w = available, .h = 1 }, .horizontal, 1, tracks) catch unreachable;
        for (tracks, plan.items(), 0..) |track, rect, j| {
            const width = if (plan.fits) rect.w else track.min;
            if (g.width(j).? != width) _ = g.setWidth(j, width);
        }
        self.fitted = available;
    }
    const f = g.draw(c, .{
        .theme = theme,
        .focused = focused,
        .alignments = &self.alignments,
    }, self, textCell);
    // Past the last visible record the table has no pointer targets.
    const used = f.header.h + f.end - f.first;
    c.view(.{ .y = used, .w = c.w, .h = c.h - used }).clear(theme.normal());
    // Keep the arrow next to its heading, even after a manual resize.
    if (g.sort) |order| {
        if (f.header.h == 0) return;
        for (f.spans) |span| {
            if (span.column != order.column) continue;
            const cell = c.view(.{ .x = span.x - c.ox, .w = span.width, .h = 1 });
            var st = style(amber, band, true);
            st.attrs.underline = focused and g.cursor.column == order.column;
            cell.clear(st);
            sortedHeading(cell, textCell(self, null, order.column), self.alignments[order.column], order.descending, st);
        }
    }
}

fn title(self: *View, c: Canvas) void {
    var tmp: [96]u8 = undefined;
    const args = .{ if (self.table.delimiter == ',') "CSV" else "TSV", self.grid.rows, self.grid.columns };
    const full = fmt(&tmp, "{s}   {d} rows   {d} columns", args);
    const shape = if (full.len + 16 <= c.w) full else fmt(&tmp, "{s}  {d} × {d}", args);
    const source = if (std.mem.eql(u8, self.options.name, "-")) "stdin" else self.options.name;
    if (source.len == 0) return label(c, shape, .left, keyStyle());
    const room = if (shape.len + 8 <= c.w) c.w - shape.len - 3 else c.w;
    ui.workspace.middle(c.view(.{ .w = room, .h = 1 }), source, style(paper, bg, true));
    if (room != c.w) label(c, shape, .right, style(muted, bg, false));
}

fn countCells(range: ui.DataGrid.Selection) usize {
    return (range.row_end - range.row_start) * (range.column_end - range.column_start);
}

fn rangeTitle(self: *View, c: Canvas, count: usize, stats: ?Table.Stats) void {
    var a: [16]u8 = undefined;
    var b: [16]u8 = undefined;
    var tmp: [96]u8 = undefined;
    const address = fmt(&tmp, "{s}:{s}", .{ Table.address(self.grid.anchor, &a), Table.address(self.grid.cursor, &b) });
    if (address.len > c.w) return label(c, address, .left, keyStyle());
    var x = c.text(0, 0, address, keyStyle());
    const cells = fmt(&tmp, "   {d} cells", .{count});
    if (cells.len + x > c.w) return;
    x += c.text(x, 0, cells, keyStyle());
    const st = stats orelse return;
    const counts = [_]usize{ st.count, st.empty, st.missing, count - st.count - st.empty - st.missing };
    for (counts, [_]Text{ "numbers", "empty", "missing", "text" }) |n, category| {
        if (n == 0) continue;
        const word = if (n == 1 and std.mem.eql(u8, category, "numbers")) "number" else category;
        const item = fmt(&tmp, "   {d} {s}", .{ n, word });
        if (x + item.len > c.w) break;
        x += c.text(x, 0, item, style(muted, bg, false));
    }
}

fn statistic(buf: []u8, value: f64) Text {
    // Avoid turning a tiny nonzero measurement into a displayed zero.
    return if (@abs(value) >= 1e10 or (value != 0 and @abs(value) < 0.01))
        fmt(buf, "{e:.3}", .{value})
    else
        fmt(buf, "{d:.2}", .{value});
}

fn summary(c: Canvas, stats: ?Table.Stats) void {
    const st = stats orelse return label(c, "Totals unavailable", .left, style(muted, bg, false));
    if (st.count == 0) return label(c, "No numeric values", .left, style(muted, bg, false));
    const values = [_]f64{ st.sum, st.sum / @as(f64, @floatFromInt(st.count)), st.low, st.high };
    var x: usize = 0;
    for ([_]Text{ "sum", "mean", "min", "max" }, values) |name, number| {
        var tmp: [32]u8 = undefined;
        const value = statistic(&tmp, number);
        if (x + name.len + 1 + value.len > c.w) {
            if (x == 0) label(c, value, .left, keyStyle());
            break;
        }
        x += c.text(x, 0, name, style(muted, bg, false)) + 1;
        x += c.text(x, 0, value, style(mint, bg, true)) + 2;
    }
}

fn status(self: *View, c: Canvas, range: bool, stats: ?Table.Stats) void {
    const g = &self.grid;
    var tmp: [96]u8 = undefined;
    if (self.notice.len != 0) return label(c, self.notice, .left, keyStyle());
    if (self.pending != null) return label(c, "Sorting…   Esc cancels", .left, keyStyle());
    if (g.rows == 0) return label(c, "Header only", .left, keyStyle());
    if (range) return summary(c, stats);
    var b: [16]u8 = undefined;
    const end = Table.address(g.cursor, &b);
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
    var x = c.text(0, 0, end, keyStyle()) + 2;
    // Leave room for both the field name and a useful value on narrow screens.
    if (c.w >= x + 11) {
        const name = textCell(self, null, g.cursor.column);
        const run = ui.widgets.fitLabel(name, @min(30, (c.w - x) / 3), .left);
        const span = run.cells + @as(usize, @intFromBool(run.clipped));
        label(c.view(.{ .x = x, .w = span, .h = 1 }), name, .left, style(muted, bg, false));
        x += span + 2;
    }
    const value = self.table.value(g.cursor.row, g.cursor.column, &self.storage.cell);
    const text = if (value) |s| if (s.len != 0) preview(self, s) else "(empty)" else "(missing)";
    const record = fmt(&tmp, "record {d}", .{self.table.order.source(g.cursor.row) + 1});
    const available = c.w -| x;
    const run = ui.widgets.fitLabel(text, available, .left);
    const show_record = available >= record.len + 3 + (if (run.clipped) @as(usize, 32) else run.cells);
    const room = if (show_record) available - record.len - 3 else available;
    label(c.view(.{ .x = x, .w = room, .h = 1 }), text, .left, style(paper, bg, true));
    if (show_record) label(c, record, .right, style(muted, bg, false));
}

fn legend(self: *View, c: Canvas) void {
    const Action = View.Footer.Action;
    var items: [12]Action = undefined;
    var n: usize = 0;
    const modal_view = self.mode == .details or self.mode == .help;
    if (modal_view) {
        items[n] = .{ .id = .back, .key = "Esc", .label = "Close", .compact = "", .priority = 10 };
        n += 1;
        if (self.mode == .details) {
            items[n] = .{ .id = .toggle, .key = "Tab", .label = if (self.raw) "Value" else "Raw", .priority = 9 };
            n += 1;
        }
        if (self.line_count > self.screen_rows) {
            if (self.preview.hit != null and self.preview.top_byte != null) {
                items[n] = .{ .id = .match, .key = "m", .label = "Match", .priority = 8 };
                n += 1;
            }
            items[n] = .{ .key = "↑↓", .label = "Scroll" };
            items[n + 1] = .{ .key = "PgUp/PgDn", .label = "Page" };
            n += 2;
        }
    } else {
        if (self.grid.rows != 0 and self.pending == null and c.w >= 21) {
            items[n] = .{ .id = .enter, .key = "Enter", .label = if (self.options.emit) "Export" else "Inspect", .priority = 9 };
            n += 1;
            if (c.w >= 66) {
                items[n] = .{ .key = "Shift", .label = "Range", .priority = 4 };
                n += 1;
            }
            items[n] = .{ .id = .go, .key = "g", .label = "Go to", .priority = 6 };
            items[n + 1] = .{ .id = .sort, .key = "s", .label = "Sort", .priority = 5 };
            n += 2;
            if (self.options.emit) {
                items[n] = .{ .id = .inspect, .key = "Space", .label = "Inspect", .priority = 7 };
                n += 1;
            }
            items[n] = .{ .id = .find, .key = "/", .label = "Find", .priority = if (c.w >= 42) 7 else 5 };
            n += 1;
            if (self.grid.sort != null) {
                items[n] = .{ .id = .restore, .key = "r", .label = "Restore", .priority = 3 };
                n += 1;
            }
        } else if (self.pending != null) {
            items[n] = .{ .id = .back, .key = "Esc", .label = "Cancel", .compact = "", .priority = 9 };
            n += 1;
        }
        if (c.w >= 70 or self.grid.rows == 0 or self.pending != null) {
            items[n] = .{ .key = "+/-", .label = "Width", .priority = 2 };
            n += 1;
            if (self.grid.columns > 1 and c.w >= 44) {
                items[n] = .{ .id = .freeze, .key = "f", .label = if (self.grid.frozen == 0) "Pin" else "Unpin" };
                n += 1;
            }
        }
    }
    const trailing = n;
    if (!modal_view) {
        if (c.w >= 8) {
            items[n] = .{ .id = .help, .key = "?", .label = "Help", .compact = if (c.w < 40) "" else null, .priority = 8 };
            n += 1;
        }
        items[n] = .{ .id = .quit, .key = "q", .label = "Quit", .compact = if (c.w < 6) "" else null, .priority = 10 };
        n += 1;
    }
    const layout = self.footer.draw(c, items[0..n], .{
        .theme = theme,
        .primary = if (trailing != 0) 0 else null,
        .trailing = if (modal_view) null else trailing,
        .padding = if (c.w < 30) 0 else 1,
        .gap = if (c.w < 48) 2 else 1,
    }) catch unreachable;
    if (self.mode == .grid and self.options.emit and items[0].id == .enter) {
        const slot = layout.slots[0];
        self.export_visible = slot.key.w == "Enter".len and slot.label.w == "Export".len and !slot.disabled;
    }
}

fn footer(self: *View, c: Canvas, count: usize, stats: ?Table.Stats, top: usize, bottom: usize) void {
    const shared = bottom == 1;
    const room = if (shared) @min(c.w, if (c.w < 12) @as(usize, 1) else @max(6, (c.w + 2) / 3)) else c.w;
    const x = c.w - room;
    const width = if (shared) x -| 1 else c.w;
    if (width != 0) {
        // Keep totals next to the data on short sheets. Leave the shortcut
        // bar at the bottom and the grid's drag geometry undisturbed.
        const last = c.h - bottom;
        const y = if (!shared and count > 1) @min(last, top + 1 + self.grid.rows) else last;
        const info = c.view(.{ .y = y, .w = width, .h = 1 });
        if (count > 1 and top == 0) rangeTitle(self, info, count, stats) else status(self, info, count > 1, stats);
    }
    legend(self, line(c, x, c.h - 1));
}

const help_keys =
    \\/                  Find text in data cells
    \\n / N              Next / previous matching cell
    \\Enter in results   Select without exporting
    \\Esc in results     Restore the previous selection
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
    \\Esc                Cancel, then quit
    \\q                  Quit without output
    \\
    \\Click a heading to sort. Drag its divider to resize.
    \\Drag through cells to select. Esc cancels a drag.
    \\Integer columns sort exactly. Blanks sort last.
    \\Range statistics use 64-bit floating point.
    \\The first data cell is A1. A header has no row number.
    \\"" means an empty field. A dash — marks a missing field.
;

fn detailTitle(self: *View, c: Canvas) void {
    const current = self.grid.cursor;
    var tmp: [96]u8 = undefined;
    var addr: [16]u8 = undefined;
    const address = Table.address(current, &addr);
    const spelling = if (self.table.delimiter == ',') "CSV spelling" else "TSV spelling";
    const secondary = style(muted, bg, false);
    if (self.options.sample and current.column != 0) {
        // The generated table has a known row key, even after a sort.
        const city = textCell(self, current.row, 0);
        const month = sun.months[current.column - 1];
        const name = fmt(&tmp, "{s}  {s}  {s}", .{ address, city, month });
        const width = ui.width(name);
        if (width <= c.w) {
            label(c, name, .left, keyStyle());
            if (self.raw and c.w >= width + 5)
                label(line(c, width + 2, 0), if (c.w >= width + 2 + spelling.len) spelling else "Raw", .left, secondary);
        } else {
            label(c, fmt(&tmp, "{s} {s} {s}", .{ address, month, city }), .left, keyStyle());
        }
        return;
    }
    // Arbitrary CSV files need not have a unique first column. Prefer the
    // source record number when the field name leaves enough room.
    const heading = fmt(&tmp, "{s}  {s}", .{ address, if (self.raw) spelling else "Value" });
    label(c, heading, .left, keyStyle());
    const field = line(c, heading.len + 3, 0);
    const name = textCell(self, null, current.column);
    label(field, name, .left, secondary);
    if (!self.options.sample and field.w >= 11) {
        const record = fmt(&tmp, "record {d}", .{self.table.order.source(current.row) + 1});
        if (!ui.widgets.fitLabel(name, field.w -| (record.len + 2), .left).clipped)
            label(field, record, .right, secondary);
    }
}

fn helpText(self: *const View) Text {
    const results =
        \\Enter  Select this cell
        \\Space  Read full cell
        \\/      Edit search
        \\Esc    Restore range
        \\n / N  Next or previous
        \\q      Quit
        \\
        \\Move to another cell to leave the results.
        \\In a long value, press m to return to the match.
    ;
    if (self.search.hits != null) return results;
    const enter = "Enter              Inspect the cell\n";
    const pipe = "Enter              Export the selection\n";
    const common = "Space              Inspect the cell\n" ++ help_keys;
    return if (self.options.emit) pipe ++ common else enter ++ common;
}

fn detailText(self: *View) Text {
    if (self.preview.document) |*doc| return doc.text;
    const current = self.grid.cursor;
    const field = self.table.data.cell(self.table.order.source(current.row), current.column) orelse return "(missing)";
    const bytes = if (self.raw) field.raw() else field.value(&self.storage.cell) catch unreachable;
    if (bytes.len == 0) return "(empty)";

    const query = if (self.search.hits) |*hits| &hits.query else null;
    const transient = bytes.ptr == self.storage.cell[0..].ptr;
    self.preview.open(self.table.data.allocator, bytes, transient, self.raw, query) catch |err| switch (err) {
        error.OutOfMemory => {},
        // The parser validated the input and limited each decoded
        // field to 64 KiB. Even its raw spelling fits in a Document.
        else => unreachable,
    };
    return bytes;
}

fn drawBody(self: *View, pane: Canvas, text: Text) usize {
    if (self.preview.document != null) {
        if (self.preview.draw(pane, &self.scroll, theme)) |rows| {
            return rows;
        } else |err| switch (err) {
            error.OutOfMemory => {},
            else => unreachable,
        }
    }
    // Help is short. The same allocation-free path can show a field
    // if there is no memory for the row index.
    const body = ui.widgets.WrappedText{ .text = text, .wrap = if (self.mode == .help) .word else .glyph };
    const rows = body.height(pane.w, std.math.maxInt(usize));
    self.scroll.fit(rows, pane.h);
    _ = body.draw(pane, self.scroll.first, theme.normal());
    return rows;
}

fn modal(self: *View, c: Canvas) void {
    const help_visible = self.mode == .help;
    const current = self.grid.cursor;
    const frame = c.view(.{ .x = (c.w -| 82) / 2, .w = @min(82, c.w), .h = c.h });
    const header: usize = @intFromBool(c.h >= 2);
    const foot: usize = @intFromBool(c.h >= 3);
    if (header != 0) {
        const top = line(frame, 0, 0);
        if (help_visible) {
            label(top, if (self.search.hits != null) "Result controls" else "Sheet controls", .left, keyStyle());
        } else detailTitle(self, top);
    }
    const text = if (help_visible) helpText(self) else detailText(self);
    const pane = frame.view(.{ .y = header, .w = frame.w - @as(usize, @intFromBool(frame.w >= 4)), .h = c.h - header - foot });
    self.detail_bounds = ui.data.area(pane);
    self.screen_rows = pane.h;
    self.line_count = drawBody(self, pane, text);
    if (!help_visible and self.options.sample and current.column != 0 and !self.raw and pane.w >= text.len + 2) {
        const units = if (pane.w >= text.len + 6) "hours" else "h";
        label(line(pane, text.len + 1, 0), units, .left, style(muted, bg, false));
    }
    if (frame.w >= 4) ui.widgets.scrollbar(frame.view(.{ .w = frame.w, .h = pane.h, .y = header }), self.line_count, self.scroll.first, theme);
    if (foot != 0) legend(self, line(frame, 0, frame.h - 1)) else self.footer.invalidate();
}

pub fn draw(self: *View, c: Canvas, frame: ui.app.Frame) void {
    c.clear(theme.normal());
    if (c.w == 0 or c.h == 0) return self.footer.invalidate();
    defer if (!frame.focused) {
        self.footer.invalidate();
        self.export_visible = false;
        self.search.shown = false;
    };
    if (self.mode == .details or self.mode == .help) return modal(self, c);
    const narrow = c.w < 64;
    const margin: usize = @intFromBool(c.w >= 24);
    const inner = c.view(c.bounds().inset(@max(margin, (c.w -| max_width) / 2), 0));
    const finding = self.mode == .find or self.mode == .searching or self.mode == .results;
    const bottom: usize = if (c.h >= 6 or (finding and c.h >= 3)) 2 else @intFromBool(c.h >= 2 or finding or self.mode == .location);
    const count = countCells(self.grid.selection());
    const stats = if (count > 1) self.table.stats(self.grid.selection()) else null;
    // Keep the grid stationary for the lifetime of a pointer drag. Once
    // released, a range replaces the single-day chart with its summary.
    const chart = if (self.grid.dragging()) self.grid.published.y == inner.oy + 6 else count <= 1 and !finding;
    const top: usize = if (self.options.sample and chart and !narrow and c.h >= 16) 6 else @intFromBool(c.h >= 5);
    const mid = inner.view(.{ .y = top, .w = inner.w, .h = c.h - top - bottom });
    if (top != 0) {
        const area = inner.view(.{ .w = inner.w, .h = top });
        if (self.mode == .results) {
            find.heading(self, area, theme);
        } else if (count > 1) {
            rangeTitle(self, area, count, stats);
        } else if (self.options.sample) solar(self, area, frame) else title(self, area);
    }
    if (self.options.sample) {
        heatmap(self, mid, frame);
    } else {
        records(self, mid, frame.focused and (self.mode == .grid or self.mode == .results));
    }
    if (finding) return find.footer(self, inner, bottom, frame.focused, theme);
    if (self.mode == .location or bottom == 0) self.footer.invalidate();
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
        self.prompt.draw(line(prompt, x, 0), "B2 or B2:D8", frame.focused, theme);
    } else if (bottom != 0) footer(self, inner, count, stats, top, bottom);
}

//! Paint just the visible file names, histogram buckets and log rows.
const std = @import("std");
const ui = @import("tidal");
const View = @import("log_view.zig");
const Source = @import("log_source.zig");
const Canvas = ui.Canvas;
const Text = []const u8;
const ink = 0x111920;
const rail = 0x19262e;
const sea = 0x233840;
const white = 0xe2ecec;
const dim = 0xa4b8bf;
const teal = 0x8de2d1;
const gold = 0xf7c578;
const coral = 0xff9d8b;
const theme = ui.widgets.Theme{ .bg = rail, .fg = white, .muted = dim, .accent = teal, .edge = 0x4a646d, .selected = sea };
const graph = ui.widgets.Theme{ .bg = ink, .fg = white, .muted = 0x76949b, .accent = white, .edge = 0x45626b, .selected = sea };

fn style(fg: ui.Color, bg: ui.Color, bold: bool) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = bold } };
}

fn row(c: Canvas, y: usize) Canvas {
    return c.view(.{ .y = y, .w = c.w, .h = 1 });
}

fn columns(c: Canvas, x: usize) Canvas {
    return c.view(.{ .x = x, .w = c.w -| x, .h = c.h });
}

fn header(v: *const View, c: Canvas) void {
    c.clear(style(white, sea, false));
    const tag = style(ink, teal, true);
    _ = c.text(0, 0, if (c.w >= 6) " LOGS " else "LOGS", tag);
    const i = v.selected orelse {
        _ = c.text(7, 0, "No matching file", style(white, sea, false));
        return;
    };
    var buf: [64]u8 = undefined;
    const status: Text = if (v.pending)
        "Reading"
    else if (v.document) |doc| blk: {
        if (v.list.selected()) |line| {
            if (v.scroll > 0) break :blk std.fmt.bufPrint(&buf, "L{d} +{d}", .{ line + 1, v.scroll }) catch "";
            break :blk std.fmt.bufPrint(&buf, "L{d}/{d}", .{ line + 1, doc.lines.len }) catch "";
        }
        break :blk "Empty";
    } else "Unreadable";
    const reserved = if (c.w >= 17 + status.len) status.len + 2 else 0;
    if (reserved > 0) _ = c.text(c.w - reserved + 1, 0, status, style(white, sea, true));
    const name = c.view(.{ .x = 8, .w = c.w -| 8 -| reserved, .h = 1 });
    ui.widgets.pathLabel(name, v.picker.labels[i], style(dim, sea, false), style(white, sea, true));
}

fn fileRow(v: *const View, c: Canvas, item: ui.Picker.Row) void {
    const r = v.reports[item.index];
    const fg: ui.Color = if (r) |value| if (value.failure != null or value.errors > 0) coral else if (value.warnings > 0) gold else teal else dim;
    const mark: u21 = if (r) |value| if (value.failure != null) '?' else if (value.errors > 0) '!' else if (value.warnings > 0) '~' else '·' else '…';
    const selected = item.selected;
    const active = selected and v.focus == .files;
    const bg: ui.Color = if (selected) sea else rail;
    var text_style = style(white, bg, selected);
    text_style.attrs.reverse = v.mono and active;
    if (v.mono and selected and !active) text_style.attrs.underline = true;
    if (selected) c.clear(text_style);
    const pad: usize = if (c.w >= 8) 2 else 0;
    if (selected and pad > 0) c.put(0, 0, if (active) '>' else '│', style(teal, bg, true));
    const suffix: usize = if (c.w >= 13) 3 else 0;
    const label = c.view(.{ .x = pad, .w = c.w -| pad -| suffix, .h = 1 });
    ui.widgets.pathLabel(label, item.label, if (selected) text_style else style(dim, bg, false), text_style);
    if (suffix > 0) c.put(c.w - 2, 0, mark, style(fg, bg, true));
}

fn files(v: *View, c: Canvas) void {
    v.files_area = ui.data.area(c);
    c.clear(theme.normal());
    const title: usize = @intFromBool(c.h >= 4 and c.w >= 14);
    if (title != 0) _ = c.print(1, 0, "Files  {d}/{d}", .{ v.picker.count, v.picker.labels.len }, style(if (v.focus == .files) teal else dim, rail, true));
    const totals: usize = if (c.h >= 12 and c.w >= 18) 6 else 0;
    const picker = c.view(.{ .y = title, .w = c.w, .h = c.h -| title -| totals });
    v.picker.drawRows(picker, theme, v.focus == .files and !v.help, @as(*const View, v), fileRow);
    if (totals == 0) return;
    var errors: usize = 0;
    var warnings: usize = 0;
    var lines: usize = 0;
    var failures: usize = 0;
    for (v.reports[0..v.picker.labels.len]) |entry| {
        const item = entry orelse continue;
        errors += item.errors;
        warnings += item.warnings;
        lines += item.lines;
        failures += @intFromBool(item.failure != null);
    }
    const y = c.h - totals;
    c.fill(.{ .x = 1, .y = y, .w = c.w - 2, .h = 1 }, '─', style(theme.edge, rail, false));
    if (failures != 0) {
        _ = c.print(1, y + 1, "{d} unreadable", .{failures}, style(coral, rail, true));
    } else if (v.loaded == v.picker.labels.len) {
        _ = c.text(1, y + 1, "All files", style(white, rail, true));
    } else _ = c.print(1, y + 1, "Read {d}/{d}", .{ v.loaded, v.picker.labels.len }, style(dim, rail, true));
    for ([_]Text{ "Lines", "Errors", "Warnings" }, [_]usize{ lines, errors, warnings }, [_]ui.Color{ white, coral, gold }, 0..) |label, n, fg, j| {
        const line = row(c, y + 2 + j);
        var buf: [32]u8 = undefined;
        const value = std.fmt.bufPrint(&buf, "{d}", .{n}) catch "";
        ui.widgets.label(line.view(.{ .x = 1, .h = 1, .w = c.w -| 3 -| value.len }), label, .left, style(dim, rail, false));
        _ = line.text(c.w - 1 - value.len, 0, value, style(fg, rail, true));
    }
}

fn prefix(w: usize, digits: usize) usize {
    const number = if (w >= digits + 13) digits + 2 else 0;
    return number + if (w >= number + 6) @as(usize, 2) else 0;
}

const Rows = struct {
    v: *const View,
    it: ?ui.data.LineIndex.Iterator = null,
    digits: usize,

    fn paint(self: *@This(), c: Canvas, i: usize, selected: bool) void {
        const v = self.v;
        const doc = v.document.?;
        if (self.it == null) self.it = doc.lines.iterator(i);
        const line = self.it.?.next() orelse return;
        const failed = doc.errors.has(i);
        const warning = doc.warnings.has(i);
        const fg: ui.Color = if (failed) coral else if (warning) gold else white;
        const bg: ui.Color = if (selected) (if (failed) 0x49292d else if (warning) 0x403526 else sea) else ink;
        var s = style(fg, bg, selected);
        s.attrs.reverse = selected and v.mono;
        if (selected) c.clear(s);
        var x: usize = 0;
        if (c.w >= self.digits + 13) {
            var buf: [32]u8 = undefined;
            const number = std.fmt.bufPrint(&buf, "{d}", .{i + 1}) catch "";
            x = self.digits + 1;
            _ = c.text(x - number.len, 0, number, if (selected) s else style(dim, bg, false));
            x += 1;
        }
        if (c.w >= x + 6) {
            c.put(x, 0, if (selected) '>' else if (failed) '!' else if (warning) '~' else ' ', s);
            x += 2;
        }
        const hit = if (v.hits) |*hits| hits.range(i, line) else null;
        var highlight = style(ink, if (selected) teal else 0xbdd9ed, true);
        if (v.mono) {
            highlight.attrs.reverse = !selected;
            highlight.attrs.underline = true;
        }
        if (x != 0 and v.scroll != 0) c.put(x - 1, 0, '‹', style(dim, bg, false));
        const content = columns(c, x);
        _ = ui.ansi.drawLine(content, line, .{
            .ellipsis = content.w >= 5 and (hit == null or hit.?.end != v.scroll + content.w),
            .highlight = if (hit) |h| .{ .start = h.start, .end = h.end, .style = highlight } else null,
            .style = s,
            .scroll = v.scroll,
            .colors = if (!v.ansi or selected or failed or warning or v.mono) .plain else .foreground,
        });
    }
};

fn levels(v: *const View, c: Canvas) void {
    const current = v.list.selection.index;
    const marks = v.marks();
    const e = v.document.?.errors.count();
    const w = v.document.?.warnings.count();
    var err_buf: [32]u8 = undefined;
    var warn_buf: [32]u8 = undefined;
    var pos_buf: [48]u8 = undefined;
    const position = if (marks.has(current))
        std.fmt.bufPrint(&pos_buf, "{d} of {d}", .{ marks.rank(current + 1), marks.count() }) catch unreachable
    else
        "";
    var errors = std.fmt.bufPrint(&err_buf, "{s} {d} error{s}", .{
        if (v.level == .errors) @as(Text, ">") else " ", e, if (e == 1) @as(Text, "") else "s",
    }) catch unreachable;
    var warnings = std.fmt.bufPrint(&warn_buf, "{s} {d} warning{s}", .{
        if (v.level == .warnings) @as(Text, ">") else " ", w, if (w == 1) @as(Text, "") else "s",
    }) catch unreachable;
    if (errors.len + warnings.len + 4 > c.w) {
        errors = std.fmt.bufPrint(&err_buf, "{s}E {d}", .{ if (v.level == .errors) @as(Text, ">") else " ", e }) catch unreachable;
        warnings = std.fmt.bufPrint(&warn_buf, "{s}W {d}", .{ if (v.level == .warnings) @as(Text, ">") else " ", w }) catch unreachable;
    }
    if (errors.len + warnings.len + 4 > c.w) {
        const is_error = v.level == .errors;
        _ = c.text(1, 0, if (is_error) errors else warnings, style(if (is_error) coral else gold, ink, true));
        return;
    }
    _ = c.text(1, 0, errors, style(coral, ink, v.level == .errors));
    _ = c.text(3 + errors.len, 0, warnings, style(gold, ink, v.level == .warnings));
    if (c.w >= errors.len + warnings.len + 6 + position.len)
        _ = c.text(c.w - 1 - position.len, 0, position, style(if (v.focus == .lines) teal else dim, ink, false));
}

fn detail(v: *View, c: Canvas) void {
    v.detail_area = ui.data.area(c);
    v.plot = .{};
    v.file_version = null;
    if (c.w == 0 or c.h == 0) return;
    const i = v.selected orelse {
        ui.widgets.label(row(c, c.h / 2), "No matches   Ctrl+U to clear", .center, graph.normal());
        return;
    };
    const doc = v.document orelse {
        const r = v.reports[i];
        const text = if (v.pending or r == null) "Reading…" else if (r.?.failure) |failure| @errorName(failure) else "Waiting…";
        ui.widgets.label(row(c, c.h / 2), text, .center, style(if (v.pending) dim else coral, ink, true));
        return;
    };
    v.file_version = v.generation;
    if (doc.lines.len == 0) {
        ui.widgets.label(row(c, c.h / 2), "Empty file", .center, graph.normal());
        return;
    }

    var top: usize = 0;
    if (c.h >= 5 and c.w >= 12) {
        levels(v, row(c, 0));
        top += 1;
    }
    if (c.h >= 9 and c.w >= 16 and doc.lines.len > 1) {
        const h: usize = if (c.h >= 17) 5 else 3;
        const chart = c.view(.{ .x = 1, .y = top, .w = c.w - 2, .h = h });
        v.plot = ui.charts.divergingRanges(chart, doc.lines.len, .{
            .theme = graph,
            .up = coral,
            .down = gold,
            .selected = v.list.selected(),
            .monochrome = v.mono,
        }, doc, Source.Document.totals);
        top += h;
    }
    const lines = c.view(.{ .y = top, .w = c.w, .h = c.h - top });
    if (v.center or lines.h != v.list.area.h) {
        v.list.selection.first = v.list.selection.index -| (lines.h / 2);
        v.center = false;
    }
    var rows = Rows{ .v = v, .digits = std.fmt.count("{d}", .{doc.lines.len}) };
    const scroll = lines.w >= 18 and doc.lines.len > lines.h;
    const w = lines.w - @as(usize, @intFromBool(scroll));
    v.fitSearch(w - prefix(w, rows.digits));
    v.list.draw(lines.view(.{ .w = w, .h = lines.h }), &rows, Rows.paint);
    if (scroll) ui.widgets.scrollbar(lines, doc.lines.len, v.list.selection.first, graph);
}

fn best(width: usize, choices: []const Text) Text {
    for (choices) |choice| if (ui.width(choice) <= width) return choice;
    return "";
}

fn findBar(v: *View, c: Canvas) void {
    const bad = v.field.rejected;
    const fg = if (bad) @as(ui.Color, coral) else teal;
    const hint = best(c.w -| 14, if (bad) &.{ "Single line, 512 bytes max", "Invalid query", "Rejected" } else &.{ "Enter search   Esc cancel", "Enter search" });
    const left = best(c.w -| 1, if (bad) &.{ " Retry ", "!" } else &.{ " Find ", "/" });
    _ = c.text(0, 0, left, style(ink, fg, true));
    if (hint.len != 0) _ = c.text(c.w - hint.len - 1, 0, hint, style(fg, sea, true));
    const x = if (c.w >= 14) left.len + 1 else left.len;
    const field = c.view(.{ .x = x, .w = c.w -| x -| (if (hint.len == 0) @as(usize, 0) else hint.len + 2), .h = 1 });
    var t = theme;
    t.bg = sea;
    t.accent = fg;
    v.field.draw(field, "Text in this file", true, t);
}

fn results(v: *const View, c: Canvas) void {
    var buf: [64]u8 = undefined;
    const status: Text = if (v.search_error) |err| @errorName(err) else if (v.hits) |*hits| blk: {
        const m = &hits.marks;
        const i = v.list.selection.index;
        if (m.count() == 0) break :blk "No matches";
        if (m.has(i)) break :blk std.fmt.bufPrint(&buf, "{d}/{d}", .{ m.rank(i + 1), m.count() }) catch unreachable;
        break :blk std.fmt.bufPrint(&buf, "{d} match{s}", .{ m.count(), if (m.count() == 1) @as(Text, "") else "es" }) catch unreachable;
    } else "Searching…";
    const info = style(if (v.search_error != null) coral else teal, sea, true);
    if (c.w < ui.width(status) + 6) {
        ui.widgets.label(c, status, .center, info);
        return;
    }
    const can_jump = if (v.hits) |*hits| hits.marks.count() > 0 else false;
    const hints = best(c.w -| ui.width(status) -| 17, if (can_jump)
        &.{ "n next   N previous   / edit   Esc clear", "n/N jump   Esc clear", "n/N  Esc" }
    else
        &.{ "/ edit   Esc clear", "Esc clear", "Esc" });
    const reserve = if (hints.len == 0) @as(usize, 1) else hints.len + 3;
    if (hints.len != 0) _ = c.text(c.w - hints.len - 1, 0, hints, style(white, sea, false));
    const after = 3 + c.text(1, 0, status, info);
    const x = if (c.w >= after + reserve + 12) after + c.text(after, 0, "Find  ", style(dim, sea, false)) else after;
    ui.widgets.label(c.view(.{ .x = x, .w = c.w -| x -| reserve, .h = 1 }), v.query.value(), .left, style(white, sea, true));
}

fn fileHints(v: *const View, room: usize) Text {
    if (v.selected == null) return best(room, &.{ "Ctrl+U clear filter   Esc quit", "Ctrl+U clear   Esc quit", "Ctrl+U clear  Esc", "Ctrl+U Esc", "Ctrl+U", "Esc" });
    if (v.picker.rejected) return best(room, &.{ "Edit filter   Ctrl+U clear", "Ctrl+U clear", "Ctrl+U" });
    // Esc still clears a search when the file pane hides the results.
    if (v.query.len > 0) return best(room, &.{ "Type to filter   Tab results   Enter print   Esc clear search", "Tab results  Esc clear search", "Tab  Esc clear", "Esc clear", "Esc" });
    if (v.pending) return best(room, &.{ "Type to filter   Tab lines   Esc quit", "Tab lines   Esc quit", "Tab lines  Esc", "Tab Esc", "Esc" });
    if (v.document == null) return best(room, &.{ "Tab lines  Enter print  Esc quit", "Enter print  Esc quit", "Esc quit", "Esc" });
    return best(room, &.{
        "Type to filter  Tab lines  Ctrl+F find  Enter print  Esc quit",
        "Tab lines   Ctrl+F find   Enter print   Esc quit",
        "Tab lines  Enter print  Esc quit",
        "Tab lines  Ctrl+F find  Esc",
        "Tab  Enter print  Esc",
        "Tab lines Enter Esc",
        "Tab Enter Esc",
        "Tab Esc",
        "Esc",
    });
}

fn footer(v: *View, c: Canvas) void {
    c.clear(style(dim, sea, false));
    const room = c.w -| 2;
    if (v.split.dragging()) {
        const full = if (v.focus == .divider) "Drag to resize   Enter reset   Esc cancel" else "Drag to resize   Esc cancel";
        const tip = best(room, &.{ full, "Drag   Esc cancel", "Esc cancel", "Esc" });
        _ = c.text(1, 0, tip, style(white, sea, false));
        return;
    }
    if (v.finding) return findBar(v, c);
    if (v.query.len > 0 and v.focus == .lines) return results(v, c);
    // Keep F1 discoverable even when the longer hotkey descriptions fit exactly.
    const available = if (room >= 13) room - 4 else room;
    const resize = if (v.split.options.axis == .vertical) "↑↓ resize Esc" else "←→ resize Esc";
    const tips = if (v.focus == .divider)
        best(room, &.{ "Arrows resize   Shift fast   Enter reset   Esc done", "Arrows resize   Esc done", resize, "Esc done", "Esc" })
    else if (v.focus == .files or v.selected == null)
        fileHints(v, available)
    else if (v.document == null)
        best(available, &.{ "Tab files   Esc quit", "Tab files Esc", "Tab Esc", "Esc" })
    else
        best(available, &.{ "↑↓ line   / find   [ ] jump   e/w level   Tab files   Esc quit", "/ find   [ ] jump   Tab files   Esc quit", "/ find  [ ] jump  Tab  Esc", "/ find  Tab  Esc", "/ Tab Esc", "Tab Esc", "Esc" });
    _ = c.text(1, 0, tips, style(white, sea, false));
    const space = room -| ui.width(tips) -| 2;
    const suffix = if (v.focus == .divider) @as(Text, "") else if (v.selected == null)
        best(space, &.{ "F1 help", "F1" })
    else if (v.has_divider)
        best(space, &.{ "F4 resize   F5 reload   F1 help", "F5 reload   F1 help", "F1 help", "F1" })
    else
        best(space, &.{ "F5 reload   F1 help", "F1 help", "F1" });
    if (suffix.len != 0) _ = c.text(c.w - 1 - suffix.len, 0, suffix, style(teal, sea, true));
}

const keys = [_][2]Text{
    .{ "Tab", "Switch files and lines" },
    .{ "Type", "Filter files" },
    .{ "Ctrl+U", "Clear input" },
    .{ "Ctrl+F", "Find in file" },
    .{ "/", "Find from lines" },
    .{ "n / N", "Next / previous match" },
    .{ "F2", "Errors or warnings" },
    .{ "F3", "Next issue  Shift+F3 back" },
    .{ "[ ]", "Jump between issues" },
    .{ "e / w", "Errors / warnings" },
    .{ "← →", "Pan by 8 cells   0 reset" },
    .{ "F4", "Resize panes  Enter reset" },
    .{ "F5", "Reread file" },
    .{ "Enter", "Print selected summary" },
    .{ "Esc", "Cancel or quit" },
};

fn shortcuts(v: *View, c: Canvas) void {
    const compact = c.w < 38 or c.h < 10;
    const body = if (compact) c else ui.scene.modal(c, "Log shortcuts", .{ .width = 49, .height = keys.len + 4, .theme = theme }).body;
    c.clearTextCursor();
    body.clear(theme.normal());
    const h = body.h - @as(usize, @intFromBool(body.h > 1));
    v.help_top = @min(v.help_top, keys.len -| h);
    for (keys[v.help_top..][0..@min(h, keys.len)], 0..) |item, y| {
        const x = if (body.w < 36) @as(usize, 7) else 10;
        _ = body.text(0, y, item[0], style(teal, rail, true));
        ui.widgets.label(columns(row(body, y), x), item[1], .left, theme.normal());
    }
    if (body.h > 1) {
        const tip = if (h < keys.len) best(body.w, &.{ "↑↓ more   Esc close", "↑↓  Esc close", "↑↓ Esc", "Esc" }) else "Esc close";
        _ = body.text(0, body.h - 1, tip, style(gold, rail, true));
    }
}

pub fn screen(v: *View, c: Canvas) void {
    c.clear(graph.normal());
    const head: usize = @intFromBool(c.h >= 3);
    const tail: usize = @intFromBool(c.h >= 4 or v.finding or (v.query.len > 0 and c.h >= 2 and v.focus == .lines));
    const body = c.view(.{ .y = head, .w = c.w, .h = c.h -| head -| tail });
    const horizontal = c.w >= 62;
    const first = v.focus == .files or (v.focus == .divider and v.before_divider == .files);
    const pair = v.split.views(body, .{
        .axis = if (horizontal) .horizontal else .vertical,
        .initial_percent = if (horizontal) 28 else 30,
        .min_first = if (horizontal) 18 else 4,
        .min_second = if (horizontal) 36 else 6,
        .narrow = if (first) .first else .second,
    });
    v.has_divider = pair.divider.w > 0 and pair.divider.h > 0;
    if (!v.has_divider and v.focus == .divider) v.focus = v.before_divider;
    files(v, pair.first);
    detail(v, pair.second);
    // Search can adjust the horizontal offset when laying out the lines.
    if (head != 0) header(v, row(c, 0));
    if (v.has_divider) {
        const active = v.focus == .divider or v.split.dragging();
        const divider = pair.divider;
        divider.fill(divider.bounds(), if (horizontal) '│' else '─', style(if (active) teal else theme.edge, ink, active));
        if (horizontal) divider.put(0, divider.h / 2, '╫', style(teal, ink, active)) else divider.put(divider.w / 2, 0, '╪', style(teal, ink, active));
    }
    if (tail != 0) footer(v, row(c, c.h - 1));
    if (v.help) shortcuts(v, c);
}

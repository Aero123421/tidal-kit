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
    const sys = ui.design.System{ .theme = graph };
    const i = v.selected orelse {
        ui.workspace.heading(c, sys, .{ .title = "No matching file" });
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
    const path = v.picker.labels[i];
    const name = std.fs.path.basename(path);
    // Identical basenames can outlive the directory context on a narrow
    // screen. Keep the JSON file number visible even after filtering.
    const prefix_width = if (v.pick != null and v.picker.labels.len > 1)
        c.print(0, 0, " #{d}", .{i + 1}, style(teal, ink, true))
    else
        0;
    ui.workspace.heading(columns(c, prefix_width), sys, .{
        .title = if (name.len == 0) path else name,
        .context = if (name.len == 0) "" else path[0 .. path.len - name.len],
        .meta = status,
    });
}

fn fileRow(v: *const View, c: Canvas, item: ui.Picker.Row) void {
    const r = v.reports[item.index];
    const fg: ui.Color = if (r) |value| if (value.failure != null or value.errors > 0) coral else if (value.warnings > 0) gold else teal else dim;
    const mark: Text = if (r) |value| if (value.failure != null) "?" else if (value.errors > 0) "!" else if (value.warnings > 0) "~" else "·" else "…";
    const filter = v.picker.editor.text();
    const sys = ui.design.System{ .theme = theme, .styles = .{ .secondary = .{ .fg = fg, .add = .{ .bold = true } } } };
    _ = ui.workspace.row(c, sys, .{
        .label = item.label,
        .match = if (filter.len == 0) null else ui.search.Query.init(filter).find(item.label),
        .meta = mark,
        .minimum = 8,
        .state = .{ .selected = item.selected },
    });
}

fn files(v: *View, c: Canvas) void {
    v.files_area = ui.data.area(c);
    if (c.w == 0 or c.h == 0) return;
    c.clear(theme.normal());
    const title: usize = @intFromBool(c.h >= 4 and c.w >= 14);
    if (title != 0) {
        const x = 3 + c.print(1, 0, "Files  {d}/{d}", .{ v.picker.count, v.picker.labels.len }, style(if (v.focus == .files) teal else dim, rail, true));
        if (v.focus == .files and v.query.len > 0 and c.w >= x + 9) {
            _ = c.text(x, 0, "Find ", style(dim, rail, false));
            ui.widgets.label(columns(row(c, 0), x + 5), v.query.value(), .left, style(white, rail, true));
        }
    }
    const totals: usize = if (c.h >= 12 and c.w >= 18) 6 else 0;
    const picker = c.view(.{ .y = title, .w = c.w, .h = c.h -| title -| totals });
    // Only the filter owns a caret. Keep selection on the file name
    // even when keyboard focus moves to the document.
    var filter_theme = theme;
    filter_theme.selected = rail;
    v.picker.drawRows(picker, filter_theme, v.active and v.focus == .files and !v.help, @as(*const View, v), fileRow);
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
    if (v.loaded < v.picker.labels.len) {
        _ = c.print(1, y + 1, "Read {d}/{d}", .{ v.loaded, v.picker.labels.len }, style(dim, rail, true));
    } else if (failures != 0) {
        _ = c.print(1, y + 1, "Read {d}/{d}", .{ v.loaded - failures, v.loaded }, style(coral, rail, true));
    } else _ = c.text(1, y + 1, "All files", style(white, rail, true));
    for ([_]Text{ "Lines", "Errors", "Warnings" }, [_]usize{ lines, errors, warnings }, [_]ui.Color{ white, coral, gold }, 0..) |label, n, fg, j| {
        const line = row(c, y + 2 + j);
        var buf: [32]u8 = undefined;
        const value = std.fmt.bufPrint(&buf, "{d}", .{n}) catch "";
        ui.widgets.label(line.view(.{ .x = 1, .h = 1, .w = c.w -| 3 -| value.len }), label, .left, style(dim, rail, false));
        _ = line.text(c.w - 1 - value.len, 0, value, style(fg, rail, true));
    }
}

fn prefix(w: usize, digits: usize) usize {
    // In a narrow view put the marker in the outer margin. This keeps
    // all fifty cells of the sample's source reference visible at 56.
    if (w >= digits + 13) return if (w < 62) digits + 2 else digits + 4;
    return if (w >= 6) 2 else 0;
}

const Rows = struct {
    v: *const View,
    painted: ?usize = null,
    it: ?Source.Document.Iterator = null,
    digits: usize,

    fn paint(self: *@This(), c: Canvas, i: usize, selected: bool) void {
        const v = self.v;
        const doc = v.document.?;
        if (self.it == null) self.it = doc.iterator(i);
        const line = self.it.?.next() orelse return;
        const failed = doc.errors.has(i);
        const warning = doc.warnings.has(i);
        const fg: ui.Color = if (failed) coral else if (warning) gold else white;
        const bg: ui.Color = if (selected) (if (failed) 0x49292d else if (warning) 0x403526 else sea) else ink;
        const s = style(fg, bg, selected);
        if (selected) c.clear(s);
        const x = prefix(c.w, self.digits);
        if (x > 2) {
            if (selected) self.painted = i;
            var buf: [32]u8 = undefined;
            const number = std.fmt.bufPrint(&buf, "{d}", .{i + 1}) catch "";
            _ = c.text(self.digits + 1 - number.len, 0, number, if (selected) s else style(dim, bg, false));
        }
        if (x != 0) {
            var marker = s;
            marker.attrs.reverse = selected and v.focus == .lines and v.active and !v.help and !v.finding;
            c.put(if (c.w >= 62) x - 2 else 0, 0, if (selected) '>' else if (failed) '!' else if (warning) '~' else ' ', marker);
        }
        const hit = if (v.hits) |*hits| hits.range(i, line.bytes) else null;
        var highlight = style(teal, bg, true);
        highlight.attrs.reverse = selected;
        highlight.attrs.underline = !selected;
        if (x != 0 and v.scroll != 0) c.put(x - 1, 0, '‹', style(dim, bg, false));
        const content = c.view(.{ .x = x, .w = textWidth(c.w, self.digits), .h = 1 });
        line.draw(content, .{
            .ellipsis = content.w >= 5 and (hit == null or hit.?.end != v.scroll + content.w),
            .highlight = if (hit) |h| .{ .start = h.start, .end = h.end, .style = highlight } else null,
            .style = s,
            .scroll = v.scroll,
            .colors = if (!v.ansi or selected or failed or warning or v.mono) .plain else .foreground,
        });
    }
};

fn textWidth(w: usize, digits: usize) usize {
    const available = w - prefix(w, digits);
    return available - @as(usize, @intFromBool(available > 4));
}

fn levels(v: *const View, c: Canvas, chart: bool) void {
    const current = v.list.selection.index;
    const marks = v.marks();
    const e = v.document.?.errors.count();
    const w = v.document.?.warnings.count();
    var err_buf: [32]u8 = undefined;
    var warn_buf: [32]u8 = undefined;
    var err_short: [24]u8 = undefined;
    var warn_short: [24]u8 = undefined;
    var pos_buf: [56]u8 = undefined;
    var pos_short: [48]u8 = undefined;
    const err = v.level == .errors;
    const system = ui.design.System{ .theme = graph, .styles = .{
        .danger = .{ .fg = coral, .remove = .{ .bold = !err, .underline = true } },
        .warning = .{ .fg = gold, .remove = .{ .bold = err } },
        .secondary = .{ .fg = if (v.focus == .lines) teal else dim },
    } };
    var facts = [_]ui.workspace.Fact{
        .{
            .text = std.fmt.bufPrint(&err_buf, "{d} error{s}{s}", .{
                e, if (e == 1) @as(Text, "") else "s", if (chart) @as(Text, " ↑") else "",
            }) catch unreachable,
            .short = std.fmt.bufPrint(&err_short, "E {d}", .{e}) catch unreachable,
            .priority = if (err) 2 else 1,
            .part = .danger,
        },
        .{
            .text = std.fmt.bufPrint(&warn_buf, "{d} warning{s}{s}", .{
                w, if (w == 1) @as(Text, "") else "s", if (chart) @as(Text, " ↓") else "",
            }) catch unreachable,
            .short = std.fmt.bufPrint(&warn_short, "W {d}", .{w}) catch unreachable,
            .priority = if (err) 1 else 2,
            .part = .warning,
        },
        .{ .text = "", .trailing = true, .priority = 3 },
    };
    const here = marks.has(current);
    if (here) {
        const rank = marks.rank(current + 1);
        const count = marks.count();
        facts[2].text = std.fmt.bufPrint(&pos_buf, "{s} {d} of {d}", .{
            if (err) @as(Text, "Error") else "Warning", rank, count,
        }) catch unreachable;
        facts[2].short = std.fmt.bufPrint(&pos_short, "{s} {d}/{d}", .{
            if (err) @as(Text, "E") else "W", rank, count,
        }) catch unreachable;
    }
    const inner = c.view(c.bounds().inset(1, 0));
    _ = ui.workspace.paintStatus(inner, system, facts[0..if (here) @as(usize, 3) else 2]) catch unreachable;
}

// In a short pane the selected row often ends just after the hit. Give
// its continuation the status row, keeping adjacent timestamps aligned.
// Both views use ANSI cell offsets, including tabs and indexed long lines.
fn matchDetail(v: *const View, c: Canvas, width: usize) bool {
    if (v.finding or v.searching or v.search_error != null or v.focus != .lines) return false;
    const hits = if (v.hits) |*hits| hits else return false;
    const i = v.list.selected() orelse return false;
    if (!hits.marks.has(i)) return false;
    const line = v.document.?.line(i).?;
    const hit = hits.range(i, line.bytes) orelse return false;
    const edge = v.scroll + width;
    if (hit.start < v.scroll or hit.end > edge or line.widthAtMost(edge + 1) <= edge) return false;
    const x = std.fmt.count(" L{d} ", .{i + 1});
    const room = c.w -| x -| 1;
    if (room <= hit.end - hit.start) return false;
    // Keep a little context before the hit and reclaim any unused space at EOF.
    const start = hit.start -| @min(5, (room - (hit.end - hit.start)) / 2);
    const offset = line.widthAtMost(start + room) -| room;
    if (offset + room <= edge) return false;
    _ = c.print(0, 0, " L{d}", .{i + 1}, style(teal, ink, true));
    line.draw(c.view(.{ .x = x, .w = room, .h = 1 }), .{
        .style = style(white, ink, false),
        .highlight = .{ .start = hit.start, .end = hit.end, .style = style(teal, ink, true) },
        .scroll = offset,
        .ellipsis = true,
        .colors = .plain,
    });
    return true;
}

fn detail(v: *View, c: Canvas) void {
    v.detail_area = ui.data.area(c);
    v.plot = .{};
    v.file_version = null;
    if (c.w == 0 or c.h == 0) return;
    const i = v.selected orelse {
        ui.widgets.label(row(c, c.h / 2), "No matching file   Ctrl+U All files", .center, graph.normal());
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

    var rows = Rows{ .v = v, .digits = std.fmt.count("{d}", .{doc.lines.len}) };
    var top: usize = 0;
    const chart_visible = v.has_divider and c.h >= 12 and c.w >= 16 and doc.lines.len > 1;
    if (c.h >= 5 and c.w >= 12) {
        top += 1;
    }
    if (chart_visible) {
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
    const scroll = lines.w >= 18 and doc.lines.len > lines.h;
    const w = lines.w - @as(usize, @intFromBool(scroll));
    const width = textWidth(w, rows.digits);
    v.fitSearch(width);
    if (top != 0 and (c.h >= 10 or !matchDetail(v, row(c, 0), width)))
        levels(v, row(c, 0), chart_visible);
    v.list.draw(lines.view(.{ .w = w, .h = lines.h }), &rows, Rows.paint);
    // A selectable row must have a painted line number, even in mono.
    if (v.pick) |*p| {
        if (v.active and v.focus == .lines and !v.help and !v.finding and !v.split.dragging() and
            v.picker.confirmable() == i and !v.searching and v.search_error == null and
            (v.query.len == 0 or (v.hits != null and v.hits.?.marks.count() != 0)))
            p.ready = rows.painted;
    }
    if (scroll) ui.widgets.scrollbar(lines, doc.lines.len, v.list.selection.first, graph);
}

const Bar = struct {
    actions: [12]View.Footer.Action = undefined,
    n: usize = 0,
    right: ?usize = null,

    fn add(self: *Bar, id: ?View.Command, key: Text, label: Text, priority: u8) void {
        self.actions[self.n] = .{ .id = id, .key = key, .label = label, .priority = priority, .compact = if (id != null) "" else null };
        self.n += 1;
    }

    // Keep the verb on actions with different effects in other modes.
    fn named(self: *Bar, id: View.Command, key: Text, label: Text, priority: u8) void {
        self.add(id, key, label, priority);
        self.actions[self.n - 1].compact = null;
    }

    fn inset(width: usize) usize {
        return @intFromBool(width >= 13 and width < 78);
    }

    fn draw(self: *Bar, v: *View, c: Canvas) void {
        if (self.n == 0 or c.w == 0 or c.h == 0) return v.footer.invalidate();
        const tight = c.w < 78;
        const spare = inset(c.w);
        const bar = c.view(.{ .x = spare, .w = c.w - 2 * spare, .h = 1 });
        _ = v.footer.draw(bar, self.actions[0..self.n], .{
            .theme = theme,
            .padding = if (tight) 0 else 1,
            .gap = if (tight) 2 else 1,
            .primary = 0,
            .trailing = self.right,
        }) catch unreachable;
        if (!v.active) v.footer.invalidate();
    }
};

fn findBar(v: *View, c: Canvas) void {
    const bad = v.field.rejected;
    const fg: ui.Color = if (bad) coral else teal;
    const title: Text = if (bad and c.w >= 46) "Single line, 512 bytes max" else if (bad) "Retry" else "Find";
    const prefix_w = if (c.w >= 14) 3 + c.text(1, 0, title, style(fg, rail, true)) else 0;
    const hints: usize = if (c.w >= 46) 28 else if (c.w >= 36) 26 else if (c.w >= 26) 15 else if (c.w >= 14) 5 else 0;
    const end = c.w -| @min(hints, c.w -| (prefix_w + 4));
    var t = theme;
    t.accent = fg;
    v.field.draw(c.view(.{ .x = prefix_w, .w = end - prefix_w, .h = 1 }), "Text in this file", v.active, t);
    var bar = Bar{};
    if (!bad and c.w >= 26) bar.add(.enter, "Enter", "Search", 8);
    bar.right = bar.n;
    bar.add(.escape, "Esc", "Cancel", 10);
    bar.draw(v, columns(c, end));
}

fn results(v: *View, c: Canvas) void {
    var buf: [64]u8 = undefined;
    const status: Text = if (v.search_error) |err| @errorName(err) else if (v.hits) |*hits| blk: {
        const m = &hits.marks;
        const i = v.list.selection.index;
        if (m.count() == 0) break :blk "No matches";
        if (m.has(i)) break :blk std.fmt.bufPrint(&buf, "{d}/{d}", .{ m.rank(i + 1), m.count() }) catch unreachable;
        break :blk std.fmt.bufPrint(&buf, "{d} match{s}", .{ m.count(), if (m.count() == 1) @as(Text, "") else "es" }) catch unreachable;
    } else if (v.pending) "Reading…" else "Searching…";
    const info = style(if (v.search_error != null) coral else teal, rail, true);
    // If we are already on the only hit, spend those cells on the term.
    const can_jump = if (v.hits) |*hits|
        hits.marks.count() > 1 or (hits.marks.count() == 1 and !hits.marks.has(v.list.selection.index))
    else
        false;
    const start: usize = @intFromBool(c.w > 10);
    const ready = v.pick != null and v.pick.?.ready != null;
    const room = c.w -| @as(usize, if (ready) 17 else 5);
    var x = start;
    if (c.w >= 48 and room >= start + ui.width(status) + 5) x += c.text(x, 0, "Find ", style(dim, rail, false));
    if (room >= x + ui.width(status)) x += c.text(x, 0, status, info);
    // In 36 columns reserve "n Next Tab Files Esc Clear" for repeated
    // matches, or just "Tab Files Esc Clear" for a single match or miss.
    const gap: usize = if (c.w >= 48) 2 else 1;
    const budget: usize = if (ready) (if (can_jump) 30 else 22) else if (can_jump)
        (if (c.w >= 56) 36 else if (c.w >= 36) 28 else if (c.w >= 26) 18 else 10)
    else if (c.w >= 56) 29 else if (c.w >= 32) 21 else 10;
    const query_w = @min(ui.width(v.query.value()), c.w -| (x + budget + gap));
    if (query_w > 0 and x > start) {
        x += gap;
        ui.widgets.label(c.view(.{ .x = x, .w = query_w, .h = 1 }), v.query.value(), .left, style(white, rail, true));
        x += query_w;
    }
    // Count the bar's leading cell only when that inset really exists.
    // Otherwise the first key can read as part of the search term.
    const origin = if (x > start) x + gap - Bar.inset(c.w -| (x + gap - 1)) else 0;
    const space = c.w -| origin;
    var bar = Bar{};
    if (ready) bar.named(.enter, "Enter", "Pick", 11);
    if (can_jump) {
        bar.add(.next, "n", "Next", 8);
        if (space >= 35) bar.add(.previous, "N", "Prev", 7);
    }
    if (!v.pending and v.document == null)
        bar.add(.reload, "F5", "Retry", 7)
    else if (c.w >= 60 or (!can_jump and space >= 28))
        bar.add(.edit, "/", "Edit", 4);
    if (space >= 28 or (!can_jump and space >= 21)) bar.add(.tab, "Tab", "Files", 6);
    if (v.has_divider and space >= 60) bar.add(.resize, "F4", "Resize", 2);
    bar.right = bar.n;
    if (c.w >= 72) bar.add(.help, "F1", "Help", 3);
    bar.add(.escape, "Esc", "Clear", 10);
    bar.draw(v, columns(c, origin));
}

fn footer(v: *View, c: Canvas) void {
    c.clear(theme.normal());
    var bar = Bar{};
    if (v.split.dragging()) {
        if (v.focus == .divider) bar.add(.enter, "Enter", "Reset", 7) else bar.add(null, "Drag", "to resize", 4);
        bar.right = bar.n;
        bar.add(.escape, "Esc", "Cancel", 10);
        return bar.draw(v, c);
    }
    if (v.finding) return findBar(v, c);
    if (v.query.len > 0 and v.focus == .lines and v.selected != null and !v.picker.rejected)
        return results(v, c);
    if (v.focus == .divider) {
        bar.add(null, if (v.split.options.axis == .vertical) "↑↓" else "←→", "Resize", 9);
        if (c.w >= 48) bar.add(null, "Shift", "Fast", 1);
        bar.add(.enter, "Enter", "Reset", 6);
        bar.right = bar.n;
        bar.add(.escape, "Esc", "Done", 10);
        return bar.draw(v, c);
    }
    const files_active = v.focus == .files;
    if (v.selected == null or v.picker.rejected) {
        if (v.query.len > 0 and c.w >= 36)
            bar.named(.clear_filter, "Ctrl+U", if (c.w >= 44) "Clear filter" else "All files", 9)
        else
            bar.add(.clear_filter, "Ctrl+U", "Clear", 9);
    } else {
        if (v.pick) |p| {
            if (p.ready != null) bar.named(.enter, "Enter", "Pick", 11);
            if (!v.pending and v.list.selected() == null)
                bar.named(.reload, "F5", if (v.document == null) "Retry" else "Reload", 9);
        }
        if (!files_active and v.document != null and c.w >= 30) bar.add(.edit, "/", "Find", 7);
        if (files_active and v.query.len > 0 and c.w >= 30)
            bar.named(.tab, "Tab", "Results", 9)
        else
            bar.add(.tab, "Tab", if (!files_active) "Files" else if (v.query.len > 0) "Results" else "Lines", 9);
        if (files_active and v.picker.editor.text().len != 0) {
            if (c.w >= 44) bar.named(.clear_filter, "Ctrl+U", "Clear filter", 8) else bar.add(.clear_filter, "Ctrl+U", "Clear", 8);
        }
        if (files_active and (v.document != null or v.pending) and c.w >= 30 and (v.query.len == 0 or c.w >= 60)) bar.add(.find, "Ctrl+F", "Find", 7);
        if (!files_active and v.document != null and c.w >= 45) {
            bar.add(null, "[ ]", "Jump", 3);
            bar.add(null, "e/w", "Level", 1);
        }
        if (v.pick == null and !v.pending and v.picker.confirmable() != null and c.w >= 44) bar.named(.enter, "Enter", "Print", 6);
        if (v.has_divider and c.w >= 48) bar.add(.resize, "F4", "Resize", 3);
        if (c.w >= 65 and (v.pick == null or v.list.selected() != null or v.pending)) bar.add(.reload, "F5", "Reload", 2);
    }
    bar.right = bar.n;
    bar.add(.help, "F1", if (c.w < 44) "" else "Help", 8);
    if (v.query.len > 0 and c.w >= 24)
        bar.named(.escape, "Esc", "Clear search", 10)
    else
        bar.add(.escape, "Esc", if (v.query.len > 0) "Clear" else "Quit", 10);
    bar.draw(v, c);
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
    .{ "F5", "Reload and repeat search" },
    .{ "Enter", "Print selected summary" },
    .{ "Esc", "Cancel, clear or quit" },
};

fn shortcuts(v: *View, c: Canvas) void {
    const compact = c.w < 38 or c.h < 10;
    const body = if (compact) c else ui.scene.modal(c, "Log shortcuts", .{ .width = 49, .height = keys.len + 4, .theme = theme }).body;
    c.clearTextCursor();
    body.clear(theme.normal());
    const h = body.h - @as(usize, @intFromBool(body.h > 1));
    var available: [keys.len][2]Text = undefined;
    var n: usize = 0;
    for (keys) |item| {
        if (!v.has_divider and std.mem.eql(u8, item[0], "F4")) continue;
        available[n] = if (v.pick != null and std.mem.eql(u8, item[0], "Enter"))
            .{ "Enter", "Open file / pick line" }
        else
            item;
        n += 1;
    }
    v.help_top = @min(v.help_top, n -| h);
    for (available[v.help_top..][0..@min(h, n)], 0..) |item, y| {
        const x = if (body.w < 36) @as(usize, 7) else 10;
        _ = body.text(0, y, item[0], style(teal, rail, true));
        ui.widgets.label(columns(row(body, y), x), item[1], .left, theme.normal());
    }
    if (body.h > 1) {
        var bar = Bar{};
        if (h < n) bar.add(null, "↑↓", "More", 4);
        bar.right = bar.n;
        bar.add(.escape, "Esc", "Close", 10);
        bar.draw(v, row(body, body.h - 1));
    } else v.footer.invalidate();
}

pub fn screen(v: *View, c: Canvas) void {
    c.clear(graph.normal());
    const head: usize = @intFromBool(c.h >= 3);
    const tail: usize = @intFromBool(c.h >= 4 or v.finding or (v.query.len > 0 and c.h >= 2 and v.focus == .lines));
    const body = c.view(.{ .y = head, .w = c.w, .h = c.h -| head -| tail });
    // Reserve 54 text cells plus a two-digit line number, marker,
    // gaps and scrollbar by default. An explicit resize can go
    // narrower. Enter restores this width-aware default.
    const file_cols = 18;
    const detail_cols = 60;
    const span = c.w -| 1;
    const horizontal = span >= file_cols + detail_cols;
    const initial: u8 = if (horizontal) @intCast(@min(28, ((span - detail_cols) * 100 + span / 2) / span)) else 30;
    if ((v.split.options.axis == .horizontal) != horizontal) {
        v.split.cancel();
        std.mem.swap(u16, &v.split.position, &v.other_position);
    }
    const first = v.focus == .files or (v.focus == .divider and v.before_divider == .files);
    const file_rows = 5;
    const detail_rows = 9;
    const can_stack = body.h >= file_rows + detail_rows + 2;
    const pair = v.split.views(body, .{
        .axis = if (horizontal) .horizontal else .vertical,
        .initial_percent = initial,
        // Leave the filter and three rows above, counts and eight lines
        // below, plus one cell of divider travel. A fixed divider would
        // misleadingly offer F4 when neither arrow can move it.
        .min_first = if (horizontal) file_cols else file_rows,
        .min_second = if (horizontal) 36 else if (can_stack) detail_rows else ui.Grid.max_axis,
        .narrow = if (first) .first else .second,
    });
    v.has_divider = pair.divider.w > 0 and pair.divider.h > 0;
    if (!v.has_divider and v.focus == .divider) v.focus = v.before_divider;
    files(v, pair.first);
    if (pair.first.h == 0 or pair.first.w == 0) {
        // The selected filename in the header is also the Enter target.
        // Register it without moving the list's scroll origin on Tab.
        const first_row = v.picker.selection.first;
        v.picker.beginRowsWithQuery(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = head }, c.view(.{}), false);
        v.picker.selection.first = first_row;
    }
    if (v.pick) |*p| p.ready = null;
    detail(v, pair.second);
    // Search can adjust the horizontal offset when laying out the lines.
    if (v.pick != null and (c.w < 24 or c.h < 4)) {
        v.pick.?.ready = null;
        if (head != 0) _ = c.text(0, 0, "Grow to 24 × 4", theme.normal());
    } else if (head != 0) header(v, row(c, 0));
    if (v.has_divider) {
        const active = v.focus == .divider or v.split.dragging();
        const divider = pair.divider;
        divider.fill(divider.bounds(), if (horizontal) '│' else '─', style(if (active) teal else theme.edge, ink, active));
        if (horizontal) divider.put(0, divider.h / 2, '╫', style(teal, ink, active)) else divider.put(divider.w / 2, 0, '╪', style(teal, ink, active));
    }
    if (v.help) shortcuts(v, c) else if (tail != 0) footer(v, row(c, c.h - 1)) else v.footer.invalidate();
}

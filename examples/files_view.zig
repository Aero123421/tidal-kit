//! Composition and hit regions for Files. Use the same canvases at every size.
const std = @import("std");
const ui = @import("tidal");
const files = @import("files.zig");
const preview = @import("files_preview.zig");
const Text = []const u8;
const Model = files.Model;
const Canvas = ui.Canvas;
const Action = files.Footer.Action;
const fmt = std.fmt.bufPrint;

fn rows(c: Canvas, first: usize, count: usize) Canvas {
    return c.view(.{ .y = first, .w = c.w, .h = count });
}

fn capacity(buf: []u8, bytes: u64) Text {
    if (bytes < 1024) return fmt(buf, "{d} B", .{bytes}) catch unreachable;
    var n: f64 = @floatFromInt(bytes);
    for ([_]Text{ "KiB", "MiB", "GiB", "TiB", "PiB", "EiB" }) |unit| {
        n /= 1024;
        if (n < 1024) return fmt(buf, "{d:.1} {s}", .{ n, unit }) catch unreachable;
    }
    unreachable;
}

fn listHeading(m: *Model, c: Canvas) void {
    const name = if (m.parent() != null) std.fs.path.basename(m.display) else "";
    var pos: [32]u8 = undefined;
    const meta = fmt(&pos, "{d}/{d}{s}", .{ @min(m.selection.index + 1, m.count), m.count, if (m.dir.truncated) " Partial" else "" }) catch unreachable;
    var buf: [2048]u8 = undefined;
    const title = if (name.len == 0) m.display else fmt(&buf, "{s}/", .{name}) catch name;
    const room = c.w - 2 * m.system.inset(c.w);
    const partial = m.dir.truncated and room < meta.len + m.system.gap(c.w) + @min(12, ui.width(title));
    if (partial and room < 19 + m.system.gap(c.w)) {
        _ = c.text(m.system.inset(c.w), 0, "Partial", m.system.style(.secondary, .{}));
        return;
    }
    ui.workspace.heading(c, m.system, .{
        .title = title,
        .meta = if (partial) "Partial" else meta,
        .context = if (name.len == 0) "" else m.display[0 .. m.display.len - name.len],
    });
}

fn drawList(m: *Model, c: Canvas) void {
    m.list = ui.data.area(c);
    const sys = m.system;
    m.selection.fit(m.count, c.h);
    if (m.count == 0) {
        const reason: Text = if (m.dir.truncated)
            (if (m.query.text().len != 0) "No matches in sample" else "No visible entries in sample")
        else if (m.dir.entries.len == 0) "Empty directory" else if (m.query.text().len != 0) "No matches" else "No visible entries";
        _ = c.text(sys.inset(c.w), 0, reason, sys.style(.secondary, .{}));
        return;
    }
    const query = ui.search.Query.init(m.query.text());
    const visible = @min(c.h, m.count - m.selection.first);
    const parent = if (m.trace) |trace| trace.sink.note(.list, "files", ui.data.area(rows(c, 0, visible)), .{
        .pointer = m.inspection == null,
        .focusable = true,
        .focused = m.focus and !m.reading and !m.editing and m.inspection == null,
    }) else null;
    for (0..visible) |y| {
        const i = y + m.selection.first;
        const e = m.dir.entries[m.indices[i]];
        const dir = e.kind == .directory;
        var name: [2048]u8 = undefined;
        var size: [32]u8 = undefined;
        const label = if (dir) fmt(&name, "{s}/", .{e.display}) catch e.display else e.display;
        const selected = i == m.selection.index;
        const row = rows(c, y, 1);
        const prefix: usize = if (m.multi and c.w >= 9) 4 else 0;
        if (prefix != 0 and !dir) {
            const checked = m.marks.find(m.dir.path, e.name) != null;
            _ = row.text(0, 0, if (checked) "[x]" else "[ ]", sys.style(if (checked) .accent else .secondary, .{}));
        }
        const measured = ui.workspace.paintRow(row.view(.{ .x = prefix, .w = c.w - prefix, .h = 1 }), sys, .{
            .label = label,
            .strong = dir,
            .meta = if (c.w >= 36 and e.size != null) capacity(&size, e.size.?) else "",
            .match = if (std.mem.trim(u8, m.query.text(), " ").len == 0) null else query.find(e.display),
            .state = .{ .selected = selected, .focused = selected and m.focus and !m.reading and !m.editing and m.inspection == null, .hovered = m.hover == i, .pressed = m.pressed == i },
        });
        if (selected) m.path_hint = measured.clipped or !std.mem.eql(u8, e.name, e.display);
        if (m.trace) |trace| {
            const index = trace.sink.note(.label, null, measured.label, .{
                .parent = parent,
                .part = if (dir) .title else .body,
                .text_cells = measured.label_cells,
            });
            if (selected and !m.reading and m.inspection == null) trace.selected = index;
            if (measured.meta.w != 0) _ = trace.sink.note(.label, null, measured.meta, .{
                .parent = parent,
                .part = .secondary,
                .text_cells = measured.meta.w,
            });
        }
    }
}

fn drawDetail(m: *Model, c: Canvas, top: usize, header: bool) void {
    const body = rows(c, top, c.h -| top);
    m.pane = ui.data.area(body);
    const e = m.selected() orelse return;
    if (m.trace) |trace| _ = trace.sink.note(.custom, "preview", m.pane, .{
        .pointer = m.inspection == null and !m.reading,
        .focusable = true,
        .focused = m.focus and m.reading and m.inspection == null,
    });
    m.ensureDetail();
    const d = &m.detail;
    d.fit(body.w, body.h);
    const lines = d.lines();
    const inset = preview.gutter(lines.len, body.w);
    if (header) {
        var buf: [64]u8 = undefined;
        const limited = if (d.data) |p| p.truncated else false;
        const meta = if (d.first > 0)
            fmt(&buf, "{d}–{d}{s}", .{ d.first + 1, @min(lines.len, d.first + body.h), if (limited) "+" else "" }) catch unreachable
        else if (limited) "Partial" else "";
        ui.workspace.heading(c, m.system, .{ .title = e.display, .inset = inset, .meta = meta });
    }
    if (d.message.len > 0) {
        if (m.reading and m.focus and m.inspection == null and inset > 0)
            body.put(inset - 1, 0, ' ', m.system.style(.marker, .{ .focused = true }));
        _ = body.text(inset, 0, d.message, m.system.style(.secondary, .{}));
        return;
    }
    preview.draw(body, m.system, if (e.kind == .directory) "" else e.display, lines, d.first, d.column, m.focus and m.reading and m.inspection == null);
}

const Hint = ui.hints.Item;
const open = Hint{ .key = "Enter", .label = "Open folder, choose path" };
const path_keys = [_]Hint{
    .{ .key = "F2", .label = "Inspect escaped path" },
    .{ .key = "Ctrl+R", .label = "Reload directory" },
};
const pages = [_]Hint{
    .{ .key = "PgUp PgDn", .label = "Move one page" },
    .{ .key = "Home End", .label = "First or last row" },
};
const list_keys = [_]Hint{
    open,
    .{ .key = "↑↓", .label = "Move one row" },
    .{ .key = "/", .label = "Filter by name" },
    .{ .key = "Tab", .label = "Preview file" },
    .{ .key = "← Backspace", .label = "Parent directory" },
    .{ .key = ".", .label = "Toggle dotfiles" },
} ++ pages ++ path_keys ++ [_]Hint{
    .{ .key = "Wheel", .label = "Scroll under pointer" },
};
const filter_keys = [_]Hint{
    .{ .key = "↑↓", .label = "Move through matches" },
    .{ .key = "← →", .label = "Move cursor" },
    .{ .key = "Home End", .label = "Start or end of text" },
    open,
    .{ .key = "Tab", .label = "Preview file" },
    .{ .key = "Esc", .label = "Clear filter" },
} ++ path_keys;

fn previewKeys(comptime back: Text) [8]Hint {
    return [_]Hint{
        .{ .key = "↑↓", .label = "Scroll text" },
        .{ .key = "← →", .label = "Scroll sideways" },
        .{ .key = "Tab", .label = back },
        open,
    } ++ pages ++ path_keys;
}

const to_list = previewKeys("Return to list");
const to_filter = previewKeys("Return to filter");

fn multiKeys(comptime base: []const Hint, comptime editing: bool) [base.len + 1 + @as(usize, @intFromBool(!editing))]Hint {
    var result = base[0..base.len].* ++ [_]Hint{.{ .key = "F3", .label = "Review marked paths" }} ++
        (if (editing) [_]Hint{} else [_]Hint{.{ .key = "Space", .label = "Mark or unmark file" }});
    for (&result) |*hint| {
        if (std.mem.eql(u8, hint.key, "Enter")) hint.label = "Open folder, toggle mark";
    }
    return result;
}
const multi_list = multiKeys(&list_keys, false);
const multi_filter = multiKeys(&filter_keys, true);
const multi_preview = multiKeys(&to_list, false);
const multi_return = multiKeys(&to_filter, false);

fn shortcuts(m: *const Model) []const Hint {
    if (m.multi) {
        if (m.reading) return if (m.editing) &multi_return else &multi_preview;
        return if (m.editing) &multi_filter else &multi_list;
    }
    if (m.reading) return if (m.editing) &to_filter else &to_list;
    return if (m.editing) &filter_keys else &list_keys;
}

pub fn scrollHelp(m: *Model, event: ui.input.Event) bool {
    return ui.hints.scrollGuide(&m.help_options, m.pane, shortcuts(m), event) catch unreachable;
}

fn help(m: *Model, c: Canvas) void {
    const h: usize = @intFromBool(c.h > 1);
    const body = rows(c, h, c.h -| h);
    const pane = body.view(body.bounds().inset(m.system.inset(c.w), 0));
    m.pane = ui.data.area(pane);
    m.help_options.gap = m.system.gap(pane.w);
    var options = m.help_options;
    options.system = &m.system;
    const page = ui.hints.guide(pane, shortcuts(m), options) catch unreachable;
    m.help_scrollable = page.total_rows > page.rows;
    if (h > 0) {
        var buf: [32]u8 = undefined;
        const meta = if (m.help_scrollable and page.rows != 0)
            fmt(&buf, "{d}–{d}/{d}", .{ page.first.item + 1, page.end, page.count }) catch unreachable
        else
            "";
        const title = if (m.reading) "Preview keys" else if (m.editing) "Filter keys" else "Files help";
        ui.workspace.heading(c, m.system, .{ .title = title, .meta = meta });
    }
}

fn notice(m: *Model, c: Canvas) void {
    const why = m.notice.?;
    const message: Text = switch (why) {
        .mark_limit => "Selection full",
        .check_filter => "Check filter",
        .filter => "Filter input rejected",
        .paste => "Paste rejected",
        .see_name => "End to see name",
        .resize => "Resize or F2 for path",
        .raw => "Redirect --print0 output",
        .gone => "Entry gone",
        .changed => "Entry changed",
        .open => "Cannot open directory",
        .denied => "Permission denied",
        .capture => "Layout capture unavailable",
    };
    const reload = why == .gone or why == .changed or why == .open or why == .denied;
    const action = if (reload)
        Action{ .id = .refresh, .key = "Ctrl+R", .label = "Reload" }
    else
        Action{ .id = .back, .key = "Esc", .label = if (m.inspection != null or m.reading or m.help) "Back" else if (m.editing) "Clear" else "Quit" };
    const inset = m.system.inset(c.w);
    const width = c.w - 2 * inset;
    const room = width -| (action.key.len + 3);
    var label_width = width;
    if (room >= @min(message.len, 10)) {
        var hint = action;
        if (room < message.len + action.label.len + 1) hint.label = "";
        const size = hint.key.len + (if (hint.label.len > 0) hint.label.len + 1 else 0);
        const bar = c.view(.{ .x = inset + width - size, .w = size, .h = 1 });
        const frame = m.footer.draw(bar, &.{hint}, .{ .theme = m.system.theme, .padding = 0 }) catch unreachable;
        if (m.trace) |trace| trace.hints(bar, &.{hint}, &frame);
        label_width = width - size - 2;
    } else m.footer.invalidate();
    ui.widgets.label(c.view(.{ .x = inset, .w = label_width, .h = 1 }), message, .left, m.system.style(.warning, .{}));
}

fn legend(m: *Model, c: Canvas) void {
    var actions: [12]Action = undefined;
    var n: usize = 0;
    const editing = m.editing and !m.reading and !m.help;
    const current = m.selected();
    if (m.inspection == null and (m.help or m.reading)) {
        if (m.help and m.help_scrollable) {
            actions[n] = .{ .key = "↑↓", .label = "Scroll", .compact = "" };
            n += 1;
        }
        const back = if (m.help) "Close" else if (m.editing) "Filter" else "List";
        actions[n] = .{ .id = .back, .key = "Esc", .label = back, .compact = "", .priority = 10 };
        n += 1;
    }
    // The same Enter action is available while reading, filtering or
    // inspecting a path. Only advertise a selection the user can see.
    if (current) |e| {
        if (!m.help and !m.rejected and canIdentify(m, e.display)) {
            actions[n] = .{
                .id = .accept,
                .key = if (m.multi and e.kind != .directory and (!editing or m.inspection != null)) "Space" else "Enter",
                .label = if (e.kind == .directory) "Open" else if (!m.multi) "Choose" else if (m.marks.find(m.dir.path, e.name) != null) "Unmark" else "Mark",
                .compact = if (c.w < 26) "" else null,
                .priority = if (m.reading and m.inspection == null) 6 else 10,
            };
            n += 1;
        }
    }
    var count: [20]u8 = undefined;
    if (m.multi and !m.help and m.marks.count() != 0) {
        actions[n] = .{ .id = .review, .key = "F3", .label = fmt(&count, "Review {d}", .{m.marks.count()}) catch unreachable, .priority = 11 };
        n += 1;
    }
    if (m.inspection != null) {
        if (pathWindow(m).clipped) {
            actions[n] = .{ .key = "←→", .label = "Scroll", .priority = 6 };
            actions[n + 1] = .{ .key = "Home", .label = "Start" };
            actions[n + 2] = .{ .key = "End", .label = "Tail", .priority = 5 };
            n += 3;
        }
    } else if (m.reading and !m.help) {
        if (m.detail.lines().len > m.pane.h) {
            actions[n] = .{ .key = "↑↓", .label = "Scroll" };
            n += 1;
        }
        if (m.detail.width > preview.contentWidth(m.detail.lines().len, m.pane.w)) {
            actions[n] = .{ .key = "←→", .label = "Pan" };
            n += 1;
        }
    } else if (!m.help) {
        if (m.count > 1 and c.w >= 64) {
            actions[n] = .{ .key = "↑↓", .label = "Move" };
            n += 1;
        }
        if (!editing) {
            if (m.dir.entries.len != 0) {
                actions[n] = .{ .id = .filter, .key = "/", .label = "Filter", .priority = 5 };
                n += 1;
            }
            if (m.parent() != null and (c.w >= 66 or current == null)) {
                actions[n] = .{ .id = .parent, .key = "←", .label = "Parent", .priority = if (current == null) 9 else 2 };
                n += 1;
            }
        }
        if (current != null and (editing or c.w >= 48)) {
            actions[n] = .{ .id = .tab, .key = "Tab", .label = "Preview", .priority = 3 };
            n += 1;
        }
        if (m.path_hint) {
            actions[n] = .{ .id = .inspect, .key = "F2", .label = "Path", .priority = 6 };
            n += 1;
        }
        if (!editing and (!m.path_hint or c.w >= 110) and (c.w >= 90 or current == null)) {
            actions[n] = .{ .id = .hidden, .key = ".", .label = if (m.hidden) "Hide dotfiles" else "Hidden", .priority = 1 };
            n += 1;
        }
    }
    if (m.debug != null and m.trace == null and c.w >= 28) {
        actions[n] = .{ .id = .freeze, .key = "F12", .label = "Freeze", .priority = 8 };
        n += 1;
    }
    const trailing = n;
    if (m.inspection != null) {
        actions[n] = .{ .id = .back, .key = "Esc", .label = "Back", .compact = "", .priority = 10 };
        n += 1;
    } else if (editing) {
        actions[n] = .{ .id = .help, .key = "F1", .label = "Help", .compact = "", .priority = 7 };
        n += 1;
        actions[n] = .{ .id = .back, .key = "Esc", .label = "Clear", .compact = "", .priority = 9 };
        n += 1;
    } else {
        if (!m.help) {
            actions[n] = .{ .id = .help, .key = "?", .label = if (c.w >= 44) "Help" else "", .compact = "", .priority = 7 };
            n += 1;
        }
        actions[n] = .{ .id = .quit, .key = "q", .label = "Quit", .compact = if (c.w < 28 or (m.reading and !m.help)) "" else null, .priority = 8 };
        n += 1;
    }
    const inset = m.system.inset(c.w);
    const bar = c.view(.{ .x = inset, .w = c.w - 2 * inset, .h = 1 });
    const layout = m.footer.draw(bar, actions[0..n], .{
        .theme = m.system.theme,
        .padding = 0,
        .gap = if (c.w >= 90) 3 else 2,
        .keep_gap = c.w >= 28,
        .primary = if (trailing != 0) 0 else null,
        .trailing = trailing,
        .reserve = if (current != null and !m.help and !m.reading and c.w >= 36) &.{12} else &.{},
    }) catch unreachable;
    if (m.trace) |trace| trace.hints(bar, actions[0..n], &layout);
    c.restyle(m.system.styles.footer);
}

const PathWindow = struct {
    start: usize,
    end: usize,
    clipped: bool,
};

fn pathWindow(m: *const Model) PathWindow {
    return windowFor(m, m.inspection.?);
}

fn windowFor(m: *const Model, p: files.Inspection) PathWindow {
    const width = m.width - 2 * m.system.inset(m.width);
    if (p.cells <= width) return .{ .start = 0, .end = p.text.len, .clipped = false };
    // Find the last page in one pass. Repeated backwards stepping can
    // rescan a whole sequence of regional indicators for each flag.
    var tail: usize = 0;
    var skip = p.cells -| (width -| 1);
    while (tail < p.start and skip != 0) {
        const len = ui.grapheme.next(p.text[tail..]) orelse break;
        skip -|= ui.width(p.text[tail..][0..len]);
        tail += len;
    }
    const start = @min(p.start, tail);
    var room = width -| @as(usize, @intFromBool(start != 0));
    var end = start;
    while (ui.grapheme.next(p.text[end..])) |n| {
        const cells = ui.width(p.text[end..][0..n]);
        if (cells > room or (cells == room and end + n < p.text.len)) break;
        end += n;
        room -= cells;
    }
    return .{ .start = start, .end = end, .clipped = true };
}

fn pathHeading(m: *Model, c: Canvas, p: *files.Inspection) void {
    const window = windowFor(m, p.*);
    p.start = window.start;
    if (m.trace) |trace| trace.selected = trace.sink.note(.label, "path", ui.data.area(rows(c, 0, 1)), .{
        .content = ui.data.area(rows(c, 0, 1)).inset(m.system.inset(c.w), 0),
        .part = .title,
        .text_cells = p.cells,
        .focusable = true,
        .focused = m.focus,
    });
    const muted = m.system.style(.secondary, .{});
    var x = m.system.inset(c.w);
    if (window.start != 0) x += c.text(x, 0, "…", muted);
    const split = std.math.clamp(p.basename, window.start, window.end);
    x += c.text(x, 0, p.text[window.start..split], muted);
    x += c.text(x, 0, p.text[split..window.end], m.system.style(.title, .{}));
    if (window.end < p.text.len) _ = c.text(x, 0, "…", muted);
}

/// Re-evaluate after each key, including a Tab or filter change in the same
/// input batch. A data row or heading must show more than a clipping mark.
pub fn canIdentify(m: *const Model, label: Text) bool {
    if (m.inspection) |p| {
        const window = pathWindow(m);
        const start = @max(window.start, p.basename);
        const end = @min(window.end, p.text.len - 1);
        return end > start and std.mem.trim(u8, p.text[start..end], " ").len != 0;
    }
    if (m.height == 0 or (m.editing and !m.reading and m.height == 1)) return false;
    if (m.width >= 80) return true;
    if (m.reading and m.height < 3) return false;
    const inset = if (m.reading) preview.gutter(m.detail.lines().len, m.width) else m.system.inset(m.width);
    const prefix: usize = if (m.multi and !m.reading and m.width >= 9) 4 else 0;
    const room = m.width -| (2 * inset + prefix);
    const suffix: usize = @intFromBool(!m.reading and m.selected().?.kind == .directory);
    // Four cells leave room for a complete wide glyph and clipping marks,
    // even when matching a substring rather than showing the name's prefix.
    return room >= 4 or ui.width(label) + suffix <= room;
}

fn review(m: *Model, c: Canvas) void {
    const marks = &m.marks;
    const sys = m.system;
    marks.painted_index = null;
    if (c.w < 30 or c.h < 5) {
        _ = c.text(0, 0, "Grow to 30 × 5   Esc Back", sys.style(.warning, .{}));
        m.footer.invalidate();
        return;
    }
    var buf: [32]u8 = undefined;
    ui.workspace.heading(c, sys, .{
        .title = "Review paths",
        .meta = fmt(&buf, "{d}/{d}", .{ marks.selection.index + 1, marks.count() }) catch unreachable,
    });
    const list = rows(c, 1, c.h - 3);
    m.list = ui.data.area(list);
    marks.selection.fit(marks.count(), list.h);
    if (m.focus) marks.painted_index = marks.selection.index;
    for (0..@min(list.h, marks.count() - marks.selection.first)) |y| {
        const i = y + marks.selection.first;
        const p = marks.entries.items[i].path;
        const current = i == marks.selection.index;
        // Keep a distinguishing folder when the whole parent would not fit.
        const parent = p.text[1..p.basename];
        const folder = if (ui.width(parent) + 20 <= list.w) parent else std.fs.path.basename(parent);
        _ = ui.workspace.paintRow(rows(list, y, 1), sys, .{
            .label = p.text[p.basename .. p.text.len - 1],
            .meta = if (marks.failed == i) "Unavailable" else folder,
            .minimum = 8,
            .state = .{ .selected = current, .focused = current and m.focus },
        });
    }
    pathHeading(m, rows(c, c.h - 2, 1), marks.current());
    const actions = [_]Action{
        .{ .id = .send, .key = "Enter", .label = if (marks.failed != null) "Retry" else "Send", .priority = 10 },
        .{ .id = .remove, .key = "Space", .label = "Remove", .compact = "Drop", .priority = 9 },
        .{ .key = "↑↓", .label = "Move" },
        .{ .key = "←→", .label = "Path" },
        .{ .id = .back, .key = "Esc", .label = "Back", .compact = "", .priority = 10 },
        .{ .id = .quit, .key = "q", .label = "Quit" },
    };
    const bar = rows(c, c.h - 1, 1);
    const layout = m.footer.draw(bar, &actions, .{ .theme = sys.theme, .padding = 0, .primary = 0, .trailing = 4 }) catch unreachable;
    if (m.trace) |trace| trace.hints(bar, &actions, &layout);
    bar.restyle(sys.styles.footer);
}

pub fn draw(m: *Model, c: Canvas, focused: bool) void {
    m.focus = focused;
    m.path_hint = false;
    m.list = .{};
    m.pane = .{};
    c.clear(m.system.style(.body, .{}));
    if (m.marks.reviewing) {
        review(m, c);
        if (!focused) m.footer.invalidate();
        return;
    }
    const two_rows = (m.editing and !m.reading and !m.help) or m.inspection != null;
    const footer: usize = @intFromBool(c.h >= 2 and (!two_rows or c.h > 2));
    const main = rows(c, 0, c.h -| footer);
    if (m.inspection != null) {
        pathHeading(m, main, &m.inspection.?);
        if (main.h > 1) {
            const panes = ui.workspace.split(main, m.system, .{ .detail_only = m.reading });
            if (panes.list.w > 0) drawList(m, rows(panes.list, 1, main.h - 1));
            if (panes.detail) |detail| drawDetail(m, detail, 1, false);
        }
    } else if (m.help) {
        help(m, main);
    } else {
        const editing = m.editing and !m.reading;
        const filter: usize = @intFromBool(editing);
        const header: usize = @intFromBool(main.h > filter + 1);
        const top = header + filter;
        const panes = ui.workspace.split(main, m.system, .{ .detail_only = m.reading });
        if (panes.list.w > 0) {
            if (header > 0) listHeading(m, panes.list);
            if (editing) {
                const field = rows(panes.list, header, 1);
                const x = m.system.inset(field.w);
                const left = if (field.w >= x + 3) x + 2 else 0;
                if (left > 0) _ = field.text(x, 0, "/", m.system.style(.accent, .{}));
                var theme = m.system.theme;
                theme.selected = theme.bg;
                const input = field.view(.{ .x = left, .w = field.w - left, .h = 1 });
                ui.widgets.field(input, &m.query, "Filter", focused, theme);
                input.restyle(m.system.styles.field);
                if (m.trace) |trace| _ = trace.sink.note(.field, "filter", ui.data.area(input), .{
                    .focusable = true,
                    .focused = focused,
                    .part = .field,
                    .text_cells = ui.width(m.query.text()),
                });
            }
            drawList(m, rows(panes.list, top, main.h -| top));
        }
        if (panes.detail) |detail| drawDetail(m, detail, top, header != 0);
    }
    if (m.notice != null and c.h > 0)
        notice(m, rows(c, c.h - 1, 1))
    else if (footer != 0)
        legend(m, rows(c, c.h - 1, 1))
    else
        m.footer.invalidate();
    if (!focused) m.footer.invalidate();
}

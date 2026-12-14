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
        const measured = ui.workspace.paintRow(rows(c, y, 1), sys, .{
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

const guide = [_][2]Text{
    .{ "Enter", "Open folder or choose path" },
    .{ "↑ ↓", "Move one row" },
    .{ "PgUp PgDn", "Move one page" },
    .{ "Home End", "First or last row" },
    .{ "← Backspace", "Parent directory" },
    .{ ".", "Show or hide dotfiles" },
    .{ "Ctrl+R", "Reload current directory" },
    .{ "/", "Filter by name" },
    .{ "Esc", "Clear filter or go back" },
    .{ "Tab", "Switch list and preview" },
    .{ "F2", "Inspect escaped path" },
    .{ "← →", "Scroll text in preview" },
    .{ "Wheel", "Scroll under pointer" },
    .{ "q", "Quit without choosing" },
};

fn help(m: *Model, c: Canvas) void {
    const h: usize = @intFromBool(c.h > 1);
    if (h > 0) ui.workspace.heading(c, m.system, .{ .title = "Files help" });
    const body = rows(c, h, c.h -| h);
    m.pane = ui.data.area(body);
    m.help_first = @min(m.help_first, guide.len -| body.h);
    const inset = m.system.inset(c.w);
    const x = inset + @min(14, c.w / 2);
    for (guide[m.help_first..][0..@min(body.h, guide.len - m.help_first)], 0..) |pair, i| {
        ui.workspace.middle(rows(body, i, 1).view(.{ .x = inset, .w = x -| inset -| 1, .h = 1 }), pair[0], m.system.style(.title, .{}));
        _ = body.text(x, i, pair[1], m.system.style(.secondary, .{}));
    }
}

fn notice(m: *Model, c: Canvas) void {
    const why = m.notice.?;
    const message: Text = switch (why) {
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
    var actions: [11]Action = undefined;
    var n: usize = 0;
    const editing = m.editing and !m.reading and !m.help;
    const current = m.selected();
    if (m.inspection != null) {
        const e = current.?;
        if (canIdentify(m, e.display) and !m.rejected) {
            actions[n] = .{ .id = .accept, .key = "Enter", .label = if (e.kind == .directory) "Open" else "Choose", .compact = if (c.w < 26) "" else null, .priority = 10 };
            n += 1;
        }
        if (pathWindow(m).clipped) {
            actions[n] = .{ .key = "←→", .label = "Scroll", .priority = 6 };
            actions[n + 1] = .{ .key = "Home", .label = "Start" };
            actions[n + 2] = .{ .key = "End", .label = "Tail", .priority = 5 };
            n += 3;
        }
    } else if (m.help or m.reading) {
        actions[n] = .{ .id = .back, .key = "Esc", .label = if (m.help) "Close" else "List", .compact = "", .priority = 10 };
        n += 1;
        if ((if (m.help) guide.len else m.detail.lines().len) > m.pane.h) {
            actions[n] = .{ .key = "↑↓", .label = "Scroll" };
            n += 1;
        }
        if (!m.help and m.detail.width > preview.contentWidth(m.detail.lines().len, m.pane.w)) {
            actions[n] = .{ .key = "←→", .label = "Pan" };
            n += 1;
        }
    } else {
        if (current) |e| if (canIdentify(m, e.display) and !m.rejected) {
            actions[n] = .{ .id = .accept, .key = "Enter", .label = if (e.kind == .directory) "Open" else "Choose", .compact = if (c.w < 26) "" else null, .priority = 10 };
            n += 1;
        };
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
        actions[n] = .{ .id = .back, .key = "Esc", .label = "Clear", .compact = "", .priority = 9 };
        n += 1;
    } else {
        if (!m.help) {
            actions[n] = .{ .id = .help, .key = "?", .label = if (c.w >= 44) "Help" else "", .compact = "", .priority = 7 };
            n += 1;
        }
        actions[n] = .{ .id = .quit, .key = "q", .label = "Quit", .compact = if (c.w < 28) "" else null, .priority = 8 };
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
    const p = m.inspection.?;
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

fn pathHeading(m: *Model, c: Canvas) void {
    const window = pathWindow(m);
    const p = &m.inspection.?;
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
    const room = m.width -| (2 * inset);
    const suffix: usize = @intFromBool(!m.reading and m.selected().?.kind == .directory);
    // Four cells leave room for a complete wide glyph and clipping marks,
    // even when matching a substring rather than showing the name's prefix.
    return room >= 4 or ui.width(label) + suffix <= room;
}

pub fn draw(m: *Model, c: Canvas, focused: bool) void {
    m.focus = focused;
    m.path_hint = false;
    m.list = .{};
    m.pane = .{};
    c.clear(m.system.style(.body, .{}));
    const two_rows = (m.editing and !m.reading and !m.help) or m.inspection != null;
    const footer: usize = @intFromBool(c.h >= 2 and (!two_rows or c.h > 2));
    const main = rows(c, 0, c.h -| footer);
    if (m.inspection != null) {
        pathHeading(m, main);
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

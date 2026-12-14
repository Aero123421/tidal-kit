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
    const name = std.fs.path.basename(m.display);
    var pos: [32]u8 = undefined;
    const meta = fmt(&pos, "{d}/{d}{s}", .{ @min(m.selection.index + 1, m.count), m.count, if (m.dir.truncated) "+" else "" }) catch unreachable;
    var buf: [2048]u8 = undefined;
    const title = if (name.len == 0) m.display else fmt(&buf, "{s}/", .{name}) catch name;
    ui.workspace.heading(c, m.system, .{
        .title = title,
        .meta = meta,
        .context = if (name.len == 0) "" else m.display[0 .. m.display.len - name.len],
    });
}

fn drawList(m: *Model, c: Canvas) void {
    m.list = ui.data.area(c);
    const sys = m.system;
    m.selection.fit(m.count, c.h);
    if (m.count == 0) {
        const reason: Text = if (m.dir.entries.len == 0) "Empty directory" else if (m.query.text().len != 0) "No matches" else "No visible entries";
        _ = c.text(sys.inset(c.w), 0, reason, sys.style(.secondary, .{}));
        return;
    }
    const query = ui.search.Query.init(m.query.text());
    for (0..@min(c.h, m.count - m.selection.first)) |y| {
        const i = y + m.selection.first;
        const e = m.dir.entries[m.indices[i]];
        const dir = e.kind == .directory;
        var name: [2048]u8 = undefined;
        var size: [32]u8 = undefined;
        const label = if (dir) fmt(&name, "{s}/", .{e.display}) catch e.display else e.display;
        const selected = i == m.selection.index;
        _ = ui.workspace.row(rows(c, y, 1), sys, .{
            .label = label,
            .strong = dir,
            .meta = if (c.w >= 36 and e.size != null) capacity(&size, e.size.?) else "",
            .match = if (m.query.text().len == 0) null else query.find(e.display),
            .state = .{ .selected = selected, .focused = selected and m.focus and !m.reading and !m.editing, .hovered = m.hover == i, .pressed = m.pressed == i },
        });
    }
}

fn drawDetail(m: *Model, c: Canvas, top: usize, header: bool) void {
    const body = rows(c, top, c.h -| top);
    m.pane = ui.data.area(body);
    const e = m.selected() orelse return;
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
        if (m.reading and m.focus and inset > 0)
            body.put(inset - 1, 0, ' ', m.system.style(.marker, .{ .focused = true }));
        _ = body.text(inset, 0, d.message, m.system.style(.secondary, .{}));
        return;
    }
    preview.draw(body, m.system, if (e.kind == .directory) "" else e.display, lines, d.first, d.column, m.focus and m.reading);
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

fn legend(m: *Model, c: Canvas) void {
    var actions: [9]Action = undefined;
    var n: usize = 0;
    const editing = m.editing and !m.reading and !m.help;
    const current = m.selected();
    if (m.help or m.reading) {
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
        if (current) |e| {
            actions[n] = .{ .id = .accept, .key = "Enter", .label = if (e.kind == .directory) "Open" else "Choose", .compact = "", .priority = 10 };
            n += 1;
        }
        if (m.count > 1 and c.w >= 64) {
            actions[n] = .{ .key = "↑↓", .label = "Move" };
            n += 1;
        }
        if (!editing) {
            if (m.dir.entries.len != 0) {
                actions[n] = .{ .id = .filter, .key = "/", .label = "Filter", .priority = 5 };
                n += 1;
            }
            if (std.fs.path.dirname(m.dir.path) != null and (c.w >= 66 or current == null)) {
                actions[n] = .{ .id = .parent, .key = "←", .label = "Parent", .priority = if (current == null) 9 else 2 };
                n += 1;
            }
        }
        if (current != null and (editing or c.w >= 48)) {
            actions[n] = .{ .id = .tab, .key = "Tab", .label = "Preview", .priority = 3 };
            n += 1;
        }
        if (!editing and (c.w >= 80 or current == null)) {
            actions[n] = .{ .id = .hidden, .key = ".", .label = if (m.hidden) "Hide dotfiles" else "Hidden", .priority = 1 };
            n += 1;
        }
    }
    const trailing = n;
    if (editing) {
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
    const tight = c.w < 61;
    const inset: usize = if (tight) m.system.inset(c.w) else 0;
    const bar = c.view(.{ .x = inset, .w = c.w - 2 * inset, .h = 1 });
    _ = m.footer.draw(bar, actions[0..n], .{
        .theme = m.system.theme,
        .padding = if (tight) 0 else 1,
        .gap = if (tight) 2 else 1,
        .primary = if (trailing != 0) 0 else null,
        .trailing = trailing,
        .reserve = if (current != null and !m.help and !m.reading and c.w >= 36) &.{12} else &.{},
    }) catch unreachable;
    c.restyle(m.system.styles.footer);
}

pub fn draw(m: *Model, c: Canvas, focused: bool) void {
    m.focus = focused;
    m.list = .{};
    m.pane = .{};
    c.clear(m.system.style(.body, .{}));
    const two_rows = m.editing and !m.reading and !m.help;
    const footer: usize = @intFromBool(c.h >= 2 and (!two_rows or c.h > 2));
    const main = rows(c, 0, c.h -| footer);
    if (m.help) {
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
            }
            drawList(m, rows(panes.list, top, main.h -| top));
        }
        if (panes.detail) |detail| drawDetail(m, detail, top, header != 0);
    }
    if (footer != 0 and m.notice.len == 0) legend(m, rows(c, c.h - 1, 1)) else {
        m.footer.invalidate();
        if (c.h > 0 and m.notice.len != 0) _ = c.text(m.system.inset(c.w), c.h - 1, m.notice, m.system.style(.warning, .{}));
    }
    if (!focused) m.footer.invalidate();
}

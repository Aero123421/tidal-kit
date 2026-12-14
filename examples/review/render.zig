const std = @import("std");
const ui = @import("tidal");
const Model = @import("model.zig");
const store = @import("store.zig");
const chrome = @import("chrome.zig");
const harbor = @import("harbor.zig");

const Text = []const u8;
const Canvas = ui.Canvas;
const palette = chrome.palette;
const theme = palette.base;
const rail = chrome.rail;
const gold = theme.accent;
const ink = chrome.ink;
const bold = chrome.bold;
const line = chrome.line;
const part = chrome.part;

fn title(m: *Model, c: Canvas, split: bool) void {
    c.clear(ink(theme.fg, rail));
    const scope: Text = switch (m.source) {
        .worktree => "Working tree",
        .unstaged => "Unstaged",
        .staged => "Staged",
        .branch => "Base",
    };
    var x: usize = @intFromBool(c.w >= 2);
    var right = c.w -| x;
    if (c.w >= 56) {
        chrome.mark(part(c, x, 5), rail);
        x += 7;
    }
    if (m.list.files.len > 0) {
        const mode: Text = if (m.overlay == .map) "Map" else if (split) "Split" else "Unified";
        if (c.w >= 26) {
            right -= mode.len;
            _ = c.text(right, 0, mode, bold(chrome.blue, rail));
            right -|= 3;
        }
        var buf: [56]u8 = undefined;
        const status = std.fmt.bufPrint(&buf, "{d}/{d} viewed", .{ m.list.viewed, m.list.files.len }) catch unreachable;
        const min_scope = if (m.source == .branch) @as(usize, 12) else scope.len;
        if (right >= x + min_scope + status.len + 4) {
            right -= status.len;
            _ = c.text(right, 0, status, ink(if (m.list.viewed > 0) palette.added else theme.fg, rail));
            right -= 3;
        }
        const changes = chrome.Counts{ .added = m.list.added, .removed = m.list.removed };
        if (right >= x + min_scope + changes.width() + 12) {
            right -= changes.width();
            changes.draw(part(c, right, changes.width()), rail);
            right -= 3;
            if (right >= x + min_scope + 35 and m.list.added +| m.list.removed > 0) {
                right -= 10;
                changes.bar(part(c, right, 10), rail);
                right -= 2;
            }
        }
    }
    const scope_width = if (m.source == .branch) 5 + @min(@as(usize, 20), ui.width(m.source.branch)) else scope.len;
    const room = right -| x -| scope_width -| 3;
    if (room >= 6) {
        const project = std.fs.path.basename(m.repo.root);
        const used = @min(26, room, ui.width(project));
        ui.widgets.label(part(c, x, used), project, .left, bold(theme.fg, rail));
        x += used;
        x += c.text(x, 0, " / ", ink(theme.muted, rail));
    }
    const area = part(c, x, right -| x);
    if (m.source == .branch and area.w > 6) {
        _ = area.text(0, 0, "Base ", ink(theme.muted, rail));
        ui.widgets.label(part(area, 5, area.w - 5), m.source.branch, .left, bold(gold, rail));
    } else ui.widgets.label(area, scope, .left, bold(gold, rail));
}

fn pathLabel(c: Canvas, path: Text, style: ui.Style) void {
    if (c.w == 0) return;
    ui.widgets.pathLabel(c, path, ink(theme.muted, style.bg), style);
}

fn fileRow(m: *Model, row: Canvas, i: usize, mono: bool) void {
    const selected = i == m.selection.index;
    const file = m.list.files[i];
    const done = m.list.visits[i].viewed;
    const bg: ui.Color = if (selected) (if (m.files_focused) chrome.key else 0x29324c) else rail;
    const fg = if (done and !selected) theme.muted else theme.fg;
    if (selected) {
        row.clear(ink(fg, bg));
        row.put(0, 0, if (mono) '>' else '▌', bold(if (m.files_focused) gold else chrome.blue, bg));
    }
    const status = switch (file.status) {
        'A' => palette.added,
        'D', 'U' => palette.removed,
        else => gold,
    };
    if (done) row.put(1, 0, 'x', bold(palette.added, bg));
    row.put(2, 0, file.status, ink(if (done) theme.muted else status, bg));
    var right = row.w -| 1;
    if (row.w >= 27) {
        if (file.added) |added| {
            const changes = chrome.Counts{ .added = added, .removed = file.removed.? };
            const width = std.fmt.count("+{d} -{d}", .{ m.list.max_added, m.list.max_removed });
            // Leave space for a distinguishing parent in long paths. At
            // smaller widths a filename takes priority over aligned totals.
            const path = m.list.labels[i];
            if (width + 24 <= right or (path.len <= right * ui.unicode.max_glyph_bytes and ui.width(path) + width + 5 <= right)) {
                right -= width;
                changes.aligned(part(row, right, width), std.fmt.count("-{d}", .{m.list.max_removed}), bg, selected);
                right -= 1;
            } else if (selected and changes.width() + 24 <= right) {
                right -= changes.width();
                changes.draw(part(row, right, changes.width()), bg);
                right -= 1;
            }
        } else {
            right -= 3;
            _ = row.text(right, 0, "bin", ink(theme.muted, bg));
            right -= 1;
        }
    }
    var style = if (selected) bold(fg, bg) else ink(fg, bg);
    style.attrs.reverse = mono and selected and m.files_focused;
    pathLabel(part(row, 4, right -| 4), m.list.labels[i], style);
}

fn files(m: *Model, c: Canvas, mono: bool, sidebar: bool) void {
    c.clear(ink(theme.fg, rail));
    // Reserve space only above a roomy sidebar. The patch never loses a row.
    const scene_height = if (sidebar and !mono and !m.compact and c.h >= 18)
        @min(9, c.h / 3)
    else
        0;
    if (scene_height > 0) {
        harbor.draw(c.view(.{ .w = c.w, .h = scene_height }), m.list.viewed, m.list.files.len);
    }
    const top = if (c.h >= 2) scene_height + 1 else 0;
    if (top != 0) {
        const heading = line(c, scene_height);
        heading.clear(ink(theme.fg, theme.selected));
        _ = heading.print(1, 0, "{s}Files   {d}", .{ if (m.files_focused) "> " else "", m.list.files.len }, bold(if (m.files_focused) gold else theme.fg, theme.selected));
        if (heading.w >= 25) {
            ui.widgets.label(part(heading, 15, heading.w - 17), "f find", .right, ink(chrome.blue, theme.selected));
        }
    }
    const rows = c.view(.{ .y = top, .w = c.w, .h = c.h - top });
    m.files_rect = .{ .x = rows.ox, .y = rows.oy, .w = rows.w, .h = rows.h };
    // A distant jump should land among its neighbors instead of directly
    // against the footer. Single steps keep the current window stable.
    if (m.selection.index > m.selection.first +| rows.h or m.selection.index +| 1 < m.selection.first)
        m.selection.first = m.selection.index -| (rows.h / 2);
    m.selection.fit(m.list.files.len, rows.h);
    const first = m.selection.first;
    const end = @min(first + rows.h, m.list.files.len);
    for (first..end) |i| fileRow(m, line(rows, i - first), i, mono);
    ui.widgets.scrollbar(rows, m.list.files.len, first, theme);
}

fn empty(m: *Model, c: Canvas, mono: bool) void {
    const msg: Text = switch (m.source) {
        .worktree => "No tracked changes",
        .unstaged => "No unstaged changes",
        .staged => "No staged changes",
        .branch => "No changes since the merge base",
    };
    const art = !mono and !m.compact and c.w >= 32 and c.h >= 12;
    const w = @min(64, c.w -| 4);
    const h: usize = if (art) @min(11, c.h - 6, w / 4) else 0;
    const y = (c.h -| (h + 5)) / 2;
    if (art) harbor.draw(c.view(.{ .x = (c.w - w) / 2, .y = y, .w = w, .h = h }), 0, 0);
    const row = y + h + @as(usize, @intFromBool(art));
    ui.widgets.label(line(c, row), msg, .center, bold(theme.fg, theme.bg));
    if (c.h >= 4 and c.w >= 13) {
        const action: Text = if (c.w >= 42) "Review the last commit" else "last commit";
        const refresh: Text = if (c.w >= 42) "Refresh" else "refresh";
        const both = c.w >= action.len + refresh.len + 10;
        const width = action.len + 2 + if (both) refresh.len + 6 else 0;
        const keys = part(line(c, row + 2), (c.w - width) / 2, width);
        const cap = if (mono) bold(gold, theme.bg) else bold(gold, chrome.key);
        _ = keys.text(0, 0, "l", cap);
        _ = keys.text(2, 0, action, ink(theme.fg, theme.bg));
        if (both) {
            _ = keys.text(width - refresh.len - 2, 0, "r", cap);
            _ = keys.text(width - refresh.len, 0, refresh, ink(theme.fg, theme.bg));
        }
    }
}

fn patch(m: *Model, c: Canvas, mono: bool) void {
    m.patch_rect = .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
    if (m.view()) |v| {
        v.layout = if (m.split) .split else .unified;
        const mode = m.preview.?.mode;
        if (mode.len > 0 and c.h >= 5) {
            _ = c.text(1, 0, mode, bold(gold, theme.bg));
            v.draw(c.view(.{ .y = 1, .w = c.w, .h = c.h - 1 }), palette);
        } else v.draw(c, palette);
        return;
    }
    if (m.list.files.len == 0) return empty(m, c, mono);
    const inside = c.view(c.bounds().inset(@min(2, c.w / 5), @min(1, c.h / 4)));
    pathLabel(line(inside, 0), m.list.labels[m.selection.index], bold(theme.fg, theme.bg));
    const msg = if (m.failure) |err| store.describe(err) else if (m.preview) |p| p.note else "Loading…";
    ui.widgets.label(line(inside, 1), msg, .left, ink(if (m.failure != null) palette.removed else gold, theme.bg));
    if (m.preview) |p| {
        var metadata = std.mem.splitScalar(u8, p.metadata, '\n');
        var y: usize = 3;
        while (y < inside.h) : (y += 1) {
            ui.widgets.label(line(inside, y), metadata.next() orelse break, .left, ink(theme.muted, theme.bg));
        }
    }
}

fn footer(m: *Model, c: Canvas, mono: bool) void {
    c.clear(ink(theme.muted, rail));
    if (m.overlay == .search) {
        const prompt: Text = if (m.rejected) "! Edit query " else " Find ";
        const x = c.text(0, 0, prompt, bold(if (m.rejected) palette.removed else gold, rail));
        ui.widgets.field(part(c, x, c.w -| x), &m.query, "Search this patch", true, theme);
        return;
    }
    if (m.notice.len != 0 or m.worker != null) {
        ui.widgets.label(part(c, 1, c.w -| 2), if (m.worker != null) "Reading Git changes…" else m.notice, .left, ink(gold, rail));
        return;
    }
    const hints: []const chrome.Hint = if (m.list.files.len == 0) &.{
        .{ "q", "quit" }, .{ "?", "keys" }, .{ "a", "working tree" }, .{ "i", "staged" }, .{ "u", "unstaged" },
    } else if (m.files_focused) &.{
        .{ "q", "quit" }, .{ "?", "keys" }, .{ "Enter", "open" },   .{ "j/k", "move" },
        .{ "m", "map" },  .{ "f", "find" }, .{ "Space", "viewed" }, .{ "r", "refresh" },
    } else &.{
        .{ "q", "quit" },       .{ "?", "keys" },   .{ "m", "map" },    .{ "f", "files" }, .{ "/", "find" },   .{ "n/p", "hunk" },
        .{ "Space", "viewed" }, .{ "[ ]", "file" }, .{ "s", "layout" }, .{ "z", "zoom" },  .{ "Tab", "list" }, .{ "r", "refresh" },
        .{ "v", "art" },
    };
    chrome.hints(c, hints, mono);
}

pub const help_lines = [_][2]Text{
    .{ "a / i / u", "Working tree / staged / unstaged" },
    .{ "m", "File map with additions and deletions" },
    .{ "l", "Review the last commit" },
    .{ "b", "Branch review from --base REF" },
    .{ "r", "Refresh files and clear review marks" },
    .{ "Tab", "Switch between files and patch" },
    .{ "f, Ctrl+P", "Find a file, Enter to open" },
    .{ "[ / ]", "Previous / next file" },
    .{ "Space", "Toggle viewed and go to next unread" },
    .{ "j / k", "Down / up one line or file" },
    .{ "n / p", "Next / previous hunk" },
    .{ "Click", "Select a line, file or hunk chart bar" },
    .{ "PgUp/PgDn", "Move one page" },
    .{ "g / G", "First / last row" },
    .{ "s", "Toggle split when space permits" },
    .{ "z", "Hide or restore the file sidebar" },
    .{ "v", "Toggle the harbor illustration" },
    .{ "← / →", "Pan horizontally, 0 resets" },
    .{ "/", "Find in patch, Enter to select" },
    .{ ". / ,", "Next / previous matching line" },
    .{ "Esc", "Clear match or close a prompt" },
    .{ "q", "Quit without writing to Git" },
};

fn dialog(m: *Model, c: Canvas) void {
    const help = m.overlay == .help;
    const width = @min(c.w, if (help) @as(usize, 59) else 76);
    const height = @min(c.h, if (help) @as(usize, help_lines.len + 2) else @min(18, @max(5, m.list.files.len + 3)));
    var surface = theme;
    surface.bg = rail;
    surface.accent = chrome.blue;
    surface.edge = 0x62739a;
    const caption = if (help) "Keys   j/k scroll   Esc back" else "Find file   Enter open   Esc back";
    const box = ui.scene.modal(c, if (width >= caption.len + 6) caption else if (width >= 14) "Esc back" else "Esc", .{
        .width = width,
        .height = height,
        .theme = surface,
        .dim = 0.73,
    });
    const inside = if (width >= 12 and height >= 4) box.body.view(box.body.bounds().inset(1, 0)) else box.frame;
    if (help) {
        inside.clear(surface.normal());
        m.help_first = @min(m.help_first, help_lines.len -| inside.h);
        for (help_lines[m.help_first..], 0..) |hint, i| {
            if (i >= inside.h) break;
            const row = line(inside, i);
            _ = row.text(0, 0, hint[0], bold(gold, rail));
            const x = if (row.w >= 38) 12 else ui.width(hint[0]) + 1;
            ui.widgets.label(part(row, x, row.w -| x), hint[1], .left, surface.normal());
        }
    } else m.list.picker.draw(inside, surface);
}

pub fn draw(m: *Model, c: Canvas, frame: ui.app.Frame) void {
    c.clear(theme.normal());
    m.files_rect = .{};
    m.patch_rect = .{};
    const mono = frame.mode == .mono;
    // Give the last row to controls before spending one on the title.
    const top: usize = @intFromBool(c.h >= 5 or (m.overlay == .map and c.h >= 4));
    const bottom: usize = @intFromBool(c.h >= 2 or m.overlay == .search);
    const h = c.h -| top -| bottom;
    const sidebar = !m.zoom and c.w >= 100 and h >= 3 and m.list.files.len > 0;
    const width = if (sidebar) @min(42, c.w - 73, c.w * (if (m.split) @as(usize, 28) else 30) / 100) else 0;
    const x = if (sidebar) width + 1 else 0;
    if (top != 0) title(m, line(c, 0), m.split and c.w - x >= ui.diff.View.split_min_width);
    m.map_size = .{ .y = top, .w = c.w, .h = c.h - top };
    if (m.overlay == .map) return m.map.draw(m.list, c.view(m.map_size), mono);
    if (sidebar) {
        files(m, c.view(.{ .y = top, .w = width, .h = h }), mono, true);
        c.fill(.{ .x = width, .y = top, .w = 1, .h = h }, '│', ink(theme.edge, theme.bg));
    }
    if (m.files_focused and !sidebar and m.list.files.len > 0) {
        files(m, c.view(.{ .y = top, .w = c.w, .h = h }), mono, false);
    } else patch(m, c.view(.{ .x = x, .y = top, .w = c.w - x, .h = h }), mono);
    if (bottom != 0) footer(m, line(c, c.h -| 1), mono);
    if (m.overlay == .files or m.overlay == .help) dialog(m, c);
}

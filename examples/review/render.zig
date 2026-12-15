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

fn title(m: *Model, c: Canvas, mode: Text, mono: bool) void {
    c.clear(ink(theme.fg, rail));
    const scope: Text = switch (m.source) {
        .worktree => "Working tree",
        .unstaged => "Unstaged",
        .staged => "Staged",
        .branch => "Base",
    };
    var x: usize = @intFromBool(c.w >= 2);
    var right = c.w -| x;
    const notice = if (m.worker != null) "Reading Git changes…" else m.notice;
    if (notice.len != 0 and (c.w < 80 or ui.width(notice) + 32 > c.w)) {
        ui.widgets.label(part(c, x, right -| x), notice, .left, bold(gold, rail));
        return;
    }
    if (!mono and c.w >= 56 and notice.len == 0) {
        chrome.mark(part(c, x, 5), rail);
        x += 7;
    }
    if (m.list.files.len > 0 and c.w >= 44) {
        right -= mode.len;
        _ = c.text(right, 0, mode, bold(chrome.blue, rail));
        right -|= 3;
        var buf: [56]u8 = undefined;
        const status = std.fmt.bufPrint(&buf, "{d}/{d} viewed", .{ m.list.viewed, m.list.files.len }) catch unreachable;
        const min_scope = if (m.source == .branch) @as(usize, 12) else scope.len;
        if (right >= x + min_scope + status.len + 4) {
            right -= status.len;
            _ = c.text(right, 0, status, ink(if (m.list.viewed > 0) palette.added else theme.fg, rail));
            right -= 3;
        }
        const changes = chrome.Counts{ .added = m.list.added, .removed = m.list.removed };
        if (notice.len == 0 and right >= x + min_scope + changes.width() + 12) {
            right -= changes.width();
            changes.draw(part(c, right, changes.width()), rail);
            right -= 3;
            if (!mono and right >= x + min_scope + 35 and m.list.added +| m.list.removed > 0) {
                right -= 10;
                changes.bar(part(c, right, 10), rail);
                right -= 2;
            }
        }
    }
    if (notice.len != 0) {
        ui.widgets.label(part(c, x, right -| x), notice, .left, bold(gold, rail));
        return;
    }
    const scope_width = if (m.source == .branch) 5 + @min(@as(usize, 20), ui.width(m.source.branch)) else scope.len;
    const room = right -| x -| scope_width -| 3;
    if (room >= 6) {
        const project = std.fs.path.basename(m.repo.root);
        const used = @min(26, room, ui.width(project));
        ui.workspace.middle(part(c, x, used), project, bold(theme.fg, rail));
        x += used;
        x += c.text(x, 0, " / ", ink(theme.muted, rail));
    }
    const area = part(c, x, right -| x);
    if (m.source == .branch and area.w > 6) {
        _ = area.text(0, 0, "Base ", ink(theme.muted, rail));
        ui.widgets.label(part(area, 5, area.w - 5), m.source.branch, .left, bold(gold, rail));
    } else ui.widgets.label(area, scope, .left, bold(gold, rail));
}

fn fileRow(m: *Model, row: Canvas, i: usize, mono: bool) void {
    const selected = i == m.selection.index;
    const file = m.list.files[i];
    const done = m.list.visits[i].viewed;
    const bg: ui.Color = if (selected) (if (m.files_focused) chrome.key else 0x29324c) else rail;
    const fg = if (done and !selected) theme.muted else theme.fg;
    if (selected) {
        row.clear(ink(fg, bg));
        if (m.files_focused) {
            var marker = bold(gold, bg);
            marker.attrs.reverse = true;
            row.put(0, 0, if (mono) '>' else '▌', marker);
        } else if (mono) row.put(0, 0, '·', bold(fg, bg));
    }
    const status = switch (file.status) {
        'A' => palette.added,
        'D', 'U' => palette.removed,
        else => gold,
    };
    if (done) row.put(1, 0, 'x', bold(palette.added, bg));
    row.put(2, 0, file.status, ink(if (done) theme.muted else status, bg));
    var right = row.w -| 1;
    // Use one pair of columns for the whole list, even as the selected
    // row changes. On narrow rails give the path those columns instead.
    const width = std.fmt.count("+{d} -{d}", .{ m.list.max_added, m.list.max_removed });
    if (right >= 4 + 15 + 1 + width) {
        right -= width;
        const totals = part(row, right, width);
        if (file.added) |added| {
            const changes = chrome.Counts{ .added = added, .removed = file.removed.? };
            changes.aligned(totals, std.fmt.count("-{d}", .{m.list.max_removed}), bg, selected);
        } else ui.widgets.label(totals, "bin", .right, ink(theme.muted, bg));
        right -= 1;
    }
    const style = if (selected) bold(fg, bg) else ink(fg, bg);
    m.list.drawPath(part(row, 4, right -| 4), i, ink(if (selected) fg else theme.muted, bg), style);
}

fn files(m: *Model, c: Canvas, mono: bool, sidebar: bool) void {
    c.clear(ink(theme.fg, rail));
    // Reserve space only above a roomy sidebar. The patch never loses a row.
    const scene_height = if (sidebar and !mono and m.art and c.h >= 18)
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
        const prefix: Text = if (m.files_focused) "> " else "";
        const style = bold(if (m.files_focused) gold else theme.fg, theme.selected);
        var buf: [48]u8 = undefined;
        const position = std.fmt.bufPrint(&buf, "{d}/{d}", .{ m.selection.index + 1, m.list.files.len }) catch unreachable;
        _ = heading.print(1, 0, "{s}Files   {s}", .{ prefix, position }, style);
        const used = 9 + prefix.len + position.len;
        if (!sidebar and heading.w < 44 and heading.w >= used + 12) {
            ui.widgets.label(part(heading, used, heading.w - used - 2), "f Filter", .right, ink(chrome.blue, theme.selected));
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
    const art = !mono and m.art and c.w >= 32 and c.h >= 12;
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

// Match diff.View's two-cell marker, numbered gutter and two-cell sign.
// The left pane is the narrower one on even widths.
pub fn splitWidth(v: *const ui.diff.View) usize {
    return @max(ui.diff.View.split_min_width, 2 * (32 + 2 + v.patch.digits + 1 + 2) + 1);
}

pub fn canSplit(m: *Model, width: usize) bool {
    const v = m.view() orelse return false;
    return m.split and width >= splitWidth(v);
}

// Keep the diff's interactive overview intact. Use the listing's escaped
// repository path instead of Git's side prefixes or quoted patch header.
fn patchTitle(m: *Model, c: Canvas, v: *ui.diff.View) void {
    if (!v.title_visible) return;
    const index = v.patch.rows[v.selectedRow() orelse return].hunk;
    const n = v.patch.hunks.len;
    const w = if (v.overview_rect.w > 0) v.overview_rect.x - c.ox -| 1 else c.w;
    const bar = part(c, 0, w);
    const style = bold(theme.fg, theme.selected);
    bar.clear(style);
    var left: usize = @intFromBool(w >= 20);
    var right = w -| left;
    if (w >= 10) {
        if (w >= 24) left += bar.text(left, 0, "Hunk ", style);
        left += bar.print(left, 0, "{d}/{d}", .{ index + 1, n }, style) + 2;
    }
    if (v.offset != 0 and right >= left + 12) left += bar.print(left, 0, "+{d} cols  ", .{v.offset}, style);
    const h = v.patch.hunks[index];
    const changes = chrome.Counts{
        .added = (if (index + 1 < n) v.patch.hunks[index + 1].additions_before else v.patch.stats.additions) - h.additions_before,
        .removed = (if (index + 1 < n) v.patch.hunks[index + 1].deletions_before else v.patch.stats.deletions) - h.deletions_before,
    };
    if (right >= left + changes.width() + 32) {
        right -= changes.width();
        changes.draw(part(bar, right, changes.width()), theme.selected);
        right -= 2;
    }
    m.list.drawPath(part(bar, left, right -| left), m.selection.index, ink(chrome.blue, theme.selected), style);
}

fn patch(m: *Model, c: Canvas, mono: bool) void {
    m.patch_rect = .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
    if (m.view()) |v| {
        v.layout = if (canSplit(m, c.w)) .split else .unified;
        const mode = m.preview.?.mode;
        const body = if (mode.len > 0 and c.h >= 5) blk: {
            _ = c.text(1, 0, mode, bold(gold, theme.bg));
            break :blk c.view(.{ .y = 1, .w = c.w, .h = c.h - 1 });
        } else c;
        // A wide window can fit the entire patch, clamping the scroll
        // origin of an n/p jump back to zero. On shrink, keep the hunk's
        // content below its header instead of stranding it on the last row.
        if (body.h < v.body_rect.h + @as(usize, @intFromBool(v.title_visible)) or
            (v.split_active and v.layout == .unified))
        {
            if (v.selectedRow()) |i| {
                if (v.patch.rows[i].kind == .header) v.selection.first = v.selection.index;
            }
        }
        // Without color the chart cannot distinguish additions from
        // deletions. Keep their signed counts and omit the hit area too.
        var colors = palette;
        if (mono) colors.overview = false;
        v.draw(body, colors);
        patchTitle(m, body, v);
        return;
    }
    if (m.list.files.len == 0) return empty(m, c, mono);
    const inside = c.view(c.bounds().inset(@min(2, c.w / 5), @min(1, c.h / 4)));
    m.list.drawPath(line(inside, 0), m.selection.index, ink(theme.muted, theme.bg), bold(theme.fg, theme.bg));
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

fn footer(m: *Model, c: Canvas) void {
    c.clear(ink(theme.muted, rail));
    if (m.overlay == .search) {
        m.footer.invalidate();
        const prompt: Text = if (m.rejected) "! Edit query " else " Find ";
        const x = c.text(0, 0, prompt, bold(if (m.rejected) palette.removed else gold, rail));
        ui.widgets.field(part(c, x, c.w -| x), &m.query, "Search this patch", true, theme);
        return;
    }
    @import("legend.zig").draw(m, c);
}

pub const help_lines = [_][2]Text{
    .{ "Tab", "Switch files / patch" },
    .{ "f, Ctrl+P", "Filter file paths" },
    .{ "/", "Find text in this patch" },
    .{ "n / p", "Next / previous hunk" },
    .{ "a / i / u", "Working tree / staged / unstaged" },
    .{ "m", "File map with additions and deletions" },
    .{ "l", "Review the last commit" },
    .{ "b", "Branch review from --base REF" },
    .{ "r", "Refresh files and clear review marks" },
    .{ "[ / ]", "Previous / next file" },
    .{ "Space", "Toggle viewed and go to next unread" },
    .{ "j / k", "Down / up one line or file" },
    .{ "Click", "Select a line, file or hunk chart bar" },
    .{ "PgUp/PgDn", "Move one page" },
    .{ "g / G", "First / last row" },
    .{ "s", "Toggle split when space permits" },
    .{ "t", "Switch old/new on a paired line" },
    .{ "z", "Hide or restore the file sidebar" },
    .{ "v", "Toggle the harbor illustration" },
    .{ "← / →", "Pan horizontally, 0 resets" },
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
    const caption = if (help) "Keys   j/k scroll" else "Find file";
    const box = ui.scene.modal(c, if (width >= caption.len + 6) caption else if (help) "Keys" else "Find", .{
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
    // Shrink the sidebar a little at its breakpoint instead of losing
    // the split just as a wider terminal starts showing both panes.
    const preferred = @min(42, c.w * 31 / 100);
    const limit = if (m.split and m.view() != null) @max(16, c.w -| (splitWidth(m.view().?) + 1)) else preferred;
    const width = if (sidebar) @min(preferred, limit) else 0;
    const x = if (sidebar) width + 1 else 0;
    if (top != 0) {
        const mode: Text = if (m.overlay == .map)
            "Map"
        else if (m.files_focused and !sidebar)
            "Files"
        else if (m.view() == null)
            "Details"
        else if (canSplit(m, c.w - x))
            "Split"
        else
            "Unified";
        title(m, line(c, 0), mode, mono);
    }
    m.map_size = .{ .y = top, .w = c.w, .h = c.h - top };
    if (m.overlay == .map) return m.map.draw(m.list, c.view(m.map_size), mono, &m.footer);
    if (sidebar) {
        files(m, c.view(.{ .y = top, .w = width, .h = h }), mono, true);
        c.fill(.{ .x = width, .y = top, .w = 1, .h = h }, '│', ink(theme.edge, theme.bg));
    }
    if (m.files_focused and !sidebar and m.list.files.len > 0) {
        files(m, c.view(.{ .y = top, .w = c.w, .h = h }), mono, false);
    } else patch(m, c.view(.{ .x = x, .y = top, .w = c.w - x, .h = h }), mono);
    if (m.overlay == .files or m.overlay == .help) dialog(m, c.view(.{ .w = c.w, .h = c.h - bottom }));
    if (bottom != 0) footer(m, line(c, c.h -| 1)) else m.footer.invalidate();
}

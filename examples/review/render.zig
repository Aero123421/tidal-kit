const std = @import("std");
const ui = @import("tidal");
const Model = @import("model.zig");
const store = @import("store.zig");
const Text = []const u8;
const Canvas = ui.Canvas;

const palette = ui.diff.Theme{
    .base = .{
        .bg = 0x10151c,
        .fg = 0xe2e8ec,
        .muted = 0x99aab9,
        .accent = 0x90cafa,
        .selected = 0x243345,
        .edge = 0x364453,
    },
    .added = 0x81dfb2,
    .removed = 0xff9e91,
};
const theme = palette.base;
const rail = 0x171e27;
const gold = 0xf0c77f;

fn ink(fg: ui.Color, bg: ui.Color) ui.Style {
    return .{ .fg = fg, .bg = bg };
}

fn bold(fg: ui.Color, bg: ui.Color) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = true } };
}

fn line(c: Canvas, y: usize) Canvas {
    return c.view(.{ .y = y, .w = c.w, .h = 1 });
}

fn part(c: Canvas, start: usize, width: usize) Canvas {
    return c.view(.{ .x = start, .w = width, .h = 1 });
}

fn title(m: *Model, c: Canvas, split: bool) void {
    c.clear(ink(theme.fg, rail));
    const scope: Text = switch (m.source) {
        .worktree => "Working tree",
        .unstaged => "Unstaged",
        .staged => "Staged",
        .branch => "Branch",
    };
    const mode: Text = if (split) "Split" else "Unified";
    var right = c.w -| 1;
    var x: usize = 1;
    if (c.w >= 57) x += c.text(x, 0, "REVIEW", bold(gold, rail)) + 2;
    if (c.w >= 26) {
        right -= mode.len;
        _ = c.text(right, 0, mode, bold(theme.accent, rail));
        right -|= 3;
    }
    if (c.w >= 43) {
        var buf: [48]u8 = undefined;
        const status = std.fmt.bufPrint(&buf, "{d}/{d} viewed", .{ m.list.viewed, m.list.files.len }) catch unreachable;
        if (right >= x + scope.len + status.len + 2) {
            right -= status.len;
            _ = c.text(right, 0, status, ink(if (m.list.viewed > 0) palette.added else theme.fg, rail));
            right -|= 3;
        }
    }
    if (c.w >= 80) {
        var buf: [50]u8 = undefined;
        const plus = std.fmt.bufPrint(&buf, "+{d}", .{m.list.added}) catch unreachable;
        const minus = std.fmt.bufPrint(buf[plus.len..], "-{d}", .{m.list.removed}) catch unreachable;
        const cells = plus.len + 1 + minus.len;
        if (right >= x + scope.len + cells + 2) {
            right -= cells;
            _ = c.text(right, 0, plus, bold(palette.added, rail));
            _ = c.text(right + plus.len + 1, 0, minus, bold(palette.removed, rail));
            right -|= 3;
        }
    }
    if (c.w >= 80) {
        const project = std.fs.path.basename(m.repo.root);
        const width = @min(25, right -| (x + scope.len + 4));
        const used = @min(width, ui.width(project));
        if (used > 0) {
            ui.widgets.label(part(c, x, used), project, .left, bold(theme.fg, rail));
            x += used + 2;
        }
    }
    const area = part(c, x, right -| x);
    if (m.source == .branch and area.w >= 12) {
        _ = area.text(0, 0, "Base ", ink(theme.muted, rail));
        ui.widgets.label(part(area, 5, area.w - 5), m.source.branch, .left, bold(theme.fg, rail));
    } else ui.widgets.label(area, scope, .left, bold(theme.fg, rail));
}

fn pathLabel(c: Canvas, path: Text, style: ui.Style) void {
    if (c.w == 0) return;
    if (path.len > c.w and ui.width(path) > c.w) {
        if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| {
            const name = path[slash + 1 ..];
            if (ui.width(name) + 2 <= c.w) {
                _ = c.text(0, 0, "…/", style);
                _ = c.text(2, 0, name, style);
                return;
            }
        }
    }
    ui.widgets.label(c, path, .left, style);
}

fn files(m: *Model, c: Canvas) void {
    c.clear(ink(theme.fg, rail));
    const heading = line(c, 0);
    heading.clear(ink(theme.fg, theme.selected));
    _ = heading.print(1, 0, "{s}Files   {d}", .{ if (m.files_focused) "> " else "", m.list.files.len }, bold(if (m.files_focused) gold else theme.fg, theme.selected));
    const rows = c.h -| 1;
    m.files_rect = .{ .x = c.ox, .y = c.oy + 1, .w = c.w, .h = rows };
    m.selection.fit(m.list.files.len, rows);
    const first = m.selection.first;
    const end = @min(first + rows, m.list.files.len);
    for (first..end) |i| {
        const row = line(c, i - first + 1);
        const selected = i == m.selection.index;
        const file = m.list.files[i];
        const done = m.list.visits[i].viewed;
        const bg = if (selected) @as(ui.Color, 0x253c50) else rail;
        const fg = if (done) theme.muted else theme.fg;
        if (selected) {
            row.clear(ink(fg, bg));
            row.put(0, 0, '>', bold(gold, bg));
        }
        row.put(2, 0, if (done) 'x' else file.status, bold(if (done) theme.muted else switch (file.status) {
            'A' => palette.added,
            'D', 'U' => palette.removed,
            else => gold,
        }, bg));
        var right = row.w -| 1;
        if (row.w >= 29) {
            var buf: [48]u8 = undefined;
            const count: Text = if (file.added) |n|
                std.fmt.bufPrint(&buf, "+{d} -{d}", .{ n, file.removed.? }) catch unreachable
            else
                "bin";
            if (count.len + 13 <= right) {
                right -= count.len;
                _ = row.text(right, 0, count, ink(theme.muted, bg));
                right -= 1;
            }
        }
        pathLabel(part(row, 4, right -| 4), m.list.labels[i], if (selected) bold(fg, bg) else ink(fg, bg));
    }
    ui.widgets.scrollbar(c.view(.{ .y = 1, .w = c.w, .h = rows }), m.list.files.len, first, theme);
}

fn patch(m: *Model, c: Canvas) void {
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
    const inside = c.view(c.bounds().inset(@min(2, c.w / 5), @min(1, c.h / 4)));
    if (m.list.files.len == 0) {
        const msg: Text = switch (m.source) {
            .worktree => "No tracked changes",
            .unstaged => "No unstaged changes",
            .staged => "No staged changes",
            .branch => "No changes since the merge base",
        };
        ui.widgets.label(line(inside, 0), msg, .left, bold(theme.fg, theme.bg));
        ui.widgets.label(line(inside, 2), "r refresh    a working tree    i staged    u unstaged", .left, ink(theme.muted, theme.bg));
        return;
    }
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

fn footer(m: *Model, c: Canvas) void {
    c.clear(ink(theme.muted, rail));
    if (m.overlay == .search) {
        const label: Text = if (m.rejected) "! Edit query " else " Find ";
        const x = c.text(0, 0, label, bold(if (m.rejected) palette.removed else gold, rail));
        ui.widgets.field(part(c, x, c.w -| x), &m.query, "Search this patch", true, theme);
        return;
    }
    if (m.notice.len != 0 or m.worker != null) {
        ui.widgets.label(part(c, 1, c.w -| 2), if (m.worker != null) "Reading Git changes…" else m.notice, .left, ink(gold, rail));
        return;
    }
    const hints = [_][2]Text{
        .{ "q", "quit" },       .{ "?", "keys" },                                     .{ "f", "files" },  .{ "[ ]", "file" }, .{ "/", "find" },
        .{ "Space", "viewed" }, .{ "Tab", if (m.files_focused) "patch" else "list" }, .{ "n p", "hunk" }, .{ "s", "split" },  .{ "r", "refresh" },
    };
    var x: usize = 1;
    if (c.w < 7) c.put(0, 0, 'q', bold(theme.fg, rail));
    for (hints) |hint| {
        if (x + hint[0].len + 1 + hint[1].len > c.w) break;
        x += c.text(x, 0, hint[0], bold(theme.fg, rail)) + 1;
        x += c.text(x, 0, hint[1], ink(theme.muted, rail)) + 2;
    }
}

pub const help_lines = [_]Text{
    "a / i / u   Working tree / staged / unstaged",
    "b           Branch review (start with --base REF)",
    "r           Refresh files and clear review marks",
    "Tab         Switch between files and patch",
    "f, Ctrl+P   Find file by path, Enter to open",
    "[ / ]       Previous / next file",
    "Space       Toggle viewed and advance to next unread",
    "j / k       Down / up one line or file",
    "n / p       Next / previous hunk",
    "PgUp/PgDn   Move one page",
    "g / G       First / last row",
    "s           Toggle split when space permits",
    "z           Hide or restore the file sidebar",
    "Left/Right  Pan horizontally, 0 resets",
    "/           Find text in patch, Enter to select",
    ". / ,       Next / previous matching line",
    "Esc         Clear match or close a prompt",
    "q           Quit without writing to Git",
};

fn dialog(m: *Model, c: Canvas) void {
    const help = m.overlay == .help;
    const width = @min(c.w, if (help) @as(usize, 60) else 76);
    const height = @min(c.h, if (help) @as(usize, help_lines.len + 2) else @min(18, @max(5, m.list.files.len + 3)));
    const box = c.view(.{ .x = (c.w - width) / 2, .y = (c.h - height) / 2, .w = width, .h = height });
    const inside = if (width >= 12 and height >= 4)
        ui.widgets.panel(box, if (help) "Keys   j/k scroll   Esc back" else "Find file   Enter open   Esc back", theme)
    else
        box;
    if (help) {
        inside.clear(theme.normal());
        m.help_first = @min(m.help_first, help_lines.len -| inside.h);
        for (help_lines[m.help_first..], 0..) |hint, i| {
            if (i >= inside.h) break;
            ui.widgets.label(line(inside, i), hint, .left, theme.normal());
        }
    } else m.list.picker.draw(inside, theme);
}

pub fn draw(m: *Model, c: Canvas) void {
    c.clear(theme.normal());
    m.files_rect = .{};
    m.patch_rect = .{};
    const top: usize = @intFromBool(c.h >= 4);
    const bottom: usize = @intFromBool(c.h >= 5 or m.overlay == .search);
    const h = c.h -| top -| bottom;
    const sidebar = !m.zoom and c.w >= 100 and h >= 3 and m.list.files.len > 0;
    const width = if (sidebar) @min(42, @min(c.w - 73, c.w * 3 / 10)) else 0;
    const x = if (sidebar) width + 1 else 0;
    if (top != 0) title(m, line(c, 0), m.split and c.w - x >= ui.diff.View.split_min_width);
    if (sidebar) {
        files(m, c.view(.{ .y = top, .w = width, .h = h }));
        if (m.list.files.len <= h - 1) c.fill(.{ .x = width, .y = top, .w = 1, .h = h }, '│', ink(theme.edge, theme.bg));
    }
    if (m.files_focused and !sidebar and m.list.files.len > 0) {
        files(m, c.view(.{ .y = top, .w = c.w, .h = h }));
    } else patch(m, c.view(.{ .x = x, .y = top, .w = c.w - x, .h = h }));
    if (bottom != 0) footer(m, line(c, c.h -| 1));
    if (m.overlay == .files or m.overlay == .help) dialog(m, c);
}

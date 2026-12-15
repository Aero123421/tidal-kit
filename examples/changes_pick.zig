//! Optional JSON selection for Changes. The terminal session finishes
//! before the first output byte, including when stdout is a pipe.
const std = @import("std");
const ui = @import("tidal");
const chrome = @import("review/chrome.zig");
const Pick = @This();

suspended: bool = true,
ready: ?usize = null,
accepted: ?usize = null,

pub fn fits(self: *Pick, c: ui.Canvas) bool {
    self.ready = null;
    self.suspended = c.w < 32 or c.h < 6;
    if (!self.suspended) return true;
    c.clear(chrome.theme.normal());
    const ink = chrome.ink(chrome.theme.fg, chrome.rail);
    ui.widgets.label(chrome.line(c, 0), "Pick", .left, ink);
    ui.widgets.label(chrome.line(c, 1), "Grow to 32 × 6", .left, chrome.theme.normal());
    ui.widgets.label(chrome.line(c, 2), "q Quit", .left, chrome.theme.normal());
    return false;
}

pub fn heading(self: *Pick, c: ui.Canvas, view: *const ui.diff.View, focused: bool) void {
    c.clear(chrome.ink(chrome.theme.fg, chrome.rail));
    const i = view.selectedRow() orelse return;
    const row = view.patch.rows[i];
    var buf: [32]u8 = undefined;
    // Even the largest pair of u32 line numbers fits in 30 cells.
    const label = switch (row.kind) {
        .added => std.fmt.bufPrint(&buf, "New {d}", .{row.new}) catch unreachable,
        .removed => std.fmt.bufPrint(&buf, "Old {d}", .{row.old}) catch unreachable,
        .context => std.fmt.bufPrint(&buf, "Old {d}  New {d}", .{ row.old, row.new }) catch unreachable,
        .note, .header => "↑↓ Select a line",
    };
    const fg = switch (row.kind) {
        .added => chrome.palette.added,
        .removed => chrome.palette.removed,
        else => chrome.theme.fg,
    };
    var x: usize = 1;
    if (c.w >= ui.width(label) + 9) {
        _ = c.text(x, 0, "Pick", chrome.bold(chrome.theme.accent, chrome.rail));
        x += 7;
    }
    x += c.text(x, 0, label, chrome.bold(fg, chrome.rail));
    const layout: []const u8 = if (view.split_active) "Split" else "Unified";
    if (c.w >= x + layout.len + 3)
        _ = c.text(c.w - layout.len - 1, 0, layout, chrome.ink(0xb8c3dc, chrome.rail));
    if (focused and (row.old != 0 or row.new != 0)) self.ready = i;
}

pub fn confirm(self: *Pick, view: *const ui.diff.View) ui.app.Action {
    const row = self.ready orelse return .ignore;
    if (row != view.selectedRow()) return .redraw;
    self.accepted = row;
    return .quit;
}

pub fn write(self: *const Pick, patch: *const ui.diff.Patch, writer: anytype) !void {
    const row = patch.rows[self.accepted orelse return];
    const old: ?u32 = if (row.old == 0) null else row.old;
    const new: ?u32 = if (row.new == 0) null else row.new;
    // A patch can contain C0, DEL, C1, terminal escapes and line separators.
    // ASCII JSON keeps a single record even through a console or text pipe.
    try std.json.stringify(.{
        .path = patch.hunks[row.hunk].path,
        .kind = @tagName(row.kind),
        .oldLine = old,
        .newLine = new,
        .text = row.text,
    }, .{ .escape_unicode = true }, writer);
    try writer.writeByte('\n');
}

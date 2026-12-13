//! The two review tools share a palette, change counts and shortcut labels.
const std = @import("std");
const ui = @import("tidal");
const Text = []const u8;
const Canvas = ui.Canvas;
pub const palette = ui.diff.Theme.dusk;
pub const theme = palette.base;
pub const rail = 0x191e31;
pub const key = 0x303853;
pub const blue = 0xb1c6ff;

pub fn ink(fg: ui.Color, bg: ui.Color) ui.Style {
    return .{ .fg = fg, .bg = bg };
}

pub fn bold(fg: ui.Color, bg: ui.Color) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = true } };
}

pub fn line(c: Canvas, y: usize) Canvas {
    return c.view(.{ .y = y, .w = c.w, .h = 1 });
}

pub fn part(c: Canvas, start: usize, width: usize) Canvas {
    return c.view(.{ .x = start, .w = width, .h = 1 });
}

/// A stepped silhouette in five single-width cells, no icon font.
pub fn mark(c: Canvas, bg: ui.Color) void {
    _ = c.text(0, 0, "▂▅█", ink(palette.added, bg));
    _ = c.text(3, 0, "▅▂", ink(theme.accent, bg));
}

pub const Counts = struct {
    added: usize,
    removed: usize,

    pub fn width(self: Counts) usize {
        return std.fmt.count("+{d} -{d}", .{ self.added, self.removed });
    }

    pub fn draw(self: Counts, c: Canvas, bg: ui.Color) void {
        const x = c.print(0, 0, "+{d}", .{self.added}, bold(palette.added, bg));
        _ = c.print(x + 1, 0, "-{d}", .{self.removed}, bold(palette.removed, bg));
    }

    /// Right-align both signs to a common pair of column widths.
    pub fn aligned(self: Counts, c: Canvas, minus_width: usize, bg: ui.Color, selected: bool) void {
        var buf: [48]u8 = undefined;
        const plus = std.fmt.bufPrint(&buf, "+{d}", .{self.added}) catch unreachable;
        const minus = std.fmt.bufPrint(buf[plus.len..], "-{d}", .{self.removed}) catch unreachable;
        const plus_w = c.w -| minus_width -| 1;
        ui.widgets.label(part(c, 0, plus_w), plus, .right, if (selected) bold(palette.added, bg) else ink(theme.muted, bg));
        ui.widgets.label(part(c, plus_w + 1, minus_width), minus, .right, if (selected) bold(palette.removed, bg) else ink(theme.muted, bg));
    }

    /// Apportion cells between additions and deletions. Even a single
    /// deletion among thousands of additions keeps a visible segment.
    pub fn bar(self: Counts, c: Canvas, bg: ui.Color) void {
        self.meter(c, bg, false);
    }

    pub fn meter(self: Counts, c: Canvas, bg: ui.Color, muted: bool) void {
        if (c.w == 0 or c.h == 0) return;
        const total = @as(u128, self.added) + self.removed;
        if (total == 0) return;
        const share: usize = @intCast((@as(u128, self.added) * c.w + total / 2) / total);
        const n = if (c.w == 1) share else std.math.clamp(share, @as(usize, @intFromBool(self.added > 0)), c.w - @intFromBool(self.removed > 0));
        for (0..c.w) |x| {
            const fg = if (x < n) palette.added else palette.removed;
            c.put(x, 0, '▄', ink(if (muted) ui.mix(fg, bg, 0.45) else fg, bg));
        }
    }
};

pub const Hint = [2]Text;

/// Omit a shortcut as a whole when either its key or action would be cut.
pub fn hints(c: Canvas, items: []const Hint, mono: bool) void {
    if (items.len == 0) return;
    const first = items[0];
    const minimum = ui.width(first[0]) + 1 + ui.width(first[1]);
    if (c.w < minimum) {
        _ = c.text(0, 0, first[0], bold(theme.fg, rail));
        return;
    }
    var x: usize = @intFromBool(c.w > minimum);
    for (items) |hint| {
        if (x + ui.width(hint[0]) + 1 + ui.width(hint[1]) > c.w) break;
        x += c.text(x, 0, hint[0], if (mono) ink(theme.fg, rail) else bold(blue, key)) + 1;
        x += c.text(x, 0, hint[1], ink(0xb8c3dc, rail)) + 2;
    }
}

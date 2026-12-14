//! Building blocks for a master/detail screen. Each accepts a subcanvas.
//! The caller owns navigation, selection and the lifetime of the data.
const std = @import("std");
const core = @import("core.zig");
const design = @import("design.zig");
const uni = @import("unicode.zig");
const System = design.System;
const Text = []const u8;
const Canvas = core.Canvas;

pub const Options = struct {
    breakpoint: usize = 80,
    minimum: usize = 30,
    maximum: usize = 52,
    percent: u8 = 40,
    /// Show the detail pane instead of the list when only one fits.
    detail_only: bool = false,
};

pub const Panes = struct {
    /// Zero width when the detail occupies the entire area.
    list: Canvas,
    detail: ?Canvas,
};

/// No decoration or input policy. Use the returned views for both hit
/// testing and drawing. Both panes must have at least one column.
pub fn split(c: Canvas, system: System, options: Options) Panes {
    const gap = system.gap(c.w);
    const available = c.w -| gap;
    const min = @max(1, options.minimum);
    if (c.w < options.breakpoint or available <= min) {
        return if (options.detail_only)
            .{ .list = c.view(.{ .h = c.h }), .detail = c }
        else
            .{ .list = c, .detail = null };
    }
    const w = std.math.clamp(c.w * @min(@as(usize, options.percent), 100) / 100, min, @min(available - 1, @max(min, options.maximum)));
    return .{
        .list = c.view(.{ .w = w, .h = c.h }),
        .detail = c.view(.{ .x = w + gap, .w = available - w, .h = c.h }),
    };
}

pub const Heading = struct {
    title: Text,
    /// Prefix, such as a parent directory. Clipped from the left first.
    context: Text = "",
    meta: Text = "",
    inset: ?usize = null,
};

fn line(c: Canvas) Canvas {
    return c.view(.{ .w = c.w, .h = 1 });
}

fn tail(s: Text, width: usize) Text {
    var n = s.len;
    var left = width;
    while (n > 0 and left > 0) {
        const i = uni.previous(s[0..n]);
        const cells = uni.width(s[i..n]);
        if (cells > left) break;
        left -= cells;
        n = i;
    }
    return s[n..];
}

/// Put the object's name first in the space budget. Metadata is atomic.
pub fn heading(c: Canvas, system: System, data: Heading) void {
    if (c.w == 0 or c.h == 0) return;
    line(c).clear(system.style(.header, .{}));
    const inset = @min(data.inset orelse system.inset(c.w), (c.w - 1) / 2);
    const inner = line(c).view(.{ .x = inset, .w = c.w - 2 * inset, .h = 1 });
    var subdued = system.style(.secondary, .{});
    var title = system.style(.title, .{});
    const surface = system.style(.header, .{}).bg;
    if (system.styles.secondary.bg == null) subdued.bg = surface;
    if (system.styles.title.bg == null) title.bg = surface;
    const size = uni.width(data.meta);
    const gap = @max(1, system.gap(c.w));
    var room = inner.w;
    if (size != 0 and room -| size -| gap >= @min(12, uni.width(data.title))) {
        if (size + gap <= room) {
            _ = inner.text(room - size, 0, data.meta, subdued);
            room -= size + gap;
        }
    }
    const rest = room -| uni.width(data.title);
    const clipped = uni.width(data.context) > rest;
    var x: usize = 0;
    if (rest != 0) {
        if (clipped) x = inner.text(0, 0, "…", subdued);
        x += inner.text(x, 0, if (clipped) tail(data.context, rest - x) else data.context, subdued);
    }
    middle(inner.view(.{ .x = x, .w = room - x, .h = 1 }), data.title, title);
}

/// Preserve a filename extension or the end of a long identifier.
pub fn middle(c: Canvas, value: Text, style: core.Style) void {
    if (c.w == 0 or c.h == 0) return;
    const fits = uni.fitPrefix(value, c.w, false);
    if (fits.bytes == value.len) {
        _ = c.text(0, 0, value, style);
        return;
    }
    const suffix = tail(value, (c.w - 1) / 2);
    const prefix = uni.fitPrefix(value, c.w - 1 - uni.width(suffix), false);
    const x = c.text(0, 0, value[0..prefix.bytes], style);
    _ = c.text(x, 0, "…", style);
    _ = c.text(x + 1, 0, suffix, style);
}

pub const Row = struct {
    label: Text,
    meta: Text = "",
    strong: bool = false,
    state: design.State = .{},
    match: ?@import("casefold.zig").Match = null,
    /// Drop metadata before reducing the name below this many cells.
    minimum: usize = 12,
};

/// A single selectable record. Returned bounds cover the label column
/// in absolute grid coordinates, useful for a custom replacement painter.
pub fn row(c: Canvas, system: System, data: Row) core.Rect {
    const state = data.state;
    const area = line(c);
    const surface = system.style(.row, state);
    area.clear(surface);
    const inset = system.inset(c.w);
    const right = c.w -| inset;
    if (inset > 0 and state.focused and !state.disabled)
        area.put(0, 0, ' ', system.style(.marker, state));
    const gap = @max(1, system.gap(c.w));
    const mw = uni.width(data.meta);
    var w = right -| inset;
    if (mw > 0 and mw +| gap +| data.minimum <= w) {
        var secondary = system.style(.secondary, state);
        if (system.styles.secondary.bg == null) secondary.bg = surface.bg;
        _ = area.text(right - mw, 0, data.meta, secondary);
        w -= mw + gap;
    }
    const label = area.view(.{ .x = inset, .w = w, .h = 1 });
    var normal = system.style(if (data.strong) .title else .body, state);
    if ((if (data.strong) system.styles.title.bg else system.styles.body.bg) == null) normal.bg = surface.bg;
    middle(label, data.label, normal);
    if (data.match) |m| {
        if (m.end > m.start and m.end <= data.label.len and uni.width(data.label) <= w) {
            const start = uni.snap(data.label, m.start, false);
            const end = uni.snap(data.label, m.end, true);
            var matched = system.style(.match, state);
            if (system.styles.match.bg == null) matched.bg = normal.bg;
            _ = label.text(uni.width(data.label[0..start]), 0, data.label[start..end], matched);
        }
    }
    if (inset == 0 and state.focused and !state.disabled) label.restyle(.{ .add = .{ .reverse = true } });
    return .{ .x = label.ox, .y = label.oy, .w = label.w, .h = label.h };
}

test "workspace panes and rows never escape nested bounds" {
    var grid = try core.Grid.init(std.testing.allocator, 122, 5);
    defer grid.deinit();
    for (0..121) |w| {
        const c = grid.canvas().view(.{ .x = 1, .y = 1, .w = w, .h = 3 });
        for ([_]bool{ true, false }) |detail| {
            grid.canvas().clear(.{});
            const panes = split(c, .{}, .{ .detail_only = detail });
            try std.testing.expectEqual(w >= 80 or detail, panes.detail != null);
            if (panes.detail) |d| {
                try std.testing.expectEqual(c.ox + c.w, d.ox + d.w);
                try std.testing.expect(d.ox >= panes.list.ox + panes.list.w);
            }
            heading(c, .{}, .{ .context = "/tmp/長い/", .title = "文書", .meta = "2/10" });
            const b = row(c.view(.{ .y = 1, .w = w, .h = 2 }), .{}, .{ .label = "a🍎青い海é.txt", .meta = "45 B", .state = .{ .selected = true, .focused = true }, .match = .{ .start = 2, .end = 3 } });
            try std.testing.expect(b.x + b.w <= c.ox + c.w);
            try std.testing.expectEqual(@as(u21, ' '), grid.canvas().get(0, 2).cp);
            try std.testing.expectEqual(@as(u21, ' '), grid.canvas().get(1 + w, 2).cp);
            try std.testing.expectEqual(@as(u21, ' '), grid.canvas().get(1, 3).cp);
        }
    }
}
test "middle truncation preserves suffix and a whole wide glyph" {
    var grid = try core.Grid.init(std.testing.allocator, 9, 1);
    defer grid.deinit();
    middle(grid.canvas(), "海abcde.txt", .{});
    try std.testing.expectEqual(@as(u21, '海'), grid.canvas().get(0, 0).cp);
    try std.testing.expectEqual(@as(u21, '…'), grid.canvas().get(4, 0).cp);
    try std.testing.expectEqual(@as(u21, 't'), grid.canvas().get(8, 0).cp);
}

test "compact focus and surface overrides cover whole records" {
    var grid = try core.Grid.init(std.testing.allocator, 18, 2);
    defer grid.deinit();
    const sys = System{ .density = .compact, .styles = .{
        .row = .{ .bg = 0x104030 },
        .header = .{ .bg = 0x456789 },
    } };
    const c = grid.canvas();
    heading(c, sys, .{ .title = "notes", .meta = "2/5" });
    _ = row(c.view(.{ .y = 1, .h = 1, .w = c.w }), sys, .{
        .label = "two",
        .meta = "3 B",
        .state = .{ .selected = true, .focused = true },
        .match = .{ .start = 1, .end = 2 },
    });
    for (0..c.w) |x| {
        try std.testing.expectEqual(@as(core.Color, 0x456789), c.get(x, 0).style.bg);
        try std.testing.expectEqual(@as(core.Color, 0x104030), c.get(x, 1).style.bg);
    }
    try std.testing.expect(c.get(1, 1).style.attrs.reverse);
    const tiny = row(c.view(.{ .w = 2, .h = 1 }), .{}, .{ .label = "海" });
    try std.testing.expectEqual(@as(usize, 2), tiny.w);
    try std.testing.expectEqual(@as(u21, '海'), c.get(0, 0).cp);
}

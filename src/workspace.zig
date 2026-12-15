//! Building blocks for a master/detail screen. Each accepts a subcanvas.
//! The caller owns navigation, selection and the lifetime of the data.
const std = @import("std");
const core = @import("core.zig");
const design = @import("design.zig");
const uni = @import("unicode.zig");
const System = design.System;
const rowInk = @import("system.zig").rowInk;
const Text = []const u8;
const Canvas = core.Canvas;
const Rect = core.Rect;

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

pub const Layout = struct {
    list: Rect,
    detail: ?Rect,
};

/// Resolve absolute pane bounds without a screen. A hidden list has
/// zero width and a hidden detail has no rectangle.
pub fn layout(area: Rect, system: System, options: Options) Layout {
    const gap = system.gap(area.w);
    const available = area.w - gap;
    const min = @max(1, options.minimum);
    if (area.w < options.breakpoint or available <= min) {
        return if (options.detail_only)
            .{ .list = .{ .x = area.x, .y = area.y, .h = area.h }, .detail = area }
        else
            .{ .list = area, .detail = null };
    }
    const percent: usize = @min(100, options.percent);
    const target = area.w / 100 * percent + area.w % 100 * percent / 100;
    const w = std.math.clamp(target, min, @min(available - 1, @max(min, options.maximum)));
    return .{
        .list = .{ .x = area.x, .y = area.y, .w = w, .h = area.h },
        .detail = .{ .x = area.x +| (w + gap), .y = area.y, .w = available - w, .h = area.h },
    };
}

/// Use the returned views for both hit testing and drawing.
pub fn split(c: Canvas, system: System, options: Options) Panes {
    const panes = layout(c.bounds(), system, options);
    return .{ .list = c.view(panes.list), .detail = if (panes.detail) |d| c.view(d) else null };
}

/// Optional one-cell border with a title. Return the actual inner view.
pub fn panel(c: Canvas, system: System, title: Text) Canvas {
    return @import("widgets.zig").panelStyled(c, title, system.style(.body, .{}), system.style(.rule, .{}), system.style(.title, .{}));
}

const status = @import("status.zig");
pub const Fact = status.Fact;
pub const StatusSlot = status.Slot;
pub const StatusLayout = status.Layout;
pub const max_facts = status.max_facts;
pub const measureStatus = status.measure;
pub const paintStatus = status.paint;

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

fn tail(s: Text, cells: usize, width: usize) Text {
    if (width == 0) return "";
    // Walk forward so a long run of regional indicators is paired once.
    // Repeated reverse lookup would rescan the run for every glyph.
    var skip = cells -| width;
    var result = s;
    while (skip != 0) {
        const glyph = uni.next(result).?;
        result = result[glyph.len..];
        skip -|= glyph.width;
    }
    return result;
}

// A directory prefix such as /workspace/tidal-kit/ should read
// …/tidal-kit/ when that fits. Keep the partial parent as a last resort
// if even the closest directory name would otherwise disappear.
fn contextTail(context: Text, cells: usize, room: usize) Text {
    const suffix = tail(context, cells, room);
    if (suffix.len <= 1) return suffix;
    const sep = suffix[suffix.len - 1];
    if (sep == '/' or sep == '\\') {
        if (std.mem.indexOfScalar(u8, suffix[0 .. suffix.len - 1], sep)) |i| return suffix[i..];
    }
    return suffix;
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
    const name_cells = uni.width(data.title);
    const gap = @max(1, system.gap(c.w));
    var room = inner.w;
    if (size != 0 and size <= room and gap <= room - size and room - size - gap >= @min(12, name_cells)) {
        _ = inner.text(room - size, 0, data.meta, subdued);
        room -= size + gap;
    }
    const rest = room -| name_cells;
    var x: usize = 0;
    if (rest != 0) {
        const context_cells = uni.width(data.context);
        const clipped = context_cells > rest;
        if (clipped) x = inner.text(0, 0, "…", subdued);
        x += inner.text(x, 0, if (clipped) contextTail(data.context, context_cells, rest - x) else data.context, subdued);
    }
    middleMeasured(inner.view(.{ .x = x, .w = room - x, .h = 1 }), data.title, name_cells, title);
}

/// Preserve a filename extension or the end of a long identifier.
pub fn middle(c: Canvas, value: Text, style: core.Style) void {
    if (c.w == 0 or c.h == 0) return;
    middleMeasured(c, value, uni.width(value), style);
}

fn middleMeasured(c: Canvas, value: Text, cells: usize, style: core.Style) void {
    if (c.w == 0 or c.h == 0) return;
    if (cells <= c.w) {
        _ = c.text(0, 0, value, style);
        return;
    }
    const suffix = tail(value, cells, (c.w - 1) / 2);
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

pub const RowLayout = struct {
    /// Absolute coordinates within the supplied rectangle.
    label: Rect,
    /// The zero rectangle when metadata was omitted.
    meta: Rect,
    label_cells: usize,
    clipped: bool,
};

/// Measure first to decide e.g. whether a long name needs a detail view.
/// Pass the same bounds to paintRow or row to use these exact columns.
pub fn measureRow(bounds: Rect, system: System, data: Row) RowLayout {
    const inset = system.inset(bounds.w);
    const gap = @max(1, system.gap(bounds.w));
    const meta_width = uni.width(data.meta);
    const label_cells = uni.width(data.label);
    var label = bounds.inset(inset, 0);
    label.h = @min(1, bounds.h);
    var meta = Rect{};
    if (meta_width > 0 and meta_width <= label.w and
        gap <= label.w - meta_width and data.minimum <= label.w - meta_width - gap)
    {
        label.w -= meta_width + gap;
        meta = .{ .x = label.x +| label.w +| gap, .y = bounds.y, .w = meta_width, .h = label.h };
    }
    return .{
        .label = label,
        .meta = meta,
        .label_cells = label_cells,
        .clipped = label_cells > label.w or (label.h == 0 and label_cells != 0),
    };
}

/// Draw context on both sides of a match. At small widths keep the
/// matching characters visible, even if an ellipsis must give way.
fn matchedLabel(c: Canvas, value: Text, start: usize, end: usize, normal: core.Style, highlight: core.Style) void {
    if (c.w == 0 or c.h == 0) return;
    const hit = value[start..end];
    const cells = uni.width(hit);
    if (cells >= c.w) {
        if (cells > c.w and uni.next(hit).?.width == c.w) {
            _ = c.text(0, 0, hit, highlight);
        } else middleMeasured(c, hit, cells, highlight);
        return;
    }
    const before = value[0..start];
    const after = value[end..];
    const remaining = c.w - cells;
    const right = uni.fitPrefix(after, remaining / 2, false).cells;
    const before_cells = uni.width(before);
    const left = @min(before_cells, remaining - right);
    var x: usize = 0;
    if (left != 0) {
        if (before_cells <= left) {
            x = c.text(0, 0, before, normal);
        } else {
            x = c.text(0, 0, "…", normal);
            x += c.text(x, 0, tail(before, before_cells, left - 1), normal);
        }
    }
    x += c.text(x, 0, hit, highlight);
    const suffix = uni.fitPrefix(after, c.w - x, true);
    x += c.text(x, 0, after[0..suffix.bytes], normal);
    if (suffix.bytes < after.len) _ = c.text(x, 0, "…", normal);
}

/// Paint one record and return the same geometry as measureRow.
pub fn paintRow(c: Canvas, system: System, data: Row) RowLayout {
    const area = line(c);
    const result = measureRow(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h }, system, data);
    if (area.w == 0 or area.h == 0) return result;
    const state = data.state;
    const surface = system.style(.row, state);
    area.clear(surface);
    const inset = result.label.x - c.ox;
    if (inset > 0 and state.focused and !state.disabled) {
        var marker = system.style(.marker, state);
        if (system.styles.marker.bg == null) marker.bg = surface.bg;
        area.put(0, 0, ' ', marker);
    }
    if (result.meta.w != 0) {
        var secondary = system.style(.secondary, state);
        if (system.styles.secondary.bg == null) secondary.bg = surface.bg;
        _ = area.text(result.meta.x - c.ox, 0, data.meta, secondary);
    }
    const label = area.view(.{ .x = inset, .w = result.label.w, .h = 1 });
    var normal = rowInk(&system, if (data.strong) .title else .body, state, inset > 0);
    if (inset == 0 and state.focused and !state.disabled and normal.attrs.reverse) {
        var fill = surface;
        fill.attrs.reverse = true;
        label.clear(fill);
    }
    if ((if (data.strong) system.styles.title.bg else system.styles.body.bg) == null) normal.bg = surface.bg;
    if (data.match) |m| {
        if (m.end > m.start and m.end <= data.label.len) {
            const start = uni.snap(data.label, m.start, false);
            const end = uni.snap(data.label, m.end, true);
            var matched = rowInk(&system, .match, state, inset > 0);
            if (system.styles.match.bg == null) matched.bg = normal.bg;
            matchedLabel(label, data.label, start, end, normal, matched);
        } else middleMeasured(label, data.label, result.label_cells, normal);
    } else middleMeasured(label, data.label, result.label_cells, normal);
    return result;
}

/// Return only the label bounds for a replacement painter.
pub fn row(c: Canvas, system: System, data: Row) Rect {
    return paintRow(c, system, data).label;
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

test "the active match survives a one-glyph column without dividing a cluster" {
    var grid = try core.Grid.init(std.testing.allocator, 9, 3);
    defer grid.deinit();
    const sys = System{ .inset_cells = 0, .styles = .{ .match = .{ .fg = 0x220055 } } };
    const c = grid.canvas();
    const samples = [_]struct { label: Text, start: usize, end: usize, width: usize, first: u21 }{
        .{ .label = "abcde", .start = 1, .end = 4, .width = 1, .first = 'b' },
        .{ .label = "abc東京def", .start = 3, .end = 9, .width = 2, .first = '東' },
        .{ .label = "a👩‍💻b", .start = 8, .end = 12, .width = 2, .first = '👩' },
        .{ .label = "aがき", .start = 4, .end = 7, .width = 2, .first = 'か' },
        .{ .label = "a🇯🇵b", .start = 5, .end = 9, .width = 2, .first = '🇯' },
    };
    for (samples) |sample| {
        c.clear(.{});
        const area = c.view(.{ .x = 2, .y = 1, .w = sample.width, .h = 1 });
        const data: Row = .{
            .label = sample.label,
            .match = .{ .start = sample.start, .end = sample.end },
        };
        const result = paintRow(area, sys, data);
        try std.testing.expect(result.clipped);
        try std.testing.expectEqual(sample.first, area.get(0, 0).cp);
        try std.testing.expectEqual(@as(core.Color, 0x220055), area.get(0, 0).style.fg);
        if (sample.width == 2) try std.testing.expectEqual(@as(u21, 0), area.get(1, 0).cp);
        try std.testing.expectEqual(@as(u21, ' '), c.get(1, 1).cp);
        try std.testing.expectEqual(@as(u21, ' '), c.get(2 + sample.width, 1).cp);
    }
}

test "measurement agrees with a nested painter including zero size and hidden metadata" {
    var grid = try core.Grid.init(std.testing.allocator, 128, 5);
    defer grid.deinit();
    const sample: Row = .{ .label = "議事録 2026.txt", .meta = "2 MiB", .state = .{ .focused = true } };
    const systems = [_]System{
        .{ .density = .compact },                                                        .{}, .{ .density = .spacious }, .{ .gap_cells = 0, .inset_cells = 8 },
        .{ .gap_cells = std.math.maxInt(usize), .inset_cells = std.math.maxInt(usize) },
    };
    for (systems) |sys| {
        for (0..125) |w| {
            for (0..3) |h| {
                const r: Rect = .{ .x = 3, .y = 2, .w = w, .h = h };
                const region = grid.canvas().view(r);
                const plan = measureRow(r, sys, sample);
                try std.testing.expectEqualDeep(plan, paintRow(region, sys, sample));
                try std.testing.expectEqual(@as(usize, 15), plan.label_cells);
                try std.testing.expectEqual((h == 0 or plan.label.w < plan.label_cells), plan.clipped);
                if (plan.meta.w != 0) {
                    try std.testing.expect(plan.label.w >= sample.minimum);
                    try std.testing.expect(plan.meta.x > plan.label.x + plan.label.w);
                    try std.testing.expectEqual(r.x + w - sys.inset(w), plan.meta.x + plan.meta.w);
                }
                const predicted = layout(r, sys, .{});
                const drawn = split(region, sys, .{});
                try std.testing.expectEqual(predicted.list.w, drawn.list.w);
                if (drawn.detail) |detail| {
                    try std.testing.expectEqual(predicted.detail.?.x, detail.ox);
                    try std.testing.expectEqual(predicted.detail.?.w, detail.w);
                } else try std.testing.expect(predicted.detail == null);
            }
        }
    }
}

test "heading keeps whole directory components when they fit" {
    try std.testing.expectEqualStrings("/tidal-kit/", contextTail("/workspace/tidal-kit/", 21, 16));
    const windows = "C:\\Projects\\設計\\";
    try std.testing.expectEqualStrings("\\設計\\", contextTail(windows, uni.width(windows), 9));
    try std.testing.expectEqualStrings("ample ", contextTail("example ", 8, 6));
    try std.testing.expectEqualStrings("京/", contextTail("src/東京/", 9, 3));
}

test "heading keeps part of the last directory before the title and drops oversized metadata" {
    var grid = try core.Grid.init(std.testing.allocator, 12, 1);
    defer grid.deinit();
    const c = grid.canvas();
    heading(c, .{ .inset_cells = 0 }, .{ .title = "file.txt", .context = "src/東京/", .meta = "90 KB" });
    try std.testing.expectEqual(@as(u21, '…'), c.get(0, 0).cp);
    try std.testing.expectEqual(@as(u21, '京'), c.get(1, 0).cp);
    try std.testing.expectEqual(@as(u21, '/'), c.get(3, 0).cp);
    try std.testing.expectEqual(@as(u21, 'f'), c.get(4, 0).cp);
    try std.testing.expectEqual(@as(u21, 't'), c.get(11, 0).cp);
}

test "the active pane stays visible when a search fills the entire row" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 80, 2);
    defer grid.deinit();
    const screen = grid.canvas();
    for ([_]design.Preset{ .harbor, .paper, .high_contrast_dark, .high_contrast_light }) |preset| {
        const system = System{ .density = .compact, .theme = design.preset(preset) };
        for ([_]Text{ "海", "東京", "東京" ** 6 }) |label| {
            const w = uni.width(label);
            const idle = screen.view(.{ .w = w, .h = 1 });
            const active = screen.view(.{ .w = w, .h = 1, .y = 1 });
            for ([_]bool{ false, true }) |hovered| {
                var entry = Row{ .label = label, .match = .{ .start = 0, .end = label.len }, .state = .{ .selected = true, .hovered = hovered } };
                const a = paintRow(idle, system, entry);
                entry.state.focused = true;
                const b = paintRow(active, system, entry);
                try t.expectEqual(a.label.w, b.label.w);
                try t.expectEqual(a.label.x, b.label.x);
                for (0..w) |x| {
                    const before = idle.get(x, 0);
                    const after = active.get(x, 0);
                    try t.expectEqual(before.cp, after.cp);
                    try t.expect(before.style.attrs.reverse and !before.style.attrs.underline);
                    try t.expect(after.style.attrs.reverse and after.style.attrs.underline);
                }
            }
        }
        for ([_]usize{ 24, 80 }) |w| {
            const padded = System{ .theme = system.theme };
            const a = screen.view(.{ .w = w, .h = 1 });
            const b = screen.view(.{ .w = w, .h = 1, .y = 1 });
            var entry = Row{ .label = "東京", .state = .{ .selected = true }, .match = .{ .start = 0, .end = 6 } };
            _ = row(a, padded, entry);
            entry.state.focused = true;
            _ = row(b, padded, entry);
            try t.expect(!a.get(0, 0).style.attrs.reverse and b.get(0, 0).style.attrs.reverse);
            for (1..w) |x| try t.expect(a.get(x, 0).style.eql(b.get(x, 0).style));
        }
    }
}

test "compact focus, strong hover and disabled rows respect explicit style patches" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 6, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const sys = System{ .density = .compact };
    var item = Row{ .label = "東京駅", .strong = true, .state = .{ .hovered = true } };
    _ = row(c, sys, item);
    try t.expect(c.get(0, 0).style.attrs.underline and !c.get(0, 0).style.attrs.bold);
    item.state.selected = true;
    _ = row(c, sys, item);
    try t.expect(c.get(0, 0).style.attrs.underline and c.get(0, 0).style.attrs.bold);
    item.state.focused = true;
    item.match = .{ .start = 3, .end = 6 };
    _ = row(c, sys, item);
    for (0..6) |x| {
        const attrs = c.get(x, 0).style.attrs;
        try t.expect(attrs.reverse and attrs.bold);
        try t.expectEqual(x == 2 or x == 3, attrs.underline);
    }
    var custom = sys;
    custom.styles.match.remove.underline = true;
    custom.styles.title.remove.reverse = true;
    custom.styles.title.add.italic = true;
    _ = row(c, custom, item);
    try t.expect(c.get(0, 0).style.attrs.italic and !c.get(0, 0).style.attrs.reverse);
    try t.expect(!c.get(2, 0).style.attrs.underline);
    item.state.disabled = true;
    _ = row(c, sys, item);
    for (0..6) |x| try t.expect(!c.get(x, 0).style.attrs.reverse and c.get(x, 0).style.attrs.dim);
}

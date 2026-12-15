//! Priority-ordered keyboard hints. Use draw for a single row or bar for
//! styled, wrapping shortcuts with two-dimensional hit testing.
const std = @import("std");
const core = @import("core.zig");
const uni = @import("unicode.zig");
const widgets = @import("widgets.zig");
const metrics = @import("hint_metrics.zig");
const responsive = @import("hint_bar.zig");
const Text = []const u8;

pub const Variant = responsive.Variant;
pub const BarOptions = responsive.BarOptions;
pub const BarLayout = responsive.BarLayout;
pub const BarError = responsive.BarError;
pub const BarStyles = responsive.BarStyles;
pub const Placement = responsive.Placement;
pub const measureBar = responsive.measureBar;
pub const bar = responsive.bar;
const keys = @import("hint_keys.zig");
pub const Bindings = keys.Bindings;
pub const KeyBuffer = keys.KeyBuffer;
pub const keyCaption = keys.keyCaption;
pub const validCaption = keys.validCaption;
pub const Controller = @import("hint_controller.zig").Controller;
const guide_impl = @import("hint_guide.zig");
pub const GuidePosition = guide_impl.Position;
pub const GuideOptions = guide_impl.Options;
pub const GuideLayout = guide_impl.Layout;
pub const measureGuide = guide_impl.measureGuide;
pub const guide = guide_impl.guide;
pub const scrollGuide = guide_impl.scrollGuide;

test {
    _ = responsive;
    _ = keys;
    _ = @import("hint_bar_test.zig");
    _ = @import("hint_guide_test.zig");
    _ = @import("hint_controller.zig");
}

pub const max_items = 64;
pub const Error = error{ TooManyHints, InvalidWidth };

pub const Item = struct {
    key: Text,
    label: Text = "",
    /// A shorter label. Empty allows a bare key. Null requires the full label.
    compact: ?Text = null,
    /// Larger values win. Earlier items win ties.
    priority: u8 = 0,
};

/// A visible shortcut can represent a button or be purely informational.
/// Omit id for groups like "↑↓ move". Key labels are never parsed as
/// bindings. The host retains control of shortcuts and text input.
pub fn Action(comptime Id: type) type {
    return struct {
        id: ?Id = null,
        key: Text,
        label: Text = "",
        compact: ?Text = null,
        priority: u8 = 0,
        disabled: bool = false,

        pub fn item(self: @This()) Item {
            return .{ .key = self.key, .label = self.label, .compact = self.compact, .priority = self.priority };
        }
    };
}

pub const Options = struct {
    /// Preferred gap between items. Shrinks to one cell before dropping a label.
    gap: usize = 2,
    alignment: widgets.Align = .left,
    key: core.Style = .{ .fg = 0xf2f1fc, .bg = 0x0b0e18, .attrs = .{ .bold = true } },
    label: core.Style = .{ .fg = 0x959fbc, .bg = 0x0b0e18 },
    /// Original item index. Does not affect layout or dispatch any events.
    pressed: ?usize = null,

    pub fn themed(theme: widgets.Theme) Options {
        return .{
            .key = .{ .fg = theme.fg, .bg = theme.bg, .attrs = .{ .bold = true } },
            .label = .{ .fg = theme.muted, .bg = theme.bg },
        };
    }
};

pub const Span = struct {
    x: u16 = 0,
    w: u16 = 0,
    compact: bool = false,

    pub fn contains(self: Span, column: usize) bool {
        return column >= self.x and column - self.x < self.w;
    }
};

pub const Layout = struct {
    count: usize,
    shown: usize = 0,
    /// Total occupied columns including gaps, excluding alignment padding.
    width: usize = 0,
    slots: [max_items]Span = @splat(.{}),

    /// One entry per input in source order. Hidden items have width zero.
    pub fn spans(self: *const Layout) []const Span {
        return self.slots[0..self.count];
    }

    /// Column relative to the painted view. Gaps and padding return null.
    pub fn hit(self: *const Layout, column: usize) ?usize {
        for (self.spans(), 0..) |slot, index| {
            if (slot.contains(column)) return index;
        }
        return null;
    }
};

fn itemWidth(key: usize, label: Text, width: usize) usize {
    if (label.len == 0) return key;
    return key + 1 + metrics.measure(label, width -| key -| 1);
}

/// Reserve the shortest permitted forms by priority, then expand them in
/// the same order. The last pass distributes remaining space to the gaps.
/// Fixed scratch, no allocation. A zero-width pane simply hides all hints.
pub fn layout(width: usize, items: []const Item, options: Options) Error!Layout {
    if (items.len > max_items) return error.TooManyHints;
    if (width > core.Grid.max_axis) return error.InvalidWidth;
    var result = Layout{ .count = items.len };
    if (items.len == 0 or width == 0) return result;

    var indices: [max_items]u8 = undefined;
    const order = metrics.rank(items, &indices);
    var full: [max_items]u16 = undefined;
    var left = width;
    for (order) |i| {
        const item = items[i];
        const space = @as(usize, @intFromBool(result.shown > 0));
        if (left <= space) break;
        const room = left - space;
        const key = metrics.measure(item.key, room);
        if (key > room or widgets.actionCaption(item.key, key) == null) continue;
        const long = itemWidth(key, item.label, room);
        const short = if (item.compact) |label| itemWidth(key, label, room) else long;
        const needed = @min(long, short);
        if (needed > room) continue;
        full[i] = @intCast(long);
        result.slots[i] = .{ .w = @intCast(needed), .compact = short < long };
        result.shown += 1;
        left -= space + needed;
    }

    for (order) |i| {
        const slot = &result.slots[i];
        if (!slot.compact or full[i] - slot.w > left) continue;
        left -= full[i] - slot.w;
        slot.w = full[i];
        slot.compact = false;
    }

    const gaps = result.shown -| 1;
    const extra = if (gaps == 0) 0 else @min(options.gap -| 1, left / gaps);
    left -= extra * gaps;
    result.width = width - left;
    var x: usize = switch (options.alignment) {
        .left => 0,
        .center => left / 2,
        .right => left,
    };
    for (result.slots[0..items.len]) |*slot| {
        if (slot.w == 0) continue;
        slot.x = @intCast(x);
        x += slot.w + 1 + extra;
    }
    return result;
}

/// Replace row zero of the view. The caller owns key handling. Recompute
/// on resize and cancel any pending click when a target moves or changes.
pub fn draw(c: core.Canvas, items: []const Item, options: Options) Error!Layout {
    const result = try layout(if (c.h == 0) 0 else c.w, items, options);
    if (c.h == 0 or c.w == 0) return result;
    c.view(.{ .w = c.w, .h = 1 }).clear(options.label);
    for (items, result.spans(), 0..) |item, slot, i| {
        if (slot.w == 0) continue;
        const view = c.view(.{ .x = slot.x, .w = slot.w, .h = 1 });
        const key_width = view.text(0, 0, item.key, options.key);
        const label = if (slot.compact) item.compact.? else item.label;
        if (label.len != 0) _ = view.text(key_width + 1, 0, label, options.label);
        if (options.pressed == i) view.restyle(.{ .add = .{ .reverse = true, .underline = true } });
    }
    return result;
}

test "prioritize without reordering, shorten whole labels and never split a chord" {
    const t = std.testing;
    const items = [_]Item{
        .{ .key = "⇧ Tab", .label = "back", .priority = 1 },
        .{ .key = "F2", .label = "保存", .compact = "", .priority = 3 },
        .{ .key = "?", .label = "help", .compact = "", .priority = 2 },
        .{ .key = "q", .label = "quit", .priority = 4 },
    };
    const small = try layout(2, &items, .{});
    try t.expectEqual(1, small.shown);
    try t.expectEqual(1, small.hit(0).?);
    try t.expect(small.slots[1].compact and small.slots[1].w == 2);
    const chord = try layout(4, items[0..1], .{});
    try t.expectEqual(0, chord.shown);
    const strip = try layout(16, &items, .{ .alignment = .right, .gap = 3 });
    try t.expectEqual(3, strip.shown);
    try t.expectEqual(16, strip.width);
    try t.expect(!strip.slots[1].compact and strip.slots[1].x == 0 and strip.slots[1].w == 7);
    try t.expect(strip.slots[2].compact and strip.slots[2].x == 8);
    try t.expect(strip.slots[3].x == 10 and strip.slots[3].w == 6);
    try t.expect(strip.hit(7) == null and strip.hit(9) == null);
}

test "a compact action row clips to one nested row and a held key never moves the caption" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 22, 4);
    defer grid.deinit();
    const c = grid.canvas();
    c.fill(c.bounds(), '.', .{});
    const row = c.view(.{ .x = 2, .y = 1, .w = 18, .h = 3 });
    const items = [_]Item{
        .{ .key = "u", .label = "👩‍💻" },
        .{ .key = "Tab", .label = "e\u{301}海" },
    };
    const style = Options{ .alignment = .right, .gap = 2, .pressed = 1 };
    const measured = try layout(18, &items, style);
    const result = try draw(row, &items, style);
    try t.expectEqualDeep(measured.spans(), result.spans());
    try t.expectEqual(13, result.width);
    try t.expect(result.hit(4) == null and result.hit(5) == 0 and result.hit(8) == 0);
    try t.expect(result.hit(9) == null and result.hit(10) == null and result.hit(11) == 1);
    try t.expect(result.hit(17) == 1 and result.hit(18) == null);
    try t.expect(row.get(7, 0).cp == '👩' and row.get(16, 0).cp == '海');
    try t.expect(row.get(17, 0).style.attrs.underline and row.get(11, 0).style.attrs.reverse);
    try t.expect(row.get(11, 0).style.attrs.bold and !row.get(15, 0).style.attrs.bold);
    try t.expect(c.get(1, 1).cp == '.' and c.get(20, 1).cp == '.' and row.get(0, 1).cp == '.');
    const released = try draw(row, &items, .{ .alignment = .right });
    try t.expectEqualDeep(result.spans(), released.spans());
    try t.expect(!row.get(16, 0).style.attrs.underline and !row.get(11, 0).style.attrs.reverse);
    try t.expectEqual(0, (try draw(row.view(.{ .w = 18 }), &items, .{})).shown);
}

test "wide, blank, overlong and equal priority keys in every narrow width" {
    const t = std.testing;
    const items = [_]Item{
        .{ .key = "Tab", .label = "check", .priority = 4 },
        .{ .key = "Enter", .label = "accept", .compact = "", .priority = 3 },
        .{ .key = "Ctrl+T", .label = "matches" },
        .{ .key = "Esc", .label = "cancel", .compact = "", .priority = 2 },
        .{ .key = "　" },
        .{ .key = "", .label = "empty" },
        .{ .key = "F3", .label = "海", .compact = "much longer" },
        .{ .key = "F4", .label = "海" },
        .{ .key = "F5", .label = "x" ** 8193 },
    };
    const fit = try layout(21, &items, .{});
    try t.expectEqual(3, fit.shown);
    try t.expect(fit.hit(0) == 0 and fit.hit(11) == 1 and fit.hit(18) == 3);
    try t.expect(fit.slots[1].compact and fit.slots[3].compact);
    for (0..128) |width| {
        for ([_]widgets.Align{ .left, .center, .right }) |alignment| {
            const result = try layout(width, &items, .{ .alignment = alignment, .gap = std.math.maxInt(usize) });
            try t.expect(result.width <= width);
            var previous_end: ?usize = null;
            var shown: usize = 0;
            for (items, result.spans(), 0..) |item, span, i| {
                if (span.w == 0) continue;
                if (previous_end) |end| try t.expect(end < span.x);
                const end = span.x + span.w;
                try t.expect(end <= width and result.hit(span.x) == i and result.hit(end - 1) == i);
                const label = if (span.compact) item.compact.? else item.label;
                try t.expectEqual(uni.width(item.key) + @as(usize, @intFromBool(label.len > 0)) + uni.width(label), span.w);
                previous_end = end;
                shown += 1;
            }
            try t.expectEqual(shown, result.shown);
            try t.expect(result.slots[4].w == 0 and result.slots[5].w == 0 and result.slots[8].w == 0);
            if (result.slots[7].w != 0) try t.expect(result.slots[6].w != 0);
        }
    }
    try t.expectError(error.InvalidWidth, layout(core.Grid.max_axis + 1, &items, .{}));
    const many = [_]Item{.{ .key = "x" }} ** (max_items + 1);
    try t.expectError(error.TooManyHints, layout(80, &many, .{}));
}

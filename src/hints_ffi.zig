//! Shared native and WebAssembly adapters for shortcut rows and bars.
const std = @import("std");
const ffi = @import("ffi.zig");
const abi = @import("abi_draw.zig");
const hints = @import("hints.zig");
const bar = @import("hint_bar.zig");
const failed = std.math.maxInt(u32);

const shared = @import("abi_hints.zig");

const Style = extern struct {
    gap: u32,
    alignment: u32,
    pressed: u32,
    key_fg: u32,
    key_bg: u32,
    key_attrs: u32,
    label_fg: u32,
    label_bg: u32,
    label_attrs: u32,

    fn read(s: Style, count: usize) ?hints.Options {
        if (s.alignment > 2 or s.pressed > count or (s.key_attrs | s.label_attrs) > 63 or
            (s.key_fg | s.key_bg | s.label_fg | s.label_bg) > 0xffffff) return null;
        return .{
            .gap = s.gap,
            .alignment = @enumFromInt(s.alignment),
            .pressed = if (s.pressed == 0) null else s.pressed - 1,
            .key = ffi.style(s.key_fg, s.key_bg, s.key_attrs),
            .label = ffi.style(s.label_fg, s.label_bg, s.label_attrs),
        };
    }
};

const Span = extern struct { x: u32, width: u32, compact: u32 };

export fn tidal_hints(ctx: ?*ffi.Context, area: ?*const abi.Rect, raw: ?[*]const shared.Hint, count: u32, style: ?*const Style, out: ?[*]Span) u32 {
    const rect = area orelse return failed;
    if (count > hints.max_items or (ctx == null and rect.w > @import("core.zig").Grid.max_axis)) return failed;
    const options = if (style) |s| s.read(count) orelse return failed else hints.Options{};
    var scratch: [hints.max_items]hints.Item = undefined;
    const items = scratch[0..count];
    var budget: u32 = 1 << 20;
    if (!shared.readItems(raw, items, &budget)) return failed;
    const result = if (ctx) |ui|
        hints.draw(ui.renderer.canvas().view(rect.area()), items, options) catch return failed
    else
        hints.layout(if (rect.h == 0) 0 else rect.w, items, options) catch return failed;
    if (out) |spans| {
        for (result.spans(), 0..) |s, i| spans[i] = .{ .x = s.x, .width = s.w, .compact = @intFromBool(s.compact) };
    }
    return @intCast(result.shown);
}

export fn tidal_hint_bar(ctx: ?*ffi.Context, area: ?*const abi.Rect, raw: ?[*]const shared.Hint, count: u32, style: ?*const shared.BarOptions, theme: ?*const abi.Theme, slots: ?[*]shared.Placement, out: ?*shared.BarLayout) u32 {
    const rect = area orelse return failed;
    if (count > hints.max_items) return failed;
    var scratch: [hints.max_items]hints.Item = undefined;
    const items = scratch[0..count];
    const options = shared.decode(items, raw, style, theme) orelse return failed;
    var result: hints.BarLayout = undefined;
    if (ctx) |ui|
        bar.paintInto(&result, ui.renderer.canvas().view(rect.area()), items, options) catch return failed
    else
        bar.measureInto(&result, rect.w, rect.h, items, options) catch return failed;
    return shared.write(&result, slots, out);
}

const System = @import("workspace_ffi.zig").System;
const GuidePosition = extern struct {
    item: u32,
    line: u32,

    fn from(pos: hints.GuidePosition) GuidePosition {
        return .{ .item = @intCast(pos.item), .line = @intCast(pos.line) };
    }
};
const GuideOptions = extern struct { first: GuidePosition, gap: u32, min_label: u32, disabled_lo: u32, disabled_hi: u32 };
const GuideLayout = extern struct {
    first: GuidePosition,
    previous: GuidePosition,
    next: GuidePosition,
    page_up: GuidePosition,
    page_down: GuidePosition,
    last: GuidePosition,
    end: u32,
    count: u32,
    rows: u32,
    total_rows: u32,
    label_x: u32,
};

export fn tidal_hint_guide(
    ctx: ?*ffi.Context,
    area: ?*const abi.Rect,
    sys: ?*const System,
    raw: ?[*]const shared.Hint,
    count: u32,
    opts: ?*const GuideOptions,
    out: ?*GuideLayout,
) u32 {
    const dest = out orelse return 0;
    const rect = area orelse return 0;
    if (count > hints.max_items) return 0;
    const system = System.read(sys) orelse return 0;
    const o = opts orelse &std.mem.zeroes(GuideOptions);
    const options = hints.GuideOptions{
        .first = .{ .item = o.first.item, .line = o.first.line },
        .gap = o.gap,
        .min_label = o.min_label,
        .disabled = @as(u64, o.disabled_hi) << 32 | o.disabled_lo,
        .system = &system,
    };
    var scratch: [hints.max_items]hints.Item = undefined;
    const items = scratch[0..count];
    var remaining: u32 = 1 << 20;
    if (!shared.readItems(raw, items, &remaining)) return 0;
    const result = if (ctx) |ui|
        hints.guide(ui.renderer.canvas().view(rect.area()), items, options) catch return 0
    else
        hints.measureGuide(rect.w, rect.h, items, options) catch return 0;
    dest.* = .{
        .first = GuidePosition.from(result.first),
        .previous = GuidePosition.from(result.previous),
        .next = GuidePosition.from(result.next),
        .page_up = GuidePosition.from(result.page_up),
        .page_down = GuidePosition.from(result.page_down),
        .last = GuidePosition.from(result.last),
        .end = @intCast(result.end),
        .count = @intCast(result.count),
        .rows = @intCast(result.rows),
        .total_rows = @intCast(result.total_rows),
        .label_x = @intCast(result.label_x),
    };
    return 1;
}

const sample = shared.Hint{ .key = "x", .key_len = 1, .label = null, .label_len = 0, .compact = null, .compact_len = 0, .priority = 0 };

test "bar ABI preserves one-based state indices, trailing group, underlay and high bit" {
    const t = std.testing;
    const items = [_]shared.Hint{sample} ** 64;
    const area = abi.Rect{ .x = 3, .y = 2, .w = 256, .h = 1 };
    var options = std.mem.zeroes(shared.BarOptions);
    var scratch: [64]hints.Item = undefined;
    const indices = .{ "hovered", "selected", "focused", "pressed", "primary", "trailing" };
    inline for (indices, .{ 20, 24, 28, 32, 96, 100 }, 1..) |name, offset, n| {
        try t.expectEqual(offset, @offsetOf(shared.BarOptions, name));
        @field(options, name) = n;
    }
    try t.expectEqual(104, @offsetOf(shared.BarOptions, "separator"));
    try t.expectEqual(104 + 2 * @sizeOf(usize), @offsetOf(shared.BarOptions, "reserve"));
    try t.expectEqual(104 + 3 * @sizeOf(usize), @offsetOf(shared.BarOptions, "reserve_len"));
    options.reserve = &.{4};
    options.reserve_len = 1;
    const decoded = shared.decode(&scratch, &items, &options, null).?;
    inline for (indices, 0..) |name, i|
        try t.expectEqual(i, @field(decoded, name).?);
    options.disabled_hi = 1 << 31;
    options.overrides = 4 | 16;
    options.surface = .{ .fg = 123, .bg = 456, .attrs = 16 };
    var slots: [64]shared.Placement = undefined;
    var layout: shared.BarLayout = undefined;
    try t.expectEqual(64, tidal_hint_bar(null, &area, &items, items.len, &options, null, &slots, &layout));
    try t.expectEqual(options.surface.fg, layout.background);
    try t.expectEqual(0, slots[0].bounds.x);
    try t.expectEqual(1, slots[0].bounds.w);
    try t.expectEqual(4 + layout.gap, slots[1].bounds.x);
    try t.expect(slots[5].bounds.x > slots[4].bounds.x + 1 + layout.gap);
    try t.expectEqual(area.w, slots[63].bounds.x + slots[63].bounds.w);
    for (slots, 0..) |slot, i| try t.expectEqual(@intFromBool(i == 63), slot.disabled);
    const narrow = abi.Rect{ .x = 0, .y = 0, .w = 3, .h = 1 };
    options = std.mem.zeroes(shared.BarOptions);
    try t.expectEqual(2, tidal_hint_bar(null, &narrow, &items, 2, &options, null, &slots, &layout));
    options.overrides = 16;
    try t.expectEqual(1, tidal_hint_bar(null, &narrow, &items, 2, &options, null, &slots, &layout));
}

test "bar ABI rejects invalid input before changing cells or either output" {
    const t = std.testing;
    var ctx = ffi.Context{
        .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 8, 1),
        .output = std.ArrayList(u8).init(t.allocator),
    };
    defer ctx.renderer.deinit();
    defer ctx.output.deinit();
    const c = ctx.renderer.canvas();
    c.fill(c.bounds(), '.', .{});
    const cell = c.get(0, 0);
    const area = abi.Rect.from(c);
    var slots = [_]shared.Placement{std.mem.zeroes(shared.Placement)};
    var layout = std.mem.zeroes(shared.BarLayout);
    slots[0].bounds.w = failed;
    layout.frame.w = failed;
    const original = .{ slots, layout };
    const items = [_]shared.Hint{sample};
    try t.expectEqual(failed, tidal_hint_bar(&ctx, null, &items, 1, null, null, &slots, &layout));
    try t.expectEqual(failed, tidal_hint_bar(&ctx, &area, null, 1, null, null, &slots, &layout));
    try t.expectEqual(failed, tidal_hint_bar(null, &area, null, 65, null, null, null, null));
    for ([_]abi.Rect{ .{ .x = 0, .y = 0, .w = 8193, .h = 1 }, .{ .x = 0, .y = 0, .w = 1, .h = failed } }) |big|
        try t.expectEqual(failed, tidal_hint_bar(null, &big, &items, 1, null, null, &slots, &layout));
    const invalid = .{
        .variant = 5,
        .alignment = 3,
        .wrap = 2,
        .overrides = 32,
        .primary = 2,
        .trailing = 2,
        .pressed = 2,
        .disabled_lo = 2,
        .gap = 8193,
        .padding = 8194,
        .separator_len = 1,
        .reserve_len = 1,
    };
    inline for (std.meta.fields(@TypeOf(invalid))) |field| {
        var opts = std.mem.zeroes(shared.BarOptions);
        @field(opts, field.name) = @field(invalid, field.name);
        try t.expectEqual(failed, tidal_hint_bar(&ctx, &area, &items, 1, &opts, null, &slots, &layout));
    }
    var bad = items;
    bad[0].key = "\xff";
    try t.expectEqual(failed, tidal_hint_bar(&ctx, &area, &bad, 1, null, null, &slots, &layout));
    var opts = std.mem.zeroes(shared.BarOptions);
    opts.reserve = &.{ 8193, 0 };
    for ([_]u32{ 1, 2, 65 }) |len| {
        opts.reserve_len = len;
        try t.expectEqual(failed, tidal_hint_bar(&ctx, &area, &items, 1, &opts, null, &slots, &layout));
    }
    opts.reserve_len = 0;
    opts.separator = "\xff";
    opts.separator_len = 1;
    try t.expectEqual(failed, tidal_hint_bar(&ctx, &area, &items, 1, &opts, null, &slots, &layout));
    try t.expectEqualDeep(original, .{ slots, layout });
    for (0..c.w) |x| try t.expectEqual(cell, c.get(x, 0));
}

test "bar ABI shares one UTF-8 byte budget between separator and items" {
    const t = std.testing;
    const area = abi.Rect{ .x = 0, .y = 0, .w = 8, .h = 1 };
    try t.expectEqual(0, tidal_hint_bar(null, &area, null, 0, null, null, null, null));
    const bytes = try t.allocator.alloc(u8, 1 << 20);
    defer t.allocator.free(bytes);
    @memset(bytes, 'a');
    var opts = std.mem.zeroes(shared.BarOptions);
    opts.separator = bytes.ptr;
    opts.separator_len = (1 << 20) - 1;
    try t.expectEqual(1, tidal_hint_bar(null, &area, &.{sample}, 1, &opts, null, null, null));
    opts.separator_len += 1;
    try t.expectEqual(failed, tidal_hint_bar(null, &area, &.{sample}, 1, &opts, null, null, null));
}

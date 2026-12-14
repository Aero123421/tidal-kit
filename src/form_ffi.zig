//! Shared native and Wasm entry point. No heap allocations or retained input.
const std = @import("std");
const form = @import("form.zig");
const abi = @import("abi_draw.zig");
const core = @import("core.zig");
const Context = @import("ffi.zig").Context;

const Options = extern struct {
    label_width: u32 = 0,
    min_input: u32 = 0,
    status: u32 = 0,
    reserve_message: u32 = 0,
};

const Layout = extern struct {
    label: abi.Rect,
    input: abi.Rect,
    message: abi.Rect,
    marker: abi.Rect,
    height: u32,
    stacked: u32,
    label_clipped: u32,
    message_clipped: u32,
};

fn text(ptr: ?[*]const u8, len: u32) ?[]const u8 {
    if (len == 0) return "";
    const bytes = (ptr orelse return null)[0..len];
    return if (std.unicode.utf8ValidateSlice(bytes)) bytes else null;
}

export fn tidal_form_row(ctx: ?*Context, area: ?*const abi.Rect, label: ?[*]const u8, label_len: u32, message: ?[*]const u8, message_len: u32, options: ?*const Options, theme: ?*const abi.Theme, out: ?*Layout) u32 {
    const result = out orelse return 0;
    const rect = area orelse return 0;
    if (ctx == null and @max(rect.w, rect.h) > core.Grid.max_axis) return 0;
    const opts = if (options) |o| o.* else Options{};
    if (opts.status > 3 or opts.reserve_message > 1 or label_len +| message_len > 1 << 20) return 0;
    const row = form.Row{
        .label = text(label, label_len) orelse return 0,
        .message = text(message, message_len) orelse return 0,
        .status = @enumFromInt(opts.status),
        .label_width = opts.label_width,
        .min_input = opts.min_input,
        .reserve_message = opts.reserve_message == 1,
    };
    const parts = if (ctx) |ui|
        row.draw(ui.renderer.canvas().view(rect.area()), abi.theme(theme))
    else
        row.layout(rect.w, rect.h);
    result.* = .{
        .label = abi.Rect.fromRect(parts.label),
        .input = abi.Rect.fromRect(parts.input),
        .message = abi.Rect.fromRect(parts.message),
        .marker = abi.Rect.fromRect(parts.marker),
        .height = @intCast(parts.height),
        .stacked = @intFromBool(parts.stacked),
        .label_clipped = @intFromBool(parts.label_clipped),
        .message_clipped = @intFromBool(parts.message_clipped),
    };
    return 1;
}

test "form ABI validates before painting and measures at the clipped size" {
    const t = std.testing;
    var ctx = Context{
        .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 18, 5),
        .output = std.ArrayList(u8).init(t.allocator),
    };
    defer ctx.output.deinit();
    defer ctx.renderer.deinit();
    const c = ctx.renderer.canvas();
    c.clear(.{});
    c.put(6, 2, 'X', .{});
    var layout: Layout = undefined;
    var area = abi.Rect{ .x = 6, .y = 2, .w = 80, .h = 4 };
    layout.height = 99;
    for ([_]Options{ .{ .status = 4 }, .{ .reserve_message = 2 } }) |o|
        try t.expectEqual(0, tidal_form_row(&ctx, &area, "A", 1, null, 0, &o, null, &layout));
    try t.expectEqual(0, tidal_form_row(&ctx, &area, null, 1, null, 0, null, null, &layout));
    try t.expectEqual(0, tidal_form_row(&ctx, &area, "A", 1, "\xff", 1, null, null, &layout));
    try t.expectEqual(0, tidal_form_row(&ctx, &area, "A", 1, "M", 1 << 20, null, null, &layout));
    try t.expectEqual(0, tidal_form_row(&ctx, null, "A", 1, null, 0, null, null, &layout));
    try t.expectEqual(0, tidal_form_row(&ctx, &area, "A", 1, null, 0, null, null, null));
    try t.expect(layout.height == 99 and c.get(6, 2).cp == 'X');
    try t.expectEqual(1, tidal_form_row(&ctx, &area, "A", 1, "B", 1, null, null, &layout));
    try t.expect(layout.height == 3 and layout.stacked == 1 and layout.input.w == 12);
    try t.expect(c.get(6, 2).cp == 'A' and c.get(6, 4).cp == 'B');
    area.w = 12;
    area.h = 3;
    var measured: Layout = undefined;
    try t.expectEqual(1, tidal_form_row(null, &area, "A", 1, "B", 1, null, null, &measured));
    try t.expectEqualDeep(layout, measured);
    area.w = 8193;
    try t.expectEqual(0, tidal_form_row(null, &area, null, 0, null, 0, null, null, &measured));
    try t.expectEqualDeep(layout, measured);
}

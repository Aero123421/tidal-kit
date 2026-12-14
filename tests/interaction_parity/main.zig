const std = @import("std");
const t = @import("tidal");

fn mouse(kind: t.input.MouseKind, x: u16, y: u16, pixel_x: ?u16) t.input.Event {
    return .{ .mouse = .{
        .kind = kind,
        .button = .left,
        .x = x,
        .y = y,
        .pixel = if (pixel_x) |px| .{ .x = px, .y = 34, .cell_w = 8, .cell_h = 16 } else null,
    } };
}

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    const pane = try t.image.PaneMap.init(.{ .x = 3, .y = 1, .w = 8, .h = 4 }, .{ .w = 128, .h = 32 });
    const press = mouse(.press, 5, 2, 44);
    const hit = pane.pointer(press.mouse, .inside).?;
    const cell = pane.project(hit);
    if (pane.unproject(.{ .x = 11, .y = 2 }, .inside) != null) return error.BadHit;
    const edge = pane.unproject(.{ .x = 11, .y = 0 }, .clamp).?;
    try out.print("{d},{d},{d},{d},{d},{d}\x00", .{ hit.x, hit.y, cell.x, cell.y, @floor(edge.x), @floor(edge.y) });

    var ui = try t.Renderer.init(std.heap.page_allocator, 12, 7);
    defer ui.deinit();
    var h = try t.Slider.init(100, 25, 15);
    var v = try t.Slider.init(100, 25, 0);
    const steps = [_]t.input.Event{
        .{ .key = .{ .code = .right, .mods = .{ .shift = true } } },
        press,
        mouse(.move, 5, 2, 47),
        .{ .key = .{ .code = .escape } },
        mouse(.press, 1, 6, null),
        mouse(.release, 1, 0, null),
    };
    for (steps, 0..) |event, i| {
        const active = if (i < 4) &h else &v;
        const effect = active.handle(event);
        _ = h.draw(ui.canvas().view(.{ .x = 3, .y = 2, .w = 11, .h = 1 }), .horizontal, active == &h, .{});
        _ = v.draw(ui.canvas().view(.{ .x = 1, .y = 1, .w = 1, .h = 8 }), .vertical, active == &v, .{});
        try out.print("{d},{d},{d}\x00", .{ @intFromEnum(effect), active.value, @intFromBool(active.dragging()) });
        try t.snapshot.write(&ui.grid, out);
        try out.writeByte(0);
        _ = try ui.present(out);
        try out.writeByte(0);
    }
    _ = try ui.presentInline(out);
    try out.writeByte(0);
    _ = try ui.presentInline(out);
    try out.writeByte(0);
    _ = try ui.present(out);
    try out.writeByte(0);
    const c = ui.canvas();
    c.clear(.{ .bg = 0x101820 });
    const style = t.Style{ .fg = 0x90abc0, .bg = 0x101820, .attrs = .{ .dim = true } };
    _ = c.text(8, 2, "NEXT", style);
    const child = c.view(.{ .x = 1, .y = 1, .w = 7, .h = 4 }).view(.{ .x = 1, .y = 1, .w = 20, .h = 8 });
    if (child.text(0, 0, "A海e\u{301}B🌊", style) != 5) return error.BadFit;
    _ = child.text(2, 1, "👩‍💻x", style);
    try t.snapshot.write(&ui.grid, out);
    try out.writeByte(0);
    _ = try ui.present(out);
    try out.writeByte(0);
    child.view(.{ .x = 2, .w = 8, .h = 2 }).restyle(.{
        .bg = 0x407080,
        .opacity = 128.0 / 255.0,
        .add = .{ .underline = true },
        .remove = .{ .dim = true },
    });
    _ = try ui.present(out);
    try out.writeByte(0);
    child.view(.{ .x = 1, .w = 1, .h = 1 }).restyle(.{ .fg = 0xff0000 });
    _ = try ui.present(out);
    try out.writeByte(0);
    for ([_]bool{ false, true }) |high| {
        const p = try t.widgets.Theme.fromColors(0xfaf3e8, 0x414b60, 0xee7400, if (high) .high else .standard);
        try out.print("{d},{d},{d},{d},{d},{d}\x00", .{ p.bg, p.fg, p.muted, p.edge, p.accent, p.selected });
    }
    const bar = try t.hints.draw(c.view(.{ .x = 1, .y = 5, .w = 10, .h = 1 }), &.{
        .{ .key = "Ctrl+E", .label = "export" },
        .{ .key = "F2", .label = "保存", .compact = "", .priority = 3 },
        .{ .key = "?", .label = "help", .compact = "", .priority = 2 },
    }, .{ .gap = 1, .alignment = .right, .pressed = 1 });
    if (bar.shown != 2 or bar.hit(0) != null or bar.hit(1) != 1 or bar.hit(9) != 2 or
        !bar.spans()[2].compact or bar.hit(8) != null) return error.BadHints;
    try t.snapshot.write(&ui.grid, out);
    try out.writeByte(0);
    _ = try ui.present(out);
    try out.writeByte(0);
    var layer = try t.Layer.capture(std.heap.page_allocator, child.view(.{ .w = 6, .h = 2 }));
    defer layer.deinit();
    c.clear(.{ .bg = 0x101820 });
    _ = c.text(0, 1, "..海.....", style);
    _ = c.text(0, 4, "............", style);
    layer.draw(c.view(.{ .x = 3, .y = 1, .w = 6, .h = 2 }), .{});
    layer.draw(c.view(.{ .x = 1, .y = 4, .w = 4, .h = 2 }), .{ .source_x = 2, .skip_spaces = true });
    try t.snapshot.write(&ui.grid, out);
    try out.writeByte(0);
    _ = try ui.present(out);
    try out.writeByte(0);
    c.clear(.{ .bg = 0x101820 });
    const row = t.form.Row{ .label = "名", .message = "重複", .status = .invalid, .min_input = 6 };
    for ([_]t.Rect{ .{ .x = 2, .y = 1, .w = 10, .h = 2 }, .{ .x = 1, .y = 4, .w = 11, .h = 2 } }, 0..) |rect, i| {
        const view = c.view(rect);
        const form = row.draw(view, .{});
        if (form.stacked != (i == 0) or form.height != 3 - i or form.label_clipped or form.message_clipped) return error.BadForm;
        _ = view.view(form.input).text(0, 0, "Ada", style);
    }
    try t.snapshot.write(&ui.grid, out);
    try out.writeByte(0);
    _ = try ui.present(out);
    try out.writeByte(0);

    c.clear(.{ .bg = 0x101820 });
    const strip = c.view(.{ .x = 1, .y = 1, .w = 10, .h = 5 });
    const harbor = t.design.preset(.harbor);
    const actions = [_]t.hints.Item{
        .{ .key = "e\u{301}", .label = "編集" },
        .{ .key = "海", .label = "Go", .compact = "" },
        .{ .key = "?", .label = "Help" },
    };
    const opts = t.hints.BarOptions{
        .variant = .toolbar,
        .alignment = .center,
        .wrap = true,
        .padding = 0,
        .separator = "·",
        .theme = harbor,
        .primary = 0,
        .trailing = 1,
        .surface = .{ .fg = harbor.muted, .bg = harbor.bg, .attrs = .{ .reverse = true } },
        .hovered = 0,
        .selected = 1,
        .pressed = 2,
        .disabled = 1 << 2,
        .label = .{ .fg = 0xabcdef, .bg = 0x123456, .attrs = .{ .italic = true } },
        .divider = t.design.style(harbor, .keycap, .{ .focused = true }),
    };
    for ([_]t.Rect{ .{ .w = 20, .h = 4 }, .{ .y = 4, .w = 20, .h = 1 } }) |rect| {
        const layout = try t.hints.bar(strip.view(rect), &actions, opts);
        try std.testing.expectEqual(harbor.muted, layout.background);
        for (0..rect.h) |y| {
            for (0..10) |x| {
                try out.writeByte(if (layout.hit(x, y)) |i| '0' + @as(u8, @intCast(i)) else '.');
            }
        }
        try out.writeByte(0);
    }
    for ([_][]const u8{ "Play", "Pause" }, 0..) |caption, i| {
        const row_view = c.view(.{ .y = i * 6, .w = 12, .h = 1 });
        const playback = try t.hints.bar(row_view, &.{
            .{ .key = "P", .label = caption }, .{ .key = "Q" },
        }, .{ .reserve = &.{7} });
        try std.testing.expect((playback.hit(6, 0) != null) == (i == 1));
        try std.testing.expect(playback.hit(9, 0) == 1);
    }
    try t.snapshot.write(&ui.grid, out);
    try out.writeByte(0);
    _ = try ui.present(out);
    try out.writeByte(0);
}

const std = @import("std");
const t = std.testing;
const core = @import("core.zig");
const input = @import("input.zig");
const view = @import("view.zig");
const V = view.UI(enum { open, apply, cancel, save, alt });
const enter = input.Event{ .key = .{ .code = .enter } };
const escape = input.Event{ .key = .{ .code = .escape } };

fn mouse(x: usize, y: usize, button: input.MouseButton, kind: input.MouseKind) input.Event {
    return .{ .mouse = .{ .kind = kind, .x = x, .y = y, .button = button } };
}

fn click(x: usize, y: usize) input.Event {
    return mouse(x, y, .left, .press);
}

test "anchored menu measures the current root, flips and dismisses without click through" {
    var grid = try core.Grid.init(t.allocator, 60, 18);
    defer grid.deinit();
    var model = struct {}{};
    var screen = V{};
    const c = grid.canvas().view(.{ .x = 5, .y = 3, .w = 30, .h = 12 });
    const opener = V.button(.open, "Open").fixed(1);
    const save = V.button(.save, "Save").shortcut('s');
    const root = V.column(.{}, &.{ opener, save });
    const d = V.Dialog{
        .title = "Menu",
        .width = 12,
        .height = 4,
        .dim = 0,
        .body = V.column(.{}, &.{ V.button(.apply, "Apply"), V.button(.cancel, "Cancel") }),
        .anchor = .{ .control = .open },
        .placement = .{ .alignment = .end },
        .dismiss_outside = true,
    };
    screen.draw(&model, c, root);
    try t.expect(screen.hit(5, 3) == .open and screen.hit(5, 4) == .save);
    screen.drawModal(&model, c, root, d);
    try t.expectEqualDeep(core.Rect{ .x = 23, .y = 4, .w = 12, .h = 4 }, screen.modalBounds().?);
    try t.expect(screen.bounds(.open) == null and screen.hit(5, 4) == null);
    try t.expect(screen.hit(25, 5) == .apply and screen.hit(25, 6) == .cancel);
    try t.expect(screen.handle(&model, click(23, 4)).cancelled == false); // rounded border
    try t.expect(!screen.handle(&model, mouse(5, 4, .right, .press)).cancelled);
    try t.expect(!screen.handle(&model, mouse(5, 4, .wheel_down, .press)).cancelled);
    try t.expect(screen.handle(&model, click(25, 6)).activated == .cancel);

    // Change the anchor in one frame without painting the new root separately.
    const bottom = V.column(.{}, &.{ save.flex(1), opener });
    const narrow = c.view(.{ .x = 2, .y = 1, .w = 9, .h = 7 });
    screen.drawModal(&model, narrow, bottom, d);
    try t.expectEqualDeep(core.Rect{ .x = 7, .y = 6, .w = 9, .h = 4 }, screen.modalBounds().?);
    try t.expect(screen.focused() == .cancel);
    const close = screen.handle(&model, click(7, 4));
    try t.expect(close.cancelled and close.target == null and close.action == .redraw);
    try t.expect(screen.modalBounds() == null and screen.hit(9, 8) == null);
    try t.expect(screen.handle(&model, enter).activated == null);
    screen.draw(&model, narrow, bottom);
    try t.expect(screen.focused() == .open and screen.hit(7, 4) == .save);
    try t.expect(screen.handle(&model, mouse(7, 4, .left, .move)).target == null);
    try t.expect(screen.handle(&model, mouse(7, 4, .none, .release)).target == null);
    try t.expect(screen.handle(&model, click(7, 4)).activated == .save);
}

test "absent, hidden, disabled and offscreen controls never anchor a popup or release its scope" {
    var grid = try core.Grid.init(t.allocator, 24, 8);
    defer grid.deinit();
    const c = grid.canvas();
    var model = struct {}{};
    var screen = V{};
    const save = V.button(.save, "Save").shortcut('s');
    const opener = V.button(.open, "Open");
    const d = V.Dialog{
        .anchor = .{ .control = .open },
        .body = V.button(.apply, "Apply"),
        .dismiss_outside = true,
    };
    var scroll = view.Scroll{};
    const missing = [_]V.Node{
        save,
        V.column(.{}, &.{ save, opener.fixed(0) }),
        V.column(.{}, &.{ save, opener.disabled(true) }),
        V.scrollColumn(&scroll, .{}, &.{ save.fixed(8), opener }),
    };
    for (missing) |root| {
        screen.drawModal(&model, c, V.column(.{}, &.{ save, opener }), d);
        try t.expect(screen.focused() == .apply);
        screen.drawModal(&model, c, root, d);
        try t.expect(screen.modalActive() and screen.modalBounds() == null and screen.focused() == null);
        try t.expect(screen.hit(0, 0) == null and screen.bounds(.apply) == null);
        try t.expect(screen.handle(&model, enter).activated == null);
        try t.expect(screen.handle(&model, .{ .key = .{ .code = .char, .cp = 's', .mods = .{ .alt = true } } }).activated == null);
        try t.expect(screen.handle(&model, escape).cancelled);
        try t.expect(screen.handle(&model, click(0, 0)).cancelled);
        screen.draw(&model, c, root);
        try t.expect(screen.handle(&model, click(0, 0)).activated == .save);
    }
}

test "absolute point and clipped rectangle anchors support borderless one-row menus" {
    var grid = try core.Grid.init(t.allocator, 20, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 2, .w = 12, .h = 2 });
    var screen = V{};
    var model = struct {}{};
    const root = V.button(.save, "Save");
    var dialog = V.Dialog{
        .anchor = .{ .point = .{ .x = 13, .y = 2 } },
        .width = 8,
        .height = 4,
        .border = false,
        .body = V.button(.cancel, "Back"),
    };
    screen.drawModal(&model, c, root, dialog);
    try t.expectEqualDeep(core.Rect{ .x = 6, .y = 3, .w = 8, .h = 1 }, screen.modalBounds().?);
    try t.expectEqualDeep(screen.modalBounds(), screen.bounds(.cancel));
    try t.expect(screen.handle(&model, click(6, 3)).activated == .cancel);
    try t.expect(!screen.handle(&model, click(2, 2)).cancelled);
    dialog.anchor = .{ .area = .{ .x = 0, .y = 3, .w = 4, .h = 12 } };
    screen.drawModal(&model, c, root, dialog);
    try t.expectEqualDeep(core.Rect{ .x = 2, .y = 2, .w = 8, .h = 1 }, screen.bounds(.cancel).?);
    dialog.anchor = .{ .point = .{ .x = 14, .y = 3 } };
    screen.drawModal(&model, c, root, dialog);
    try t.expect(screen.modalBounds() == null);
    try t.expectError(error.DuplicateId, screen.tryDraw(&model, c, V.button(.cancel, "Back"), dialog));
    try t.expect(!screen.modalActive() and screen.modalBounds() == null and screen.hit(2, 3) == null);
}

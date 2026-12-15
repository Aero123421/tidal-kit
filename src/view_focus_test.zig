//! Input routing, pointer capture and focus restoration across redraws and dialogs.
const std = @import("std");
const view = @import("view.zig");
const fixture = @import("view_test_helpers.zig");
const core = @import("core.zig");
const hints = @import("hints.zig");
const widgets = @import("widgets.zig");
const design = @import("design.zig");
const inspection = @import("inspection.zig");
const input = @import("input.zig");
const Picker = @import("picker.zig").Picker;
const Field = @import("field.zig");
const Action = @import("app.zig").Action;
const System = design.System;
const Scroll = view.Scroll;
const Canvas = core.Canvas;
const Theme = widgets.Theme;
const max_dialogs = view.max_dialogs;
const DrawError = view.DrawError;
const TestId = fixture.TestId;
const TestUI = fixture.TestUI;
const TestModel = fixture.TestModel;
const keyEvent = fixture.keyEvent;
const mouseEvent = fixture.mouseEvent;
const pasteInto = fixture.pasteInto;

test "view traps modal shortcuts, clicks and Tab, and restores focus by ID" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 45, 12);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    const c = grid.canvas();
    const root = V.column(.{}, &.{
        V.button(.save, "Save").shortcut('s'), V.button(.done, "Done").disabled(true), V.button(.menu, "More"),
    });
    const dialog = V.Dialog{ .title = "Confirm", .body = V.row(.{}, &.{ V.button(.status, "OK"), V.button(.cancel, "Cancel") }) };
    const back = input.Event{ .key = .{ .code = .tab, .mods = .{ .shift = true } } };
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 's', .mods = .{ .alt = true } } };
    v.draw(&m, c, root);
    try expect(v.focused() == .save and !v.focus(.done));
    try expect(v.neighbor(.down) == .menu and !v.moveFocus(.up));
    try expect(v.handle(&m, keyEvent(.down)).action == .ignore and v.focused() == .save);
    try expect(v.handle(&m, mouseEvent(0, 1, .left)).activated == null);
    try expect(v.handle(&m, back).action == .redraw and v.focused() == .menu);
    v.drawModal(&m, c, root, dialog);
    try expect(v.modalActive() and v.focused() == .status);
    try expect(v.neighbor(.right) == .cancel and v.neighbor(.down) == null);
    try expect(v.moveFocus(.right) and v.focused() == .cancel);
    try expect(!v.moveFocus(.right) and v.moveFocus(.left) and v.focused() == .status);
    try expect(v.handle(&m, shortcut).activated == null);
    try expect(v.handle(&m, mouseEvent(0, 0, .left)).target == null);
    try expect(v.handle(&m, back).action == .redraw and v.focused() == .cancel);
    v.drawModal(&m, c, root, dialog);
    try expect(v.focused() == .cancel and v.handle(&m, keyEvent(.escape)).cancelled);
    v.draw(&m, c, root);
    try expect(!v.modalActive() and v.focused() == .menu);
    try expect(v.handle(&m, shortcut).activated == .save and v.focused() == .save);
    v.draw(&m, c, V.button(.menu, "Only"));
    try expect(v.focused() == .menu);
}

test "button release feedback, disabled attributes and checkbox activation use the painted target" {
    const V = TestUI;
    const t = std.testing;
    var m = struct { done: bool = false }{};
    var v = V{};
    var g = try core.Grid.init(t.allocator, 24, 3);
    defer g.deinit();
    const c = g.canvas();
    const root = V.column(.{}, &.{
        V.button(.save, "Save").onRelease(),
        V.button(.cancel, "Cancel").onRelease().disabled(true),
        V.checkbox(.done, "Done").onRelease(),
    });
    v.draw(&m, c, root);
    try t.expect(v.focused() == .save and v.pressed() == null);
    try t.expect(c.get(10, 1).style.attrs.dim and !c.get(10, 0).style.attrs.dim);
    const held = v.handle(&m, mouseEvent(10, 0, .left));
    try t.expect(held.action == .redraw and held.activated == null and v.pressed() == .save);
    v.draw(&m, c, root);
    try t.expect(c.get(10, 0).style.attrs.underline);
    var event = mouseEvent(10, 1, .left);
    event.mouse.kind = .move;
    try t.expect(v.handle(&m, event).action == .redraw and v.pressed() == null);
    v.draw(&m, c, root);
    try t.expect(!c.get(10, 0).style.attrs.underline);
    event.mouse.y = 0;
    try t.expect(v.handle(&m, event).action == .redraw and v.pressed() == .save);
    event.mouse.kind = .release;
    event.mouse.button = .none;
    try t.expect(v.handle(&m, event).activated == .save and v.pressed() == null);
    try t.expect(v.handle(&m, event).activated == null);
    try t.expect(v.handle(&m, mouseEvent(2, 2, .left)).changed == null and !m.done);
    v.draw(&m, c, root);
    try t.expect(v.pressed() == .done and c.get(0, 2).style.attrs.underline);
    event.mouse.y = 2;
    try t.expect(v.handle(&m, event).changed == .done and m.done);
    try t.expect(v.handle(&m, keyEvent(.enter)).changed == .done and !m.done);
    try t.expectError(error.InvalidControl, v.tryDraw(&m, c, V.text("Info").onRelease(), null));
}

test "blurred keys and wheel cannot change the next confirmation" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 32, 6);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var scroll = Scroll{};
    const choices = V.scrollColumn(&scroll, .{}, &.{
        V.button(.cancel, "Cancel"), V.button(.save, "Delete").shortcut('d'), V.button(.other, "Help"),
    });
    const dialog = V.Dialog{ .width = 24, .height = 4, .body = choices };
    const root = V.text("Actions");
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 'd', .mods = .{ .alt = true } } };
    for ([_]input.Event{ keyEvent(.tab), mouseEvent(5, 2, .wheel_down), shortcut, keyEvent(.enter) }) |ev| {
        var v = V{};
        try v.tryDraw(&m, c, root, dialog);
        try expect(v.focused() == .cancel and v.hit(5, 2) == .cancel);
        _ = v.handle(&m, .{ .focus = false });
        const r = v.handle(&m, ev);
        try expect(r.activated == null and v.focused() == .cancel);
        try expect(r.action == .redraw and r.target == null);
        try expect(v.handle(&m, mouseEvent(0, 0, .wheel_down)).action == .redraw);
        try expect(v.handle(&m, keyEvent(.escape)).cancelled);
        const ctrl_c = input.Event{ .key = .{ .code = .char, .cp = 'c', .mods = .{ .ctrl = true } } };
        try expect(v.handle(&m, ctrl_c).action == .ignore);
        _ = v.handle(&m, .{ .focus = true });
        try v.tryDraw(&m, c, root, dialog);
        try expect(v.handle(&m, keyEvent(.enter)).activated == .cancel);
        try expect(v.handle(&m, shortcut).activated == .save);
    }
}

test "blurred edits stay out of the field and unrelated scrolling passes through" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 24, 4);
    defer grid.deinit();
    var bytes: [32]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    v.draw(&m, grid.canvas(), V.text("Status"));
    _ = v.handle(&m, .{ .focus = false });
    try expect(v.handle(&m, keyEvent(.enter)).action == .ignore);
    v.draw(&m, grid.canvas(), V.field(.query, "Name"));
    try expect(v.handle(&m, mouseEvent(0, 2, .wheel_down)).action == .ignore);
    try expect(v.handle(&m, mouseEvent(0, 0, .wheel_down)).action == .redraw);
    _ = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'x' } });
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'A' });
    _ = v.handle(&m, .{ .focus = true });
    _ = v.handle(&m, .{ .paste_byte = 'B' });
    try expect(v.handle(&m, .paste_end).changed == null and m.query.value().len == 0);
    try expect(pasteInto(&v, &m, "ok").changed == .query);

    // A paste that already had an owner still reports the interrupted edit.
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'C' });
    try expect(v.handle(&m, .{ .focus = false }).rejected == .query);
    try expect(!m.query.paste.active and m.query.submission() == null);
    try expect(v.handle(&m, .paste_end).rejected == .query);
    _ = v.handle(&m, .{ .focus = true });
    try expect(v.handle(&m, keyEvent(.enter)).rejected == .query);
    try std.testing.expectEqualStrings("ok", m.query.value());
}

test "blurred presses cannot retarget Enter, edit or dismiss a dialog" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 40, 10);
    defer grid.deinit();
    const c = grid.canvas();
    const root = V.button(.other, "Options");
    const dialog = V.Dialog{ .width = 26, .height = 7, .dismiss_outside = true, .body = V.column(.{}, &.{
        V.button(.cancel, "Cancel"), V.button(.save, "Delete").onRelease(), V.checkbox(.done, "Send"),
    }) };
    var v = V{};
    var m = struct { done: bool = false }{};
    v.drawModal(&m, c, root, dialog);
    try expect(v.focused() == .cancel);
    const save = v.bounds(.save).?;
    const press = mouseEvent(save.x, save.y, .left);
    _ = v.handle(&m, .{ .focus = false });
    try expect(v.handle(&m, press).target == null and v.focused() == .cancel);
    try expect(v.pressed() == null and v.captured() == null);
    _ = v.handle(&m, .{ .focus = true });
    v.drawModal(&m, c.view(.{ .w = 38, .h = 10 }), root, dialog);
    var tail = press;
    tail.mouse.kind = .move;
    try expect(v.handle(&m, tail).target == null);
    tail.mouse.kind = .release;
    tail.mouse.button = .none;
    try expect(v.handle(&m, tail).target == null);
    try expect(v.handle(&m, keyEvent(.enter)).activated == .cancel);

    _ = v.handle(&m, .{ .focus = false });
    const done = v.bounds(.done).?;
    const cancel = v.bounds(.cancel).?;
    try expect(v.handle(&m, mouseEvent(done.x, done.y, .left)).changed == null and !m.done);
    try expect(v.handle(&m, mouseEvent(cancel.x, cancel.y, .left)).activated == null);
    try expect(!v.handle(&m, mouseEvent(0, 0, .left)).cancelled and v.modalActive());
    // A new press still works even if the previous release was lost.
    _ = v.handle(&m, .{ .focus = true });
    try expect(v.handle(&m, press).target == .save and v.pressed() == .save);
    try expect(v.handle(&m, tail).activated == .save);
}

test "a released pointer cannot confirm a different control, label, frame or gesture" {
    const V = TestUI;
    const t = std.testing;
    var m = struct {}{};
    var v = V{};
    var g = try core.Grid.init(t.allocator, 32, 4);
    defer g.deinit();
    const c = g.canvas();
    const node = V.button(.save, "Apply").onRelease();
    var up = mouseEvent(3, 0, .left);
    up.mouse.kind = .release;
    for (0..10) |i| {
        v.draw(&m, c, node);
        _ = v.handle(&m, mouseEvent(3, 0, .left));
        try t.expect(v.pressed() == .save);
        switch (i) {
            0 => _ = v.invalidate(),
            1 => _ = v.handle(&m, .{ .focus = false }),
            2 => _ = v.handle(&m, keyEvent(.tab)),
            3 => _ = v.handle(&m, .paste_begin),
            4 => v.draw(&m, c, V.button(.save, "Delete").onRelease()),
            5 => v.draw(&m, c, node.disabled(true)),
            6 => v.draw(&m, c.view(.{ .x = 1, .w = 31, .h = 4 }), node),
            7 => v.draw(&m, c, V.button(.cancel, "Apply").onRelease()),
            8 => v.drawModal(&m, c, node, .{ .body = V.button(.cancel, "OK").onRelease() }),
            9 => v.draw(&m, c, V.button(.save, "Apply")),
            else => unreachable,
        }
        try t.expect(v.pressed() == null);
        // Regaining window focus must not revive the interrupted hold.
        if (i == 1) _ = v.handle(&m, .{ .focus = true });
        v.draw(&m, c, node);
        var move = up;
        move.mouse.kind = .move;
        try t.expect(v.handle(&m, move).target == null);
        const late = v.handle(&m, up);
        try t.expect(late.target == null and late.activated == null);
        if (i == 3) _ = v.handle(&m, .paste_end);
    }
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .save);
    v.draw(&m, c, V.button(.save, "Apply"));
    try t.expect(v.handle(&m, mouseEvent(3, 0, .left)).activated == .save);
}

test "custom capture belongs to the focused control at its original clipped bounds" {
    const V = TestUI;
    const t = std.testing;
    const Probe = struct {
        fn render(_: *@This(), _: Canvas, _: Theme, _: bool) void {}
    };
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    var m = Probe{};
    const area = grid.canvas();
    const c = area.view(.{ .x = 2, .y = 1, .w = 20, .h = 4 });
    const source = V.custom(.status, &m, Probe.render);
    const other = V.custom(.other, &m, Probe.render).shortcut('o');
    const root = V.row(.{ .stack_below = 20 }, &.{ source, other });
    const press = mouseEvent(3, 1, .left);
    var drag = mouseEvent(20, 3, .left);
    drag.mouse.kind = .move;
    var up = drag;
    up.mouse.kind = .release;
    up.mouse.button = .none;

    for (0..13) |case| {
        var v = V{};
        v.draw(&m, c, root);
        try t.expect(v.handle(&m, press).target == .status);
        v.draw(&m, c, root);
        try t.expect(v.captured() == .status);
        try t.expect(v.handle(&m, drag).route(.status).?.clamped.?.x == 9);
        switch (case) {
            0 => _ = v.handle(&m, keyEvent(.tab)),
            1 => try t.expect(v.focus(.other)),
            2 => _ = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'o', .mods = .{ .alt = true } } }),
            3 => _ = v.handle(&m, .{ .focus = false }),
            4 => _ = v.handle(&m, .paste_begin),
            5 => _ = v.invalidate(),
            6 => v.draw(&m, c.view(.{ .w = 19, .h = 4 }), root),
            7 => v.draw(&m, area.view(.{ .x = 3, .y = 1, .w = 20, .h = 4 }), root),
            8 => v.draw(&m, c, V.row(.{}, &.{ source.disabled(true), other })),
            9 => v.draw(&m, c, V.row(.{}, &.{ V.button(.status, "New"), other })),
            10 => v.draw(&m, c, other),
            11 => v.drawModal(&m, c, root, .{ .body = V.button(.save, "OK") }),
            12 => {
                var hover = drag;
                hover.mouse.button = .none;
                try t.expect(v.handle(&m, hover).target == .other);
            },
            else => unreachable,
        }
        try t.expect(v.captured() == null);
        v.draw(&m, c, if (case % 2 == 0) V.button(.save, "Replaced") else root);
        try t.expect(v.handle(&m, drag).target == null);
        try t.expect(v.handle(&m, up).target == null);
        v.draw(&m, c, root);
        try t.expect(v.handle(&m, up).target == null);
        // The first fresh press and its release outside still work.
        if (case == 3) _ = v.handle(&m, .{ .focus = true });
        try t.expect(v.handle(&m, press).target == .status);
        try t.expect(v.handle(&m, up).route(.status).?.local == null);
        try t.expect(v.captured() == null);
    }
}

test "unreadable action captions keep focus but reject clicks, keys and shortcuts" {
    const V = TestUI;
    const t = std.testing;
    var m = struct { done: bool = false }{};
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 12, 3);
    defer grid.deinit();
    const root = V.column(.{}, &.{
        V.button(.save, "削除").shortcut('d').onRelease(),
        V.button(.cancel, "Cancel"),
        V.checkbox(.done, "保存").shortcut('s'),
    });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try t.expect(v.focused() == .save);
    v.draw(&m, c.view(.{ .w = 1, .h = 3 }), root);
    try t.expect(v.focused() == .save and c.get(0, 1).cp == 'C');
    try t.expect(v.neighbor(.down) == null and !v.moveFocus(.down));
    try t.expect(v.focus(.cancel) and v.neighbor(.up) == null and v.focus(.save));
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .save);
    try t.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'd', .mods = .{ .alt = true } } }).rejected == .save);
    var pointer = mouseEvent(0, 0, .left);
    _ = v.handle(&m, pointer);
    pointer.mouse.kind = .release;
    try t.expect(v.handle(&m, pointer).rejected == .save);
    try t.expect(v.focused() == .save);
    v.draw(&m, c.view(.{ .w = 2, .h = 3 }), root);
    try t.expect(c.get(0, 0).cp == '削');
    for ([_]input.Key{ .{ .code = .enter }, .{ .code = .char, .cp = ' ' } }) |plain| {
        var modified = plain;
        modified.mods.shift = true;
        try t.expect(v.handle(&m, .{ .key = modified }).activated == null);
        try t.expect(v.handle(&m, .{ .key = plain }).activated == .save);
    }
    const toggle = input.Event{ .key = .{ .code = .char, .cp = 's', .mods = .{ .alt = true } } };
    try t.expect(v.handle(&m, toggle).rejected == .done and !m.done);
    v.draw(&m, c.view(.{ .w = 4, .h = 3 }), root);
    try t.expect(c.get(2, 2).cp == '保');
    try t.expect(v.handle(&m, toggle).changed == .done and m.done);
}

test "an unfocused field stays distinguishable from a disabled one even with only placeholder text" {
    const V = TestUI;
    const t = std.testing;
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 6, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const first = V.button(.save, "Save");
    const field = V.field(.query, "Number");
    v.draw(&m, c, V.column(.{}, &.{ first, field }));
    const active = c.get(0, 1);
    v.draw(&m, c, V.column(.{}, &.{ first, field.disabled(true) }));
    try t.expect(active.cp == 'N' and !active.style.attrs.dim and c.get(0, 1).style.attrs.dim);
    try t.expect(v.bounds(.query) == null);
    v.theme = widgets.Theme.highContrastLight;
    v.draw(&m, c, V.column(.{}, &.{ first, field.disabled(true) }));
    const disabled = c.get(0, 1).style;
    try t.expect(disabled.attrs.italic and !disabled.attrs.dim);
}

test "pointer-only buttons and checkboxes preserve the caret and skip Tab" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 18, 4);
    defer grid.deinit();
    const c = grid.canvas();
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field, done: bool = false }{ .query = Field.init(&bytes) };
    var v = V{};
    const root = V.column(.{}, &.{
        V.field(.query, "Search"),
        V.button(.menu, "Help").pointerOnly().onRelease().shortcut('h'),
        V.checkbox(.done, "Done").pointerOnly().shortcut('d'),
        V.button(.cancel, "Cancel"),
    });
    v.draw(&m, c, root);
    try expect(v.last_error == null and v.focused() == .query and !v.focus(.menu));
    try expect(v.hit(0, 1) == .menu and v.hit(0, 2) == .done);
    const press = mouseEvent(0, 1, .left);
    var release = press;
    release.mouse.kind = .release;
    try expect(v.handle(&m, press).activated == null and v.pressed() == .menu);
    v.draw(&m, c, root);
    try expect(v.focused() == .query and v.pressed() == .menu);
    try expect(v.handle(&m, release).activated == .menu and v.focused() == .query);
    try expect(v.handle(&m, mouseEvent(0, 2, .left)).changed == .done and m.done);
    try expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'h', .mods = .{ .alt = true } } }).activated == .menu);
    try expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'd', .mods = .{ .alt = true } } }).changed == .done);
    try expect(!m.done and v.focused() == .query);
    try expect(pasteInto(&v, &m, "海").changed == .query);
    _ = v.handle(&m, press);
    _ = v.handle(&m, keyEvent(.tab));
    try expect(v.focused() == .cancel and v.pressed() == null);
    try expect(v.handle(&m, release).activated == null);
    try expect(v.handle(&m, keyEvent(.enter)).activated == .cancel);
    try std.testing.expectError(error.InvalidControl, v.tryDraw(&m, c, V.field(.query, "Input").pointerOnly(), null));
}

test "split VT reports track typed targets independently from repaint and resize" {
    const t = std.testing;
    const wire = @import("input_boundary.zig");
    var tty = struct {
        parser: input.Parser = .{},
        boundary: wire.Boundary = .{},

        fn read(self: *@This(), bytes: []const u8) ?input.Event {
            for (bytes) |b| {
                self.boundary.byte(b);
                if (self.parser.feed(b)) |ev| {
                    if (self.boundary.deliver(ev)) return ev;
                }
            }
            return null;
        }
    }{};
    var grid = try core.Grid.init(t.allocator, 38, 6);
    defer grid.deinit();
    var v = TestUI{};
    var bytes: [32]u8 = undefined;
    var model = struct { query: Field, done: bool = false }{ .query = Field.init(&bytes) };
    const form = TestUI.column(.{}, &.{ TestUI.field(.query, "Search"), TestUI.checkbox(.done, "Done") });
    v.draw(&model, grid.canvas(), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("\x1b[<0;1;1") == null);
    v.draw(&model, grid.canvas(), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("M").? == .mouse);

    try t.expect(tty.read("\x1b[200") == null);
    v.draw(&model, grid.canvas().view(.{ .w = 21, .h = 4 }), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("~").? == .paste_begin);
    try t.expect(tty.read("\x1b[201~").? == .paste_end);

    try t.expect(tty.read("\x1b[200") == null);
    try t.expect(v.focus(.done));
    v.draw(&model, grid.canvas(), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("~OLD\x03\x1b[201~") == null);
    try t.expect(tty.read("\x1b[<0;1;1") == null);
    _ = v.invalidate();
    v.draw(&model, grid.canvas(), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("M\x1b[<0;1;1m") == null);
    try t.expect(tty.read("\x1b[<0;1;1M").? == .mouse);

    var bar = hints.Controller(TestId){};
    var actions = [_]TestUI.HintAction{.{ .id = .save, .key = "s" }};
    _ = try bar.draw(grid.canvas(), &actions, .{});
    wire.painted(&tty, &grid);
    try t.expect(tty.read("\x1b[<0;1;1") == null);
    _ = try bar.draw(grid.canvas(), &actions, .{ .hovered = 0 });
    wire.painted(&tty, &grid);
    try t.expect(tty.read("M").? == .mouse);
    try t.expect(tty.read("\x1b[<0;1;1") == null);
    actions[0].id = .done;
    _ = try bar.draw(grid.canvas(), &actions, .{});
    wire.painted(&tty, &grid);
    try t.expect(tty.read("M\x1b[<0;1;1m") == null);
}

test "wheel focus skips pointer-only controls in both directions" {
    const V = TestUI;
    var grid = try core.Grid.init(std.testing.allocator, 20, 2);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    var scroll = Scroll{};
    const root = V.scrollColumn(&scroll, .{}, &.{
        V.button(.save, "First"), V.button(.menu, "Mouse").pointerOnly(), V.button(.done, "Last"),
    });
    try v.tryDraw(&m, grid.canvas(), root, null);
    try std.testing.expect(v.focused() == .save and v.bounds(.done) == null);
    _ = v.handle(&m, mouseEvent(0, 0, .wheel_down));
    try std.testing.expect(v.focused() == .done);
    try v.tryDraw(&m, grid.canvas(), root, null);
    try std.testing.expect(v.hit(0, 0) == .menu);
    _ = v.handle(&m, mouseEvent(0, 0, .wheel_up));
    try std.testing.expect(v.focused() == .save);
}

test "background window keeps the keyboard owner, viewport and selection without a live caret" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 8, 4);
    defer grid.deinit();
    const c = grid.canvas();
    var store: [64]u8 = undefined;
    var picks: Picker.Storage(3, 32) = undefined;
    var m = TestModel{ .query = Field.init(&store), .other = try picks.init(&.{ "Osaka", "東京", "横浜" }) };
    try t.expect(m.query.set("0123456789abc"));
    try m.query.selectBytes(10, 13);
    var inspection_data: inspection.Recorder(8) = .{};
    const sink = inspection_data.sink();
    var v = V{ .inspector = sink };
    const root = V.column(.{}, &.{
        V.field(.query, ""),
        V.button(.save, "Save").onRelease(),
        V.list(.menu, &.{ "Osaka", "東京" }).fixed(2),
    });
    v.draw(&m, c, root);
    const cursor = grid.text_cursor.?;
    try t.expect(cursor.x == 7 and c.get(0, 0).cp == '6');
    const state = m.query.editor.first;
    try t.expect(sink.records()[sink.find("query").?].focused);
    try t.expectEqual(Action.redraw, v.handle(&m, .{ .focus = false }).action);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .query and grid.text_cursor == null);
    try t.expect(!sink.records()[sink.find("query").?].focused);
    try t.expectEqual(state, m.query.editor.first);
    try t.expect(c.get(0, 0).cp == '6' and c.get(4, 0).style.attrs.underline);
    try t.expect(!c.get(7, 0).style.attrs.reverse);
    try t.expectEqual(Action.redraw, v.handle(&m, .{ .focus = true }).action);
    v.draw(&m, c, root);
    try t.expectEqual(cursor, grid.text_cursor.?);
    try t.expectEqualStrings("abc", m.query.selected());
    try t.expect(c.get(7, 0).style.attrs.reverse);

    const down = input.Event{ .mouse = .{ .button = .left, .kind = .press, .x = 2, .y = 1 } };
    _ = v.handle(&m, down);
    try t.expect(v.pressed() == .save);
    _ = v.handle(&m, .{ .focus = false });
    v.draw(&m, c, root);
    try t.expect(v.pressed() == null and v.focused() == .save and !c.get(0, 1).style.attrs.reverse);
    _ = v.handle(&m, .{ .focus = true });
    var up = down;
    up.mouse.kind = .release;
    try t.expect(v.handle(&m, up).activated == null);
    v.draw(&m, c, root);
    try t.expect(c.get(0, 1).style.attrs.reverse);
    try t.expect(v.focus(.menu));
    _ = v.handle(&m, keyEvent(.down));
    _ = v.handle(&m, .{ .focus = false });
    v.draw(&m, c, root);
    try t.expect(v.focused() == .menu and m.menu.index == 1);
    try t.expect(c.get(0, 3).style.attrs.underline and !c.get(0, 3).style.attrs.reverse);
    _ = v.handle(&m, .{ .focus = true });
    v.draw(&m, c, root);
    try t.expect(c.get(0, 3).style.attrs.reverse);
}

test "a background window frame disarms a modal even in a host that only forwards keys and mouse" {
    const V = TestUI;
    const t = std.testing;
    const Model = struct {
        v: V,
        modal: bool = false,
        submitted: bool = false,

        pub fn event(self: *@This(), ev: input.Event) Action {
            if (ev == .focus) return .ignore;
            const result = self.v.handle(self, ev);
            if (result.activated == .save) self.modal = true;
            if (result.activated == .status) self.submitted = true;
            if (result.cancelled) self.modal = false;
            return result.action;
        }

        pub fn draw(self: *@This(), c: Canvas, _: @import("app.zig").Frame) void {
            const dialog = V.Dialog{ .title = "Save?", .body = V.row(.{}, &.{
                V.button(.cancel, "Cancel"), V.button(.status, "OK").onRelease(),
            }) };
            self.v.tryDraw(self, c, V.button(.save, "Save"), if (self.modal) dialog else null) catch unreachable;
        }
    };
    const sys = System{ .theme = design.preset(.paper) };
    for ([_]@import("renderer.zig").Mode{ .rgb, .mono }) |mode| {
        var m = Model{ .v = .{ .system = &sys } };
        var s = try @import("testing.zig").init(t.allocator, &m, 60, 12, .{ .mode = mode, .focused_input = true });
        defer s.deinit();
        _ = s.step(0);
        _ = s.press(.enter);
        _ = s.step(0);
        const rect = m.v.bounds(.status).?;
        var click = input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = @intCast(rect.x), .y = @intCast(rect.y) } };
        _ = s.dispatch(click);
        _ = s.step(0);
        try t.expect(m.v.pressed() == .status);
        _ = s.dispatch(.{ .focus = false });
        const bg = s.step(0).?;
        try t.expect(bg.bytes != 0 and m.v.modalActive());
        try t.expect(m.v.focused() == .status and m.v.pressed() == null and m.v.captured() == null);
        const c = s.renderer.canvas();
        try t.expect(!c.get(rect.x, rect.y).style.attrs.reverse);
        _ = s.dispatch(.{ .focus = true });
        click.mouse.kind = .release;
        _ = s.dispatch(click);
        _ = s.step(0);
        try t.expect(!m.submitted and m.v.focused() == .status);
        try t.expect(c.get(rect.x, rect.y).style.attrs.reverse);
        _ = s.press(.escape);
        _ = s.step(0);
        try t.expect(!m.v.modalActive() and m.v.focused() == .save);
    }
}

test "stacked dialogs restore each layer, anchor to previous controls and guard a stale release" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 60, 18);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 52, .h = 16 });
    const root = V.column(.{}, &.{ V.button(.save, "Save"), V.button(.menu, "More") });
    const review = V.Dialog{
        .scope_id = 7,
        .title = "Review",
        .width = 27,
        .height = 6,
        .body = V.column(.{}, &.{ V.button(.cancel, "Cancel"), V.button(.status, "Details") }),
    };
    const help = V.Dialog{
        .scope_id = 9,
        .title = "Help",
        .width = 21,
        .height = 5,
        .anchor = .{ .control = .status },
        .dismiss_outside = true,
        .body = V.column(.{}, &.{ V.button(.other, "Back").onRelease(), V.button(.done, "Next") }),
    };
    try v.tryDrawDialogs(&m, c, root, &.{});
    try t.expect(v.focus(.menu));
    v.drawModal(&m, c, root, review);
    try t.expect(v.focused() == .cancel and v.focus(.status));
    _ = v.invalidate();
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try v.tryDrawDialogs(&m, c, root, &.{ review, help });
    try t.expectEqual(2, v.modalDepth());
    try t.expectEqual(9, v.modalId().?);
    const f = v.modalBounds().?;
    try t.expect(f.x >= c.ox and f.y >= c.oy and f.x + f.w <= c.ox + c.w and f.y + f.h <= c.oy + c.h);
    try t.expect(v.focused() == .other and v.bounds(.menu) == null and v.bounds(.status) == null);
    try t.expect(!v.focus(.cancel));
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.focused() == .done);
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.focused() == .other);
    const target = v.bounds(.other).?;
    var click = mouseEvent(target.x, target.y, .left);
    _ = v.handle(&m, click);
    try v.tryDrawDialogs(&m, c, root, &.{ review, help });
    try t.expect(v.pressed() == .other);
    var sibling = help;
    sibling.scope_id = 12;
    try v.tryDrawDialogs(&m, c, root, &.{ review, sibling });
    try t.expect(v.captured() == null and v.pressed() == null);
    click.mouse.kind = .release;
    try t.expect(v.handle(&m, click).activated == null);
    const outside = v.handle(&m, mouseEvent(c.ox, c.oy, .left));
    try t.expect(outside.cancelled);
    v.drawModal(&m, c, root, review);
    try t.expect(v.focused() == .status and v.modalId().? == 7);
    var tail = mouseEvent(c.ox, c.oy, .left);
    tail.mouse.kind = .release;
    try t.expect(v.handle(&m, tail).target == null);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .menu and v.modalId() == null and v.modalBounds() == null);
}

test "a changed dialog ancestor interrupts paste even if input bounds and ID match" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 40, 16);
    defer grid.deinit();
    var bytes: [32]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    const c = grid.canvas();
    const root = V.button(.menu, "Open");
    var review = V.Dialog{ .scope_id = 7, .body = V.button(.save, "Save") };
    const entry = V.Dialog{ .scope_id = 9, .body = V.field(.query, "Label") };
    v.draw(&m, c, root);
    v.drawDialogs(&m, c, root, &.{ review, entry });
    try t.expect(v.focused() == .query);
    const area = v.bounds(.query);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'a' });
    grid.input_targets = .{};
    v.drawDialogs(&m, c, root, &.{ review, entry });
    try t.expect(m.query.paste.active);
    const stable = grid.input_targets;
    grid.input_targets = .{};
    review.scope_id += 1;
    v.drawDialogs(&m, c, root, &.{ review, entry });
    try t.expectEqualDeep(area, v.bounds(.query));
    try t.expect(grid.input_targets.owner != stable.owner and grid.input_targets.pointer != stable.pointer);
    try t.expect(!m.query.paste.active);
    _ = v.handle(&m, .{ .paste_byte = 'b' });
    try t.expect(v.handle(&m, .paste_end).rejected == .query);
    try t.expectEqualStrings("", m.query.value());
    _ = pasteInto(&v, &m, "new");
    try t.expectEqualStrings("new", m.query.value());
    try v.tryDrawDialogs(&m, c, root, &.{review});
    try t.expect(v.focused() == .save);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .menu);
}

test "an invalid dialog chain never paints a partial frame or leaves a stale target" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 40, 12);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const c = grid.canvas();
    const root = V.button(.save, "Save");
    const dialog = V.Dialog{ .scope_id = 4, .body = V.text("Waiting") };
    var stack = [_]V.Dialog{dialog} ** (max_dialogs + 1);
    for (&stack, 1..) |*d, index| d.scope_id = index;
    try v.tryDrawDialogs(&m, c, root, stack[0..max_dialogs]);
    try t.expect(v.modalActive() and v.modalDepth() == max_dialogs and v.focused() == null);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    for ([_]DrawError{ error.DuplicateId, error.InvalidControl, error.TooDeep, error.DuplicateId }, 0..) |expected, i| {
        v.draw(&m, c, root);
        try t.expect(v.focused() == .save);
        c.put(0, 0, '*', .{});
        var bad = dialog;
        bad.scope_id = 0;
        const result = switch (i) {
            0 => v.tryDrawDialogs(&m, c, root, &.{ dialog, dialog }),
            1 => v.tryDrawDialogs(&m, c, root, &.{bad}),
            2 => v.tryDrawDialogs(&m, c, root, &stack),
            else => v.tryDrawDialogs(&m, c, root, &.{.{ .body = V.button(.save, "Again") }}),
        };
        try t.expectError(expected, result);
        try t.expectEqual(@as(u21, '*'), c.get(0, 0).cp);
        try t.expect(v.focused() == null and v.modalId() == null and v.modalBounds() == null);
        try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    }
}

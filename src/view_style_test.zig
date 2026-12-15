//! Shortcut interaction and inherited styles in composed views.
const std = @import("std");
const fixture = @import("view_test_helpers.zig");
const core = @import("core.zig");
const hints = @import("hints.zig");
const widgets = @import("widgets.zig");
const design = @import("design.zig");
const Field = @import("field.zig");
const System = design.System;
const Theme = widgets.Theme;
const TestId = fixture.TestId;
const TestUI = fixture.TestUI;
const keyEvent = fixture.keyEvent;
const mouseEvent = fixture.mouseEvent;

test "hint bar hover follows only enabled targets without moving the text selection" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 44, 5);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 40, .h = 3 });
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    try t.expect(m.query.set("東京 line"));
    try m.query.selectBytes(0, "東京".len);
    var v = V{};
    const bar = V.hintBar(&.{}, &.{
        .{ .id = .save, .key = "s", .label = "Save" },
        .{ .key = "n/N", .label = "Move" },
        .{ .id = .done, .key = "d", .label = "Done", .disabled = true },
    });
    const root = V.column(.{}, &.{ V.field(.query, "Search"), bar });
    try v.tryDraw(&m, c, root, null);
    const save = v.bounds(.save).?;
    var hover = mouseEvent(save.x, save.y, .none);
    hover.mouse.kind = .move;
    const over = v.handle(&m, hover);
    try t.expect(over.target == .save and over.activated == null and over.action == .redraw);
    try v.tryDraw(&m, c, root, null);
    try t.expect(c.get(0, 1).style.attrs.underline and !c.get(0, 1).style.attrs.reverse);
    try t.expect(!c.get(2, 1).style.attrs.underline);
    hover.mouse.x = save.x + save.w - 1;
    try t.expect(v.handle(&m, hover).action == .ignore);
    hover.mouse.x += 1;
    try t.expect(v.handle(&m, hover).action == .redraw);
    try v.tryDraw(&m, c, root, null);
    try t.expect(!c.get(0, 1).style.attrs.underline);
    for ([_]usize{ 8, 18 }) |x| {
        hover.mouse.x = c.ox + x;
        const miss = v.handle(&m, hover);
        try t.expect(miss.target == null and miss.action == .ignore);
        try v.tryDraw(&m, c, root, null);
        try t.expect(!c.get(x, 1).style.attrs.underline);
    }
    try t.expect(v.focused() == .query and v.pressed() == null);
    try t.expectEqualStrings("東京", m.query.selected());
}

test "hint bar hover rechecks the clipped layout and active dialog before painting" {
    const V = TestUI;
    const t = std.testing;
    var r = try @import("renderer.zig").Renderer.init(t.allocator, 32, 8);
    defer r.deinit();
    r.setMode(.mono);
    var v = V{};
    var m = struct {}{};
    const bar = V.hintBar(&.{}, &.{
        .{ .id = .menu, .key = "m", .label = "Menu" },
        .{ .id = .save, .key = "s", .label = "Save", .priority = 1 },
    });
    try v.tryDraw(&m, r.canvas(), bar, null);
    var hover = mouseEvent(0, 0, .none);
    hover.mouse.kind = .move;
    _ = v.handle(&m, hover);
    try v.tryDraw(&m, r.canvas(), bar, null);
    var bytes: [2048]u8 = undefined;
    var stream = std.io.fixedBufferStream(&bytes);
    _ = try r.present(stream.writer());
    try t.expect(std.mem.indexOf(u8, stream.getWritten(), ";4m") != null);

    // The other action now occupies this cell. It needs fresh movement.
    try r.resize(6, 8);
    try v.tryDraw(&m, r.canvas(), bar, null);
    try t.expect(v.hit(0, 0) == .save and !r.canvas().get(0, 0).style.attrs.underline);
    _ = v.handle(&m, hover);
    try v.tryDraw(&m, r.canvas(), bar, null);
    try t.expect(r.canvas().get(0, 0).style.attrs.underline);
    try r.resize(32, 8);
    const c = r.canvas();
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(8, 0).style.attrs.underline);
    _ = v.handle(&m, hover);
    const dialog = V.Dialog{ .width = 16, .height = 5, .body = V.hintBar(&.{}, &.{.{ .id = .cancel, .key = "Esc" }}) };
    try v.tryDraw(&m, c, bar, dialog);
    try t.expect(!c.get(0, 0).style.attrs.underline and v.handle(&m, hover).target == null);
    const cancel = v.bounds(.cancel).?;
    var inside = mouseEvent(cancel.x, cancel.y, .none);
    inside.mouse.kind = .move;
    _ = v.handle(&m, inside);
    try v.tryDraw(&m, c, bar, dialog);
    try t.expect(c.get(cancel.x, cancel.y).style.attrs.underline);
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(0, 0).style.attrs.underline);
    _ = v.handle(&m, hover);
    _ = v.handle(&m, .{ .focus = false });
    _ = v.handle(&m, .{ .focus = true });
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(0, 0).style.attrs.underline);
    _ = v.handle(&m, hover);
    _ = v.invalidate();
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(0, 0).style.attrs.underline);
}

test "hint bar hover cannot turn a captured drag or a lost release into a click" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 32, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var v = V{};
    const bar = V.hintBar(&.{}, &.{
        .{ .id = .save, .key = "s" }, .{ .id = .menu, .key = "m" },
    });
    try v.tryDraw(&m, c, bar, null);
    const press = mouseEvent(0, 0, .left);
    const x = v.bounds(.menu).?.x;
    var move = mouseEvent(x, 0, .left);
    move.mouse.kind = .move;
    var release = move;
    release.mouse.kind = .release;
    _ = v.handle(&m, press);
    _ = v.handle(&m, move);
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(0, 0).style.attrs.underline and !c.get(x, 0).style.attrs.underline);
    try t.expect(v.handle(&m, release).activated == null);
    _ = v.handle(&m, press);
    move.mouse.button = .none;
    try t.expect(v.handle(&m, move).activated == null and v.captured() == null);
    try v.tryDraw(&m, c, bar, null);
    try t.expect(c.get(x, 0).style.attrs.underline and !c.get(0, 0).style.attrs.underline);
    try t.expect(v.handle(&m, release).activated == null);
}

test "hint bar inherits theme and confirms only pointer releases without stealing text focus" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 40, 5);
    defer grid.deinit();
    const c = grid.canvas();
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    const bar = V.hintBar(&.{ .variant = .keycaps }, &.{
        .{ .id = .save, .key = "s", .label = "Save" },
        .{ .key = "↑↓", .label = "Move" },
        .{ .id = .done, .key = "D", .disabled = true },
    });
    const root = V.column(.{}, &.{ V.field(.query, "Search"), bar, V.button(.cancel, "Cancel") }).themed(Theme.dusk);
    try v.tryDraw(&m, c, root, null);
    try expect(v.focused() == .query and !v.focus(.save));
    try expect(c.get(1, 1).style.fg == Theme.dusk.accent);
    try expect(v.bounds(.done) == null);
    const save = v.bounds(.save).?;
    for (0..c.w) |x| try expect(v.hit(x, 1) == if (x < save.w) TestId.save else null);
    try expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 's' } }).changed == .query);
    const press = mouseEvent(save.x, save.y, .left);
    var release = mouseEvent(save.x + save.w - 1, save.y, .left);
    release.mouse.kind = .release;
    _ = v.handle(&m, .{ .focus = false });
    try expect(v.handle(&m, press).activated == null and v.pressed() == null);
    try expect(v.captured() == null and v.handle(&m, release).activated == null);
    _ = v.handle(&m, press);
    _ = v.handle(&m, .{ .focus = true });
    try expect(v.handle(&m, release).activated == null);
    try expect(v.handle(&m, press).activated == null and v.pressed() == .save);
    try v.tryDraw(&m, c, root, null);
    const attrs = c.get(1, 1).style.attrs;
    try expect(attrs.reverse and attrs.underline);
    try expect(v.handle(&m, release).activated == .save and v.focused() == .query);
    _ = v.handle(&m, press);
    _ = v.handle(&m, keyEvent(.tab));
    try expect(v.focused() == .cancel and v.handle(&m, release).activated == null);
}

test "hint bar fits width, wraps at actual track width and hides low priorities" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 32, 8);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var v = V{};
    const actions = &[_]V.HintAction{
        .{ .id = .menu, .key = "m", .label = "Menu" },
        .{ .id = .save, .key = "s", .label = "Save", .priority = 1 },
    };
    const bar = V.hintBar(&.{ .variant = .toolbar, .wrap = true }, actions);
    const below = V.button(.done, "Done");
    try v.tryDraw(&m, c, V.row(.{}, &.{ bar.fit(), below }), null);
    // Two four-column captions, each with a one-column inset on both
    // sides, plus the two-column gap.
    try expect(v.bounds(.done).?.x == 14);
    const narrow = c.view(.{ .x = 1, .y = 1, .w = 6, .h = 6 });
    try v.tryDraw(&m, narrow, V.column(.{}, &.{ bar, below }), null);
    try expect(v.bounds(.done).?.y == 5 and v.hit(2, 4) == .save and v.hit(2, 2) == .menu);
    try v.tryDraw(&m, narrow, V.hintBar(&.{}, actions), null);
    try expect(v.bounds(.menu) == null and v.hit(1, 1) == .save);
    try std.testing.expectError(error.DuplicateId, v.tryDraw(&m, narrow, V.column(.{}, &.{
        V.hintBar(&.{}, actions), V.button(.menu, "Other"),
    }), null));
    try expect(v.bounds(.save) == null);
}

test "held hint actions cancel on command changes, disabled ancestors and modal transitions" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 8);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var v = V{};
    const bar = V.hintBar(&.{}, &.{.{ .id = .save, .key = "s", .label = "Save" }});
    const press = mouseEvent(0, 0, .left);
    var release = press;
    release.mouse.kind = .release;
    for ([_]V.Node{
        V.hintBar(&.{}, &.{.{ .id = .save, .key = "s", .label = "Send" }}),
        V.hintBar(&.{ .disabled = 1 }, &.{.{ .id = .save, .key = "s", .label = "Save" }}),
        V.column(.{}, &.{bar}).disabled(true),
        V.spacer(),
    }) |replacement| {
        try v.tryDraw(&m, c, bar, null);
        _ = v.handle(&m, press);
        try expect(v.pressed() == .save);
        try v.tryDraw(&m, c, replacement, null);
        try expect(v.pressed() == null and v.handle(&m, release).activated == null);
    }
    try v.tryDraw(&m, c, bar, null);
    _ = v.handle(&m, press);
    try v.tryDraw(&m, c, bar, .{ .body = V.hintBar(&.{}, &.{.{ .id = .cancel, .key = "Cancel" }}) });
    try expect(v.bounds(.save) == null and v.bounds(.cancel) != null);
    try expect(v.handle(&m, release).activated == null);
    try std.testing.expectError(error.InvalidControl, v.tryDraw(&m, c, V.hintBar(&.{ .focused = 0 }, &.{}), null));
    const many = [_]V.HintAction{.{ .key = "x" }} ** (hints.max_items + 1);
    try std.testing.expectError(error.TooManyChildren, v.tryDraw(&m, c, V.hintBar(&.{}, &many), null));
}

test "view design system inherits through panels and restores siblings after explicit overrides" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 20, 7);
    defer grid.deinit();
    const sys = System{ .styles = .{
        .rule = .{ .fg = 0x456789 },
        .title = .{ .fg = 0xabcdef },
        .button = .{ .fg = 0x123456 },
    } };
    const paper = System{ .theme = design.preset(.paper) };
    var v = V{ .system = &sys };
    var m = struct {}{};
    const root = V.panel("Heading", &.{
        V.text("Title").semantic(.title),
        V.column(.{}, &.{V.text("Alternate").muted()}).withSystem(&paper).fixed(1),
        V.paragraph("Legacy").withSystem(&paper).themed(Theme.dusk).fixed(1),
        V.button(.save, "Save").onRelease(),
        V.button(.done, "Done").disabled(true),
    });
    try v.tryDraw(&m, grid.canvas(), root, null);
    try expect(grid.cells[0].style.eql(sys.style(.rule, .{})));
    try expect(grid.cells[3].style.eql(sys.style(.title, .{})));
    try expect(grid.cells[21].style.eql(sys.style(.title, .{})));
    try expect(grid.cells[41].style.eql(paper.style(.secondary, .{})));
    try expect(grid.cells[61].style.eql(Theme.dusk.normal()));
    try expect(grid.cells[81].style.eql(sys.style(.button, .{ .focused = true })));
    try expect(grid.cells[101].style.eql(sys.style(.button, .{ .disabled = true })));
    _ = v.handle(&m, mouseEvent(1, 4, .left));
    try v.tryDraw(&m, grid.canvas(), root, null);
    try expect(grid.cells[81].style.eql(sys.style(.button, .{ .pressed = true })));
    v.system = null;
    try v.tryDraw(&m, grid.canvas(), root, null);
    try expect(grid.cells[21].style.eql(v.theme.normal()));
    try expect(v.hit(1, 4) == .save and v.pressed() == .save);
}

test "view design system uses separate list marker and label cues with stable hit targets" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 12, 5);
    defer grid.deinit();
    const sys = System{ .styles = .{
        .field = .{ .bg = 0x234567 },
        .tab = .{ .fg = 0x56789a },
        .row = .{ .fg = 0x112233 },
    } };
    var v = V{};
    var bytes: [32]u8 = undefined;
    var m = struct { query: Field, group: widgets.Selection = .{}, menu: widgets.Selection = .{} }{ .query = Field.init(&bytes) };
    const labels = &.{ "One", "Two", "Three" };
    const root = V.column(.{}, &.{
        V.list(.menu, labels).fixed(3), V.tabs(.group, labels), V.field(.query, "Search"),
    }).withSystem(&sys);
    try v.tryDraw(&m, grid.canvas(), root, null);
    const selected = design.State{ .selected = true, .focused = true };
    try expect(grid.cells[0].style.eql(sys.style(.marker, selected)));
    try expect(grid.cells[1].style.eql(sys.style(.row, selected)));
    try expect(grid.cells[2].style.eql(sys.style(.body, selected)));
    try expect(grid.cells[36].style.eql(sys.style(.tab, .{ .selected = true })));
    try expect(grid.cells[48].style.bg == 0x234567);
    try v.tryDraw(&m, grid.canvas().view(.{ .w = 4, .h = 5 }), root, null);
    try expect(grid.cells[0].cp == 'O' and grid.cells[0].style.attrs.reverse);
    _ = v.handle(&m, mouseEvent(1, 2, .left));
    try expect(m.menu.index == 2);
    try v.tryDraw(&m, grid.canvas(), root, null);
    try expect(grid.cells[24].style.eql(sys.style(.marker, selected)));
}

test "view design system list inherits blended row backgrounds unless explicitly overridden" {
    var grid = try core.Grid.init(std.testing.allocator, 8, 2);
    defer grid.deinit();
    var sys = System{ .styles = .{ .row = .{ .bg = 0xabcdef, .opacity = 0.5 } } };
    var v = TestUI{ .system = &sys };
    var m = struct { menu: widgets.Selection = .{} }{};
    const root = TestUI.list(.menu, &.{ "One", "Two" });
    try v.tryDraw(&m, grid.canvas(), root, null);
    const selected = sys.style(.row, .{ .selected = true, .focused = true }).bg;
    for (grid.cells[0..8]) |cell| try std.testing.expectEqual(selected, cell.style.bg);
    for (grid.cells[8..16]) |cell| try std.testing.expectEqual(sys.style(.row, .{}).bg, cell.style.bg);
    sys.styles.body.bg = 0x123456;
    sys.styles.marker.bg = 0xfedcba;
    try v.tryDraw(&m, grid.canvas(), root, null);
    try std.testing.expectEqual(0xfedcba, grid.cells[0].style.bg);
    try std.testing.expectEqual(selected, grid.cells[1].style.bg);
    try std.testing.expectEqual(0x123456, grid.cells[2].style.bg);
    try std.testing.expectEqual(0x123456, grid.cells[10].style.bg);
}

test "view design system footer patch is scoped to the bar and preserves targets" {
    const V = TestUI;
    const sys = System{ .styles = .{ .footer = .{ .bg = 0x142634 } } };
    var grid = try core.Grid.init(std.testing.allocator, 30, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var v = V{};
    var m = struct {}{};
    const bar = V.hintBar(&.{}, &.{.{ .id = .save, .key = "s", .label = "Save" }});
    const root = V.column(.{}, &.{ bar.withSystem(&sys), V.button(.cancel, "Cancel") });
    try v.tryDraw(&m, c, root, null);
    const bounds = v.bounds(.save).?;
    try std.testing.expect(v.hit(bounds.x, bounds.y) == .save);
    try std.testing.expect(c.get(bounds.x, bounds.y).style.bg == 0x142634);
    try std.testing.expect(c.get(0, 1).style.bg != 0x142634);
}

test "button hover is opt-in, caption only in mono, and leaves keyboard ownership alone" {
    const t = std.testing;
    const V = TestUI;
    var r = try @import("renderer.zig").Renderer.init(t.allocator, 12, 6);
    defer r.deinit();
    r.setMode(.mono);
    var v = V{};
    var m = struct { done: bool = false }{};
    const root = V.column(.{}, &.{
        V.button(.cancel, "Back"),
        V.button(.save, "保存").fixed(3).onRelease(),
        V.checkbox(.done, "Mail"),
        V.button(.other, "Off").disabled(true),
    });
    const c = r.canvas();
    try v.tryDraw(&m, c, root, null);
    var move = mouseEvent(1, 1, .none);
    move.mouse.kind = .move;
    try t.expect(v.handle(&m, move).action == .ignore);
    v.button_hover = true;
    const enter = v.handle(&m, move);
    try t.expect(enter.action == .redraw and enter.hover_changed and enter.activated == null);
    try v.tryDraw(&m, c, root, null);
    try t.expect(v.focused() == .cancel and c.get(4, 0).style.attrs.reverse);
    for (1..4) |y| {
        for (0..12) |x| try t.expectEqual(y == 2 and x >= 4 and x < 8, c.get(x, y).style.attrs.underline);
    }
    var bytes: [2048]u8 = undefined;
    var stream = std.io.fixedBufferStream(&bytes);
    _ = try r.present(stream.writer());
    try t.expect(std.mem.indexOf(u8, stream.getWritten(), ";4m") != null);
    move.mouse.x = 11;
    move.mouse.y = 3;
    try t.expect(v.handle(&m, move).action == .ignore);
    move.mouse.y = 4;
    try t.expect(v.handle(&m, move).action == .redraw);
    try v.tryDraw(&m, c, root, null);
    try t.expect(!m.done and !c.get(4, 2).style.attrs.underline);
    for (0..12) |x| try t.expectEqual(x >= 4 and x < 8, c.get(x, 4).style.attrs.underline);
    move.mouse.y = 5;
    try t.expect(v.handle(&m, move).action == .redraw);
    try t.expect(v.handle(&m, move).action == .ignore);
    move.mouse.y = 0;
    try t.expect(v.handle(&m, move).action == .ignore);
    move.mouse.y = 2;
    _ = v.handle(&m, move);
    const unowned = v.handle(&m, keyEvent(.f12));
    try t.expect(unowned.hover_changed and unowned.action == .ignore);
    try v.tryDraw(&m, c, root, null);
    try t.expect(!c.get(4, 2).style.attrs.underline);
    _ = v.handle(&m, move);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .cancel);
    _ = v.handle(&m, mouseEvent(1, 2, .left));
    move.mouse.button = .left;
    move.mouse.y = 4;
    _ = v.handle(&m, move);
    try t.expect(v.captured() == .save and v.pointer_hover == null);
    try v.tryDraw(&m, c, root, null);
    try t.expect(!c.get(4, 4).style.attrs.underline and !m.done);
}

test "button hover respects style patches, replacement, disabled controls and dialog lifetime" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 28, 6);
    defer grid.deinit();
    const c = grid.canvas();
    var system = System{};
    var v = V{ .button_hover = true, .system = &system };
    var m = struct {}{};
    const root = V.column(.{}, &.{ V.button(.cancel, "Back"), V.button(.save, "Save") });
    try v.tryDraw(&m, c, root, null);
    var move = mouseEvent(12, 1, .none);
    move.mouse.kind = .move;
    for (0..8) |change| {
        _ = v.handle(&m, move);
        try v.tryDraw(&m, c, root, null);
        try t.expect(c.get(12, 1).style.attrs.underline);
        switch (change) {
            0 => {
                system.styles.button.remove.underline = true;
                try v.tryDraw(&m, c, root, null);
                try t.expect(!c.get(12, 1).style.attrs.underline);
                system.styles.button.remove.underline = false;
                v.button_hover = false;
                try v.tryDraw(&m, c, root, null);
                v.button_hover = true;
            },
            1, 2 => try v.tryDraw(&m, c, V.column(.{}, &.{
                V.button(.cancel, "Back"),
                V.button(.save, if (change == 1) "Send" else "Save").disabled(change == 2),
            }), null),
            3 => try v.tryDraw(&m, c, root, .{ .body = V.button(.other, "Close") }),
            4 => {
                _ = v.handle(&m, .{ .focus = false });
                _ = v.handle(&m, .{ .focus = true });
            },
            5 => {
                _ = v.handle(&m, .paste_begin);
                _ = v.handle(&m, .paste_end);
            },
            6 => try v.tryDraw(&m, c.view(.{ .w = 24, .h = 6 }), root, null),
            7 => _ = v.invalidate(),
            else => unreachable,
        }
        try v.tryDraw(&m, c, root, null);
        try t.expect(!c.get(12, 1).style.attrs.underline);
    }
}

test "button hover does not follow a scrolled form to a new row" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 12, 3);
    defer grid.deinit();
    var v = V{ .button_hover = true };
    var m = struct {}{};
    var scroll = @import("view.zig").Scroll{};
    const root = V.column(.{}, &.{
        V.button(.cancel, "Back"),
        V.scrollColumn(&scroll, .{}, &.{
            V.button(.save, "Save"),
            V.button(.other, "More"),
            V.button(.menu, "Menu"),
        }),
    });
    const c = grid.canvas();
    try v.tryDraw(&m, c, root, null);
    var move = mouseEvent(4, 2, .none);
    move.mouse.kind = .move;
    _ = v.handle(&m, move);
    try v.tryDraw(&m, c, root, null);
    try t.expect(c.get(4, 2).style.attrs.underline);
    scroll.first = 1;
    try v.tryDraw(&m, c, root, null);
    try t.expect(v.hit(4, 2) == .menu and v.hit(4, 1) == .other);
    try t.expect(!c.get(4, 1).style.attrs.underline and !c.get(4, 2).style.attrs.underline);
}

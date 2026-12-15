//! Bindings, navigation and activation of controls in a typed view.
const std = @import("std");
const view = @import("view.zig");
const fixture = @import("view_test_helpers.zig");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const design = @import("design.zig");
const inspection = @import("inspection.zig");
const unicode = @import("unicode.zig");
const input = @import("input.zig");
const Picker = @import("picker.zig").Picker;
const MultiPicker = @import("multi_picker.zig");
const Slider = @import("slider.zig");
const Field = @import("field.zig");
const System = design.System;
const Scroll = view.Scroll;
const Theme = widgets.Theme;
const Text = []const u8;
const TestId = fixture.TestId;
const TestUI = fixture.TestUI;
const TestModel = fixture.TestModel;
const keyEvent = fixture.keyEvent;
const mouseEvent = fixture.mouseEvent;
const pasteInto = fixture.pasteInto;

test "view binds model state, routes Tab, keyboard activation and atomic paste" {
    var grid = try core.Grid.init(std.testing.allocator, 41, 12);
    defer grid.deinit();
    const labels = &.{ "One", "Two", "Three" };
    var storage: Picker.Storage(3, 20) = undefined;
    var bytes: [40]u8 = undefined;
    var m = TestModel{ .query = Field.init(&bytes), .other = try storage.init(labels) };
    var v = TestUI{};
    v.draw(&m, grid.canvas(), TestUI.column(.{}, &.{
        TestUI.field(.query, "Search"),
        TestUI.checkbox(.done, "Complete"),
        TestUI.tabs(.group, labels),
        TestUI.list(.menu, labels),
        TestUI.picker(.other),
        TestUI.button(.save, "Save"),
    }));
    try std.testing.expect(v.last_error == null);
    try std.testing.expect(v.focused() == .query);
    try std.testing.expect(pasteInto(&v, &m, "水").changed == .query);
    try std.testing.expect(pasteInto(&v, &m, "012345678901234567890").rejected == .query);
    try std.testing.expectEqualStrings("水", m.query.value());
    try std.testing.expect(v.handle(&m, mouseEvent(1, 0, .left)).action == .redraw);
    try std.testing.expect(m.query.editor.cursor == 0);
    try std.testing.expect(v.handle(&m, keyEvent(.right)).action == .redraw and m.query.editor.cursor == 3);
    try std.testing.expect(v.handle(&m, keyEvent(.left)).action == .redraw);
    try std.testing.expect(v.handle(&m, keyEvent(.delete)).changed == .query);
    try std.testing.expectEqualStrings("", m.query.value());
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == .query);
    try std.testing.expect(v.handle(&m, keyEvent(.tab)).action == .redraw);
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).changed == .done and m.done);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.handle(&m, keyEvent(.right)).changed == .group and m.group.index == 1);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.handle(&m, keyEvent(.down)).changed == .menu and m.menu.index == 1);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(pasteInto(&v, &m, "wo").changed == .other);
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == .other and m.other.selected() == 1);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == .save);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.focused() == .query);
}

test "shortcuts require a control and remain active inside a form row" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 40, 6);
    defer grid.deinit();
    const c = grid.canvas();
    var v = V{};
    var bytes: [20]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    const name = V.field(.query, "Name");
    const misplaced = V.formRow(.{ .label = "Name" }, &name).shortcut('n');
    const alt_n = input.Event{ .key = .{ .code = .char, .cp = 'n', .mods = .{ .alt = true } } };
    const good = V.formRow(.{ .label = "Name" }, &name.shortcut('n'));
    try v.tryDraw(&m, c, V.column(.{}, &.{ V.button(.cancel, "Back"), good }), null);
    try t.expect(v.focused() == .cancel and v.handle(&m, alt_n).target == .query);
    try t.expect(v.focused() == .query);
    try t.expectError(error.InvalidControl, v.tryDraw(&m, c, V.column(.{}, &.{
        V.button(.save, "Remove").shortcut('n'), misplaced,
    }), null));
    try t.expect(v.handle(&m, alt_n).activated == null);
    try t.expectError(error.InvalidControl, v.tryDraw(&m, c, V.text("Name").shortcut('n'), null));
}

test "view routes clicks to painted tabs and list rows with nested offsets" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 38, 10);
    defer grid.deinit();
    var v = V{};
    var m = struct { group: widgets.Selection = .{}, menu: widgets.Selection = .{} }{};
    const labels = &.{ "red", "green", "blue", "white", "black" };
    const root = V.panel("Choice", &.{ V.tabs(.group, labels), V.list(.menu, labels) });
    const c = grid.canvas().view(.{ .x = 2, .y = 2, .w = 27, .h = 5 });
    v.draw(&m, c, root);
    try expect(v.handle(&m, mouseEvent(10, 3, .left)).changed == .group and m.group.index == 0);
    try expect(v.handle(&m, mouseEvent(11, 3, .left)).changed == .group and m.group.index == 1);
    _ = v.handle(&m, keyEvent(.end));
    v.draw(&m, c, root);
    try expect(v.handle(&m, mouseEvent(3, 3, .left)).changed == .group and m.group.index == 2);
    try expect(v.handle(&m, mouseEvent(4, 5, .left)).changed == .menu and m.menu.index == 1);
    try expect(v.handle(&m, mouseEvent(4, 4, .wheel_down)).changed == .menu and m.menu.index == 4);
    v.draw(&m, c, root);
    try expect(v.handle(&m, mouseEvent(3, 4, .left)).changed == .menu and m.menu.index == 3);
    try expect(v.handle(&m, mouseEvent(27, 4, .left)).changed == .menu and m.menu.index == 1);
    try expect(v.handle(&m, mouseEvent(28, 4, .left)).target == null);
}

test "wide or translated tabs remain distinct when the strip gains a slot" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 84, 6);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = TestUI{};
    for (&[_][3]Text{
        .{ "請求書作成", "請求書履歴", "設定" },
        .{ "Account US", "Account UK", "More" },
    }) |*labels| {
        const root = TestUI.tabs(.menu, labels);
        for (23..81) |w| {
            const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = w, .h = 1 });
            m.menu = .{};
            const count: usize = if (w < 33) 2 else 3;
            v.draw(&m, c, root);
            for (0..count) |i| {
                const start = i * w / count;
                const end = (i + 1) * w / count;
                const label = labels[i];
                var x = start + (end - start - unicode.width(label)) / 2;
                var rest = label;
                while (unicode.next(rest)) |glyph| {
                    try t.expectEqual(glyph.cp, c.get(x, 0).cp);
                    x += glyph.width;
                    rest = rest[glyph.len..];
                }
                try t.expect(x < end and c.get(x, 0).cp == ' ');
                for (start..end) |col| {
                    _ = v.handle(&m, mouseEvent(2 + col, 1, .left));
                    try t.expectEqual(i, m.menu.index);
                }
            }
            _ = v.handle(&m, keyEvent(.home));
            for (0..labels.len) |i| {
                v.draw(&m, c, root);
                try t.expectEqual(i, m.menu.index);
                try t.expect(i >= m.menu.first and i < m.menu.first + count);
                try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
                _ = v.handle(&m, keyEvent(.right));
            }
        }
    }
}

test "disabled selection is visible when focus moves and the marker does not fit" {
    const t = std.testing;
    const V = TestUI;
    const labels = &.{ "個人", "法人", "全社" };
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    var model = struct {
        group: widgets.Selection = .{ .index = 1 },
        menu: widgets.Selection = .{ .index = 1 },
    }{};
    var sys = System{};
    var ui = V{ .system = &sys };
    const node = V.column(.{}, &.{
        V.tabs(.group, labels).disabled(true),
        V.row(.{}, &.{V.list(.menu, labels).width(.{ .fixed = 5 }).disabled(true)}).fixed(3),
        V.button(.save, "Save"),
    });
    for (std.enums.values(design.Preset)) |preset| {
        sys.theme = design.preset(preset);
        const c = grid.canvas();
        ui.draw(&model, c, node);
        try t.expect(ui.focused() == .save);
        for ([_]core.Style{ c.get(12, 0).style, c.get(0, 2).style }) |s|
            try t.expect(s.attrs.underline and !s.attrs.reverse);
        try t.expect(!c.get(2, 0).style.attrs.underline and !c.get(0, 1).style.attrs.underline);
        _ = ui.handle(&model, mouseEvent(1, 0, .left));
        _ = ui.handle(&model, mouseEvent(1, 1, .wheel_down));
        try t.expect(ui.focused() == .save and model.group.index == 1 and model.menu.index == 1);
    }
}

test "tabs require a readable selection across resize, clicks and batched navigation" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 17, 1);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = TestUI{};
    const root = TestUI.tabs(.menu, &.{ "削除", "Save", "\u{200b}", "　" }).shortcut('m');
    const c = grid.canvas();
    const enter = keyEvent(.enter);
    const one = c.view(.{ .w = 1, .h = 1 });
    v.draw(&m, one, root);
    try t.expect(v.handle(&m, enter).rejected == .menu and v.focused() == .menu);
    v.draw(&m, c.view(.{ .w = 2, .h = 1 }), root);
    try t.expect(c.get(0, 0).cp == '削' and v.handle(&m, enter).activated == .menu);
    _ = v.handle(&m, keyEvent(.right));
    v.draw(&m, one, root);
    try t.expect(c.get(0, 0).cp == 'S' and v.handle(&m, enter).activated == .menu);
    _ = v.handle(&m, keyEvent(.right));
    try t.expect(v.handle(&m, enter).rejected == .menu);
    v.draw(&m, c, root);
    _ = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'm', .mods = .{ .alt = true } } });
    try t.expect(v.handle(&m, enter).rejected == .menu);
    _ = v.handle(&m, mouseEvent(16, 0, .left));
    try t.expect(m.menu.index == 2 and v.handle(&m, enter).rejected == .menu);
    _ = v.handle(&m, keyEvent(.end));
    v.draw(&m, c, root);
    try t.expect(v.handle(&m, enter).rejected == .menu);

    // A 17-cell strip has eight cells on the left and nine on the right.
    m.menu = .{};
    const pair = TestUI.tabs(.menu, &.{ "       海", "       海" });
    v.draw(&m, c, pair);
    try t.expect(v.handle(&m, enter).rejected == .menu);
    _ = v.handle(&m, mouseEvent(8, 0, .left));
    v.draw(&m, c, pair);
    try t.expect(c.get(15, 0).cp == '海' and v.handle(&m, enter).activated == .menu);
}

test "narrow lists preserve wide labels and block Enter on unreadable rows" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 6, 3);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = TestUI{};
    const root = TestUI.list(.menu, &.{ "東京", "大阪", "A" });
    const c = grid.canvas();
    v.draw(&m, c.view(.{ .w = 5, .h = 2 }), root); // Four cells plus scrollbar.
    try t.expect(c.get(0, 0).cp == '東' and c.get(2, 0).cp == '京');
    _ = v.handle(&m, keyEvent(.down));
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
    v.draw(&m, c.view(.{ .w = 2, .h = 3 }), root);
    try t.expect(c.get(0, 1).cp == '大');
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
    const narrow = c.view(.{ .w = 1, .h = 3 });
    v.draw(&m, narrow, root);
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .menu);
    try t.expect(v.focused() == .menu);
    _ = v.handle(&m, keyEvent(.down));
    v.draw(&m, narrow, root);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
    _ = v.handle(&m, keyEvent(.up));
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .menu);
    v.draw(&m, c, root);
    try t.expect(c.get(0, 1).cp == '›' and c.get(1, 1).cp == '大');
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);

    // A jump beyond the checked pages needs one more draw.
    const one = c.view(.{ .w = 6, .h = 1 });
    _ = v.handle(&m, keyEvent(.home));
    v.draw(&m, one, root);
    _ = v.handle(&m, keyEvent(.end));
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .menu);
    v.draw(&m, one, root);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
}

test "view invalidation blocks stale list submissions until the next draw" {
    const V = TestUI;
    var grid = try core.Grid.init(std.testing.allocator, 30, 5);
    defer grid.deinit();
    var v = V{};
    var m = struct { menu: widgets.Selection = .{} }{};
    const c = grid.canvas();
    v.draw(&m, c, V.column(.{}, &.{ V.button(.save, "Save").shortcut('s'), V.list(.menu, &.{ "A", "B" }) }));
    try std.testing.expect(v.focus(.menu));
    _ = v.handle(&m, keyEvent(.end));
    try std.testing.expect(m.menu.index == 1);
    try std.testing.expect(v.invalidate() == .redraw);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try std.testing.expect(v.handle(&m, mouseEvent(0, 0, .left)).activated == null);
    try std.testing.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 's', .mods = .{ .alt = true } } }).activated == null);
    v.draw(&m, c, V.column(.{}, &.{ V.button(.save, "Save"), V.list(.menu, &.{"A"}) }));
    try std.testing.expect(v.focused() == .menu and m.menu.index == 0);
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
}

test "mono Tab moves reverse video while unfocused selections stay underlined" {
    const V = TestUI;
    const expect = std.testing.expect;
    var renderer = try @import("renderer.zig").Renderer.init(std.testing.allocator, 16, 8);
    defer renderer.deinit();
    renderer.setMode(.mono);
    const c = renderer.canvas();
    const labels = &.{ "海", "Bay" };
    var storage: Picker.Storage(2, 12) = undefined;
    var bytes: [24]u8 = undefined;
    var m = TestModel{ .query = Field.init(&bytes), .other = try storage.init(labels) };
    const root = V.column(.{}, &.{
        V.button(.save, "Save"),
        V.checkbox(.done, "Done"),
        V.tabs(.group, labels),
        V.list(.menu, labels).fixed(2),
        V.picker(.other).fixed(3),
    });
    var v = V{};
    var buffer: [1024]u8 = undefined;
    for ([_]usize{ 0, 1, 2, 3, 5 }) |focus_row| {
        v.draw(&m, c, root);
        for (0..8) |y| {
            const attrs = c.get(0, y).style.attrs;
            const focused = y == focus_row or (y == 6 and focus_row == 5);
            try expect(attrs.reverse == focused);
            try expect(attrs.underline == (!focused and (y == 2 or y == 3 or y == 6)));
        }
        var out = std.io.fixedBufferStream(&buffer);
        _ = try renderer.present(out.writer());
        const ansi = out.getWritten();
        try expect(std.mem.indexOf(u8, ansi, ";7m") != null);
        if (focus_row == 0) try expect(std.mem.indexOf(u8, ansi, ";4m") != null);
        try expect(std.mem.indexOf(u8, ansi, "38;") == null and std.mem.indexOf(u8, ansi, "48;") == null);
        _ = v.handle(&m, keyEvent(.tab));
    }
    const empty = V.column(.{}, &.{ V.tabs(.group, &.{}), V.list(.menu, &.{}) });
    v.draw(&m, c, empty);
    try expect(c.get(0, 0).style.attrs.reverse);
    _ = v.handle(&m, keyEvent(.tab));
    v.draw(&m, c, empty);
    try expect(!c.get(0, 0).style.attrs.reverse and c.get(0, 1).style.attrs.reverse);
}

test "scrollbar jumps one page and captures a nested drag without activating a row" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 16);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{ .index = 1 } }{};
    var v = V{};
    const labels = [_]Text{"file"} ** 18;
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 12, .h = 9 });
    const root = V.panel("Files", &.{ V.list(.menu, &labels), V.button(.save, "Save") });
    v.draw(&m, c, root);
    try expect(v.focus(.save));
    // Six visible rows. The thumb occupies rows 2 and 3.
    const jump = v.handle(&m, mouseEvent(12, 7, .left));
    try expect(jump.changed == .menu and jump.activated == null and m.menu.index == 7 and v.focused() == .menu);
    _ = v.handle(&m, keyEvent(.home));
    _ = v.handle(&m, keyEvent(.down));
    v.draw(&m, c, root);
    const press = v.handle(&m, mouseEvent(12, 3, .left));
    try expect(press.changed == null and press.activated == null and v.captured_id != null);
    var drag = mouseEvent(0, 5, .left);
    drag.mouse.kind = .move;
    try expect(v.handle(&m, drag).changed == .menu and m.menu.first == 6 and m.menu.index == 7);
    v.draw(&m, c, root);
    try expect(grid.canvas().get(12, 4).cp == '┃');
    drag.mouse.kind = .release;
    drag.mouse.y = 8;
    const end = v.handle(&m, drag);
    try expect(end.changed == .menu and end.activated == null and v.captured_id == null);
    try expect(m.menu.first == 12 and m.menu.index == 13);
    try expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
}

test "picker dispatch and inspector agree on the last cell of a single result row" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 16, 6);
    defer grid.deinit();
    var storage = MultiPicker.Storage(3, 8){};
    var m = struct { other: MultiPicker }{ .other = try storage.init(&.{ "abcd", "efgh", "ijkl" }) };
    var recorder = inspection.Recorder(1){};
    var v = TestUI{ .inspector = recorder.sink() };
    const root = TestUI.picker(.other);
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 10, .h = 4 });
    const press = mouseEvent(11, 2, .left);
    v.draw(&m, c, root);
    try t.expect(recorder.output.records()[0].picker.?.results.w == 9);
    _ = v.handle(&m, press);
    try t.expect(v.captured() == .other and m.other.total == 0);
    v.draw(&m, c.view(.{ .w = 10, .h = 3 }), root);
    try t.expect(v.captured() == null);
    try t.expectEqual(core.Rect{ .x = 2, .y = 2, .w = 10, .h = 1 }, recorder.output.records()[0].picker.?.results);
    try t.expect(c.get(9, 1).cp == 'd');
    try t.expect(v.handle(&m, press).changed == .other and m.other.isChecked(0));
    try t.expect(v.handle(&m, mouseEvent(11, 2, .wheel_down)).changed == .other);
    try t.expect(m.other.picker.selected() == 2 and m.other.total == 1);
}

test "picker thumb uses result rows only and loses capture on blur" {
    const V = TestUI;
    const expect = std.testing.expect;
    const labels = [_]Text{"result"} ** 16;
    var storage: Picker.Storage(labels.len, 8) = undefined;
    var m = struct { other: Picker }{ .other = try storage.init(&labels) };
    var grid = try core.Grid.init(std.testing.allocator, 20, 6);
    defer grid.deinit();
    var v = V{};
    const c = grid.canvas();
    const root = V.picker(.other);
    v.draw(&m, c, root);
    _ = v.handle(&m, mouseEvent(19, 1, .left));
    var drag = mouseEvent(0, 5, .left);
    drag.mouse.kind = .move;
    const result = v.handle(&m, drag);
    try expect(result.changed == .other and result.activated == null and m.other.selected() == 11);
    v.draw(&m, c, root);
    _ = v.handle(&m, .{ .focus = false });
    drag.mouse.y = 0;
    try expect(v.handle(&m, drag).changed == null and m.other.selected() == 11);
    try expect(v.handle(&m, mouseEvent(19, 1, .wheel_up)).changed == null and m.other.selected() == 11);
    _ = v.handle(&m, .{ .focus = true });
    try expect(v.handle(&m, keyEvent(.enter)).activated == .other and m.other.selected() == 11);
    try expect(v.handle(&m, mouseEvent(19, 1, .wheel_up)).changed == .other and m.other.selected() == 8);
    _ = v.handle(&m, mouseEvent(19, 5, .left));
    try expect(v.captured_id != null);
    try expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'r' } }).changed == .other);
    try expect(v.captured_id == null);
    try expect(v.handle(&m, mouseEvent(19, 5, .left)).changed == null and m.other.selected() == 0);
}

test "a hidden multi picker keeps its checks but cannot confirm them before being revealed" {
    const t = std.testing;
    const V = TestUI;
    var storage: MultiPicker.Storage(2, 16) = .{};
    var model = struct { other: MultiPicker }{ .other = try storage.init(&.{ "first", "second" }) };
    var grid = try core.Grid.init(t.allocator, 32, 7);
    defer grid.deinit();
    var v = V{};
    var window = Scroll{};
    const root = V.scrollColumn(&window, .{}, &.{
        V.button(.save, "Save").fixed(1),
        V.picker(.other).fixed(5),
    });
    try t.expect(model.other.setChecked(1, true));
    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(model.other.confirmation() == .checked);
    const narrow = grid.canvas().view(.{ .w = 32, .h = 1 });
    try v.tryDraw(&model, narrow, root, null);
    try t.expect(model.other.confirmation() == .too_small);
    _ = v.handle(&model, keyEvent(.tab));
    try t.expect(v.handle(&model, keyEvent(.enter)).activated == null);
    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(model.other.confirmation() == .checked and model.other.isChecked(1));
    try t.expect(v.handle(&model, keyEvent(.enter)).activated == .other);
}

test "offscreen lists and tabs fit new data before batched focus and Enter" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 12, 2);
    defer grid.deinit();
    const labels = [_]Text{ "one", "two", "three", "four" };
    const narrow = grid.canvas().view(.{ .w = 12, .h = 1 });
    const back = input.Event{ .key = .{ .code = .tab, .mods = .{ .shift = true } } };
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 'm', .mods = .{ .alt = true } } };
    for ([_]bool{ false, true }) |tabs| {
        for ([_]input.Event{ keyEvent(.tab), back, shortcut }, [_]usize{ 1, 2, 0 }) |focus_event, count| {
            var m = struct { menu: widgets.Selection = .{} }{};
            var v = V{};
            var window = Scroll{};
            var children = [_]V.Node{
                V.button(.save, "Save"),
                if (tabs) V.tabs(.menu, &labels) else V.list(.menu, &labels),
            };
            const root = V.scrollColumn(&window, .{}, &children);
            try v.tryDraw(&m, grid.canvas(), root, null);
            _ = v.handle(&m, keyEvent(.tab));
            _ = v.handle(&m, keyEvent(.end));
            try v.tryDraw(&m, grid.canvas(), root, null);
            try t.expect(m.menu.index == 3 and m.menu.first == 3);
            _ = v.handle(&m, keyEvent(.tab));

            _ = v.invalidate();
            const items = labels[0..count];
            children[1] = (if (tabs) V.tabs(.menu, items) else V.list(.menu, items)).shortcut('m');
            try v.tryDraw(&m, narrow, root, null);
            try t.expect(v.focused() == .save and v.bounds(.menu) == null);
            try t.expect(m.menu.index == count -| 1 and m.menu.first == m.menu.index);
            _ = v.handle(&m, focus_event);
            const activation = v.handle(&m, keyEvent(.enter));
            try t.expect(v.focused() == .menu);
            try t.expect(activation.activated == if (count == 0) null else TestId.menu);
            const before = m.menu;
            try v.tryDraw(&m, narrow, root, null);
            try t.expect(v.bounds(.menu) != null);
            try t.expectEqual(before, m.menu);
        }
    }
}

test "stacking or shrinking the dataset cancels an active thumb drag but keeps focus" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 60, 12);
    defer grid.deinit();
    const labels = [_]Text{"row"} ** 40;
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = V{};
    var nodes = [_]V.Node{
        V.button(.save, "Save").width(.{ .fixed = 10 }),
        V.list(.menu, &labels),
    };
    const root = V.row(.{ .stack_below = 48 }, &nodes);
    const wide = grid.canvas();
    const narrow = wide.view(.{ .w = 28, .h = 12 });
    v.draw(&m, wide, root);
    _ = v.handle(&m, mouseEvent(59, 0, .left));
    try expect(v.captured_id != null and v.focused() == .menu);
    v.draw(&m, narrow, root);
    try expect(v.captured_id == null and v.focused() == .menu);
    var drag = mouseEvent(27, 11, .left);
    drag.mouse.kind = .move;
    try expect(v.handle(&m, drag).changed == null and m.menu.index == 0);
    _ = v.handle(&m, mouseEvent(27, 1, .left));
    try expect(v.captured_id != null);
    nodes[1] = V.list(.menu, labels[0..20]);
    v.draw(&m, narrow, root);
    try expect(v.captured_id == null and v.focused() == .menu);
    drag.mouse.kind = .release;
    try expect(v.handle(&m, drag).changed == null and m.menu.index == 0);
}

test "typed picker scopes style query, rows, checks and status independently" {
    const t = std.testing;
    const sys = System{ .styles = .{
        .body = .{ .fg = 0xf4f5f6 },
        .row = .{ .bg = 0x142434 },
        .field = .{ .fg = 0xe5e7ea, .bg = 0x302440 },
        .marker = .{ .fg = 0xaaeeff },
        .accent = .{ .fg = 0xffaacc },
        .footer = .{ .fg = 0xf8efcc, .bg = 0x392416 },
    } };
    var g = try core.Grid.init(t.allocator, 36, 7);
    defer g.deinit();
    const c = g.canvas();
    const V = TestUI;
    var v = V{ .system = &sys };
    var a = MultiPicker.Storage(2, 8){};
    var b = Picker.Storage(2, 8){};
    var m = struct { other: MultiPicker, query: Picker }{
        .other = try a.init(&.{ "Blue", "Red" }),
        .query = try b.init(&.{ "Sea", "Sky" }),
    };
    try t.expect(m.other.setChecked(0, true));
    const picker_node = V.picker(.other).fixed(4);
    const single = V.picker(.query).fixed(3);
    const tree = V.column(.{}, &.{ picker_node, single.withSystem(&sys).themed(.dusk) });
    v.draw(&m, c, tree);
    try t.expect(v.focused() == .other);
    try t.expect(c.get(0, 0).style.bg == 0x302440 and c.get(0, 0).style.attrs.reverse);
    try t.expect(c.get(2, 0).style.fg == 0xe5e7ea);
    try t.expect(c.get(0, 1).style.attrs.reverse and c.get(0, 1).style.fg == 0xaaeeff);
    try t.expect(c.get(3, 1).cp == 'x' and c.get(3, 1).style.fg == 0xffaacc);
    try t.expect(c.get(6, 1).cp == 'B' and c.get(6, 1).style.attrs.underline);
    try t.expect(c.get(6, 2).style.fg == 0xf4f5f6);
    for ([_]usize{ 0, 3, 6, 18 }) |x| for (1..3) |y|
        try t.expect(c.get(x, y).style.bg == 0x142434);
    try t.expect(c.get(0, 3).cp == '1' and c.get(0, 3).style.fg == 0xf8efcc);
    try t.expect(c.get(11, 3).style.bg == 0x392416);
    try t.expect(c.get(0, 4).style.bg == Theme.dusk.selected);
    try t.expect(c.get(2, 5).style.eql(Theme.dusk.selectionStyle(false)));
    _ = v.handle(&m, keyEvent(.tab));
    v.draw(&m, c, V.column(.{}, &.{ picker_node, single.themed(.dusk).withSystem(&sys) }));
    try t.expect(v.focused() == .query);
    try t.expect(!c.get(0, 1).style.attrs.reverse and c.get(6, 1).style.attrs.underline);
    try t.expect(c.get(3, 1).cp == 'x');
    try t.expect(c.get(0, 4).style.bg == 0x302440 and c.get(0, 4).style.attrs.reverse);
    try t.expect(c.get(0, 5).style.fg == 0xaaeeff and c.get(0, 5).style.attrs.reverse);
    try t.expect(c.get(2, 5).style.fg == 0xf4f5f6 and c.get(2, 5).style.bg == 0x142434);
}

test "typed picker retains a visible keyboard owner through rejection and tiny resizes" {
    const t = std.testing;
    const sys = System{};
    var g = try core.Grid.init(t.allocator, 36, 5);
    defer g.deinit();
    const c = g.canvas();
    const V = TestUI;
    inline for (.{ Picker, MultiPicker }) |T| {
        var storage = T.Storage(2, 8){};
        var m = struct { other: T }{ .other = try storage.init(&.{ "sea", "sky" }) };
        const p = if (T == Picker) &m.other else &m.other.picker;
        for ([_]?*const System{ null, &sys }) |system| {
            var v = V{ .system = system };
            const tree = V.column(.{}, &.{ V.picker(.other), V.button(.save, "Save").fixed(1) });
            v.draw(&m, c, tree);
            try t.expect(v.focused() == .other);
            try t.expect(pasteInto(&v, &m, "z").changed == .other);
            try t.expect(pasteInto(&v, &m, "\x00").rejected == .other);
            try t.expect(p.count == 0);
            for ([_]usize{ 36, 4, 1, 36 }) |w| {
                const pane = c.view(.{ .w = w, .h = if (w == 36) 5 else 2 });
                v.draw(&m, pane, tree);
                const ch: u21 = if (w == 36) '!' else if (w == 4) 'G' else '↔';
                try t.expect(c.get(0, 0).cp == ch and c.get(0, 0).style.attrs.reverse);
                try t.expect(g.text_cursor == null and p.confirmable() == null);
                try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
                _ = v.handle(&m, keyEvent(.tab));
                v.draw(&m, pane, tree);
                try t.expect(v.focused() == .save and !c.get(0, 0).style.attrs.reverse);
                _ = v.handle(&m, keyEvent(.tab));
                try t.expect(v.focused() == .other);
                try t.expectEqualStrings("z", p.query());
            }
            try t.expect(v.handle(&m, keyEvent(.backspace)).changed == .other);
            v.draw(&m, c, tree);
            try t.expect(!p.rejected and p.confirmable() == 0 and g.text_cursor != null);
        }
    }
}

test "multi picker keeps Tab for focus, owns F2, and scrolls only the result rows" {
    const t = std.testing;
    const labels = [_]Text{"result"} ** 16;
    var storage = MultiPicker.Storage(labels.len, 16){};
    var m = struct { other: MultiPicker }{ .other = try storage.init(&labels) };
    m.other.tab_hint = true;
    var g = try core.Grid.init(t.allocator, 46, 7);
    defer g.deinit();
    const c = g.canvas();
    const V = TestUI;
    const root = V.column(.{}, &.{ V.picker(.other).fixed(6), V.button(.save, "Save") });
    var v = V{};
    v.draw(&m, c, root);
    try t.expect(v.focused() == .other);
    try t.expect(m.other.tab_hint);
    try t.expectEqual(@as(u21, 'F'), c.get(11, 5).cp);
    try t.expect(v.handle(&m, keyEvent(.f2)).changed == .other);
    try t.expectEqual(1, m.other.total);
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.focused() == .save and m.other.isChecked(0));
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.focused() == .other and m.other.total == 1);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .other);
    v.draw(&m, c, root);
    _ = v.handle(&m, mouseEvent(45, 5, .left));
    try t.expect(v.captured_id == null and m.other.picker.selected() == 0);
    _ = v.handle(&m, mouseEvent(45, 1, .left));
    var drag = mouseEvent(2, 5, .left);
    drag.mouse.kind = .move;
    try t.expect(v.handle(&m, drag).changed == .other);
    try t.expect(m.other.picker.selected() == 12 and m.other.isChecked(0));
    v.draw(&m, c, root);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'r' });
    _ = v.handle(&m, keyEvent(.tab));
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.handle(&m, .paste_end).rejected == .other);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try t.expectEqualStrings("", m.other.picker.query());
    try t.expectEqual(1, m.other.total);
}

test "compact picker accepts a click on its preview without capturing a text drag" {
    const t = std.testing;
    const labels = [_]Text{ "海", "空" };
    var storage = MultiPicker.Storage(labels.len, 16){};
    var m = struct { other: MultiPicker }{ .other = try storage.init(&labels) };
    var g = try core.Grid.init(t.allocator, 48, 1);
    defer g.deinit();
    var v = TestUI{};
    v.draw(&m, g.canvas(), TestUI.picker(.other));
    _ = v.handle(&m, mouseEvent(20, 0, .left));
    try t.expect(m.other.isChecked(0) and v.captured_id == null);
    _ = v.handle(&m, mouseEvent(45, 0, .left));
    try t.expect(m.other.isChecked(0) and v.captured_id == null);
    _ = v.handle(&m, mouseEvent(2, 0, .left));
    try t.expect(v.captured_id != null);
}

test "slider drags route outside the rail and Esc reverts without dismissing a modal" {
    const t = std.testing;
    const V = TestUI;
    var m = struct { other: Slider }{ .other = try Slider.init(100, 26, 10) };
    var grid = try core.Grid.init(t.allocator, 40, 10);
    defer grid.deinit();
    var v = V{};
    const root = V.button(.save, "Apply");
    const dialog = V.Dialog{ .title = "Volume", .body = V.slider(.other, .horizontal), .width = 23, .height = 3 };
    try v.tryDraw(&m, grid.canvas(), root, dialog);
    const r = v.bounds(.other).?;
    const press = v.handle(&m, mouseEvent(r.x + r.w - 1, r.y, .left));
    try t.expect(press.adjustment == .preview and press.changed == null and m.other.value == 100);
    try v.tryDraw(&m, grid.canvas(), root, dialog);
    try t.expect(v.captured_id != null and m.other.dragging());
    var move = mouseEvent(1, 9, .left);
    move.mouse.kind = .move;
    try t.expect(v.handle(&m, move).adjustment == .preview);
    try t.expectEqual(0, m.other.value);
    const esc = v.handle(&m, keyEvent(.escape));
    try t.expect(esc.adjustment == .cancelled and !esc.cancelled and esc.changed == null);
    try t.expect(!m.other.dragging() and m.other.value == 26 and v.captured_id == null);
    try t.expect(v.handle(&m, keyEvent(.escape)).cancelled);
    _ = v.handle(&m, mouseEvent(r.x, r.y, .left));
    var release = mouseEvent(39, 9, .none);
    release.mouse.kind = .release;
    const commit = v.handle(&m, release);
    try t.expect(commit.adjustment == .changed and commit.changed == .other);
    try t.expectEqual(100, m.other.value);
    try t.expect(v.captured_id == null and !m.other.dragging());
    try t.expect(v.handle(&m, keyEvent(.left)).changed == .other);
    try t.expectEqual(99, m.other.value);
}

test "slider capture is reconciled before a changed tree paints, even when the slider disappears" {
    const t = std.testing;
    const V = TestUI;
    var m = struct { other: Slider }{ .other = try Slider.init(100, 12, 10) };
    var grid = try core.Grid.init(t.allocator, 41, 10);
    defer grid.deinit();
    const c = grid.canvas();
    const root = V.column(.{}, &.{ V.slider(.other, .horizontal), V.button(.save, "Save") });
    for (0..8) |interruption| {
        var v = V{};
        try v.tryDraw(&m, c, root, null);
        try t.expectEqual(1, v.bounds(.other).?.h);
        try t.expect(v.handle(&m, mouseEvent(20, 0, .left)).adjustment == .preview);
        try t.expect(m.other.value == 50 and m.other.dragging());
        switch (interruption) {
            0 => _ = v.handle(&m, .{ .focus = false }),
            1 => _ = v.handle(&m, keyEvent(.tab)),
            2 => v.draw(&m, c, V.button(.save, "Save")),
            3 => v.draw(&m, c.view(.{ .w = 19, .h = 10 }), root),
            4 => v.draw(&m, c, V.slider(.other, .vertical)),
            5 => try v.tryDraw(&m, c, root, .{ .title = "Confirm", .body = V.button(.cancel, "Cancel") }),
            6 => {
                _ = v.invalidate();
                v.draw(&m, c, root);
            },
            7 => _ = v.handle(&m, mouseEvent(1, 1, .left)),
            else => unreachable,
        }
        try t.expect(m.other.value == 12 and !m.other.dragging() and v.sliding == null);
        var release = mouseEvent(40, 0, .none);
        release.mouse.kind = .release;
        try t.expect(v.handle(&m, release).adjustment == null);
        try t.expectEqual(12, m.other.value);
    }
}

test "review takes the first Escape and reports zero output to the inspector" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 32, 6);
    defer grid.deinit();
    var storage = MultiPicker.Storage(3, 8){};
    var m = struct { other: MultiPicker }{ .other = try storage.init(&.{ "abcd", "efgh", "ijkl" }) };
    m.other.setReviewEnabled(true);
    try t.expect(m.other.setChecked(1, true));
    var recorder = inspection.Recorder(1){};
    var v = TestUI{ .inspector = recorder.sink() };
    const root = TestUI.picker(.other);
    const c = grid.canvas();
    v.draw(&m, c, root);
    try t.expect(v.handle(&m, keyEvent(.f3)).changed == .other);
    try t.expect(m.other.reviewing());
    v.draw(&m, c, root);
    try t.expect(v.handle(&m, keyEvent(.f2)).changed == .other);
    v.draw(&m, c, root);
    const record = recorder.output.records()[0];
    try t.expect(record.picker.?.reviewing and record.picker.?.checked == 0);
    try t.expect(record.input_issue == .no_matches);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    const back = v.handle(&m, keyEvent(.escape));
    try t.expect(back.changed == .other and !back.cancelled and !m.other.reviewing());
    v.draw(&m, c, root);
    try t.expect(!recorder.output.records()[0].picker.?.reviewing);
    try t.expect(v.handle(&m, keyEvent(.escape)).cancelled);
}

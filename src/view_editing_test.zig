//! Editing, selection and paste ownership across focus and viewport changes.
const std = @import("std");
const view = @import("view.zig");
const fixture = @import("view_test_helpers.zig");
const core = @import("core.zig");
const design = @import("design.zig");
const input = @import("input.zig");
const TextArea = @import("textarea.zig");
const Picker = @import("picker.zig").Picker;
const Field = @import("field.zig");
const System = design.System;
const UI = view.UI;
const TestId = fixture.TestId;
const TestUI = fixture.TestUI;
const TestModel = fixture.TestModel;
const keyEvent = fixture.keyEvent;
const mouseEvent = fixture.mouseEvent;
const pasteInto = fixture.pasteInto;

test "view rejects a paste that loses its owner across frames and maps unsorted sparse tags" {
    const V = UI(enum(u8) { name = 1, open = 7, save = 3 });
    var grid = try core.Grid.init(std.testing.allocator, 30, 6);
    defer grid.deinit();
    var bytes: [20]u8 = undefined;
    var m = struct { name: Field }{ .name = Field.init(&bytes) };
    var v = V{};
    const c = grid.canvas();
    const form = V.column(.{}, &.{ V.field(.name, "Name"), V.button(.open, "Open"), V.button(.save, "Save") });
    v.draw(&m, c, form);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'A' });
    v.draw(&m, c, V.text("Enlarge"));
    _ = v.handle(&m, .{ .paste_byte = 'B' });
    v.draw(&m, c, form);
    _ = v.handle(&m, .{ .paste_byte = 'C' });
    try std.testing.expect(v.handle(&m, .paste_end).rejected == .name);
    try std.testing.expect(m.name.value().len == 0 and !m.name.paste.active);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'X' });
    v.draw(&m, c, form);
    try std.testing.expect(v.handle(&m, .paste_end).changed == .name);
    try std.testing.expectEqualStrings("X", m.name.value());
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.focused() == .open);
}

test "text area edits without submission, traverses focus and rejects displaced paste" {
    const V = UI(enum { body, save });
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 20, 5);
    defer grid.deinit();
    var m = struct { body: TextArea }{ .body = try TextArea.init(std.testing.allocator, "a", 5) };
    defer m.body.deinit();
    var v = V{};
    const root = V.column(.{}, &.{ V.textArea(.body).shortcut('b'), V.button(.save, "Save") });
    v.draw(&m, grid.canvas(), root);
    try expect(v.focused() == .body);
    const newline = v.handle(&m, keyEvent(.enter));
    try expect(newline.changed == .body and newline.activated == null);
    try std.testing.expectEqualStrings("a\n", m.body.text());
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'x' });
    _ = v.handle(&m, keyEvent(.tab));
    try expect(v.focused() == .save);
    _ = v.handle(&m, .{ .key = .{ .code = .tab, .mods = .{ .shift = true } } });
    try expect(v.focused() == .body);
    _ = v.handle(&m, .{ .paste_byte = 'y' });
    try expect(v.handle(&m, .paste_end).rejected == .body and !m.body.paste.active);
    try std.testing.expectEqualStrings("a\n", m.body.text());
    try expect(v.focus(.save));
    const shortcut = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'b', .mods = .{ .alt = true } } });
    try expect(shortcut.activated == null and v.focused() == .body);
    _ = v.handle(&m, .paste_begin);
    for ("b\rc") |b| try expect(v.handle(&m, .{ .paste_byte = b }).action == .ignore);
    v.draw(&m, grid.canvas(), root);
    try std.testing.expectEqualStrings("a\n", m.body.text());
    try expect(v.handle(&m, .paste_end).changed == .body);
    try expect(v.handle(&m, keyEvent(.enter)).rejected == .body);
    try std.testing.expectEqualStrings("a\nb\nc", m.body.text());
    const move = v.handle(&m, keyEvent(.left));
    try expect(move.action == .redraw and move.changed == null and m.body.state().column == 0);
}

test "text area uses absolute coordinates and captures selection outside the panel" {
    const V = UI(enum { body, save });
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 10);
    defer grid.deinit();
    var body = try TextArea.init(std.testing.allocator, "abc\ndef", 20);
    defer body.deinit();
    var m = struct { body: *TextArea }{ .body = &body };
    var v = V{};
    const c = grid.canvas().view(.{ .x = 4, .y = 2, .w = 16, .h = 6 });
    v.draw(&m, c, V.panel("Draft", &.{ V.button(.save, "Save"), V.textArea(.body) }));
    try expect(v.focused() == .save);
    _ = v.handle(&m, mouseEvent(6, 5, .left));
    try expect(v.focused() == .body and body.state().row == 1 and body.state().column == 1);
    var drag = mouseEvent(0, 4, .left);
    drag.mouse.kind = .move;
    try expect(v.handle(&m, drag).target == .body);
    const range = body.state().selection;
    try std.testing.expectEqualStrings("abc\nd", body.text()[range.start..range.end]);
    drag.mouse.kind = .release;
    try expect(v.handle(&m, drag).target == .body and v.captured_id == null);
}

test "view rejects a field or picker paste interrupted by terminal blur" {
    var storage: Picker.Storage(2, 8) = undefined;
    var bytes: [16]u8 = undefined;
    var m = TestModel{ .query = Field.init(&bytes), .other = try storage.init(&.{ "x", "y" }) };
    var v = TestUI{};
    var grid = try core.Grid.init(std.testing.allocator, 20, 4);
    defer grid.deinit();
    const root = TestUI.column(.{}, &.{ TestUI.field(.query, ""), TestUI.picker(.other) });
    v.draw(&m, grid.canvas(), root);
    inline for (.{ .query, .other }) |id| {
        try std.testing.expect(v.focus(id));
        _ = v.handle(&m, .paste_begin);
        _ = v.handle(&m, .{ .paste_byte = 'x' });
        _ = v.handle(&m, .{ .focus = false });
        v.draw(&m, grid.canvas(), root);
        _ = v.handle(&m, .{ .focus = true });
        _ = v.handle(&m, .{ .paste_byte = 'y' });
        try std.testing.expect(v.handle(&m, .paste_end).rejected == id);
        try std.testing.expect(m.query.value().len == 0 and m.other.query().len == 0);
    }
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).rejected == .other);
    try std.testing.expect(pasteInto(&v, &m, "y").changed == .other and m.other.selected() == 1);
}

test "text area ignores a stale drag after Tab moves focus" {
    const V = UI(enum { body, save });
    var grid = try core.Grid.init(std.testing.allocator, 30, 4);
    defer grid.deinit();
    var m = struct { body: TextArea }{ .body = try TextArea.init(std.testing.allocator, "abcdef", 16) };
    defer m.body.deinit();
    var v = V{};
    v.draw(&m, grid.canvas(), V.column(.{}, &.{ V.textArea(.body), V.button(.save, "Save") }));
    _ = v.handle(&m, mouseEvent(1, 0, .left));
    _ = v.handle(&m, keyEvent(.tab));
    var end = mouseEvent(5, 0, .left);
    end.mouse.kind = .release;
    _ = v.handle(&m, end);
    try std.testing.expect(v.focused() == .save and m.body.state().column == 1);
}

test "view input keeps modified Enter with the host and redraws after clearing an error" {
    const t = std.testing;
    var bytes: [8]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = TestUI{};
    var grid = try core.Grid.init(t.allocator, 16, 1);
    defer grid.deinit();
    v.draw(&m, grid.canvas(), TestUI.field(.query, "Name"));
    try t.expect(m.query.set("full"));
    const bad = input.Event{ .key = .{ .code = .char, .cp = '!' } };
    try t.expect(v.handle(&m, bad).rejected == .query);
    const escape = v.handle(&m, keyEvent(.escape));
    try t.expect(escape.cancelled and escape.action == .redraw and m.query.submission() != null);
    try t.expect(escape.changed == null and escape.activated == null);
    for ([_]input.Mods{ .{ .shift = true }, .{ .ctrl = true }, .{ .alt = true } }) |mods| {
        const r = v.handle(&m, .{ .key = .{ .code = .enter, .mods = mods } });
        try t.expect(r.activated == null and r.rejected == null and r.action == .ignore);
    }
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .query);
}

test "view input cancels the editor drag when capture ends outside the editor" {
    const t = std.testing;
    const V = TestUI;
    var bytes: [16]u8 = undefined;
    var storage: Picker.Storage(1, 8) = undefined;
    var m = struct { query: Field, other: Picker, menu: TextArea }{
        .query = Field.init(&bytes),
        .other = try storage.init(&.{"abc"}),
        .menu = try TextArea.init(t.allocator, "abc", 16),
    };
    defer m.menu.deinit();
    try t.expect(m.query.set("abc"));
    var grid = try core.Grid.init(t.allocator, 16, 6);
    defer grid.deinit();
    var v = V{};
    const root = V.column(.{}, &.{ V.field(.query, ""), V.picker(.other).fixed(2), V.textArea(.menu).fixed(2), V.button(.save, "Save") });
    v.draw(&m, grid.canvas(), root);
    try t.expect(v.focus(.other) and pasteInto(&v, &m, "abc").changed == .other);
    var hover = mouseEvent(1, 5, .none);
    hover.mouse.kind = .move;
    for ([_]TestId{ .query, .other, .menu }) |id| {
        for ([_]input.Event{ hover, keyEvent(.tab), mouseEvent(1, 5, .left), keyEvent(.end) }) |interrupt| {
            try t.expect(v.focus(id));
            v.draw(&m, grid.canvas(), root);
            const y = v.bounds(id).?.y;
            _ = v.handle(&m, mouseEvent(0, y, .left));
            var drag = mouseEvent(1, y, .left);
            drag.mouse.kind = .move;
            _ = v.handle(&m, drag);
            try t.expect(v.captured() == id);
            _ = v.handle(&m, interrupt);
            try t.expect(v.captured() == null);
            try t.expect(!m.query.dragging() and m.other.query_pointer.drag == null and m.menu.model.viewport.drag_at == null);
            drag.mouse.kind = .release;
            drag.mouse.x = 3;
            const late = v.handle(&m, drag);
            try t.expect(late.changed == null and late.activated == null);
            const selected = switch (id) {
                .query => m.query.selected(),
                .other => m.other.editor.selected(),
                .menu => m.menu.selected(),
                else => unreachable,
            };
            try t.expectEqualStrings(if (interrupt == .key and interrupt.key.code == .end) "" else "a", selected);
        }
    }
}

test "view input releases text area capture after resizing or scrolling during selection" {
    const t = std.testing;
    var m = struct { menu: TextArea }{ .menu = try TextArea.init(t.allocator, "one\ntwo\nthree", 32) };
    defer m.menu.deinit();
    var grid = try core.Grid.init(t.allocator, 10, 2);
    defer grid.deinit();
    const root = TestUI.textArea(.menu);
    var v = TestUI{};
    for ([_]bool{ true, false }) |resize| {
        v.draw(&m, grid.canvas(), root);
        _ = v.handle(&m, mouseEvent(1, 0, .left));
        try t.expect(v.captured() == .menu);
        if (resize) {
            v.draw(&m, grid.canvas().view(.{ .w = 8, .h = 2 }), root);
        } else _ = v.handle(&m, mouseEvent(1, 0, .wheel_down));
        try t.expect(m.menu.model.viewport.drag_at == null);
        try t.expect(v.captured() == null);
    }
}

test "field drag uses the painted origin and replaces a selection atomically" {
    const V = TestUI;
    const t = std.testing;
    var bytes: [16]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 25, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 14, .h = 4 });
    const root = V.panel("Edit", &.{ V.field(.query, ""), V.button(.save, "Save") });
    try t.expect(m.query.editor.insert("a海e\u{301}z"));
    v.draw(&m, c, root);
    _ = v.handle(&m, mouseEvent(5, 2, .left));
    var drag = mouseEvent(7, 3, .left);
    drag.mouse.kind = .move;
    try t.expect(v.handle(&m, drag).target == .query);
    try t.expectEqualStrings("海e\u{301}", m.query.editor.selected());
    v.draw(&m, c, root);
    drag.mouse.kind = .release;
    try t.expect(v.handle(&m, drag).activated == null and v.captured_id == null);
    try t.expect(pasteInto(&v, &m, "1234567").rejected == .query);
    try t.expectEqualStrings("海e\u{301}", m.query.editor.selected());
    try t.expect(pasteInto(&v, &m, "123456").changed == .query);
    try t.expectEqualStrings("a123456z", m.query.value());
    _ = v.handle(&m, .{ .key = .{ .code = .left, .mods = .{ .shift = true } } });
    try t.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'X' } }).changed == .query);
    try t.expectEqualStrings("a12345Xz", m.query.value());
    var shift_click = mouseEvent(8, 2, .left);
    shift_click.mouse.mods.shift = true;
    _ = v.handle(&m, shift_click);
    try t.expectEqualStrings("5X", m.query.editor.selected());
    _ = v.handle(&m, .{ .focus = false });
    drag.mouse.x = 3;
    _ = v.handle(&m, drag);
    try t.expectEqualStrings("5X", m.query.editor.selected());
    _ = v.handle(&m, .{ .focus = true });
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'Y' });
    _ = v.handle(&m, mouseEvent(3, 2, .left));
    try t.expect(v.handle(&m, .paste_end).rejected == .query);
    try t.expectEqualStrings("a12345Xz", m.query.value());
}

test "picker query drag stays separate from row selection and cancels on typing" {
    const V = TestUI;
    const t = std.testing;
    var storage: Picker.Storage(2, 8) = undefined;
    var m = struct { other: Picker }{ .other = try storage.init(&.{ "A海", "AB" }) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 8, 4);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(&m, c, V.picker(.other));
    _ = pasteInto(&v, &m, "A海");
    v.draw(&m, c, V.picker(.other));
    _ = v.handle(&m, mouseEvent(1, 0, .left));
    var drag = mouseEvent(9, 2, .left);
    drag.mouse.kind = .move;
    try t.expect(v.handle(&m, drag).action == .redraw);
    try t.expectEqualStrings("海", m.other.editor.selected());
    try t.expect(m.other.selected() == 0);
    const replace = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'B' } });
    try t.expect(replace.changed == .other and v.captured_id == null and m.other.selected() == 1);
    drag.mouse.kind = .release;
    drag.mouse.x = 0;
    _ = v.handle(&m, drag);
    try t.expectEqualStrings("AB", m.other.query());
    try t.expect(m.other.editor.selected().len == 0 and m.other.editor.cursor == 2);
}

test "field drags in a scrolled subview extend over the clipped edge" {
    const V = TestUI;
    const t = std.testing;
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 14, 3);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 4, .h = 1 });
    const root = V.field(.query, "");
    try t.expect(m.query.editor.insert("a海xyz"));
    v.draw(&m, c, root);
    try t.expect(c.get(0, 0).cp == 'x');
    _ = v.handle(&m, mouseEvent(6, 1, .left));
    var drag = mouseEvent(0, 0, .left);
    drag.mouse.kind = .move;
    _ = v.handle(&m, drag);
    try t.expectEqualStrings("海xyz", m.query.editor.selected());
    v.draw(&m, c, root);
    try t.expect(c.get(0, 0).cp == '海' and c.get(0, 0).style.attrs.underline);
    _ = v.handle(&m, keyEvent(.home));
    v.draw(&m, c, root);
    _ = v.handle(&m, mouseEvent(3, 1, .left));
    drag.mouse.x = 12;
    _ = v.handle(&m, drag);
    try t.expectEqualStrings("a海x", m.query.editor.selected());
}

test "field rejection survives traversal and interrupted paste even after focus returns" {
    const V = TestUI;
    const t = std.testing;
    var bytes: [8]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 16, 2);
    defer grid.deinit();
    const root = V.column(.{}, &.{ V.field(.query, ""), V.button(.save, "Save") });
    v.draw(&m, grid.canvas(), root);
    try t.expect(pasteInto(&v, &m, "test").changed == .query);
    try t.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'X' } }).rejected == .query);
    _ = v.handle(&m, keyEvent(.tab));
    v.draw(&m, grid.canvas(), root);
    _ = v.handle(&m, keyEvent(.tab));
    const stale = v.handle(&m, keyEvent(.enter));
    try t.expect(stale.rejected == .query and stale.activated == null);
    try t.expect(v.handle(&m, keyEvent(.escape)).cancelled);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .query);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'a' });
    try t.expect(v.focus(.save) and v.focus(.query));
    try t.expect(v.handle(&m, .paste_end).rejected == .query);
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .query);
    try t.expect(v.handle(&m, keyEvent(.backspace)).changed == .query);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .query);
}

test "composed fields and standalone editors apply the same translucent patch once" {
    const t = std.testing;
    const V = UI(enum { title, body });
    var bytes: [64]u8 = undefined;
    var m = struct { title: Field, body: TextArea }{
        .title = Field.init(&bytes),
        .body = try TextArea.init(t.allocator, "OK\n下書", 32),
    };
    defer m.body.deinit();
    try t.expect(m.title.set("東京"));
    const extend = input.Event{ .key = .{ .code = .left, .mods = .{ .shift = true } } };
    _ = m.title.handle(extend);
    _ = try m.body.handle(extend);
    for ([_]usize{ 24, 80 }) |w| {
        var tree = try core.Grid.init(t.allocator, w, 6);
        defer tree.deinit();
        var direct = try core.Grid.init(t.allocator, w, 6);
        defer direct.deinit();
        for ([_]design.Preset{ .harbor, .paper, .high_contrast_dark, .high_contrast_light }) |preset| {
            const sys = System{ .theme = design.preset(preset), .styles = .{
                .field = .{ .bg = 0x335577, .opacity = 0.5, .add = .{ .underline = true } },
            } };
            var v = V{ .system = &sys };
            for ([_]bool{ false, true, false }) |disabled| {
                for ([_]bool{ false, true }) |body| {
                    const root = if (body) V.textArea(.body) else V.field(.title, "Title");
                    tree.canvas().clear(sys.theme.normal());
                    direct.canvas().clear(sys.theme.normal());
                    try v.tryDraw(&m, tree.canvas(), root.disabled(disabled), null);
                    const state = design.State{ .focused = true, .disabled = disabled };
                    if (body) m.body.drawStyled(direct.canvas(), &sys, state) else m.title.drawStyled(direct.canvas(), "Title", &sys, state);
                    try t.expectEqualSlices(core.Cell, direct.cells, tree.cells);
                    try t.expectEqual(direct.text_cursor, tree.text_cursor);
                    try t.expectEqual(!disabled, tree.text_cursor != null);
                    try t.expect(tree.cells[0].style.attrs.underline);
                    if (!body) try t.expect(!tree.cells[w].style.attrs.underline);
                }
            }
        }
    }
}

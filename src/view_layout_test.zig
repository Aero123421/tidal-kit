//! Measurement, clipping, wrapping and bounded layout passes.
const std = @import("std");
const view = @import("view.zig");
const fixture = @import("view_test_helpers.zig");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const input = @import("input.zig");
const Field = @import("field.zig");
const Canvas = core.Canvas;
const Theme = widgets.Theme;
const max_depth = view.max_depth;
const max_children = view.max_children;
const TestId = fixture.TestId;
const TestUI = fixture.TestUI;
const keyEvent = fixture.keyEvent;
const mouseEvent = fixture.mouseEvent;
const pasteInto = fixture.pasteInto;

test "view custom paint inherits theme, captures drag and adapts to stacking" {
    const V = TestUI;
    const expect = std.testing.expect;
    const Probe = struct {
        calls: usize = 0,
        fn render(self: *@This(), c: Canvas, t: Theme, active: bool) void {
            self.calls += 1;
            c.put(0, 0, if (active) 'X' else '-', .{ .fg = t.accent });
        }
    };
    var grid = try core.Grid.init(std.testing.allocator, 30, 6);
    defer grid.deinit();
    var probe = Probe{};
    var v = V{};
    var m = struct {}{};
    var nodes = [_]V.Node{ V.custom(.status, &probe, Probe.render).percent(50), V.button(.save, "Save") };
    const root = V.row(.{ .stack_below = 25 }, &nodes).themed(.{ .accent = 0x123456 });
    v.draw(&m, grid.canvas(), root);
    try expect(probe.calls == 1 and grid.cells[0].cp == 'X' and grid.cells[0].style.fg == 0x123456);
    const press = v.handle(&m, mouseEvent(14, 2, .left));
    try expect(press.route(.status).?.local.?.x == 14 and press.route(.save) == null);
    var drag = mouseEvent(29, 3, .left);
    drag.mouse.kind = .move;
    const moved = v.handle(&m, drag);
    try expect(moved.target == .status and moved.routed.?.local == null and moved.routed.?.clamped.?.x == 14);
    drag.mouse.kind = .release;
    _ = v.handle(&m, drag);
    try expect(v.handle(&m, mouseEvent(15, 2, .left)).activated == .save);
    v.draw(&m, grid.canvas().view(.{ .w = 24, .h = 6 }), root);
    try expect(probe.calls == 2 and grid.cells[0].cp == '-');
    try expect(v.handle(&m, mouseEvent(1, 3, .left)).activated == .save);
}

test "view validation fails closed on duplicate IDs, unusable bindings, cycles and large trees" {
    const V = TestUI;
    const expectError = std.testing.expectError;
    var grid = try core.Grid.init(std.testing.allocator, 16, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var v = V{};
    var m = struct {}{};
    const save_button = V.button(.save, "Save").shortcut('s');
    v.draw(&m, c, save_button);
    const before = grid.cells[0];
    try expectError(error.DuplicateId, v.tryDraw(&m, c, V.column(.{}, &.{ save_button, V.button(.save, "Save") }), null));
    try std.testing.expect(before.eql(grid.cells[0]) and v.focused() == null);
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try expectError(error.DuplicateShortcut, v.tryDraw(&m, c, V.row(.{}, &.{ save_button, V.button(.done, "Done").shortcut('s') }), null));
    try expectError(error.MissingState, v.tryDraw(&m, c, V.field(.query, "Find"), null));
    var cycle: [1]V.Node = undefined;
    cycle[0] = V.column(.{}, &cycle);
    try expectError(error.TooDeep, v.tryDraw(&m, c, cycle[0], null));
    const wide = [_]V.Node{V.spacer()} ** (max_children + 1);
    try expectError(error.TooManyChildren, v.tryDraw(&m, c, V.row(.{}, &wide), null));
    const many = [_]V.Node{V.row(.{}, wide[0..max_children])} ** max_children;
    try expectError(error.TooManyNodes, v.tryDraw(&m, c, V.column(.{}, &many), null));
    v.draw(&m, c, save_button);
    try std.testing.expect(v.last_error == null and v.handle(&m, keyEvent(.enter)).activated == .save);
}

test "view keeps the focused field usable as a fixed sidebar stacks" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 60, 10);
    defer grid.deinit();
    var bytes: [32]u8 = undefined;
    var m = struct { menu: widgets.Selection = .{}, query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    const root = V.row(.{ .stack_below = 48, .gap = 1 }, &.{
        V.list(.menu, &.{ "One", "Two" }).width(.{ .fixed = 24 }).height(.{ .percent = 30 }),
        V.field(.query, "Search"),
    });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try expect(v.handle(&m, mouseEvent(25, 0, .left)).target == .query);
    v.draw(&m, c.view(.{ .w = 32, .h = 10 }), root);
    try expect(v.focused() == .query);
    try expect(v.handle(&m, mouseEvent(31, 3, .left)).target == .query);
    try expect(pasteInto(&v, &m, "水").changed == .query);
    try expect(v.handle(&m, mouseEvent(31, 1, .left)).target == .menu);
    _ = v.handle(&m, keyEvent(.tab));
    v.draw(&m, c, root);
    try expect(v.focused() == .query and grid.cells[25].cp == '水');
}

test "view fits label and controls in glyph cells and preserves padding when stacked" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 6);
    defer grid.deinit();
    var m = struct { done: bool = false }{};
    var v = V{};
    const root = V.row(.{ .stack_below = 18 }, &.{
        V.text("e\u{301}水").fit(),
        V.checkbox(.done, "OK").fit().padding(1, 0),
        V.button(.save, "保存").padding(0, 1).fit(),
        V.button(.cancel, "Cancel"),
    });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try expect(grid.cells[1].cp == '水' and grid.cells[4].cp == '[');
    try expect(v.handle(&m, mouseEvent(9, 0, .left)).changed == .done);
    try expect(v.handle(&m, mouseEvent(10, 0, .left)).target == null);
    try expect(v.handle(&m, mouseEvent(16, 2, .left)).activated == .save);
    try expect(v.handle(&m, mouseEvent(17, 2, .left)).activated == .cancel);
    v.draw(&m, c.view(.{ .w = 12, .h = 6 }), root);
    try expect(v.handle(&m, mouseEvent(11, 3, .left)).activated == .save);
    try expect(v.handle(&m, mouseEvent(11, 5, .left)).activated == .cancel);
    v.draw(&m, c, V.column(.{}, &.{
        V.paragraph("水水水\r\nA").fit().padding(13, 0),
        V.button(.save, "OK"),
    }));
    try expect(grid.cells[2 * 30 + 13].cp == 'A');
    try expect(v.handle(&m, mouseEvent(0, 3, .left)).activated == .save);
}

test "view compacts gaps before clipping controls in short forms and stacked rows" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 7);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const form = V.row(.{ .gap = 1, .stack_below = 26 }, &.{
        V.button(.query, "First"), V.button(.other, "Next"),
        V.button(.cancel, "Back"), V.button(.save, "Save"),
    });
    const c = grid.canvas();
    v.draw(&m, c, form);
    try expect(v.focus(.save));
    for ([_]usize{ 7, 6, 4 }) |height| {
        v.draw(&m, c.view(.{ .w = 24, .h = height }), form);
        try expect(v.focused() == .save);
        const y: usize = if (height == 7) 6 else 3;
        try expect(v.bounds(.save).?.y == y);
        for ([_]@TypeOf(v.focused().?){ .query, .other, .cancel, .save }) |id| {
            _ = v.handle(&m, keyEvent(.tab));
            try expect(v.focused() == id);
        }
        try expect(v.handle(&m, mouseEvent(20, y, .left)).activated == .save);
    }
    v.draw(&m, c.view(.{ .w = 24, .h = 3 }), form);
    try expect(v.bounds(.save) == null and v.focused() == null);
    try expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try expect(v.bounds(.cancel).?.y == 2);
    _ = v.handle(&m, .{ .key = .{ .code = .tab, .mods = .{ .shift = true } } });
    try expect(v.focused() == .cancel);
}

test "view bounds follow clipped nested controls and disappear on invalidation or failed draw" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 7);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const root = V.panel("Form", &.{
        V.row(.{ .gap = 8 }, &.{
            V.button(.save, "Save").fixed(5),
            V.button(.cancel, "Cancel").fixed(7),
        }).padding(1, 0),
    });
    const c = grid.canvas().view(.{ .x = 4, .y = 2, .w = 16, .h = 4 });
    try expect(v.bounds(.save) == null);
    v.draw(&m, c, root);
    try std.testing.expectEqual(core.Rect{ .x = 11, .y = 3, .w = 7, .h = 2 }, v.bounds(.cancel).?);
    _ = v.invalidate();
    try expect(v.bounds(.save) == null);
    v.draw(&m, c.view(.{ .w = 0, .h = 4 }), root);
    try expect(v.bounds(.cancel) == null and v.focused() == null);
    v.draw(&m, c, root);
    try std.testing.expectError(error.DuplicateId, v.tryDraw(&m, c, V.column(.{}, &.{
        V.button(.save, "A"), V.button(.save, "B"),
    }), null));
    try expect(v.bounds(.save) == null and v.bounds(.cancel) == null);
}

test "flow wraps multilingual actions, preserves focus and drops clipped shortcuts on resize" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 45, 6);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const actions = V.flow(.{}, &.{
        V.button(.menu, "資料を選択").fit(),
        V.button(.query, "Compare"),
        V.button(.status, "Details"),
        V.button(.save, "Export").shortcut('e'),
    });
    const root = V.column(.{}, &.{ actions, V.button(.cancel, "Close") });
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 41, .h = 4 });
    v.draw(&m, c, root);
    try expect(v.bounds(.save).?.x == 35 and v.bounds(.cancel).?.y == 2);
    const small = c.view(.{ .w = 26, .h = 3 });
    v.draw(&m, small, root);
    try expect(c.get(1, 0).cp == '資' and c.get(2, 0).cp == 0);
    try expect(v.hit(4, 1) == .menu and v.hit(14, 1) == null);
    try std.testing.expectEqual(core.Rect{ .x = 12, .y = 2, .w = 8, .h = 1 }, v.bounds(.save).?);
    try expect(v.bounds(.cancel).?.y == 3);
    for ([_]TestId{ .query, .status, .save, .cancel }) |id| {
        _ = v.handle(&m, keyEvent(.tab));
        try expect(v.focused() == id);
    }
    _ = v.handle(&m, .{ .key = .{ .code = .tab, .mods = .{ .shift = true } } });
    try expect(v.focused() == .save);
    v.draw(&m, c, root);
    try expect(v.focused() == .save and v.hit(12, 2) == .cancel);
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 'e', .mods = .{ .alt = true } } };
    v.draw(&m, small.view(.{ .w = 26, .h = 1 }), root);
    try expect(v.bounds(.save) == null and !v.focus(.save));
    try expect(v.handle(&m, shortcut).activated == null);
    v.draw(&m, small, root);
    try expect(v.handle(&m, shortcut).activated == .save);
    try expect(v.handle(&m, mouseEvent(2, 2, .left)).activated == .status);
}

test "flow aligns each line, measures padded paragraphs and compacts row gaps" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 18, 8);
    defer grid.deinit();
    var m = struct { done: bool = false }{};
    var v = V{};
    const body = V.flow(.{ .alignment = .right, .gap = 2, .row_gap = 2 }, &.{
        V.paragraph("水水水").fixed(6).padding(1, 0),
        V.button(.menu, "Hidden").fixed(0),
        V.checkbox(.done, "e\u{301}"),
        V.button(.save, "OK").fixed(2).width(.{ .fixed = 6 }).height(.{ .fixed = 2 }),
    }).padding(1, 0);
    const root = V.column(.{}, &.{ body, V.button(.cancel, "Close") });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try expect(c.get(5, 0).cp == '水' and c.get(5, 1).cp == '水');
    try expect(v.bounds(.done).?.x == 12 and v.bounds(.menu) == null);
    try std.testing.expectEqual(core.Rect{ .x = 11, .y = 4, .w = 6, .h = 2 }, v.bounds(.save).?);
    try expect(v.bounds(.cancel).?.y == 6);
    for (4..7) |h| {
        v.draw(&m, c.view(.{ .w = 18, .h = h }), body);
        try expect(v.bounds(.save).?.y == h - 2 and v.bounds(.save).?.h == 2);
        try expect(v.handle(&m, mouseEvent(16, 0, .left)).changed == .done);
    }
}

test "flow centers whole items at tiny widths and validates hidden children" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 16, 3);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const actions = V.flow(.{ .alignment = .center, .gap = 0 }, &.{
        V.button(.menu, "水"), V.button(.save, "OK"), V.button(.cancel, "Close").flex(1),
    });
    const c = grid.canvas();
    for (0..17) |w| {
        v.draw(&m, c.view(.{ .w = w, .h = 3 }), actions);
        if (w == 0) {
            try expect(v.focused() == null);
            continue;
        }
        const top = v.bounds(.menu).?;
        const next = v.bounds(.save).?;
        try expect(top.w == @min(4, w) and next.w == top.w);
        const occupied = if (w < 8) top.w else 8;
        try expect(top.x == (w - occupied) / 2);
        try expect(if (w < 8) next.x == top.x and next.y == 1 else next.x == top.x + 4 and next.y == 0);
        try expect(v.bounds(.cancel).?.y == next.y + 1 and v.bounds(.cancel).?.w == w);
        try expect(v.hit(next.x + next.w - 1, next.y) == .save);
    }
    v.draw(&m, c.view(.{ .w = 7, .h = 2 }), V.flow(.{ .gap = 0 }, &.{
        V.button(.menu, "水"), V.button(.save, "OK"), V.button(.cancel, "x").percent(50),
    }));
    try std.testing.expectEqual(core.Rect{ .x = 4, .y = 1, .w = 3, .h = 1 }, v.bounds(.cancel).?);
    const item = V.button(.menu, "水");
    try std.testing.expectError(error.DuplicateId, v.tryDraw(&m, c, V.flow(.{}, &.{ item, item.fixed(0) }), null));
    try std.testing.expectError(error.InvalidControl, v.tryDraw(&m, c, V.flow(.{}, &.{item.height(.{ .flex = 1 })}), null));
}

test "fitted panels measure nested breakpoints at the actual split width" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 32, 12);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    const pair = V.row(.{ .stack_below = 10, .gap = 1 }, &.{
        V.button(.save, "Save"), V.button(.cancel, "Back"),
    }).fit();
    const panel = V.panel("Edit", &.{ pair, V.text("Status") }).padding(1, 1).fit();
    const row = V.row(.{ .gap = 1 }, &.{ V.text("Label").fixed(6), panel }).fit();
    const root = V.column(.{}, &.{ row, V.button(.menu, "More") });
    // 6 label + 1 gutter + 2 border + 2 padding leaves exactly ten at 21.
    for (12..31) |w| {
        const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = w, .h = 10 });
        try v.tryDraw(&m, c, root, null);
        const stacked = w < 21;
        const rows: usize = if (stacked) 8 else 6;
        try t.expect(v.bounds(.save).?.y == 3);
        try t.expect(v.bounds(.cancel).?.y == if (stacked) @as(usize, 5) else 3);
        try t.expect(v.bounds(.menu).?.y == 1 + rows);
        try t.expect(c.get(7, rows - 1).cp == '╰');
    }
}

test "fitted row measures wrapped paragraphs and respects track overrides in flow" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    const row = V.row(.{}, &.{
        V.paragraph("水水水").width(.{ .fixed = 4 }).fit(),
        V.button(.save, "Go"),
    }).fit();
    const c = grid.canvas();
    const root = V.column(.{}, &.{ row, V.button(.menu, "Menu") });
    try v.tryDraw(&m, c, root, null);
    try t.expect(v.bounds(.save).?.h == 2 and v.bounds(.menu).?.y == 2);
    try t.expect(c.get(0, 1).cp == '水');
    const pair = V.row(.{ .stack_below = 9 }, &.{ V.button(.done, "A"), V.button(.cancel, "B") }).fit();
    for ([_]usize{ 8, 9 }) |w| {
        const lines = V.flow(.{}, &.{ pair.fixed(w), V.button(.menu, "Details").flex(1) });
        try v.tryDraw(&m, c, lines, null);
        try t.expect(v.bounds(.menu).?.y == if (w < 9) @as(usize, 2) else 1);
    }
    try v.tryDraw(&m, c, V.flow(.{}, &.{pair.fixed(8).height(.{ .fixed = 1 })}), null);
    try t.expect(v.bounds(.cancel) == null);
    try v.tryDraw(&m, c, V.column(.{}, &.{ row.height(.{ .fixed = 3 }), V.button(.menu, "Menu") }), null);
    try t.expect(v.bounds(.menu).?.y == 3);
}

test "fitted group lookahead is bounded and never invokes custom painters" {
    const V = TestUI;
    const t = std.testing;
    const Probe = struct {
        calls: usize = 0,
        fn paint(self: *@This(), _: Canvas, _: Theme, _: bool) void {
            self.calls += 1;
        }
    };
    var grid = try core.Grid.init(t.allocator, 16, 5);
    defer grid.deinit();
    const c = grid.canvas();
    var m = Probe{};
    var v = V{};
    var chain: [max_depth]V.Node = undefined;
    chain[0] = V.custom(.menu, &m, Probe.paint);
    for (1..max_depth) |i| {
        const child = chain[i - 1 .. i];
        chain[i] = if (i % 2 == 0) V.row(.{}, child).fit() else V.column(.{}, child).fit();
    }
    try v.tryDraw(&m, c, chain[max_depth - 1], null);
    try t.expect(m.calls == 1 and v.focused() == .menu);
    var cycle: [1]V.Node = undefined;
    cycle[0] = V.column(.{}, &cycle).fit();
    try t.expectError(error.TooDeep, v.tryDraw(&m, c, cycle[0], null));
    cycle[0] = V.flow(.{}, &cycle);
    try t.expectError(error.TooDeep, v.tryDraw(&m, c, cycle[0], null));
    const leaves = [_]V.Node{chain[0]} ** max_children;
    const many = [_]V.Node{V.column(.{}, &leaves).fit()} ** max_children;
    try t.expectError(error.TooManyNodes, v.tryDraw(&m, c, V.column(.{}, &many), null));
    try t.expect(m.calls == 1 and v.focused() == null);
}

test "bounded row suspends a collapsed action, respects origins and stacks by height" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 80, 10);
    defer grid.deinit();
    var m = struct {}{};
    var ui = V{};
    const tree = V.row(.{ .gap = 2, .stack_below = 12, .tracks = &.{
        .{ .min = 6, .max = 6, .priority = 1 }, .{ .min = 12 },
    } }, &.{
        V.button(.cancel, "Cancel").height(.{ .fixed = 2 }),
        V.button(.save, "Save").height(.{ .fixed = 1 }),
    });
    const c = grid.canvas();
    const wide = c.view(.{ .x = 8, .y = 4, .w = 21, .h = 5 });
    try ui.tryDraw(&m, wide, tree, null);
    try t.expect(ui.focus(.cancel));
    try t.expectEqual(core.Rect{ .x = 16, .y = 4, .w = 13, .h = 5 }, ui.bounds(.save).?);
    const small = wide.view(.{ .w = 14, .h = 5 });
    try ui.tryDraw(&m, small, tree, null);
    try t.expect(ui.bounds(.cancel) == null and ui.focused() == null);
    try t.expect(ui.handle(&m, keyEvent(.enter)).activated == null);
    try t.expectEqual(core.Rect{ .x = 8, .y = 4, .w = 14, .h = 5 }, ui.bounds(.save).?);
    try ui.tryDraw(&m, wide, tree, null);
    try t.expect(ui.focused() == .cancel);
    try t.expect(ui.handle(&m, mouseEvent(17, 5, .left)).activated == .save);
    try ui.tryDraw(&m, wide.view(.{ .w = 11, .h = 5 }), tree, null);
    try t.expectEqual(core.Rect{ .x = 8, .y = 4, .w = 11, .h = 2 }, ui.bounds(.cancel).?);
    try t.expectEqual(core.Rect{ .x = 8, .y = 8, .w = 11, .h = 1 }, ui.bounds(.save).?);
    try t.expect(ui.focused() == .save);
}

test "bounded columns fit to admitted minima and validate even when stacked" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 20, 20);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var ui = V{};
    const tree = V.column(.{}, &.{
        V.column(.{ .gap = 1, .tracks = &.{ .{ .min = 3, .priority = 4 }, .{ .min = 2 } } }, &.{
            V.button(.query, "Edit"),
            V.button(.cancel, "Cancel"),
        }).fit(),
        V.button(.save, "Save").flex(1),
    });
    try ui.tryDraw(&m, c, tree, null);
    try t.expectEqual(3, ui.bounds(.query).?.h);
    try t.expectEqual(4, ui.bounds(.cancel).?.y);
    try t.expectEqual(6, ui.bounds(.save).?.y);
    try t.expectEqual(14, ui.bounds(.save).?.h);
    try ui.tryDraw(&m, c.view(.{ .w = 20, .h = 4 }), tree, null);
    try t.expect(ui.bounds(.query) == null);
    try t.expectEqual(2, ui.bounds(.cancel).?.h);
    try t.expectEqual(2, ui.bounds(.save).?.h);
    const missing = V.row(.{ .tracks = &.{.{}}, .stack_below = 32 }, &.{ V.button(.save, "Save"), V.text("Name") });
    try t.expectError(error.InvalidControl, ui.tryDraw(&m, c, missing, null));
    try t.expect(ui.bounds(.save) == null);
    const invalid = V.column(.{ .tracks = &.{.{ .min = 6, .max = 5 }} }, &.{V.button(.save, "Save")});
    try t.expectError(error.InvalidControl, ui.tryDraw(&m, c, invalid, null));
}

test "flow restores uniform gaps only after sibling controls fit" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 28, 12);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    const cancel = V.button(.cancel, "Cancel").shortcut('c');
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 'c', .mods = .{ .alt = true } } };
    // At 14 columns there are three lines. Previously the bar gained
    // two blank rows at height five, pushing Cancel out of the window.
    for ([_]usize{ 14, 15, 23 }) |width| {
        const lines: usize = switch (width) {
            14 => 3,
            15 => 2,
            else => 1,
        };
        for (1..3) |first_height| {
            const actions = V.flow(.{ .row_gap = 2 }, &.{
                V.button(.save, "保存").height(.{ .fixed = first_height }),
                V.button(.menu, "Export"),
                V.button(.done, "Print"),
            });
            const minimum = first_height + lines - 1;
            for ([_]bool{ false, true }) |first| {
                const children = if (first) [_]V.Node{ cancel, actions } else [_]V.Node{ actions, cancel };
                const root = V.column(.{}, &children);
                for (minimum + 1..minimum + 7) |height| {
                    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = width, .h = height });
                    try v.tryDraw(&m, c, root, null);
                    const breaks = lines - 1;
                    const gap = if (breaks == 0) 0 else @min(2, (height - minimum - 1) / breaks);
                    const bar = minimum + gap * breaks;
                    const y = if (first) 1 else 1 + bar;
                    try t.expectEqual(y, v.bounds(.cancel).?.y);
                    const top: usize = if (first) 2 else 1;
                    const last = if (lines == 1) top else top + bar - 1;
                    try t.expectEqual(last, v.bounds(.done).?.y);
                    try t.expect(v.hit(2, y) == .cancel);
                    try t.expect(v.handle(&m, shortcut).activated == .cancel);
                }
            }
        }
    }
}

test "two fitted flows share spare rows in order and explicit heights stay fixed" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 10, 7);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    const upper = V.flow(.{ .row_gap = 1 }, &.{ V.button(.save, "保存"), V.button(.menu, "Export") });
    const lower = V.flow(.{ .row_gap = 1 }, &.{ V.button(.done, "Print"), V.button(.other, "Share") });
    const actions = [_]V.Node{ upper, lower, V.button(.cancel, "Cancel") };
    var scroll = view.Scroll{};
    for ([_]V.Node{ V.column(.{}, &actions), V.scrollColumn(&scroll, .{}, &actions), V.row(.{ .stack_below = 11 }, &actions) }) |root| {
        for (5..8) |h| {
            const c = grid.canvas().view(.{ .w = 10, .h = h });
            try v.tryDraw(&m, c, root, null);
            try t.expectEqual(@min(2, h - 4), v.bounds(.menu).?.y);
            try t.expectEqual(h - 2, v.bounds(.other).?.y);
            try t.expectEqual(h - 1, v.bounds(.cancel).?.y);
        }
    }
    const fixed = V.column(.{}, &.{ upper.height(.{ .fixed = 4 }), lower, actions[2] });
    try v.tryDraw(&m, grid.canvas(), fixed, null);
    try t.expectEqual(4, v.bounds(.done).?.y);
    try t.expectEqual(6, v.bounds(.cancel).?.y);
}

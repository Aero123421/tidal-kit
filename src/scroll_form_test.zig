const std = @import("std");
const t = std.testing;
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const input = @import("input.zig");
const view = @import("view.zig");
const Id = enum { one, two, three, four, five, six, query, done, menu, save, cancel };
const V = view.UI(Id);
const tab = input.Event{ .key = .{ .code = .tab } };
const back = input.Event{ .key = .{ .code = .tab, .mods = .{ .shift = true } } };
const enter = input.Event{ .key = .{ .code = .enter } };

fn alt(cp: u21) input.Event {
    return .{ .key = .{ .code = .char, .cp = cp, .mods = .{ .alt = true } } };
}

fn mouse(x: usize, y: usize, button: input.MouseButton) input.Event {
    return .{ .mouse = .{ .kind = .press, .x = x, .y = y, .button = button } };
}

test "scroll form keeps a pinned action while Tab, shortcuts and batched typing reveal hidden controls" {
    var grid = try core.Grid.init(t.allocator, 38, 12);
    defer grid.deinit();
    var bytes: [48]u8 = undefined;
    var m = struct { query: view.Field, done: bool = false }{ .query = view.Field.init(&bytes) };
    var v = V{};
    var state = view.Scroll{};
    const root = V.column(.{}, &.{
        V.scrollColumn(&state, .{ .gap = 1 }, &.{
            V.button(.one, "First").shortcut('f'),
            V.button(.two, "Disabled").disabled(true),
            V.field(.query, "City"),
            V.checkbox(.done, "Complete").shortcut('d'),
            V.button(.three, "Third").fixed(0),
            V.button(.four, "Last"),
        }),
        V.button(.save, "Save"),
    });
    const c = grid.canvas().view(.{ .x = 3, .y = 2, .w = 22, .h = 3 });
    v.draw(&m, c, root);
    try t.expect(v.focused() == .one and state.first == 0 and state.end == 2);
    try t.expect(v.bounds(.query) == null and v.bounds(.save).?.y == 4);
    try t.expect(!v.focus(.two) and !v.focus(.three));
    _ = v.handle(&m, tab);
    try t.expect(v.focused() == .query and v.bounds(.query) == null);
    const typed = v.handle(&m, .{ .key = .{ .code = .char, .cp = '水' } });
    try t.expect(typed.changed == .query and typed.routed.?.bounds.h == 0);
    try t.expectEqualStrings("水", m.query.value());
    v.draw(&m, c, root);
    try t.expect(state.first == 1 and v.bounds(.query).?.y == 3);
    try t.expect(grid.canvas().get(3, 3).cp == '水');
    try t.expect(v.handle(&m, alt('d')).changed == .done and m.done);
    v.draw(&m, c, root);
    try t.expect(v.bounds(.done).?.y == 3 and v.bounds(.query).?.y == 2);
    _ = v.handle(&m, tab);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .four and v.bounds(.four).?.y == 3);
    try t.expect(v.handle(&m, mouse(4, 2, .left)).changed == .done and !m.done);
    try t.expect(v.handle(&m, mouse(4, 4, .left)).activated == .save);
    _ = v.handle(&m, tab);
    v.draw(&m, c, root);
    try t.expect(state.first == 0 and v.focused() == .one);
    _ = v.handle(&m, back);
    _ = v.handle(&m, back);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .four and v.bounds(.four) != null);
    try t.expect(v.handle(&m, alt('f')).activated == .one);
    v.draw(&m, c, root);
    try t.expect(state.first == 0);
    try t.expect(v.focus(.four));
    v.draw(&m, c, root);
    try t.expect(v.bounds(.four) != null);
    v.draw(&m, grid.canvas(), root);
    try t.expect(state.first == 0 and state.end == 6 and v.focused() == .four);
    v.draw(&m, c.view(.{ .w = 22, .h = 1 }), root);
    try t.expect(v.focused() == .save and !v.focus(.one));
    try t.expect(v.handle(&m, alt('d')).changed == null);
    v.draw(&m, c.view(.{}), root);
    try t.expect(v.focused() == null and !v.focus(.done));
    try t.expect(v.handle(&m, enter).target == null);
}

test "scroll form sibling wheels, nested list and modal keep independent windows" {
    var grid = try core.Grid.init(t.allocator, 36, 6);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = V{};
    var a = view.Scroll{};
    var b = view.Scroll{};
    var d = view.Scroll{};
    const root = V.row(.{}, &.{
        V.scrollColumn(&a, .{}, &.{
            V.button(.one, "A"),
            V.row(.{}, &.{ V.button(.two, "B"), V.button(.three, "C") }),
        }),
        V.scrollColumn(&b, .{}, &.{
            V.button(.four, "D"),
            V.list(.menu, &.{ "1", "2", "3", "4" }).fixed(4),
            V.button(.five, "E"),
        }),
    });
    const c = grid.canvas().view(.{ .w = 36, .h = 1 });
    v.draw(&m, c, root);
    try t.expect(v.handle(&m, mouse(2, 0, .wheel_down)).activated == null);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .two and a.first == 1 and b.first == 0);
    _ = v.handle(&m, mouse(2, 0, .wheel_down));
    _ = v.handle(&m, mouse(2, 0, .wheel_down));
    try t.expect(v.focused() == .three);
    _ = v.handle(&m, mouse(20, 0, .wheel_down));
    _ = v.handle(&m, .{ .key = .{ .code = .page_down } });
    try t.expect(m.menu.index == 1);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .menu and a.first == 1 and b.first == 1);
    try t.expect(v.bounds(.menu).?.h == 1);
    try t.expect(v.handle(&m, mouse(20, 0, .wheel_down)).changed == .menu);
    try t.expect(v.focused() == .menu and m.menu.index == 3);
    _ = v.handle(&m, tab);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .five and b.first == 2);
    const modal = V.Dialog{ .title = "Review", .height = 3, .body = V.scrollColumn(&d, .{}, &.{
        V.button(.cancel, "Cancel"),
        V.button(.save, "Save"),
    }) };
    const scene = grid.canvas().view(.{ .w = 36, .h = 3 });
    v.drawModal(&m, scene, root, modal);
    try t.expect(v.focused() == .cancel and !v.focus(.one));
    _ = v.handle(&m, back);
    v.drawModal(&m, scene, root, modal);
    try t.expect(v.focused() == .save and d.first == 1 and v.bounds(.save).?.y == 1);
    try t.expect(v.bounds(.three) == null);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .five and b.first == 2);
    _ = v.handle(&m, mouse(19, 0, .wheel_up));
    v.draw(&m, c, root);
    try t.expect(v.focused() == .menu and b.first == 1);
}

test "scroll form retries layout without extra paints or stale drags, and validates offscreen subtrees" {
    const Counter = struct {
        paints: usize = 0,
        fn paint(self: *@This(), c: core.Canvas, _: widgets.Theme, focused: bool) void {
            self.paints += 1;
            c.put(0, 0, if (focused) 'X' else 'o', .{});
        }
    };
    var grid = try core.Grid.init(t.allocator, 18, 1);
    defer grid.deinit();
    var storage: [32]u8 = undefined;
    var m = struct { query: view.Field }{ .query = view.Field.init(&storage) };
    var v = V{};
    var state = view.Scroll{};
    var counter = Counter{};
    const root = V.scrollColumn(&state, .{}, &.{
        V.field(.query, "query"),
        V.custom(.one, &counter, Counter.paint),
    });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try t.expect(counter.paints == 0);
    _ = v.handle(&m, mouse(1, 0, .left));
    try t.expect(v.captured_id != null);
    try t.expect(v.focus(.one));
    v.draw(&m, c, root);
    try t.expect(v.captured_id == null and counter.paints == 1 and c.get(0, 0).cp == 'X');
    try t.expect(v.handle(&m, mouse(1, 0, .left)).target == .one);
    try t.expect(v.captured_id != null);
    _ = v.handle(&m, tab);
    v.draw(&m, c, root);
    try t.expect(counter.paints == 1 and v.captured_id == null and v.focused() == .query);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'a' });
    _ = v.handle(&m, tab);
    _ = v.handle(&m, back);
    try t.expect(v.handle(&m, .paste_end).rejected == .query and m.query.value().len == 0);
    try t.expectError(error.NestedScroll, v.tryDraw(&m, c, V.scrollColumn(&state, .{}, &.{
        V.text("top"), root,
    }), null));
    try t.expectError(error.DuplicateId, v.tryDraw(&m, c, V.scrollColumn(&state, .{}, &.{
        V.custom(.one, &counter, Counter.paint), V.button(.one, "Duplicate"),
    }), null));
    try t.expect(counter.paints == 1 and v.focused() == null and !v.focus(.one));
}

test "scroll form randomized reorder, removal, resize and focus always agree with painted hit regions" {
    var grid = try core.Grid.init(t.allocator, 28, 16);
    defer grid.deinit();
    var random = std.Random.DefaultPrng.init(0x5c7011);
    const rng = random.random();
    var m = struct {}{};
    var v = V{};
    var state = view.Scroll{ .first = std.math.maxInt(usize) };
    var ids = [_]Id{ .one, .two, .three, .four, .five, .six, .save, .cancel };
    var nodes: [ids.len]V.Node = undefined;
    var enabled: [ids.len]Id = undefined;
    // Keep the last successful navigation target across empty frames. The
    // active target must still be null until that scope has controls again.
    var preferred: ?Id = null;
    for (0..400) |_| {
        rng.shuffle(Id, &ids);
        const n = rng.uintAtMost(usize, ids.len);
        const w = rng.uintAtMost(usize, 24);
        const h = rng.uintAtMost(usize, 12);
        const c = grid.canvas().view(.{ .x = 2, .y = 3, .w = w, .h = h });
        var count: usize = 0;
        for (ids[0..n], nodes[0..n]) |id, *node| {
            const disabled = rng.uintLessThan(u8, 5) == 0;
            const b = V.button(id, @tagName(id)).disabled(disabled);
            const size = rng.uintLessThan(u8, 7);
            node.* = switch (size) {
                0 => b.fixed(0),
                1 => b.percent(1),
                2 => b.flex(65535),
                3 => b.fixed(std.math.maxInt(usize)),
                else => b.fixed(size - 3),
            };
            if (!disabled and size > 0 and w > 0 and h > 0) {
                enabled[count] = id;
                count += 1;
            }
        }
        const root = V.scrollColumn(&state, .{ .gap = rng.int(usize) }, nodes[0..n]);
        try v.tryDraw(&m, c, root, null);
        try t.expect(state.first <= state.end and state.end <= n);
        if (count == 0) {
            try t.expect(v.focused() == null and v.handle(&m, enter).activated == null);
            continue;
        }
        const index = if (preferred) |id| std.mem.indexOfScalar(Id, enabled[0..count], id) orelse 0 else 0;
        try t.expect(v.focused() == enabled[index]);
        const forward = rng.boolean();
        _ = v.handle(&m, if (forward) tab else back);
        const next = enabled[(index + (if (forward) @as(usize, 1) else count - 1)) % count];
        try t.expect(v.focused() == next);
        preferred = next;
        v.draw(&m, c, root);
        try t.expect(v.bounds(next) != null);
        var last = c.oy;
        for (ids, 0..) |id, i| {
            const reachable = std.mem.indexOfScalar(Id, enabled[0..count], id) != null;
            const rect = v.bounds(id);
            try t.expect((rect != null) == (reachable and i >= state.first and i < state.end));
            if (rect) |r| {
                try t.expect(r.x == c.ox and r.w == c.w and r.y >= last and r.h > 0 and r.y + r.h <= c.oy + c.h);
                last = r.y + r.h;
                try t.expect(v.handle(&m, mouse(r.x, last - 1, .left)).activated == id);
                preferred = id;
            }
        }
        try t.expect(v.focused() == preferred);
    }
}

test "scroll form batches picker and text area page keys like a redraw after Tab, Shift+Tab or a shortcut" {
    const Picker = @import("picker.zig").Picker;
    const TextArea = @import("textarea.zig");
    const Path = enum { tab_forward, tab_reverse, shortcut };
    var grid = try core.Grid.init(t.allocator, 30, 5);
    defer grid.deinit();
    for ([_]Path{ .tab_forward, .tab_reverse, .shortcut }) |path| {
        for ([_]usize{ 5, 3, 1 }) |height| {
            for ([_]bool{ false, true }) |redraw| {
                var storage: Picker.Storage(6, 40) = undefined;
                var model = struct { menu: Picker, query: TextArea }{
                    .menu = try storage.init(&.{ "a", "b", "c", "d", "e", "f" }),
                    .query = try TextArea.init(t.allocator, "a\nb\nc\nd\ne\nf", 250),
                };
                defer model.query.deinit();
                var v = V{};
                var state = view.Scroll{};
                const picker = V.picker(.menu).fixed(5).shortcut('p');
                const draft = V.textArea(.query).fixed(5).shortcut('e');
                const first = V.button(.one, "First");
                // Leave a stale painted viewport for the reverse traversal.
                if (path == .tab_reverse) {
                    v.draw(&model, grid.canvas(), V.column(.{}, &.{ first, picker.fixed(2), draft.fixed(2) }));
                }
                const c = grid.canvas().view(.{ .w = 30, .h = height });
                const root = V.scrollColumn(&state, .{}, &.{
                    first,
                    if (path == .tab_reverse) draft else picker,
                    if (path == .tab_reverse) picker else draft,
                });
                v.draw(&model, c, root);
                const page = @max(1, height - 1);
                const next = if (path == .tab_reverse) back else tab;
                _ = v.handle(&model, if (path == .shortcut) alt('p') else next);
                try t.expect(v.focused() == .menu and v.bounds(.menu) == null);
                if (redraw) v.draw(&model, c, root);
                const painted_rows = model.menu.rows;
                const area = model.menu.area;
                _ = v.handle(&model, .{ .key = .{ .code = .page_down } });
                try t.expectEqual(page, model.menu.selection.index);
                try t.expectEqual(painted_rows, model.menu.rows);
                try t.expectEqual(area, model.menu.area);
                v.draw(&model, c, root);
                _ = v.handle(&model, if (path == .shortcut) alt('e') else next);
                try t.expect(v.focused() == .query and v.bounds(.query) == null);
                if (redraw) v.draw(&model, c, root);
                const painted_height = model.query.model.viewport.h;
                _ = v.handle(&model, .{ .key = .{ .code = .page_up } });
                try t.expectEqual(5 - page, model.query.state().row);
                try t.expectEqual(painted_height, model.query.model.viewport.h);
                v.draw(&model, c, root);
                try t.expect(v.bounds(.query).?.h == height);
            }
        }
    }
}

test "fitted rows stack inside a scrolling form without stranding keyboard focus" {
    var grid = try core.Grid.init(t.allocator, 36, 6);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    var window = view.Scroll{};
    const pair = V.row(.{ .stack_below = 21 }, &.{
        V.button(.one, "First"), V.button(.two, "Second").shortcut('s'),
    }).fit();
    const root = V.column(.{}, &.{
        V.scrollColumn(&window, .{}, &.{
            pair, V.button(.three, "Third"), V.button(.four, "Fourth"), V.button(.five, "Fifth"),
        }),
        V.button(.save, "Save"),
    });
    const canvas = grid.canvas().view(.{ .x = 2, .y = 1, .w = 32, .h = 4 });
    try v.tryDraw(&m, canvas, root, null);
    try t.expect(v.focus(.two));
    for ([_]usize{ 21, 20, 1, 32, 20 }) |w| {
        try v.tryDraw(&m, canvas.view(.{ .w = w, .h = 4 }), root, null);
        try t.expect(v.focused() == .two and v.bounds(.save).?.y == 4);
        const second = v.bounds(.two).?;
        try t.expect(second.y == @as(usize, if (w < 21) 2 else 1));
        try t.expect(second.x == if (w < 21) 2 else 2 + w / 2);
        try t.expect(v.hit(second.x, second.y) == .two);
        try t.expectEqual(@as(usize, if (w < 21) 2 else 3), window.end);
    }
    const narrow = canvas.view(.{ .w = 20, .h = 4 });
    _ = v.handle(&m, tab);
    _ = v.handle(&m, tab);
    try v.tryDraw(&m, narrow, root, null);
    try t.expect(v.focused() == .four and v.bounds(.two) == null);
    try t.expect(v.handle(&m, alt('s')).activated == .two);
    try v.tryDraw(&m, narrow, root, null);
    try t.expect(v.focused() == .two and v.bounds(.two).?.y == 2);
    try t.expect(v.handle(&m, mouse(2, 2, .left)).activated == .two);
    _ = v.handle(&m, back);
    try t.expect(v.focused() == .one);
}

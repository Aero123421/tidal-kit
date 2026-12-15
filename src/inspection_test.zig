const std = @import("std");
const t = std.testing;
const core = @import("core.zig");
const view = @import("view.zig");
const inspection = @import("inspection.zig");
const V = view.UI(enum(u16) { first = 42, second = 11, last = 999 });

test "inspection distinguishes clipping by text, padding and hidden tracks" {
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    var recorder = inspection.Recorder(8){};
    const sink = recorder.sink();
    var v = V{ .inspector = sink };
    var model = struct {}{};
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 6, .h = 3 });
    const root = V.column(.{}, &.{
        V.text("青い山!"), V.text("青い山").padding(1, 0), V.button(.first, "Save"), V.button(.second, "No"),
    });
    try v.tryDraw(&model, c, root, null);
    const items = sink.records();
    try t.expectEqual(5, items.len);
    try t.expect(items[1].reason == .text and items[1].text_cells == 7);
    try t.expect(items[2].reason == .padding and items[2].text_cells == 6);
    try t.expectEqual(3, items[2].content.x);
    try t.expect(items[3].focused and items[3].clip.?.x == 2);
    try t.expect(items[4].reason == .track and items[4].clip == null);
    try t.expect(sink.hit(3, 3) == sink.find("first") and sink.pick(2, 1) == 1);
    try t.expect(sink.parent(1) == 0 and sink.firstChild(0) == 1 and sink.nextSibling(2) == 3);
}

test "inspection reports active tracks, reflow, final style, disabled and zero-size regions" {
    const sys = @import("design.zig").System{ .styles = .{ .title = .{ .fg = 0x123456 } } };
    var grid = try core.Grid.init(t.allocator, 40, 4);
    defer grid.deinit();
    var recorder = inspection.Recorder(8){};
    const sink = recorder.sink();
    var v = V{ .inspector = sink, .system = &sys };
    var model = struct {}{};
    const root = V.row(.{ .stack_below = 40, .gap = 1, .tracks = &.{ .{ .min = 12 }, .{ .min = 6 } } }, &.{
        V.text("Title").semantic(.title).alignText(.right), V.button(.last, "Save").disabled(true),
    });
    const c = grid.canvas();
    try v.tryDraw(&model, c, root, null);
    const wide = sink.records();
    try t.expect(wide[0].axis == .horizontal and !wide[0].stacked);
    try t.expect(wide[1].spec.?.min == 12 and wide[1].part == .title);
    try t.expect(wide[1].style.?.eql(sys.style(.title, .{})));
    const x = wide[2].outer.x;
    try t.expect(wide[2].disabled and sink.pick(x, 0) == 2 and sink.hit(x, 0) == null);
    try v.tryDraw(&model, c.view(.{ .w = 39, .h = 4 }), root, null);
    const narrow = sink.records();
    try t.expect(narrow[0].axis == .vertical and narrow[0].stacked and narrow[0].stack_below == 40);
    try t.expect(narrow[1].spec == null and narrow[1].track.?.fixed == 1);
    try t.expect(narrow[2].content.y == 2 and sink.stats.disabled == 1);
    try v.tryDraw(&model, c.view(.{}), V.button(.last, "Save"), null);
    try t.expect(sink.stats.generation == 3 and sink.stats.clipped == 1);
    try t.expect(sink.records()[0].reason == .empty and sink.hit(0, 0) == null);
}

test "inspection replaces reveal measurement and never replays a custom painter" {
    const Probe = struct {
        calls: usize = 0,
        fn paint(self: *@This(), _: core.Canvas, _: @import("widgets.zig").Theme, _: bool) void {
            self.calls += 1;
        }
    };
    var grid = try core.Grid.init(t.allocator, 20, 1);
    defer grid.deinit();
    var recorder = inspection.Recorder(3){};
    const sink = recorder.sink();
    var v = V{ .inspector = sink };
    var model = Probe{};
    var scroll = view.Scroll{};
    const root = V.scrollColumn(&scroll, .{}, &.{
        V.button(.first, "First"), V.custom(.second, &model, Probe.paint).fixed(1),
    });
    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(sink.records()[2].offscreen and sink.records()[2].clip == null);
    try t.expect(model.calls == 0 and v.focus(.second));
    try v.tryDraw(&model, grid.canvas(), root, null);
    const items = sink.records();
    try t.expect(model.calls == 1 and items[2].focused and sink.hit(0, 0) == 2);
    try t.expect(items[1].outer.w == 0 and items[1].hidden and items[1].offscreen);
    try t.expect(sink.stats.seen == 3 and sink.stats.offscreen == 1 and sink.stats.generation == 2);
}

test "inspection matches modal hits, held hints and invalidation" {
    var grid = try core.Grid.init(t.allocator, 32, 7);
    defer grid.deinit();
    var recorder = inspection.Recorder(8){};
    const sink = recorder.sink();
    var v = V{ .inspector = sink };
    var model = struct {}{};
    const root = V.hintBar(&.{}, &.{.{ .id = .first, .key = "S", .label = "Save" }});
    const c = grid.canvas();
    try v.tryDraw(&model, c, root, null);
    const b = v.bounds(.first).?;
    _ = v.handle(&model, .{ .mouse = .{ .kind = .press, .x = b.x, .y = b.y, .button = .left } });
    try v.tryDraw(&model, c, root, null);
    const hint = sink.records()[1];
    try t.expect(hint.kind == .hint and hint.parent == 0 and hint.pressed and hint.captured and !hint.focusable);
    const dialog = V.Dialog{ .width = 12, .height = 3, .body = V.button(.last, "Done") };
    try v.tryDraw(&model, c, root, dialog);
    const items = sink.records();
    try t.expect(items[1].blocked and !items[1].captured and !items[1].pressed);
    try t.expect(items[2].parent == null and items[2].scope == 1 and items[2].focused);
    for (0..c.h) |y| for (0..c.w) |x| {
        const expected = v.hit(x, y);
        try t.expectEqual(if (expected) |id| sink.find(@tagName(id)) else null, sink.hit(x, y));
    };
    _ = v.invalidate();
    try t.expect(sink.records().len == 0 and sink.hit(0, 0) == null);
}

test "inspection truncates only diagnostics and clears failed draws" {
    var grid = try core.Grid.init(t.allocator, 10, 2);
    defer grid.deinit();
    var recorder = inspection.Recorder(2){};
    const sink = recorder.sink();
    var v = V{ .inspector = sink };
    var model = struct {}{};
    const c = grid.canvas();
    const root = V.column(.{}, &.{ V.button(.first, "A"), V.button(.second, "B") });
    try v.tryDraw(&model, c, root, null);
    try t.expect(sink.stats.seen == 3 and sink.stats.omitted == 1 and sink.stats.controls == 2);
    try t.expect(sink.find("second") == null and v.hit(0, 1) == .second);
    try t.expectError(error.DuplicateId, v.tryDraw(&model, c, V.column(.{}, &.{ V.button(.first, "A"), V.button(.first, "B") }), null));
    try t.expectEqualStrings("DuplicateId", sink.stats.error_name.?);
    try t.expect(sink.records().len == 0 and sink.find("first") == null);
    var empty = inspection.Recorder(0){};
    v.inspector = empty.sink();
    try v.tryDraw(&model, c, root, null);
    try t.expect(empty.sink().stats.omitted == 3 and v.focused() == .first);
}

test "inspection samples panel heading and picks zero-content padded controls without routing" {
    const sys = @import("design.zig").System{ .styles = .{ .title = .{ .fg = 0x123456 } } };
    var grid = try core.Grid.init(t.allocator, 20, 5);
    defer grid.deinit();
    var recorder = inspection.Recorder(3){};
    const sink = recorder.sink();
    var v = V{ .inspector = sink, .system = &sys };
    var model = struct {}{};
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 12, .h = 3 });
    const root = V.panel("Panel", &.{V.button(.first, "Go").padding(5, 0)});
    try v.tryDraw(&model, c, root, null);
    const items = sink.records();
    try t.expect(items[0].part == .title and items[0].style.?.fg == 0x123456);
    try t.expect(items[1].reason == .padding and items[1].clip == null and items[1].style == null);
    try t.expect(sink.pick(3, 2) == 1 and sink.hit(3, 2) == null and v.hit(3, 2) == null);
}

test "inspection explains compact picker, filter, paste and checked set confirmation" {
    const Picker = @import("picker.zig").Picker;
    const MultiPicker = @import("multi_picker.zig");
    var a: Picker.Storage(3, 8) = .{};
    var b: MultiPicker.Storage(3, 8) = .{};
    const labels = &.{ "海", "Tom", "Toe" };
    var model = struct { first: Picker, last: MultiPicker }{
        .first = try a.init(labels),
        .last = try b.init(labels),
    };
    var grid = try core.Grid.init(t.allocator, 64, 8);
    defer grid.deinit();
    const sys = @import("design.zig").System{};
    var recorder = inspection.Recorder(2){};
    const sink = recorder.sink();
    var v = V{ .inspector = sink, .system = &sys };
    const single = V.picker(.first);
    const screen = grid.canvas().view(.{ .x = 2, .y = 1, .w = 36, .h = 1 });
    try v.tryDraw(&model, screen, single, null);
    const row = sink.records()[0];
    const facts = row.picker.?;
    try t.expectEqual(core.Rect{ .x = 2, .y = 1, .w = 12, .h = 1 }, facts.query);
    try t.expectEqual(core.Rect{ .x = 15, .y = 1, .w = 23, .h = 1 }, facts.results);
    try t.expect(facts.visible() == 1 and facts.count == 3 and facts.selected == 0 and facts.checked == null);
    try t.expect(row.part == .field and row.input_issue == null and row.focused);

    try v.tryDraw(&model, screen.view(.{ .w = 5, .h = 1 }), single, null);
    try t.expect(sink.records()[0].input_issue == .too_small);
    try t.expect(sink.records()[0].part == .marker and sink.records()[0].reason == .minimum);
    try t.expect(sink.records()[0].picker.?.visible() == 0 and sink.stats.clipped == 1);
    try v.tryDraw(&model, grid.canvas().view(.{ .w = 1, .h = 4 }), single, null);
    try t.expect(sink.records()[0].input_issue == .unreadable);
    try t.expect(sink.records()[0].reason == .caption and model.first.confirmable() == null);

    try v.tryDraw(&model, screen, single, null);
    _ = v.handle(&model, .{ .key = .{ .code = .char, .cp = 'T' } });
    try v.tryDraw(&model, screen, single, null);
    try t.expect(sink.records()[0].picker.?.selected == 1 and sink.records()[0].picker.?.count == 2);
    _ = v.handle(&model, .paste_begin);
    try v.tryDraw(&model, screen, single, null);
    try t.expect(sink.records()[0].input_issue == .pending_paste);
    _ = v.handle(&model, .{ .paste_byte = '\r' });
    _ = v.handle(&model, .paste_end);
    try v.tryDraw(&model, screen, single, null);
    try t.expect(sink.records()[0].input_issue == .rejected and sink.records()[0].part == .warning);
    try t.expect(sink.records()[0].picker.?.query.w == 0);
    try t.expectEqualStrings("T", model.first.query());

    const multi = V.picker(.last);
    try v.tryDraw(&model, grid.canvas(), multi, null);
    _ = v.handle(&model, .{ .key = .{ .code = .char, .cp = 'z' } });
    try v.tryDraw(&model, grid.canvas(), multi, null);
    try t.expect(sink.records()[0].input_issue == .no_matches);
    try t.expect(model.last.setChecked(2, true));
    try v.tryDraw(&model, grid.canvas(), multi, null);
    const checked = sink.records()[0];
    try t.expect(checked.kind == .multi_picker and checked.picker.?.checked == 1);
    try t.expect(checked.input_issue == null and checked.picker.?.visible() == 0);
    try t.expect(v.handle(&model, .{ .key = .{ .code = .enter } }).activated == .last);
}

test "inspection only reports a rejected field while the value cannot be submitted" {
    var bytes: [4]u8 = undefined;
    var model = struct { first: view.Field }{ .first = view.Field.init(&bytes) };
    var grid = try core.Grid.init(t.allocator, 32, 4);
    defer grid.deinit();
    var recorder = inspection.Recorder(1){};
    const out = recorder.sink();
    var v = V{ .inspector = out };
    const field = V.field(.first, "Filter");
    v.draw(&model, grid.canvas(), field);
    _ = v.handle(&model, .paste_begin);
    v.draw(&model, grid.canvas(), field);
    try t.expect(out.records()[0].input_issue == .pending_paste);
    for ("abc") |byte| _ = v.handle(&model, .{ .paste_byte = byte });
    _ = v.handle(&model, .paste_end);
    v.draw(&model, grid.canvas(), field);
    try t.expect(out.records()[0].input_issue == .rejected);
    _ = v.handle(&model, .{ .key = .{ .code = .escape } });
    v.draw(&model, grid.canvas(), field);
    try t.expect(out.records()[0].input_issue == null);
}

test "a multiline save reads current input even if the last frame offered Save" {
    const Draft = @import("textarea.zig");
    var model = struct { first: Draft }{ .first = try Draft.init(t.allocator, "a\nb\nc", 5) };
    defer model.first.deinit();
    var grid = try core.Grid.init(t.allocator, 20, 5);
    defer grid.deinit();
    var recorder = inspection.Recorder(3){};
    const sink = recorder.sink();
    var v = V{ .inspector = sink };
    const body = V.textArea(.first);
    const save = V.button(.last, "Save");
    const root = V.column(.{}, &.{ body, save });
    const tab = @import("input.zig").Event{ .key = .{ .code = .tab } };
    const enter = @import("input.zig").Event{ .key = .{ .code = .enter } };

    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(sink.records()[1].input_issue == null);
    try t.expect(v.handle(&model, enter).rejected == .first);
    _ = v.handle(&model, tab);
    // The view still routes the button press. Only the model knows
    // which fields are required to complete this action.
    try t.expect(v.handle(&model, enter).activated == .last);
    try t.expect(model.first.submission() == null);
    const disabled = V.column(.{}, &.{ body, save.disabled(model.first.submission() == null) });
    try v.tryDraw(&model, grid.canvas(), disabled, null);
    try t.expect(sink.records()[1].input_issue == .rejected);
    try t.expect(sink.records()[2].disabled);
    try t.expectEqualStrings("a\nb\nc", model.first.text());
    try t.expect(model.first.acknowledgeRejection());
    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(sink.records()[1].input_issue == null);
    try t.expect(v.focus(.first));
    _ = v.handle(&model, .paste_begin);
    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(sink.records()[1].input_issue == .pending_paste);
    _ = v.handle(&model, .{ .focus = false });
    _ = v.handle(&model, .{ .focus = true });
    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(sink.records()[1].input_issue == .rejected);
    try t.expect(model.first.submission() == null);
}

test "inspection separates a clipped selected caption from an unreadable action" {
    const Selection = @import("widgets.zig").Selection;
    var model = struct { first: Selection = .{ .index = 1 } }{};
    const sys = @import("design.zig").System{};
    var recorder = inspection.Recorder(1){};
    const sink = recorder.sink();
    var ui = V{ .inspector = sink, .system = &sys };
    var grid = try core.Grid.init(t.allocator, 64, 8);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 50, .h = 6 });
    const labels = &.{ "請求書作成", "請求書履歴", "設定" };
    const tabs = V.tabs(.first, labels);
    const enter = @import("input.zig").Event{ .key = .{ .code = .enter } };
    try ui.tryDraw(&model, c.view(.{ .w = 16, .h = 1 }), tabs, null);
    const tab = sink.records()[0];
    const item = tab.selection.?;
    try t.expectEqual(1, item.index);
    try t.expectEqual(3, item.count);
    try t.expectEqual(core.Rect{ .x = 10, .y = 1, .w = 8, .h = 1 }, item.slot);
    try t.expect(tab.text_cells == 10 and tab.textWidth() == 8 and tab.reason == .text);
    try t.expect(tab.input_issue == null and tab.style.?.attrs.reverse);
    try t.expect(ui.handle(&model, enter).activated == .first);
    try ui.tryDraw(&model, c.view(.{ .w = 24, .h = 1 }), tabs, null);
    try t.expect(sink.records()[0].textWidth() == 12 and sink.stats.clipped == 0);

    try ui.tryDraw(&model, c.view(.{ .w = 1, .h = 1 }), tabs, null);
    const tiny = sink.records()[0];
    try t.expect(tiny.textWidth() == 1 and tiny.reason == .caption and tiny.input_issue == .unreadable);
    try t.expect(ui.handle(&model, enter).rejected == .first);
    model.first.first = 0;
    const list = V.list(.first, labels).padding(1, 0).disabled(true);
    try ui.tryDraw(&model, c.view(.{ .w = 9, .h = 2 }), list, null);
    const row = sink.records()[0];
    try t.expectEqual(core.Rect{ .x = 3, .y = 2, .w = 6, .h = 1 }, row.selection.?.slot);
    try t.expect(row.disabled and !row.focused and row.style.?.attrs.underline);
    try t.expect(row.text_cells == 10 and row.textWidth() == 5 and row.reason == .text);
    try t.expectEqual(2, row.sample_x);
    try t.expectEqual(1, row.sample_y);
    try ui.tryDraw(&model, c, V.list(.first, &.{}), null);
    const empty = sink.records()[0];
    try t.expect(empty.selection == null and empty.text_cells == null and empty.input_issue == .no_matches);
}

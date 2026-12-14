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

const std = @import("std");
const t = std.testing;
const core = @import("core.zig");
const inspection = @import("inspection.zig");
const Viewer = inspection.Viewer;
const input = @import("input.zig");
const snapshot = @import("snapshot.zig");

fn key(v: *Viewer, code: input.Code) void {
    _ = v.event(.{ .key = .{ .code = code } });
}
fn char(v: *Viewer, cp: u21) void {
    _ = v.event(.{ .key = .{ .code = .char, .cp = cp } });
}
fn mouse(v: *Viewer, x: usize, y: usize, button: input.MouseButton) void {
    _ = v.event(.{ .mouse = .{ .x = x, .y = y, .kind = .press, .button = button } });
}

fn contents(grid: *const core.Grid, buf: []u8) []const u8 {
    const len = snapshot.copy(grid, buf);
    return buf[0..len];
}

test "capture outlives its source, keeps style, and never mutates on narrow or wide redraw" {
    var v = blk: {
        var grid = try core.Grid.init(t.allocator, 40, 8);
        defer grid.deinit();
        const area = grid.canvas().view(.{ .x = 2, .y = 2, .w = 36, .h = 4 });
        _ = area.text(0, 0, "a界é👩‍💻", .{ .fg = 0x123abc, .bg = 0x110033, .attrs = .{ .reverse = true } });
        break :blk try Viewer.capture(t.allocator, area, null);
    };
    defer v.deinit();
    var target = try core.Grid.init(t.allocator, 96, 24);
    defer target.deinit();
    var buf: [8192]u8 = undefined;
    const c = target.canvas();
    key(&v, .right);
    try t.expectEqual(@as(usize, 3), v.x);
    v.draw(c);
    try t.expectEqual(@as(u21, '界'), v.cell().cp);
    try t.expect(v.cell().style.attrs.reverse);
    try t.expect(!c.get(1, 0).style.attrs.reverse);
    try t.expect(!c.get(2, 0).style.attrs.reverse);
    try t.expect(std.mem.indexOf(u8, contents(&target, &buf), "#123ABC") != null);
    key(&v, .right);
    try t.expectEqual(@as(usize, 5), v.x);
    key(&v, .right);
    try t.expectEqualStrings("👩‍💻", snapshot.cellText(v.cell(), buf[0..40]));
    key(&v, .left);
    try t.expectEqualStrings("é", snapshot.cellText(v.cell(), buf[0..40]));
    mouse(&v, 2, 0, .left);
    try t.expectEqual(@as(usize, 3), v.x);
    key(&v, .down);
    try t.expectEqual(@as(usize, 4), v.x);
    key(&v, .up);
    try t.expectEqual(@as(usize, 3), v.x);
    for (0..97) |width| {
        for (0..18) |height| {
            const view = c.view(.{ .w = width, .h = height });
            v.draw(view);
            key(&v, .tab);
            v.draw(view);
            key(&v, .end);
            v.draw(view);
            key(&v, .escape);
            try t.expect(!v.details);
        }
    }
    try t.expectEqual(@as(usize, 3), v.x);
    try t.expectEqual(@as(u21, '界'), v.cell().cp);
    try t.expect(v.cell().style.attrs.reverse);
    try t.expectEqual(.quit, v.event(.{ .key = .{ .code = .escape } }));
}

test "custom records distinguish name allocation, pointer receiver, and keyboard focus" {
    var original = try core.Grid.init(t.allocator, 56, 16);
    defer original.deinit();
    const name = "station-hourly-observations-2025-09-14-corrected-latitudes.csv";
    const row = original.canvas().view(.{ .y = 5, .w = 56, .h = 1 });
    const measured = @import("workspace.zig").paintRow(row, .{}, .{
        .label = name,
        .meta = "8.4 KiB",
        .state = .{ .selected = true },
    });
    var recorder = inspection.Recorder(8){};
    const s = recorder.sink();
    s.reset(true);
    _ = s.note(.field, "filter", .{ .w = 56, .h = 1 }, .{ .focused = true, .focusable = true });
    const owner = s.note(.list, "files", .{ .y = 1, .w = 56, .h = 14 }, .{ .pointer = true });
    const child = s.note(.label, null, measured.label, .{
        .parent = owner,
        .part = .body,
        .text_cells = measured.label_cells,
    });
    const empty = s.note(.label, null, .{}, .{ .parent = owner });
    try t.expectEqual(@as(usize, 2), s.stats.clipped);
    try t.expectEqual(owner, s.hit(23, 5));
    var v = try Viewer.capture(t.allocator, original.canvas(), s);
    defer v.deinit();
    // Mutating either source after capture has no effect on the viewer.
    original.canvas().clear(.{});
    s.reset(true);
    _ = s.note(.button, "unrelated", .{ .w = 56, .h = 16 }, .{ .pointer = true });
    try t.expectEqualStrings("filter", v.selection().?.id.?);
    char(&v, ']');
    try t.expectEqual(child, v.selected);
    try t.expectEqual(@as(usize, 1), v.x);
    try t.expectEqual(@as(usize, 5), v.y);
    var grid = try core.Grid.init(t.allocator, 96, 24);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(c);
    mouse(&v, 23, 5, .left);
    try t.expectEqual(child, v.selected);
    try t.expectEqual(owner, v.metadata.hit(v.x, v.y));
    try t.expectEqual(@as(u21, '…'), v.cell().cp);
    v.draw(c);
    var buf: [8192]u8 = undefined;
    const view = contents(&grid, &buf);
    for ([_][]const u8{ "62 cells in 45", "Text clipped", "Pointer       files", "Focus         filter", "U+2026", "56×16" }) |needle|
        try t.expect(std.mem.indexOf(u8, view, needle) != null);
    char(&v, ']');
    try t.expectEqual(empty, v.selected);
    try t.expectEqual(@as(usize, 23), v.x);
    char(&v, '[');
    try t.expectEqual(child, v.selected);
    char(&v, 'p');
    try t.expectEqual(owner, v.selected);
    char(&v, 'p');
    try t.expectEqual(owner, v.selected);
    try t.expectEqual(@as(usize, 1), v.x);
}

test "viewer scrolls without replaying input or losing position across size changes" {
    var grid = try core.Grid.init(t.allocator, 96, 24);
    defer grid.deinit();
    const frame = grid.canvas().view(.{ .w = 56, .h = 16 });
    _ = frame.text(54, 15, "海", .{});
    var v = try Viewer.capture(t.allocator, frame, null);
    defer v.deinit();
    const screen = grid.canvas().view(.{ .x = 2, .y = 1, .w = 36, .h = 8 });
    v.selectAt(55, 15);
    v.draw(screen);
    try t.expectEqual(@as(usize, 54), v.x);
    try t.expectEqual(@as(usize, 20), v.origin_x);
    try t.expectEqual(@as(usize, 10), v.origin_y);
    try t.expectEqual(@as(u21, '海'), screen.get(34, 5).cp);
    try t.expectEqual(@as(u21, 0), screen.get(35, 5).cp);
    key(&v, .tab);
    v.draw(screen.view(.{ .w = 36, .h = 4 }));
    try t.expect(v.details and v.viewport.w == 0);
    const top = v.detail_top;
    mouse(&v, 4, 2, .wheel_down);
    try t.expect(v.detail_top > top);
    key(&v, .escape);
    v.draw(screen);
    try t.expect(!v.details and v.cell().cp == '海');
    // A logical key before a wheel in the same input batch may move
    // outside the viewport drawn on the previous frame.
    key(&v, .home);
    mouse(&v, 4, 2, .wheel_left);
    v.draw(screen);
    try t.expectEqual(@as(usize, 0), v.x);
    const y = v.y;
    _ = v.event(.{ .focus = false });
    key(&v, .up);
    mouse(&v, 4, 2, .left);
    try t.expectEqual(y, v.y);
    _ = v.event(.{ .focus = true });
    for ([_]input.Event{ .paste_begin, .{ .paste_byte = ']' }, .paste_end }) |e|
        try t.expectEqual(.ignore, v.event(e));
    v.draw(grid.canvas());
    try t.expectEqual(@as(usize, 0), v.origin_y);
    try t.expectEqual(@as(usize, 56), v.viewport.w);
    try t.expectEqual(@as(usize, 15), v.y);
}

test "custom recording truncates predictably and refuses invalid parents" {
    var recorder = inspection.Recorder(2){};
    const s = recorder.sink();
    const rect: core.Rect = .{ .w = 40, .h = 2 };
    const parent = s.note(.list, "list", rect, .{ .pointer = true });
    _ = s.note(.label, null, rect, .{ .parent = parent });
    try t.expectEqual(parent, s.hit(0, 0));
    try t.expect(s.note(.button, "more", rect, .{ .pointer = true }) == null);
    try t.expect(s.hit(0, 0) == null and s.records().len == 2 and s.stats.omitted == 1);
    s.reset(true);
    try t.expect(s.note(.label, null, rect, .{ .parent = 4 }) == null);
    try t.expect(s.note(.label, null, rect, .{}) == null);
    try t.expect(s.records().len == 0 and s.stats.omitted == 2);
    s.reset(true);
    try t.expectEqual(@as(?usize, 0), s.note(.label, null, rect, .{}));
}

fn tryCapture(a: std.mem.Allocator, c: core.Canvas, s: *const inspection.Sink) !void {
    var v = try Viewer.capture(a, c, s);
    defer v.deinit();
}

test "empty and pending picture captures fail cleanly, including allocation failure" {
    var grid = try core.Grid.init(t.allocator, 8, 3);
    defer grid.deinit();
    const c = grid.canvas();
    var recorder = inspection.Recorder(1){};
    const s = recorder.sink();
    _ = s.note(.label, null, c.bounds(), .{});
    try t.expectError(error.EmptyFrame, Viewer.capture(t.allocator, c.view(.{}), s));
    try t.checkAllAllocationFailures(t.allocator, tryCapture, .{ c, s });
    grid.cells[0].style.attrs._pad = 1;
    try t.expectError(error.PendingImage, Viewer.capture(t.allocator, c, null));
}

test "viewer shows all code points, and a key meant for the app explains how to return" {
    var grid = try core.Grid.init(t.allocator, 88, 23);
    defer grid.deinit();
    const frame = grid.canvas().view(.{ .w = 16, .h = 4 });
    _ = frame.text(0, 0, "👩‍💻", .{});
    var v = try Viewer.capture(t.allocator, frame, null);
    defer v.deinit();
    const c = grid.canvas();
    v.draw(c);
    var buf: [8192]u8 = undefined;
    const text = contents(&grid, &buf);
    for ([_][]const u8{ "Frozen 16×4", "U+1F469", "U+200D", "U+1F4BB" }) |cp|
        try t.expect(std.mem.indexOf(u8, text, cp) != null);
    key(&v, .enter);
    v.draw(c);
    try t.expect(std.mem.indexOf(u8, contents(&grid, &buf), "Esc to return to app") != null);
    char(&v, 'q');
    try t.expect(v.x == 0 and v.y == 0 and v.cell().cp == '👩');
    key(&v, .right);
    v.draw(c);
    try t.expect(v.x == 2 and std.mem.indexOf(u8, contents(&grid, &buf), "Esc to return") == null);
}

test "disjoint custom content to the left is hidden without an invalid sample offset" {
    var recorder = inspection.Recorder(2){};
    const sink = recorder.sink();
    _ = sink.note(.button, "cancel", .{ .x = 8, .y = 9, .w = 10, .h = 2 }, .{
        .content = .{ .x = 1, .w = 3, .h = 1 },
        .pointer = true,
    });
    try t.expect(sink.records()[0].hidden and sink.hit(8, 9) == null);
    try t.expect(sink.stats.clipped == 1);
}

test "viewer opens on the selected tab and compares the label with its own slot" {
    var v = blk: {
        const V = @import("view.zig").UI(enum { account });
        var model = struct { account: @import("widgets.zig").Selection = .{ .index = 1 } }{};
        var recorder = inspection.Recorder(1){};
        const sink = recorder.sink();
        var ui = V{ .inspector = sink };
        var grid = try core.Grid.init(t.allocator, 24, 5);
        defer grid.deinit();
        const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 16, .h = 1 });
        const tabs = V.tabs(.account, &.{ "請求書作成", "請求書履歴", "設定" });
        try ui.tryDraw(&model, c, tabs, null);
        break :blk try Viewer.capture(t.allocator, c, sink);
    };
    defer v.deinit();
    try t.expectEqual(10, v.x);
    try t.expectEqual(1, v.y);
    try t.expectEqual(@as(u21, '請'), v.cell().cp);
    var buf: [8192]u8 = undefined;
    var target = try core.Grid.init(t.allocator, 24, 9);
    defer target.deinit();
    v.draw(target.canvas());
    try t.expect(std.mem.indexOf(u8, contents(&target, &buf), "Frozen  2/3  10 in 8") != null);
    key(&v, .tab);
    v.draw(target.canvas());
    const text = contents(&target, &buf);
    try t.expect(std.mem.indexOf(u8, text, "Selected   2/3") != null);
    try t.expect(std.mem.indexOf(u8, text, "Clipped    10 in 8") != null);
    try t.expect(std.mem.indexOf(u8, text, "Slot       10,1  8×1") != null);
    try t.expect(std.mem.indexOf(u8, text, "label not visible") == null);
}

test "frozen contrast follows the composed cell through selection, wide hits and reversal" {
    var source = try core.Grid.init(t.allocator, 32, 2);
    defer source.deinit();
    const c = source.canvas();
    _ = c.text(0, 0, "海", .{ .fg = 0xb094c0, .bg = 0x071b27 });
    _ = c.text(0, 1, "海", .{ .fg = 0xb094c0, .bg = 0x071b27 });
    // Blend after drawing the text. The final background is #133748.
    c.view(.{ .y = 1, .w = 2, .h = 1 }).restyle(.{ .bg = 0x1f5369, .opacity = 0.5, .add = .{ .reverse = true, .dim = true } });
    var v = try Viewer.capture(t.allocator, c, null);
    defer v.deinit();
    c.clear(.{});

    var out = try core.Grid.init(t.allocator, 96, 19);
    defer out.deinit();
    var buf: [16384]u8 = undefined;
    v.draw(out.canvas());
    try t.expect(std.mem.indexOf(u8, contents(&out, &buf), "Contrast      RGB 6.56  256 5.61") != null);
    key(&v, .down);
    for (0..2) |x| {
        mouse(&v, x, 1, .left);
        v.draw(out.canvas());
        try t.expectEqual(@as(usize, 0), v.x);
        try t.expectEqual(@as(u32, 0x133748), v.cell().style.bg);
        const text = contents(&out, &buf);
        for ([_][]const u8{ "Contrast      RGB 4.70  256 4.34", "dim reverse", "U+6D77" }) |needle|
            try t.expect(std.mem.indexOf(u8, text, needle) != null);
    }
}

test "the frozen contrast readout keeps both full ratios reachable on narrow screens" {
    var source = try core.Grid.init(t.allocator, 60, 2);
    defer source.deinit();
    source.canvas().clear(.{ .fg = 0xffffff, .bg = 0 });
    var v = try Viewer.capture(t.allocator, source.canvas(), null);
    defer v.deinit();
    key(&v, .tab);
    try t.expect(v.details);
    var buf: [8192]u8 = undefined;
    for (9..48) |w| {
        var grid = try core.Grid.init(t.allocator, w, if (w == 36) 8 else 6);
        defer grid.deinit();
        key(&v, .home);
        const label_gap: []const u8 = switch (w) {
            15...21 => " ratio ",
            22...31 => " ratio  ",
            32...33 => " ratio     ",
            else => " ",
        };
        var rgb_buf: [32]u8 = undefined;
        var indexed_buf: [32]u8 = undefined;
        const rgb = try std.fmt.bufPrint(&rgb_buf, "RGB{s}21.00", .{label_gap});
        const indexed = try std.fmt.bufPrint(&indexed_buf, "256{s}21.00", .{label_gap});
        var seen_rgb = false;
        var seen_indexed = false;
        for (0..32) |_| {
            v.draw(grid.canvas());
            const text = contents(&grid, &buf);
            seen_rgb = seen_rgb or std.mem.indexOf(u8, text, rgb) != null;
            seen_indexed = seen_indexed or std.mem.indexOf(u8, text, indexed) != null;
            if (v.detail_top == v.detail_limit) break;
            key(&v, .down);
        }
        try t.expect(seen_rgb and seen_indexed);
    }
}

//! Search the actual Sheet controller. No terminal and no worker thread
//! are needed to reproduce the selection and submission boundaries.
const std = @import("std");
const ui = @import("tidal");
const View = @import("sheet_view.zig");
const Table = @import("sheet_table.zig");
const Worker = @import("sheet_worker.zig");
const t = std.testing;
const Cell = ui.DataGrid.Cell;
const stops =
    \\stop,Mon,Tue,access
    \\Port,10,11,Level access
    \\River,36,15,"Use ""Blue"" gate"
    \\Hill,22,21,Gate closes at 18:00
    \\South,44,40,二丁目の入口
    \\North,8,3,Use the ramp to the right of the main entrance
;

test "find and inspect a clipped note, then recover the original range and active endpoint" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .name = "stops.csv", .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 36, 8, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("gC4:B1\r");
    _ = screen.step(0);
    const cursor = v.grid.cursor;
    const anchor = v.grid.anchor;
    const scroll = v.grid.scroll;
    try t.expectEqual(Cell{ .row = 0, .column = 1 }, cursor);
    try t.expectEqual(Cell{ .row = 3, .column = 2 }, anchor);
    const stats = table.stats(v.grid.selection());
    screen.feed("/entrance\r\r");
    try t.expect(v.mode == .results and !v.accepted and !screen.finished());
    try t.expectEqual(Cell{ .row = 4, .column = 3 }, v.grid.cursor);
    for ([_]usize{ 36, 24, 96 }) |w| {
        try screen.resize(w, if (w == 24) 6 else 8);
        _ = screen.step(0);
        try screen.expectContains("entrance");
        try screen.expectContains("D5");
        try screen.expectContains("1/1");
        try t.expect(v.search.shown and !v.export_visible);
    }
    screen.feed(" ");
    _ = screen.step(0);
    try t.expect(v.mode == .details);
    try screen.expectContains("main entrance");
    _ = screen.press(.tab);
    _ = screen.step(0);
    try t.expect(v.raw);
    _ = screen.press(.escape);
    _ = screen.step(0);
    try t.expect(v.mode == .results);
    try screen.resize(36, 8);
    _ = screen.step(0);
    _ = screen.press(.escape);
    screen.feed("\r");
    try t.expect(v.mode == .grid and !v.accepted and !screen.finished());
    _ = screen.step(0);
    try t.expectEqual(cursor, v.grid.cursor);
    try t.expectEqual(anchor, v.grid.anchor);
    try t.expectEqualDeep(scroll, v.grid.scroll);
    try t.expectEqualDeep(stats, table.stats(v.grid.selection()));
}

test "n and N wrap by visible cell, repeated finds preserve one return point" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{});
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 65, 14, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06GaTe\r");
    _ = screen.step(0);
    try t.expectEqual(2, v.search.hits.?.count);
    try t.expectEqual(Cell{ .row = 1, .column = 3 }, v.grid.cursor);
    for ("nnNN", [_]usize{ 2, 1, 2, 1 }) |key, row| {
        screen.feed(&.{key});
        _ = screen.step(0);
        try t.expectEqual(Cell{ .row = row, .column = 3 }, v.grid.cursor);
    }
    screen.feed("/");
    _ = screen.step(0);
    try t.expectEqualStrings("GaTe", v.search.field.selected());
    screen.feed("入口\r");
    _ = screen.step(0);
    try t.expectEqual(Cell{ .row = 3, .column = 3 }, v.grid.cursor);
    try screen.expectContains("入口");
    screen.feed("/Mon\r");
    _ = screen.step(0);
    try t.expect(v.mode == .find and v.search.hits == null);
    try screen.expectContains("No matches");
    _ = screen.press(.escape);
    try t.expectEqual(Cell{}, v.grid.cursor);
    try t.expect(v.search.origin == null);
}

test "a query must be complete and acknowledged, then selected and painted before external export" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 96, 12, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("/\r");
    _ = screen.step(0);
    try t.expect(v.mode == .find and v.search.hits == null);
    screen.feed("gat");
    screen.paste("e\n");
    screen.feed("\r\r");
    _ = screen.step(0);
    try t.expect(v.mode == .find and v.search.field.rejected);
    try t.expectEqualStrings("gat", v.search.field.value());
    screen.feed("e\r\r");
    try t.expect(v.mode == .results and !v.search.shown);
    try t.expect(!screen.finished() and !v.accepted);
    try screen.resize(2, 2);
    _ = screen.step(0);
    screen.feed("\r\r");
    try t.expect(v.mode == .results and !v.search.shown);
    try screen.resize(96, 12);
    _ = screen.step(0);
    try t.expect(v.search.shown and !v.export_visible);
    // The next candidate has to be painted too.
    screen.feed("n\r\r");
    try t.expect(v.mode == .results and !v.search.shown);
    _ = screen.step(0);
    screen.feed("\r\r");
    try t.expect(v.mode == .grid and v.search.hits == null);
    try t.expect(!screen.finished() and !v.accepted);
    try screen.resize(18, 4);
    _ = screen.step(0);
    screen.feed("\r");
    try t.expect(!v.export_visible and !v.accepted and !screen.finished());
    try screen.resize(96, 12);
    _ = screen.step(0);
    try screen.expectContains("Enter Export");
    try t.expect(v.export_visible);
    _ = screen.press(.enter);
    try t.expect(v.accepted and screen.finished());
    try t.expectEqual(Cell{ .row = 2, .column = 3 }, v.grid.cursor);
}

test "a lost paste cannot submit the previous query across focus loss" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 80, 12, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("/gate");
    _ = screen.step(0);
    _ = screen.dispatch(.paste_begin);
    _ = screen.dispatch(.{ .paste_byte = 'a' });
    _ = screen.dispatch(.{ .focus = false });
    _ = screen.step(0);
    try t.expect(screen.textCursor() == null);
    _ = screen.dispatch(.{ .paste_byte = 'b' });
    _ = screen.dispatch(.paste_end);
    _ = screen.dispatch(.{ .focus = true });
    _ = screen.step(0);
    try t.expectEqualStrings("gate", v.search.field.value());
    screen.feed("\r");
    try t.expect(v.mode == .find and !v.accepted);
    _ = screen.press(.escape);
    screen.feed("/qg/");
    try t.expectEqualStrings("qg/", v.search.field.value());
    try t.expect(!screen.finished());
}

test "results follow a sorted record and never search the raw CSV spelling" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{});
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 86, 10, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("gC3\r");
    _ = screen.step(0);
    screen.feed("s");
    _ = screen.step(0);
    screen.feed("/entrance\r");
    _ = screen.step(0);
    try t.expectEqual(Cell{ .row = 0, .column = 3 }, v.grid.cursor);
    try t.expectEqual(5, v.table.order.source(v.grid.cursor.row));
    try screen.expectContains("D1");
    try screen.expectContains("record 6");
    screen.feed("/\"\"Blue\"\"\r");
    _ = screen.step(0);
    try t.expect(v.mode == .find and v.search.hits == null);
    try screen.expectContains("No matches");
    _ = screen.press(.escape);
    screen.feed("/\"Blue\"\r");
    _ = screen.step(0);
    try t.expect(v.mode == .results);
    try t.expectEqual(2, v.table.order.source(v.grid.cursor.row));
    screen.feed(" ");
    _ = screen.step(0);
    try screen.expectContains("Use \"Blue\" gate");
    _ = screen.press(.tab);
    _ = screen.step(0);
    try screen.expectContains("Use \"\"Blue\"\" gate");
    _ = screen.press(.escape);
    _ = screen.step(0);
    screen.feed("r");
    _ = screen.step(0);
    try t.expect(v.mode == .grid and v.grid.sort == null and v.search.hits == null);
    try t.expectEqual(1, v.grid.cursor.row);
}

test "a cancelled or failed search cannot replace a newer result or unlock Enter" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var wake = try ui.Waker.init();
    defer wake.deinit();
    var worker = Worker.init(t.allocator, &table.data, true, &wake);
    defer worker.deinit();
    var v = try View.init(t.allocator, &table, &storage, &worker, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 96, 12, .{ .focused_input = true });
    defer screen.deinit();
    const live = struct {
        fn check(_: void) bool {
            return false;
        }
    }.check;
    _ = screen.step(0);
    screen.feed("gB1:C4\r");
    _ = screen.step(0);
    const start = v.grid.selection();
    screen.feed("/gate\r\r");
    _ = screen.step(0);
    try t.expect(v.mode == .searching and v.pending != null and !v.accepted);
    const delayed = try v.pending.?.run(t.allocator, &table.data, true, {}, live);
    _ = screen.press(.escape);
    screen.feed("\r");
    try t.expect(v.pending == null and !v.accepted);
    try t.expectEqualDeep(start, v.grid.selection());
    _ = screen.step(0);
    screen.feed("/entrance\r");
    const active = v.pending.?;
    try t.expect(active.id != delayed.request.id);
    try worker.job.sender.send(delayed);
    try t.expect(screen.wake() == .redraw);
    try t.expect(v.mode == .searching and v.pending.?.id == active.id);
    try t.expect(v.search.hits == null);
    _ = screen.step(0);
    const result = try active.run(t.allocator, &table.data, true, {}, live);
    try worker.job.sender.send(result);
    _ = screen.wake();
    screen.feed("\r\r");
    try t.expect(!v.accepted and v.mode == .results and !screen.finished());
    _ = screen.step(0);
    try screen.expectContains("entrance");
    try t.expectEqual(Cell{ .row = 4, .column = 3 }, v.grid.cursor);
    screen.feed("/gate\r");
    const failing = v.pending.?;
    v.receive(.{ .request = failing, .failure = error.OutOfMemory });
    _ = screen.step(0);
    try t.expect(v.mode == .find and v.pending == null);
    try t.expectEqualDeep(start, v.grid.selection());
    try screen.expectContains("Search failed");
    try t.expectEqualStrings("gate", v.search.field.value());
    _ = screen.press(.escape);
    screen.feed("\r");
    try t.expect(!v.accepted and !screen.finished());
}

test "the last line of a long decoded field opens at its match" {
    const input = "page,note\nA,\"" ++ ("0123456789" ** 6530) ++ "\r\n最後の段落と入口\"";
    var table = try Table.init(t.allocator, input, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("/入口\r");
    _ = screen.step(0);
    try t.expect(v.mode == .results and v.search.shown);
    screen.feed(" ");
    _ = screen.step(0);
    try screen.expectContains("入口");
    try t.expect(v.scroll.first > 1000);
    try screen.resize(24, 6);
    _ = screen.step(0);
    try screen.expectContains("入口");
    _ = screen.press(.tab);
    _ = screen.step(0);
    try t.expectEqual(0, v.scroll.first);
    _ = screen.press(.tab);
    _ = screen.step(0);
    try screen.expectContains("入口");
    _ = screen.press(.escape);
    _ = screen.step(0);
    _ = screen.press(.escape);
    try t.expectEqual(Cell{}, v.grid.cursor);
    try t.expect(!v.accepted and !screen.finished());
}

test "an ignored event keeps the match and Esc still returns to the range" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true, .area = try Table.parseArea("B1:C3") });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 86, 10, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    const range = v.grid.selection();
    screen.feed("/Port\r");
    _ = screen.step(0);
    try t.expectEqual(Cell{}, v.grid.cursor);
    _ = screen.press(.left);
    _ = screen.dispatch(.{ .key = .{ .code = .up, .mods = .{ .ctrl = true } } });
    screen.click(5, 0);
    screen.click(5, 7);
    for ([_]ui.input.MouseKind{ .press, .release }) |kind| {
        _ = screen.dispatch(.{ .mouse = .{ .kind = kind, .button = .right, .x = 9, .y = 2 } });
    }
    try t.expect(v.mode == .results and v.search.hits != null);
    try screen.resize(86, 1);
    _ = screen.step(0);
    screen.click(9, 0);
    try t.expect(v.mode == .results);
    try t.expectEqual(Cell{}, v.grid.cursor);
    _ = screen.press(.escape);
    try t.expectEqualDeep(range, v.grid.selection());
    try t.expect(!screen.finished() and !v.accepted);
}

test "clickable search actions and a selection drag cross exactly one mode boundary" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 120, 12, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.clickId(&v.footer, .find);
    _ = screen.step(0);
    screen.feed("gate\r");
    _ = screen.step(0);
    try screen.clickId(&v.footer, .next);
    _ = screen.step(0);
    try t.expectEqual(2, v.grid.cursor.row);
    try screen.clickId(&v.footer, .previous);
    _ = screen.step(0);
    try screen.clickId(&v.footer, .inspect);
    _ = screen.step(0);
    try screen.expectContains("Blue");
    try screen.clickId(&v.footer, .back);
    _ = screen.step(0);
    try t.expect(v.mode == .results);
    const f = v.grid.window.frame(v.grid.serial);
    const start = f.cell(0, 1).?;
    const end = f.cell(3, 2).?;
    _ = screen.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = start.x, .y = start.y } });
    try t.expect(v.mode == .grid and v.grid.dragging());
    for ([_]ui.input.MouseKind{ .move, .release }) |kind| {
        _ = screen.dispatch(.{ .mouse = .{ .kind = kind, .button = .left, .x = end.x, .y = end.y } });
    }
    try t.expect(!v.grid.dragging() and v.search.hits == null);
    try t.expectEqual(Cell{ .column = 1 }, v.grid.anchor);
    try t.expectEqual(Cell{ .row = 3, .column = 2 }, v.grid.cursor);
    screen.feed("\r");
    try t.expect(!screen.finished() and !v.accepted);
    _ = screen.step(0);
    try screen.expectContains("sum 199.00");
    try screen.clickId(&v.footer, .enter);
    try t.expect(screen.finished() and v.accepted);
}

test "a missing result and a rejected edit stay distinct when the footer collapses" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 32, 5, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("/nowhere\r");
    for ([_][2]usize{ .{ 24, 6 }, .{ 20, 4 }, .{ 18, 3 }, .{ 14, 2 }, .{ 10, 1 } }) |size| {
        try screen.resize(size[0], size[1]);
        _ = screen.step(0);
        try screen.expectContains("No matches");
        try t.expectEqualStrings("nowhere", v.search.field.value());
        try t.expect(!v.search.shown and !v.export_visible and !v.accepted);
    }
    screen.paste("x\n");
    for ([_][2]usize{ .{ 8, 1 }, .{ 14, 3 }, .{ 24, 4 }, .{ 36, 9 }, .{ 80, 11 } }) |size| {
        try screen.resize(size[0], size[1]);
        _ = screen.step(0);
        const message: []const u8 = if (size[0] < 36) "Rejected" else "Edit rejected. Retry";
        try screen.expectContains(message);
        try t.expectEqualStrings("nowhere", v.search.field.value());
    }
    _ = screen.press(.escape);
    try t.expect(v.mode == .grid and !screen.finished());
}

test "a decoded detail stays readable when the preview text or row index cannot allocate" {
    for (0..2) |fail_index| {
        var table = try Table.init(t.allocator, stops, ',', true, null);
        defer table.deinit();
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = fail_index });
        defer table.data.allocator = t.allocator;
        var storage = View.Storage{};
        var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
        defer v.deinit();
        var screen = try ui.testing.init(t.allocator, &v, 36, 8, .{});
        defer screen.deinit();
        _ = screen.step(0);
        screen.feed("/blue\r");
        _ = screen.step(0);
        try t.expect(v.mode == .results and v.search.shown);
        table.data.allocator = failing.allocator();
        screen.feed(" ");
        _ = screen.step(0);
        try t.expect(failing.has_induced_failure);
        try screen.expectContains("Use \"Blue\" gate");
        try t.expect(!v.export_visible and !v.accepted);
        _ = screen.press(.escape);
        try t.expect(v.mode == .results);
        _ = screen.press(.escape);
        try t.expect(v.mode == .grid and !screen.finished());
    }
}

test "result help describes selection only and returns to the exact match" {
    var table = try Table.init(t.allocator, stops, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 24, 6, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("/gate\rn");
    for ([_]usize{ 24, 36, 56, 96 }) |w| {
        try screen.resize(w, if (w == 24) 6 else 16);
        _ = screen.step(0);
        try screen.expectContains("2/2");
        try screen.expectContains("?");
        try screen.clickId(&v.footer, .help);
        _ = screen.step(0);
        try t.expect(v.mode == .help and !v.export_visible and !v.search.shown);
        try screen.expectContains("Select this cell");
        try screen.expectContains("Read full cell");
        _ = screen.press(.escape);
        screen.feed("\r");
        _ = screen.step(0);
        try t.expect(v.mode == .results and !v.accepted and v.search.shown);
        try screen.expectContains("2/2");
    }
    _ = screen.press(.f1);
    _ = screen.step(0);
    try t.expect(v.mode == .help);
    _ = screen.press(.escape);
    _ = screen.press(.escape);
    try t.expect(v.mode == .grid and !screen.finished());
    try t.expectEqual(Cell{}, v.grid.cursor);
}

test "a long match keeps its cells before the heading and source record" {
    const needle = "012345678901234567890123456789012345";
    var table = try Table.init(t.allocator, "a_long_heading\nleft " ++ needle ++ " right", ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 44, 8, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("/" ++ needle ++ "\r");
    for (44..91) |width| {
        try screen.resize(width, 8);
        _ = screen.step(0);
        const c = screen.renderer.grid.canvas();
        var highlighted: usize = 0;
        for (0..width) |x| highlighted += @intFromBool(c.get(x, 6).style.attrs.underline);
        try t.expectEqual(needle.len, highlighted);
        try t.expect(v.search.shown and !v.export_visible);
    }
    try screen.expectContains("record 2");
}

//! Drive the actual controller and painter with no terminal or wall clock.
const std = @import("std");
const ui = @import("tidal");
const View = @import("sheet_view.zig");
const Table = @import("sheet_table.zig");
const sun = @import("sheet_sun.zig");
const paint = @import("sheet_paint.zig");
const t = std.testing;

test "range prompt rejects a partial paste and needs a new frame before output" {
    var table = try Table.init(t.allocator, "a,b,c\n1,2,3\n4,5,6\n7,8,9", ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 70, 9, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("gB2");
    _ = screen.step(0);
    try t.expectEqual(8, screen.textCursor().?.y);
    screen.paste(":A1\n");
    _ = screen.press(.enter);
    try t.expect(v.mode == .location and v.prompt.rejected);
    try t.expectEqual(ui.DataGrid.Cell{}, v.grid.cursor);
    _ = screen.press(.escape);
    screen.feed("g");
    screen.paste("C3:B2");
    screen.feed("\r\r");
    try t.expect(!screen.finished() and !v.accepted);
    _ = screen.step(0);
    try t.expect(screen.textCursor() == null);
    try screen.expectContains("C3:B2");
    try screen.expectContains("sum 28.00");
    try t.expect(screen.step(1000) == null);
    _ = screen.press(.enter);
    try t.expect(screen.finished() and v.accepted);
    var tmp: [32]u8 = undefined;
    var out = std.io.fixedBufferStream(&tmp);
    try table.write(v.grid.selection(), out.writer());
    try t.expectEqualStrings("5,6\n8,9\n", out.getWritten());
}

test "short prompts keep errors through movement and preview controls without changing the field" {
    var table = try Table.init(t.allocator, "id,note\n1,\"東\r\n京\t45\"\n", ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{});
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 40, 5, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("東↵京⇥45");
    screen.feed("gZ999\r");
    _ = screen.press(.left);
    _ = screen.step(0);
    try screen.expectContains("Outside this table");
    screen.feed("\x15B1\r");
    _ = screen.step(0);
    try screen.expectContains("record 2   東↵京⇥45");
    try t.expectEqualStrings("東\r\n京\t45", table.value(0, 1, &storage.cell).?);
}

test "header-only input offers column controls without advertising row actions" {
    var table = try Table.init(t.allocator, "name,val\n", ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{});
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 57, 16, .{});
    defer screen.deinit();
    for ([_]usize{ 57, 27, 96, 16 }) |w| {
        try screen.resize(w, 16);
        _ = screen.step(0);
        try screen.expectContains("Header only");
        try screen.expectContains("? help");
        if (w >= 27) try screen.expectContains("+/- width");
        const text = try screen.text(t.allocator);
        defer t.allocator.free(text);
        for ([_][]const u8{ "Enter", "Shift range", "g go to" }) |hint|
            try t.expect(std.mem.indexOf(u8, text, hint) == null);
        v.options.emit = !v.options.emit;
    }
    _ = screen.press(.right);
    const old = v.grid.width(1).?;
    screen.feed("+g\r");
    try t.expectEqual(old + 1, v.grid.width(1).?);
    try t.expect(v.mode == .grid and !screen.finished());
}

test "superseded sorts release their orders and the current result follows the live cursor" {
    const Worker = @import("sheet_worker.zig");
    var table = try Table.init(t.allocator, "id,amount\nb,8\na,10\nc,9", ',', true, null);
    defer table.deinit();
    var wake = try ui.Waker.init();
    defer wake.deinit();
    var worker = Worker.init(t.allocator, &table.data, true, &wake);
    defer worker.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, &worker, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 42, 12, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("s");
    const a = v.pending.?;
    _ = screen.step(0);
    try screen.expectContains("Esc cancels");
    try screen.expectContains("+/- width");
    screen.feed("\x1b[Cs\x1b[B\r");
    const b = v.pending.?;
    try t.expect(!v.accepted and !screen.finished());
    try t.expect(a.id != b.id and b.sort.?.column == 1);
    const noop = struct {
        fn check(_: void) bool {
            return false;
        }
    }.check;
    for ([_]Worker.Request{ a, b }) |req| {
        const order = try Table.Order.build(t.allocator, &table.data, true, req.sort, {}, noop);
        v.receive(.{ .request = req, .order = order });
        try t.expectEqual(2, table.order.source(v.grid.cursor.row));
        try t.expectEqual(req.id == a.id, v.pending != null);
    }
    try t.expectEqual(2, v.grid.cursor.row);
    screen.click(1, 2);
    screen.feed("\r");
    try t.expect(!v.accepted and !screen.finished());
    _ = screen.step(0);
    try screen.expectContains("B3");
    screen.feed("s");
    try t.expect(v.pending.?.sort.?.descending);
    _ = screen.press(.escape);
    try t.expect(v.pending == null and !screen.finished());
    _ = screen.step(0);
    try screen.expectContains("Sort cancelled");
}

test "cell inspector and help preserve the range through a resize and never trigger Enter" {
    var table = try Table.init(t.allocator, "item,qty\n\"one\"\"line\n二行目\",4\n", ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{});
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 48, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\r");
    _ = screen.step(0);
    try screen.expectContains("one\"line");
    try screen.expectContains("二行目");
    _ = screen.press(.tab);
    _ = screen.step(0);
    try screen.expectContains("\"one\"\"line");
    try screen.resize(1, 1);
    _ = screen.step(0);
    _ = screen.press(.end);
    _ = screen.step(0);
    try t.expect(v.scroll.first > 0);
    _ = screen.press(.escape);
    _ = screen.step(0);
    screen.feed("\x1b[1;2C?");
    _ = screen.step(0);
    try t.expect(v.mode == .help);
    try screen.resize(64, 18);
    _ = screen.step(0);
    try screen.expectContains("Sheet controls");
    screen.feed("\r\r");
    _ = screen.step(0);
    try t.expect(v.mode == .grid and !screen.finished());
    try t.expectEqual(2, v.grid.selection().column_end);
}

test "all daylight values have legible ink in true color and indexed mode" {
    for ([_]ui.renderer.Mode{ .rgb, .indexed }) |mode| {
        for (0..241) |i| {
            const bg = paint.heat(@as(f32, @floatFromInt(i)) / 10);
            const fg = ui.color.ink(bg, 0x020510, 0xffffff, mode);
            try t.expect(ui.color.contrastRatio(bg, fg, mode).? >= 4.5);
        }
    }
}

test "daylight fits whole month labels, retains the active cell and restores identical output" {
    const source = try sun.generate(t.allocator, ',');
    defer t.allocator.free(source);
    var table = try Table.init(t.allocator, source, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .sample = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const original = try screen.text(t.allocator);
    defer t.allocator.free(original);
    try screen.expectContains("Reykjavík");
    try screen.expectContains("solar noon");
    try screen.expectContains("E3");
    for ([_]usize{ 1, 2, 3, 4, 5, 6, 16, 23, 24 }) |h| {
        for (1..111) |w| {
            try screen.resize(w, h);
            _ = screen.step(0);
            const cursor = v.grid.cursor;
            const f = v.grid.window.frame(v.grid.serial);
            const active = f.cell(cursor.row, cursor.column).?;
            try t.expect(active.x + active.w <= w and active.y < h);
            try t.expect(screen.renderer.canvas().get(active.x, active.y).style.attrs.reverse);
            if (h == 4 and w == 16) try screen.expectContains("E3  Hours q quit");
            if (h == 2 and w == 4) try screen.expectContains("E3 q");
            if (w >= 24) {
                for (f.spans) |s| {
                    if (s.column != 0) try t.expect(s.width >= 4);
                }
            }
        }
    }
    try screen.resize(96, 24);
    _ = screen.step(0);
    try screen.expectText(original);
    screen.feed("\x1b[1;2C\x1b[1;2B");
    _ = screen.step(0);
    try screen.expectContains("E3:F4");
    try screen.expectContains("mean 15.95");
    try screen.resize(35, 9);
    _ = screen.step(0);
    try screen.expectContains("Stockholm  15 May  16h 44m");
    try screen.expectContains("E3:F4   4 cells   sum 63.80");
    try screen.resize(51, 9);
    _ = screen.step(0);
    try screen.expectContains("sum 63.80  mean 15.95");
}

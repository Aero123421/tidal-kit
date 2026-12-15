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
    try screen.expectContains("Unknown column Z");
    screen.feed("\x15B1:ZZ2\r");
    for ([_]usize{ 36, 56 }) |w| {
        try screen.resize(w, 8);
        _ = screen.step(0);
        try screen.expectContains("Unknown column ZZ");
        try screen.expectContains("Go to  B1:ZZ2");
    }
    screen.feed("\x15B999\r");
    _ = screen.step(0);
    try screen.expectContains("Use rows 1 to ");
    try screen.expectContains("Go to  B999");
    screen.feed("\x15B1\r");
    _ = screen.step(0);
    try screen.expectContains("B1  note  東↵京⇥45");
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
        try screen.expectContains("? Help");
        if (w >= 27) try screen.expectContains("+/- Width");
        const text = try screen.text(t.allocator);
        defer t.allocator.free(text);
        for ([_][]const u8{ "Enter", "Shift Range", "g Go to" }) |hint|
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
    var screen = try ui.testing.init(t.allocator, &v, 42, 12, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("s");
    const a = v.pending.?;
    _ = screen.step(0);
    try screen.expectContains("Esc cancels");
    try screen.expectContains("+/- Width");
    screen.feed("\x1b[Cs\x1b[B\r");
    const b = v.pending.?;
    try t.expect(!v.accepted and !screen.finished());
    try t.expect(a.id != b.id and b.sort.?.column == 1);
    const noop = struct {
        fn check(_: void) bool {
            return false;
        }
    }.check;
    // A result can arrive in the background. Keep its record stable
    // until the user returns, even if keys arrive during the sort.
    screen.feed("\x1b[O\x1b[A");
    for ([_]Worker.Request{ a, b }) |req| {
        const order = try Table.Order.build(t.allocator, &table.data, true, req.sort, {}, noop);
        try worker.job.sender.send(.{ .request = req, .order = order });
        try t.expect(screen.wake() == .redraw);
        try t.expectEqual(2, table.order.source(v.grid.cursor.row));
        try t.expectEqual(req.id == a.id, v.pending != null);
    }
    try t.expectEqual(2, v.grid.cursor.row);
    screen.feed("\x1b[I");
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
            if (h == 4 and w == 16) try screen.expectContains("E3  Hours q Quit");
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
    const full = try screen.text(t.allocator);
    defer t.allocator.free(full);
    const last = std.mem.indexOf(u8, full, "McMurdo").?;
    const summary = std.mem.indexOf(u8, full, "sum 63.80").?;
    try t.expectEqual(1, std.mem.count(u8, full[last..summary], "\n"));
    try screen.resize(35, 9);
    _ = screen.step(0);
    try screen.expectContains("E3:F4   4 cells   4 numbers");
    try screen.expectContains("sum 63.80  mean 15.95");
    try screen.resize(51, 9);
    _ = screen.step(0);
    try screen.expectContains("sum 63.80  mean 15.95");
}

fn mouse(kind: ui.input.MouseKind, x: usize, y: usize) ui.input.Event {
    return .{ .mouse = .{ .kind = kind, .button = .left, .x = x, .y = y } };
}

fn hintX(screen: anytype, word: []const u8) !usize {
    const bytes = try screen.text(t.allocator);
    defer t.allocator.free(bytes);
    const footer = bytes[(std.mem.lastIndexOfScalar(u8, bytes, '\n') orelse return error.MissingFooter) + 1 ..];
    const pos = std.mem.indexOf(u8, footer, word) orelse return error.MissingAction;
    return ui.width(footer[0..pos]);
}

test "footer activates on matching release only and cancels stale export targets" {
    var table = try Table.init(t.allocator, "a,b\n1,2\n3,4", ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true, .area = try Table.parseArea("A1:B2") });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 96, 12, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const x = try hintX(&screen, "Export");
    const y = 11;
    const before = v.grid.selection();
    _ = screen.dispatch(mouse(.press, x, y));
    _ = screen.step(0);
    try t.expect(!screen.finished() and !v.accepted and v.footer.pressed() == .enter);
    _ = screen.dispatch(mouse(.move, x, y - 3));
    _ = screen.dispatch(mouse(.release, x, y - 3));
    _ = screen.dispatch(mouse(.press, x, y));
    _ = screen.dispatch(.{ .focus = false });
    _ = screen.dispatch(.{ .focus = true });
    _ = screen.dispatch(mouse(.release, x, y));
    try t.expect(!screen.finished() and !v.accepted);
    _ = screen.dispatch(mouse(.press, x, y));
    try screen.resize(56, 12);
    _ = screen.step(0);
    _ = screen.dispatch(mouse(.release, x, y));
    try t.expect(!screen.finished() and !v.accepted);
    try screen.resize(96, 12);
    _ = screen.step(0);
    _ = screen.dispatch(mouse(.press, x, y));
    screen.feed("?");
    _ = screen.step(0);
    _ = screen.dispatch(mouse(.release, x, y));
    try t.expectEqual(.help, v.mode);
    try screen.expectContains("Export the selection");
    try screen.expectContains("Space              Inspect");
    screen.click(try hintX(&screen, "Close"), y);
    _ = screen.step(0);
    screen.click(try hintX(&screen, "Space"), y);
    _ = screen.step(0);
    try screen.expectContains("B2  Value");
    screen.click(try hintX(&screen, "Raw"), y);
    _ = screen.step(0);
    try t.expect(v.raw);
    screen.click(try hintX(&screen, "Esc"), y);
    _ = screen.step(0);
    try t.expectEqual(before, v.grid.selection());
    try t.expect(!screen.finished() and !v.accepted);
    _ = screen.dispatch(mouse(.press, x, y));
    _ = screen.step(0);
    _ = screen.dispatch(mouse(.release, try hintX(&screen, "Enter"), y));
    try t.expect(screen.finished() and v.accepted);
}

test "real records align numeric values, preserve manual widths and restore the pin" {
    const csv = "item_id,amount,note,time\n01,9,ok,12:01\n102,150,,13:09\n23,40\n44,12," ++ "海" ** 50 ++ ",14:02";
    var table = try Table.init(t.allocator, csv, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .area = try Table.parseArea("C2") });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 56, 10, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("C2  note  (empty)");
    try screen.expectContains("14:02");
    const f = v.grid.window.frame(v.grid.serial);
    try t.expectEqual(4, f.spans.len);
    const numbers = f.cell(0, 1).?;
    const id = f.cell(0, 0).?;
    const c = screen.renderer.canvas();
    try t.expectEqual('9', c.get(numbers.x + numbers.w - 1, numbers.y).cp);
    try t.expectEqual('0', c.get(id.x, id.y).cp);
    _ = screen.press(.down);
    _ = screen.step(0);
    try screen.expectContains("C3  note  (missing)");
    _ = screen.press(.down);
    _ = screen.step(0);
    try screen.expectContains("海海海");
    const mid = v.grid.width(2).?;
    try screen.resize(96, 24);
    _ = screen.step(0);
    try t.expect(v.grid.width(2).? > mid);
    try screen.resize(16, 8);
    _ = screen.step(0);
    try t.expectEqual(0, v.grid.window.frozen);
    try t.expect(v.grid.window.frame(v.grid.serial).cell(3, 2) != null);
    try screen.resize(56, 10);
    _ = screen.step(0);
    try t.expectEqual(1, v.grid.window.frozen);
    try t.expectEqual(mid, v.grid.width(2).?);
    screen.feed("+");
    _ = screen.step(0);
    try screen.resize(96, 24);
    _ = screen.step(0);
    try t.expectEqual(mid + 1, v.grid.width(2).?);
    screen.click(try hintX(&screen, "Sort"), 23);
    _ = screen.step(0);
    try screen.expectContains("note↑");
    try t.expectEqual(mid + 1, v.grid.width(2).?);
    screen.click(try hintX(&screen, "Inspect"), 23);
    _ = screen.step(0);
    try t.expectEqual(.details, v.mode);
    try screen.expectContains("海" ** 20);
}

test "daylight drag retains its geometry until release and never exports over the footer" {
    const source = try sun.generate(t.allocator, ',');
    defer t.allocator.free(source);
    var table = try Table.init(t.allocator, source, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .sample = true, .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const f = v.grid.window.frame(v.grid.serial);
    const start = f.cell(2, 4).?;
    const finish = f.cell(3, 5).?;
    _ = screen.dispatch(mouse(.press, start.x, start.y));
    _ = screen.dispatch(mouse(.move, finish.x, finish.y));
    _ = screen.step(0);
    try t.expect(v.grid.dragging());
    try t.expectEqual(f.bounds, v.grid.published);
    _ = screen.dispatch(mouse(.release, finish.x, finish.y));
    _ = screen.step(0);
    try screen.expectContains("E3:F4");
    try screen.expectContains("mean 15.95");
    const range = v.grid.window.frame(v.grid.serial);
    try t.expect(range.body.h > f.body.h);
    const first = range.cell(2, 4).?;
    const last = range.cell(3, 5).?;
    const c = screen.renderer.canvas();
    try t.expect(c.get(first.x, first.y).style.attrs.underline);
    try t.expect(c.get(last.x, last.y).style.attrs.reverse);
    _ = screen.dispatch(mouse(.press, first.x, first.y));
    _ = screen.step(0);
    _ = screen.dispatch(mouse(.release, try hintX(&screen, "Export"), 23));
    _ = screen.step(0);
    try t.expect(!v.accepted and !screen.finished() and !v.grid.dragging());
}

test "wide ragged CSV retains the active field and selection at tiny sizes" {
    const csv = "item," ** 255 ++ "result\n" ++
        "x," ** 255 ++ "海辺\n" ++
        "x,\n";
    var table = try Table.init(t.allocator, csv, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .area = try Table.parseArea("IV1:IV2") });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const saved = v.grid.selection();
    try screen.expectContains("1 missing");
    for ([_]usize{ 1, 2, 4, 5, 6, 8, 16 }) |h| {
        for ([_]usize{ 1, 2, 3, 4, 16, 23, 24, 35, 36, 37, 56, 79, 80, 96, 172, 200 }) |w| {
            try screen.resize(w, h);
            _ = screen.step(0);
            const active = v.grid.window.frame(v.grid.serial).cell(1, 255).?;
            try t.expect(screen.renderer.canvas().get(active.x, active.y).style.attrs.reverse);
            try t.expectEqual(saved, v.grid.selection());
        }
    }
    _ = screen.press(.escape);
    _ = screen.step(0);
    try screen.expectContains("IV2  result  (missing)");
}

test "daylight inspector identifies the actual city and distinguishes units from raw data" {
    const source = try sun.generate(t.allocator, ',');
    defer t.allocator.free(source);
    var table = try Table.init(t.allocator, source, ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .sample = true, .area = try Table.parseArea("E3:F4") });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed(" ");
    for ([_]usize{ 36, 56, 96, 36 }) |w| {
        try screen.resize(w, 8);
        _ = screen.step(0);
        try screen.expectContains("F4  Stockholm  May");
        try screen.expectContains("16.7 hours");
        try screen.expectContains("Tab Raw");
    }
    _ = screen.press(.tab);
    _ = screen.step(0);
    try screen.expectContains("F4  Stockholm  May  CSV spelling");
    try screen.expectContains("16.7");
    const raw = try screen.text(t.allocator);
    defer t.allocator.free(raw);
    try t.expect(std.mem.indexOf(u8, raw, "hours") == null);
    _ = screen.press(.escape);
    _ = screen.step(0);
    try screen.expectContains("E3:F4");
    screen.feed("gA4\r");
    _ = screen.step(0);
    screen.feed(" ");
    _ = screen.step(0);
    try screen.expectContains("Location");
    try screen.expectContains("Stockholm");
    const city = try screen.text(t.allocator);
    defer t.allocator.free(city);
    try t.expect(std.mem.indexOf(u8, city, "hours") == null);
}

test "inspection follows the original source record across a sort and long Unicode headings" {
    const source = "label,change," ++ "東京" ** 32 ++ "\nname,4,港\nname,1,駅\n";
    const sort = ui.DataGrid.Sort{ .column = 1 };
    var table = try Table.init(t.allocator, source, ',', true, sort);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .area = try Table.parseArea("B1"), .sort = sort });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed(" ");
    _ = screen.step(0);
    try screen.expectContains("B1  Value   change");
    try screen.expectContains("record 3");
    _ = screen.press(.escape);
    _ = screen.step(0);
    _ = screen.press(.right);
    _ = screen.step(0);
    screen.feed(" ");
    for ([_]usize{ 36, 56, 96 }) |width| {
        try screen.resize(width, 8);
        _ = screen.step(0);
        try screen.expectContains("C1  Value   東京");
        try screen.expectContains("…");
        try screen.expectContains("駅");
    }
}

test "a navigation burst cannot pipe a record that has never appeared in the grid" {
    var table = try Table.init(t.allocator, "station\n" ++ ("local\n" ** 30) ++ "terminal\n", ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 70, 9, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try t.expect(v.export_visible and v.grid.cursorBounds() != null);
    _ = screen.press(.end);
    try t.expect(v.grid.cursorBounds() == null);
    _ = screen.press(.enter);
    try t.expect(!screen.finished() and !v.accepted);
    _ = screen.step(0);
    try screen.expectContains("terminal");
    try t.expect(v.grid.cursorBounds() != null);
    _ = screen.press(.enter);
    try t.expect(screen.finished() and v.accepted);
}

//! Exercise the real input and drawing code with deterministic documents.
const std = @import("std");
const ui = @import("tidal");
const Model = @import("log_view.zig");
const data = @import("log_source.zig");
const t = std.testing;

fn load(view: *Model, allocator: std.mem.Allocator) void {
    view.receive(data.Source.demo.load(allocator, .{ .index = view.selected.?, .generation = view.generation }));
}

fn sample(storage: *Model.Storage) !Model {
    return sampleWithAllocator(storage, t.allocator);
}

fn sampleWithAllocator(storage: *Model.Storage, allocator: std.mem.Allocator) !Model {
    var view = try Model.init(storage, data.Source.demo, null);
    load(&view, allocator);
    for (1..3) |i| view.receive(.{ .index = i, .report = data.Source.demo.report(allocator, i) });
    return view;
}

test "compact file hints follow search, filter and pointer selection" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 35, 9, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("F1");
    try screen.expectContains("Ctrl+F Find");
    for ([_][2]usize{ .{ 26, 6 }, .{ 16, 4 } }) |dims| {
        try screen.resize(dims[0], dims[1]);
        for (0..2) |_| {
            _ = screen.step(0);
            try screen.expectContains("Tab");
            try screen.expectContains("Esc");
            try screen.expectContains("F1");
            _ = screen.press(.tab);
        }
    }
    try screen.resize(35, 9);
    _ = screen.step(0);
    screen.feed("\x06S19\r\t");
    _ = screen.step(0);
    try screen.expectContains("Esc Clear");
    _ = screen.press(.escape);
    try t.expect(!screen.finished() and view.hits == null);
    screen.feed("zzzz");
    _ = screen.step(0);
    try screen.expectContains("Ctrl+U Clear");
    _ = screen.press(.enter);
    try t.expect(!screen.finished());
    _ = screen.dispatch(.{ .mouse = .{ .button = .left, .kind = .press, .x = 0, .y = 2 } });
    _ = screen.step(0);
    _ = screen.dispatch(.{ .mouse = .{ .button = .left, .kind = .move, .x = 4, .y = 2 } });
    _ = screen.dispatch(.{ .mouse = .{ .button = .left, .kind = .release, .x = 4, .y = 2 } });
    try t.expectEqualStrings("zzzz", view.picker.editor.selected());
    screen.feed("\x15");
    try t.expectEqual(0, view.selected.?);
}

test "search, edit, rejected paste, cancel and next result do not activate the file" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("L20/43");
    try t.expect(screen.textCursor() != null);
    screen.feed("\x06"); // Ctrl+F
    _ = screen.step(0);
    try t.expectEqual(23, screen.textCursor().?.y);
    screen.paste("s19");
    _ = screen.press(.enter);
    _ = screen.step(0);
    try screen.expectContains("2/6");
    try t.expect(screen.textCursor() == null);
    try t.expectEqual(19, view.list.selected().?);
    screen.feed("n");
    try t.expectEqual(22, view.list.selected().?);
    screen.feed("N");
    try t.expectEqual(19, view.list.selected().?);
    screen.feed("/");
    try t.expectEqualStrings("s19", view.field.editor.selected());
    screen.paste("wrong\nquery");
    _ = screen.press(.enter);
    try t.expect(view.finding and view.field.rejected and !screen.finished());
    try t.expectEqualStrings("s19", view.field.value());
    _ = screen.press(.escape);
    try t.expect(!view.finding and view.hits != null);
    screen.feed("/not-present\r");
    _ = screen.step(0);
    try screen.expectContains("No matches");
    try t.expectEqual(19, view.list.selected().?);
    _ = screen.press(.escape);
    try t.expect(!screen.finished() and view.hits == null);
    _ = screen.press(.enter);
    try t.expect(screen.finished() and view.choice == 0);
}

test "all focused panes, one-row search and help stay usable down to a single cell" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 96, 24, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    const widths = [_]usize{ 1, 2, 3, 4, 5, 7, 11, 12, 16, 18, 22, 24, 26, 30, 34, 36, 42, 48, 51, 54, 57, 61, 62, 63, 71, 80, 96, 127 };
    for (widths) |w| for ([_]usize{ 1, 2, 3, 4, 5, 6, 9, 10, 12, 13, 16, 19, 24 }) |h| {
        try screen.resize(w, h);
        _ = screen.step(0);
        try t.expect(!screen.finished());
        _ = screen.press(.f3);
        _ = screen.step(0);
        try t.expect(view.focus == .lines and view.detail_area.w > 0 and view.detail_area.h > 0);
        _ = screen.press(.f1);
        _ = screen.step(0);
        try t.expect(screen.textCursor() == null);
        try t.expect(screen.renderer.canvas().get(0, 0).cp != ' ' or w >= 38 and h >= 10);
        _ = screen.press(.escape);
        screen.feed("/s19");
        _ = screen.step(0);
        const cursor = screen.textCursor() orelse return error.MissingCaret;
        try t.expect(cursor.x < w and cursor.y == h - 1);
        _ = screen.press(.enter);
        _ = screen.step(0);
        try t.expect(view.hits.?.marks.count() == 6);
        _ = screen.press(.escape);
        _ = screen.press(.tab);
        _ = screen.step(0);
        try t.expect(view.focus == .files and view.files_area.w != 0 and view.files_area.h != 0);
    };
    try t.expect(screen.step(1000) == null);
}

test "marker navigation, histogram clicks, divider reset and return to a file bookmark" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.press(.f3);
    try t.expectEqual(26, view.list.selected().?);
    screen.feed("[");
    try t.expectEqual(19, view.list.selected().?);
    _ = screen.press(.f2);
    try t.expectEqual(22, view.list.selected().?);
    const band = view.plot.band(6).?;
    screen.click(band.x, view.plot.axis + 1);
    try t.expect(view.level == .warnings and view.list.selected() == 6);
    _ = screen.press(.f4);
    _ = screen.press(.right);
    _ = screen.step(0);
    try t.expect(view.split.position != 0);
    _ = screen.press(.enter);
    try t.expect(view.split.position == 0 and !screen.finished());
    _ = screen.press(.escape);
    try t.expectEqual(Model.Focus.lines, view.focus);
    _ = screen.press(.tab);
    _ = screen.press(.down);
    try t.expect(view.pending and view.selected == 1);
    const old = data.Source.demo.load(t.allocator, .{ .index = 1, .generation = view.generation });
    _ = screen.press(.up);
    view.receive(old);
    try t.expect(view.pending and view.document == null and view.selected == 0);
    load(&view, t.allocator);
    try t.expectEqual(6, view.list.selected().?);
}

test "divider drag cannot print a file or survive a modal" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 20, 18, .{});
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.press(.f4);
    _ = screen.step(0);
    try screen.expectContains("↑↓ Resize");
    _ = screen.press(.down);
    try t.expect(view.split.position != 0);

    try screen.resize(57, 19);
    _ = screen.step(0);
    try screen.expectContains("Enter Reset");
    const Case = enum { reset, enter, help, find };
    for ([_]Case{ .reset, .enter, .help, .find }) |case| {
        const y = view.files_area.y + view.files_area.h;
        _ = screen.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = 30, .y = y } });
        _ = screen.dispatch(.{ .mouse = .{ .kind = .move, .button = .left, .x = 30, .y = y + 1 } });
        _ = screen.step(0);
        try t.expect(view.split.dragging() and view.split.position != 0);
        try screen.expectContains(if (case == .reset) "Enter Reset" else "Drag to resize");
        try screen.expectContains("Esc Cancel");
        switch (case) {
            .reset, .enter => _ = screen.press(.enter),
            .help => _ = screen.press(.f1),
            .find => screen.feed("\x06"),
        }
        try t.expect(!screen.finished() and view.choice == null);
        try t.expect(!view.split.dragging() and view.split.position == 0);
        _ = screen.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = 30, .y = y + 1 } });
        if (case == .help) try t.expect(view.help);
        if (case == .find) try t.expect(view.finding);
        if (case != .enter) _ = screen.press(.escape);
        _ = screen.step(0);
    }
}

test "first search frame shows the current pan and widening restores line context" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 32, 15, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\rn");
    _ = screen.step(0);
    try t.expect(view.scroll > 0);
    var buf: [32]u8 = undefined;
    try screen.expectContains(try std.fmt.bufPrint(&buf, "L23 +{d}", .{view.scroll}));
    try screen.expectContains("S18 → S19");
    const narrow = try screen.text(t.allocator);
    defer t.allocator.free(narrow);
    try screen.resize(96, 24);
    _ = screen.step(0);
    try t.expectEqual(0, view.scroll);
    try screen.expectContains("L23/43");
    try screen.expectContains("08:47:01  WARN  Skipped segment S18 → S19");
    try screen.resize(32, 15);
    _ = screen.step(0);
    try screen.expectText(narrow);
}

test "search and pan can address the end of an indexed row beside ordinary lines" {
    const wide = "\x1b[1;33m" ++ "京都\t" ** 3200;
    const input = "top\n" ++ wide ++ "match\x1b[0m found\nshort\n" ++ wide ++ "last\n";
    var storage = Model.Storage{};
    var view = try Model.init(&storage, data.Source.demo, null);
    defer view.deinit();
    const doc = try t.allocator.create(data.Document);
    doc.* = data.Document.init(t.allocator, input, false) catch |err| {
        t.allocator.destroy(doc);
        return err;
    };
    view.receive(.{ .index = 0, .generation = view.generation, .report = doc.report(), .document = doc });
    try t.expectEqual(2, doc.long.len);
    try t.expect(doc.line(2).?.index == null);
    try t.expectEqual(5, doc.line(2).?.widthAtMost(3000));
    view.ansi = true;
    var screen = try ui.testing.init(t.allocator, &view, 96, 13, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06match\r");
    _ = screen.step(0);
    try t.expect(view.scroll > 25000);
    try screen.expectContains("match found");
    try screen.expectContains("last");
    const last = view.scroll;
    _ = screen.press(.left);
    _ = screen.step(0);
    try t.expectEqual(last - 8, view.scroll);
    _ = screen.press(.right);
    _ = screen.press(.right);
    _ = screen.step(0);
    try t.expectEqual(last, view.scroll);
    try screen.resize(32, 7);
    _ = screen.step(0);
    try screen.expectContains("match found");
    _ = screen.press(.down);
    _ = screen.step(0);
    try t.expectEqual(0, view.scroll);
    try screen.expectContains("short");
}

test "a match beyond a narrow viewport remains visible after widening" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 26, 6, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06stops.txt\r");
    _ = screen.step(0);
    try t.expect(view.scroll > 0);
    try screen.expectContains("stops.txt");
    _ = screen.press(.down);
    try t.expectEqual(0, view.scroll);
    try screen.resize(110, 21);
    screen.feed("N");
    _ = screen.step(0);
    try screen.expectContains("stops.txt");
    _ = screen.press(.right);
    try t.expectEqual(0, view.scroll);
}

test "queued searches own their input while the UI changes files or exits" {
    if (@import("builtin").single_threaded) return error.SkipZigTest;
    // Zig 0.14 can fail to unwind Linux pthreads. Keep leak and double-free checks.
    var heap: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
    defer std.debug.assert(heap.deinit() == .ok);
    for ([_]bool{ false, true }) |race| {
        var wake = try ui.Waker.init();
        defer wake.deinit();
        var reader = data.Reader.init(heap.allocator(), data.Source.demo, &wake);
        defer reader.deinit();
        var storage = Model.Storage{};
        // The worker can drop the last reference to the original document.
        var view = try sampleWithAllocator(&storage, heap.allocator());
        defer view.deinit();
        view.reader = &reader;
        if (race) try reader.start();
        var screen = try ui.testing.init(t.allocator, &view, 42, 15, .{});
        defer screen.deinit();
        _ = screen.step(0);
        for (0..48) |_| {
            screen.feed("\x06s19\r");
            try t.expect(view.searching);
        }
        screen.feed("\t\x1b[B"); // leave the searched file
        if (race) {
            var timer = try std.time.Timer.start();
            while (view.pending) {
                if (timer.read() > 3 * std.time.ns_per_s) return error.NoProgress;
                if (view.onWake() == .ignore) std.Thread.yield() catch {};
            }
            // This wake delivered only the document. The next search is
            // waiting for a result, with no marks carried over from file 0.
            try t.expect(view.selected == 1 and view.hits == null and view.searching);
            try t.expectEqualStrings("s19", view.query.value());
            screen.feed("\x06error\r");
            while (view.searching) {
                if (timer.read() > 3 * std.time.ns_per_s) return error.NoProgress;
                if (view.onWake() == .ignore) std.Thread.yield() catch {};
            }
            try t.expectEqual(1, view.hits.?.marks.count());
        }
    }
}

test "narrow search preserves thirteen lines, hit styles, focus and confirmation" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 56, 16, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\r");
    _ = screen.step(0);
    try t.expect(!view.has_divider and view.files_area.h == 0);
    try t.expectEqual(13, view.list.area.h);
    try t.expectEqual(13, view.list.selection.first);
    try screen.expectContains("stop_times.txt:1282");
    try screen.expectContains("Error 1 of 4");
    try screen.expectContains("Find 2/6");
    const c = screen.renderer.canvas();
    const y = view.list.area.y + 6;
    const x = view.list.area.w - 1 - view.text_width;
    const hit = x + "08:47:01  ERROR  Stop ".len;
    try t.expectEqual('S', c.get(hit, y).cp);
    try t.expect(c.get(hit, y).style.attrs.reverse);
    try t.expect(!c.get(hit - 1, y).style.attrs.reverse);
    try t.expect(c.get(x + "08:47:01  Row 1282   06:21   Ferry Road    ".len, y - 1).style.attrs.underline);
    try t.expectEqual(' ', c.get(view.list.area.w - 1, y).cp);
    _ = screen.press(.f4);
    try t.expectEqual(Model.Focus.lines, view.focus);
    _ = screen.press(.tab);
    _ = screen.step(0);
    try t.expect(screen.textCursor() != null and view.detail_area.h == 0);
    try screen.expectContains("Esc Clear");
    _ = screen.press(.tab);
    _ = screen.step(0);
    try t.expect(screen.textCursor() == null);
    try screen.expectContains("Find 2/6");
    try t.expectEqual(19, view.list.selected().?);
    _ = screen.press(.enter);
    try t.expect(screen.finished() and view.choice == 0);
}

test "divider ratios are per orientation and disappear without losing the search" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\r");
    _ = screen.press(.f4);
    _ = screen.press(.right);
    _ = screen.step(0);
    const wide = view.files_area.w;
    try screen.resize(61, 24);
    _ = screen.step(0);
    try t.expectEqual(0, view.split.position);
    _ = screen.press(.down);
    _ = screen.step(0);
    const stacked = view.files_area.h;
    for ([_]usize{ 18, 17, 16 }) |h| {
        try screen.resize(61, h);
        _ = screen.step(0);
        try t.expectEqual(h >= 18, view.has_divider);
        try t.expect(view.list.area.h >= 8);
    }
    try t.expectEqual(Model.Focus.lines, view.focus);
    try screen.resize(62, 16);
    _ = screen.step(0);
    try t.expect(!view.has_divider);
    try screen.expectContains("stop_times.txt:1282");
    try screen.resize(96, 24);
    _ = screen.step(0);
    try t.expectEqual(wide, view.files_area.w);
    try screen.resize(61, 24);
    _ = screen.step(0);
    try t.expectEqual(stacked, view.files_area.h);
    try screen.expectContains("Find 2/6");
}

fn target(view: *const Model, id: Model.Command) !ui.Rect {
    for (view.footer.regions[0..view.footer.len]) |region| {
        if (view.footer.ids[@intCast(region.id)] == id) return region.bounds;
    }
    return error.MissingTarget;
}

test "footer clicks use current actions and require release on the same target" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const print = try target(&view, .enter);
    const down = ui.input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = print.x, .y = print.y } };
    var release = down;
    release.mouse.kind = .release;
    _ = screen.dispatch(down);
    _ = screen.step(0);
    try t.expect(!screen.finished() and view.footer.pressed() == .enter);
    _ = screen.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = 0, .y = 0 } });
    try t.expect(!screen.finished() and view.focus == .files);
    _ = screen.dispatch(down);
    _ = screen.dispatch(.{ .focus = false });
    _ = screen.dispatch(.{ .focus = true });
    _ = screen.step(0);
    _ = screen.dispatch(release);
    try t.expect(!screen.finished());
    _ = screen.dispatch(down);
    _ = screen.press(.f1);
    _ = screen.step(0);
    _ = screen.dispatch(release);
    try t.expect(view.help and !screen.finished());
    const close = try target(&view, .escape);
    screen.click(close.x, close.y);
    _ = screen.step(0);
    try t.expect(!view.help and view.focus == .files);
    const find = try target(&view, .find);
    screen.click(find.x + find.w - 1, find.y);
    _ = screen.step(0);
    try t.expect(view.finding);
    screen.feed("S19");
    _ = screen.step(0);
    const submit = try target(&view, .enter);
    screen.click(submit.x, submit.y);
    _ = screen.step(0);
    try screen.expectContains("Find 2/6");
    const next = try target(&view, .next);
    screen.click(next.x, next.y);
    _ = screen.step(0);
    try screen.expectContains("Find 3/6");
    const clear = try target(&view, .escape);
    screen.click(clear.x, clear.y);
    _ = screen.step(0);
    try t.expect(view.hits == null and view.focus == .lines);
    const confirm = try target(&view, .enter);
    screen.click(confirm.x, confirm.y);
    try t.expect(screen.finished() and view.choice == 0);
}

test "wheel scrolls under the pointer without stealing the filter" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.dispatch(.{ .mouse = .{ .kind = .press, .button = .wheel_down, .x = view.detail_area.x, .y = view.detail_area.y } });
    _ = screen.step(0);
    try t.expect(view.focus == .files and screen.textCursor() != null);
    try t.expectEqual(22, view.list.selected().?);
    screen.feed("q?");
    try t.expectEqualStrings("q?", view.picker.editor.text());
    try t.expect(!screen.finished() and !view.help);
}

test "pending Find follows the selected document until cancelled" {
    var storage = Model.Storage{};
    var view = try Model.init(&storage, data.Source.demo, null);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 56, 16, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\r");
    try t.expect(view.pending and view.searching and view.focus == .lines);
    try t.expectEqualStrings("", view.picker.editor.text());
    load(&view, t.allocator);
    try t.expectEqual(6, view.hits.?.marks.count());
    _ = screen.press(.f5);
    screen.feed("/Ferry\r");
    _ = screen.press(.escape);
    load(&view, t.allocator);
    try t.expect(view.hits == null and !view.searching);
    _ = screen.press(.f5);
    screen.feed("/Road\r\t\x1b[B");
    load(&view, t.allocator);
    try t.expect(view.selected == 1 and view.hits.?.marks.count() == 0 and !view.searching);
    try t.expectEqualStrings("Road", view.query.value());
}

test "automatic split keeps source context while deliberate resizing survives reflow" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 62, 16, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\r");
    for (61..97) |w| {
        try screen.resize(w, 16);
        _ = screen.step(0);
        try t.expectEqual(w >= 79, view.has_divider);
        try t.expect(view.text_width >= 54);
        try t.expectEqual(19, view.list.selected().?);
        try screen.expectContains("stop_times.txt:1282");
        try screen.expectContains("S18 → S19");
    }
    try screen.resize(79, 16);
    _ = screen.step(0);
    const divider = view.files_area.w;
    try t.expectEqual(18, divider);
    _ = screen.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = divider, .y = 3 } });
    _ = screen.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = divider + 8, .y = 3 } });
    _ = screen.step(0);
    try t.expectEqual(26, view.files_area.w);
    // Losing the divider mid-drag must discard the provisional ratio.
    _ = screen.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = 26, .y = 3 } });
    _ = screen.dispatch(.{ .mouse = .{ .kind = .move, .button = .left, .x = 29, .y = 3 } });
    _ = screen.step(0);
    try t.expect(view.split.dragging() and view.files_area.w == 29);
    try screen.resize(78, 16);
    _ = screen.step(0);
    try t.expect(!view.has_divider and !view.split.dragging());
    _ = screen.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = 29, .y = 3 } });
    try screen.resize(79, 16);
    _ = screen.step(0);
    try t.expectEqual(26, view.files_area.w);
    _ = screen.press(.f4);
    _ = screen.press(.enter);
    _ = screen.step(0);
    try t.expectEqual(18, view.files_area.w);
    try t.expect(!screen.finished());
    try screen.expectContains("stop_times.txt:1282");
}

test "compact search labels drive clicks and clearing the filter keeps the search" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19");
    _ = screen.step(0);
    try screen.expectContains("Enter Search");
    try screen.expectContains("Esc Cancel");
    _ = screen.press(.enter);
    _ = screen.step(0);
    try screen.expectContains("2/6 S19 n Next Tab Files Esc Clear");
    for (0..3) |_| _ = screen.press(.right);
    _ = screen.step(0);
    try screen.expectContains("absent from stops.txt");
    const next = try target(&view, .next);
    screen.click(next.x, next.y);
    _ = screen.step(0);
    try screen.expectContains("3/6 S19");
    try screen.expectContains("S18 → S19");
    const tab = try target(&view, .tab);
    screen.click(tab.x, tab.y);
    _ = screen.step(0);
    try screen.expectContains("Find S19");
    try screen.expectContains("Esc Clear search");
    const c = screen.renderer.canvas();
    try t.expect(c.get(0, 2).style.attrs.reverse);
    try t.expect(!c.get(0, 3).style.attrs.reverse);
    try t.expect(c.get(1, 3).style.attrs.underline);
    try t.expectEqual(c.get(0, 1).style.bg, c.get(1, 2).style.bg);
    screen.feed("bu");
    try screen.resize(56, 16);
    _ = screen.step(0);
    try screen.expectContains("Ctrl+U Clear filter");
    try screen.expectContains("Esc Clear search");
    const clear = try target(&view, .clear_filter);
    screen.click(clear.x, clear.y);
    _ = screen.step(0);
    try t.expectEqualStrings("", view.picker.editor.text());
    try t.expectEqualStrings("S19", view.query.value());
    try t.expectEqual(22, view.list.selected().?);
    screen.feed("bu");
    _ = screen.step(0);
    const escape = try target(&view, .escape);
    screen.click(escape.x, escape.y);
    _ = screen.step(0);
    try t.expectEqualStrings("bu", view.picker.editor.text());
    try t.expect(view.query.len == 0 and !screen.finished());
}

test "expanding a filter keeps the second document, search and print target" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 56, 16, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("review");
    try t.expect(view.pending and view.selected == 1);
    load(&view, t.allocator);
    screen.feed("\x06guide\r\t");
    _ = screen.step(0);
    try screen.expectContains("Find guide");
    screen.feed("\x15");
    _ = screen.step(0);
    try t.expect(view.selected == 1 and !view.pending and view.picker.count == 3);
    try t.expectEqualStrings("guide", view.query.value());
    _ = screen.press(.tab);
    _ = screen.step(0);
    try screen.expectContains("Find 1/1");
    try screen.expectContains("broken link: guide.md");
    _ = screen.press(.enter);
    try t.expect(screen.finished() and view.choice == 1);
}

test "reloading repeats Find from the bookmark and replacement results outlive stale messages" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 56, 16, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\rn");
    _ = screen.step(0);
    try screen.expectContains("3/6");
    const selected = view.list.selected().?;
    const generation = view.generation;
    const result = data.Result{ .id = view.search_id, .hits = view.hits };
    view.hits = null; // Simulate a worker which still owns the old result.
    _ = screen.press(.f5);
    _ = screen.step(0);
    try screen.expectContains("Reading…");
    try t.expect(view.hits == null and view.searching);
    load(&view, t.allocator);
    view.receive(.{ .index = 0, .generation = generation, .result = result });
    try t.expectEqual(selected, view.list.selected().?);
    try t.expectEqual(6, view.hits.?.marks.count());
    screen.feed("\t\x1b[B");
    load(&view, t.allocator);
    try t.expectEqual(Model.Focus.files, view.focus);
    try t.expectEqualStrings("S19", view.query.value());
    try t.expectEqual(0, view.hits.?.marks.count());
    try t.expectEqual(2, view.list.selected().?); // No hits. Keep the issue in view.
    _ = screen.press(.up);
    load(&view, t.allocator);
    _ = screen.press(.tab);
    _ = screen.step(0);
    try screen.expectContains("3/6");
    try t.expectEqual(selected, view.list.selected().?);
}

test "the file filter and saved search have separate reset and cancellation paths" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06missing\r\tnothing");
    _ = screen.step(0);
    try t.expect(view.selected == null and !view.searching and view.hits == null);
    try t.expectEqualStrings("missing", view.query.value());
    _ = screen.press(.tab);
    _ = screen.step(0);
    try t.expect(view.footer.bounds(.clear_filter) != null);
    try t.expect(view.footer.bounds(.edit) == null);
    try screen.clickId(&view.footer, .clear_filter);
    try t.expect(view.pending and view.searching);
    _ = screen.press(.escape);
    try t.expect(!view.searching and view.pending and !screen.finished());
    load(&view, t.allocator);
    try t.expect(view.query.len == 0 and view.hits == null);
    screen.feed("\x06S19\r/another");
    _ = screen.press(.escape);
    try t.expectEqualStrings("S19", view.query.value());
    _ = screen.step(0);
    _ = screen.press(.right);
    try t.expect(view.scroll > 0);
    screen.feed("/\x15\r");
    try t.expect(view.query.len == 0 and !screen.finished());
    try t.expectEqual(0, view.scroll);
}

test "a unique hit gives compact footer space to the term and the next action" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 36, 8, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06window\r");
    for (36..97) |w| {
        try screen.resize(w, 8);
        _ = screen.step(0);
        try screen.expectContains("1/1");
        try screen.expectContains("window");
        try screen.expectContains("Tab Files");
        try t.expect(view.footer.bounds(.next) == null and view.footer.bounds(.previous) == null);
        _ = screen.press(.tab);
        _ = screen.step(0);
        try screen.expectContains("Tab Results");
        try screen.expectContains("Esc Clear search");
        _ = screen.press(.tab);
    }
    try screen.resize(36, 8);
    _ = screen.step(0);
    try screen.expectContains("1/1 window");
    _ = screen.press(.down);
    _ = screen.step(0);
    try t.expect(view.footer.bounds(.next) != null);
    try screen.clickId(&view.footer, .next);
    _ = screen.step(0);
    try screen.expectContains("1/1 window");
    screen.feed("/unicode\r");
    try screen.resize(56, 16);
    _ = screen.step(0);
    try screen.expectContains("No matches  unicode");
    try t.expect(view.footer.bounds(.next) == null and view.footer.bounds(.previous) == null);
}

test "pick requires a visible current row, active lines and a completed search" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    view.pick = .{};
    view.focus = .lines;
    var screen = try ui.testing.init(t.allocator, &view, 36, 8, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.press(.enter);
    try t.expect(!screen.finished());
    for ([_][2]usize{ .{ 36, 8 }, .{ 24, 4 }, .{ 79, 18 }, .{ 96, 24 } }) |size| {
        try screen.resize(size[0], size[1]);
        _ = screen.step(0);
        try screen.expectContains("Enter Pick");
        try t.expectEqual(view.list.selected(), view.pick.?.ready);
    }
    screen.feed("\t\r\r"); // Files opens Lines. It cannot also pick.
    try t.expect(!screen.finished() and view.focus == .lines);
    _ = screen.step(0);
    screen.feed("\x1b[B\r");
    try t.expect(!screen.finished());
    _ = screen.step(0);
    screen.feed("/NO_SUCH_MATCH\r");
    _ = screen.step(0);
    try screen.expectContains("No matches");
    try t.expect(view.footer.bounds(.enter) == null);
    _ = screen.press(.enter);
    try t.expect(!screen.finished());
    screen.feed("/S19\r\r");
    try t.expect(!screen.finished());
    _ = screen.step(0);
    screen.feed("n\r");
    try t.expect(!screen.finished());
    const row = view.list.selected().?;
    for ([_][2]usize{ .{ 23, 6 }, .{ 50, 3 }, .{ 1, 1 } }) |size| {
        try screen.resize(size[0], size[1]);
        _ = screen.step(0);
        try t.expect(view.footer.bounds(.enter) == null);
        _ = screen.press(.enter);
        try t.expect(!screen.finished());
    }
    for (24..97) |width| {
        try screen.resize(width, 8);
        _ = screen.step(0);
        try screen.expectContains("Enter Pick");
        try t.expect(view.footer.bounds(.enter) != null);
    }
    try screen.clickId(&view.footer, .enter);
    try t.expect(screen.finished());
    try t.expectEqual(row, view.pick.?.accepted.?);
}

test "a reload retires the pressed Pick button even at the same file and row" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    view.pick = .{};
    view.focus = .lines;
    var screen = try ui.testing.init(t.allocator, &view, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const pick = try target(&view, .enter);
    _ = screen.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = pick.x, .y = pick.y } });
    _ = screen.press(.f5);
    _ = screen.press(.enter);
    try t.expect(!screen.finished() and view.pending);
    load(&view, t.allocator);
    _ = screen.press(.enter);
    try t.expect(!screen.finished());
    _ = screen.step(0);
    _ = screen.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = pick.x, .y = pick.y } });
    try t.expect(!screen.finished());
    _ = screen.dispatch(.{ .focus = false });
    _ = screen.dispatch(.{ .focus = true });
    _ = screen.press(.enter);
    try t.expect(!screen.finished());
    _ = screen.step(0);
    _ = screen.press(.enter);
    try t.expect(screen.finished() and view.pick.?.accepted == 19);
}

test "status preserves the active severity and position while the pane shrinks" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 56, 12, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\r");
    _ = screen.step(0);
    const first = view.list.selection.index;
    for ([_]usize{ 56, 36, 20, 12, 20, 56 }) |width| {
        try screen.resize(width, 12);
        _ = screen.step(0);
        try t.expectEqual(first, view.list.selection.index);
        if (width >= 36) {
            try screen.expectContains("Error 1 of 4");
            try screen.expectContains("4 errors");
        } else {
            try screen.expectContains("E 1/4");
            try screen.expectContains(if (width == 12) "E 4" else "4 errors");
        }
    }
}

test "a search term and the first key never run together" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 36, 8, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\r");
    for (8..129) |width| {
        try screen.resize(width, 8);
        _ = screen.step(0);
        const c = screen.renderer.canvas();
        var first = width;
        for (view.footer.regions[0..view.footer.len]) |r| {
            if (!r.hidden) first = @min(r.bounds.x, first);
        }
        if (first > 0 and first < width) {
            try t.expectEqual(@as(u21, ' '), c.get(first - 1, 7).cp);
        }
    }
}

test "short panes reveal the end of a clipped search result without moving other rows" {
    var storage = Model.Storage{};
    var view = try sample(&storage);
    defer view.deinit();
    var screen = try ui.testing.init(t.allocator, &view, 36, 8, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06S19\r");
    _ = screen.step(0);
    try screen.expectContains("L20 Stop S19 absent from stops.txt");
    try screen.expectContains("08:47:01  ERROR  Stop S19");
    try t.expectEqual(0, view.scroll);
    try screen.resize(96, 24);
    _ = screen.step(0);
    try screen.expectContains("Error 1 of 4");
    try t.expect(view.plot.area.w != 0);
    try screen.resize(36, 8);
    _ = screen.step(0);
    try screen.expectContains("L20 Stop S19 absent from stops.txt");
    _ = screen.press(.down);
    for (0..3) |_| _ = screen.press(.right);
    _ = screen.step(0);
    try t.expectEqual(20, view.list.selected().?);
    try screen.expectContains("stop_times.txt:1282");
    _ = screen.press(.up);
    _ = screen.step(0);
    try t.expectEqual(0, view.scroll);
    try screen.expectContains("L20 Stop S19 absent from stops.txt");
    screen.feed("n");
    _ = screen.step(0);
    try screen.expectContains("S18 → S19");
    _ = screen.press(.escape);
    _ = screen.step(0);
    try screen.expectContains("4 errors");
    screen.feed("\x0608:47:01\r");
    _ = screen.step(0);
    try screen.expectContains("08:47:01");
    try screen.expectContains("4 errors");
}

test "short search context follows display columns through tabs, color and a late CJK hit" {
    const input = "top\n" ++ "京都\t" ** 3200 ++ "停止 \x1b[31m大阪\x1b[0m の時刻表ファイルがありません\nend";
    var storage = Model.Storage{};
    var view = try Model.init(&storage, data.Source.demo, null);
    defer view.deinit();
    const doc = try t.allocator.create(data.Document);
    doc.* = data.Document.init(t.allocator, input, false) catch |err| {
        t.allocator.destroy(doc);
        return err;
    };
    view.receive(.{ .index = 0, .generation = view.generation, .report = doc.report(), .document = doc });
    var screen = try ui.testing.init(t.allocator, &view, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x06大阪\r");
    _ = screen.step(0);
    try t.expect(view.scroll > 25000);
    try screen.expectContains("L2 停止 大阪");
    const start = view.scroll;
    try screen.resize(20, 8);
    _ = screen.step(0);
    try screen.expectContains("大阪");
    try screen.resize(36, 8);
    _ = screen.step(0);
    try t.expectEqual(start, view.scroll);
    try screen.expectContains("L2 停止 大阪");
    _ = screen.press(.escape);
    _ = screen.step(0);
    try t.expectEqual(0, view.scroll);
    try screen.expectContains("0 errors");
}

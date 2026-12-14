//! Exercise the real input and drawing code with deterministic documents.
const std = @import("std");
const ui = @import("tidal");
const Model = @import("log_view.zig");
const data = @import("log_source.zig");
const t = std.testing;

fn load(view: *Model) void {
    view.receive(data.Source.demo.load(t.allocator, .{ .index = view.selected.?, .generation = view.generation }));
}

fn sample(storage: *Model.Storage) !Model {
    var view = try Model.init(storage, data.Source.demo, null);
    load(&view);
    for (1..3) |i| view.receive(.{ .index = i, .report = data.Source.demo.report(t.allocator, i) });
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
    try screen.expectContains("Ctrl+F find");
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
    try screen.expectContains("Esc clear search");
    _ = screen.press(.escape);
    try t.expect(!screen.finished() and view.hits == null);
    screen.feed("zzzz");
    _ = screen.step(0);
    try screen.expectContains("Ctrl+U clear");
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
    load(&view);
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
    try screen.expectContains("↑↓ resize");
    _ = screen.press(.down);
    try t.expect(view.split.position != 0);

    try screen.resize(57, 16);
    _ = screen.step(0);
    try screen.expectContains("Enter reset");
    const Case = enum { reset, enter, help, find };
    for ([_]Case{ .reset, .enter, .help, .find }) |case| {
        const y = view.files_area.y + view.files_area.h;
        _ = screen.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = 30, .y = y } });
        _ = screen.dispatch(.{ .mouse = .{ .kind = .move, .button = .left, .x = 30, .y = y + 1 } });
        _ = screen.step(0);
        try t.expect(view.split.dragging() and view.split.position != 0);
        try screen.expectContains(if (case == .reset) "Enter reset   Esc cancel" else "Drag to resize   Esc cancel");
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
    for ([_]bool{ false, true }) |race| {
        var wake = try ui.Waker.init();
        defer wake.deinit();
        var reader = data.Reader.init(t.allocator, data.Source.demo, &wake);
        defer reader.deinit();
        var storage = Model.Storage{};
        var view = try sample(&storage);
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
            try t.expect(view.selected == 1 and view.hits == null and !view.searching);
            screen.feed("\x06error\r");
            while (view.searching) {
                if (timer.read() > 3 * std.time.ns_per_s) return error.NoProgress;
                if (view.onWake() == .ignore) std.Thread.yield() catch {};
            }
            try t.expectEqual(1, view.hits.?.marks.count());
        }
    }
}

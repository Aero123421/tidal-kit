//! Exercise the closed-loop keyboard, pointer and paint paths on real data.
const std = @import("std");
const t = std.testing;
const ui = @import("tidal");
const Data = @import("timing_data.zig");
const View = @import("timing_view.zig");
const Range = ui.trace.Range;

fn source() !Data {
    var line: usize = 0;
    return Data.parse(t.allocator, @embedFile("session.ms"), Data.default_budget, &line);
}

fn mouse(kind: ui.input.MouseKind, x: usize, dot: u16) ui.input.Event {
    return .{ .mouse = .{ .x = x, .y = 5, .button = .left, .kind = kind, .pixel = .{
        .x = @intCast(9 * x + dot * 4),
        .y = 100,
        .cell_w = 9,
        .cell_h = 20,
    } } };
}

test "rank clicks, keyboard zoom and drag direction use the same source frame numbers" {
    var d = try source();
    defer d.deinit(t.allocator);
    var v = View.init(t.allocator, d, .log, null, "Session");
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("434 frames");
    const rank = v.rank_area;
    screen.click(rank.x + 7, rank.y + 1);
    _ = screen.step(0);
    try screen.expectContains("#129   75.16 ms");
    try screen.expectContains("41.82 ms over budget");
    screen.feed("\x1b[1;2D\x1b[1;2Dz");
    try t.expectEqual(Range{ .first = 126, .end = 129 }, v.window);
    // A click sent before the redraw belongs to the previous list of slow frames.
    screen.click(rank.x, rank.y);
    try t.expectEqual(v.window, v.selection());
    _ = screen.step(0);
    try screen.expectContains("3 frames");
    screen.feed("0\x1b[1;2D");
    try t.expectEqual(Range{ .first = 125, .end = 129 }, v.selection());
    screen.feed("z1");
    try t.expectEqual(Range{ .first = 128, .end = 129 }, v.selection());
    _ = screen.step(0);
    screen.click(v.scale_area.x, v.scale_area.y);
    _ = screen.step(0);
    try screen.expectContains("Linear scale");
    try t.expect(screen.step(10000) == null);
}

test "a dense odd-width pixel gesture previews, cancels on resize or blur and commits exact statistics" {
    var d = try source();
    defer d.deinit(t.allocator);
    const saved = try Data.parseRange("10:20");
    var v = View.init(t.allocator, d, .log, saved, "Inputs");
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 96, 24, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    const a = v.brush.plot.dotAt(32, 20).?;
    const b = v.brush.plot.dotAt(101, 20).?;
    for (0..3) |i| {
        _ = screen.dispatch(mouse(.press, 50, 1));
        _ = screen.dispatch(mouse(.move, 16, 0));
        _ = screen.step(0);
        try t.expect(v.brush.dragging() and v.summary().p95_ms == null);
        try t.expectEqual(Range{ .first = a.first, .end = b.end }, v.selection());
        _ = screen.press(.enter);
        try t.expect(!v.accepted);
        switch (i) {
            0 => {
                try screen.resize(35, 8);
                _ = screen.step(0);
                try screen.resize(96, 24);
            },
            1 => {
                _ = screen.dispatch(.{ .focus = false });
                _ = screen.dispatch(mouse(.release, 16, 0));
                screen.feed("\x1b[<64;20;6M\x1b[F\r");
                try t.expect(!screen.finished() and !v.accepted);
            },
            else => _ = screen.dispatch(mouse(.release, 16, 0)),
        }
        _ = screen.step(0);
        try t.expect(!v.brush.dragging());
        try t.expectEqual(if (i < 2) saved else Range{ .first = a.first, .end = b.end }, v.selection());
        try t.expect(v.summary().p95_ms != null);
        _ = screen.dispatch(.{ .focus = true });
    }
}

test "every shortcut fits at minimum size and closing help never exports hidden data" {
    var d = try source();
    defer d.deinit(t.allocator);
    var v = View.init(t.allocator, d, .log, try Data.parseRange("17:23"), "Small");
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 24, 6, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("?");
    for (@import("timing_paint.zig").shortcuts) |label| {
        _ = screen.step(0);
        try screen.expectContains(label);
        _ = screen.press(.down);
    }
    try screen.expectContains("Esc back");
    try screen.resize(64, 11);
    _ = screen.step(0);
    try screen.expectContains("Shortcuts");
    try t.expectEqual(0, v.help_offset);
    screen.feed("\r\r");
    try t.expect(!screen.finished() and !v.accepted);
    _ = screen.step(0);
    try screen.expectContains("Selected #17–23");
    try screen.resize(23, 5);
    _ = screen.step(0);
    try screen.expectContains("24 × 6 minimum  q quit");
    try screen.resize(16, 4);
    _ = screen.step(0);
    try screen.expectContains("24 × 6 minimum");
    try screen.expectContains("q quit");
    _ = screen.press(.enter);
    try t.expect(!screen.finished());
    try screen.resize(24, 6);
    _ = screen.step(0);
    _ = screen.press(.enter);
    try t.expect(screen.finished() and v.accepted);
}

test "gaps, subnormal values and day-long outliers stay navigable at layout breakpoints" {
    var line: usize = 0;
    var d = try Data.parse(t.allocator, "-\n-\n1e-45\n0\n86400000\n12345.67\n", 1e-45, &line);
    defer d.deinit(t.allocator);
    var v = View.init(t.allocator, d, .linear, null, "長いファイル名.ms");
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 80, 20, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("2 missing");
    for ([_]usize{ 6, 8, 9, 12, 13, 14, 24 }) |h| {
        for ([_]usize{ 24, 25, 37, 38, 39, 48, 50, 64, 87, 88, 96 }) |w| {
            try screen.resize(w, h);
            _ = screen.step(0);
            try screen.expectContains("Timings");
            try screen.expectContains("q quit");
            try screen.expectContains("Enter JSON");
            if (w >= 32) try screen.expectContains("←→ move");
            if (w >= 39) try screen.expectContains("z zoom");
            screen.feed("a\x1b[H\x1b[1;2Cz");
            _ = screen.step(0);
            try t.expectEqual(0, v.summary().count);
            try screen.expectContains("No data");
            screen.feed("0a\x1b[H\x1b[C\x1b[C\x1b[1;2Czl");
            _ = screen.step(0);
            try t.expectEqual(2, v.summary().count);
            try t.expectEqual(0, v.summary().over);
            screen.feed("0a");
            _ = screen.step(0);
        }
    }
}

const std = @import("std");
const t = std.testing;
const Multi = @import("multi_picker.zig");
const core = @import("core.zig");
const input = @import("input.zig");
const unicode = @import("unicode.zig");
const snapshot = @import("snapshot.zig");

const files = [_][]const u8{
    "src/design.zig", "src/picker.zig",                                                                  "src/view.zig", "tests/choose.py",
    "src/picker.zig", "src/inspect/海辺と船着き場/é/🧑🏾‍🤝‍🧑🏻/comparison.zig",
};
const Storage = Multi.Storage(files.len, 48);

fn key(code: input.Code) input.Event {
    return .{ .key = .{ .code = code } };
}

fn press(x: usize, y: usize) input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .button = .left, .kind = .press } };
}

fn typeText(m: *Multi, ascii: []const u8) !void {
    for (ascii) |cp| try t.expectEqual(Multi.Result.changed, m.handle(.{ .key = .{ .code = .char, .cp = cp } }));
}

test "review borrows the index buffer, not the filter, and preserves duplicate identities" {
    var storage = Storage{};
    var m = try storage.init(&files);
    var grid = try core.Grid.init(t.allocator, 40, 5);
    defer grid.deinit();
    const c = grid.canvas();
    try t.expect(m.setChecked(5, true));
    try t.expect(m.setChecked(1, true));
    try t.expect(m.setChecked(4, true));
    try typeText(&m, ".zig");
    _ = m.handle(key(.left));
    for (0..3) |_| _ = m.handle(key(.down));
    m.draw(c, .{});
    const selection = m.picker.selection;
    try t.expect(selection.first != 0 and m.picker.selected().? == 4);
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.f3)));
    m.review_enabled = true;
    try t.expectEqual(Multi.Result.changed, m.handle(key(.f3)));
    try t.expectEqualSlices(usize, &.{ 1, 4, 5 }, m.picker.matches[0..m.picker.count]);
    try t.expectEqual(4, m.picker.selected().?);
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.enter)));
    try t.expectEqual(Multi.Result.ignored, m.handle(press(1, 2)));
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.f2)));
    m.draw(c, .{});
    try t.expectEqual(Multi.Result.changed, m.handle(key(.f2)));
    try t.expectEqual(4, m.picker.selected().?);
    try t.expect(m.isChecked(1) and !m.isChecked(4));
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.tab)));
    try t.expectEqual(Multi.Result.ignored, m.handle(.{ .key = .{ .code = .char, .cp = 't', .mods = .{ .ctrl = true } } }));
    try t.expectEqual(Multi.Result.ignored, m.handle(.{ .key = .{ .code = .up, .mods = .{ .shift = true } } }));
    try t.expectEqual(Multi.Result.changed, m.handle(key(.escape)));
    try t.expectEqualStrings(".zig", m.picker.query());
    try t.expectEqual(3, m.picker.editor.cursor);
    try t.expectEqual(selection, m.picker.selection);
    try t.expectEqualSlices(usize, &.{ 0, 1, 2, 4, 5 }, m.picker.matches[0..m.picker.count]);
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.enter)));
    try t.expectEqual(Multi.Result.ignored, m.handle(press(1, 2)));
    m.draw(c, .{});
    try t.expectEqual(Multi.Result.confirmed, m.handle(key(.enter)));
    var out: [files.len]usize = undefined;
    try t.expectEqualSlices(usize, &.{ 1, 5 }, try m.collect(&out));
}

test "review handles no matches, no checks and same-row undo in a narrow pane" {
    var storage = Storage{};
    var m = try storage.init(&files);
    m.review_enabled = true;
    try typeText(&m, "none");
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.f3)));
    try t.expect(m.setChecked(5, true));
    try t.expect(m.setChecked(2, true));
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    const c = grid.canvas();
    var buf: [1024]u8 = undefined;
    m.draw(c, .{});
    const filtered = buf[0..snapshot.copy(&grid, &buf)];
    try t.expect(std.mem.indexOf(u8, filtered, "2 hidden") != null);
    try t.expect(std.mem.indexOf(u8, filtered, "Enter 2") != null);
    try t.expectEqual(Multi.Result.changed, m.handle(key(.f3)));
    m.draw(c, .{});
    try t.expectEqual(2, m.picker.selected().?);
    try t.expectEqual(Multi.Result.changed, m.handle(press(3, 1)));
    try t.expectEqual(Multi.Result.changed, m.handle(press(3, 2)));
    try t.expectEqual(0, m.total);
    try t.expect(!m.confirmation().canConfirm());
    m.draw(c, .{});
    const empty = buf[0..snapshot.copy(&grid, &buf)];
    try t.expect(std.mem.indexOf(u8, empty, "None checked") != null);
    try t.expect(std.mem.indexOf(u8, empty, "Enter") == null);
    try t.expect(std.mem.indexOf(u8, empty, "Pan") != null);
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.enter)));
    try t.expectEqual(Multi.Result.changed, m.handle(key(.f2)));
    try t.expectEqual(1, m.total);
    try t.expectEqual(Multi.Result.confirmed, m.handle(key(.enter)));
    try t.expect(m.isChecked(5));
    _ = m.handle(key(.f3));
    m.draw(c, .{});
    try t.expect(m.review == null and m.picker.count == 0 and m.visible == 0);
    try t.expectEqual(Multi.Result.cancelled, m.handle(key(.escape)));
}

test "review cannot bypass paste input, blur or a rejected edit" {
    var storage = Storage{};
    var m = try storage.init(&files);
    m.review_enabled = true;
    var grid = try core.Grid.init(t.allocator, 32, 6);
    defer grid.deinit();
    const c = grid.canvas();
    _ = m.handle(key(.tab));
    m.draw(c, .{});
    _ = m.handle(.paste_begin);
    _ = m.handle(.{ .paste_byte = '\t' });
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.f3)));
    try t.expectEqual(Multi.Result.rejected, m.handle(.paste_end));
    try t.expectEqual(Multi.Result.ignored, m.handle(key(.f3)));
    try t.expect(m.review == null);
    _ = m.handle(key(.up));
    _ = m.handle(key(.f3));
    m.draw(c, .{});
    try t.expect(m.review != null);
    _ = m.handle(.paste_begin);
    _ = m.handle(.{ .paste_byte = 'x' });
    try t.expectEqual(Multi.Result.rejected, m.handle(key(.enter)));
    try t.expectEqual(Multi.Result.rejected, m.handle(.{ .focus = false }));
    try t.expectEqual(Multi.Result.rejected, m.handle(.paste_end));
    try t.expectEqual(Multi.Result.rejected, m.handle(key(.f2)));
    _ = m.handle(key(.escape));
    m.draw(c, .{});
    try t.expectEqualStrings("", m.picker.query());
    try t.expectEqual(Multi.Result.rejected, m.handle(key(.enter)));
    try t.expectEqual(1, m.total);
}

test "review follows display glyphs when panning, resizing and moving between rows" {
    var storage = Storage{};
    var m = try storage.init(&files);
    m.review_enabled = true;
    try t.expect(m.setChecked(0, true));
    try t.expect(m.setChecked(5, true));
    var grid = try core.Grid.init(t.allocator, 100, 6);
    defer grid.deinit();
    const c = grid.canvas();
    const label = files[5];
    _ = m.handle(key(.f3));
    _ = m.handle(key(.end));
    for (14..46) |width| {
        const pane = c.view(.{ .w = width, .h = 6 });
        m.draw(pane, .{});
        try t.expect(m.usable);
        var count: usize = 0;
        while (m.handle(key(.right)) == .changed) {
            count += 1;
            try t.expect(count < label.len);
            m.draw(pane, .{});
            const offset = m.review.?.offset;
            try t.expectEqual(offset, unicode.snap(label, offset, false));
        }
        const last = m.review.?;
        try t.expect(last.offset > 0);
        try t.expect(unicode.width(label[last.offset..]) < last.width);
        m.draw(c.view(.{ .w = 12, .h = 6 }), .{});
        try t.expect(!m.usable);
        try t.expectEqual(Multi.Result.ignored, m.handle(key(.enter)));
        try t.expectEqual(Multi.Result.ignored, m.handle(key(.f2)));
        m.draw(pane, .{});
        try t.expectEqual(last.offset, m.review.?.offset);
        while (m.handle(key(.left)) == .changed) m.draw(pane, .{});
        try t.expectEqual(0, m.review.?.offset);
        _ = m.handle(key(.right));
        m.draw(c, .{});
        try t.expect(!m.review.?.clipped and m.review.?.offset == 0);
    }
    m.draw(c.view(.{ .w = 20, .h = 6 }), .{});
    _ = m.handle(key(.right));
    _ = m.handle(key(.home));
    try t.expectEqual(0, m.review.?.offset);
    try t.expectEqual(0, m.picker.selected().?);
    try t.expect(m.setChecked(1, true));
    try t.expect(m.review == null and !m.confirmation().canConfirm());
    m.draw(c, .{});
    try t.expectEqual(3, m.visible);
    _ = m.handle(key(.f3));
    m.reset();
    try t.expect(m.review == null and m.total == 0);
}

test "review toggles only a legible slice, even when the label starts or ends with spaces" {
    const cases = [_]struct { text: []const u8, first: bool, last: bool }{
        .{ .text = "       AB", .first = true, .last = true },
        .{ .text = "      海猫", .first = true, .last = true },
        .{ .text = "        AB", .first = false, .last = true },
        .{ .text = "A         ", .first = true, .last = false },
        .{ .text = "", .first = false, .last = false },
    };
    var grid = try core.Grid.init(t.allocator, 14, 4);
    defer grid.deinit();
    for (cases) |case| {
        var storage = Multi.Storage(1, 8){};
        var m = try storage.init(&.{case.text});
        m.setReviewEnabled(true);
        try t.expect(m.setChecked(0, true));
        _ = m.handle(key(.f3));
        for ([_]bool{ case.first, case.last }) |can_toggle| {
            m.draw(grid.canvas(), .{});
            var buf: [256]u8 = undefined;
            const screen = buf[0..snapshot.copy(&grid, &buf)];
            try t.expectEqual(can_toggle, std.mem.indexOf(u8, screen, "F2") != null);
            if (can_toggle) {
                const glyph = if (std.mem.indexOf(u8, case.text, "海") != null) "海" else "A";
                try t.expect(std.mem.indexOf(u8, screen, glyph) != null);
            } else try t.expect(std.mem.indexOf(u8, screen, "↔") != null);
            try t.expectEqual(can_toggle, m.handle(key(.f2)) == .changed);
            try t.expectEqual(!can_toggle, m.isChecked(0));
            _ = m.handle(press(1, 1));
            try t.expect(m.isChecked(0));
            _ = m.handle(key(.right));
        }
    }
}

test "a modified release cannot leave the review scrollbar captured" {
    var storage = Storage{};
    var m = try storage.init(&files);
    m.setReviewEnabled(true);
    m.toggleMatches();
    _ = m.handle(key(.f3));
    var grid = try core.Grid.init(t.allocator, 20, 6);
    defer grid.deinit();
    m.draw(grid.canvas(), .{});
    _ = m.handle(press(19, 1));
    try t.expect(m.picker.thumb_offset != null);
    _ = m.handle(.{ .mouse = .{ .button = .left, .kind = .release, .x = 19, .y = 1, .mods = .{ .shift = true } } });
    try t.expect(m.picker.thumb_offset == null);
    _ = m.handle(.{ .mouse = .{ .button = .left, .kind = .move, .x = 0, .y = 4 } });
    try t.expectEqual(0, m.picker.selected().?);
}

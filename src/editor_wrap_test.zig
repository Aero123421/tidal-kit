const std = @import("std");
const t = std.testing;
const model = @import("editor.zig");
const Editor = model.Editor;
const Grid = @import("core.zig").Grid;
const motion = @import("input.zig");
const Index = @import("editor_wrap.zig").Index;
const all = std.math.maxInt(usize);

fn rows(source: []const u8, width: usize, mode: model.Wrap, parts: []const []const u8) !void {
    var index = Index{};
    defer index.deinit(t.allocator);
    try index.reserve(t.allocator, source.len);
    const v = index.view(source, width, 4, mode);
    try t.expectEqual(0, v.height(0));
    for (parts, 0..) |part, i| {
        try t.expectEqual(i + 1, v.height(i + 1));
        const row = v.rowAt(i);
        try t.expectEqualStrings(part, source[row.start..row.end]);
        try t.expectEqual(i, v.at(row.start).number);
        try t.expect(row.cells <= width);
        for (0..width) |col| {
            const byte = v.hit(row, col, false);
            try t.expectEqual(i, v.at(byte).number);
            try t.expect(v.column(row, byte) <= col);
        }
    }
    try t.expectEqual(parts.len, v.height(all));
    try t.expectEqual(parts.len - 1, v.rowAt(all).number);
}

test "soft rows keep spaces, indentation, tabs, exact breaks, empty lines and whole clusters" {
    try rows("", 3, .word, &.{""});
    try rows("go now please", 6, .word, &.{ "go ", "now ", "please", "" });
    try rows("abc defg", 6, .glyph, &.{ "abc de", "fg" });
    try rows("\tHello\t  ", 5, .word, &.{ "\tH", "ello\t", "  " });
    try rows("a  b   c", 5, .word, &.{ "a  b ", "  c" });
    try rows("A海\r\n\n한\n", 3, .glyph, &.{ "A海", "", "", "한", "" });
    try rows("Aक्षिB", 3, .word, &.{ "A", "क्षि", "B" });
    try rows("a👩🏻‍❤️‍💋‍👨🏾ｶﾞ\n", 1, .word, &.{ "a", "👩🏻‍❤️‍💋‍👨🏾", "ｶﾞ", "", "" });
}

fn pointer(e: *Editor, kind: motion.MouseKind, x: usize, y: usize) !void {
    try t.expect(e.mouse(.{ .kind = kind, .button = .left, .x = x, .y = y }));
}

test "soft rows map the last presented cells even with a queued wheel or measurement" {
    var g = try Grid.init(t.allocator, 8, 6);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 2, .y = 2, .w = 2, .h = 2 });
    for ([_]?model.Wrap{ null, .glyph, .word, .prose }) |mode| {
        var e = try Editor.init(t.allocator, if (mode == null) "ab\ncd\nef\ngh\nij" else "abcdefghij", .{ .wrap = mode });
        defer e.deinit();
        e.draw(c, .{});
        try t.expectEqual('a', c.get(0, 0).cp);
        try t.expect(e.mouse(.{ .kind = .press, .button = .wheel_down, .x = 2, .y = 2 }));
        _ = e.heightForWidth(7, 8);
        try pointer(&e, .press, 2, 2);
        try t.expectEqual(0, e.selection().start);
        try pointer(&e, .release, 2, 2);
        e.draw(c, .{});
        try t.expectEqual('a', c.get(0, 0).cp);
    }
}

test "diagonal drags scroll by one visual row and an overwide cluster has one hit target" {
    var g = try Grid.init(t.allocator, 8, 6);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 2, .y = 2, .w = 2, .h = 1 });
    var e = try Editor.init(t.allocator, "abcdefghijklmnop", .{ .wrap = .glyph });
    defer e.deinit();
    e.moveTo(.{ .row = 0, .column = 8 }, false);
    e.draw(c, .{});
    try pointer(&e, .press, 2, 2);
    for ("gec", 0..) |first, i| {
        try pointer(&e, .move, 4, 1);
        e.draw(c, .{});
        try t.expectEqual(first, c.get(0, 0).cp);
        try t.expectEqual(7 - i * 2, e.selection().start);
    }
    try pointer(&e, .release, 4, 1);
    try e.reload("👩🏻‍❤️‍💋‍👨🏾Z");
    const small = c.view(.{ .w = 1, .h = 1 });
    e.draw(small, .{});
    try t.expectEqual('…', small.get(0, 0).cp);
    try pointer(&e, .press, 2, 2);
    try pointer(&e, .move, 3, 2);
    try t.expectEqualStrings("👩🏻‍❤️‍💋‍👨🏾", e.selected());
    try e.setWrap(null);
    try t.expect(!e.mouse(.{ .kind = .release, .button = .left, .x = 3, .y = 2 }));
}

test "soft reflow preserves source coordinates through mixed edits, long tabs and undo" {
    const line = "a\tक्षि 🇯🇵e\u{301} か\u{3099} " ** 110;
    const source = line ++ "\r\n" ++ line ++ "\n";
    var e = try Editor.init(t.allocator, source, .{ .wrap = .word });
    defer e.deinit();
    var plain = try Editor.init(t.allocator, source, .{});
    defer plain.deinit();
    var fresh = Index{};
    defer fresh.deinit(t.allocator);
    var prng = std.Random.DefaultPrng.init(317929);
    const random = prng.random();
    const edits = [_][]const u8{ "🪶", " ", "\t", "\u{301}", "A変", "\r\n", "b", "क्" };
    for (0..84) |i| {
        const width: usize = ([_]usize{ 1, 7, 60, 233 })[(i / 7) % 4];
        const mode: model.Wrap = if (i < 28) .word else if (i < 56) .glyph else .prose;
        try e.setWrap(mode);
        const pos = model.Position{ .row = random.uintLessThan(usize, e.lineCount()), .column = random.uintLessThan(usize, 1870) };
        e.moveTo(pos, false);
        plain.moveTo(pos, false);
        try t.expectEqualDeep(plain.selection(), e.selection());
        switch (i % 7) {
            2, 6 => try t.expectEqual(plain.undo(), e.undo()),
            3 => try t.expectEqual(plain.redo(), e.redo()),
            4 => {
                _ = try e.key(.{ .code = .backspace });
                _ = try plain.key(.{ .code = .backspace });
            },
            else => {
                const part = edits[random.uintLessThan(usize, edits.len)];
                try e.insert(part);
                try plain.insert(part);
            },
        }
        try t.expectEqualStrings(plain.text(), e.text());
        try fresh.reserve(t.allocator, e.text().len);
        fresh.invalidate(0);
        const v = fresh.view(e.text(), width, 4, mode);
        const height = v.height(all);
        try t.expectEqual(height, e.heightForWidth(width, all));
        try t.expectEqualDeep(plain.cursor(), e.cursor());
        const cached = e.breaks.view(e.text(), width, 4, mode);
        const n = random.uintLessThan(usize, height);
        try t.expectEqualDeep(v.rowAt(n), cached.rowAt(n));
        try t.expectEqualDeep(v.at(e.selection().end), cached.at(e.selection().end));
    }
}

test "soft rows resume a syntax token only for the same source and language" {
    const source = "\"" ++ "a" ** 4100 ++ "\":0";
    var e = try Editor.init(t.allocator, source, .{ .wrap = .word });
    defer e.deinit();
    var g = try Grid.init(t.allocator, 16, 2);
    defer g.deinit();
    const c = g.canvas();
    const json = model.View{ .language = .json, .numbers = false };
    const colors = json.theme.syntax;
    e.moveTo(.{ .row = 0, .column = source.len }, false);
    for (0..2) |_| {
        e.draw(c, json);
        try t.expect(e.token_hint != null);
        try t.expectEqual('a', c.get(0, 0).cp);
        try t.expectEqual(colors.accent, c.get(0, 0).style.fg);
        try t.expectEqual(colors.accent, c.get(4, 1).style.fg);
    }
    e.draw(c, .{ .language = .zig, .numbers = false });
    try t.expectEqual(colors.string, c.get(0, 0).style.fg);
    e.draw(c, json);
    try t.expectEqual(colors.accent, c.get(0, 0).style.fg);
    try e.selectBytes(source.len - 2, source.len - 1);
    try e.insert(",");
    e.draw(c, json);
    try t.expectEqual(colors.string, c.get(0, 0).style.fg);
    try t.expect(e.undo());
    e.draw(c, json);
    try t.expectEqual(colors.accent, c.get(0, 0).style.fg);
    try t.expect(e.redo());
    e.draw(c, json);
    try t.expectEqual(colors.string, c.get(0, 0).style.fg);
}

test "soft wrap reserves for undo and preserves the document if an allocation fails" {
    const trial = struct {
        fn run(a: std.mem.Allocator) !void {
            const source = "東京 notes" ** 100;
            var e = try Editor.init(a, source, .{});
            defer e.deinit();
            e.selectAll();
            try e.insert("x");
            e.setWrap(.word) catch |err| {
                try t.expectEqual(null, e.wrap());
                try t.expectEqualStrings("x", e.text());
                try t.expect(e.undo());
                try t.expectEqualStrings(source, e.selected());
                return err;
            };
            try t.expect(e.undo());
            try t.expectEqual(801, e.heightForWidth(1, all));
            try e.setWrap(.glyph);
            try t.expectEqual(801, e.heightForWidth(1, all));
            e.insert(source ** 8) catch |err| {
                try t.expectEqualStrings(source, e.selected());
                try t.expect(!e.modified());
                try t.expectEqual(801, e.heightForWidth(1, all));
                try t.expect(e.redo());
                try t.expectEqualStrings("x", e.text());
                return err;
            };
            try t.expectEqual(6401, e.heightForWidth(1, all));
            try e.setWrap(null);
            try t.expect(e.undo());
            try t.expectEqualStrings(source, e.selected());
            try e.setWrap(.glyph);
            try t.expect(e.redo());
            try t.expectEqual(6401, e.heightForWidth(1, all));
        }
    };
    try t.checkAllAllocationFailures(t.allocator, trial.run, .{});
}

test "prose reflow retains source bytes and maps a pointer to whole kana clusters" {
    try rows("海辺。明日", 4, .prose, &.{ "海", "辺。", "明日", "" });
    try rows("海「空」へ", 6, .prose, &.{ "海", "「空」", "へ" });
    try rows("あか\u{3099}。い", 4, .prose, &.{ "あ", "か\u{3099}。", "い" });
    try rows("森CLI。", 5, .prose, &.{ "森", "CLI。", "" });
    try rows("手順 CLIを開く", 8, .prose, &.{ "手順 CLI", "を開く" });
    try rows("「海」", 1, .prose, &.{ "「", "海", "」", "" });
    try rows("Hi \t海  。", 5, .prose, &.{ "Hi \t", "海  ", "。" });
    try rows("漢字です。", 5, .prose, &.{ "漢字", "で", "す。" });
}

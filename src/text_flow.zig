//! The same row breaks drive immediate paint, measurement and document indexing.
//! Find the visible end before scanning any dropped spaces. A thumbnail asking
//! for one line should never have to skip a megabyte of trailing whitespace.
const std = @import("std");
const uni = @import("unicode.zig");
const prose = @import("prose.zig");

pub const Wrap = enum(u2) {
    word = 0,
    glyph = 1,
    // 2 is reserved by the C interface for unwrapped editors.
    prose = 3,

    pub fn fromCode(value: u32) ?Wrap {
        return switch (value) {
            0 => .word,
            1 => .glyph,
            3 => .prose,
            else => null,
        };
    }
};

pub const Row = struct {
    end: usize,
    ellipsis: bool = false,
    soft: bool = false,

    /// Number of source bytes through any discarded space and line ending.
    pub fn consumed(row: Row, text: []const u8) usize {
        var i = row.end;
        if (row.soft) {
            while (i < text.len and space(text[i..])) i += 1;
        }
        if (i < text.len and text[i] == '\r') i += 1;
        if (i < text.len and text[i] == '\n') i += 1;
        return i;
    }
};

// A space carrying an accent is one display glyph. Removing its base would
// change the next line's first character into a replacement glyph.
inline fn space(text: []const u8) bool {
    return text[0] == ' ' and (text.len == 1 or text[1] < 128 or uni.next(text).?.len == 1);
}

/// Requires nonempty text and positive width. Always consumes at least one byte.
pub fn first(text: []const u8, width: usize, wrap: Wrap) Row {
    std.debug.assert(text.len > 0 and width > 0);
    var pos: usize = 0;
    var cells: usize = 0;
    var split: usize = 0;
    var prior: prose.Kind = .space;
    while (pos < text.len and text[pos] != '\n' and text[pos] != '\r') {
        if (cells == width and wrap != .prose) {
            if (wrap == .word and space(text[pos..])) split = pos;
            break;
        }
        const g = @call(.always_inline, uni.next, .{text[pos..]}).?;
        if (wrap != .glyph and text[pos] == ' ' and g.len == 1) split = pos;
        if (wrap == .prose) {
            // Inspect the first glyph that does not fit as well. It can
            // prohibit a break after the last visible character.
            const kind = prose.classify(g.cp);
            if (prose.between(prior, kind)) split = pos;
            prior = kind;
        }
        if (g.width > width - cells) {
            if (pos == 0) return .{ .end = g.len, .ellipsis = true };
            break;
        }
        pos += g.len;
        cells += g.width;
    }
    if (split != 0 and pos < text.len and text[pos] != '\r' and text[pos] != '\n')
        return .{ .end = split, .soft = true };
    return .{ .end = pos };
}

test "word breaks preserve marks and consume a hard break after discarded padding" {
    const sample = "one   \r\ntwo";
    const row = first(sample, 3, .word);
    try std.testing.expectEqual(3, row.end);
    try std.testing.expectEqualStrings("two", sample[row.consumed(sample)..]);
    const marked = "a \u{301}b";
    const a = first(marked, 1, .word);
    try std.testing.expectEqual(1, a.consumed(marked));
    try std.testing.expectEqual(3, first(marked[1..], 1, .word).end);
}

fn expectProse(text: []const u8, width: usize, expected: []const []const u8) !void {
    var rest = text;
    for (expected) |part| {
        try std.testing.expect(rest.len != 0);
        const row = first(rest, width, .prose);
        try std.testing.expectEqualStrings(part, rest[0..row.end]);
        rest = rest[row.consumed(rest)..];
    }
    try std.testing.expectEqualStrings("", rest);
}

test "prose prefers the nearest legal East Asian opportunity, including a full last cell" {
    try expectProse("海辺。明日", 4, &.{ "海", "辺。", "明日" });
    try expectProse("海「空」へ", 6, &.{ "海", "「空」", "へ" });
    try expectProse("「空」へ行く", 6, &.{ "「空」", "へ行く" });
    try expectProse("あか\u{3099}。い", 4, &.{ "あ", "か\u{3099}。", "い" });
    try expectProse("朝コーヒー", 4, &.{ "朝", "コー", "ヒー" });
    try expectProse("猫ちょっと", 6, &.{ "猫", "ちょっ", "と" });
    try expectProse("文本，换行！", 4, &.{ "文", "本，", "换", "行！" });
    try expectProse("서울에서Go로", 6, &.{ "서울에", "서Go로" });
    try expectProse("手順 CLIを開く", 8, &.{ "手順 CLI", "を開く" });
    try expectProse("海CLI。空", 5, &.{ "海", "CLI。", "空" });
    try expectProse("ここ(空)です", 5, &.{ "ここ", "(空)", "です" });
    try expectProse("海A\u{00a0}Bの山", 4, &.{ "海", "A\u{00a0}B", "の山" });
    try expectProse("海ｶﾞｰﾃﾞﾝ", 5, &.{ "海ｶﾞｰ", "ﾃﾞﾝ" });
}

test "prose preserves plain word breaks and always progresses when a group is too wide" {
    const text = "one   two\r\n\nthree 4.12  \nHello (test) x";
    for (1..17) |width| {
        var rest: []const u8 = text;
        while (rest.len > 0) {
            const row = first(rest, width, .word);
            try std.testing.expectEqualDeep(row, first(rest, width, .prose));
            rest = rest[row.consumed(rest)..];
        }
    }
    try expectProse("「海」", 1, &.{ "「", "海", "」" });
    try expectProse("。。あい", 2, &.{ "。", "。", "あ", "い" });
    try std.testing.expect(first("「海」", 1, .prose).ellipsis);
    try std.testing.expectEqualStrings("海辺", "海辺。"[0..first("海辺。", 4, .word).end]);
}

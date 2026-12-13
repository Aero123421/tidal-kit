//! The same row breaks drive immediate paint, measurement and document indexing.
//! Find the visible end before scanning any dropped spaces. A thumbnail asking
//! for one line should never have to skip a megabyte of trailing whitespace.
const std = @import("std");
const uni = @import("unicode.zig");

pub const Wrap = enum { word, glyph };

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
    while (pos < text.len and text[pos] != '\n' and text[pos] != '\r') {
        if (wrap == .word and space(text[pos..])) split = pos;
        if (cells == width) break;
        const g = uni.next(text[pos..]).?;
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

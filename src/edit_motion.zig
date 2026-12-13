//! Shared horizontal movement for single and multiline editors. The
//! caller supplies valid editor text and a cursor on a glyph boundary.
const std = @import("std");
const uni = @import("unicode.zig");

/// Resolve byte offsets from a UTF-8 search or diagnostic. A cursor is
/// left-biased. A range covers every display glyph touched, in the
/// original direction. CRLF is indivisible even when matching just LF.
pub fn selection(s: []const u8, anchor: usize, cursor: usize) error{InvalidOffset}!struct { anchor: usize, cursor: usize } {
    for ([_]usize{ anchor, cursor }) |at| {
        if (at > s.len or (at < s.len and s[at] & 0xc0 == 0x80)) return error.InvalidOffset;
    }
    return .{
        .anchor = snap(s, anchor, anchor > cursor),
        .cursor = snap(s, cursor, cursor > anchor),
    };
}

pub fn snap(s: []const u8, offset: usize, right: bool) usize {
    if (offset > 0 and offset < s.len and s[offset] == '\n' and s[offset - 1] == '\r')
        return if (right) offset + 1 else offset - 1;
    return uni.snap(s, offset, right);
}

pub fn boundary(s: []const u8, at: usize, left: bool, by_word: bool) usize {
    if (by_word) return word(s, at, left);
    if (!left) return following(s, at);
    if (at >= 2 and s[at - 1] == '\n' and s[at - 2] == '\r') return at - 2;
    return uni.previous(s[0..at]);
}

fn following(s: []const u8, at: usize) usize {
    if (at == s.len) return at;
    if (s[at] == '\r') return at + 2;
    return at + uni.next(s[at..]).?.len;
}

// Keep ASCII identifier rules. Of the Unicode White_Space characters,
// only space separators can occur here in addition to ASCII whitespace.
fn wordSeparator(cp: u21) bool {
    if (cp < 128) return !std.ascii.isAlphanumeric(@intCast(cp)) and cp != '_';
    return switch (cp) {
        0xa0, 0x1680, 0x2000...0x200a, 0x202f, 0x205f, 0x3000 => true,
        else => false,
    };
}

fn word(s: []const u8, at: usize, left: bool) usize {
    var i = at;
    if (left) {
        // Walk valid UTF-8 backwards once. Calling previous() per glyph
        // can repeatedly rescan a long run of flags or combining marks.
        var end = i;
        while (i != 0) {
            const limit = i;
            i -= 1;
            while (s[i] & 0xc0 == 0x80) i -= 1;
            const cp = if (s[i] < 128) s[i] else std.unicode.utf8Decode(s[i..limit]) catch unreachable;
            if (!wordSeparator(cp)) continue;
            // A separator is always a base. Skip its attached marks
            // too, so a selection cannot start inside a display glyph.
            const after = following(s, i);
            if (after < end) return after;
            end = i;
        }
        return 0;
    }

    var separators = false;
    while (i < s.len) {
        const g = uni.next(s[i..]).?;
        // next() renders tabs and line breaks as replacement characters.
        const cp = if (s[i] < 128) s[i] else g.cp;
        if (wordSeparator(cp)) {
            separators = true;
        } else if (separators) break;
        i += g.len;
    }
    return i;
}

test "every horizontal motion lands on the expected glyph in mixed runs" {
    // Build an independent reference table with explicit byte boundaries
    // and classes. Include separators that occupy more than one scalar.
    const Sample = struct { bytes: []const u8, sep: bool = false };
    const alphabet = [_]Sample{
        .{ .bytes = "a" },                       .{ .bytes = "_" },               .{ .bytes = "海" },
        .{ .bytes = "e\u{301}" },                .{ .bytes = "👩‍💻" },     .{ .bytes = "🇫🇷" },
        .{ .bytes = "#️⃣", .sep = true },    .{ .bytes = ".", .sep = true },  .{ .bytes = "\t", .sep = true },
        .{ .bytes = "　\u{301}", .sep = true }, .{ .bytes = "\n", .sep = true }, .{ .bytes = "\r\n", .sep = true },
    };
    const count = 4;
    var buf: [count * uni.max_glyph_bytes]u8 = undefined;
    for (0..std.math.pow(usize, alphabet.len, count)) |index| {
        var n = index;
        var sep: [count]bool = undefined;
        var offsets: [count + 1]usize = undefined;
        offsets[0] = 0;
        for (&sep, 0..) |*is_sep, i| {
            const sample = alphabet[n % alphabet.len];
            n /= alphabet.len;
            @memcpy(buf[offsets[i]..][0..sample.bytes.len], sample.bytes);
            offsets[i + 1] = offsets[i] + sample.bytes.len;
            is_sep.* = sample.sep;
        }
        const s = buf[0..offsets[count]];
        for (offsets, 0..) |at, i| {
            try std.testing.expectEqual(offsets[i -| 1], boundary(s, at, true, false));
            try std.testing.expectEqual(offsets[@min(i + 1, count)], boundary(s, at, false, false));
            var left = i;
            while (left > 0 and sep[left - 1]) left -= 1;
            while (left > 0 and !sep[left - 1]) left -= 1;
            var right = i;
            while (right < count and !sep[right]) right += 1;
            while (right < count and sep[right]) right += 1;
            try std.testing.expectEqual(offsets[left], boundary(s, at, true, true));
            try std.testing.expectEqual(offsets[right], boundary(s, at, false, true));
        }
    }
}

test "byte ranges preserve direction without splitting scalars, glyphs or CRLF" {
    const t = std.testing;
    const units = [_][]const u8{ "1", "海", "e\u{301}", "\r\n", "👩🏾‍🔧", "\t", "🇨🇦", "か\u{3099}", "\n", "ｶﾞ" };
    const data = comptime blk: {
        var all: []const u8 = "";
        for (units) |unit| all = all ++ unit;
        break :blk all;
    };
    var first: [data.len + 1]usize = undefined;
    var last: [data.len + 1]usize = undefined;
    var i: usize = 0;
    for (units) |unit| {
        @memset(first[i..][0..unit.len], i);
        last[i] = i;
        @memset(last[i + 1 ..][0 .. unit.len - 1], i + unit.len);
        i += unit.len;
    }
    first[i] = i;
    last[i] = i;
    for (0..i + 1) |a| {
        for (0..i + 1) |b| {
            const result = selection(data, a, b);
            if (!std.unicode.utf8ValidateSlice(data[0..a]) or !std.unicode.utf8ValidateSlice(data[0..b])) {
                try t.expectError(error.InvalidOffset, result);
                continue;
            }
            const sel = try result;
            try t.expectEqual(if (a > b) last[a] else first[a], sel.anchor);
            try t.expectEqual(if (a < b) last[b] else first[b], sel.cursor);
        }
    }
    try t.expectError(error.InvalidOffset, selection(data, i + 1, i));
    try t.expectError(error.InvalidOffset, selection(data, i, std.math.maxInt(usize)));
    try t.expectEqual(0, (try selection("", 0, 0)).cursor);
}

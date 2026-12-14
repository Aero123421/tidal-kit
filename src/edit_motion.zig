//! Shared horizontal movement for single and multiline editors. The
//! caller supplies valid editor text and a cursor on a grapheme boundary.
const std = @import("std");
const uni = @import("unicode.zig");
const grapheme = @import("grapheme.zig");

/// Resolve byte offsets from a UTF-8 search or diagnostic. A cursor is
/// left-biased. A range covers every extended grapheme touched, in the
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
    return grapheme.snap(s, offset, right);
}

pub fn boundary(s: []const u8, at: usize, left: bool, by_word: bool) usize {
    if (by_word) return word(s, at, left);
    return if (left) preceding(s, at) else following(s, at);
}

fn regional(bytes: *const [4]u8) bool {
    // U+1F1E6..U+1F1FF, exactly four UTF-8 bytes.
    return std.mem.eql(u8, bytes[0..3], "\xf0\x9f\x87") and bytes[3] >= 0xa6 and bytes[3] <= 0xbf;
}

// Given a known display or grapheme boundary inside a run of regional
// indicators, the prefix has even length. Require a third preceding
// indicator so the first pair still picks up any Prepend characters.
fn afterFlag(s: []const u8, at: usize) bool {
    return at >= 12 and s.len - at >= 4 and regional(s[at..][0..4]) and
        regional(s[at - 4 ..][0..4]) and regional(s[at - 8 ..][0..4]) and regional(s[at - 12 ..][0..4]);
}

/// Scroll back one whole display glyph from a known glyph boundary.
pub fn previousGlyph(s: []const u8, at: usize) usize {
    return if (afterFlag(s, at)) at - 8 else uni.previous(s[0..at]);
}

fn preceding(s: []const u8, at: usize) usize {
    return if (afterFlag(s, at)) at - 8 else grapheme.previous(s[0..at]);
}

fn following(s: []const u8, at: usize) usize {
    return at + (grapheme.next(s[at..]) orelse 0);
}

// Keep ASCII identifier rules and Unicode space separators. A separator
// can have preceding Prepend characters and marks in later display glyphs.
fn wordSeparator(cluster: []const u8) bool {
    var it = std.unicode.Utf8View.initUnchecked(cluster).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 128) return !std.ascii.isAlphanumeric(@intCast(cp)) and cp != '_';
        if (uni.spaceSeparator(cp)) return true;
    }
    return false;
}

fn word(s: []const u8, at: usize, left: bool) usize {
    var i = at;
    if (left) {
        var found_word = false;
        while (i != 0) {
            const start = preceding(s, i);
            if (!wordSeparator(s[start..i])) {
                found_word = true;
            } else if (found_word) break;
            i = start;
        }
        return i;
    }

    var separators = false;
    while (i < s.len) {
        const end = following(s, i);
        if (wordSeparator(s[i..end])) {
            separators = true;
        } else if (separators) break;
        i = end;
    }
    return i;
}

test "word movement skips separators with multiple display glyphs in either direction" {
    const t = std.testing;
    for ([_][]const u8{ " \u{200d}", " ि", "　" ++ "\u{301}" ** 4, ".\u{903}", "\u{d4e} ", "\u{d4e}　" }) |sep| {
        var buf: [48]u8 = undefined;
        const s = try std.fmt.bufPrint(&buf, "a{s} b", .{sep});
        const next_word = s.len - 1;
        try t.expectEqual(next_word, boundary(s, 0, false, true));
        try t.expectEqual(next_word, boundary(s, 1, false, true));
        try t.expectEqual(next_word, boundary(s, s.len, true, true));
        try t.expectEqual(0, boundary(s, next_word, true, true));
    }
}

test "walking flag pairs preserves an initial Prepend, odd tails and attached marks" {
    const t = std.testing;
    const head = "x \u{d4e}";
    const flags = "🇦🇿" ** 9;
    for (1..19) |count| {
        for ([_][]const u8{ "", "\u{301}", "\u{200d}", "\u{301}\u{200d}" }) |suffix| {
            var buf: [96]u8 = undefined;
            const s = try std.fmt.bufPrint(&buf, head ++ "{s}{s}!", .{ flags[0 .. count * 4], suffix });
            var end = s.len - 1;
            try t.expectEqual(2, boundary(s, end, true, true));
            try t.expectEqual(s.len, boundary(s, 2, false, true));
            var pairs = (count + 1) / 2;
            while (pairs > 0) {
                pairs -= 1;
                const start = if (pairs == 0) 2 else head.len + 8 * pairs;
                try t.expectEqual(start, boundary(s, end, true, false));
                try t.expectEqual(end, boundary(s, start, false, false));
                end = start;
            }
        }
    }
}

test "every horizontal motion lands on the expected grapheme in mixed runs" {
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

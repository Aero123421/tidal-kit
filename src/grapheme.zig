//! Unicode 17.0 extended grapheme cluster boundaries (UAX #29).
//! Byte offsets are independent of the renderer's bounded display glyphs.
//! Each malformed UTF-8 byte forms a cluster by itself.
const std = @import("std");
const unicode = @import("unicode.zig");
const data = @import("grapheme_data.zig");
const Class = data.Class;

fn classify(cp: u21) Class {
    if (cp < 128) return switch (cp) {
        10 => .lf,
        13 => .cr,
        32...126 => .other,
        else => .control,
    };
    if ((cp >= 0x3400 and cp <= 0x9fff) or (cp >= 0x20000 and cp <= 0x3ffff)) return .other;
    if (cp >= 0xac00 and cp <= 0xd7a3) return if ((cp - 0xac00) % 28 == 0) .lv else .lvt;
    var lo: usize = 0;
    var hi: usize = data.ranges.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const r = data.ranges[mid];
        if (cp < r.first) {
            hi = mid;
        } else if (cp - r.first > r.extra) {
            lo = mid + 1;
        } else return r.class;
    }
    return .other;
}

const Unit = struct {
    cp: u21,
    len: u3,
    class: Class,

    const invalid = Unit{ .cp = 0xfffd, .len = 1, .class = .control };

    fn read(bytes: []const u8) Unit {
        if (bytes[0] < 128) return .{ .cp = bytes[0], .len = 1, .class = classify(bytes[0]) };
        const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return invalid;
        if (len > bytes.len) return invalid;
        const cp = std.unicode.utf8Decode(bytes[0..len]) catch return invalid;
        return .{ .cp = cp, .len = len, .class = classify(cp) };
    }

    fn last(bytes: []const u8) Unit {
        const start = lead(bytes, bytes.len - 1);
        const unit = read(bytes[start..]);
        return if (unit.len == bytes.len - start) unit else invalid;
    }
};

// Inspect at most a scalar, even in a run of malformed continuation bytes.
fn lead(bytes: []const u8, pos: usize) usize {
    var i = pos;
    while (i != 0 and bytes[i] & 0xc0 == 0x80 and pos - i < 3) i -= 1;
    return i;
}

fn control(k: Class) bool {
    return k == .cr or k == .lf or k == .control;
}

// The same pair test works in both directions. Only GB9c, GB11 and
// GB12/13 need context. In each case scan just the qualifying suffix.
// Each Indic or emoji scan stops by the previous consonant or pictograph,
// so successive links never rescan the whole cluster. RI clusters contain
// at most two indicators, even when their parity needs a longer lookback.
fn joins(prefix: []const u8, left: Unit, right: Unit) bool {
    const a = left.class;
    const b = right.class;
    if (a == .cr and b == .lf) return true; // GB3
    if (control(a) or control(b)) return false; // GB4/5
    if (a == .l and (b == .l or b == .v or b == .lv or b == .lvt)) return true; // GB6
    if ((a == .lv or a == .v) and (b == .v or b == .t)) return true; // GB7
    if ((a == .lvt or a == .t) and b == .t) return true; // GB8
    if (b == .extend or b == .linker or b == .zwj or b == .spacing or a == .prepend) return true; // GB9–9b

    var end = prefix.len - left.len;
    if (b == .consonant) { // GB9c: a conjunct needs at least one linker.
        var u = left;
        var linked = false;
        while (true) {
            switch (u.class) {
                .consonant => return linked,
                .linker => linked = true,
                .extend => if (u.cp == 0x200c) return false,
                .zwj => {},
                else => return false,
            }
            if (end == 0) return false;
            u = Unit.last(prefix[0..end]);
            end -= u.len;
        }
    }
    if (a == .zwj and unicode.pictographic(right.cp)) { // GB11
        while (end != 0) {
            const u = Unit.last(prefix[0..end]);
            if (u.class != .extend and u.class != .linker) return unicode.pictographic(u.cp);
            end -= u.len;
        }
    }
    if (a == .ri and b == .ri) { // GB12/13: pair from the start of the run.
        var odd = true;
        while (end != 0) {
            const u = Unit.last(prefix[0..end]);
            if (u.class != .ri) break;
            odd = !odd;
            end -= u.len;
        }
        return odd;
    }
    return false; // GB999
}

/// Byte length of the first cluster. Null only on empty input.
pub fn next(bytes: []const u8) ?usize {
    if (bytes.len == 0) return null;
    if (bytes.len == 1) return 1;
    if (bytes[0] < 128 and bytes[1] < 128) return if (bytes[0] == '\r' and bytes[1] == '\n') 2 else 1;
    var left = Unit.read(bytes);
    var i: usize = left.len;
    while (i < bytes.len) {
        const right = Unit.read(bytes[i..]);
        if (!joins(bytes[0..i], left, right)) break;
        i += right.len;
        left = right;
    }
    return i;
}

/// Longest single-line prefix ending at both an editing cluster and a
/// display glyph boundary. On overflow, optionally leave one cell for an
/// ellipsis. Neither count includes the marker. A zero limit returns zero.
pub fn fit(bytes: []const u8, limit: usize, reserve_ellipsis: bool) unicode.Prefix {
    var result = unicode.Prefix{};
    var glyph_end: usize = 0;
    var cells: usize = 0;
    var cluster_end: usize = 0;
    while (cells < limit) {
        const glyph = unicode.next(bytes[glyph_end..]) orelse break;
        if (glyph.width > limit - cells) break;
        cells += glyph.width;
        glyph_end += glyph.len;
        if (reserve_ellipsis and cells == limit and glyph_end < bytes.len) break;

        // Merge the two forward boundary streams. Never restart either
        // segmenter inside a cluster or remeasure a growing prefix.
        while (cluster_end < glyph_end) cluster_end += next(bytes[cluster_end..]).?;
        if (cluster_end == glyph_end) result = .{ .bytes = glyph_end, .cells = cells };
    }
    return result;
}

/// Start of the last cluster, or zero for empty input. A run of regional
/// indicators requires looking back to the beginning to establish parity.
pub fn previous(bytes: []const u8) usize {
    const n = bytes.len;
    if (n <= 1) return 0;
    if (bytes[n - 1] < 128 and bytes[n - 2] < 128) return if (bytes[n - 2] == '\r' and bytes[n - 1] == '\n') n - 2 else n - 1;
    var right = Unit.last(bytes);
    var i = n - right.len;
    while (i != 0) {
        const left = Unit.last(bytes[0..i]);
        if (!joins(bytes[0..i], left, right)) break;
        i -= left.len;
        right = left;
    }
    return i;
}

/// Clamp an arbitrary byte offset to the cluster boundary on the requested
/// side. Exact boundaries stay fixed. Past the end returns bytes.len.
pub fn snap(bytes: []const u8, offset: usize, right: bool) usize {
    if (offset >= bytes.len) return bytes.len;
    if (offset == 0) return 0;
    if (bytes[offset] < 128 and bytes[offset - 1] < 128) {
        if (bytes[offset - 1] != '\r' or bytes[offset] != '\n') return offset;
        return if (right) offset + 1 else offset - 1;
    }
    const start = lead(bytes, offset);
    const end = start + Unit.read(bytes[start..]).len;
    if (end <= offset) return offset; // Stray continuation.
    const first = previous(bytes[0..end]);
    if (first == offset or !right) return first;
    return first + next(bytes[first..]).?;
}

fn expectClusters(text: []const u8, clusters: []const []const u8) !void {
    const t = std.testing;
    var i: usize = 0;
    for (clusters) |cluster| {
        const end = i + cluster.len;
        try t.expectEqualStrings(cluster, text[i..end]);
        try t.expectEqual(cluster.len, next(text[i..]).?);
        try t.expectEqual(i, previous(text[0..end]));
        for (i..end) |pos| {
            try t.expectEqual(i, snap(text, pos, false));
            try t.expectEqual(if (pos == i) i else end, snap(text, pos, true));
        }
        i = end;
    }
    try t.expectEqual(text.len, i);
}

test "grapheme navigation handles Indic linkers, nonjoiners, Hangul, CRLF and flags" {
    try expectClusters("a\r\n\u{600}b界각각", &.{ "a", "\r\n", "\u{600}b", "界", "각", "각" });
    try expectClusters("क्षिक्\u{200c}षक्\u{200d}ष", &.{ "क्षि", "क्\u{200c}", "ष", "क्\u{200d}ष" });
    try expectClusters("🇦🇧🇨🇩🇪x👩🏾‍💻", &.{ "🇦🇧", "🇨🇩", "🇪", "x", "👩🏾‍💻" });
    try expectClusters("क्\u{301}\u{200d}ष्\u{301}ष", &.{"क्\u{301}\u{200d}ष्\u{301}ष"});
}

test "grapheme malformed bytes are individual controls, distinct from literal replacement" {
    const t = std.testing;
    try t.expect(next("") == null and previous("") == 0);
    try t.expectEqual(1, snap("x", std.math.maxInt(usize), true));
    try expectClusters("\u{600}\xff\u{301}�\u{301}", &.{ "\u{600}", "\xff", "\u{301}", "�\u{301}" });
    const bad = "\xc0\x80\xed\xa0\x80\xf4\x90\x80\x80\xf0\x9f\x8f";
    for (0..bad.len) |i| {
        try t.expectEqual(1, next(bad[i..]).?);
        try t.expectEqual(i, previous(bad[0 .. i + 1]));
        try t.expectEqual(i, snap(bad, i, false));
        try t.expectEqual(i, snap(bad, i, true));
    }
    try expectClusters("海\x80\x80a", &.{ "海", "\x80", "\x80", "a" });
}

test "grapheme storage is independent of suffix length" {
    const cluster = "👩" ++ ("\u{301}" ** 8192) ++ "\u{200d}💻";
    const text = "a" ++ cluster ++ "界";
    const t = std.testing;
    try t.expectEqual(cluster.len, next(text[1..]).?);
    try t.expectEqual(1, previous(text[0 .. 1 + cluster.len]));
    try t.expectEqual(1, snap(text, 12000, false));
    try t.expectEqual(1 + cluster.len, snap(text, 12000, true));
}

test "grapheme forward and backward agree across mixed and malformed sequences" {
    const t = std.testing;
    var rng = std.Random.DefaultPrng.init(137);
    const r = rng.random();
    const parts = [_][]const u8{ "a", "\r", "\n", "界", "क", "्", "ᄀ", "ᅡ", "ᆨ", "\u{600}", "\u{301}", "\u{200c}", "\u{200d}", "💻", "🇦", "🇧", "\xff", "\xc0", "\x80", "\xf0\x9f" };
    var buf: [128]u8 = undefined;
    for (0..128) |_| {
        var len: usize = 0;
        while (len <= buf.len - 4) {
            const piece = parts[r.uintLessThan(usize, parts.len)];
            @memcpy(buf[len..][0..piece.len], piece);
            len += piece.len;
        }
        const text = buf[0..len];
        var i: usize = 0;
        while (next(text[i..])) |n| {
            try t.expect(n > 0 and n <= len - i);
            try t.expectEqual(i, previous(text[0 .. i + n]));
            for (i..i + n) |j| {
                try t.expectEqual(i, snap(text, j, false));
                try t.expectEqual(if (i == j) i else i + n, snap(text, j, true));
            }
            i += n;
        }
    }
}

test "grapheme fit reserves space only when the full text overflows" {
    const t = std.testing;
    const Prefix = unicode.Prefix;
    const text = "Aक्षिB";
    const first = Prefix{ .bytes = 1, .cells = 1 };
    try t.expectEqual(Prefix{}, fit("", 3, true));
    try t.expectEqual(Prefix{}, fit(text, 0, false));
    try t.expectEqual(Prefix{}, fit(text, 1, true));
    try t.expectEqual(first, fit(text, 1, false));
    // The first display glyph of the conjunct would fit, but not the cluster.
    try t.expect(unicode.fitPrefix(text, 3, false).bytes > 1);
    try t.expectEqual(first, fit(text, 3, false));
    try t.expectEqual(first, fit(text, 4, true));
    try t.expectEqual(Prefix{ .bytes = 13, .cells = 4 }, fit(text, 4, false));
    try t.expectEqual(Prefix{ .bytes = text.len, .cells = 5 }, fit(text, 5, true));
    try t.expectEqual(first, fit("A\r\nB", 2, false));
    try t.expectEqual(Prefix{ .bytes = 3, .cells = 3 }, fit("A\r\nB", 3, false));
    try t.expectEqual(first, fit("A海", 2, true));
    try t.expectEqual(Prefix{ .bytes = 4, .cells = 3 }, fit("A海", 3, true));
}

test "grapheme fit keeps long clusters whole across many bounded glyphs" {
    const t = std.testing;
    const sequence = "👩" ++ ("\u{301}" ** 8192) ++ "\u{200d}💻";
    const text = "A" ++ sequence ++ "B";
    const end = 1 + sequence.len;
    const width = unicode.width(text[0..end]);
    try t.expect(width > 8192);
    try t.expectEqual(1, fit(text, width - 1, false).bytes);
    try t.expectEqual(1, fit(text, width, true).bytes);
    try t.expectEqual(unicode.Prefix{ .bytes = end, .cells = width }, fit(text, width, false));
    try t.expectEqual(text.len, fit(text, width + 1, true).bytes);
}

test "grapheme fit finds the last boundary shared by both segmenters at every width" {
    const t = std.testing;
    const text = "🇧🇷🇯か\u{3099}ｶﾞ한👩🏻‍❤️‍💋‍👨🏾\u{600}a\r\n\xff\x80\u{301}क्षि👩‍💻";
    const width = unicode.width(text);
    for (0..width + 2) |limit| {
        for ([_]bool{ false, true }) |reserve| {
            const available = if (reserve and width > limit) limit -| 1 else limit;
            var want = unicode.Prefix{};
            for (1..text.len + 1) |end| {
                if (snap(text, end, false) != end or unicode.snap(text, end, false) != end) continue;
                const cells = unicode.width(text[0..end]);
                if (cells <= available) want = .{ .bytes = end, .cells = cells };
            }
            try t.expectEqual(want, fit(text, limit, reserve));
        }
    }
}

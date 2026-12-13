//! Inline emphasis for a single replacement pair. All offsets are in the
//! original line, before tab expansion or horizontal clipping.
const std = @import("std");
const uni = @import("unicode.zig");
const Text = []const u8;

pub const Span = struct { start: usize, end: usize, whitespace: bool = false };

pub const Spans = struct {
    storage: [16]Span = undefined,
    len: usize = 0,

    pub fn slice(self: *const Spans) []const Span {
        return self.storage[0..self.len];
    }

    fn add(self: *Spans, src: Text, start: usize, end: usize) bool {
        if (start == end) return true;
        if (self.len == self.storage.len) return false;
        self.storage[self.len] = .{
            .start = start,
            .end = end,
            .whitespace = std.mem.trim(u8, src[start..end], " \t").len == 0,
        };
        self.len += 1;
        return true;
    }
};

pub const Result = struct { old: Spans = .{}, new: Spans = .{} };

// Redraw cost must be independent of the width of a minified line. Keep
// even worst-case alignment bounded to 96² cells and fall back to row tint
// for oversized inputs, unrelated pairs or too many independent edits.
const max_bytes = 1024;
const max_tokens = 96;

const Kind = enum { word, space, single };

fn classify(byte: u8, glyph: uni.Glyph) Kind {
    if (byte == ' ' or byte == '\t') return .space;
    // Wide glyphs get independent anchors even without word separators.
    if (glyph.width == 2) return .single;
    return if (byte >= 128 or std.ascii.isAlphanumeric(byte)) .word else .single;
}

const Token = struct {
    start: u16,
    end: u16,
    kind: Kind,

    fn content(self: Token) u16 {
        return if (self.kind == .space) 0 else self.end - self.start;
    }

    fn weight(self: Token) u16 {
        return switch (self.kind) {
            .space => 1,
            .single => 2,
            .word => 3 + @min(8, self.end - self.start),
        };
    }
};

const Line = struct {
    text: Text,
    // Token ranges index glyphs. This second table maps back to source
    // bytes, including for a replacement inside a single identifier.
    offsets: [max_bytes + 1]u16 = undefined,
    tokens: [max_tokens]Token = undefined,
    len: usize = 0,
    content: usize = 0,

    fn scan(self: *Line) bool {
        var byte: usize = 0;
        var index: u16 = 0;
        while (byte < self.text.len) : (index += 1) {
            self.offsets[index] = @intCast(byte);
            const glyph = uni.next(self.text[byte..]).?;
            const kind = classify(self.text[byte], glyph);
            if (kind != .space) self.content += 1;
            if (kind != .single and self.len != 0 and self.tokens[self.len - 1].kind == kind) {
                self.tokens[self.len - 1].end = index + 1;
            } else {
                if (self.len == max_tokens) return false;
                self.tokens[self.len] = .{ .start = index, .end = index + 1, .kind = kind };
                self.len += 1;
            }
            byte += glyph.len;
        }
        self.offsets[index] = @intCast(byte);
        return true;
    }

    fn at(self: *const Line, i: usize) u16 {
        return if (i == self.len) self.tokens[i - 1].end else self.tokens[i].start;
    }

    fn bytes(self: *const Line, start: u16, end: u16) Text {
        return self.text[self.offsets[start]..self.offsets[end]];
    }

    fn glyphAt(self: *const Line, index: u16) Text {
        return self.bytes(index, index + 1);
    }

    fn token(self: *const Line, i: usize) Text {
        return self.bytes(self.tokens[i].start, self.tokens[i].end);
    }
};

// A weighted longest common subsequence anchors words in preference to
// incidental spaces or commas. Only one score row and the path are needed.
const Step = enum(u8) { equal, delete, insert };
const Path = [max_tokens][max_tokens]Step;

fn alignTokens(a: *const Line, b: *const Line, first: usize, m: usize, n: usize, path: *Path) void {
    var scores = [_]u16{0} ** (max_tokens + 1);
    var i = m;
    while (i > first) {
        i -= 1;
        const left = a.token(i);
        var diagonal: u16 = 0;
        var j = n;
        while (j > first) {
            j -= 1;
            const below = scores[j];
            const right = b.token(j);
            if (left[0] == right[0] and std.mem.eql(u8, left, right)) {
                path[i][j] = .equal;
                scores[j] = diagonal + a.tokens[i].weight();
            } else if (below >= scores[j + 1]) {
                path[i][j] = .delete;
            } else {
                path[i][j] = .insert;
                scores[j] = scores[j + 1];
            }
            diagonal = below;
        }
    }
}

fn gap(result: *Result, a: *const Line, lo: usize, i: usize, b: *const Line, ro: usize, j: usize) ?usize {
    const x = a.at(lo);
    const y = b.at(ro);
    const xe = a.at(i);
    const ye = b.at(j);
    var prefix: u16 = 0;
    var suffix: u16 = 0;
    var shared: usize = 0;
    if (i == lo + 1 and j == ro + 1 and a.tokens[lo].kind == b.tokens[ro].kind) {
        // Only trim corresponding words, never across several tokens.
        const limit = @min(xe - x, ye - y);
        while (prefix < limit and std.mem.eql(u8, a.glyphAt(x + prefix), b.glyphAt(y + prefix))) prefix += 1;
        while (suffix < limit - prefix and std.mem.eql(u8, a.glyphAt(xe - suffix - 1), b.glyphAt(ye - suffix - 1))) suffix += 1;
        // Avoid fragmenting a rename just because both words start with 's'.
        if (prefix + suffix == 1 and @max(xe - x, ye - y) > 2 and limit > 1 and a.tokens[lo].kind == .word) {
            prefix = 0;
            suffix = 0;
        }
        if (a.tokens[lo].kind != .space) shared = prefix + suffix;
    }
    if (!result.old.add(a.text, a.offsets[x + prefix], a.offsets[xe - suffix]) or
        !result.new.add(b.text, b.offsets[y + prefix], b.offsets[ye - suffix])) return null;
    return shared;
}

/// Sorted, nonempty half-open byte ranges aligned to renderer glyphs.
/// Empty lists leave the ordinary removed/added row styling intact.
pub fn compare(old: Text, new: Text) Result {
    if (old.len > max_bytes or new.len > max_bytes or std.mem.eql(u8, old, new)) return .{};
    // Spaces and tabs are the entire edit on blank replacement lines.
    if (std.mem.trim(u8, old, " \t").len == 0 and std.mem.trim(u8, new, " \t").len == 0) {
        var spaces = Result{};
        _ = spaces.old.add(old, 0, old.len);
        _ = spaces.new.add(new, 0, new.len);
        return spaces;
    }
    if (old.len == 0 or new.len == 0) return .{};
    var a = Line{ .text = old };
    var b = Line{ .text = new };
    if (!a.scan() or !b.scan()) return .{};

    // Most source edits share both ends. Exclude those tokens from the grid.
    var first: usize = 0;
    var shared: usize = 0;
    while (first < @min(a.len, b.len) and std.mem.eql(u8, a.token(first), b.token(first))) : (first += 1) {
        shared += a.tokens[first].content();
    }
    var m = a.len;
    var n = b.len;
    while (m > first and n > first and std.mem.eql(u8, a.token(m - 1), b.token(n - 1))) {
        m -= 1;
        n -= 1;
        shared += a.tokens[m].content();
    }

    var path: Path = undefined;
    alignTokens(&a, &b, first, m, n, &path);
    var result = Result{};
    var i = first;
    var j = first;
    while (i < m or j < n) {
        const lo = i;
        const ro = j;
        while (i < m and j < n) switch (path[i][j]) {
            .delete => i += 1,
            .insert => j += 1,
            .equal => break,
        };
        if (i == m or j == n) {
            i = m;
            j = n;
        }
        shared += gap(&result, &a, lo, i, &b, ro, j) orelse return .{};
        if (i == m) break;
        shared += a.tokens[i].content();
        i += 1;
        j += 1;
    }

    // Shared indentation alone cannot establish that two lines are related.
    const shorter = @min(a.content, b.content);
    if (shared == 0 or shared * 3 < shorter or (shared == 1 and shorter > 2)) return .{};
    return result;
}

fn check(old: Text, new: Text, removed: []const Text, added: []const Text) !void {
    const result = compare(old, new);
    try checkSide(old, result.old.slice(), removed);
    try checkSide(new, result.new.slice(), added);
}

fn checkSide(text: Text, spans: []const Span, expected: []const Text) !void {
    try std.testing.expectEqual(expected.len, spans.len);
    var prev: usize = 0;
    for (spans, expected) |s, fragment| {
        try std.testing.expect(s.start >= prev and s.end > s.start and s.end <= text.len);
        try std.testing.expectEqualStrings(fragment, text[s.start..s.end]);
        prev = s.end;
    }
}

test "multiple changes spare indentation, punctuation and common identifier affixes" {
    try check("\tconst retry_count = fetch(oldUser, 125);", "\tconst attempt_count = fetch(newUser, 165);", &.{ "retry", "old", "2" }, &.{ "attempt", "new", "6" });
    try check("if (ready && enabled) return false;", "if (ready || enabled) return true;", &.{ "&&", "false" }, &.{ "||", "true" });
    try check("the red fox jumps", "the blue fox rests", &.{ "red", "jumps" }, &.{ "blue", "rests" });
}

test "insertion, deletion, repeated tokens and exact byte positions" {
    try check("call(a, c)", "call(a, b, c)", &.{}, &.{"b, "});
    try check("call(a, b, c)", "call(a, c)", &.{"b, "}, &.{});
    try check("loadFile", "loadNewFile", &.{}, &.{"New"});
    try check("loadNewFile", "loadFile", &.{"New"}, &.{});
    const r = compare("x+x+x", "x+y+x");
    const middle = [_]Span{.{ .start = 2, .end = 3 }};
    try std.testing.expectEqualSlices(Span, &middle, r.old.slice());
    try std.testing.expectEqualSlices(Span, &middle, r.new.slice());
}

test "tabs and changed whitespace stay relative to source bytes" {
    try check(" ", "   ", &.{" "}, &.{"   "});
    try check("", "\t", &.{}, &.{"\t"});
    try check("\t", "", &.{"\t"}, &.{});
    try check("\treturn x;", "    return x;", &.{"\t"}, &.{"    "});
    try check("  key = 1", "    key = 1  ", &.{}, &.{ "  ", "  " });
    try check("\tfoo", "\t\tfoo", &.{}, &.{"\t"});
}

test "display glyphs are indivisible even with common UTF-8 prefixes or suffixes" {
    try check("東京で読書", "東北で読者", &.{ "京", "書" }, &.{ "北", "者" });
    try check("say 👩🏽‍💻!", "say 👩🏻‍💻!", &.{"👩🏽‍💻"}, &.{"👩🏻‍💻"});
    try check("cafe\u{301}teria", "cafe\u{302}teria", &.{"e\u{301}"}, &.{"e\u{302}"});
    try check("abc\xffdef", "abc\xfedef", &.{"\xff"}, &.{"\xfe"});
}

test "equal, unrelated or excessive input leaves ordinary row styling" {
    try check("", "only added", &.{}, &.{});
    try check("same", "same", &.{}, &.{});
    try check("    erase(data);", "    log.warn(message);", &.{}, &.{});
    try check("    one two three", "    four five six", &.{}, &.{});
    try check("a" ** max_bytes ++ "x", "a" ** max_bytes ++ "y", &.{}, &.{});
    try check("x " ** 49, "y " ** 49, &.{}, &.{});
    try check("key=a," ** 17, "key=b," ** 17, &.{}, &.{});
    try check("a" ** (max_bytes - 1) ++ "x", "a" ** (max_bytes - 1) ++ "y", &.{"x"}, &.{"y"});
}

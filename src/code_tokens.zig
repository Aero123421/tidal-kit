//! Line-local syntax roles for diff panes. Adjacent rows can come from
//! different revisions, so no lexer state crosses a row or a hunk boundary.
const std = @import("std");
const rich = @import("richtext.zig");
const Text = []const u8;

fn starts(s: Text, prefix: Text) bool {
    return std.mem.startsWith(u8, s, prefix);
}

pub const Language = rich.Language;
pub const Kind = enum { plain, keyword, number, string, comment, function, operator, key, builtin, type_name };
pub const Token = struct {
    /// Half-open byte range in the original source line.
    start: usize,
    end: usize,
    kind: Kind,
};

/// Recognize file extensions only. A path named "go" or a directory
/// ending in ".c" should not enable highlighting for extensionless files.
pub fn language(path: Text) Language {
    const tail = path[path.len -| 16..];
    const dot = std.mem.lastIndexOfAny(u8, tail, "./\\") orelse return .plain;
    if (tail[dot] != '.') return .plain;
    const ext = tail[dot + 1 ..];
    for (ext) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '+') return .plain;
    return rich.language(ext);
}

/// Long lines are one plain span. This bounds the cost of both panning to
/// a distant column and looking ahead for the end of an unterminated string.
pub const max_line_bytes = 4096;

pub const Lexer = struct {
    inner: rich.Lexer,
    current: Token = .{ .start = 0, .end = 0, .kind = .plain },

    pub fn init(line: Text, lang: Language) Lexer {
        return .{ .inner = rich.Lexer.init(line, if (line.len > max_line_bytes) .plain else lang) };
    }

    /// Advance to the glyph starting at byte. Visit offsets in increasing
    /// order. Skipping a prefix consumes tokens without allocating a list.
    pub fn kindAt(self: *Lexer, byte: usize) Kind {
        while (byte >= self.current.end) _ = self.next() orelse return .plain;
        return self.current.kind;
    }

    pub fn next(self: *Lexer) ?Token {
        const s = self.inner.line;
        const at = self.inner.offset;
        if (at >= s.len) return null;
        const lang = self.inner.lang;
        const rest = s[at..];
        if (lang == .rust) {
            if (rustSpan(rest)) |span| return self.emit(span.kind, at + span.len);
        }
        if (lang == .go and rest[0] == '`') {
            // A backslash before a closing backtick has no special meaning.
            const end = std.mem.indexOfScalarPos(u8, rest, 1, '`');
            return self.emit(.string, if (end) |i| at + i + 1 else s.len);
        }
        // Reuse the shared escape scanner after a byte/C string prefix.
        if (lang == .rust and rest.len >= 2 and
            ((rest[0] == 'b' and (rest[1] == '"' or rest[1] == '\'')) or starts(rest, "c\"")))
        {
            self.inner.offset += 1;
            return self.emit(.string, self.inner.next().?.end);
        }
        if (lang == .zig and starts(rest, "@\"")) {
            self.inner.offset += 1;
            const end = self.inner.next().?.end;
            return self.emit(if (starts(std.mem.trimLeft(u8, s[end..], " \t"), "(")) .function else .plain, end);
        }

        const token = self.inner.next().?;
        const word = s[at..token.end];
        const kind: Kind = switch (token.kind) {
            .plain, .function, .keyword => classify(lang, word, token.kind, s[0..at], s[token.end..]),
            .string => .string,
            .number => .number,
            .comment => .comment,
            .operator => .operator,
            .key => .key,
            .builtin => .builtin,
        };
        return self.emit(kind, token.end);
    }

    fn emit(self: *Lexer, kind: Kind, end: usize) Token {
        self.current = .{ .start = self.current.end, .end = end, .kind = kind };
        self.inner.offset = end;
        return self.current;
    }
};

fn oneOf(word: Text, comptime names: Text) bool {
    comptime var it = std.mem.tokenizeScalar(u8, names, ' ');
    inline while (comptime it.next()) |name| if (std.mem.eql(u8, word, name)) return true;
    return false;
}

fn endsWord(head: Text, word: Text) bool {
    return std.mem.endsWith(u8, head, word) and
        (head.len == word.len or std.ascii.isWhitespace(head[head.len - word.len - 1]));
}

fn classify(lang: Language, word: Text, original: rich.Kind, before: Text, after: Text) Kind {
    if (lang == .plain or std.ascii.isWhitespace(word[0])) return .plain;
    const tail = std.mem.trimLeft(u8, after, " \t");
    const head = std.mem.trimRight(u8, before, " \t");
    const member = head.len > 0 and head[head.len - 1] == '.';
    if (original == .keyword) {
        if (lang == .javascript or lang == .typescript) {
            if (member or oneOf(word, "get set from of")) {
                if (starts(tail, "(")) return .function;
                if (member) return .plain;
            }
        }
        if ((lang == .c or lang == .cpp) and oneOf(word, "bool char double float int long short void")) return .type_name;
        return .keyword;
    }

    switch (lang) {
        .zig => if (!member and std.zig.primitives.isPrimitive(word)) return .type_name,
        .rust => {
            if (oneOf(word, "bool char str usize isize u8 u16 u32 u64 u128 i8 i16 i32 i64 i128 f32 f64")) return .type_name;
            if (starts(tail, "::<") or (starts(tail, "<") and endsWord(head, "fn"))) return .function;
            if (original == .function and starts(tail, "!=")) return .plain;
        },
        .go => if (!member) {
            if (oneOf(word, "any bool byte comparable complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr")) return .type_name;
            if (original == .function and oneOf(word, "append cap clear close complex copy delete imag len make max min new panic print println real recover")) return .builtin;
            if (endsWord(head, "type") or starts(after, "{")) return .type_name;
            if (endsWord(head, "func")) return .function;
        },
        .python => if (!member and original == .function and oneOf(word, "dict enumerate len list print range set str tuple zip")) return .builtin,
        else => {},
    }
    if (original == .function) return .function;
    // PascalCase is useful in type-oriented languages. Avoid all-caps
    // constants, Go's exported variables and ordinary JSON/prose.
    if ((lang == .zig or lang == .rust or lang == .cpp) and std.ascii.isUpper(word[0])) {
        for (word[1..]) |c| if (std.ascii.isLower(c)) return .type_name;
    }
    return .plain;
}

const Span = struct { len: usize, kind: Kind };

/// Rust's lifetimes, raw literals and nested comments need different
/// delimiters from those recognized by the shared C-family scanner.
fn rustSpan(s: Text) ?Span {
    if (s[0] == '\'' and s.len > 1 and nameStart(s[1])) {
        var i: usize = 2;
        while (i < s.len and (nameStart(s[i]) or std.ascii.isDigit(s[i]))) i += 1;
        if (i == s.len or s[i] != '\'') return .{ .len = i, .kind = .plain };
    }
    if (starts(s, "r#") and s.len > 2 and nameStart(s[2])) {
        var i: usize = 3;
        while (i < s.len and (nameStart(s[i]) or std.ascii.isDigit(s[i]))) i += 1;
        return .{ .len = i, .kind = if (starts(std.mem.trimLeft(u8, s[i..], " \t"), "(")) .function else .plain };
    }
    if (starts(s, "/*")) {
        var depth: usize = 1;
        var i: usize = 2;
        while (i < s.len and depth != 0) {
            if (starts(s[i..], "/*")) {
                depth += 1;
                i += 2;
            } else if (starts(s[i..], "*/")) {
                depth -= 1;
                i += 2;
            } else i += 1;
        }
        return .{ .len = i, .kind = .comment };
    }
    const prefix: usize = if (s[0] == 'r') 1 else if (starts(s, "br") or starts(s, "cr")) 2 else return null;
    var i = prefix;
    while (i < s.len and s[i] == '#') i += 1;
    if (i == s.len or s[i] != '"') return null;
    const hashes = s[prefix..i];
    i += 1;
    while (i < s.len) : (i += 1) {
        if (s[i] == '"' and starts(s[i + 1 ..], hashes)) return .{ .len = i + 1 + hashes.len, .kind = .string };
    }
    return .{ .len = s.len, .kind = .string };
}

fn nameStart(c: u8) bool {
    return c == '_' or c >= 128 or std.ascii.isAlphabetic(c);
}

test "only a recognized file extension enables code roles" {
    try std.testing.expectEqual(Language.zig, language(("d/" ** 10000) ++ "src/core.ZIG"));
    try std.testing.expectEqual(Language.rust, language("a\\src\\lib.rs"));
    for ([_]Text{ "", "go", "a.rs/go", "docs/notes.md", "c/readme", "README.txt", "test.py file" }) |path|
        try std.testing.expectEqual(Language.plain, language(path));
}

fn check(lang: Language, source: Text, expected: []const struct { Text, Kind }) !void {
    var it = Lexer.init(source, lang);
    var at: usize = 0;
    while (it.next()) |t| {
        try std.testing.expect(t.start == at and t.end > t.start and t.end <= source.len);
        at = t.end;
    }
    try std.testing.expectEqual(source.len, at);
    it = Lexer.init(source, lang);
    at = 0;
    for (expected) |e| {
        const i = std.mem.indexOfPos(u8, source, at, e[0]) orelse return error.MissingText;
        at = i + e[0].len;
        for (i..at) |offset| try std.testing.expectEqual(e[1], it.kindAt(offset));
    }
    try std.testing.expectEqual(Kind.plain, it.kindAt(source.len));
}

test "Zig byte offsets, arbitrary bit widths, quoted names, escapes and multiline string rows" {
    try check(.zig, "pub fn @\"align\"(n: u21) Glyph { return @intCast(0xFF); // 色", &.{
        .{ "pub", .keyword },      .{ "fn", .keyword },    .{ "@\"align\"", .function }, .{ "(", .operator },
        .{ "n", .plain },          .{ "u21", .type_name }, .{ "Glyph", .type_name },     .{ "return", .keyword },
        .{ "@intCast", .builtin }, .{ "0xFF", .number },   .{ "// 色", .comment },
    });
    try check(.zig, "const s = \"a\\\"//b\";", &.{ .{ "\"a\\\"//b\"", .string }, .{ ";", .operator } });
    try check(.zig, "  \\\\// bytes", &.{.{ "// bytes", .string }});
}

test "Rust borrows, characters, nested comments and raw delimiters" {
    try check(.rust, "pub fn parse<'a>(s: &'a str) -> Result<u8> { /* /* */ */ Ok(b'0') }", &.{
        .{ "parse", .function },   .{ "'a", .plain },     .{ "'a", .plain },            .{ "str", .type_name },
        .{ "Result", .type_name }, .{ "u8", .type_name }, .{ "/* /* */ */", .comment }, .{ "b'0'", .string },
    });
    try check(.rust, "if r#type != '色' { println!(r##\"a\"# //\"##); }", &.{
        .{ "r#type", .plain }, .{ "'色'", .string }, .{ "println", .function }, .{ "r##\"a\"# //\"##", .string }, .{ ";", .operator },
    });
}

test "Go raw strings, generics, builtins and receiver calls" {
    try check(.go, "func Copy[T any](s []T) int { return len(s) }", &.{
        .{ "func", .keyword }, .{ "Copy", .function }, .{ "any", .type_name }, .{ "int", .type_name }, .{ "len", .builtin },
    });
    try check(.go, "fmt.Print(`C:\\`) // path", &.{
        .{ "fmt", .plain }, .{ "Print", .function }, .{ "`C:\\`", .string }, .{ "// path", .comment },
    });
    try check(.go, "if ok { w.close() }", &.{ .{ "ok", .plain }, .{ "close", .function } });
}

test "shared lexer preserves object keys, Unicode identifiers and comment boundaries" {
    try check(.json, "{\"id\" : 1.2e-5}", &.{ .{ "\"id\"", .key }, .{ "1.2e-5", .number } });
    try check(.python, "print(文字, '#') # note", &.{ .{ "print", .builtin }, .{ "文字", .plain }, .{ "'#'", .string }, .{ "# note", .comment } });
    try check(.typescript, "cache.get(`//`)", &.{ .{ "get", .function }, .{ "`//`", .string } });
    try check(.c, "int main(void) {", &.{ .{ "int", .type_name }, .{ "main", .function }, .{ "void", .type_name } });
}

test "overlong rows and unsupported files have one plain token" {
    const line = "const " ++ ("a" ** max_line_bytes);
    var it = Lexer.init(line, .zig);
    try std.testing.expectEqual(Token{ .start = 0, .end = line.len, .kind = .plain }, it.next().?);
    try std.testing.expect(it.next() == null);
    try check(.plain, "fn main() // test", &.{.{ "fn main() // test", .plain }});
}

test "every prefix of malformed source advances and covers every byte" {
    const sample = "a\xff/\t'\xf0x # /*/*/ `\\` \\ @\" br##\"//\"#\"## r#fn 1.1e-2\x00";
    for (std.enums.values(Language)) |lang| {
        for (0..sample.len + 1) |end| try check(lang, sample[0..end], &.{});
    }
}

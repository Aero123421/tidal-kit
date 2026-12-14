//! Stream styled text, source code or a small Markdown dialect to a Canvas.
//! No allocations, no terminal I/O. Every displayed string goes through Canvas.
//! Lexers borrow their input. Links are styled labels, never navigation actions.
const std = @import("std");
const core = @import("core.zig");
const uni = @import("unicode.zig");
const widgets = @import("widgets.zig");
const palette = @import("palette.zig");
const Style = core.Style;
const Color = core.Color;
const Canvas = core.Canvas;
const Text = []const u8;

pub const Language = enum { plain, zig, javascript, typescript, python, json, rust, c, cpp, go, shell };

/// Accepts an extension, a file name, or the info string of a fenced code block.
pub fn language(name: Text) Language {
    const trimmed = std.mem.trim(u8, name, " \t\r\n");
    const start = if (std.mem.lastIndexOfAny(u8, trimmed, "/\\")) |i| i + 1 else 0;
    const base = trimmed[start..];
    const ext = if (std.mem.lastIndexOfScalar(u8, base, '.')) |i| base[i + 1 ..] else base[0 .. std.mem.indexOfAny(u8, base, " \t") orelse base.len];
    const pair = struct { Text, Language };
    for ([_]pair{
        .{ "zig", .zig },        .{ "zon", .zig },        .{ "js", .javascript },  .{ "javascript", .javascript },
        .{ "jsx", .javascript }, .{ "cjs", .javascript }, .{ "mjs", .javascript }, .{ "ts", .typescript },
        .{ "tsx", .typescript }, .{ "mts", .typescript }, .{ "cts", .typescript }, .{ "typescript", .typescript },
        .{ "py", .python },      .{ "pyi", .python },     .{ "python", .python },  .{ "json", .json },
        .{ "jsonl", .json },     .{ "rust", .rust },      .{ "rs", .rust },        .{ "c", .c },
        .{ "h", .c },            .{ "cpp", .cpp },        .{ "c++", .cpp },        .{ "cc", .cpp },
        .{ "cxx", .cpp },        .{ "hpp", .cpp },        .{ "go", .go },          .{ "golang", .go },
        .{ "sh", .shell },       .{ "bash", .shell },     .{ "shell", .shell },    .{ "zsh", .shell },
    }) |entry| if (std.ascii.eqlIgnoreCase(ext, entry[0])) return entry[1];
    return .plain;
}

pub const Theme = struct {
    bg: Color = 0x0b0e18,
    fg: Color = 0xe4e9f6,
    accent: Color = 0x69e1e5,
    keyword: Color = 0xc9a2ff,
    number: Color = 0xffba86,
    string: Color = 0x93e6bc,
    comment: Color = 0x8896b4,
    function: Color = 0x88c8ff,
    operator: Color = 0xb3b9d5,
    code_bg: Color = 0x151b2c,
    muted: Color = 0x96a0b8,

    /// Inherit the host's text, links and surfaces. Select syntax colors
    /// for both headings on the page and tokens on the inset code surface.
    pub fn fromBase(base: widgets.Theme) Theme {
        const surfaces = [_]Color{ base.bg, base.selected };
        const minimum = palette.textMinimum(base);
        const defaults = Theme{};
        return .{
            .bg = base.bg,
            .fg = base.fg,
            .accent = base.accent,
            .code_bg = base.selected,
            .muted = base.muted,
            .keyword = palette.semantic(&surfaces, defaults.keyword, 0x5c187c, minimum),
            .number = palette.semantic(&surfaces, defaults.number, 0x782600, minimum),
            .string = palette.semantic(&surfaces, defaults.string, 0x004326, minimum),
            .comment = palette.semantic(&surfaces, defaults.comment, 0x384158, minimum),
            .function = palette.semantic(&surfaces, defaults.function, 0x0b367c, minimum),
            .operator = palette.semantic(&surfaces, defaults.operator, 0x313648, minimum),
        };
    }

    pub fn normal(t: Theme) Style {
        return .{ .bg = t.bg, .fg = t.fg };
    }
};

pub const Kind = enum { plain, keyword, number, string, comment, function, operator, key, builtin };
pub const Token = struct {
    /// Half-open byte offsets into the input of the Lexer.
    start: usize,
    end: usize,
    kind: Kind,

    pub fn style(t: Token, theme: Theme) Style {
        const color = switch (t.kind) {
            .plain => theme.fg,
            .keyword => theme.keyword,
            .number => theme.number,
            .string => theme.string,
            .comment => theme.comment,
            .function => theme.function,
            .operator => theme.operator,
            .key, .builtin => theme.accent,
        };
        return .{ .bg = theme.bg, .fg = color, .attrs = .{ .italic = t.kind == .comment } };
    }
};

// Partition the keyword table by length at compile time. The lexer never
// walks the whole keyword string or builds a hash table at runtime.
fn isOneOf(word: Text, comptime words: Text) bool {
    const dict = comptime blk: {
        @setEvalBranchQuota(80_000);
        const n = 1 + std.mem.count(u8, words, " ");
        var pairs: [n]struct { Text } = undefined;
        var it = std.mem.tokenizeScalar(u8, words, ' ');
        for (&pairs) |*pair| pair.* = .{it.next().?};
        break :blk std.StaticStringMap(void).initComptime(pairs);
    };
    return dict.has(word);
}

fn keyword(word: Text, lang: Language) bool {
    if (word.len > 16 or word.len == 0) return false;
    return switch (lang) {
        .plain => false,
        .zig => isOneOf(word, "addrspace align allowzero and anyframe anytype asm async await break callconv catch comptime const continue defer else enum errdefer error export extern false fn for if inline linksection noalias noinline nosuspend null opaque or orelse packed pub resume return struct suspend switch test threadlocal true try undefined union unreachable usingnamespace var volatile while"),
        .javascript, .typescript => isOneOf(word, "abstract any as async await bigint boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let module namespace never new null number object of override private protected public readonly return satisfies set static string super switch symbol this throw true try type typeof undefined unknown var void while with yield"),
        .python => isOneOf(word, "False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield"),
        .json => isOneOf(word, "false null true"),
        .rust => isOneOf(word, "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
        .c, .cpp => isOneOf(word, "alignas auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for friend if inline int long namespace new nullptr NULL operator override private protected public register return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void volatile while"),
        .go => isOneOf(word, "break case chan const continue default defer else fallthrough false for func go goto if import interface map nil package range return select struct switch true type var"),
        .shell => isOneOf(word, "case do done elif else esac exit export fi for function if in local readonly return select then time until while"),
    };
}

fn nameStart(ch: u8) bool {
    return std.ascii.isAlphabetic(ch) or ch == '_' or ch >= 128;
}
fn nameByte(ch: u8) bool {
    return nameStart(ch) or std.ascii.isDigit(ch);
}

pub const LexState = enum { normal, block_comment, triple_single, triple_double, template };

/// Iterate one logical line. Carry state between lines with initState for
/// block comments, Python triple quotes and JS template strings.
pub const Lexer = struct {
    line: Text,
    lang: Language,
    offset: usize = 0,
    state: LexState = .normal,

    pub fn init(line: Text, lang: Language) Lexer {
        return .{ .line = line, .lang = lang };
    }
    pub fn initState(line: Text, lang: Language, state: LexState) Lexer {
        return .{ .line = line, .lang = lang, .state = state };
    }

    fn finish(self: *Lexer, kind: Kind, end: usize) Token {
        const t = Token{ .start = self.offset, .end = end, .kind = kind };
        self.offset = end;
        return t;
    }
    fn multiline(self: *Lexer, from: usize) Token {
        const comment = self.state == .block_comment;
        const stop: Text = switch (self.state) {
            .block_comment => "*/",
            .triple_double => "\"\"\"",
            .triple_single => "'''",
            .template => "`",
            .normal => unreachable,
        };
        var i = from;
        while (i < self.line.len) {
            if (!comment and self.line[i] == '\\' and i + 1 < self.line.len) {
                i += 2;
                continue;
            }
            if (std.mem.startsWith(u8, self.line[i..], stop)) {
                self.state = .normal;
                i += stop.len;
                break;
            }
            i += 1;
        }
        return self.finish(if (comment) .comment else .string, i);
    }
    pub fn next(self: *Lexer) ?Token {
        const s = self.line;
        const at = self.offset;
        if (at >= s.len) return null;
        if (self.lang == .plain) return self.finish(.plain, s.len);
        if (self.state != .normal) return self.multiline(at);
        const ch = s[at];
        var i = at + 1;
        if (ch == ' ' or ch == '\t') {
            while (i < s.len and (s[i] == ' ' or s[i] == '\t')) i += 1;
            return self.finish(.plain, i);
        }
        const python = self.lang == .python;
        const hash = python or self.lang == .shell;
        if (hash and ch == '#') return self.finish(.comment, s.len);
        if (!hash and self.lang != .json and ch == '/' and i < s.len) {
            if (s[i] == '/') return self.finish(.comment, s.len);
            if (s[i] == '*' and self.lang != .zig) {
                self.state = .block_comment;
                return self.multiline(i + 1);
            }
        }
        if (self.lang == .zig and ch == '\\' and i < s.len and s[i] == '\\') return self.finish(.string, s.len);
        if (ch == '\'' or ch == '"' or ch == '`') {
            if (python and i + 1 < s.len and s[i] == ch and s[i + 1] == ch) {
                self.state = if (ch == '\'') .triple_single else .triple_double;
                return self.multiline(i + 2);
            }
            if (ch == '`' and (self.lang == .javascript or self.lang == .typescript or self.lang == .go)) {
                self.state = .template;
                return self.multiline(i);
            }
            while (i < s.len) {
                if (s[i] == '\\' and i + 1 < s.len) {
                    i += 2;
                    continue;
                }
                i += 1;
                if (s[i - 1] == ch) break;
            }
            if (self.lang == .json and std.mem.startsWith(u8, std.mem.trimLeft(u8, s[i..], " \t"), ":"))
                return self.finish(.key, i);
            return self.finish(.string, i);
        }
        if (std.ascii.isDigit(ch)) {
            const hex = ch == '0' and i < s.len and std.ascii.toLower(s[i]) == 'x';
            while (i < s.len) {
                const b = s[i];
                if (std.ascii.isAlphanumeric(b) or b == '_') {
                    i += 1;
                    continue;
                }
                if (b == '.' and i + 1 < s.len and std.ascii.isDigit(s[i + 1])) {
                    i += 1;
                    continue;
                }
                if ((b == '+' or b == '-') and std.ascii.toLower(s[i - 1]) == @as(u8, if (hex) 'p' else 'e')) {
                    i += 1;
                    continue;
                }
                break;
            }
            return self.finish(.number, i);
        }
        const builtin = (ch == '@' and (self.lang == .zig or python)) or (ch == '#' and (self.lang == .c or self.lang == .cpp)) or (ch == '$' and self.lang == .shell);
        if (nameStart(ch) or builtin) {
            while (i < s.len and nameByte(s[i])) i += 1;
            if (builtin) return self.finish(.builtin, i);
            if (keyword(s[at..i], self.lang)) return self.finish(.keyword, i);
            const tail = std.mem.trimLeft(u8, s[i..], " \t");
            if (tail.len > 0 and (tail[0] == '(' or (self.lang == .rust and tail[0] == '!'))) return self.finish(.function, i);
            return self.finish(.plain, i);
        }
        return self.finish(.operator, i);
    }
};

/// A single clipped source line. Tabs stop at 4 columns. Returns columns
/// painted. The bounded lookahead prevents work proportional to hidden tails.
pub fn codeLine(c: Canvas, source: Text, lang: Language, theme: Theme) usize {
    if (c.w == 0 or c.h == 0) return 0;
    const cap = @min(c.w * uni.max_glyph_bytes + 128, source.len);
    const line = source[0 .. std.mem.indexOfAny(u8, source[0..cap], "\r\n") orelse cap];
    var lexer = Lexer.init(line, lang);
    var x: usize = 0;
    var pos: usize = 0;
    while (lexer.next()) |t| {
        const style = t.style(theme);
        while (pos < t.end and x < c.w) {
            if (line[pos] == '\t') {
                const n = @min(4 - x % 4, c.w - x);
                c.fill(.{ .x = x, .w = n, .h = 1 }, ' ', style);
                x += n;
                pos += 1;
            } else {
                const g = uni.next(line[pos..]).?;
                if (g.width > c.w - x) return x;
                x += c.text(x, 0, line[pos..][0..g.len], style);
                pos += g.len;
            }
        }
        if (x == c.w) break;
    }
    return x;
}

pub const Span = struct { text: Text, style: Style };

// A fragmented stream can split a scalar, a combining mark, or even
// an entire family emoji across styles. Only copy near a run boundary.
const SpanCursor = struct {
    runs: []const Span,
    offset: usize = 0,

    fn advance(self: *SpanCursor, n: usize) void {
        self.offset += n;
        while (self.runs.len != 0 and self.offset >= self.runs[0].text.len) {
            self.offset -= self.runs[0].text.len;
            self.runs = self.runs[1..];
        }
    }

    fn peek(self: SpanCursor, buf: *[uni.max_glyph_bytes]u8) Text {
        const head = self.runs[0].text[self.offset..];
        if (self.runs.len == 1 or head.len >= buf.len or
            (head.len > 1 and head[0] < 128 and head[1] < 128)) return head;
        @memcpy(buf[0..head.len], head);
        var used = head.len;
        for (self.runs[1..]) |r| {
            const n = @min(r.text.len, buf.len - used);
            @memcpy(buf[used..][0..n], r.text[0..n]);
            used += n;
            if (used == buf.len) break;
        }
        return buf[0..used];
    }
};

/// Draw adjacent styled runs on one line. Returns columns drawn. Runs may
/// split a glyph at any byte. The style of its first byte covers the glyph.
pub fn spans(c: Canvas, runs: []const Span) usize {
    if (c.w == 0 or c.h == 0) return 0;
    var cursor = SpanCursor{ .runs = runs };
    var buf: [uni.max_glyph_bytes]u8 = undefined;
    var x: usize = 0;
    cursor.advance(0);
    while (cursor.runs.len != 0) {
        const bytes = cursor.peek(&buf);
        const glyph = uni.next(bytes).?;
        if (glyph.width > c.w - x) break;
        x += c.text(x, 0, bytes[0..glyph.len], cursor.runs[0].style);
        if (x == c.w) break;
        cursor.advance(glyph.len);
    }
    return x;
}

// A streaming line builder shared by the measurement and painting paths.
// rows counts opened lines. No buffer is proportional to the input length.
const Flow = struct {
    canvas: ?Canvas,
    columns: usize,
    theme: Theme,
    skip: usize = 0,
    rows: usize = 0,
    x: usize = 0,
    indent: usize = 0,
    marker: u21 = 0,
    code: bool = false,
    pending: ?Style = null,

    fn stop(f: *const Flow) bool {
        if (f.canvas) |c| return f.rows -| f.skip > c.h;
        return false;
    }
    fn visible(f: *const Flow) usize {
        return if (f.canvas) |c| @min(c.h, f.rows -| f.skip) else f.rows;
    }
    fn current(f: *const Flow) ?Canvas {
        const c = f.canvas orelse return null;
        if (f.rows <= f.skip or f.stop()) return null;
        return c.view(.{ .y = f.rows - f.skip - 1, .w = c.w, .h = 1 });
    }
    fn newRow(f: *Flow) void {
        f.rows +|= 1;
        f.x = f.indent;
        f.pending = null;
        if (f.current()) |r| {
            if (f.code) r.clear(.{ .bg = f.theme.code_bg, .fg = f.theme.fg });
            if (f.marker != 0 and f.indent > 0) r.put(0, 0, f.marker, .{ .fg = f.theme.accent, .bg = if (f.code) f.theme.code_bg else f.theme.bg });
        }
    }
    fn begin(f: *Flow, indent: usize, marker: u21, code: bool) void {
        f.indent = if (indent + 2 <= f.columns) indent else 0;
        f.marker = marker;
        f.code = code;
        f.newRow();
    }
    /// Render exactly one validated-width glyph. A one-column viewport uses
    /// an ellipsis for a glyph which physically cannot fit.
    fn glyph(f: *Flow, bytes: Text, cells: u2, style: Style) void {
        const too_wide = cells > f.columns - f.indent;
        const n: usize = if (too_wide) 1 else cells;
        if (n > f.columns - f.x) f.newRow();
        if (f.current()) |row| _ = row.text(f.x, 0, if (too_wide) "…" else bytes, style);
        f.x += n;
    }
    fn verbatim(f: *Flow, bytes: Text, style: Style) void {
        var rem = bytes;
        while (uni.next(rem)) |g| {
            if (f.stop()) return;
            if (rem[0] == '\t') {
                const n = 4 - (f.x - f.indent) % 4;
                for (0..n) |_| f.glyph(" ", 1, style);
            } else f.glyph(rem[0..g.len], g.width, style);
            rem = rem[g.len..];
        }
    }
    /// Prefer breaking at whitespace. Look ahead no farther than the current
    /// row's remaining cell budget. CJK or a long unbroken word wraps by glyph.
    fn words(f: *Flow, bytes: Text, style: Style) void {
        var rem = bytes;
        while (rem.len > 0 and !f.stop()) {
            if (rem[0] == ' ' or rem[0] == '\t') {
                if (f.x > f.indent) f.pending = style;
                rem = rem[1..];
                continue;
            }
            if (f.pending) |space_style| {
                var budget = f.columns - f.x;
                var peek = rem;
                while (peek.len > 0 and peek[0] != ' ' and peek[0] != '\t') {
                    const g = uni.next(peek).?;
                    if (g.width >= budget) {
                        budget = 0;
                        break;
                    }
                    budget -= g.width;
                    peek = peek[g.len..];
                }
                if (budget == 0) f.newRow() else f.glyph(" ", 1, space_style);
                f.pending = null;
            }
            while (rem.len > 0 and rem[0] != ' ' and rem[0] != '\t' and !f.stop()) {
                const g = uni.next(rem).?;
                f.glyph(rem[0..g.len], g.width, style);
                rem = rem[g.len..];
            }
        }
    }
    fn codeRow(f: *Flow, source: Text, lang: Language, state: *LexState) void {
        f.begin(2, '│', true);
        if (f.stop()) return;
        var colors = f.theme;
        colors.bg = colors.code_bg;
        // Do not lex invisible tails of a very long string/comment token.
        // Allow a whole display glyph per column before clipping the source.
        const cap = if (f.canvas) |c| @min(source.len, ((f.skip +| c.h -| f.rows) +| 1) *| f.columns *| uni.max_glyph_bytes +| 128) else source.len;
        var lex = Lexer.initState(source[0..cap], lang, state.*);
        var pos: usize = 0;
        while (lex.next()) |t| {
            const style = t.style(colors);
            while (pos < t.end and !f.stop()) {
                const g = uni.next(source[pos..]).?;
                if (source[pos] == '\t') f.verbatim("\t", style) else f.glyph(source[pos..][0..g.len], g.width, style);
                pos += g.len;
            }
            if (f.stop()) return;
        }
        state.* = lex.state;
    }
    fn divider(f: *Flow, top: bool, label: Text) void {
        f.begin(0, 0, true);
        if (f.current()) |r| {
            const bar = Style{ .fg = palette.divider(f.theme.code_bg, f.theme.accent), .bg = f.theme.code_bg };
            r.fill(r.bounds(), '─', bar);
            r.put(0, 0, if (top) '╭' else '╰', bar);
            if (top and label.len > 0 and r.w > 4) {
                const sub = r.view(.{ .x = 2, .w = r.w - 3, .h = 1 });
                const n = sub.text(0, 0, label, .{ .fg = f.theme.accent, .bg = bar.bg, .attrs = .{ .bold = true } });
                r.put(n + 2, 0, ' ', bar);
                r.put(1, 0, ' ', bar);
            }
        }
    }
};

fn starts(text: Text, prefix: Text) bool {
    return std.mem.startsWith(u8, text, prefix);
}

/// Recognize one inline marker without scanning the remainder of a huge
/// line for every unmatched delimiter. Limit recursive nesting explicitly.
const Mark = struct { body: Text, consumed: usize, style: Style, literal: bool = false };
fn inlineMark(bytes: Text, base: Style, t: Theme) ?Mark {
    if (bytes.len < 2) return null;
    const s = bytes[0..@min(2048, bytes.len)];
    var style = base;
    switch (s[0]) {
        '\\' => {
            if (std.mem.indexOfScalar(u8, "\\*_`[]~", s[1]) == null) return null;
            return .{ .body = s[1..2], .consumed = 2, .style = style, .literal = true };
        },
        '[' => {
            const mid = std.mem.indexOf(u8, s, "](") orelse return null;
            const end = std.mem.indexOfScalarPos(u8, s, mid + 2, ')') orelse return null;
            if (mid < 2) return null;
            style.fg = t.accent;
            style.attrs.underline = true;
            return .{ .body = s[1..mid], .consumed = end + 1, .style = style };
        },
        '*', '_', '~', '`' => {},
        else => return null,
    }
    const doubled = s[0] == s[1] and s[0] != '`';
    const n: usize = if (doubled) 2 else 1;
    if (s[0] == '~' and !doubled) return null;
    const end = std.mem.indexOfPos(u8, s, n, s[0..n]) orelse return null;
    if (end == n) return null;
    switch (s[0]) {
        '`' => {
            style.fg = t.number;
            style.bg = t.code_bg;
        },
        '~' => style.attrs.strike = true,
        else => {
            if (s[n] == ' ' or s[end - 1] == ' ') return null;
            if (doubled) style.attrs.bold = true else style.attrs.italic = true;
        },
    }
    return .{ .body = s[n..end], .consumed = end + n, .style = style, .literal = s[0] == '`' };
}

fn inlineText(f: *Flow, s: Text, style: Style, depth: usize) void {
    if (depth >= 4) {
        f.words(s, style);
        return;
    }
    var pos: usize = 0;
    var begin: usize = 0;
    while (pos < s.len and !f.stop()) {
        // Never split the bytes of a UTF-8 codepoint or a keycap glyph.
        const g = uni.next(s[pos..]).?;
        if (g.len == 1 and !(s[pos] == '_' and pos > 0 and nameByte(s[pos - 1]))) {
            if (inlineMark(s[pos..], style, f.theme)) |m| {
                f.words(s[begin..pos], style);
                if (m.literal and s[pos] == '`') {
                    if (f.pending) |space_style| {
                        if (uni.width(m.body) >= f.columns - f.x) f.newRow() else f.glyph(" ", 1, space_style);
                        f.pending = null;
                    }
                    f.verbatim(m.body, m.style);
                } else if (m.literal) f.words(m.body, m.style) else inlineText(f, m.body, m.style, depth + 1);
                pos += m.consumed;
                begin = pos;
                continue;
            }
        }
        pos += g.len;
        if (pos - begin >= 256) {
            f.words(s[begin..pos], style);
            begin = pos;
        }
    }
    f.words(s[begin..], style);
}

fn lineBlock(f: *Flow, s: Text) void {
    const t = f.theme;
    var style = t.normal();
    if (std.mem.eql(u8, s, "---") or std.mem.eql(u8, s, "***") or std.mem.eql(u8, s, "___")) {
        f.begin(0, 0, false);
        if (f.current()) |r| r.fill(r.bounds(), '─', .{ .fg = palette.divider(t.bg, t.muted), .bg = t.bg });
        return;
    }
    var level: usize = 0;
    while (level < s.len and s[level] == '#') level += 1;
    if (level > 0 and level <= 6 and level < s.len and s[level] == ' ') {
        f.begin(0, 0, false);
        style.fg = if (level == 1) t.accent else if (level <= 3) t.function else t.fg;
        style.attrs.bold = true;
        inlineText(f, s[level + 1 ..], style, 0);
        return;
    }
    if (starts(s, "> ") or std.mem.eql(u8, s, ">")) {
        f.begin(2, '│', false);
        style.fg = t.muted;
        inlineText(f, s[@min(s.len, 2)..], style, 0);
        return;
    }
    var skip: usize = 0;
    var symbol: Text = "";
    if (starts(s, "- ") or starts(s, "+ ") or starts(s, "* ")) {
        skip = 2;
        symbol = "•";
        if (starts(s[2..], "[ ] ")) {
            skip += 4;
            symbol = "□";
        }
        if (starts(s[2..], "[x] ") or starts(s[2..], "[X] ")) {
            skip += 4;
            symbol = "✓";
        }
    } else {
        var n: usize = 0;
        while (n < s.len and n < 9 and std.ascii.isDigit(s[n])) n += 1;
        if (n > 0 and (starts(s[n..], ". ") or starts(s[n..], ") "))) {
            skip = n + 2;
            symbol = s[0 .. n + 1];
        }
    }
    if (skip != 0) {
        f.begin(uni.width(symbol) + 1, 0, false);
        if (f.indent != 0) if (f.current()) |row| {
            _ = row.text(0, 0, symbol, .{ .fg = t.accent, .bg = t.bg });
        };
        inlineText(f, s[skip..], style, 0);
    } else {
        f.begin(0, 0, false);
        inlineText(f, s, style, 0);
    }
}

fn parse(f: *Flow, source: Text) void {
    if (f.columns == 0) return;
    var rem = source;
    var fence: ?u8 = null;
    var lang: Language = .plain;
    var state: LexState = .normal;
    while (rem.len > 0 and !f.stop()) {
        const n = std.mem.indexOfAny(u8, rem, "\n\r") orelse rem.len;
        const raw = rem[0..n];
        rem = rem[n..];
        if (starts(rem, "\r")) rem = rem[1..];
        if (starts(rem, "\n")) rem = rem[1..];
        const line = std.mem.trim(u8, raw, " \t");
        const marker_byte = if (starts(line, "```") or starts(line, "~~~")) line[0] else 0;
        if (fence) |ch| {
            if (marker_byte == ch and line.len == 3) {
                f.divider(false, "");
                fence = null;
            } else f.codeRow(raw, lang, &state);
        } else if (marker_byte != 0) {
            fence = marker_byte;
            const label = std.mem.trim(u8, line[3..], " \t");
            lang = language(label);
            state = .normal;
            f.divider(true, label);
        } else lineBlock(f, line);
    }
}

/// Clear the canvas and draw Markdown from the beginning. Returns visible rows.
pub fn markdown(c: Canvas, source: Text, theme: Theme) usize {
    return markdownAt(c, source, 0, theme);
}

/// Draw from a wrapped row offset. Reflows from the start for correct
/// formatting across a viewport boundary. Use virtual.Viewport for large logs.
pub fn markdownAt(c: Canvas, source: Text, first_visible_row: usize, theme: Theme) usize {
    if (c.w == 0 or c.h == 0) return 0;
    c.clear(theme.normal());
    var f = Flow{ .canvas = c, .columns = c.w, .theme = theme, .skip = first_visible_row };
    parse(&f, source);
    return f.visible();
}

/// Wrapped height without allocating a grid or producing output.
pub fn markdownHeight(columns: usize, source: Text) usize {
    var f = Flow{ .canvas = null, .columns = columns, .theme = .{} };
    parse(&f, source);
    return f.rows;
}

const expect = std.testing.expect;
const testAllocator = std.testing.allocator;

test "language detection and lexer token coverage" {
    try expect(language("src/lexer.zig") == .zig and language("docs/新規.PY") == .python);
    try expect(language("tsx") == .typescript and language("text") == .plain);
    var lex = Lexer.init("const n = @as(u8, 42); // 試験", .zig);
    var count: usize = 0;
    var end: usize = 0;
    while (lex.next()) |token| {
        try expect(token.start == end and token.end > token.start);
        end = token.end;
        const data = lex.line[token.start..token.end];
        if (std.mem.eql(u8, data, "const")) try expect(token.kind == .keyword);
        if (std.mem.eql(u8, data, "@as")) try expect(token.kind == .builtin);
        if (std.mem.eql(u8, data, "42")) try expect(token.kind == .number);
        if (starts(data, "//")) try expect(token.kind == .comment);
        count += 1;
    }
    try expect(count > 10 and end == lex.line.len);
    var js = Lexer.init("/* first line", .javascript);
    try expect(js.next().?.kind == .comment and js.state == .block_comment);
    var next = Lexer.initState("second */const x = '/*';", .javascript, js.state);
    try expect(next.next().?.kind == .comment and next.state == .normal);
    try expect(next.next().?.kind == .keyword);
    var py = Lexer.init("def hello(a): # comment", .python);
    try expect(py.next().?.kind == .keyword);
    _ = py.next();
    try expect(py.next().?.kind == .function);
    var json = Lexer.init("\"ne\\\"sted\":true", .json);
    try expect(json.next().?.kind == .key);
}
test "code and spans wrap only at glyph boundaries" {
    var grid = try core.Grid.init(testAllocator, 14, 2);
    defer grid.deinit();
    const c = grid.canvas();
    try expect(codeLine(c, "fn\t海\r\nmore", .zig, .{}) == 6);
    try expect(c.get(0, 0).style.fg == (Theme{}).keyword and c.get(4, 0).cp == '海');
    try expect(codeLine(c, "1\u{301}#\u{fe0f}\u{20e3}", .zig, .{}) == 3);
    try expect(c.get(0, 0).tail.a == 0x301);
    const limited = c.view(.{ .w = 3, .h = 1 });
    try expect(spans(limited, &.{ .{ .text = "ab", .style = .{ .fg = 123 } }, .{ .text = "海", .style = .{} } }) == 2);
    try expect(c.get(1, 0).style.fg == 123);
}
test "inert links, headings, list prefixes, quote and inline styles" {
    var grid = try core.Grid.init(testAllocator, 42, 10);
    defer grid.deinit();
    const c = grid.canvas();
    const s = "# Tidal\r\n- [x] **done**\n> _note_\n1. [docs](https://example.invalid)\n\n`zig` ~~old~~\n---\npath_with_underscores";
    try expect(markdown(c, s, .{}) == 8);
    try expect(c.get(0, 0).cp == 'T' and c.get(0, 0).style.attrs.bold);
    try expect(c.get(0, 1).cp == '✓' and c.get(2, 1).style.attrs.bold);
    try expect(c.get(0, 2).cp == '│' and c.get(2, 2).style.attrs.italic);
    try expect(c.get(3, 3).cp == 'd' and c.get(3, 3).style.attrs.underline);
    try expect(c.get(7, 3).cp == ' ');
    try expect(c.get(0, 5).style.bg == (Theme{}).code_bg and c.get(4, 5).style.attrs.strike);
    try expect(c.get(6, 6).cp == '─');
    try expect(c.get(4, 7).cp == '_');
}
test "word wrap, glyph width, one-column and empty views" {
    var grid = try core.Grid.init(testAllocator, 7, 8);
    defer grid.deinit();
    const c = grid.canvas();
    const s = "abc defg 海猫\r\nA\x1b]B";
    try expect(markdown(c, s, .{}) == 4);
    try expect(c.get(0, 1).cp == 'd' and c.get(0, 2).cp == '海');
    try expect(c.get(1, 3).cp == 0xfffd);
    try expect(markdown(c.view(.{ .w = 1, .h = 7 }), "海\n> 海\n- 海", .{}) == 3);
    try expect(c.get(0, 2).cp == '…');
    try expect(markdown(c.view(.{}), s, .{}) == 0 and markdownHeight(0, s) == 0);
    try expect(markdown(c, "", .{}) == 0);
    try expect(markdownHeight(7, "one\n") == 1);
}
test "code line lookahead does not split dense multi-person emoji" {
    const cluster = "🧑🏻‍❤️‍💋‍🧑🏼";
    const text = cluster ** 64 ++ "!";
    var grid = try core.Grid.init(testAllocator, 129, 1);
    defer grid.deinit();
    try expect(codeLine(grid.canvas(), text, .plain, .{}) == grid.w);
    try expect(grid.canvas().get(128, 0).cp == '!');
    var output: [text.len]u8 = undefined;
    const n = @import("snapshot.zig").copy(&grid, &output);
    try std.testing.expectEqualStrings(text, output[0..n]);
}

test "fenced code comments carry through viewport boundaries" {
    var grid = try core.Grid.init(testAllocator, 24, 8);
    defer grid.deinit();
    const c = grid.canvas();
    const s = "intro\n```js\n/* first\nnext */const a=1;\n```\nbye";
    try expect(markdownAt(c, s, 3, .{}) == 3);
    try expect(c.get(2, 0).cp == 'n' and c.get(2, 0).style.fg == (Theme{}).comment);
    try expect(c.get(9, 0).cp == 'c' and c.get(9, 0).style.fg == (Theme{}).keyword);
    try expect(c.get(0, 1).cp == '╰' and c.get(0, 2).cp == 'b');
    try expect(markdownAt(c, s, 999, .{}) == 0 and c.get(0, 0).cp == ' ');
}
test "measurement, full rendering and arbitrary wrapped slices agree" {
    var grid = try core.Grid.init(testAllocator, 28, 120);
    defer grid.deinit();
    var partial = try core.Grid.init(testAllocator, 28, 4);
    defer partial.deinit();
    const src = "# A\n**abc [猫](x)**\n- [ ] テスト 名前\n> かなe\u{301}\n~~~zig\nconst x=\t\"ab\";\n~~~\n[bad\x80 ~~ok~~\n\n***";
    for (1..29) |cols| {
        const full = grid.canvas().view(.{ .w = cols, .h = 120 });
        const small = partial.canvas().view(.{ .w = cols, .h = 4 });
        const n = markdownHeight(cols, src);
        try expect(markdown(full, src, .{}) == n);
        for (0..n + 1) |i| {
            const painted = markdownAt(small, src, i, .{});
            try expect(painted == @min(4, n - i));
            for (0..painted) |y| for (0..cols) |x| {
                try expect(full.get(x, y + i).eql(small.get(x, y)));
            };
        }
    }
}

test "source tabs and inline literal spaces are preserved" {
    var grid = try core.Grid.init(testAllocator, 20, 7);
    defer grid.deinit();
    const c = grid.canvas();
    const s = "a `m  n` b\n~~~py\n\tprint(42)\n~~~";
    try expect(markdown(c, s, .{}) == 4);
    try expect(c.get(2, 0).cp == 'm' and c.get(5, 0).cp == 'n' and c.get(7, 0).cp == 'b');
    try expect(c.get(6, 2).cp == 'p' and c.get(6, 2).style.fg == (Theme{}).function);
    try expect(c.get(12, 2).style.fg == (Theme{}).number);
}

test "all language lexers advance on mixed text and malformed bytes" {
    var prng = std.Random.DefaultPrng.init(0xc00151);
    const rng = prng.random();
    var bytes: [127]u8 = undefined;
    var grid = try core.Grid.init(testAllocator, 16, 3);
    defer grid.deinit();
    for (0..96) |i| {
        const n = i + 1;
        rng.bytes(bytes[0..n]);
        const src = bytes[0..n];
        const cols = 1 + i % 16;
        const c = grid.canvas().view(.{ .w = cols, .h = 3 });
        for (std.enums.values(Language)) |lang| {
            var l = Lexer.init(src, lang);
            var at: usize = 0;
            while (l.next()) |tok| {
                try expect(tok.start == at and tok.end > at and tok.end <= src.len);
                at = tok.end;
            }
            try expect(at == src.len);
            try expect(codeLine(c, src, lang, .{}) <= cols);
        }
        const rows = markdownHeight(cols, src);
        try expect(markdownAt(c, src, 1, .{}) == @min(3, rows -| 1));
    }
}

test "fragmented agent output preserves UTF-8, glyph style and clipping" {
    const source = "Aか\u{3099}ｶﾞ葛\u{e0101}🧑🏾‍💻👨‍👩‍👧‍👦🇯🇵#️⃣e\u{301}Z";
    var runs: [source.len * 2 + 1]Span = @splat(.{ .text = "", .style = .{} });
    for (0..source.len) |i| {
        runs[2 * i + 1] = .{ .text = source[i..][0..1], .style = .{ .fg = @intCast(i + 1) } };
    }
    var grid = try core.Grid.init(testAllocator, 40, 2);
    defer grid.deinit();
    const c = grid.canvas();
    for (0..uni.width(source) + 2) |cols| {
        c.clear(.{});
        const row = c.view(.{ .w = cols, .h = 1 });
        const drawn = spans(row, &runs);
        var x: usize = 0;
        var i: usize = 0;
        while (uni.next(source[i..])) |g| {
            if (x + g.width > cols) break;
            x += c.text(x, 1, source[i..][0..g.len], .{ .fg = @intCast(i + 1) });
            i += g.len;
        }
        try expect(drawn == x);
        for (0..c.w) |col| try expect(c.get(col, 0).eql(c.get(col, 1)));
    }
}

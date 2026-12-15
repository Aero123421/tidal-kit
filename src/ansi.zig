//! Read-only display of a single ANSI-styled log line. No allocation, terminal
//! access or state carried between calls for drawLine. IndexedLine optionally
//! caches long, immutable input. Only SGR can affect the cell style.
//! Unsupported attributes and SGR payloads over 128 bytes are ignored.
//! LF ends the line. CR and other controls (except tab) are discarded. An
//! unterminated control string consumes the rest of the line. Invalid UTF-8
//! follows Canvas.text's replacement policy, except for standalone C1 bytes.
const std = @import("std");
const core = @import("core.zig");
const uni = @import("unicode.zig");

pub const Options = struct {
    /// Initial style and destination of all SGR resets.
    style: core.Style = .{},
    /// Columns to skip from the start of the line.
    scroll: usize = 0,
    /// Tabs advance to the next multiple of this value. Zero means one.
    tab_stop: u8 = 4,
    /// foreground protects the base background and reverse attribute.
    /// plain ignores all SGR, including attributes.
    colors: enum { all, foreground, plain } = .all,
    /// Override the style at [start, end) before scrolling, even in plain
    /// mode. Touching either column of a wide glyph highlights both.
    highlight: ?Highlight = null,
    /// Paint … in the last cell when further visible text is clipped.
    /// Trailing control sequences alone never trigger the marker.
    ellipsis: bool = false,
};

/// Paint row zero, returning the visible columns written. A tab or the visible
/// half of a clipped wide glyph paints styled spaces. Remaining cells are
/// untouched. A glyph spanning multiple styles uses the first scalar's style.
pub fn drawLine(c: core.Canvas, bytes: []const u8, options: Options) usize {
    if (c.w == 0 or c.h == 0) return 0;
    return drawFrom(c, .{ .rest = bytes, .style = options.style }, options, 0);
}

fn drawFrom(c: core.Canvas, start: Reader, options: Options, column: usize) usize {
    const edge = options.scroll +| c.w;
    const painted = walk(c, start, options, column, edge +| @intFromBool(options.ellipsis));
    if (painted > c.w) c.put(c.w - 1, 0, '…', options.style);
    return @min(painted, c.w);
}

/// Copy the unstyled text of one line into disjoint caller storage.
/// Applies the same control, replacement and tab rules as drawLine. The
/// returned slice borrows dest. A short buffer keeps whole display glyphs
/// and as many expanded spaces as fit. Hidden bytes alone never truncate.
pub fn plainText(bytes: []const u8, dest: []u8, tab_stop: u8) struct { text: []const u8, truncated: bool } {
    const options = Options{ .tab_stop = tab_stop, .colors = .plain };
    var reader = Reader{ .rest = bytes, .style = options.style };
    var buf: [uni.max_glyph_bytes]u8 = undefined;
    var col: usize = 0;
    var used: usize = 0;
    while (reader.next(&buf, options, col, 256)) |run| {
        const out = dest[used..];
        const size = if (run.kind == .spaces) run.size else run.text.len;
        const n = if (run.kind == .glyph and size > out.len) 0 else @min(size, out.len);
        if (run.kind == .spaces) @memset(out[0..n], ' ') else @memcpy(out[0..n], run.text[0..n]);
        used += n;
        if (n < size) return .{ .text = dest[0..used], .truncated = true };
        col +|= run.size;
    }
    return .{ .text = dest[0..used], .truncated = false };
}

/// Measure the same line without clipping. Saturates at maxInt(usize).
pub fn width(bytes: []const u8, tab_stop: u8) usize {
    return widthAtMost(bytes, tab_stop, std.math.maxInt(usize));
}

/// Return the lesser of width and limit. Stop at the requested cell so
/// panning one step does not need to measure an entire long record.
pub fn widthAtMost(bytes: []const u8, tab_stop: u8, limit: usize) usize {
    return walk(null, .{ .rest = bytes, .style = .{} }, .{ .tab_stop = tab_stop, .colors = .plain }, 0, limit);
}

/// Compile once for the entire log. Owns the folded pattern. Query.init
/// accepts up to 512 UTF-8 bytes of literal text, without normalization.
pub const Query = @import("casefold.zig").Pattern;
/// Half-open display columns before horizontal scrolling.
pub const Match = struct { start: usize, end: usize };
pub const Highlight = struct { start: usize, end: usize, style: core.Style };

const Search = struct {
    query: *const Query,
    matched: usize = 0,
    next: usize = 0,
    result: ?Match = null,
    // KMP can keep part of a match after a mismatch. Remember each recent
    // scalar's source column so a fallback never has to rescan the input.
    starts: [Query.capacity]usize = undefined,

    inline fn feed(self: *Search, cp: u21, start: usize, end: usize) bool {
        self.matched = self.query.advance(self.matched, cp);
        if (self.matched == 0) return false;
        self.starts[self.next] = start;
        self.next = (self.next + 1) % Query.capacity;
        if (self.matched != self.query.len) return false;
        self.result = .{ .start = self.starts[(self.next + Query.capacity - self.matched) % Query.capacity], .end = end };
        // A later occurrence can overlap the current one, as in aba in ababa.
        self.matched = self.query.fallback[self.matched - 1];
        return true;
    }
};

/// Find the first visible occurrence in the requested direction. By default
/// search uses Unicode 17.0.0 simple case folding and starts at the left.
/// A match includes every cell of each touched glyph. Tabs are searchable
/// as spaces. An empty query matches every line at [0, 0).
pub fn find(bytes: []const u8, query: *const Query, tab_stop: u8) ?Match {
    if (query.len == 0) return .{ .start = 0, .end = 0 };
    if (query.options.backward) return findLast(bytes, query, tab_stop);
    return scan(bytes, query, tab_stop, false);
}

// Escape sequences and tabs need a forward pass. Keep the extra pattern
// off the stack of ordinary forward searches.
noinline fn findLast(bytes: []const u8, query: *const Query, tab_stop: u8) ?Match {
    const forward = query.reversed();
    return scan(bytes, &forward, tab_stop, true);
}

fn scan(bytes: []const u8, query: *const Query, tab_stop: u8, comptime last: bool) ?Match {
    var search = Search{ .query = query };
    // Compute both possible ASCII starts once for the entire line.
    const first = query.pattern[0];
    const upper = if (!query.options.case_sensitive and first < 128) std.ascii.toUpper(@intCast(first)) else first;
    const options = Options{ .tab_stop = tab_stop, .colors = .plain };
    var reader = Reader{ .rest = bytes, .style = options.style };
    var buf: [uni.max_glyph_bytes]u8 = undefined;
    var col: usize = 0;
    // Bound lookahead on long ASCII lines, even for a match near the start.
    while (reader.next(&buf, options, col, 256)) |run| {
        switch (run.kind) {
            .ascii => {
                for (run.text, 0..) |cp, i| {
                    if (search.matched == 0 and cp != first and cp != upper) continue;
                    if (search.feed(cp, col +| i, col +| (i + 1)) and !last) return search.result;
                }
                col +|= run.size;
            },
            .spaces => {
                for (0..run.size) |_| {
                    if (search.feed(' ', col, col +| 1) and !last) return search.result;
                    col +|= 1;
                }
            },
            .glyph => {
                const end = col +| run.size;
                // Reader replaced malformed or unsafe scalars with U+FFFD.
                var it = std.unicode.Utf8View.initUnchecked(run.text).iterator();
                while (it.nextCodepoint()) |cp| if (search.feed(cp, col, end) and !last) return search.result;
                col = end;
            },
        }
    }
    return search.result;
}

/// A sparse index for repeatedly panning across an immutable ANSI line.
/// Keep the original bytes alive and unchanged until deinit. Building the
/// index scans the line once. Drawing and reading columns allocate nothing.
pub const IndexedLine = struct {
    // Only parsed SGR colors can replace this marker. They are 24-bit RGB.
    const inherit = 0x1000000;
    const initial = core.Style{ .fg = inherit, .bg = inherit };
    const spacing = 4096;
    const Point = struct {
        byte: usize,
        column: usize,
        sgr: core.Style,

        fn style(point: Point, options: Options) core.Style {
            var s = options.style;
            if (options.colors == .plain) return s;
            if (point.sgr.fg != inherit) s.fg = point.sgr.fg;
            if (point.sgr.bg != inherit and options.colors == .all) s.bg = point.sgr.bg;
            // An SGR attribute either sets a flag or restores the base.
            var flags = point.sgr.attrs;
            if (options.colors == .foreground) flags.reverse = false;
            s.attrs = @bitCast(@as(u8, @bitCast(s.attrs)) | @as(u8, @bitCast(flags)));
            return s;
        }
    };

    bytes: []const u8,
    columns: usize,
    tab_stop: u8,
    points: []const Point,
    used: usize,

    /// Stops at the first LF, just like drawLine. Reserve at most one
    /// checkpoint per 4 KiB. Each one starts at a complete display run.
    pub fn init(allocator: std.mem.Allocator, bytes: []const u8, tab_stop: u8) !IndexedLine {
        const text = bytes[0 .. std.mem.indexOfScalar(u8, bytes, '\n') orelse bytes.len];
        const points = try allocator.alloc(Point, text.len / spacing);
        var used: usize = 0;
        var reader = Reader{ .rest = text, .style = initial };
        var buf: [uni.max_glyph_bytes]u8 = undefined;
        var col: usize = 0;
        var last: usize = 0;
        const options = Options{ .style = initial, .tab_stop = tab_stop };
        while (reader.rest.len != 0) {
            // A control string can span megabytes before the next visible
            // column. Save its end even when the column is still zero.
            if (reader.rest[0] == '\t' or !reader.control(options)) {
                const run = reader.next(&buf, options, col, spacing) orelse break;
                col +|= run.size;
            }
            const byte = text.len - reader.rest.len;
            if (byte - last >= spacing) {
                points[used] = .{ .byte = byte, .column = col, .sgr = reader.style };
                last = byte;
                used += 1;
            }
        }
        return .{
            .bytes = text,
            .columns = col,
            .tab_stop = tab_stop,
            .points = points,
            .used = used,
        };
    }

    pub fn deinit(self: *IndexedLine, allocator: std.mem.Allocator) void {
        allocator.free(self.points);
        self.* = undefined;
    }

    /// First nonempty highlight in display columns. A missing or empty
    /// query has no highlight. Search scans visible text from the start.
    pub fn find(self: *const IndexedLine, text: []const u8) error{ InvalidUtf8, QueryTooLong }!?Match {
        return self.findWithOptions(text, .{});
    }

    /// Like find, optionally matching case or returning the last occurrence.
    pub fn findWithOptions(self: *const IndexedLine, text: []const u8, options: Query.Options) error{ InvalidUtf8, QueryTooLong }!?Match {
        if (text.len == 0) return null;
        // Compile directly in scan order even when we want the last match.
        const query = try Query.initWithOptions(text, .{ .case_sensitive = options.case_sensitive });
        if (options.backward) return scan(self.bytes, &query, self.tab_stop, true);
        return scan(self.bytes, &query, self.tab_stop, false);
    }

    fn seek(self: *const IndexedLine, column: usize) Point {
        var lo: usize = 0;
        var hi = self.used;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.points[mid].column <= column) lo = mid + 1 else hi = mid;
        }
        return if (lo == 0) .{ .byte = 0, .column = 0, .sgr = initial } else self.points[lo - 1];
    }

    /// Style, colors and highlights can change freely. With a different
    /// tab stop the original column offsets no longer apply, so drawLine
    /// scans from the start instead.
    pub fn draw(self: *const IndexedLine, c: core.Canvas, options: Options) usize {
        if (options.tab_stop != self.tab_stop) return drawLine(c, self.bytes, options);
        if (c.w == 0 or c.h == 0 or options.scroll >= self.columns) return 0;
        const p = self.seek(options.scroll);
        return drawFrom(c, .{ .rest = self.bytes[p.byte..], .style = p.style(options) }, options, p.column);
    }
};

fn walk(canvas: ?core.Canvas, start: Reader, options: Options, first: usize, stop: usize) usize {
    var reader = start;
    var col = first;
    var buf: [uni.max_glyph_bytes]u8 = undefined;
    while (col < stop) {
        const run = reader.next(&buf, options, col, stop - col) orelse break;
        const end = col +| run.size;
        if (canvas) |c| {
            const left = @max(col, options.scroll);
            const right = @min(end, stop);
            if (left < right) run.paint(c, options, col, left, right);
        }
        col = @min(stop, end);
    }
    return col -| options.scroll;
}

test "bounded width clips tabs, wide clusters and hidden segments at each cell" {
    const bytes = "海\t\x1b[33mA\x1b[0m👩🏾‍💻\x1b]8;;hidden\x07B";
    try std.testing.expectEqual(8, width(bytes, 4));
    for (0..16) |limit| try std.testing.expectEqual(@min(limit, 8), widthAtMost(bytes, 4, limit));
}

test "ellipsis observes one visible column, leaves siblings and repairs wide glyphs" {
    var grid = try core.Grid.init(t.allocator, 10, 1);
    defer grid.deinit();
    const full = grid.canvas();
    full.fill(full.bounds(), '_', .{});
    const c = full.view(.{ .x = 1, .w = 4, .h = 1 });
    try t.expectEqual(4, drawLine(c, "a海b\x1b[m\x1b]8;;more\x07", .{ .ellipsis = true }));
    try t.expectEqual('b', c.get(3, 0).cp);
    try t.expectEqual(4, drawLine(c, "ab海x", .{ .ellipsis = true }));
    try t.expectEqual(' ', c.get(2, 0).cp);
    try t.expectEqual('…', c.get(3, 0).cp);
    try t.expectEqual(4, drawLine(c, "abcde\t", .{ .ellipsis = true, .scroll = 1 }));
    try t.expectEqual('…', c.get(3, 0).cp);
    try t.expectEqual('_', full.get(5, 0).cp);
}

const Run = struct {
    kind: enum { ascii, spaces, glyph },
    text: []const u8 = "",
    size: usize,
    style: core.Style,

    fn paint(run: Run, c: core.Canvas, opts: Options, col: usize, left: usize, right: usize) void {
        if (opts.highlight) |h| {
            if (h.start < h.end and h.start < col +| run.size and h.end > col) {
                if (run.kind == .glyph) return run.span(c, opts.scroll, col, left, right, h.style);
                const a = std.math.clamp(h.start, left, right);
                const b = std.math.clamp(h.end, left, right);
                run.span(c, opts.scroll, col, left, a, run.style);
                run.span(c, opts.scroll, col, a, b, h.style);
                return run.span(c, opts.scroll, col, b, right, run.style);
            }
        }
        run.span(c, opts.scroll, col, left, right, run.style);
    }

    fn span(run: Run, c: core.Canvas, scroll: usize, col: usize, left: usize, right: usize, style: core.Style) void {
        if (left == right) return;
        const x = left - scroll;
        switch (run.kind) {
            .ascii => _ = c.text(x, 0, run.text[left - col .. right - col], style),
            .spaces => c.fill(.{ .x = x, .w = right - left, .h = 1 }, ' ', style),
            .glyph => if (right - left == run.size) {
                _ = c.text(x, 0, run.text, style);
            } else c.put(x, 0, ' ', style),
        }
    }
};

// Return the length of one well-formed scalar, or one byte for malformed input.
fn step(s: []const u8) usize {
    if (s[0] < 128) return 1;
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return 1;
    if (n > s.len) return 1;
    _ = std.unicode.utf8Decode(s[0..n]) catch return 1;
    return n;
}

fn isC1(s: []const u8) bool {
    return s[0] >= 0x80 and s[0] <= 0x9f or
        (s[0] == 0xc2 and s.len > 1 and s[1] >= 0x80 and s[1] <= 0x9f);
}

const Reader = struct {
    rest: []const u8,
    style: core.Style,

    // One scanner for search, measurement and display. The returned text
    // borrows the source or the caller's one-glyph scratch buffer.
    fn next(self: *Reader, buf: *[uni.max_glyph_bytes]u8, options: Options, col: usize, limit: usize) ?Run {
        while (self.rest.len != 0) {
            const src = self.rest;
            if (src[0] == '\n') return null;
            if (src[0] == '\t') {
                self.rest = src[1..];
                const tab = @max(1, options.tab_stop);
                return .{ .kind = .spaces, .size = tab - col % tab, .style = self.style };
            }
            // Retain the last ASCII byte if a continuation could follow
            // it, including across a styling boundary.
            const max = @min(src.len, limit);
            var n: usize = 0;
            // Look for a non-printable byte in chunks. Subtracting space
            // wraps C0 bytes above the printable range.
            const Chunk = @Vector(16, u8);
            while (max - n >= 16) : (n += 16) {
                const chunk: Chunk = src[n..][0..16].*;
                if (@reduce(.Or, chunk -% @as(Chunk, @splat(32)) > @as(Chunk, @splat(94)))) break;
            }
            while (n < max and src[n] >= 32 and src[n] < 127) n += 1;
            if (n > 0 and n < src.len and (src[n] >= 128 or src[n] == 27)) n -= 1;
            if (n != 0) {
                self.rest = src[n..];
                return .{ .kind = .ascii, .text = src[0..n], .size = n, .style = self.style };
            }
            if (self.control(options)) continue;
            const style = self.style;
            const g = self.glyph(buf, options);
            return .{ .kind = .glyph, .text = g.text, .size = g.size, .style = style };
        }
        return null;
    }

    const Glyph = struct { text: []const u8, size: u2 };

    // Usually the source glyph is contiguous. At an escape, peek through
    // controls within one bounded glyph, then commit only consumed styles.
    fn glyph(self: *Reader, buf: *[uni.max_glyph_bytes]u8, options: Options) Glyph {
        const src = self.rest;
        const g = uni.next(src).?;
        self.rest = src[g.len..];
        if (g.cp == 0xfffd) return .{ .text = "�", .size = 1 };
        const first = Glyph{ .text = src[0..g.len], .size = g.width };
        if (self.rest.len == 0) return first;
        if (self.rest[0] == 27 or isC1(self.rest)) {
            // The caller saved this glyph's style. Advance past escapes
            // once, without copying, for the common ASCII-to-ASCII case.
            while (self.rest.len > 0 and (self.rest[0] == 27 or isC1(self.rest))) {
                _ = self.control(options);
            }
            if (self.rest.len == 0 or self.rest[0] < 128) return first;
        } else if (!std.mem.startsWith(u8, self.rest, "\u{200d}")) return first;

        var peek = self.*;
        var used = g.len;
        @memcpy(buf[0..used], src[0..used]);
        while (used < buf.len and peek.rest.len != 0) {
            if (peek.rest[0] == '\n' or peek.rest[0] == '\t') break;
            if (peek.control(.{ .colors = .plain })) continue;
            if (peek.rest[0] < 128) break;
            const n = step(peek.rest);
            if (n == 1 or n > buf.len - used) break;
            @memcpy(buf[used..][0..n], peek.rest[0..n]);
            used += n;
            peek.rest = peek.rest[n..];
        }
        const joined = uni.next(buf[0..used]).?;
        var consumed = g.len;
        while (consumed < joined.len) {
            if (self.control(options)) continue;
            const n = step(self.rest);
            self.rest = self.rest[n..];
            consumed += n;
        }
        return .{ .text = buf[0..joined.len], .size = joined.width };
    }

    /// Consume one control sequence, including 7-bit and C1 forms.
    fn control(self: *Reader, options: Options) bool {
        const s = self.rest;
        var code: u8 = undefined;
        if (s[0] == 27) {
            var i: usize = 1;
            while (i < s.len and s[i] >= 0x20 and s[i] <= 0x2f) i += 1;
            self.rest = s[i..];
            if (i == s.len or s[i] < 0x30 or s[i] > 0x7e) return true;
            self.rest = s[i + 1 ..];
            if (i != 1 or s[i] < 0x40 or s[i] > 0x5f) return true;
            code = s[i] + 0x40;
        } else if (isC1(s)) {
            const n: usize = if (s[0] == 0xc2) 2 else 1;
            code = s[n - 1];
            self.rest = s[n..];
        } else {
            if (s[0] >= 32 and s[0] != 127) return false;
            self.rest = s[1..];
            return true;
        }
        switch (code) {
            0x9b => {
                const body = self.rest;
                var i: usize = 0;
                while (i < body.len and body[i] >= 0x20 and body[i] <= 0x3f) i += 1;
                self.rest = body[i..];
                if (i == body.len or body[i] < 0x40 or body[i] > 0x7e) return true;
                self.rest = body[i + 1 ..];
                if (body[i] == 'm' and i <= 128 and options.colors != .plain)
                    applySgr(&self.style, options, body[0..i]);
            },
            // DCS, SOS, OSC, PM, APC. A raw ST byte within UTF-8 is data.
            0x90, 0x98, 0x9d, 0x9e, 0x9f => while (self.rest.len != 0) {
                const data = self.rest;
                if (data[0] == '\n') break;
                if (data[0] == 0x9c or (data[0] == 7 and code == 0x9d)) {
                    self.rest = data[1..];
                    break;
                }
                if (std.mem.startsWith(u8, data, "\x1b\\") or std.mem.startsWith(u8, data, "\xc2\x9c")) {
                    self.rest = data[2..];
                    break;
                }
                self.rest = data[step(data)..];
            },
            else => {},
        }
        return true;
    }
};

fn indexed(index: u8) core.Color {
    // xterm defaults for the configurable first 16 entries.
    const basic = [_]core.Color{
        0x000000, 0xcd0000, 0x00cd00, 0xcdcd00, 0x0000ee, 0xcd00cd, 0x00cdcd, 0xe5e5e5,
        0x7f7f7f, 0xff0000, 0x00ff00, 0xffff00, 0x5c5cff, 0xff00ff, 0x00ffff, 0xffffff,
    };
    if (index < 16) return basic[index];
    if (index >= 232) return (8 + @as(u32, index - 232) * 10) * 0x010101;
    const levels = [_]u32{ 0, 95, 135, 175, 215, 255 };
    const i = index - 16;
    return levels[i / 36] << 16 | levels[i / 6 % 6] << 8 | levels[i % 6];
}

const Fields = std.mem.SplitIterator(u8, .scalar);

fn number(value: []const u8) ?u8 {
    return std.fmt.parseUnsigned(u8, value, 10) catch null;
}

fn extended(fields: *Fields, colon: bool) ?core.Color {
    const mode = number(fields.next() orelse return null) orelse return null;
    if (mode == 5) return indexed(number(fields.next() orelse return null) orelse return null);
    if (mode != 2) return null;
    // Colon notation may include an empty or zero color-space field.
    if (colon and std.mem.count(u8, fields.rest(), ":") == 3) {
        const space = fields.next().?;
        if (space.len != 0 and !std.mem.eql(u8, space, "0")) return null;
    }
    const red = number(fields.next() orelse return null);
    const green = number(fields.next() orelse return null);
    const blue = number(fields.next() orelse return null);
    return @as(u32, red orelse return null) << 16 | @as(u32, green orelse return null) << 8 | (blue orelse return null);
}

fn applySgr(style: *core.Style, options: Options, body: []const u8) void {
    for (body) |ch| if (ch < '0' or ch > ';') return;
    const base = options.style;
    const all = options.colors == .all;
    var fields = std.mem.splitScalar(u8, body, ';');
    while (fields.next()) |field| {
        var sub = std.mem.splitScalar(u8, field, ':');
        const first = sub.next().?;
        const colon = first.len != field.len;
        const code = if (field.len == 0) 0 else number(first) orelse continue;
        if (code == 38 or code == 48 or code == 58) {
            const color = extended(if (colon) &sub else &fields, colon) orelse continue;
            if (colon and sub.next() != null) continue;
            if (code == 38) style.fg = color;
            if (code == 48 and all) style.bg = color;
            continue;
        }
        if (colon) continue;
        switch (code) {
            0 => style.* = base,
            1 => style.attrs.bold = true,
            2 => style.attrs.dim = true,
            3 => style.attrs.italic = true,
            4 => style.attrs.underline = true,
            7 => if (all) {
                style.attrs.reverse = true;
            },
            9 => style.attrs.strike = true,
            22 => {
                style.attrs.bold = base.attrs.bold;
                style.attrs.dim = base.attrs.dim;
            },
            23 => style.attrs.italic = base.attrs.italic,
            24 => style.attrs.underline = base.attrs.underline,
            27 => style.attrs.reverse = base.attrs.reverse,
            29 => style.attrs.strike = base.attrs.strike,
            30...37 => style.fg = indexed(code - 30),
            39 => style.fg = base.fg,
            40...47 => if (all) {
                style.bg = indexed(code - 40);
            },
            49 => style.bg = base.bg,
            90...97 => style.fg = indexed(code - 90 + 8),
            100...107 => if (all) {
                style.bg = indexed(code - 100 + 8);
            },
            else => {},
        }
    }
}

const t = std.testing;

test "basic, bright and extended colors, all attributes and base resets" {
    var grid = try core.Grid.init(t.allocator, 16, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const base = core.Style{ .fg = 0x123456, .bg = 0xabcdef, .attrs = .{ .italic = true } };
    const src = "\x1b[1;2;3;4;7;9;31;104mA\x1b[22;23;24;27;29;39;49mB" ++
        "\x1b[93;42mC\x1b[38;5;196;48;5;255mD\x1b[38;2;3;4;5;48;2;7;8;9mE" ++
        "\x1b[38:2::1:2:3;48:2:0:6:7:8mF\x1b[38:2:9:10:11;48:5:16mG\x1b[mH";
    try t.expectEqual(8, width(src, 4));
    try t.expectEqual(8, drawLine(c, src, .{ .style = base }));
    try t.expectEqualDeep(core.Style{ .fg = 0xcd0000, .bg = 0x5c5cff, .attrs = .{
        .bold = true,
        .dim = true,
        .italic = true,
        .underline = true,
        .reverse = true,
        .strike = true,
    } }, c.get(0, 0).style);
    try t.expect(c.get(1, 0).style.eql(base));
    try t.expectEqual(0xffff00, c.get(2, 0).style.fg);
    try t.expectEqual(0x00cd00, c.get(2, 0).style.bg);
    try t.expectEqual(0xff0000, c.get(3, 0).style.fg);
    try t.expectEqual(0xeeeeee, c.get(3, 0).style.bg);
    try t.expectEqual(0x030405, c.get(4, 0).style.fg);
    try t.expectEqual(0x070809, c.get(4, 0).style.bg);
    try t.expectEqual(0x010203, c.get(5, 0).style.fg);
    try t.expectEqual(0x060708, c.get(5, 0).style.bg);
    try t.expectEqual(0x090a0b, c.get(6, 0).style.fg);
    try t.expectEqual(0, c.get(6, 0).style.bg);
    try t.expect(c.get(7, 0).style.eql(base));

    try t.expectEqual(8, drawLine(c, src, .{ .style = base, .colors = .foreground }));
    for (0..8) |i| {
        try t.expectEqual(base.bg, c.get(i, 0).style.bg);
        try t.expect(!c.get(i, 0).style.attrs.reverse);
    }
    try t.expect(c.get(0, 0).style.attrs.bold);
    try t.expectEqual(0x010203, c.get(5, 0).style.fg);
    try t.expectEqual(8, drawLine(c, src, .{ .style = base, .colors = .plain }));
    for (0..8) |i| try t.expect(c.get(i, 0).style.eql(base));
}

test "drop control strings and unrelated commands, ending at LF" {
    var grid = try core.Grid.init(t.allocator, 14, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const src = "\x1b]8;;https://example.test\x07link\x1b]8;;\x1b\\" ++
        "\x1b[2J\x1b[?25l\x1b[2;1H\x1b(B\x1b7\x1b8\x1bPpayload\x1b\\" ++
        "\x1b^private\x1b\\\x1bXmessage\x1b\\\x1b_Gimage\x1b\\" ++
        "\x9dÜsecret\x9c\u{9d}clipboard\u{9c}\x07\x00\x7f\r" ++
        "\x9b31m!\u{9b}0m.\nsecond";
    try t.expectEqual(6, width(src, 4));
    try t.expectEqual(6, drawLine(c, src, .{}));
    for ("link!.", 0..) |ch, i| try t.expectEqual(ch, c.get(i, 0).cp);
    try t.expectEqual(0xcd0000, c.get(4, 0).style.fg);
    try t.expectEqual(0xffffff, c.get(5, 0).style.fg);
    for (grid.cells[6..]) |cell| try t.expect(cell.eql(.{}));
    try t.expectEqual(1, width("X\x1b]unterminated\nnext\x07hidden", 4));
    try t.expectEqual(1, width("X\x1b[31", 4));
    try t.expectEqual(3, drawLine(c, "\x1b[38;2;300;4;1m\xff\x1b[38:2m\xc3X", .{}));
    try t.expectEqual(0xfffd, c.get(0, 0).cp);
    try t.expectEqual(0xfffd, c.get(1, 0).cp);
    for (grid.cells[0..3]) |cell| try t.expect(cell.style.eql(.{}));
}

test "clipped clusters, tab alignment and styles inside glyphs" {
    var grid = try core.Grid.init(t.allocator, 11, 4);
    defer grid.deinit();
    const full = grid.canvas();
    full.fill(full.bounds(), '#', .{});
    const c = full.view(.{ .x = 1, .y = 1, .w = 10, .h = 3 }).view(.{ .x = 1, .y = 1, .w = 7, .h = 2 });
    const src = "\x1b[32m海\t" ++ "e\x1b[31m\u{301}👩‍\x1b[0m💻界";
    try t.expectEqual(9, width(src, 4));
    try t.expectEqual(7, drawLine(c, src, .{ .scroll = 1 }));
    for ([_]u21{ ' ', ' ', ' ', 'e', '👩', 0, ' ' }, 0..) |cp, i|
        try t.expectEqual(cp, c.get(i, 0).cp);
    try t.expectEqual(0x301, c.get(3, 0).tail.a);
    try t.expect(uni.hasJoiner(c.get(4, 0).tail.a));
    for (0..4) |i| try t.expectEqual(0x00cd00, c.get(i, 0).style.fg);
    try t.expectEqual(0xcd0000, c.get(4, 0).style.fg);
    try t.expect(c.get(6, 0).style.eql(.{}));
    for (grid.cells, 0..) |cell, i| if (i < 24 or i >= 31) {
        try t.expectEqual('#', cell.cp);
    };
    try t.expectEqual(2, drawLine(c, "a\tb", .{ .scroll = 3 }));
    try t.expectEqual('b', c.get(1, 0).cp);
    try t.expectEqual(3, width("a\tb", 0));
    try t.expectEqual(0, drawLine(c, "a", .{ .scroll = std.math.maxInt(usize) }));
    try t.expectEqual(0, drawLine(c.view(.{}), src, .{}));
    try t.expectEqual(0, drawLine(c, "", .{}));
}

fn expectIndexed(index: *const IndexedLine, options: Options, w: usize) !void {
    var actual = try core.Grid.init(t.allocator, w + 2, 1);
    defer actual.deinit();
    var expected = try core.Grid.init(t.allocator, w + 2, 1);
    defer expected.deinit();
    for ([_]core.Canvas{ actual.canvas(), expected.canvas() }) |c| c.fill(c.bounds(), '_', .{});
    const rect = core.Rect{ .x = 1, .w = w, .h = 1 };
    const count = drawLine(expected.canvas().view(rect), index.bytes, options);
    try t.expectEqual(count, index.draw(actual.canvas().view(rect), options));
    for (expected.cells, actual.cells) |a, b| try t.expect(a.eql(b));
}

test "indexed ANSI pans preserve style, tab, highlights, wide clipping and a new base" {
    const sgr = "\x1b[1;2;3;4;7;9;38;2;255;255;255;48;2;0;0;0m";
    const resets = "\x1b[22;27;29;39;49m";
    const start = "a" ** (IndexedLine.spacing - sgr.len - 1);
    const raw = sgr ++ start ++ "e\x1b[23m\u{301}👩🏾‍\x1b[24m💻\tＡ\xff" ++
        "東京" ** 700 ++ resets ++ ("☕\t語" ** 920) ++ "\x1b[m🌍\nnext";
    var index = try IndexedLine.init(t.allocator, raw, 4);
    defer index.deinit(t.allocator);
    try t.expect(index.used >= 3);
    try t.expectEqual(width(raw, 4), index.columns);
    const base = core.Style{ .fg = 0x1256fa, .bg = 0x219121, .attrs = .{ .bold = true, .italic = true } };
    for (index.points[0..index.used]) |point| {
        try t.expectEqual(point.byte, index.seek(point.column).byte);
        for (point.column - 2..point.column + 3) |x| {
            for (std.meta.tags(@FieldType(Options, "colors"))) |colors| {
                try expectIndexed(&index, .{
                    .scroll = x,
                    .style = base,
                    .colors = colors,
                    .highlight = .{ .start = x + 3, .end = x + 5, .style = .{ .bg = 0xa88976 } },
                    .ellipsis = x % 2 == 0,
                }, 12);
            }
        }
    }
    for ([_]usize{ 0, index.columns - 3, index.columns, index.columns + 1, std.math.maxInt(usize) }) |x|
        try expectIndexed(&index, .{ .scroll = x, .style = base, .ellipsis = true }, 5);
    try expectIndexed(&index, .{ .scroll = index.columns, .tab_stop = 8 }, 9);
}

test "indexed ANSI handles controls, short storage, empty and arbitrary input" {
    var empty = std.heap.FixedBufferAllocator.init(&.{});
    const hidden = "hi\x1b]payload" ++ "m" ** 18000;
    try t.expectError(error.OutOfMemory, IndexedLine.init(empty.allocator(), hidden, 4));
    for ([_][]const u8{ "", "abc", "\x1b[1m\n" ++ hidden }) |short| {
        var index = try IndexedLine.init(empty.allocator(), short, 4);
        defer index.deinit(empty.allocator());
        try t.expectEqual(width(short, 4), index.columns);
        try expectIndexed(&index, .{}, 4);
    }
    const prefix = "\x1b[32m\x1b]0;" ++ "a" ** 12500 ++ "\x07";
    var tagged = try IndexedLine.init(t.allocator, prefix ++ "Sea東京", 4);
    defer tagged.deinit(t.allocator);
    try t.expectEqual(prefix.len, tagged.seek(0).byte);
    try expectIndexed(&tagged, .{ .colors = .foreground }, 5);
    try t.expectEqualDeep(@as(?Match, .{ .start = 2, .end = 7 }), try tagged.find("A東京"));
    try t.expect(try tagged.find("") == null);
    try t.expectError(error.InvalidUtf8, tagged.find("\xff"));
    try t.expectError(error.QueryTooLong, tagged.find("a" ** (Query.capacity + 1)));
    var prng = std.Random.DefaultPrng.init(0x782719);
    const r = prng.random();
    var buf: [12000]u8 = undefined;
    for (0..40) |i| {
        r.bytes(&buf);
        std.mem.replaceScalar(u8, &buf, '\n', '\t');
        const raw = switch (i) {
            0 => hidden,
            1 => "\x1bP" ++ "a" ** 8647 ++ "\x1b\\🔎\tXYZ",
            else => @as([]const u8, &buf),
        };
        const tab: u8 = @intCast(i % 9);
        var index = try IndexedLine.init(t.allocator, raw, tab);
        defer index.deinit(t.allocator);
        try t.expectEqual(width(raw, tab), index.columns);
        for (0..3) |_| try expectIndexed(&index, .{
            .scroll = r.uintLessThan(usize, index.columns + 2),
            .tab_stop = tab,
            .ellipsis = r.boolean(),
        }, r.uintLessThan(usize, 37));
    }
}

test "huge inputs and excessive SGR" {
    var grid = try core.Grid.init(t.allocator, 6, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const long = try t.allocator.alloc(u8, 1 << 20);
    defer t.allocator.free(long);
    @memset(long, 'a');
    try t.expectEqual(long.len, width(long, 4));
    try t.expectEqual(6, drawLine(c, long, .{}));
    try t.expectEqual(1, drawLine(c, long, .{ .scroll = long.len - 1 }));
    @memset(long, '0');
    @memcpy(long[0..2], "\x1b[");
    @memcpy(long[long.len - 4 ..], "31mX");
    try t.expectEqual(1, drawLine(c, long, .{}));
    try t.expect(c.get(0, 0).style.eql(.{}));
    long[1] = ']';
    try t.expectEqual(0, drawLine(c, long, .{}));
}

test "arbitrary bytes never emit controls, clipping agrees with measurement" {
    var grid = try core.Grid.init(t.allocator, 37, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var prng = std.Random.DefaultPrng.init(0xbea5);
    const r = prng.random();
    var buf: [255]u8 = undefined;
    for (0..4000) |_| {
        const src = buf[0..r.int(u8)];
        r.bytes(src);
        const scroll = r.int(u8);
        const tab = r.int(u8);
        const n = drawLine(c, src, .{ .scroll = scroll, .tab_stop = tab });
        try t.expectEqual(@min(c.w, width(src, tab) -| scroll), n);
        for (grid.cells[0..n], 0..) |cell, x| {
            if (cell.cp == 0) {
                try t.expect(x != 0 and grid.cells[x - 1].tail.wide);
            } else try t.expectEqual(uni.scalar(cell.cp), cell.cp);
            if (cell.tail.wide) try t.expect(x + 1 < n and grid.cells[x + 1].cp == 0);
        }
    }
}

test "style changes between scalars preserve full glyphs at every horizontal clip" {
    const src = "a1️⃣がé👨🏿‍❤️‍💋‍👨🏻🇵🇹한界x";
    var buf: [256]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    var iter = (try std.unicode.Utf8View.init(src)).iterator();
    while (iter.nextCodepointSlice()) |s| {
        try stream.writer().writeAll("\x1b[31m");
        try stream.writer().writeAll(s);
    }
    const colored = stream.getWritten();
    const n = core.width(src);
    try t.expectEqual(n, width(colored, 4));
    var grid = try core.Grid.init(t.allocator, n, 2);
    defer grid.deinit();
    const c = grid.canvas();
    try t.expectEqual(n, c.text(0, 0, src, .{ .fg = 0xcd0000 }));
    for (0..n + 1) |start| {
        for (0..n + 1) |w| {
            const clip = c.view(.{ .y = 1, .w = w, .h = 1 });
            clip.clear(.{});
            const size = @min(w, n - start);
            try t.expectEqual(size, drawLine(clip, colored, .{ .scroll = start }));
            for (0..size) |x| {
                var expected = c.get(start + x, 0);
                if ((x == 0 and expected.cp == 0) or (x + 1 == w and expected.tail.wide))
                    expected = .{ .style = expected.style };
                try t.expect(expected.eql(clip.get(x, 0)));
            }
        }
    }
}

test "visible matching ignores hidden payloads, folds scalars and reports full glyph cells" {
    const src = "海\x1b]8;;hidden\x07K\x1b[1mſ\x1b]8;;\x1b\\ς\t" ++
        "e\x1b[31m\u{301}👩‍\x1b[0m💻\xff\x1bPsecret\x1b\\\nnext";
    try t.expectEqual(12, width(src, 4));
    for ([_]struct { []const u8, usize, usize }{
        .{ "", 0, 0 },
        .{ "海k", 0, 3 },
        .{ "ksΣ", 2, 5 },
        .{ "Σ  ", 4, 7 },
        .{ " E", 7, 9 },
        .{ "\u{301}", 8, 9 },
        .{ "\u{301}👩", 8, 11 },
        .{ "💻", 9, 11 },
        .{ "�", 11, 12 },
    }) |item| {
        const text, const start, const end = item;
        const q = try Query.init(text);
        try t.expectEqual(Match{ .start = start, .end = end }, find(src, &q, 4).?);
    }
    for ([_][]const u8{ "hidden", "secret", "31", "next", "é", "👩💻" }) |text| {
        const q = try Query.init(text);
        try t.expect(find(src, &q, 4) == null);
    }
    try t.expectError(error.InvalidUtf8, Query.init("\xff"));
    try t.expectError(error.QueryTooLong, Query.init("x" ** 513));
    try t.expectEqual(Match{ .start = 1, .end = 3 }, find("X\tY", &try Query.init(" y"), 0).?);
}

test "ANSI query options select the correct occurrence in display columns" {
    const sensitive = Query.Options{ .case_sensitive = true };
    const last = Query.Options{ .backward = true };
    const exact_last = Query.Options{ .case_sensitive = true, .backward = true };
    const cases = [_]struct { []const u8, []const u8, Query.Options, ?Match }{
        .{ "error ERROR", "ERROR", sensitive, .{ .start = 6, .end = 11 } },
        .{ "error", "ERROR", sensitive, null },
        .{ "abc cba abc", "abc", last, .{ .start = 8, .end = 11 } },
        .{ "cba", "abc", last, null },
        .{ "海\tabc\x1b[31mabcab\x1b]0;abcab\x07", "abcab", last, .{ .start = 7, .end = 12 } },
        .{ "X\tY", "  ", last, .{ .start = 2, .end = 4 } },
        .{ "K海\tK\x1b[0m海", "k海", last, .{ .start = 4, .end = 7 } },
        .{ "K海\tK\x1b[0m海", "K海", exact_last, .{ .start = 0, .end = 3 } },
        .{ "e\u{301} e\x1b[m\u{301}", "\u{301}", exact_last, .{ .start = 2, .end = 3 } },
    };
    for (cases) |case| {
        const bytes, const needle, const options, const expected = case;
        const query = try Query.initWithOptions(needle, options);
        try t.expectEqualDeep(expected, find(bytes, &query, 4));
        var index = try IndexedLine.init(t.allocator, bytes, 4);
        defer index.deinit(t.allocator);
        try t.expectEqualDeep(expected, try index.findWithOptions(needle, options));
    }
}

test "backward ANSI search handles a folded pattern wider in bytes than the query limit" {
    // U+023A folds to U+2C65. Each scalar grows from two bytes to three.
    const q = try Query.initWithOptions("Ⱥ" ** 256, .{ .backward = true });
    try t.expectEqual(Match{ .start = 1, .end = 257 }, find("ⱥ" ** 257, &q, 4).?);
}

test "overlapping prefixes across escapes, run boundaries and history wrap" {
    const q = try Query.init("a" ** 511 ++ "k");
    const src = "海" ++ ("a" ** 258 ++ "\x1b[32mA") ** 64;
    try t.expect(find(src, &q, 4) == null);
    const end = 2 + 259 * 64 + 1;
    try t.expectEqual(Match{ .start = end - 512, .end = end }, find(src ++ "K", &q, 4).?);
    try t.expectEqual(Match{ .start = 5, .end = 12 }, find("海π海π海π海X", &try Query.init("Π海π海x"), 4).?);
}

test "overlay uses source cells through tabs, edge clipping and SGR resets" {
    var grid = try core.Grid.init(t.allocator, 12, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const src = "a\tab\x1b[32mc界\x1b[0mde";
    const mark = core.Style{ .fg = 0x112233, .bg = 0xaabbcc, .attrs = .{ .bold = true } };
    const hit = find(src, &try Query.init(" abC界d"), 4).?;
    try t.expectEqual(Match{ .start = 3, .end = 10 }, hit);
    const options = Options{ .highlight = .{ .start = hit.start, .end = hit.end, .style = mark } };
    try t.expectEqual(11, drawLine(c, src, options));
    for (0..11) |i| try t.expectEqual(i >= 3 and i < 10, c.get(i, 0).style.eql(mark));
    for (0..11) |offset| {
        var opt = options;
        opt.scroll = offset;
        opt.colors = .plain;
        const n = drawLine(c.view(.{ .w = 3, .h = 1 }), src, opt);
        for (0..n) |i| try t.expectEqual(offset + i >= 3 and offset + i < 10, c.get(i, 0).style.eql(mark));
    }
    _ = drawLine(c, src, .{ .highlight = .{ .start = 8, .end = 9, .style = mark } });
    try t.expect(c.get(7, 0).style.eql(mark) and c.get(8, 0).style.eql(mark));
    try t.expectEqual(0x00cd00, c.get(6, 0).style.fg);
    _ = drawLine(c, src, .{ .highlight = .{ .start = 8, .end = 8, .style = mark } });
    try t.expectEqual(0x00cd00, c.get(7, 0).style.fg);
}

test "search agrees with rendered replacement cells in arbitrary input" {
    var grid = try core.Grid.init(t.allocator, 512, 1);
    defer grid.deinit();
    const q = try Query.init("�");
    var prng = std.Random.DefaultPrng.init(0x951aa);
    const r = prng.random();
    var bytes: [128]u8 = undefined;
    for (0..2048) |_| {
        r.bytes(&bytes);
        // Exercise the printable run scanner at different alignments.
        @memset(bytes[0..r.uintLessThan(usize, bytes.len)], 'X');
        const n = drawLine(grid.canvas(), &bytes, .{});
        const expected: ?Match = for (grid.cells[0..n], 0..) |cell, i| {
            if (cell.cp == 0xfffd) break .{ .start = i, .end = i + 1 };
        } else null;
        try t.expectEqual(expected, find(&bytes, &q, 4));
    }
}

test "plain text follows visible glyphs, control strings, C1, tabs and LF" {
    var out: [128]u8 = undefined;
    const line = "海\tERR\x1b[31mOR\x1b[0m\r\x1b]8;;hidden\x07 OK\xc2\x9dsecret\x9c\xff\nignored";
    const plain = plainText(line, &out, 4);
    try t.expect(!plain.truncated);
    try t.expectEqualStrings("海  ERROR OK�", plain.text);
    try t.expectEqual(width(line, 4), uni.width(plain.text));
    try t.expectEqualStrings("a b", plainText("a\tb", &out, 0).text);
    try t.expectEqualStrings("a  ", plainText("a\tb", out[0..3], 4).text);
    try t.expect(plainText("a\tb", out[0..3], 4).truncated);
    try t.expect(!plainText("a\x1b]unfinished", out[0..1], 4).truncated);
    try t.expect(!plainText("\x1b[2J", out[0..0], 4).truncated);
    try t.expect(plainText("x", out[0..0], 4).truncated);
}

test "plain text never splits a display glyph across style changes or the buffer edge" {
    const input = "ab" ++ "e\x1b[31m\u{301}👩🏾\x1b[m‍💻海";
    const expected = "abe\u{301}👩🏾‍💻海";
    var out: [expected.len + 1]u8 = undefined;
    for (0..out.len + 1) |n| {
        @memset(&out, '#');
        const plain = plainText(input, out[0..n], 4);
        const end = uni.snap(expected, @min(expected.len, n), false);
        try t.expectEqualStrings(expected[0..end], plain.text);
        try t.expectEqual(n < expected.len, plain.truncated);
        for (out[n..]) |b| try t.expectEqual('#', b);
    }
}

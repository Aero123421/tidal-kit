//! An indexed view of immutable UTF-8. All wrapping modes match
//! widgets.WrappedText. Reflow once when the width changes. Drawing, hit
//! testing, selection and searching allocate nothing and perform no I/O.
const std = @import("std");
const core = @import("core.zig");
const flow = @import("text_flow.zig");
const uni = @import("unicode.zig");
const motion = @import("edit_motion.zig");
const search = @import("casefold.zig");
const Document = @This();
const Allocator = std.mem.Allocator;

pub const max_bytes = 1 << 20;
pub const max_spans = 65536;
pub const Wrap = flow.Wrap;
pub const Range = search.Match;
pub const Row = struct {
    /// Visible source bytes [start,end). The next row begins after skipped
    /// space or a line ending. Its start is the text length on the last row.
    start: usize,
    end: usize,
    next: usize,
};
pub const Position = struct { row: usize, column: usize };
pub const Hit = struct { start: usize, end: usize, tag: u32 };
pub const Span = struct {
    start: usize,
    end: usize,
    style: core.Style,
    tag: u32 = 0,

    fn touches(span: Span, start: usize, end: usize) bool {
        return span.start < span.end and span.start < end and start < span.end;
    }
};
pub const Paint = struct {
    style: core.Style = .{},
    /// A temporary visual override, independent of action tags.
    highlight: ?Span = null,
};

const Entry = struct { start: u32, end: u32 };
allocator: Allocator,
text: []const u8,
owns_text: bool,
width: usize = 0,
wrap: Wrap = .word,
index: std.ArrayListUnmanaged(Entry) = .{},
spans: []const Span = &.{},

/// Copy the source. Byte offsets and the copy remain stable across reflows.
pub fn init(allocator: Allocator, text: []const u8, width: usize, wrap: Wrap) !Document {
    if (text.len > max_bytes) return error.TextTooLong;
    const copy = try allocator.dupe(u8, text);
    errdefer allocator.free(copy);
    var result = try initBorrowed(allocator, copy, width, wrap);
    result.owns_text = true;
    return result;
}

/// The caller keeps the source alive and unchanged until deinit.
pub fn initBorrowed(allocator: Allocator, text: []const u8, width: usize, wrap: Wrap) !Document {
    if (text.len > max_bytes) return error.TextTooLong;
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    var result = Document{ .allocator = allocator, .text = text, .owns_text = false };
    _ = try result.reflow(width, wrap);
    return result;
}

pub fn deinit(doc: *Document) void {
    if (doc.owns_text) doc.allocator.free(doc.text);
    doc.allocator.free(doc.spans);
    doc.index.deinit(doc.allocator);
    doc.* = undefined;
}

pub fn rows(doc: *const Document) usize {
    return doc.index.items.len;
}

// Return the first unindexed byte, or text.len if the current capacity
// sufficed. No allocator calls, including when restoring a previous layout.
fn appendRows(doc: *Document, width: usize, wrap: Wrap, begin: usize) usize {
    if (width == 0) return doc.text.len;
    var start = begin;
    while (start < doc.text.len and doc.rows() < doc.index.capacity) {
        const tail = doc.text[start..];
        const line = flow.first(tail, width, wrap);
        doc.index.appendAssumeCapacity(.{ .start = @intCast(start), .end = @intCast(start + line.end) });
        start += line.consumed(tail);
    }
    return start;
}

/// A zero width hides all rows. On allocation failure the old layout
/// remains usable. Once the index has room, reflow needs a single pass.
pub fn reflow(doc: *Document, width: usize, wrap: Wrap) !usize {
    if (width > core.Grid.max_axis) return error.InvalidWidth;
    if (doc.width == width and doc.wrap == wrap) return doc.rows();
    doc.index.clearRetainingCapacity();
    const start = doc.appendRows(width, wrap, 0);
    if (start < doc.text.len) {
        // Count only the tail so we still reserve exactly eight bytes per
        // row. The original layout is deterministic and already fits.
        var needed = doc.rows();
        var tail = doc.text[start..];
        while (tail.len > 0) : (needed += 1)
            tail = tail[flow.first(tail, width, wrap).consumed(tail)..];
        doc.index.ensureTotalCapacityPrecise(doc.allocator, needed) catch |err| {
            doc.index.clearRetainingCapacity();
            const restored = doc.appendRows(doc.width, doc.wrap, 0);
            std.debug.assert(restored == doc.text.len);
            return err;
        };
        const end = doc.appendRows(width, wrap, start);
        std.debug.assert(end == doc.text.len);
    }
    doc.width = width;
    doc.wrap = wrap;
    return doc.rows();
}

pub fn row(doc: *const Document, n: usize) ?Row {
    const entries = doc.index.items;
    if (n >= entries.len) return null;
    return .{
        .start = entries[n].start,
        .end = entries[n].end,
        .next = if (n + 1 < entries.len) entries[n + 1].start else doc.text.len,
    };
}

fn boundary(doc: *const Document, pos: usize) bool {
    return pos == doc.text.len or (pos < doc.text.len and doc.text[pos] & 0xc0 != 0x80);
}

/// Map a scalar boundary to its wrapped row and cell. Bytes inside a
/// display glyph point to its first cell. A dropped separator points to
/// the end of the preceding row. Empty or hidden documents have no rows.
pub fn locate(doc: *const Document, byte: usize) error{InvalidOffset}!?Position {
    if (!doc.boundary(byte)) return error.InvalidOffset;
    if (doc.rows() == 0) return null;
    var low: usize = 0;
    var high = doc.rows();
    while (low + 1 < high) {
        const mid = (low + high) / 2;
        if (doc.index.items[mid].start <= byte) low = mid else high = mid;
    }
    const line = doc.index.items[low];
    var i: usize = line.start;
    var col: usize = 0;
    while (i < @min(line.end, byte)) {
        const g = uni.next(doc.text[i..line.end]).?;
        i += g.len;
        if (i > byte) break;
        col += g.width;
    }
    return .{ .row = low, .column = @min(doc.width, col) };
}

/// Index of the first span whose end is strictly after this source byte.
fn spanAt(doc: *const Document, byte: usize) usize {
    var low: usize = 0;
    var high = doc.spans.len;
    while (low < high) {
        const mid = (low + high) / 2;
        if (doc.spans[mid].end <= byte) low = mid + 1 else high = mid;
    }
    return low;
}

/// Coordinates are relative to the entire document, before scrolling.
/// Wide glyphs and a width-one ellipsis select the whole source glyph.
pub fn hit(doc: *const Document, column: usize, row_index: usize) ?Hit {
    if (column >= doc.width) return null;
    const line = doc.row(row_index) orelse return null;
    var col: usize = 0;
    var i = line.start;
    while (i < line.end) {
        const g = uni.next(doc.text[i..line.end]).?;
        col += g.width;
        if (column < col) {
            const j = doc.spanAt(i);
            const tag = if (j < doc.spans.len and doc.spans[j].start < i + g.len) doc.spans[j].tag else 0;
            return .{ .start = i, .end = i + g.len, .tag = tag };
        }
        i += g.len;
    }
    return null;
}

/// Expand to grapheme boundaries (including CRLF) in the original text.
/// A collapsed selection stays empty at the left boundary.
pub fn selection(doc: *const Document, anchor: usize, cursor: usize) !Range {
    const snapped = try motion.selection(doc.text, @min(anchor, cursor), @max(anchor, cursor));
    return .{ .start = snapped.anchor, .end = snapped.cursor };
}

pub const Matches = struct {
    source: []const u8,
    pattern: search.Pattern,
    offset: usize,

    pub fn next(it: *Matches) ?Range {
        const found = it.pattern.find(it.source[it.offset..]) orelse {
            it.offset = it.source.len;
            return null;
        };
        const start = it.offset + found.start;
        it.offset += found.end;
        return .{ .start = start, .end = it.offset };
    }
};

/// A linear, non-overlapping literal search using Unicode simple folding.
/// Results keep their exact UTF-8 byte ranges. Empty queries have no hits.
/// The iterator borrows the source and stores its own compiled pattern.
pub fn matches(doc: *const Document, query: []const u8, start: usize) !Matches {
    if (!doc.boundary(start)) return error.InvalidOffset;
    return .{ .source = doc.text, .pattern = try search.Pattern.init(query), .offset = start };
}

fn validSpan(doc: *const Document, span: Span) bool {
    return span.start <= span.end and doc.boundary(span.start) and doc.boundary(span.end) and
        span.style.fg <= 0xffffff and span.style.bg <= 0xffffff and span.style.attrs._pad == 0;
}

/// Copy ordered, nonempty, disjoint spans. Pass an empty slice to reset.
/// When two spans touch the same glyph, the earlier one wins.
pub fn setSpans(doc: *Document, spans: []const Span) !void {
    if (spans.len > max_spans) return error.TooManySpans;
    const copy = try doc.allocator.dupe(Span, spans);
    errdefer doc.allocator.free(copy);
    try doc.adoptSpans(copy);
}

/// Transfer a fresh allocation made with the document allocator. The
/// caller retains ownership on failure. Do not pass the current spans.
pub fn adoptSpans(doc: *Document, spans: []Span) !void {
    if (spans.len > max_spans) return error.TooManySpans;
    var end: usize = 0;
    for (spans) |span| {
        if (span.start < end or span.start == span.end or !doc.validSpan(span))
            return error.InvalidSpan;
        end = span.end;
    }
    doc.allocator.free(doc.spans);
    doc.spans = spans;
}

fn styleAt(doc: *const Document, opts: Paint, j: usize, start: usize, end: usize) core.Style {
    if (opts.highlight) |mark| if (mark.touches(start, end)) return mark.style;
    if (j < doc.spans.len and doc.spans[j].touches(start, end)) return doc.spans[j].style;
    return opts.style;
}

/// Paint at the indexed width, clipping to the destination without reflow.
/// Unused cells remain untouched. The return value includes blank rows.
pub fn draw(doc: *const Document, c: core.Canvas, first: usize, opts: Paint) !usize {
    if (opts.highlight) |span| if (!doc.validSpan(span)) return error.InvalidSpan;
    if (c.w == 0 or c.h == 0 or first >= doc.rows()) return 0;
    const visible = @min(c.h, doc.rows() - first);
    const lines = doc.index.items[first..][0..visible];
    var j = doc.spanAt(lines[0].start);
    for (lines, 0..) |line, y| {
        if (line.start == line.end) continue;
        const bytes = doc.text[line.start..line.end];
        while (j < doc.spans.len and doc.spans[j].end <= line.start) j += 1;
        if (doc.width == 1 and uni.next(bytes).?.width == 2) {
            c.put(0, y, '…', doc.styleAt(opts, j, line.start, line.end));
            continue;
        }
        if ((j == doc.spans.len or doc.spans[j].start >= line.end) and
            (opts.highlight == null or !opts.highlight.?.touches(line.start, line.end)))
        {
            _ = c.text(0, y, bytes, opts.style);
            continue;
        }

        // Split only at glyph boundaries. A search can match an interior
        // codepoint of a ZWJ sequence or a single combining mark.
        var i: usize = line.start;
        var run = i;
        var x: usize = 0;
        var run_x: usize = 0;
        var style = opts.style;
        while (i < line.end and x < c.w) {
            const g = uni.next(doc.text[i..line.end]).?;
            if (g.width > c.w - x) break;
            const end = i + g.len;
            while (j < doc.spans.len and doc.spans[j].end <= i) j += 1;
            const next = doc.styleAt(opts, j, i, end);
            if (!style.eql(next)) {
                if (run < i) _ = c.text(run_x, y, doc.text[run..i], style);
                run = i;
                run_x = x;
                style = next;
            }
            x += g.width;
            i = end;
        }
        if (run < i) _ = c.text(run_x, y, doc.text[run..i], style);
    }
    return visible;
}

test "locate accounts for the rest of a word and preserves a scroll anchor" {
    const t = std.testing;
    var doc = try initBorrowed(t.allocator, "aaa abcdeXy bla\r\n\n海", 10, .word);
    defer doc.deinit();
    try t.expectEqual(Position{ .row = 1, .column = 5 }, (try doc.locate(9)).?);
    try t.expectEqual(Row{ .start = 0, .end = 3, .next = 4 }, doc.row(0).?);
    try t.expectEqual(Position{ .row = 0, .column = 3 }, (try doc.locate(3)).?);
    const anchor = doc.row(1).?.start;
    _ = try doc.reflow(15, .word);
    try t.expectEqual(Position{ .row = 0, .column = 4 }, (try doc.locate(anchor)).?);
    try t.expectEqual(Position{ .row = 0, .column = 15 }, (try doc.locate(16)).?);
    try t.expectEqual(Row{ .start = 17, .end = 17, .next = 18 }, doc.row(1).?);
    try t.expectEqual(Position{ .row = 2, .column = 2 }, (try doc.locate(doc.text.len)).?);
    try t.expectEqual(Range{ .start = 15, .end = 17 }, try doc.selection(17, 16));
    try t.expectError(error.InvalidOffset, doc.locate(19));
    try t.expectEqual(0, try doc.reflow(0, .glyph));
    try t.expect(try doc.locate(anchor) == null);
    try t.expect(doc.hit(0, 0) == null);
    _ = try doc.reflow(1, .glyph);
    const last = doc.rows() - 1;
    try t.expectEqual(Hit{ .start = 18, .end = 21, .tag = 0 }, doc.hit(0, last).?);
    try t.expectEqual(Position{ .row = last, .column = 1 }, (try doc.locate(21)).?);
}

test "inside a display glyph, the first span wins and a temporary highlight preserves its tag" {
    const t = std.testing;
    var doc = try init(t.allocator, "👩‍🔧fix", 10, .word);
    defer doc.deinit();
    var it = try doc.matches("🔧", 0);
    const match = it.next().?;
    try t.expectEqual(Range{ .start = 7, .end = 11 }, match);
    try t.expectEqual(Range{ .start = 0, .end = 11 }, try doc.selection(match.end, match.start));
    try t.expectEqual(Position{ .row = 0, .column = 0 }, (try doc.locate(7)).?);
    const base = Span{ .start = 0, .end = 4, .style = .{ .fg = 1 }, .tag = 42 };
    const mark = Span{ .start = match.start, .end = match.end, .style = .{ .fg = 2 }, .tag = 10 };
    try doc.setSpans(&.{ base, mark });
    try t.expectError(error.InvalidSpan, doc.setSpans(&.{ mark, base }));
    var grid = try core.Grid.init(t.allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    try t.expectEqual(1, try doc.draw(c, 0, .{}));
    try t.expectEqual(1, c.get(0, 0).style.fg);
    _ = try doc.draw(c, 0, .{ .highlight = mark });
    for (0..2) |x| {
        try t.expectEqual(Hit{ .start = 0, .end = 11, .tag = 42 }, doc.hit(x, 0).?);
        try t.expectEqual(2, c.get(x, 0).style.fg);
    }
    try t.expectEqual('f', c.get(2, 0).cp);
    try t.expect(doc.hit(5, 0) == null);
    try doc.setSpans(&.{});
    try t.expectEqual(0, doc.hit(1, 0).?.tag);
    _ = try doc.reflow(1, .glyph);
    _ = try doc.draw(c, 0, .{ .highlight = mark });
    try t.expectEqual('…', c.get(0, 0).cp);
    try t.expectEqual(2, c.get(0, 0).style.fg);
}

test "document search resumes on exact scalar offsets even between joined characters" {
    const t = std.testing;
    var doc = try initBorrowed(t.allocator, "KſkSKs!e\u{301}", 2, .word);
    defer doc.deinit();
    var it = try doc.matches("ks", 0);
    try t.expectEqual(Range{ .start = 0, .end = 5 }, it.next().?);
    var next = try doc.matches("Kſ", it.offset);
    try t.expectEqual(Range{ .start = 5, .end = 7 }, next.next().?);
    try t.expectEqual(Range{ .start = 7, .end = 9 }, next.next().?);
    try t.expect(next.next() == null);
    var empty = try doc.matches("", 5);
    try t.expect(empty.next() == null);
    try t.expectError(error.InvalidOffset, doc.matches("k", 1));
    try t.expectError(error.InvalidUtf8, doc.matches("\xff", 0));
    try t.expectError(error.QueryTooLong, doc.matches("q" ** 513, 0));
    var accent = try doc.matches("\u{301}", 11);
    const range = accent.next().?;
    try t.expectEqual(11, range.start);
    try t.expectEqual(10, (try doc.selection(range.start, range.end)).start);
}

test "failed reflow or span replacement leaves the previous text, layout and actions intact" {
    const t = std.testing;
    var fail = t.FailingAllocator.init(t.allocator, .{});
    var data = "one two three".*;
    var doc = try init(fail.allocator(), &data, data.len, .word);
    defer doc.deinit();
    data[0] = 'X';
    const link = Span{ .start = 4, .end = 7, .tag = 3, .style = .{} };
    try doc.setSpans(&.{link});
    fail.fail_index = fail.alloc_index;
    fail.resize_fail_index = fail.resize_index;
    try t.expectError(error.OutOfMemory, doc.reflow(2, .glyph));
    try t.expectError(error.OutOfMemory, doc.setSpans(&.{link}));
    try t.expectEqualStrings("one two three", doc.text);
    try t.expectEqual(1, doc.rows());
    try t.expectEqual(3, doc.hit(5, 0).?.tag);
    try t.expectEqual(1, try doc.reflow(13, .word));
    try t.expectEqual(1, try doc.reflow(13, .glyph));
    try t.expectError(error.InvalidWidth, doc.reflow(8193, .glyph));
    try t.expectError(error.InvalidUtf8, init(t.allocator, "\xc3", 1, .glyph));
}

test "indexed rows agree with immediate paint and round-trip both halves of each hit" {
    const t = std.testing;
    const Wrapped = @import("widgets.zig").WrappedText;
    var full = try core.Grid.init(t.allocator, 16, 10);
    defer full.deinit();
    var window = try core.Grid.init(t.allocator, 16, 10);
    defer window.deinit();
    var random = std.Random.DefaultPrng.init(46302);
    const rng = random.random();
    const tokens = [_][]const u8{ "a", " ", "   ", " \u{301}", "。", "「", "びゅ", "\x1b", "猫", "K", "👍🏾", "👩‍🔧", "🇧🇷", "e\u{301}", "\r", "\n", "\r\n" };
    var buffer: [256]u8 = undefined;
    for (0..350) |_| {
        var n: usize = 0;
        for (0..rng.uintAtMost(usize, 60)) |_| {
            const token = tokens[rng.uintLessThan(usize, tokens.len)];
            if (n + token.len > buffer.len) break;
            @memcpy(buffer[n..][0..token.len], token);
            n += token.len;
        }
        const text = buffer[0..n];
        var doc = try initBorrowed(t.allocator, text, 0, .word);
        defer doc.deinit();
        if (text.len > 0) try doc.setSpans(&.{.{ .start = 0, .end = n, .style = .{ .fg = 3 }, .tag = 1 }});
        for ([_]Wrap{ .word, .glyph, .prose }) |wrap| {
            const width = rng.intRangeAtMost(usize, 1, 14);
            const count = try doc.reflow(width, wrap);
            const block = Wrapped{ .text = text, .wrap = wrap };
            try t.expectEqual(block.height(width, text.len), count);
            var start: usize = 0;
            for (0..count) |i| {
                const line = doc.row(i).?;
                try t.expect(line.start == start and start <= line.end and line.end <= line.next and start < line.next);
                try t.expectEqual(Position{ .row = i, .column = 0 }, (try doc.locate(start)).?);
                var col: usize = 0;
                var byte = start;
                while (byte < line.end) {
                    const g = uni.next(text[byte..line.end]).?;
                    const next = byte + g.len;
                    const cols = @min(g.width, width);
                    for (col..col + cols) |x|
                        try t.expectEqual(Hit{ .start = byte, .end = next, .tag = 1 }, doc.hit(x, i).?);
                    try t.expectEqual(Position{ .row = i, .column = col }, (try doc.locate(byte)).?);
                    byte = next;
                    col += cols;
                }
                try t.expect(doc.hit(col, i) == null);
                start = line.next;
            }
            try t.expectEqual(text.len, start);

            // A destination narrower than the index must not pull a later
            // glyph left over the clipped half of a two-cell glyph.
            const first = rng.uintAtMost(usize, count);
            const w = rng.uintAtMost(usize, width);
            const area = core.Rect{ .x = 1, .y = 1, .w = width, .h = 8 };
            full.canvas().clear(.{});
            window.canvas().clear(.{});
            const expected = full.canvas().view(area);
            const visible = block.draw(expected, first, .{ .fg = 3 });
            const actual = window.canvas().view(area).view(.{ .w = w, .h = 8 });
            try t.expectEqual(if (w == 0) 0 else visible, try doc.draw(actual, first, .{}));
            for (0..8) |y| for (0..width) |x| {
                const cell = expected.get(x, y);
                const clipped = x >= w or (x + 1 == w and cell.tail.wide);
                try t.expect((if (clipped) core.Cell{} else cell).eql(window.canvas().get(x + 1, y + 1)));
            };
        }
    }
}

test "failed growth restores every row even after overwriting a full index" {
    const t = std.testing;
    const source = "月が出る「空」。 A table\r\n\nfoo bar 観測値。" ** 5;
    for ([_]Wrap{ .word, .glyph, .prose }) |mode| {
        var fail = t.FailingAllocator.init(t.allocator, .{});
        var doc = try initBorrowed(fail.allocator(), source, 19, mode);
        defer doc.deinit();
        const expected = try t.allocator.dupe(Entry, doc.index.items);
        defer t.allocator.free(expected);
        try t.expect(expected.len > 5);
        const link = Span{ .start = 0, .end = 3, .tag = 8, .style = .{} };
        try doc.setSpans(&.{link});
        fail.fail_index = fail.alloc_index;
        fail.resize_fail_index = fail.resize_index;
        try t.expectError(error.OutOfMemory, doc.reflow(1, .prose));
        try t.expectEqual(mode, doc.wrap);
        try t.expectEqual(19, doc.width);
        try t.expectEqualSlices(Entry, expected, doc.index.items);
        try t.expectEqual(8, doc.hit(1, 0).?.tag);
        _ = try doc.reflow(0, .glyph);
        try t.expectError(error.OutOfMemory, doc.reflow(1, .word));
        try t.expectEqual(0, doc.rows());
        try t.expectEqual(0, doc.width);
        _ = try doc.reflow(19, mode);
        try t.expectEqualSlices(Entry, expected, doc.index.items);
    }
}

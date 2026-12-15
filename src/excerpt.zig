//! A single display row around a literal search result. The source stays
//! borrowed and unmodified. No search, allocation or style choices here.
const std = @import("std");
const unicode = @import("unicode.zig");
const grapheme = @import("grapheme.zig");
const Match = @import("casefold.zig").Match;
const Text = []const u8;

pub const Excerpt = struct {
    /// Visible half-open source range, in UTF-8 bytes.
    start: usize,
    end: usize,
    /// Visible part of the expanded match, also absolute source bytes.
    hit_start: usize,
    hit_end: usize,
    /// Half-open cells to highlight relative to the row, including any
    /// offset for a leading marker. If the first cluster cannot fit the
    /// trailing marker alone is highlighted and hit_start == hit_end.
    highlight_start: usize,
    highlight_end: usize,
    /// Total width including the requested markers.
    cells: usize,
    /// Paint a one-cell ellipsis at each indicated edge. Omitted text need
    /// not have a marker when the match needs the space.
    leading: bool,
    trailing: bool,
    full_hit: bool,
};

const Unit = struct { len: usize, cells: usize };

// Advance both segmenters to a common boundary. One editing cluster can
// contain many renderer glyphs, including an unbounded run of marks.
fn unit(text: Text) Unit {
    const first = grapheme.next(text).?;
    if (text[0] < 128 and (first == 1 or text[0] == '\r')) return .{ .len = first, .cells = 1 };
    var end = first;
    var pos: usize = 0;
    var cells: usize = 0;
    while (pos < end) {
        const glyph = unicode.next(text[pos..]).?;
        pos += glyph.len;
        cells += glyph.width;
        while (end < pos) end += grapheme.next(text[end..]).?;
    }
    return .{ .len = pos, .cells = cells };
}

// Only snap once per window. Repeated reverse stepping over a long run of
// regional indicators would have to recover parity from the start each time.
fn anchor(text: Text, offset: usize) usize {
    const start = grapheme.snap(text, offset, false);
    return if (unicode.snap(text, start, false) == start) start else 0;
}

const Context = struct {
    offset: usize,
    cells: usize = 0,
    marker: bool = false,
};

fn after(text: Text, start: usize, room: usize) Context {
    var result = Context{ .offset = start };
    while (result.offset < text.len and result.cells < room) {
        const u = unit(text[result.offset..]);
        if (u.cells > room - result.cells or (u.cells == room - result.cells and result.offset + u.len < text.len)) {
            result.marker = true;
            result.cells += 1;
            break;
        }
        result.offset += u.len;
        result.cells += u.cells;
    }
    return result;
}

fn before(text: Text, room: usize, limit: usize) Context {
    if (room == 0 or text.len == 0) return .{ .offset = text.len };
    // A suffix fitting in room cells cannot use more than this many
    // source bytes, even for packed emoji or collapsed CRLF pairs.
    var start = anchor(text, text.len -| room * unicode.max_glyph_bytes);
    var pos = start;
    var cells: usize = 0;
    while (pos < text.len) {
        const u = unit(text[pos..]);
        pos += u.len;
        cells += u.cells;
        while (cells + @as(usize, @intFromBool(start != 0)) > room) {
            const drop = unit(text[start..]);
            cells -= drop.cells;
            start += drop.len;
        }
    }
    // In prose, trade a short word fragment for a complete word. Preserve
    // punctuation in identifiers and never cut after a space carrying marks.
    if (start > 0 and text[start - 1] != ' ') {
        var next = start;
        var trim: usize = 0;
        while (next < text.len and trim < limit / 3) {
            const u = unit(text[next..]);
            const space = text[next] == ' ' and u.len == 1;
            trim += u.cells;
            next += u.len;
            if (space and next < text.len) {
                start = next;
                cells -= trim;
                break;
            }
        }
    }
    return .{ .offset = start, .cells = cells + @as(usize, @intFromBool(start != 0)), .marker = start != 0 };
}

/// Fit a nonempty UTF-8 byte match into one row. Expand to complete
/// graphemes and display glyphs, then share spare cells between the sides.
/// A long match takes priority over context and omission markers. Render
/// CRLF, CR and LF as one ↵ each, and tab as ⇥. All other glyphs follow
/// Canvas.text. Input is valid UTF-8 up to 1 MiB, limit is 0..8192 cells.
pub fn excerpt(text: Text, hit: Match, limit: usize) error{ TextTooLong, InvalidLimit, InvalidUtf8, InvalidRange }!Excerpt {
    if (text.len > 1 << 20) return error.TextTooLong;
    if (limit > 8192) return error.InvalidLimit;
    if (hit.start >= hit.end or hit.end > text.len) return error.InvalidRange;
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    if (text[hit.start] & 0xc0 == 0x80 or (hit.end < text.len and text[hit.end] & 0xc0 == 0x80))
        return error.InvalidRange;

    var first = anchor(text, hit.start);
    var end = first;
    var used: usize = 0;
    while (end < hit.end) {
        const u = unit(text[end..]);
        if (end + u.len <= hit.start) {
            end += u.len;
            first = end;
            continue;
        }
        if (u.cells > limit - used) break;
        used += u.cells;
        end += u.len;
    }
    const full = end >= hit.end;
    const room = limit - used;
    const right_share = if (full) after(text, end, room / 2).cells else 0;
    const left = before(text[0..first], if (full) room - right_share else 0, limit);
    const right = if (full) after(text, end, room - left.cells) else Context{
        .offset = end,
        .cells = @intFromBool(room > 0),
        .marker = room > 0,
    };
    return .{
        .start = left.offset,
        .end = right.offset,
        .hit_start = first,
        .hit_end = end,
        .highlight_start = left.cells,
        .highlight_end = left.cells + if (used == 0) right.cells else used,
        .cells = left.cells + used + right.cells,
        .leading = left.marker,
        .trailing = right.marker,
        .full_hit = full,
    };
}

const t = std.testing;

test "excerpt reclaims unused context and prefers complete words" {
    const text = "Use the ramp to the right of the main entrance";
    const hit = Match{ .start = text.len - 8, .end = text.len };
    const part = try excerpt(text, hit, 20);
    try t.expectEqualStrings("the main entrance", text[part.start..part.end]);
    try t.expect(part.leading and !part.trailing and part.full_hit);
    try t.expectEqual(10, part.highlight_start);
    try t.expectEqual(18, part.highlight_end);
    const at_start = try excerpt("abcde", .{ .start = 0, .end = 1 }, 4);
    try t.expect(!at_start.leading and at_start.trailing and at_start.end == 3 and at_start.cells == 4);
    const middle = try excerpt("abcDEFghi", .{ .start = 3, .end = 6 }, 7);
    try t.expectEqual(Excerpt{
        .start = 2,
        .end = 7,
        .hit_start = 3,
        .hit_end = 6,
        .highlight_start = 2,
        .highlight_end = 5,
        .cells = 7,
        .leading = true,
        .trailing = true,
        .full_hit = true,
    }, middle);
}

test "excerpt prioritizes the first complete hit cluster over either marker" {
    const text = "a東京b";
    const hit = Match{ .start = 1, .end = 7 };
    for (0..7) |limit| {
        const part = try excerpt(text, hit, limit);
        try t.expectEqual(1, part.hit_start);
        const shown: usize = @min(2, limit / 2);
        try t.expectEqual(1 + 3 * shown, part.hit_end);
        try t.expectEqual(limit >= 4, part.full_hit);
        try t.expectEqual(limit, part.cells);
        try t.expectEqual(if (limit == 1) 1 else shown * 2, part.highlight_end - part.highlight_start);
        if (limit < 5) try t.expect(!part.leading and part.trailing == (limit % 2 != 0));
    }
    const narrow = try excerpt("aक्षिb", .{ .start = 7, .end = 10 }, 2);
    try t.expect(narrow.trailing and !narrow.full_hit and narrow.hit_start == 1 and narrow.hit_end == 1 and narrow.cells == 1);
    const enough = try excerpt("aक्षिb", .{ .start = 7, .end = 10 }, 3);
    try t.expect(enough.full_hit and enough.start == 1 and enough.end == 13 and enough.cells == 3);
}

test "excerpt expands matches and counts CRLF, tab and packed emoji in display cells" {
    const row = "a\r\nb\t";
    const newline = try excerpt(row, .{ .start = 2, .end = 3 }, 4);
    try t.expect(newline.hit_start == 1 and newline.hit_end == 3 and newline.highlight_start == 1 and newline.highlight_end == 2);
    try t.expect(newline.cells == 4 and newline.start == 0 and newline.end == row.len);
    for ([_]Text{ "e\u{301}", "🇯🇵", "👩‍💻", "한", "क्षि", "e" ++ ("\u{301}" ** 32) }) |cluster| {
        var buf: [128]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "a{s}b", .{cluster});
        const width = unicode.width(cluster);
        for (1..1 + cluster.len) |i| {
            if (text[i] & 0xc0 == 0x80) continue;
            const n = try std.unicode.utf8ByteSequenceLength(text[i]);
            const visible = try excerpt(text, .{ .start = i, .end = i + n }, width);
            try t.expect(visible.full_hit and visible.cells == width);
            try t.expectEqualStrings(cluster, text[visible.hit_start..visible.hit_end]);
        }
    }
}

test "excerpt context matches forward segmentation of flags and line breaks" {
    for ([_]Text{ "🇯🇵" ** 2048 ++ "🇯", "a\r\n" ** 257, "a" ** 720 ++ "京", "👨‍👩‍👧‍👦e\u{301}\t漢字\r\nend" }) |value| {
        for (0..33) |room| {
            var first: usize = 0;
            var cells = unicode.width(value) - std.mem.count(u8, value, "\r\n");
            while (first < value.len and cells + @as(usize, @intFromBool(first != 0)) > room) {
                const pair = std.mem.startsWith(u8, value[first..], "\r\n");
                const g = unicode.next(value[first..]).?;
                first += if (pair) 2 else g.len;
                cells -= if (pair) 1 else g.width;
            }
            try t.expectEqual(first, before(value, room, room).offset);
        }
    }
}

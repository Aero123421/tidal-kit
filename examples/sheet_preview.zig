//! Wrap and highlight the field with the same row index. A resize follows
//! the match until the reader scrolls, then follows the byte they were reading.
const std = @import("std");
const ui = @import("tidal");
const Find = @import("sheet_find.zig");

const Preview = @This();

document: ?ui.Document = null,
hit: ?ui.search.Match = null,
top_byte: ?usize = null,

pub fn clear(self: *Preview) void {
    if (self.document) |*doc| doc.deinit();
    self.* = .{};
}

/// Keep the exact byte across repeated resizes. Mapping from a rounded
/// row start after every reflow would drift toward the beginning.
pub fn scrolled(self: *Preview, first: usize) void {
    if (self.document) |*doc| {
        if (doc.row(first)) |row| self.top_byte = row.start;
    }
}

pub fn open(
    self: *Preview,
    allocator: std.mem.Allocator,
    text: []const u8,
    transient: bool,
    raw: bool,
    query: ?*const Find.Query,
) !void {
    std.debug.assert(self.document == null);
    // Raw fields retain all whitespace. Prefer whole words and CJK
    // punctuation in notes, except when spaces themselves carry data.
    const needle = if (query) |q| q.text() else "";
    const preserve = raw or std.mem.indexOf(u8, text, "  ") != null or
        std.mem.startsWith(u8, needle, " ") or std.mem.endsWith(u8, needle, " ");
    const wrap: ui.Document.Wrap = if (preserve) .glyph else .prose;
    // The parser decodes doubled quotes into scratch space reused by headings.
    self.document = if (transient)
        try ui.Document.init(allocator, text, 0, wrap)
    else
        try ui.Document.initBorrowed(allocator, text, 0, wrap);
    if (!raw and query != null) self.hit = query.?.find(text);
}

pub fn draw(self: *Preview, pane: ui.Canvas, scroll: *ui.virtual.Viewport, theme: ui.widgets.Theme) !usize {
    const doc = &self.document.?;
    const rows = try doc.reflow(pane.w, doc.wrap);
    if (self.top_byte) |start| {
        if (try doc.locate(start)) |p| scroll.first = p.row;
    } else if (self.hit) |hit| {
        if (try doc.locate(hit.start)) |p| scroll.first = p.row -| @min(2, pane.h / 3);
    }
    scroll.fit(rows, pane.h);
    _ = try doc.draw(pane, scroll.first, .{
        .style = theme.normal(),
        .highlight = if (self.hit) |m| .{
            .start = m.start,
            .end = m.end,
            .style = .{ .fg = theme.accent, .bg = theme.bg, .attrs = .{ .bold = true, .underline = true } },
        } else null,
    });
    return rows;
}

test "whole words and CJK punctuation share the same highlight and scroll positions" {
    const t = std.testing;
    var preview = Preview{};
    defer preview.clear();
    var grid = try ui.Grid.init(t.allocator, 23, 5);
    defer grid.deinit();
    const c = grid.canvas();
    var scroll = ui.virtual.Viewport{};
    const note = "Use the ramp to the right of the main entrance";
    const query = try Find.Query.init("right");
    try preview.open(t.allocator, note, false, false, &query);
    _ = try preview.draw(c, &scroll, .{});
    try t.expectEqual(@as(u21, 'r'), c.get(0, 1).cp);
    try t.expect(c.get(4, 1).style.attrs.underline);
    try t.expect(!c.get(5, 1).style.attrs.underline);
    preview.clear();
    const japanese = try Find.Query.init("口");
    try preview.open(t.allocator, "港の入口。", false, false, &japanese);
    _ = try preview.draw(c.view(.{ .w = 8, .h = 2 }), &scroll, .{});
    try t.expectEqual(@as(u21, '口'), c.get(0, 1).cp);
    try t.expect(c.get(1, 1).style.attrs.underline);
    try t.expectEqual(@as(u21, '。'), c.get(2, 1).cp);
}

test "a hard break, a wrapped match and reused scratch never separate the highlight from the text" {
    const t = std.testing;
    var preview = Preview{};
    defer preview.clear();
    var grid = try ui.Grid.init(t.allocator, 5, 2);
    defer grid.deinit();
    var scroll = ui.virtual.Viewport{};
    var text = "note\r\nABC東京".*;
    const query = try Find.Query.init("東京");
    try preview.open(t.allocator, &text, true, false, &query);
    @memset(&text, 'x');
    const c = grid.canvas();
    _ = try preview.draw(c, &scroll, .{});
    const doc = &preview.document.?;
    const p = (try doc.locate(9)).?;
    try t.expectEqual(@as(u21, '東'), c.get(p.column, p.row - scroll.first).cp);
    try t.expect(c.get(p.column, p.row - scroll.first).style.attrs.underline);
    const q = (try doc.locate(12)).?;
    try t.expectEqual(@as(u21, '京'), c.get(q.column, q.row - scroll.first).cp);
    try t.expect(c.get(q.column + 1, q.row - scroll.first).style.attrs.underline);
}

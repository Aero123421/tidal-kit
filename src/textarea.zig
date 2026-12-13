//! An owned, bounded multiline text control for forms and message drafts.
//! Route input only to the focused control. Draw into any borrowed canvas.
//! The host decides whether to submit or cancel. No data leaves the process.
const std = @import("std");
const editor = @import("editor.zig");
const input = @import("input.zig");
const Paste = @import("interaction.zig").Paste;
const Canvas = @import("core.zig").Canvas;
const Theme = @import("widgets.zig").Theme;

const TextArea = @This();
pub const limit = 1 << 20;
pub const Result = enum(u32) { ignored, moved, edited, rejected };
pub const State = struct {
    row: usize,
    column: usize,
    line_count: usize,
    selection: editor.Range,
};

model: editor.Editor,
paste: Paste,

/// UTF-8 with tabs, LF or CRLF. The cursor starts at the end.
/// The maximum applies independently to the document and paste buffer.
pub fn init(allocator: std.mem.Allocator, initial: []const u8, max_bytes: usize) !TextArea {
    if (max_bytes == 0 or max_bytes > limit) return error.InvalidOptions;
    var model = try draft(allocator, initial, max_bytes);
    errdefer model.deinit();
    return .{ .model = model, .paste = .{ .storage = try allocator.alloc(u8, max_bytes) } };
}

fn draft(a: std.mem.Allocator, value: []const u8, max_bytes: usize) !editor.Editor {
    var m = try editor.Editor.init(a, value, .{ .max_bytes = max_bytes });
    m.moveTo(.{ .row = m.lineCount() - 1, .column = std.math.maxInt(usize) }, false);
    return m;
}

pub fn deinit(self: *TextArea) void {
    self.model.allocator.free(self.paste.storage);
    self.model.deinit();
    self.* = undefined;
}

/// Borrows the current document until the next edit.
pub fn text(self: *const TextArea) []const u8 {
    return self.model.text();
}

/// Selected UTF-8 borrowed until the next edit.
pub fn selected(self: *const TextArea) []const u8 {
    return self.model.selected();
}

/// Select a range of UTF-8 bytes in either direction. A nonempty range
/// expands to whole display glyphs and CRLF. Equal offsets set a caret
/// on the left boundary. Invalid offsets leave even a pending paste intact.
pub fn selectBytes(self: *TextArea, anchor: usize, cursor: usize) error{InvalidOffset}!void {
    try self.model.selectBytes(anchor, cursor);
    self.cancelPaste();
}

/// Move to a zero-based row and cell column, clamped to the document.
/// Inside a wide glyph or tab, stop at its left edge.
pub fn moveTo(self: *TextArea, pos: editor.Position, extend: bool) void {
    self.model.moveTo(pos, extend);
    self.cancelPaste();
}

/// Cursor coordinates are zero-based terminal cells. Selection offsets
/// form a half-open byte range suitable for slicing text().
pub fn state(self: *const TextArea) State {
    const pos = self.model.cursor();
    return .{ .row = pos.row, .column = pos.column, .line_count = self.model.lineCount(), .selection = self.model.selection() };
}

/// Reset history, selection, local clipboard and any pending paste on success.
pub fn set(self: *TextArea, value: []const u8) !void {
    const next = try draft(self.model.allocator, value, self.paste.storage.len);
    self.model.deinit();
    self.model = next;
    self.cancelPaste();
}

/// End a pointer gesture and insert at the cursor. Empty or rejected input
/// leaves the selection and document intact.
pub fn insert(self: *TextArea, value: []const u8) !void {
    self.model.cancelDrag();
    try self.model.insert(value);
    self.cancelPaste();
}

pub fn cancelPaste(self: *TextArea) void {
    self.paste = .{ .storage = self.paste.storage };
}

fn rejected(err: anyerror) error{OutOfMemory}!Result {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    return .rejected;
}

/// Submit one completed paste. This cancels any incomplete stream or drag.
/// Truncated or invalid input leaves the selection and history unchanged.
pub fn pasteBytes(self: *TextArea, bytes: []const u8, truncated: bool) error{OutOfMemory}!Result {
    self.model.cancelDrag();
    self.cancelPaste();
    if (truncated or bytes.len > self.paste.storage.len) return .rejected;
    @memcpy(self.paste.storage[0..bytes.len], bytes);
    return self.commitPaste(bytes.len);
}

fn commitPaste(self: *TextArea, len: usize) error{OutOfMemory}!Result {
    if (len == 0) return .ignored;
    const bytes = self.paste.storage[0..len];
    // Some terminals translate LF to a bare CR, even during paste.
    for (bytes, 0..) |*b, i| {
        if (b.* == '\r' and (i + 1 == len or bytes[i + 1] != '\n')) b.* = '\n';
    }
    self.model.insert(bytes) catch |err| return rejected(err);
    return .edited;
}

/// Pass paste events intact. Bytes accumulate without redrawing. Only the
/// final event can edit the document. A host action can call cancelPaste().
pub fn handle(self: *TextArea, event: input.Event) error{OutOfMemory}!Result {
    if (event == .paste_begin) self.model.cancelDrag();
    switch (self.paste.feed(event)) {
        .pending => return .ignored,
        .rejected => return .rejected,
        .complete => |bytes| return self.commitPaste(bytes.len),
        .other => {},
    }
    // A displaced paste must never replace a selection made since it began.
    if (self.paste.active) self.cancelPaste();
    if (event == .focus and !event.focus) self.model.cancelDrag();
    switch (event) {
        .key => |key| return switch (self.model.key(key) catch |err| return rejected(err)) {
            .edited, .cut => .edited,
            .moved, .copied => .moved,
            else => .ignored,
        },
        .mouse => |mouse| return if (self.model.mouse(mouse)) .moved else .ignored,
        else => return .ignored,
    }
}

/// Mouse input uses absolute terminal coordinates from the last draw.
pub fn draw(self: *TextArea, canvas: Canvas, focused: bool, theme: Theme) void {
    if (!focused) self.cancelPaste();
    self.model.draw(canvas, .{
        .numbers = false,
        .focused = focused,
        .theme = .{
            .syntax = .{ .fg = theme.fg, .bg = theme.bg, .accent = theme.accent },
            .active = theme.bg,
            .selection = theme.selected,
        },
    });
}

const t = std.testing;
const Grid = @import("core.zig").Grid;

fn ctrl(cp: u21) input.Event {
    return .{ .key = .{ .code = .char, .cp = cp, .mods = .{ .ctrl = true } } };
}

fn sendPaste(area: *TextArea, value: []const u8) !Result {
    try t.expectEqual(Result.ignored, try area.handle(.paste_begin));
    for (value) |b| try t.expectEqual(Result.ignored, try area.handle(.{ .paste_byte = b }));
    return area.handle(.paste_end);
}

test "text area state distinguishes UTF-8 selections, tab stops and cell columns" {
    var area = try init(t.allocator, "abc\r\n猫\te\u{301}🌊", 64);
    defer area.deinit();
    const s = area.state();
    try t.expectEqual(@as(usize, 1), s.row);
    try t.expectEqual(@as(usize, 7), s.column);
    try t.expectEqual(@as(usize, 2), s.line_count);
    const left = input.Event{ .key = .{ .code = .left, .mods = .{ .shift = true } } };
    _ = try area.handle(left);
    _ = try area.handle(left);
    const range = area.state().selection;
    try t.expectEqualStrings("e\u{301}🌊", area.text()[range.start..range.end]);
    try area.insert("日");
    try t.expectEqualStrings("abc\r\n猫\t日", area.text());
    _ = try area.handle(.{ .key = .{ .code = .enter } });
    try t.expectEqualStrings("abc\r\n猫\t日\r\n", area.text());
    _ = try area.handle(ctrl('z'));
    _ = try area.handle(ctrl('z'));
    try t.expectEqualStrings("abc\r\n猫\te\u{301}🌊", area.text());
    try t.expectEqual(range, area.state().selection);
}

test "atomic paste and programmatic replacement preserve the draft on rejection" {
    try t.expectError(error.InvalidOptions, init(t.allocator, "", 0));
    try t.expectError(error.InvalidOptions, init(t.allocator, "", limit + 1));
    var area = try init(t.allocator, "keep", 8);
    defer area.deinit();
    try t.expectEqual(Result.rejected, try sendPaste(&area, "猫猫"));
    _ = try area.handle(ctrl('a'));
    for ([_][]const u8{ "123456789", "\xff", "bad\x1b", "a\x00b", "\x13" }) |bad| {
        try t.expectEqual(Result.rejected, try sendPaste(&area, bad));
        try t.expectEqualStrings("keep", area.text());
        try t.expectEqual(editor.Range{ .start = 0, .end = 4 }, area.state().selection);
    }
    try t.expectEqual(Result.edited, try sendPaste(&area, "猫\r犬"));
    try t.expectEqualStrings("猫\n犬", area.text());
    try t.expectError(error.DocumentTooLarge, area.set("123456789"));
    try t.expectError(error.UnsupportedControl, area.insert("\r"));
    try t.expectEqual(Result.edited, try area.handle(ctrl('z')));
    try t.expectEqualStrings("keep", area.text());
    try area.set("changed");
    try t.expectEqual(Result.ignored, try area.handle(ctrl('z')));
    try t.expectEqualStrings("changed", area.text());
}

test "text area treats loss of focus or a new edit as a paste boundary" {
    var g = try Grid.init(t.allocator, 9, 4);
    defer g.deinit();
    var area = try init(t.allocator, "猫X", 16);
    defer area.deinit();
    const c = g.canvas().view(.{ .x = 2, .y = 1, .w = 5, .h = 2 });
    area.draw(c, true, .{});
    for (0..4) |i| {
        _ = try area.handle(.paste_begin);
        _ = try area.handle(.{ .paste_byte = 'a' });
        switch (i) {
            0 => _ = try area.handle(.{ .focus = false }),
            1 => area.draw(c, false, .{}),
            2 => _ = try area.handle(.{ .mouse = .{ .button = .left, .kind = .press, .x = 4, .y = 1 } }),
            else => try area.insert("!"),
        }
        try t.expectEqual(Result.rejected, try area.handle(.paste_end));
    }
    try t.expectEqualStrings("猫!X", area.text());
    for (0..9) |width| area.draw(g.canvas().view(.{ .x = 1, .y = 0, .w = width, .h = 1 }), true, .{});
    try t.expectEqualStrings("猫!X", area.text());
}

fn exerciseAllocation(a: std.mem.Allocator) !void {
    var area = try init(a, "AB", 1024);
    defer area.deinit();
    _ = try area.handle(ctrl('a'));
    _ = try area.handle(ctrl('c'));
    try area.insert("CD");
    _ = try sendPaste(&area, "猫\r犬" ** 10);
    try area.set(area.text());
    try t.expectEqualStrings("CD" ++ ("猫\n犬" ** 10), area.text());
}

test "text area allocation failures release partial construction, edits and history" {
    try t.checkAllAllocationFailures(t.allocator, exerciseAllocation, .{});
}

test "wheel browsing resets horizontal pan off the cursor row and restores it on return" {
    var g = try Grid.init(t.allocator, 6, 2);
    defer g.deinit();
    var area = try init(t.allocator, "one\ntwo\nthree\nfour\nfive\n123456789ABCDEF", 128);
    defer area.deinit();
    const c = g.canvas();
    area.draw(c, true, .{});
    try t.expectEqual(@as(u21, 'B'), g.cells[6].cp);
    _ = try area.handle(.{ .mouse = .{ .kind = .press, .button = .wheel_up, .x = 1, .y = 1 } });
    area.draw(c, true, .{});
    try t.expect(g.cells[0].cp == 't' and g.cells[1].cp == 'w');
    try t.expect(g.cells[6].cp == 't' and g.cells[7].cp == 'h');
    _ = try area.handle(.{ .mouse = .{ .kind = .press, .button = .wheel_down, .x = 1, .y = 1 } });
    area.draw(c, true, .{});
    try t.expectEqual(@as(u21, 'B'), g.cells[6].cp);
    _ = try area.handle(.{ .key = .{ .code = .up } });
    area.draw(c, true, .{});
    try t.expectEqual(@as(u21, 'f'), g.cells[0].cp);
}

test "blur cancels an unfinished mouse drag before a batched focus return" {
    var g = try Grid.init(t.allocator, 8, 2);
    defer g.deinit();
    var area = try init(t.allocator, "abcdef\nghi", 32);
    defer area.deinit();
    area.draw(g.canvas(), true, .{});
    _ = try area.handle(.{ .mouse = .{ .kind = .press, .button = .left, .x = 1, .y = 0 } });
    _ = try area.handle(.{ .focus = false });
    _ = try area.handle(.{ .focus = true });
    area.draw(g.canvas(), true, .{});
    try t.expectEqual(Result.ignored, try area.handle(.{ .mouse = .{ .kind = .release, .button = .left, .x = 4, .y = 0 } }));
    try area.insert("!");
    try t.expectEqualStrings("a!bcdef\nghi", area.text());
}

test "a press survives scrolling without reinterpreting its cell after repaint" {
    var g = try Grid.init(t.allocator, 5, 2);
    defer g.deinit();
    for ([_]bool{ false, true }) |redraw| {
        var a = try init(t.allocator, "abc\nabcdefghij", 24);
        defer a.deinit();
        a.draw(g.canvas(), true, .{});
        try t.expectEqual('g', g.canvas().get(0, 1).cp);
        var pointer = input.Mouse{ .kind = .press, .button = .left, .x = 0, .y = 0 };
        try t.expectEqual(Result.moved, try a.handle(.{ .mouse = pointer }));
        if (redraw) {
            a.draw(g.canvas(), true, .{});
            try t.expectEqual('a', g.canvas().get(0, 0).cp);
            try t.expectEqual(Grid.TextCursor{ .x = 3, .y = 0 }, g.text_cursor.?);
            pointer.kind = .move;
            try t.expectEqual(Result.moved, try a.handle(.{ .mouse = pointer }));
        }
        pointer.kind = .release;
        pointer.button = .none;
        try t.expectEqual(Result.moved, try a.handle(.{ .mouse = pointer }));
        try t.expectEqualStrings("", a.model.selected());
        try a.insert("Y");
        try t.expectEqualStrings("abcY\nabcdefghij", a.text());
    }
}

test "only a live drag may extend the selection on release" {
    var g = try Grid.init(t.allocator, 15, 3);
    defer g.deinit();
    const c = g.canvas().view(.{ .w = 10, .h = 2 });
    const press = input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = 1, .y = 0 } };
    const release = input.Event{ .mouse = .{ .kind = .release, .button = .left, .x = 4, .y = 0 } };
    const Change = enum { key, paste, undo, reposition, resize, gutter, scroll, blur, outside };
    for (std.enums.values(Change)) |change| {
        var a = try init(t.allocator, "abcdef", 24);
        defer a.deinit();
        try a.insert("!");
        a.draw(c, true, .{});
        try t.expectEqual(Result.moved, try a.handle(press));
        switch (change) {
            .key => _ = try a.handle(.{ .key = .{ .code = .char, .cp = 'X' } }),
            .paste => try t.expectEqual(Result.rejected, try sendPaste(&a, "\x1b")),
            .undo => try t.expect(a.model.undo()),
            .reposition => a.draw(g.canvas().view(.{ .x = 1, .w = 10, .h = 2 }), true, .{}),
            .resize => a.draw(g.canvas(), true, .{}),
            .gutter => a.model.draw(c, .{ .numbers = true }),
            .scroll => a.model.scroll(1),
            .blur => a.draw(c, false, .{}),
            .outside => _ = try a.handle(.{ .mouse = .{ .kind = .press, .button = .left, .x = 12, .y = 0 } }),
        }
        const before = a.state();
        try t.expectEqual(Result.ignored, try a.handle(release));
        try t.expectEqualDeep(before, a.state());
    }
}

test "dragging off a tiny viewport advances across clipped tabs and wide glyphs" {
    var g = try Grid.init(t.allocator, 1, 1);
    defer g.deinit();
    var a = try init(t.allocator, "海\tz", 24);
    defer a.deinit();
    a.model.moveTo(.{ .row = 0, .column = 0 }, false);
    a.draw(g.canvas(), true, .{});
    _ = try a.handle(.{ .mouse = .{ .kind = .press, .button = .left, .x = 0, .y = 0 } });
    for ([_][]const u8{ "海", "海\t", "海\tz" }) |selection| {
        _ = try a.handle(.{ .mouse = .{ .kind = .move, .button = .left, .x = 1, .y = 0 } });
        try t.expectEqualStrings(selection, a.model.selected());
        a.draw(g.canvas(), true, .{});
    }
    _ = try a.handle(.{ .mouse = .{ .kind = .release, .button = .left, .x = 1, .y = 0 } });
    try t.expectEqualStrings("海\tz", a.model.selected());
}

test "a backwards selection stays distinguishable under the caret through undo" {
    var g = try Grid.init(t.allocator, 8, 1);
    defer g.deinit();
    for ([_][]const u8{ "ab", "a海", "a👩‍💻", "abc\t", "a\r\n", "a\n" }) |value| {
        var a = try init(t.allocator, value, 32);
        defer a.deinit();
        for ([_]bool{ false, true }) |extend| {
            try a.set(value);
            _ = try a.handle(.{ .key = .{ .code = .left, .mods = .{ .shift = extend } } });
            a.draw(g.canvas(), true, .{});
            const cursor = g.text_cursor.?;
            const attrs = g.canvas().get(cursor.x, cursor.y).style.attrs;
            try t.expect(attrs.reverse and attrs.underline == extend);
            try a.insert("!");
            try t.expect(a.model.undo());
            a.draw(g.canvas(), true, .{});
            try t.expectEqual(cursor, g.text_cursor.?);
            try t.expectEqual(attrs, g.canvas().get(cursor.x, cursor.y).style.attrs);
        }
    }
}

test "whole and streamed pastes have identical line endings, history and rejection" {
    for ([_][]const u8{ "", "x", "\r\n", "\r", "\r\r\n\n", "海\re\u{301}", "bad\x00", "\x1b", "\xff", "x" ** 16, "x" ** 17 }) |value| {
        var stream = try init(t.allocator, "b", 16);
        defer stream.deinit();
        var batch = try init(t.allocator, "b", 16);
        defer batch.deinit();
        stream.model.selectAll();
        batch.model.selectAll();
        try t.expectEqual(try sendPaste(&stream, value), try batch.pasteBytes(value, false));
        try t.expectEqualStrings(stream.text(), batch.text());
        try t.expectEqualDeep(stream.state(), batch.state());
        try t.expectEqual(stream.model.undo(), batch.model.undo());
        try t.expectEqualStrings("b", batch.text());
        try t.expectEqualDeep(stream.state(), batch.state());
    }
}

test "a complete paste displaces a stream, even if rejected" {
    var a = try init(t.allocator, "abc", 16);
    defer a.deinit();
    a.model.selectAll();
    _ = try a.handle(.paste_begin);
    _ = try a.handle(.{ .paste_byte = 'x' });
    try t.expectEqual(Result.rejected, try a.pasteBytes("bad", true));
    try t.expectEqual(Result.rejected, try a.handle(.paste_end));
    try t.expectEqualStrings("abc", a.model.selected());
    try t.expect(!a.model.undo());
    const value = a.text();
    try t.expectEqual(Result.edited, try a.pasteBytes(value[1..], false));
    try t.expectEqualStrings("bc", a.text());
}

test "search result selection and cell navigation preserve undo, direction and atomic paste" {
    var area = try init(t.allocator, "a海\r\ne\u{301}\t東京", 64);
    defer area.deinit();
    const span = @import("casefold.zig").Query.init("E").find(area.text()).?;
    try area.selectBytes(span.end, span.start);
    try t.expectEqualStrings("e\u{301}", area.selected());
    const reverse = area.state();
    try t.expectEqual(0, reverse.column);
    _ = try area.handle(.paste_begin);
    _ = try area.handle(.{ .paste_byte = '!' });
    try t.expectError(error.InvalidOffset, area.selectBytes(2, 5));
    try t.expectEqual(reverse, area.state());
    try t.expectEqual(Result.edited, try area.handle(.paste_end));
    try t.expectEqualStrings("a海\r\n!\t東京", area.text());
    try t.expectEqual(Result.edited, try area.handle(ctrl('z')));
    try t.expectEqual(reverse, area.state());
    try t.expectEqualStrings("e\u{301}", area.selected());
    for (0..2) |i| {
        _ = try area.handle(.paste_begin);
        _ = try area.handle(.{ .paste_byte = '!' });
        if (i == 0) {
            try area.selectBytes(5, 5);
            try t.expectEqual(0, area.state().row);
            try t.expectEqual(3, area.state().column);
        } else {
            area.moveTo(.{ .row = 1, .column = 3 }, true);
            try t.expectEqualStrings("\r\ne\u{301}", area.selected());
        }
        try t.expectEqual(Result.rejected, try area.handle(.paste_end));
    }
    try t.expectEqual(Result.edited, try area.handle(ctrl('y')));
    try t.expectEqualStrings("a海\r\n!\t東京", area.text());
}

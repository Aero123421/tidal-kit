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

/// Insert at the cursor, replacing any selection. An empty insert is a no-op.
pub fn insert(self: *TextArea, value: []const u8) !void {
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

/// Pass paste events intact. Bytes accumulate without redrawing. Only the
/// final event can edit the document. A host action can call cancelPaste().
pub fn handle(self: *TextArea, event: input.Event) error{OutOfMemory}!Result {
    switch (self.paste.feed(event)) {
        .pending => return .ignored,
        .rejected => return .rejected,
        .complete => |bytes| {
            if (bytes.len == 0) return .ignored;
            // Some terminals translate LF to a bare CR, even during paste.
            for (self.paste.storage[0..bytes.len], 0..) |*b, i| {
                if (b.* == '\r' and (i + 1 == bytes.len or bytes[i + 1] != '\n')) b.* = '\n';
            }
            self.model.insert(bytes) catch |err| return rejected(err);
            return .edited;
        },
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

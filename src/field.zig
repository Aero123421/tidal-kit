//! Single-line input with bounded UTF-8 editing, selection and atomic paste.
//! Route keys to the focused field and pointer events in terminal coordinates.
//! Read editor.selected() for host-managed copy. No text leaves the process.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const widgets = @import("widgets.zig");
const design = @import("design.zig");
const Paste = @import("interaction.zig").Paste;

const Field = @This();
pub const Result = enum(u32) { ignored, moved, edited, rejected, submitted, cancelled };

editor: widgets.Editor,
paste: Paste,
/// After a rejected edit, Enter cannot submit the previous value.
rejected: bool = false,
rejected_revision: usize = 0,
pointer: @import("line_pointer.zig") = .{},

/// Keep the buffer alive. Each byte of value capacity needs two bytes of
/// storage, one in the editor and one for staging a bracketed paste.
pub fn init(bytes: []u8) Field {
    const n = bytes.len / 2;
    return .{ .editor = widgets.Editor.init(bytes[0..n]), .paste = .{ .storage = bytes[n..] } };
}

/// Borrow the visible single-line UTF-8 until the next edit. Use
/// submission() when accepting input from a button or shortcut.
pub fn value(self: *const Field) []const u8 {
    return self.editor.text();
}

/// Compare on the UI thread before using a delayed result for this field.
/// Edits and assignments advance the token, selection and rejection do not.
/// Also check submission() to guard a pending paste or a rejected edit.
pub fn revision(self: *const Field) usize {
    return self.editor.revision;
}

/// Selected UTF-8 borrowed until the next edit.
pub fn selected(self: *const Field) []const u8 {
    return self.editor.selected();
}

/// Select UTF-8 bytes, expanding outwards to whole graphemes. An empty
/// range places the cursor on the left boundary. Moving the cursor
/// interrupts an unfinished paste and never clears a rejection.
pub fn selectBytes(self: *Field, anchor: usize, cursor: usize) error{InvalidOffset}!void {
    try self.editor.selectBytes(anchor, cursor);
    self.cancelDrag();
    self.cancelPaste();
}

/// Borrow the value Enter would submit right now, including an empty
/// string. A pending paste or unresolved rejection returns null. Checking
/// does not interrupt a paste or clear an error. Apply app rules separately.
pub fn submission(self: *const Field) ?[]const u8 {
    if (self.paste.active or (self.rejected and self.editor.revision == self.rejected_revision)) return null;
    return self.value();
}

/// Place the cursor at the end. A failed replacement preserves text, cursor
/// and selection, and blocks submission until recovery, just like a bad paste.
pub fn set(self: *Field, bytes: []const u8) bool {
    self.cancelDrag();
    self.cancelPaste();
    if (!self.editor.set(bytes)) {
        _ = self.reject();
        return false;
    }
    self.rejected = false;
    return true;
}

/// Insert a complete paste, replacing any selection. The bytes must not
/// overlap editor storage. An empty paste leaves the selection unchanged.
pub fn insert(self: *Field, bytes: []const u8) Result {
    self.cancelDrag();
    self.cancelPaste();
    if (bytes.len == 0) return .ignored;
    if (!self.editor.insert(bytes)) return self.reject();
    self.rejected = false;
    return .edited;
}

/// A host can reject invalid or oversized input before passing any bytes.
/// Ends capture and pending paste, preserving the value and selection.
pub fn reject(self: *Field) Result {
    self.cancelDrag();
    self.paste = .{ .storage = self.paste.storage };
    self.rejected = true;
    self.rejected_revision = self.editor.revision;
    return .rejected;
}

/// Call when the host stops routing an in-flight transaction. An interrupted
/// paste is rejected, even if the field regains focus before the next key.
pub fn cancelPaste(self: *Field) void {
    if (self.paste.active) _ = self.reject();
}

/// End capture without changing the selection.
pub fn cancelDrag(self: *Field) void {
    self.pointer.cancel();
}

/// True between a captured press and its release or cancellation.
pub fn dragging(self: *const Field) bool {
    return self.pointer.drag != null;
}

fn mouse(self: *Field, m: input.Mouse) Result {
    if (m.kind == .press and m.button == .left and self.paste.active) self.paste.displaced = true;
    return if (self.pointer.handle(&self.editor, m)) .moved else .ignored;
}

/// Paste bytes are ignored until the terminating event commits or rejects
/// the entire edit. Escape acknowledges a rejection without clearing text.
/// Unhandled shortcuts (including Tab) belong to the host.
pub fn handle(self: *Field, event: input.Event) Result {
    if (event == .key or event == .paste_begin or (event == .focus and !event.focus)) self.cancelDrag();
    if (event == .paste_begin and self.paste.active) self.cancelPaste();
    switch (self.paste.feed(event)) {
        .pending => return .ignored,
        .rejected => return self.reject(),
        .complete => |bytes| return self.insert(bytes),
        .other => {},
    }
    if (event == .mouse) return self.mouse(event.mouse);
    if (event != .key) return .ignored;
    const key = event.key;
    const plain = !key.mods.ctrl and !key.mods.alt;
    // The router may have consumed the rest of a paste when this field
    // disappeared. A new key must not leave an orphaned prefix active.
    self.cancelPaste();
    if (plain and key.code == .escape) {
        self.rejected = false;
        return .cancelled;
    }
    // Existing view.Field callers can also edit through the public editor.
    if (self.editor.revision != self.rejected_revision) self.rejected = false;
    if (key.code == .enter and key.activates()) {
        if (self.submission() == null) return self.reject();
        return .submitted;
    }
    const before = self.revision();
    const handled = self.editor.handle(key);
    if (self.revision() != before) {
        self.rejected = false;
        return .edited;
    }
    if (plain and key.code == .char) return self.reject();
    return if (handled) .moved else .ignored;
}

/// Paint only row zero. An unfocused draw preserves the selection but ends
/// capture and displaces any pending paste. Geometry changes also end drags.
pub fn draw(self: *Field, c: core.Canvas, placeholder: []const u8, focused: bool, theme: widgets.Theme) void {
    if ((!focused or !c.grid.window_focused) and self.paste.active) self.paste.displaced = true;
    widgets.field(c, &self.editor, placeholder, focused, theme);
    self.pointer.painted(&self.editor, c, focused);
}

/// Use the same field patch as a composed view. Only row zero belongs to
/// the field. The host routes input and must skip disabled controls.
pub fn drawStyled(self: *Field, c: core.Canvas, placeholder: []const u8, sys: *const design.System, flags: design.State) void {
    const line = c.view(.{ .w = c.w, .h = 1 });
    self.draw(line, placeholder, flags.focused and !flags.disabled, sys.theme);
    @import("system.zig").finishEditor(sys, line, flags.disabled);
}

const t = std.testing;
const enter = input.Event{ .key = .{ .code = .enter } };
const escape = input.Event{ .key = .{ .code = .escape } };

fn typeChar(cp: u21) input.Event {
    return .{ .key = .{ .code = .char, .cp = cp } };
}

fn pasteText(f: *Field, bytes: []const u8) !Result {
    try t.expectEqual(Result.ignored, f.handle(.paste_begin));
    for (bytes) |b| try t.expectEqual(Result.ignored, f.handle(.{ .paste_byte = b }));
    return f.handle(.paste_end);
}

test "set is atomic, handles self-aliases and recovers from rejection" {
    var buf: [17]u8 = undefined;
    var f = init(&buf);
    try t.expectEqual(8, f.editor.storage.len);
    try t.expect(f.set("a海e\u{301}x"));
    try t.expectEqual(8, f.editor.cursor);
    _ = f.handle(.{ .key = .{ .code = .left } });
    _ = f.handle(.{ .key = .{ .code = .left, .mods = .{ .shift = true } } });
    for ([_][]const u8{ "123456789", "a\nb", "\x1b", "\xff", "\u{202e}" }) |s| {
        try t.expect(!f.set(s));
        try t.expectEqualStrings("a海e\u{301}x", f.value());
        try t.expectEqualStrings("e\u{301}", f.editor.selected());
        try t.expectEqual(Result.rejected, f.handle(enter));
    }
    try t.expect(f.set(f.editor.selected()));
    try t.expectEqualStrings("e\u{301}", f.value());
    try t.expect(f.set(f.value()));
    try t.expectEqual(3, f.editor.cursor);
    try t.expect(f.editor.anchor == null);
    try t.expectEqual(Result.submitted, f.handle(enter));
    try t.expect(f.set(""));
    try t.expectEqualStrings("", f.value());

    var empty = init(buf[0..0]);
    try t.expect(empty.set(""));
    try t.expectEqual(Result.rejected, empty.handle(typeChar('x')));
    try t.expectEqual(Result.rejected, empty.handle(enter));
    try t.expectEqual(Result.cancelled, empty.handle(escape));
    try t.expectEqual(Result.submitted, empty.handle(enter));
}

test "failed input blocks stale submission until edit, cancel or reset" {
    var buf: [8]u8 = undefined;
    var f = init(&buf);
    try t.expect(f.set("a海"));
    try t.expectEqual(Result.rejected, f.handle(typeChar('!')));
    try t.expectEqual(Result.moved, f.handle(.{ .key = .{ .code = .home } }));
    try t.expectEqual(Result.ignored, f.handle(.{ .key = .{ .code = .tab } }));
    try t.expectEqual(Result.ignored, try pasteText(&f, ""));
    try t.expectEqual(Result.rejected, f.handle(enter));
    try t.expectEqual(Result.moved, f.handle(.{ .key = .{ .code = .end, .mods = .{ .shift = true } } }));
    for ([_][]const u8{ "abcde", "a\nb", "\xc3", "a\x1bb" }) |s| {
        try t.expectEqual(Result.rejected, try pasteText(&f, s));
        try t.expectEqualStrings("a海", f.editor.selected());
        try t.expectEqual(Result.rejected, f.handle(enter));
    }
    try t.expectEqual(Result.edited, try pasteText(&f, "海b"));
    try t.expectEqualStrings("海b", f.value());
    try t.expectEqual(Result.submitted, f.handle(enter));
    try t.expectEqual(Result.rejected, f.handle(typeChar(0x110000)));
    try t.expectEqual(Result.rejected, f.handle(enter));
    try t.expectEqual(Result.edited, f.handle(.{ .key = .{ .code = .backspace } }));
    try t.expectEqual(Result.submitted, f.handle(enter));
    try t.expectEqual(Result.rejected, try pasteText(&f, "\r"));
    try t.expect(f.editor.insert("x"));
    try t.expectEqualStrings("海x", f.submission().?);
    try t.expectEqual(Result.submitted, f.handle(enter));
}

test "focus, click or key interrupts a pending paste without committing a suffix" {
    var grid = try core.Grid.init(t.allocator, 12, 1);
    defer grid.deinit();
    var buf: [32]u8 = undefined;
    var f = init(&buf);
    for (0..5) |interruption| {
        try t.expect(f.set("abc"));
        f.draw(grid.canvas(), "", true, .{});
        _ = f.handle(.paste_begin);
        _ = f.handle(.{ .paste_byte = 'X' });
        switch (interruption) {
            0 => _ = f.handle(.{ .focus = false }),
            1 => f.draw(grid.canvas(), "", false, .{}),
            2 => _ = f.handle(.{ .mouse = .{ .x = 1, .y = 0, .button = .left, .kind = .press } }),
            3 => _ = f.handle(.{ .key = .{ .code = .home } }),
            else => try t.expectEqual(Result.rejected, f.handle(enter)),
        }
        _ = f.handle(.{ .focus = true });
        f.draw(grid.canvas(), "", true, .{});
        _ = f.handle(.{ .paste_byte = 'Y' });
        try t.expectEqual(Result.rejected, f.handle(.paste_end));
        try t.expectEqualStrings("abc", f.value());
        try t.expectEqual(Result.rejected, f.handle(enter));
        try t.expectEqual(Result.cancelled, f.handle(escape));
        try t.expectEqual(Result.submitted, f.handle(enter));
    }
    _ = f.handle(.paste_begin);
    f.cancelPaste();
    try t.expectEqual(Result.rejected, f.handle(enter));
}

test "fresh input after an orphaned paste recovers without a second Enter" {
    var buf: [20]u8 = undefined;
    var f = init(&buf);
    try t.expect(f.set("A"));
    _ = f.handle(.paste_begin);
    _ = f.handle(.{ .paste_byte = 'X' });
    // A router swallowed the rest because focus left and came back.
    try t.expect(f.submission() == null);
    try t.expectEqual(Result.edited, f.handle(typeChar('u')));
    try t.expectEqualStrings("Au", f.submission().?);
    try t.expectEqual(Result.submitted, f.handle(enter));
    // A late delimiter cannot append the discarded bytes.
    try t.expectEqual(Result.rejected, f.handle(.paste_end));
    try t.expectEqualStrings("Au", f.value());
}

test "nested canvas caret, wide glyph clipping and absolute Shift drag" {
    var grid = try core.Grid.init(t.allocator, 16, 3);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 7, .h = 2 });
    const tiny = c.view(.{ .w = 1, .h = 1 });
    var buf: [32]u8 = undefined;
    var f = init(&buf);
    f.draw(c, "Hint", true, .{});
    try t.expectEqual('H', c.get(2, 0).cp);
    try t.expectEqual(core.Grid.TextCursor{ .x = 3, .y = 1 }, grid.text_cursor.?);
    try t.expect(f.set("海e\u{301}z"));
    f.draw(c, "", false, .{});
    try t.expect(grid.text_cursor == null);
    var press = input.Mouse{ .x = 4, .y = 1, .button = .left, .kind = .press };
    try t.expectEqual(Result.moved, f.handle(.{ .mouse = press }));
    try t.expectEqual(0, f.editor.cursor);
    f.draw(c, "", true, .{});
    try t.expect(c.get(0, 0).style.attrs.reverse and c.get(1, 0).style.attrs.reverse);
    try t.expect(grid.text_cursor != null);
    c.put(1, 0, '!', .{});
    try t.expect(grid.text_cursor == null);
    f.draw(c, "", true, .{});
    var drag = input.Mouse{ .x = 6, .y = 2, .button = .left, .kind = .move };
    try t.expectEqual(Result.moved, f.handle(.{ .mouse = drag }));
    try t.expectEqualStrings("海e\u{301}", f.editor.selected());
    drag.button = .none;
    drag.kind = .release;
    drag.x = 99;
    try t.expectEqual(Result.moved, f.handle(.{ .mouse = drag }));
    try t.expectEqualStrings(f.value(), f.editor.selected());
    try t.expectEqual(Result.ignored, f.handle(.{ .mouse = drag }));
    press.mods.shift = true;
    press.x = 5;
    _ = f.handle(.{ .mouse = press });
    try t.expectEqualStrings("海", f.editor.selected());
    f.draw(tiny, "", true, .{});
    try t.expectEqual(Result.ignored, f.handle(.{ .mouse = drag }));
    _ = f.handle(.{ .key = .{ .code = .home } });
    f.draw(tiny, "", true, .{});
    try t.expectEqual(' ', tiny.get(0, 0).cp);
    try t.expect(tiny.get(0, 0).style.attrs.reverse);
    try t.expectEqual(core.Grid.TextCursor{ .x = 3, .y = 1 }, grid.text_cursor.?);
    for (grid.cells[32..]) |cell| try t.expect(cell.eql(.{}));
    f.draw(c.view(.{}), "", true, .{});
    try t.expectEqual(Result.ignored, f.handle(.{ .mouse = press }));
}

test "a buttonless hover ends the drag at the last held glyph" {
    var g = try core.Grid.init(t.allocator, 8, 1);
    defer g.deinit();
    var buf: [32]u8 = undefined;
    var f = init(&buf);
    try t.expect(f.set("a海bc"));
    f.draw(g.canvas(), "", true, .{});
    try t.expectEqual(Result.moved, f.handle(.{ .mouse = .{ .kind = .press, .button = .left, .x = 1, .y = 0 } }));
    try t.expectEqual(Result.moved, f.handle(.{ .mouse = .{ .kind = .move, .button = .left, .x = 3, .y = 0 } }));
    try t.expect(f.dragging());
    try t.expectEqual(Result.ignored, f.handle(.{ .mouse = .{ .kind = .move, .button = .none, .x = 3, .y = 0 } }));
    try t.expect(!f.dragging());
    try t.expectEqual(Result.ignored, f.handle(.{ .mouse = .{ .kind = .move, .button = .left, .x = 4, .y = 0 } }));
    try t.expectEqual(Result.ignored, f.handle(.{ .mouse = .{ .kind = .release, .button = .none, .x = 5, .y = 0 } }));
    try t.expectEqualStrings("海", f.editor.selected());
}

test "host paste and explicit rejection share selection and submission rules" {
    var buf: [10]u8 = undefined;
    var f = init(&buf);
    try t.expect(f.set("a海x"));
    f.editor.moveTo(1, true);
    _ = f.handle(.paste_begin);
    _ = f.handle(.{ .paste_byte = 'y' });
    try t.expectEqual(Result.rejected, f.reject());
    try t.expect(!f.paste.active and !f.dragging());
    try t.expectEqual(Result.ignored, f.insert(""));
    try t.expectEqual(Result.rejected, f.handle(enter));
    try t.expectEqual(Result.rejected, f.insert("12345"));
    try t.expectEqualStrings("海x", f.editor.selected());
    try t.expectEqual(Result.edited, f.insert("1234"));
    try t.expectEqualStrings("a1234", f.value());
    try t.expectEqual(Result.submitted, f.handle(enter));
}

test "submission observes paste and recovery without changing the field" {
    var buf: [8]u8 = undefined;
    var f = init(&buf);
    try t.expectEqualStrings("", f.submission().?);
    try t.expect(f.set("old"));
    _ = f.handle(.paste_begin);
    _ = f.handle(.{ .paste_byte = '!' });
    try t.expect(f.submission() == null);
    try t.expectEqualStrings("old", f.value());
    try t.expectEqual(Result.edited, f.handle(.paste_end));
    try t.expectEqualStrings("old!", f.submission().?);
    try t.expect(!f.set("overflow"));
    try t.expect(f.submission() == null and f.rejected);
    _ = f.handle(escape);
    try t.expectEqualStrings("old!", f.submission().?);
    try t.expectEqual(Result.rejected, f.insert("\n"));
    try t.expect(f.submission() == null);
    try t.expect(f.set("new"));
    try t.expectEqualStrings("new", f.submission().?);
}

test "a shortcut on the previous form cannot submit a rejected or pending edit" {
    const V = @import("view.zig").UI(enum { name, save });
    var form = V{};
    var buf: [8]u8 = undefined;
    var model = .{ .name = init(&buf) };
    try t.expect(model.name.set("old"));
    var grid = try core.Grid.init(t.allocator, 24, 2);
    defer grid.deinit();
    form.draw(&model, grid.canvas(), V.column(.{}, &.{
        V.field(.name, "Name"), V.button(.save, "Save").shortcut('s'),
    }));
    const save = input.Event{ .key = .{ .code = .char, .cp = 's', .mods = .{ .alt = true } } };
    _ = form.handle(&model, .paste_begin);
    _ = form.handle(&model, .{ .paste_byte = '!' });
    try t.expect(form.handle(&model, save).activated == .save);
    try t.expect(model.name.submission() == null);
    try t.expect(form.handle(&model, .paste_end).rejected == .name);
    try t.expect(form.handle(&model, enter).activated == .save);
    try t.expect(model.name.submission() == null);
    try t.expect(form.focus(.name));
    try t.expect(form.handle(&model, typeChar('a')).changed == .name);
    try t.expect(form.handle(&model, typeChar('b')).rejected == .name);
    try t.expect(form.handle(&model, save).activated == .save);
    try t.expect(model.name.submission() == null);
    try t.expect(form.focus(.name));
    _ = form.handle(&model, .{ .key = .{ .code = .backspace } });
    try t.expect(form.handle(&model, save).activated == .save);
    try t.expectEqualStrings("old", model.name.submission().?);
}

test "a stationary release preserves the hit even when a wide glyph scrolls into view" {
    var grid = try core.Grid.init(t.allocator, 4, 1);
    defer grid.deinit();
    var buf: [32]u8 = undefined;
    var f = init(&buf);
    try t.expect(f.set("abc海"));
    _ = f.handle(.{ .key = .{ .code = .home } });
    const press = input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = 3, .y = 0 } };
    const release = input.Event{ .mouse = .{ .kind = .release, .button = .left, .x = 3, .y = 0 } };
    f.draw(grid.canvas(), "", true, .{});
    try t.expectEqual(Result.moved, f.handle(press));
    f.draw(grid.canvas(), "", true, .{});
    try t.expectEqual('海', grid.canvas().get(2, 0).cp);
    try t.expectEqual(Result.moved, f.handle(release));
    try t.expectEqualStrings("", f.editor.selected());
    try t.expectEqual(Result.edited, f.insert("!"));
    try t.expectEqualStrings("abc!海", f.value());
    _ = f.handle(press);
    try t.expect(f.editor.set("refilled"));
    try t.expectEqual(Result.ignored, f.handle(release));
    try t.expectEqualStrings("", f.editor.selected());
}

test "single line word edits work with reported modifiers and keep host shortcuts" {
    var buf: [64]u8 = undefined;
    var f = init(&buf);
    const full = "東京　大阪";
    for ([_]bool{ false, true }) |ctrl| {
        const mods = input.Mods{ .ctrl = ctrl, .alt = !ctrl };
        try t.expect(f.set(full));
        try t.expectEqual(Result.moved, f.handle(.{ .key = .{ .code = .left, .mods = mods } }));
        try t.expectEqual("東京　".len, f.editor.cursor);
        var extend = mods;
        extend.shift = true;
        try t.expectEqual(Result.moved, f.handle(.{ .key = .{ .code = .right, .mods = extend } }));
        try t.expectEqualStrings("大阪", f.editor.selected());
        try t.expectEqual(Result.edited, f.handle(.{ .key = .{ .code = .delete, .mods = mods } }));
        try t.expectEqualStrings("東京　", f.value());
        try t.expect(f.set(full));
        try t.expectEqual(Result.edited, f.handle(.{ .key = .{ .code = .backspace, .mods = mods } }));
        try t.expectEqualStrings("東京　", f.value());
        try t.expect(f.set(full));
        _ = f.handle(.{ .key = .{ .code = .home } });
        try t.expectEqual(Result.edited, f.handle(.{ .key = .{ .code = .delete, .mods = mods } }));
        try t.expectEqualStrings("大阪", f.value());
        try t.expectEqual(Result.ignored, f.handle(.{ .key = .{ .code = .char, .cp = 'w', .mods = mods } }));
        try t.expectEqual(Result.ignored, f.handle(.{ .key = .{ .code = .enter, .mods = mods } }));
    }
}

test "host selection validates before cancelling and cannot accept stale text" {
    var buf: [32]u8 = undefined;
    var f = init(&buf);
    try t.expect(f.set("海e\u{301}"));
    _ = f.handle(.paste_begin);
    _ = f.handle(.{ .paste_byte = '!' });
    try t.expectError(error.InvalidOffset, f.selectBytes(3, 2));
    try t.expect(f.paste.active);
    try f.selectBytes(4, 3);
    try t.expect(!f.paste.active and f.rejected and f.submission() == null);
    try t.expectEqual(Result.rejected, f.handle(.paste_end));
    try t.expectEqualStrings("e\u{301}", f.selected());
    try f.selectBytes(4, 4);
    try t.expectEqual(3, f.editor.cursor);
    try t.expect(f.submission() == null);
    try f.selectBytes(3, 4);
    try t.expectEqual(Result.edited, f.insert("岸"));
    try t.expectEqualStrings("海岸", f.submission().?);
}

test "ZWNJ at the insertion boundary belongs to the preceding Arabic letter" {
    const word = "می\u{200c}خواهم";
    var buf: [2 * word.len]u8 = undefined;
    var f = init(&buf);
    try t.expect(f.set("میخواهم"));
    try f.selectBytes("می".len, "می".len);
    try t.expectEqual(Result.edited, f.handle(typeChar(0x200c)));
    try t.expectEqualStrings(word, f.submission().?);
    try t.expectEqual(Result.moved, f.handle(.{ .key = .{ .code = .left } }));
    try t.expectEqual("م".len, f.editor.cursor);
    try t.expectEqual(Result.moved, f.handle(.{ .key = .{ .code = .right } }));
    try t.expectEqual(Result.edited, f.handle(.{ .key = .{ .code = .backspace } }));
    try t.expectEqualStrings("مخواهم", f.value());
    try t.expectEqual(Result.edited, try pasteText(&f, "ی\u{200c}"));
    try t.expectEqualStrings(word, f.value());
    try f.selectBytes(0, word.len);
    for ([_][]const u8{ "\u{200c}", "a\u{200c}", "ی\u{200c}\u{200c}", "ی\u{202e}", word ++ "+" }) |bad| {
        try t.expectEqual(Result.rejected, try pasteText(&f, bad));
        try t.expectEqualStrings(word, f.selected());
        try t.expect(f.submission() == null);
    }
    try t.expectEqual(Result.edited, try pasteText(&f, word));
    try t.expectEqualStrings(word, f.submission().?);
}

test "validate only the latest single-line edit, never a pending or rejected paste" {
    var bytes: [32]u8 = undefined;
    var name = Field.init(&bytes);
    try t.expect(name.set("ada"));
    const check_ada = name.revision();
    try name.selectBytes(0, 3);
    try t.expectEqual(check_ada, name.revision());
    _ = name.handle(.paste_begin);
    for ("bob") |b| _ = name.handle(.{ .paste_byte = b });
    try t.expectEqual(check_ada, name.revision());
    try t.expect(name.submission() == null);
    try t.expect(name.handle(.paste_end) == .edited);
    const check_bob = name.revision();
    try t.expect(check_bob != check_ada);
    try t.expectEqualStrings("bob", name.submission().?);
    try t.expect(name.set("ada"));
    try t.expect(name.revision() != check_bob and name.revision() != check_ada);
    const latest = name.revision();
    try t.expect(name.insert("\n") == .rejected);
    try t.expectEqual(latest, name.revision());
    try t.expect(name.submission() == null);
}

test "one keystroke removes the entire grapheme under a clicked cell" {
    var buf: [128]u8 = undefined;
    var f = init(&buf);
    const cluster = "क्षि";
    try t.expect(f.set("A" ++ cluster ++ "Z"));
    for (0..@import("unicode.zig").width(cluster)) |i| {
        f.editor.placeCaret(0, .{ .x = 4, .w = 8, .h = 1 }, .{
            .button = .left,
            .kind = .press,
            .x = 5 + i,
            .y = 0,
        }, false);
        try t.expectEqual(1, f.editor.cursor);
    }
    try t.expectEqual(Result.edited, f.handle(.{ .key = .{ .code = .delete } }));
    try t.expectEqualStrings("AZ", f.value());
    const marks = "a" ++ "\u{301}" ** 5;
    try t.expect(f.set("Z" ++ marks));
    try t.expectEqual(Result.edited, f.handle(.{ .key = .{ .code = .backspace } }));
    try t.expectEqualStrings("Z", f.value());
}

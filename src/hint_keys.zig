//! Optional exact key bindings for a single visible command scope.
//! Keep the application in charge of focus, editing and command dispatch.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const hints = @import("hints.zig");
const unicode = @import("unicode.zig");
const widgets = @import("widgets.zig");
const Text = []const u8;

pub const KeyBuffer = ["Ctrl+Alt+Shift+Backspace".len]u8;

/// A custom key legend must contain a visible glyph and fit on one line.
/// Labels and localized words can include spaces and joined emoji.
pub fn validCaption(text: Text) bool {
    if (text.len == 0 or text.len > 1 << 20) return false;
    const view = std.unicode.Utf8View.init(text) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 0x20 or (cp >= 0x7f and cp < 0xa0) or cp == 0x2028 or cp == 0x2029) return false;
    }
    return widgets.actionCaption(text, std.math.maxInt(usize)) != null;
}

/// The returned caption borrows buf. Raw characters retain their case.
/// A terminal reporting uppercase Y need not report the Shift modifier.
pub fn keyCaption(buf: *KeyBuffer, key: input.Key) error{InvalidKey}!Text {
    var stream = std.io.fixedBufferStream(buf);
    const out = stream.writer();
    if (key.mods.ctrl) out.writeAll("Ctrl+") catch unreachable;
    if (key.mods.alt) out.writeAll("Alt+") catch unreachable;
    if (key.mods.shift) out.writeAll("Shift+") catch unreachable;
    if (key.code != .char and key.cp != 0) return error.InvalidKey;
    var bytes: [4]u8 = undefined;
    const name: Text = switch (key.code) {
        .char => blk: {
            if (key.cp == ' ') break :blk "Space";
            if (unicode.scalar(key.cp) != key.cp or !widgets.captionGlyph(key.cp)) return error.InvalidKey;
            const n = std.unicode.utf8Encode(key.cp, &bytes) catch return error.InvalidKey;
            break :blk bytes[0..n];
        },
        .enter => "Enter",
        .escape => "Esc",
        .tab => "Tab",
        .backspace => "Backspace",
        .up => "↑",
        .down => "↓",
        .left => "←",
        .right => "→",
        .home => "Home",
        .end => "End",
        .page_up => "PgUp",
        .page_down => "PgDn",
        .insert => "Ins",
        .delete => "Del",
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => blk: {
            out.writeByte('F') catch unreachable;
            break :blk @tagName(key.code)[1..];
        },
    };
    out.writeAll(name) catch unreachable;
    return stream.getWritten();
}

/// Draw the active scope each frame. Forward all events to bar.handle,
/// including focus and paste. Offer keys to the focused editor first, then
/// call matchUnhandled only for events it declined. Dispatch either ID in
/// the host. When a modal opens or the subject changes, call invalidate
/// immediately, before another input can see the old frame.
pub fn Bindings(comptime Id: type) type {
    const Bar = hints.Controller(Id);
    return struct {
        const Self = @This();
        const Target = struct { key: input.Key, id: ?Id };

        /// Leave both id and key out for an informational group such as
        /// .{ .caption = "↑↓", .label = "Move" }. A caption never binds a key.
        pub const Entry = struct {
            id: ?Id = null,
            key: ?input.Key = null,
            caption: ?Text = null,
            label: Text = "",
            compact: ?Text = null,
            priority: u8 = 0,
            disabled: bool = false,
            pointer: bool = true,

            /// Also useful for hints.guide. Keep buf alive with the action.
            pub fn action(self: Entry, buf: *KeyBuffer) error{ InvalidKey, InvalidBinding }!Bar.Action {
                if ((self.id == null) != (self.key == null)) return error.InvalidBinding;
                const name = if (self.key) |key| try keyCaption(buf, key) else "";
                const caption = self.caption orelse name;
                if (!validCaption(caption)) return error.InvalidBinding;
                return .{
                    .id = if (self.pointer) self.id else null,
                    .key = caption,
                    .label = self.label,
                    .compact = self.compact,
                    .priority = self.priority,
                    .disabled = self.disabled,
                };
            }
        };

        bar: Bar = .{},
        scope: ?usize = null,
        targets: [hints.max_items]?Target = undefined,
        len: usize = 0,

        pub fn invalidate(self: *Self) void {
            self.bar.invalidate();
            self.scope = null;
            self.len = 0;
        }

        /// Scope is an application identity, e.g. a selected request ID.
        /// Labels and scratch space can be released as soon as draw returns.
        /// Hidden low-priority hints still have keys. Disabled entries do not.
        pub fn draw(self: *Self, scope: usize, c: core.Canvas, entries: []const Entry, options: hints.BarOptions) !hints.BarLayout {
            errdefer self.invalidate();
            if (entries.len > hints.max_items) return error.TooManyHints;
            if (self.scope != scope) self.invalidate();
            var captions: [hints.max_items]KeyBuffer = undefined;
            var actions: [hints.max_items]Bar.Action = undefined;
            for (entries, 0..) |entry, i| {
                actions[i] = try entry.action(&captions[i]);
                const target: ?Target = if (entry.key) |key| blk: {
                    for (self.targets[0..i]) |other| {
                        if (other != null and std.meta.eql(other.?.key, key)) return error.DuplicateKey;
                    }
                    break :blk .{ .key = key, .id = if (entry.disabled or options.isDisabled(i)) null else entry.id };
                } else null;
                // A localized caption can stay identical across a rebind.
                // Also advance the pointer epoch before capture, in case a
                // terminal press is still arriving in several reads.
                if (i < self.len and entry.pointer and target != null and self.targets[i] != null and
                    (self.bar.captured == null or self.bar.captured == i) and
                    !std.meta.eql(self.targets[i].?.key, target.?.key))
                    self.bar.invalidate();
                self.targets[i] = target;
            }
            const layout = try self.bar.draw(c, actions[0..entries.len], options);
            self.len = entries.len;
            self.scope = scope;
            return layout;
        }

        /// Pure lookup. Does not consume events, fold case or infer modifiers.
        pub fn matchUnhandled(self: *const Self, ev: input.Event) ?Id {
            if (ev != .key or !self.bar.focused) return null;
            for (self.targets[0..self.len]) |maybe| {
                const target = maybe orelse continue;
                if (std.meta.eql(target.key, ev.key)) return target.id;
            }
            return null;
        }
    };
}

const t = std.testing;
const TestKeys = Bindings(enum { save, stage, next });

test "key captions use reported case, Unicode and modifiers" {
    var buf: KeyBuffer = undefined;
    try t.expectEqualStrings("Ctrl+Alt+Shift+Backspace", try keyCaption(&buf, .{
        .code = .backspace,
        .mods = .{ .ctrl = true, .alt = true, .shift = true },
    }));
    try t.expectEqualStrings("Ctrl+s", try keyCaption(&buf, .{ .code = .char, .cp = 's', .mods = .{ .ctrl = true } }));
    try t.expectEqualStrings("Space", try keyCaption(&buf, .{ .code = .char, .cp = ' ' }));
    try t.expectEqualStrings("海", try keyCaption(&buf, .{ .code = .char, .cp = '海' }));
    try t.expectEqualStrings("F12", try keyCaption(&buf, .{ .code = .f12 }));
    for ([_]u21{ 0, 27, 0x200b, 0xd800, 0x110000 }) |cp|
        try t.expectError(error.InvalidKey, keyCaption(&buf, .{ .code = .char, .cp = cp }));
    try t.expectError(error.InvalidKey, keyCaption(&buf, .{ .code = .tab, .cp = 'a' }));
}

test "a scoped bar keeps keyboard-only actions and compact help independent of geometry" {
    var grid = try core.Grid.init(t.allocator, 42, 1);
    defer grid.deinit();
    var keys: TestKeys = .{};
    const entries = [_]TestKeys.Entry{
        .{ .id = .save, .key = .{ .code = .enter }, .caption = "改行", .label = "保存する", .compact = "保存", .priority = 1 },
        .{ .caption = "↑↓", .label = "Move" },
        .{ .id = .stage, .key = .{ .code = .char, .cp = 'Y' }, .label = "Stage", .pointer = false },
        .{ .id = .next, .key = .{ .code = .char, .cp = '海' }, .label = "Next" },
    };
    const c = grid.canvas();
    _ = try keys.draw(1, c, &entries, .{});
    try t.expect(keys.bar.bounds(.save) != null and keys.bar.bounds(.stage) == null);
    const small = try keys.draw(1, c.view(.{ .w = 9, .h = 1 }), &entries, .{});
    try t.expect(small.shown == 1 and small.slots[0].compact);
    try t.expectEqual(@as(u21, '改'), c.get(0, 0).cp);
    const enter = input.Event{ .key = .{ .code = .enter } };
    try t.expect(!keys.bar.handle(enter).consumed);
    try t.expect(keys.matchUnhandled(enter) == .save);
    try t.expect(keys.matchUnhandled(.{ .key = .{ .code = .char, .cp = '海' } }) == .next);
    const stage = input.Event{ .key = .{ .code = .char, .cp = 'Y' } };
    try t.expect(keys.matchUnhandled(stage) == .stage);
    try t.expect(keys.matchUnhandled(.{ .key = .{ .code = .char, .cp = 'y' } }) == null);
    for ([_]input.Mods{ .{ .alt = true }, .{ .ctrl = true }, .{ .shift = true } }) |mods| {
        var modified = stage;
        modified.key.mods = mods;
        try t.expect(keys.matchUnhandled(modified) == null);
    }
    for ([_]input.Event{ .paste_begin, .{ .paste_byte = 'Y' }, .paste_end, .{ .focus = false } }) |ev| {
        try t.expect(!keys.bar.handle(ev).consumed);
        try t.expect(keys.matchUnhandled(ev) == null);
    }
    try t.expect(keys.matchUnhandled(stage) == null);
    _ = keys.bar.handle(.{ .focus = true });
    try t.expect(keys.matchUnhandled(stage) == .stage);
    keys.invalidate();
    try t.expect(keys.matchUnhandled(stage) == null);
}

test "held click cannot follow a new subject or a rebind under identical lettering" {
    var grid = try core.Grid.init(t.allocator, 24, 1);
    defer grid.deinit();
    var keys: TestKeys = .{};
    const c = grid.canvas();
    const down = input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = 0, .y = 0 } };
    const up = input.Event{ .mouse = .{ .kind = .release, .button = .left, .x = 0, .y = 0 } };
    for (0..5) |change| {
        var entries = [_]TestKeys.Entry{.{ .id = .save, .key = .{ .code = .f2 }, .caption = "保存" }};
        _ = try keys.draw(10, c, &entries, .{});
        try t.expect(keys.bar.handle(down).consumed);
        if (change == 1) entries[0].key = .{ .code = .f3 };
        if (change == 2) entries[0].pointer = false;
        if (change == 3) entries[0].disabled = true;
        _ = try keys.draw(if (change == 0) 11 else 10, c, &entries, .{});
        try t.expect((keys.bar.handle(up).activated == .save) == (change == 4));
    }
}

test "invalid scopes fail closed and both disabled sources apply to keys" {
    var grid = try core.Grid.init(t.allocator, 24, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var keys: TestKeys = .{};
    const one = TestKeys.Entry{ .id = .save, .key = .{ .code = .enter } };
    const two = TestKeys.Entry{ .id = .save, .key = .{ .code = .f2 }, .disabled = true };
    _ = try keys.draw(0, c, &.{ one, two }, .{ .disabled = 1 });
    try t.expect(keys.bar.bounds(.save) == null);
    try t.expect(keys.matchUnhandled(.{ .key = one.key.? }) == null);
    try t.expect(keys.matchUnhandled(.{ .key = two.key.? }) == null);
    _ = try keys.draw(0, c, &.{one}, .{});
    try t.expectError(error.DuplicateKey, keys.draw(0, c, &.{ one, one }, .{}));
    try t.expect(keys.matchUnhandled(.{ .key = one.key.? }) == null);
    try t.expect(keys.bar.bounds(.save) == null);
    try t.expectError(error.InvalidBinding, keys.draw(0, c, &.{.{ .id = .save, .caption = "?" }}, .{}));
    try t.expectError(error.InvalidBinding, keys.draw(0, c, &.{.{ .caption = " " }}, .{}));
}

test "a rebind changes the split pointer boundary even before capture" {
    var grid = try core.Grid.init(t.allocator, 16, 1);
    defer grid.deinit();
    var keys: TestKeys = .{};
    const c = grid.canvas();
    var entries = [_]TestKeys.Entry{.{ .id = .save, .key = .{ .code = .f2 }, .caption = "保存" }};
    _ = try keys.draw(1, c, &entries, .{});
    const initial = grid.input_targets.pointer;
    grid.input_targets = .{};
    _ = try keys.draw(1, c, &entries, .{ .primary = 0 });
    try t.expectEqual(initial, grid.input_targets.pointer);
    grid.input_targets = .{};
    entries[0].key = .{ .code = .f4 };
    _ = try keys.draw(1, c, &entries, .{});
    try t.expect(initial != grid.input_targets.pointer);
}

//! Filter a borrowed command registry. Only the host can execute an action.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const widgets = @import("widgets.zig");
const hints = @import("hints.zig");
const uni = @import("unicode.zig");
const Picker = @import("picker.zig").Picker;
const Query = @import("casefold.zig").Query;
const Text = []const u8;

pub const CommandPalette = struct {
    commands: []const Command,
    picker: Picker,
    scores: []usize,

    pub const Command = struct {
        /// Host-defined stable identifier, independent of order and title.
        id: usize,
        title: Text,
        aliases: []const Text = &.{},
        /// Display hint only. The host owns global shortcuts.
        shortcut: Text = "",
        /// A disabled command remains discoverable. Enter returns its reason.
        disabled: ?Text = null,

        fn displayTitle(self: *const Command) Text {
            var title = self.title;
            while (uni.next(title)) |glyph| {
                if (widgets.captionGlyph(glyph.cp)) break;
                title = title[glyph.len..];
            }
            return title;
        }
    };

    pub const Result = union(enum) {
        ignored,
        changed,
        cancelled,
        rejected,
        disabled: Text,
        chosen: usize,
    };

    /// Keep this storage at a stable address for the lifetime of the palette.
    pub fn Storage(comptime items: usize, comptime query_bytes: usize) type {
        return struct {
            indices: [items]usize = undefined,
            scores: [items]usize = undefined,
            scratch: [2 * query_bytes]u8 = undefined,

            pub fn init(self: *@This(), commands: []const Command) !CommandPalette {
                return CommandPalette.init(commands, &self.indices, &self.scores, &self.scratch);
            }
        };
    }

    /// Borrow immutable commands and strings, two disjoint work slices of
    /// commands.len elements each, and two bytes per byte of query capacity.
    pub fn init(commands: []const Command, indices: []usize, scores: []usize, scratch: []u8) !CommandPalette {
        if (indices.len < commands.len or scores.len < commands.len) return error.InsufficientStorage;
        var self = CommandPalette{
            .commands = commands,
            .picker = try Picker.initCustom(indices[0..commands.len], scratch),
            .scores = scores[0..commands.len],
        };
        self.rank();
        return self;
    }

    /// Start a new session, discarding the old query and any pending paste.
    pub fn reset(self: *CommandPalette) void {
        self.picker.reset();
        self.rank();
    }

    pub fn query(self: *const CommandPalette) Text {
        return self.picker.query();
    }

    pub fn count(self: *const CommandPalette) usize {
        return self.picker.count;
    }

    /// Preview only. Dispatch exclusively on a .chosen result.
    pub fn selected(self: *const CommandPalette) ?*const Command {
        return &self.commands[self.picker.selected() orelse return null];
    }

    fn cost(command: Command, token: Query) ?usize {
        if (token.indexOf(command.title)) |at| {
            if (at == 0) return 0;
            const prev = command.title[at - 1];
            if (std.ascii.isAscii(prev) and !std.ascii.isAlphanumeric(prev)) return 1;
            return 2;
        }
        for (command.aliases) |alias| if (token.indexOf(alias) != null) return 3;
        return null;
    }

    fn before(scores: []const usize, a: usize, b: usize) bool {
        return if (scores[a] == scores[b]) a < b else scores[a] < scores[b];
    }

    fn rank(self: *CommandPalette) void {
        const p = &self.picker;
        p.count = self.commands.len;
        for (p.matches, 0..) |*index, i| index.* = i;
        @memset(self.scores, 0);
        var tokens = std.mem.tokenizeScalar(u8, p.query(), ' ');
        while (tokens.next()) |bytes| {
            const token = Query.init(bytes);
            var kept: usize = 0;
            for (p.matches[0..p.count]) |i| {
                const penalty = cost(self.commands[i], token) orelse continue;
                self.scores[i] +|= penalty;
                p.matches[kept] = i;
                kept += 1;
            }
            p.count = kept;
            if (kept == 0) break;
        }
        if (p.count > 1 and std.mem.trim(u8, p.query(), " ").len != 0)
            std.mem.sortUnstable(usize, p.matches[0..p.count], self.scores, before);
    }

    /// While open, route all events here. Left press previews a row.
    /// Only Enter may choose a command. Paste never becomes a shortcut.
    pub fn handle(self: *CommandPalette, ev: input.Event) Result {
        const prior_revision = self.picker.editor.revision;
        switch (self.picker.handle(ev)) {
            .ignored => return .ignored,
            .cancelled => return .cancelled,
            .rejected => return .rejected,
            .changed => {
                // Replacing a selection can keep the byte length unchanged.
                if (prior_revision != self.picker.editor.revision or (ev == .key and ev.key.isCtrl('u'))) self.rank();
                return .changed;
            },
            .chosen => |i| {
                const cmd = self.commands[i];
                if (cmd.disabled) |reason| return .{ .disabled = reason };
                // A queued press or key can change rows before the next draw.
                if (cmd.displayTitle().len == 0) return .ignored;
                return .{ .chosen = cmd.id };
            },
        }
    }

    /// Paint into an absolute or nested view. The last row shows a disabled
    /// reason or keyboard help when there is room for at least three lines.
    pub fn draw(self: *CommandPalette, c: core.Canvas, theme: widgets.Theme) void {
        const p = &self.picker;
        const muted = core.Style{ .fg = theme.muted, .bg = theme.bg };
        const accent = core.Style{ .fg = theme.accent, .bg = theme.bg, .attrs = .{ .bold = true } };
        c.clear(theme.normal());
        if (p.rejected) {
            const warning: Text = if (c.w >= 31) "! Input rejected   Edit or move" else if (c.w >= 14) "! Edit or move" else "! Retry";
            widgets.label(c, warning, .left, accent);
        } else widgets.field(c, &p.editor, "Search commands", true, theme);

        const footer: usize = @intFromBool(c.h >= 3);
        const list = c.view(.{ .y = 1, .w = c.w, .h = (c.h -| 1) - footer });
        const scroll = p.count > list.h and c.w >= 4;
        const width = list.w - @as(usize, @intFromBool(scroll));
        p.beginRowsWithQuery(.{ .x = list.ox, .y = list.oy, .w = width, .h = list.h }, c, true);
        if (width == 0 or list.h == 0) return;
        const selected_command = self.selected() orelse {
            widgets.label(list, "No matches", .left, muted);
            return;
        };
        if (footer != 0) {
            const hint = c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 });
            if (selected_command.disabled) |reason| {
                widgets.label(hint, reason, .left, accent);
            } else {
                _ = hints.draw(hint, &.{
                    .{ .key = "↑↓", .label = "Move", .compact = "" },
                    .{ .key = "Enter", .label = "Choose", .compact = "", .priority = 1 },
                    .{ .key = "Esc", .label = "Close", .compact = "", .priority = 2 },
                }, .{ .gap = 3, .key = muted, .label = muted }) catch unreachable;
            }
        }
        const first = p.selection.first;
        for (p.matches[first..@min(first + list.h, p.count)], 0..) |index, y| {
            const row = list.view(.{ .w = width, .y = y, .h = 1 });
            const cmd = self.commands[index];
            const active = first + y == p.selection.index;
            const style = if (active) theme.selectionStyle(true) else if (cmd.disabled != null) muted else theme.normal();
            if (active) row.clear(style);
            // Give tiny titles both cells of a wide glyph before spending
            // space on a marker. The reverse selection survives mono output.
            const pad: usize = if (width >= 6) 2 else 0;
            if (pad != 0) {
                if (active) row.put(0, 0, '>', style);
                if (cmd.disabled != null) row.put(@intFromBool(active), 0, '!', style);
            }
            const shortcut = if (width >= 24) @min(width / 3, core.width(cmd.shortcut)) else 0;
            const gap: usize = @intFromBool(shortcut != 0);
            const label = row.view(.{ .x = pad, .w = width - pad - shortcut - gap, .h = 1 });
            p.paintLabel(label, .{ .index = index, .label = cmd.displayTitle(), .selected = active, .style = style });
            if (shortcut != 0) widgets.label(row.view(.{ .x = width - shortcut, .w = shortcut, .h = 1 }), cmd.shortcut, .right, if (active) style else muted);
        }
        if (scroll) p.drawScrollbar(list, theme);
    }
};

fn paste(p: *CommandPalette, text: Text) CommandPalette.Result {
    _ = p.handle(.paste_begin);
    for (text) |b| _ = p.handle(.{ .paste_byte = b });
    return p.handle(.paste_end);
}

const enter = input.Event{ .key = .{ .code = .enter } };

test "rank each token across titles and aliases, preserving registry order for ties" {
    const t = std.testing;
    var storage: CommandPalette.Storage(5, 48) = undefined;
    var p = try storage.init(&.{
        .{ .id = 3, .title = "Preferences", .aliases = &.{ "build", "compiler" } },
        .{ .id = 7, .title = "Rebuild" },
        .{ .id = 9, .title = "Run build" },
        .{ .id = 1, .title = "Build", .aliases = &.{"Équipe"} },
        .{ .id = 2, .title = "Build", .aliases = &.{"Σχέδιο"} },
    });
    try t.expectEqual(3, p.handle(enter).chosen);
    try t.expect(paste(&p, "BUILD") == .changed);
    for ([_]usize{ 1, 2, 9, 7, 3 }) |id| {
        try t.expectEqual(id, p.handle(enter).chosen);
        _ = p.handle(.{ .key = .{ .code = .down } });
    }
    try t.expect(paste(&p, "   σχΈ") == .changed);
    try t.expectEqual(1, p.count());
    try t.expectEqual(2, p.handle(enter).chosen);
    p.reset();
    _ = paste(&p, "éq bu");
    try t.expectEqual(1, p.handle(enter).chosen);
    _ = paste(&p, " missing");
    try t.expect(p.selected() == null and p.handle(enter) == .ignored);
    _ = p.handle(.{ .key = .{ .code = .char, .cp = 'u', .mods = .{ .ctrl = true } } });
    try t.expectEqual(5, p.count());
}

test "reject invalid edits and incomplete paste without dispatching a stale ID" {
    const t = std.testing;
    var storage: CommandPalette.Storage(1, 6) = undefined;
    var p = try storage.init(&.{.{ .id = 42, .title = "Reload" }});
    _ = paste(&p, "re");
    for ([_]Text{ "\r", "\x10", "\xff", "12345", "1234567" }) |invalid| {
        try t.expect(paste(&p, invalid) == .rejected);
        try t.expectEqualStrings("re", p.query());
        try t.expect(p.handle(enter) == .rejected);
    }
    _ = p.handle(.paste_begin);
    try t.expect(p.handle(enter) == .rejected);
    _ = p.handle(.{ .paste_byte = 'l' });
    try t.expect(p.handle(.paste_end) == .changed);
    try t.expectEqual(42, p.handle(enter).chosen);
    p.reset();
    try t.expect(p.query().len == 0);
}

test "disabled rows, bounded mouse input, resize and empty registries" {
    const t = std.testing;
    var storage: CommandPalette.Storage(4, 32) = undefined;
    var p = try storage.init(&.{
        .{ .id = 0, .title = "Export", .shortcut = "Ctrl+E" },
        .{ .id = 1, .title = "Export", .disabled = "No data" },
        .{ .id = 2, .title = "Help" },
        .{ .id = 3, .title = "日本語" },
    });
    var grid = try core.Grid.init(t.allocator, 42, 8);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 30, .h = 4 });
    p.draw(c, .{});
    const click = input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = 5, .y = 3 } };
    try t.expect(p.handle(click) == .changed);
    try t.expectEqualStrings("No data", p.handle(enter).disabled);
    p.draw(c, .{});
    try t.expect(c.get(0, 3).cp == 'N');
    try t.expect(p.handle(.{ .mouse = .{ .kind = .press, .button = .wheel_down, .x = 2, .y = 2 } }) == .ignored);
    try t.expect(p.handle(.{ .mouse = .{ .kind = .press, .button = .wheel_down, .x = 3, .y = 2 } }) == .changed);
    try t.expectEqual(3, p.handle(enter).chosen);
    _ = paste(&p, "ex");
    try t.expect(p.handle(click) == .ignored);
    try t.expect(p.handle(enter) == .ignored);
    p.draw(c, .{});
    try t.expectEqual(0, p.handle(enter).chosen);
    for (0..32) |w| for (0..6) |h| p.draw(c.view(.{ .w = w, .h = h }), .{});
    p = try storage.init(&.{});
    p.draw(c, .{});
    try t.expect(p.selected() == null and p.handle(enter) == .ignored);
    var small: CommandPalette.Storage(0, 4) = undefined;
    try t.expectError(error.InsufficientStorage, small.init(&.{.{ .id = 1, .title = "A" }}));
}

test "command search reranks equal-length typed and pasted replacements" {
    var storage: CommandPalette.Storage(2, 4) = undefined;
    var p = try storage.init(&.{ .{ .id = 10, .title = "X" }, .{ .id = 11, .title = "Y" } });
    const select = input.Event{ .key = .{ .code = .home, .mods = .{ .shift = true } } };
    _ = paste(&p, "x");
    try std.testing.expect(p.handle(enter).chosen == 10);
    _ = p.handle(select);
    _ = p.handle(.{ .key = .{ .code = .char, .cp = 'y' } });
    try std.testing.expect(p.handle(enter).chosen == 11);
    _ = p.handle(select);
    _ = paste(&p, "x");
    try std.testing.expect(p.handle(enter).chosen == 10);
}

test "a stale command press cannot activate a different ID after same-count reranking" {
    const t = std.testing;
    var storage: CommandPalette.Storage(3, 16) = undefined;
    var p = try storage.init(&.{
        .{ .id = 11, .title = "Open Café" },
        .{ .id = 22, .title = "Café" },
        .{ .id = 33, .title = "Reload", .aliases = &.{"café"} },
    });
    var grid = try core.Grid.init(t.allocator, 20, 4);
    defer grid.deinit();
    const c = grid.canvas();
    const click = input.Event{ .mouse = .{ .x = 1, .y = 1, .kind = .press, .button = .left } };
    p.draw(c, .{});
    try t.expect(paste(&p, "café") == .changed);
    try t.expectEqual(22, p.selected().?.id);
    try t.expect(p.handle(click) == .ignored);
    try t.expect(p.handle(enter) == .ignored);
    try t.expect(p.handle(.{ .key = .{ .code = .down } }) == .changed);
    try t.expectEqual(11, p.handle(enter).chosen);
    try t.expect(p.handle(click) == .ignored);
    try t.expect(p.handle(enter) == .ignored);
    try t.expect(paste(&p, " ") == .changed);
    try t.expectEqual(22, p.handle(enter).chosen);
}

test "replacing a palette selection of the same byte length refreshes the ranking" {
    const t = std.testing;
    var storage: CommandPalette.Storage(2, 12) = undefined;
    var p = try storage.init(&.{ .{ .id = 0, .title = "Save" }, .{ .id = 1, .title = "Send" } });
    var grid = try core.Grid.init(t.allocator, 24, 4);
    defer grid.deinit();
    try t.expect(paste(&p, "Save") == .changed);
    p.draw(grid.canvas(), .{});
    try t.expect(p.handle(.{ .mouse = .{ .kind = .press, .button = .left, .x = 1, .y = 0 } }) == .changed);
    p.draw(grid.canvas(), .{});
    try t.expect(p.handle(.{ .mouse = .{ .kind = .release, .button = .left, .x = 4, .y = 0 } }) == .changed);
    try t.expectEqualStrings("ave", p.picker.editor.selected());
    try t.expectEqual(0, p.selected().?.id);
    try t.expect(paste(&p, "end") == .changed);
    try t.expectEqualStrings("Send", p.query());
    try t.expectEqual(1, p.handle(enter).chosen);
}

test "narrow commands draw a whole glyph or wait for a visible title" {
    const t = std.testing;
    var storage: CommandPalette.Storage(4, 16) = .{};
    var p = try storage.init(&.{
        .{ .id = 7, .title = "削除" },
        .{ .id = 8, .title = "Open" },
        .{ .id = 9, .title = "👩‍💻 Edit" },
        .{ .id = 10, .title = " 　\u{a0}" },
    });
    var g = try core.Grid.init(t.allocator, 12, 6);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 2, .y = 1, .w = 8, .h = 4 });
    try t.expectEqual(7, p.handle(enter).chosen);
    for ([_]usize{ 2, 4 }) |h| {
        for (0..9) |w| {
            const view = c.view(.{ .w = w, .h = h });
            p.draw(view, .{});
            if (w < 2) {
                try t.expect(p.handle(enter) == .ignored);
                if (w == 1) try t.expectEqual('↔', view.get(0, 1).cp);
            } else {
                const x: usize = if (w >= 7) 2 else 0;
                try t.expectEqual('削', view.get(x, 1).cp);
                try t.expect(view.get(x, 1).style.attrs.reverse);
                try t.expectEqual(0, view.get(x + 1, 1).cp);
                if (w == 5) try t.expectEqual('除', view.get(2, 1).cp);
                try t.expectEqual(7, p.handle(enter).chosen);
            }
        }
    }
    const tiny = c.view(.{ .w = 1, .h = 2 });
    p.draw(tiny, .{});
    const down = input.Event{ .key = .{ .code = .down } };
    _ = p.handle(down);
    try t.expect(p.handle(enter) == .ignored);
    p.draw(tiny, .{});
    try t.expectEqual('O', tiny.get(0, 1).cp);
    try t.expectEqual(8, p.handle(enter).chosen);
    _ = p.handle(down);
    try t.expect(p.handle(enter) == .ignored);
    p.draw(c.view(.{ .w = 2, .h = 2 }), .{});
    try t.expectEqual(9, p.handle(enter).chosen);
    _ = p.handle(down);
    try t.expect(p.handle(enter) == .ignored);
    p.draw(c, .{});
    try t.expect(p.handle(enter) == .ignored);
    try t.expect(p.handle(.{ .key = .{ .code = .escape } }) == .cancelled);
}

test "a queued command click cannot choose a title made of invisible characters" {
    const t = std.testing;
    var storage: CommandPalette.Storage(2, 8) = .{};
    var p = try storage.init(&.{
        .{ .id = 1, .title = "Open" },
        .{ .id = 2, .title = "\u{200b}\u{2800}" },
    });
    var g = try core.Grid.init(t.allocator, 12, 4);
    defer g.deinit();
    p.draw(g.canvas(), .{});
    _ = p.handle(.{ .mouse = .{ .x = 2, .y = 2, .kind = .press, .button = .left } });
    try t.expect(p.selected().?.id == 2 and p.handle(enter) == .ignored);
}

test "command scrollbar pages, wheels and drags without choosing or hitting the footer" {
    const t = std.testing;
    var storage: CommandPalette.Storage(12, 16) = .{};
    const commands = [_]CommandPalette.Command{.{ .id = 7, .title = "Open" }} ** 12;
    var p = try storage.init(&commands);
    var g = try core.Grid.init(t.allocator, 24, 10);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 2, .y = 1, .w = 16, .h = 6 });
    p.draw(c, .{});
    const wheel = input.Event{ .mouse = .{ .x = 17, .y = 3, .kind = .press, .button = .wheel_down } };
    try t.expect(p.handle(wheel) == .changed);
    try t.expectEqual(3, p.picker.selected().?);
    var click = input.Event{ .mouse = .{ .x = 17, .y = 6, .kind = .press, .button = .left } };
    try t.expect(p.handle(click) == .ignored);
    click.mouse.y = 5;
    try t.expect(p.handle(click) == .changed);
    try t.expectEqual(7, p.picker.selected().?);
    p.draw(c, .{});
    click.mouse.y = 2;
    try t.expect(p.handle(click) == .changed);
    try t.expectEqual(3, p.picker.selected().?);
    p.draw(c, .{});
    click.mouse.y = 3;
    try t.expectEqual('┃', c.get(15, 2).cp);
    try t.expect(p.handle(click) == .changed);
    p.draw(c, .{});
    const drag = input.Event{ .mouse = .{ .x = 0, .y = 9, .kind = .move, .button = .left } };
    try t.expect(p.handle(drag) == .changed);
    try t.expectEqual(8, p.picker.selected().?);
    try t.expect(p.handle(.{ .mouse = .{ .x = 0, .y = 0, .kind = .release, .button = .none } }) == .changed);
    try t.expectEqual(0, p.picker.selected().?);
    try t.expect(p.handle(drag) == .ignored);
    try t.expect(paste(&p, "op") == .changed);
    try t.expect(p.handle(wheel) == .ignored and p.handle(click) == .ignored);
    try t.expectEqual(0, p.picker.selected().?);
    try t.expectEqual(7, p.handle(enter).chosen);
}

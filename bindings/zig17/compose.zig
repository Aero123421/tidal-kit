const std = @import("std");
const t = @import("tidal");
const c = t.c;
const native_guard = @hasDecl(c, "tidal_textarea_submission_state");

const Compose = struct {
    draft: t.TextArea,
    // Only needed for SDKs predating the native submission guard. This
    // example routes every editor event here and always draws focused.
    legacy_rejected: bool = false,
    legacy_pending: bool = false,
    saved: bool = false,

    fn submissionState(self: Compose) t.TextArea.SubmissionState {
        if (native_guard) return self.draft.submissionState() orelse .rejected;
        if (self.legacy_pending) return .pending_paste;
        return if (self.legacy_rejected) .rejected else .ready;
    }

    pub fn update(self: *Compose, input: t.App.Input) !t.App.Action {
        const e = switch (input) {
            .tick => return .keep,
            .event => |event| event,
        };
        if (e.kind == c.TIDAL_KEY) {
            if (e.code == c.TIDAL_KEY_ESCAPE) return .quit;
            if (e.code == c.TIDAL_KEY_F2 and e.mods == 0) {
                if (self.submissionState() != .rejected) return .keep;
                if (native_guard) {
                    _ = try self.draft.acknowledgeRejection();
                } else self.legacy_rejected = false;
                return .redraw;
            }
            if (e.code == c.TIDAL_KEY_CHAR and e.cp == 's' and e.mods == c.TIDAL_CTRL) {
                if (self.submissionState() != .ready) return .redraw;
                self.saved = true;
                return .quit;
            }
        }
        const result = try self.draft.update(e);
        if (!native_guard) {
            if (self.legacy_pending and e.kind != c.TIDAL_PASTE_BYTE and e.kind != c.TIDAL_PASTE_END)
                self.legacy_rejected = true;
            if (e.kind != c.TIDAL_PASTE_BYTE) self.legacy_pending = e.kind == c.TIDAL_PASTE_BEGIN;
            if (result == .rejected) self.legacy_rejected = true;
            if (result == .edited) self.legacy_rejected = false;
        }
        return if (result == .ignored) .keep else .redraw;
    }

    pub fn draw(self: Compose, canvas: t.Canvas) !void {
        canvas.clear(0);
        const header: u32 = @intFromBool(canvas.h >= 3);
        const rejected = self.submissionState() == .rejected;
        const footer: u32 = @intFromBool(canvas.h >= 2 or (canvas.h == 1 and rejected));
        if (header != 0) {
            var buf: [96]u8 = undefined;
            const s = try self.draft.state();
            const title = try std.fmt.bufPrint(&buf, "Compose   Ln {d} of {d}   Col {d}", .{ s.row + 1, s.line_count, s.column + 1 });
            _ = try canvas.text(0, 0, title, .{ .fg = 0x80ffff, .attrs = c.TIDAL_BOLD });
        }
        try self.draft.draw(canvas, .{ .x = 0, .y = header, .w = canvas.w, .h = canvas.h - header - footer }, true, null);
        if (footer != 0) {
            const hint = if (rejected) "Rejected   F2 Keep   Edit to retry   Esc cancel" else "Ctrl+S save   Esc cancel   Ctrl+Z undo   Ctrl+Y redo";
            _ = try canvas.text(0, canvas.h - 1, hint, .{ .fg = if (rejected) 0xff9999 else 0xbbccdd });
        }
    }
};

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.skip();
    const snapshot = if (args.next()) |arg| blk: {
        if (!std.mem.eql(u8, arg, "--snapshot") or args.next() != null) return error.Usage;
        break :blk true;
    } else false;
    var model = Compose{ .draft = try t.TextArea.init(if (snapshot) "Release notes\n日本語のガイド" else "", 64 * 1024) };
    defer model.draft.deinit();
    const stdout = std.Io.File.stdout();
    if (snapshot) {
        var screen = try t.TestScreen(Compose).init(&model, 60, 8);
        defer screen.deinit();
        _ = try screen.step();
        var buf: [4096]u8 = undefined;
        return stdout.writeStreamingAll(init.io, try screen.snapshot(&buf));
    }
    try t.App.run(.{ .standalone = true, .controlling_tty = true, .mouse = true }, &model);
    if (model.saved) {
        const buf = try init.gpa.alloc(u8, try model.draft.textLen());
        defer init.gpa.free(buf);
        const value = if (native_guard)
            try model.draft.submission(buf) orelse return error.SubmissionBlocked
        else
            try model.draft.text(buf);
        try stdout.writeStreamingAll(init.io, value);
    }
}

const testing = std.testing;

test "UTF-8 paste is one transaction followed by normal editing and explicit save" {
    var model = Compose{ .draft = try t.TextArea.init("A", 64) };
    defer model.draft.deinit();
    var screen = try t.TestScreen(Compose).init(&model, 60, 6);
    defer screen.deinit();
    try testing.expect(try screen.step());
    try screen.feed("\x1b[200~\r\xe6");
    try screen.feed("\xb5\xb7\x1b[20");
    try testing.expect(!try screen.step());
    try testing.expectEqual(1, try model.draft.textLen());
    try screen.feed("1~");
    try testing.expect(try screen.step());
    var buf: [1024]u8 = undefined;
    try testing.expectEqualStrings("A\n海", try model.draft.text(&buf));
    const grid = try screen.snapshot(&buf);
    try testing.expect(std.mem.find(u8, grid, "Compose   Ln 2 of 2   Col 3") != null);
    try testing.expect(std.mem.find(u8, grid, "\n海") != null);
    try screen.feed("\x1a");
    try testing.expectEqualStrings("A", try model.draft.text(&buf));
    try screen.feed("\x19\r次");
    try screen.resize(1, 1);
    try testing.expect(try screen.step());
    try screen.feed("\x13ignored");
    try testing.expect(screen.finished and model.saved);
    try testing.expectEqualStrings("A\n海\n次", try model.draft.text(&buf));
}

test "control bytes and overflowing paste cannot save or erase a selection" {
    var model = Compose{ .draft = try t.TextArea.init("海", 4) };
    defer model.draft.deinit();
    var screen = try t.TestScreen(Compose).init(&model, 52, 5);
    defer screen.deinit();
    try screen.feed("\x01");
    var buf: [512]u8 = undefined;
    for ([_][]const u8{ "a\x13", "\x1b", "\xff", "12345" }) |bad| {
        try screen.feed("\x1b[200~");
        try screen.feed(bad);
        try screen.feed("\x1b[201~\x13");
        try testing.expect(!screen.finished and !model.saved and model.submissionState() == .rejected);
        try testing.expect(try screen.step());
        try testing.expect(std.mem.find(u8, try screen.snapshot(&buf), "Rejected") != null);
        try testing.expectEqualStrings("海", try model.draft.text(&buf));
        const s = try model.draft.state();
        try testing.expect(s.selection.start == 0 and s.selection.end == 3);
    }
    try screen.feed("波\x1b");
    try screen.timeout();
    try testing.expectEqualStrings("波", try model.draft.text(&buf));
    try testing.expect(screen.finished and !model.saved and model.submissionState() == .ready);
}

test "programmatic edits, history, capacity, errors and exact-size reads" {
    try testing.expectError(error.InvalidCapacity, t.TextArea.init("", 0));
    try testing.expectError(error.InvalidCapacity, t.TextArea.init("", t.TextArea.limit + 1));
    try testing.expectError(error.TextTooLong, t.TextArea.init("海", 2));
    try testing.expectError(error.TextAreaCreateFailed, t.TextArea.init("\xff", 8));
    const draft = try t.TextArea.init("A\r\n海", 8);
    defer draft.deinit();
    const state = try draft.state();
    try testing.expect(state.row == 1 and state.column == 2 and state.line_count == 2);
    try testing.expectEqual(t.TextArea.Result.moved, try draft.update(.{ .kind = c.TIDAL_KEY, .code = c.TIDAL_KEY_LEFT, .mods = c.TIDAL_SHIFT }));
    const sel = (try draft.state()).selection;
    try testing.expect(sel.start == 3 and sel.end == 6);
    try draft.insert("B");
    var buf: [8]u8 = @splat('~');
    try testing.expectError(error.BufferTooSmall, draft.text(buf[0..3]));
    try testing.expectEqualStrings("~~~~~~~~", &buf);
    try testing.expectEqualStrings("A\r\nB", try draft.text(buf[0..4]));
    try testing.expect(try draft.undo());
    try testing.expectEqualStrings("A\r\n海", try draft.text(&buf));
    try testing.expect(try draft.redo());
    try testing.expectError(error.TextAreaEventFailed, draft.update(.{ .kind = c.TIDAL_PASTE_BYTE, .cp = 256 }));
    try testing.expectError(error.TextAreaSetFailed, draft.set("\xff"));
    try testing.expectError(error.TextAreaInsertFailed, draft.insert("12345"));
    try testing.expectError(error.TextTooLong, draft.set("123456789"));
    try testing.expectError(error.TextTooLong, draft.insert("123456789"));
    try testing.expectEqualStrings("A\r\nB", try draft.text(&buf));
    try draft.set("");
    try testing.expect(!try draft.undo() and !try draft.redo());
    try testing.expectEqualStrings("", try draft.text(&.{}));
}

test "focused editor anchors the terminal cursor and blur cancels pending paste" {
    const draft = try t.TextArea.init("A\n海", 16);
    defer draft.deinit();
    const canvas = try t.Canvas.init(20, 5);
    defer canvas.deinit();
    const area = c.tidal_rect{ .x = 2, .y = 1, .w = 12, .h = 3 };
    try draft.draw(canvas, area, true, null);
    try testing.expect(std.mem.endsWith(u8, try canvas.render(), "\x1b[3;5H"));
    try testing.expectEqual(0, (try canvas.render()).len);
    _ = try draft.update(.{ .kind = c.TIDAL_PASTE_BEGIN });
    _ = try draft.update(.{ .kind = c.TIDAL_PASTE_BYTE, .cp = 'x' });
    try draft.draw(canvas, area, false, null);
    try testing.expectEqual(t.TextArea.Result.rejected, try draft.update(.{ .kind = c.TIDAL_PASTE_END }));
    try testing.expectEqual(5, try draft.textLen());
}

test "whole pastes preserve CRLF and undo in one step even after a rejected paste" {
    const area = try t.TextArea.init("a", 16);
    defer area.deinit();
    try testing.expect(try area.pasteBytes("discard", true) == .rejected);
    try testing.expect(try area.pasteBytes("\r\n海\r", false) == .edited);
    try testing.expect(try area.pasteBytes("", false) == .ignored);
    try testing.expect(try area.pasteBytes("\xff", false) == .rejected);
    try testing.expect(try area.pasteBytes("0123456789abcdef!", false) == .rejected);
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("a\r\n海\n", try area.text(&buf));
    try testing.expect(try area.undo());
    try testing.expectEqualStrings("a", try area.text(&buf));
}

test "select search bytes and navigate by display cells without splitting CRLF or wide text" {
    const area = try t.TextArea.init("a海\r\ne\u{301}", 16);
    defer area.deinit();
    var buf: [16]u8 = undefined;
    try area.selectBytes(7, 6);
    try testing.expectError(error.InvalidOffset, area.selectBytes(2, 4));
    try testing.expectError(error.InvalidOffset, area.selectBytes(0, std.math.maxInt(usize)));
    try testing.expectError(error.BufferTooSmall, area.selected(buf[0..2]));
    try testing.expectEqualStrings("e\u{301}", try area.selected(&buf));
    try testing.expectEqual(0, (try area.state()).column);
    try area.insert("x");
    try testing.expect(try area.undo());
    try testing.expectEqualStrings("e\u{301}", try area.selected(&buf));
    try area.moveTo(0, 2, false);
    try testing.expectEqual(1, (try area.state()).column);
    try area.moveTo(std.math.maxInt(usize), std.math.maxInt(usize), true);
    try testing.expectEqualStrings("海\r\ne\u{301}", try area.selected(&buf));
}

test "movement and interrupted paste block save until plain F2 or an edit" {
    var model = Compose{ .draft = try t.TextArea.init("A", 1) };
    defer model.draft.deinit();
    var screen = try t.TestScreen(Compose).init(&model, 32, 4);
    defer screen.deinit();
    try screen.feed("B\x1b[D\x13");
    try testing.expect(!screen.finished and model.submissionState() == .rejected);
    try screen.dispatch(.{ .event = .{ .kind = c.TIDAL_KEY, .code = c.TIDAL_KEY_F2, .mods = c.TIDAL_SHIFT } });
    try testing.expect(model.submissionState() == .rejected);
    try testing.expect(try screen.step());
    var buf: [256]u8 = undefined;
    try testing.expect(std.mem.find(u8, try screen.snapshot(&buf), "F2 Keep") != null);
    try screen.resize(24, 1);
    try testing.expect(try screen.step());
    try testing.expect(std.mem.find(u8, try screen.snapshot(&buf), "F2 Keep") != null);
    const keep = t.App.Input{ .event = .{ .kind = c.TIDAL_KEY, .code = c.TIDAL_KEY_F2 } };
    try screen.dispatch(keep);
    try testing.expect(!screen.finished and !model.saved and model.submissionState() == .ready);
    try screen.dispatch(.{ .event = .{ .kind = c.TIDAL_PASTE_BEGIN } });
    try screen.dispatch(keep);
    try screen.feed("\x13");
    try testing.expect(!screen.finished and model.submissionState() == .pending_paste);
    try screen.dispatch(.{ .event = .{ .kind = c.TIDAL_FOCUS, .cp = 0 } });
    try screen.feed("\x13");
    try testing.expect(!screen.finished and model.submissionState() == .rejected);
    try screen.dispatch(keep);
    try screen.feed("\x13");
    try testing.expect(screen.finished and model.saved);
    try testing.expectEqualStrings("A", try model.draft.text(&buf));
}

test "guarded read distinguishes missing SDK, blocked input and an empty document" {
    const draft = try t.TextArea.init("ok", 4);
    defer draft.deinit();
    var buf: [4]u8 = @splat('~');
    if (!native_guard) {
        try testing.expect(draft.submissionState() == null);
        try testing.expectError(error.SubmissionUnavailable, draft.submission(&buf));
        try testing.expectError(error.SubmissionUnavailable, draft.acknowledgeRejection());
        return;
    }
    try testing.expectError(error.BufferTooSmall, draft.submission(buf[0..1]));
    _ = try draft.update(.{ .kind = c.TIDAL_PASTE_BEGIN });
    try testing.expect(draft.submissionState() == .pending_paste);
    try testing.expect(!try draft.acknowledgeRejection());
    try testing.expect(try draft.submission(&buf) == null);
    _ = try draft.update(.{ .kind = c.TIDAL_PASTE_BYTE, .cp = 255 });
    _ = try draft.update(.{ .kind = c.TIDAL_PASTE_END });
    try draft.moveTo(0, 0, false);
    try testing.expect(draft.submissionState() == .rejected);
    try testing.expect(try draft.submission(&buf) == null);
    try testing.expectEqualStrings("~~~~", &buf);
    try testing.expectEqualStrings("ok", try draft.text(&buf));
    try testing.expect(try draft.acknowledgeRejection());
    try testing.expect(!try draft.acknowledgeRejection());
    try testing.expectEqualStrings("ok", (try draft.submission(buf[0..2])).?);
    _ = try draft.pasteBytes("bad", true);
    try testing.expect(try draft.submission(&buf) == null);
    try draft.insert("!");
    try testing.expectEqualStrings("!ok", (try draft.submission(&buf)).?);
    try draft.set("");
    try testing.expectEqualStrings("", (try draft.submission(&.{})).?);
}

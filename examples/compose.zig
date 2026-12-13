//! Write a multiline value to stdout only after leaving the interactive UI.
const std = @import("std");
const ui = @import("tidal");

const Compose = struct {
    draft: ui.TextArea,
    submitted: bool = false,
    rejected: bool = false,
    failed: bool = false,

    pub fn event(self: *Compose, ev: ui.input.Event) ui.app.Action {
        if (ev == .key) {
            if (ev.key.code == .escape) return .quit;
            // Keep a full draft without editing it. Acknowledging the
            // warning and submitting are separate, deliberate actions.
            const key = ev.key;
            if (self.rejected and key.code == .f2 and !key.mods.ctrl and !key.mods.alt and !key.mods.shift and !self.draft.paste.active) {
                self.rejected = false;
                return .redraw;
            }
            if (key.isCtrl('s')) {
                if (self.rejected or self.draft.paste.active) return .redraw;
                self.submitted = true;
                return .quit;
            }
        }
        const result = self.draft.handle(ev) catch {
            self.failed = true;
            return .quit;
        };
        switch (result) {
            .ignored => return .ignore,
            .rejected => self.rejected = true,
            .edited => self.rejected = false,
            .moved => {},
        }
        return .redraw;
    }

    pub fn draw(self: *Compose, canvas: ui.Canvas, _: ui.app.Frame) void {
        const theme: ui.widgets.Theme = .{};
        canvas.clear(theme.normal());
        const rows = ui.layout.split(canvas, .vertical, 0, &.{ .{ .flex = 1 }, .{ .fixed = 1 } });
        if (canvas.h == 1 and !self.rejected) return self.draft.draw(canvas, true, theme);
        const inner = if (rows[0].h >= 3 and rows[0].w >= 5) ui.widgets.panel(rows[0], "Compose", theme) else rows[0];
        self.draft.draw(inner, true, theme);
        ui.widgets.label(rows[1], footerHint(rows[1].w, self.rejected), .center, theme.normal());
    }
};

fn footerHint(width: usize, rejected: bool) []const u8 {
    // These labels are ASCII, so each byte takes one cell.
    const hints: []const []const u8 = if (rejected) &.{
        "Input rejected   UTF-8, 64 KiB max   Edit or F2 Keep",
        "Input rejected  64 KiB max  F2 Keep",
        "Input rejected  F2 Keep",
        "Input rejected  F2",
        "Rejected F2",
        "Err F2",
    } else &.{
        "Ctrl+S Submit   Enter New line   Esc Cancel",
        "Ctrl+S Submit  Enter Newline  Esc",
        "Ctrl+S Submit  Esc Cancel",
        "Ctrl+S Esc",
        "^S Esc",
    };
    for (hints) |hint| if (hint.len <= width) return hint;
    return if (rejected) "Err" else "Esc";
}

pub fn main() !void {
    const a = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(a);
    defer args.deinit();
    _ = args.skip();
    const out = std.io.getStdOut();
    const snapshot = if (args.next()) |arg| blk: {
        if (std.mem.eql(u8, arg, "--help")) return out.writeAll("usage: compose [--snapshot]\n");
        if (!std.mem.eql(u8, arg, "--snapshot") or args.next() != null) return error.InvalidOption;
        break :blk true;
    } else false;

    const initial = if (snapshot) "Release notes\n日本語のガイド" else "";
    var app = Compose{ .draft = try ui.TextArea.init(a, initial, 64 * 1024) };
    defer app.draft.deinit();
    if (snapshot) {
        var screen = try ui.testing.init(a, &app, 60, 12, .{});
        defer screen.deinit();
        _ = screen.step(0);
        if (@import("builtin").os.tag == .windows and out.isTty()) {
            const text = try screen.text(a);
            defer a.free(text);
            return ui.terminal.writeUtf8(out, text);
        }
        var buf = std.io.bufferedWriter(out.writer());
        try ui.snapshot.write(&screen.renderer.grid, buf.writer());
        return buf.flush();
    }
    try ui.run(a, &app, .{ .terminal = .{
        .standalone = true,
        .controlling_tty = !out.isTty() or !std.io.getStdIn().isTty(),
        .mouse = true,
        .focus = true,
    } });
    if (app.failed) return error.OutOfMemory;
    if (app.submitted) try ui.terminal.writeUtf8(out, app.draft.text());
}

test "a paste cannot submit, Enter edits and Ctrl+S submits" {
    const t = std.testing;
    var app = Compose{ .draft = try ui.TextArea.init(t.allocator, "", 64) };
    defer app.draft.deinit();
    var screen = try ui.testing.init(t.allocator, &app, 42, 9, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("Compose");
    _ = app.event(.paste_begin);
    for ("bad\x13") |b| _ = app.event(.{ .paste_byte = b });
    _ = app.event(.paste_end);
    try t.expect(app.rejected and !app.submitted);
    try app.draft.insert("一");
    _ = app.event(.{ .key = .{ .code = .enter } });
    try app.draft.insert("二");
    try t.expectEqualStrings("一\n二", app.draft.text());
    try t.expectEqual(ui.app.Action.quit, app.event(.{ .key = .{ .code = .char, .cp = 's', .mods = .{ .ctrl = true } } }));
    try t.expect(app.submitted);
}

test "only an edit or an explicit F2 acknowledgment unblocks submission" {
    const t = std.testing;
    var app = Compose{ .draft = try ui.TextArea.init(t.allocator, "draft", 5) };
    defer app.draft.deinit();
    var screen = try ui.testing.init(t.allocator, &app, 24, 3, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("draft");
    screen.feed("!\x13\x1b[D\x1b[C\x13");
    try t.expect(app.rejected and !app.submitted);
    _ = screen.step(0);
    try screen.expectContains("F2 Keep");
    try screen.resize(24, 1);
    _ = screen.step(0);
    try screen.expectContains("F2 Keep");
    _ = screen.press(.f2);
    _ = screen.step(0);
    try screen.expectContains("draft");
    try t.expect(!app.rejected and !app.submitted);
    _ = screen.dispatch(.paste_begin);
    screen.feed("\x13");
    try t.expect(!app.submitted);
}

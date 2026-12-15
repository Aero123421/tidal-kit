//! Write a multiline value to stdout only after leaving the interactive UI.
const std = @import("std");
const ui = @import("tidal");

const Compose = struct {
    draft: ui.TextArea,
    submitted: bool = false,
    failed: bool = false,

    pub fn event(self: *Compose, ev: ui.input.Event) ui.app.Action {
        if (ev == .key) {
            if (ev.key.code == .escape) return .quit;
            // Keep a full draft without editing it. Acknowledging the
            // warning and submitting are separate, deliberate actions.
            const key = ev.key;
            if (key.code == .f2 and !key.mods.ctrl and !key.mods.alt and !key.mods.shift)
                return if (self.draft.acknowledgeRejection()) .redraw else .ignore;
            if (key.isCtrl('s')) {
                if (self.draft.submission() == null) return .redraw;
                self.submitted = true;
                return .quit;
            }
        }
        const result = self.draft.handle(ev) catch {
            self.failed = true;
            return .quit;
        };
        return if (result == .ignored) .ignore else .redraw;
    }

    pub fn draw(self: *Compose, canvas: ui.Canvas, frame: ui.app.Frame) void {
        const system: ui.design.System = .{};
        const theme = system.theme;
        canvas.clear(theme.normal());
        const state = self.draft.submissionState();
        if (canvas.h == 1 and state != .rejected) return self.draft.draw(canvas, frame.focused, theme);
        const rows = ui.layout.split(canvas, .vertical, 0, &.{ .{ .flex = 1 }, .{ .fixed = 1 } });
        const inner = if (rows[0].h >= 3 and rows[0].w >= 5) ui.widgets.panel(rows[0], "Compose", theme) else rows[0];
        self.draft.draw(inner, frame.focused, theme);
        drawFooter(rows[1], self.draft.submissionState(), &system);
    }
};

fn drawFooter(row: ui.Canvas, state: ui.TextArea.SubmissionState, system: *const ui.design.System) void {
    const w = row.w;
    var hints = ui.hints.Options.themed(system.theme);
    switch (state) {
        .ready => {
            hints.alignment = .center;
            hints.gap = if (w >= 43) 3 else 2;
            _ = ui.hints.draw(row, &.{
                .{ .key = if (w >= 6 and w < 10) "^S" else "Ctrl+S", .label = if (w >= 17) "Submit" else "", .priority = 2 },
                .{ .key = "Enter", .label = if (w >= 39) "New line" else "Newline" },
                .{ .key = "Esc", .label = "Cancel", .compact = "", .priority = 1 },
            }, hints) catch unreachable;
        },
        .pending_paste => ui.widgets.label(row, if (w >= 8) "Pasting…" else "…", .left, hints.label),
        .rejected => {
            // Keep the draft visible and offer only actions that work now.
            _ = row.text(0, 0, "!", system.style(.warning, .{}));
            const reason = if (w >= 38) "Input rejected  Edit or " else if (w >= 32) "Rejected  Edit or " else if (w >= 19) "Rejected  " else "";
            const x = 2 + row.text(2, 0, reason, system.theme.normal());
            const keys = [_]ui.hints.Item{
                .{ .key = "F2", .label = if (w >= 51) "Keep draft" else if (w >= 9) "Keep" else "" },
                .{ .key = "Esc", .label = if (w >= 51) "Cancel" else "" },
            };
            hints.gap = w; // Align Esc with the right edge.
            const actions = row.view(.{ .x = x, .w = w -| x, .h = 1 });
            _ = ui.hints.draw(actions, keys[0..if (w >= 24) @as(usize, 2) else 1], hints) catch unreachable;
        },
    }
}

const usage =
    \\usage: {s} [--snapshot [COLS ROWS]] [--wrap=word|glyph|prose]
    \\Enter inserts a line. Ctrl+S prints the exact draft. Esc cancels.
    \\After rejected input, edit or press F2 to keep the draft (64 KiB max).
    \\Long lines scroll horizontally by default. Wrapping adds no newlines.
    \\  --wrap=word   Prefer breaks after spaces and tabs.
    \\  --wrap=glyph  Break at grapheme boundaries.
    \\  --wrap=prose  Prefer word and East Asian punctuation breaks.
    \\  --snapshot    Print a sample without opening a terminal (default 60 x 12).
    \\
;

const sample = "Release notes\n日本語のガイド";
const wrapped_sample = sample ++ "\n\n" ++
    "The editor now wraps long sentences as you resize the terminal. Saving keeps the original line breaks.\n\n" ++
    "入力中の文章は画面の幅に合わせて折り返されます。保存した文章には改行が追加されません。";

pub fn main() !void {
    const a = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(a);
    defer args.deinit();
    const command = ui.terminal.commandName(args.next(), "compose");
    const out = std.io.getStdOut();
    var snapshot = false;
    var size: ?ui.terminal.Size = null;
    var wrap: ?ui.TextArea.Wrap = null;
    while (args.next()) |arg| {
        if (!snapshot and std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = true;
        } else if (wrap == null and std.mem.eql(u8, arg, "--wrap=word")) {
            wrap = .word;
        } else if (wrap == null and std.mem.eql(u8, arg, "--wrap=glyph")) {
            wrap = .glyph;
        } else if (wrap == null and std.mem.eql(u8, arg, "--wrap=prose")) {
            wrap = .prose;
        } else if (!snapshot and wrap == null and (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) and args.next() == null) {
            return ui.terminal.printUtf8(out, usage, .{command});
        } else {
            if (snapshot and size == null) {
                size = ui.snapshot.parseSize(arg, args.next());
                if (size != null) continue;
            }
            try ui.terminal.printUtf8(std.io.getStdErr(), usage, .{command});
            std.process.exit(1);
        }
    }

    const initial = if (!snapshot) "" else if (wrap == null) sample else wrapped_sample;
    var app = Compose{ .draft = try ui.TextArea.init(a, initial, 64 * 1024) };
    defer app.draft.deinit();
    try app.draft.setWrap(wrap);
    if (snapshot) {
        const frame = size orelse ui.terminal.Size{ .w = 60, .h = 12 };
        var screen = try ui.testing.init(a, &app, frame.w, frame.h, .{});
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
    try ui.run(a, &app, .{
        .focused_input = true,
        .terminal = .{
            .standalone = true,
            .controlling_tty = !out.isTty() or !std.io.getStdIn().isTty(),
            .mouse = true,
            .focus = true,
        },
    });
    if (app.failed) return error.OutOfMemory;
    if (app.submitted) try ui.terminal.writeUtf8(out, app.draft.text());
}

test "a paste cannot submit, Enter edits and Ctrl+S submits" {
    const t = std.testing;
    var app = Compose{ .draft = try ui.TextArea.init(t.allocator, "", 64) };
    defer app.draft.deinit();
    var screen = try ui.testing.init(t.allocator, &app, 42, 9, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("Compose");
    screen.feed("\x1b[O");
    screen.paste("not the draft");
    screen.feed("x\x13\x1b[I");
    try t.expect(!screen.finished() and !app.submitted);
    try t.expectEqualStrings("", app.draft.text());
    _ = app.event(.paste_begin);
    for ("bad\x13") |b| _ = app.event(.{ .paste_byte = b });
    _ = app.event(.paste_end);
    try t.expect(app.draft.submission() == null and !app.submitted);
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
    try t.expect(app.draft.submission() == null and !app.submitted);
    _ = screen.step(0);
    try screen.expectContains("F2 Keep");
    try screen.resize(24, 1);
    _ = screen.step(0);
    try screen.expectContains("F2 Keep");
    _ = screen.press(.f2);
    _ = screen.step(0);
    try screen.expectContains("draft");
    try t.expect(app.draft.submission() != null and !app.submitted);
    _ = screen.dispatch(.paste_begin);
    screen.feed("\x13");
    try t.expect(!app.submitted);
}

test "a paste interrupted by blur cannot submit the old draft on return" {
    const t = std.testing;
    var app = Compose{ .draft = try ui.TextArea.init(t.allocator, "ready", 32) };
    defer app.draft.deinit();
    var screen = try ui.testing.init(t.allocator, &app, 42, 9, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.dispatch(.paste_begin);
    _ = screen.dispatch(.{ .paste_byte = 'X' });
    _ = screen.dispatch(.{ .focus = false });
    try screen.resize(26, 3);
    _ = screen.step(0);
    _ = screen.dispatch(.{ .focus = true });
    _ = screen.dispatch(.paste_end);
    screen.feed("\x13");
    try t.expect(!screen.finished() and app.draft.submissionState() == .rejected);
    try t.expectEqualStrings("ready", app.draft.text());
    _ = screen.press(.f2);
    screen.feed("\x13");
    try t.expect(screen.finished() and app.submitted);
}

test "a rejection keeps whole recovery keys as the row grows" {
    const t = std.testing;
    const system: ui.design.System = .{};
    var grid = try ui.Grid.init(t.allocator, 128, 1);
    defer grid.deinit();
    for (1..129) |w| {
        const row = grid.canvas().view(.{ .w = w, .h = 1 });
        row.clear(system.theme.normal());
        drawFooter(row, .rejected, &system);
        var buf: [128]u8 = undefined;
        for (buf[0..w], 0..) |*ch, x| ch.* = @intCast(row.get(x, 0).cp);
        const text = buf[0..w];
        try t.expect(text[0] == '!' and row.get(0, 0).style.attrs.bold);
        try t.expect(!std.mem.containsAtLeast(u8, text, 1, "Submit"));
        for ([_][]const u8{ "F2", "Keep", "Esc", "Cancel" }, [_]usize{ 4, 9, 24, 51 }) |key, min| {
            const index = std.mem.indexOf(u8, text, key);
            try t.expectEqual(w >= min, index != null);
            if (index) |x| try t.expectEqual(key[0] == 'F' or key[0] == 'E', row.get(x, 0).style.attrs.bold);
        }
    }
}

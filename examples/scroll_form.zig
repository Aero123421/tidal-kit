//! A small preferences editor. Save writes JSON after the terminal closes.
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { mentions, assignments, reviews, failures, releases, digest, save, cancel });

const Settings = struct {
    mentions: bool = true,
    assignments: bool = true,
    reviews: bool = false,
    failures: bool = true,
    releases: bool = false,
    digest: bool = false,
};

const Preferences = struct {
    settings: Settings = .{},
    screen: V = .{},
    window: ui.view.Scroll = .{},
    saved: bool = false,

    pub fn event(self: *Preferences, ev: ui.input.Event) ui.app.Action {
        const r = self.screen.handle(&self.settings, ev);
        if (r.cancelled or r.activated == .cancel) return .quit;
        if (r.activated == .save or (ev == .key and ev.key.isCtrl('s'))) {
            self.saved = true;
            return .quit;
        }
        return r.action;
    }

    // The footer paints after the fields, so the range includes this draw's
    // focus and resize changes. Each direct child here is one setting.
    fn range(window: *ui.view.Scroll, c: ui.Canvas, theme: ui.widgets.Theme, _: bool) void {
        _ = c.print(0, 0, "{d}-{d}/{d}", .{
            window.first + 1, window.end, std.meta.fields(Settings).len,
        }, .{ .fg = theme.muted, .bg = theme.bg });
    }

    pub fn draw(self: *Preferences, c: ui.Canvas, _: ui.app.Frame) void {
        const fields = V.scrollColumn(&self.window, .{}, &.{
            V.checkbox(.mentions, "Direct mentions"),
            V.checkbox(.assignments, "New assignments"),
            V.checkbox(.reviews, "Review requests"),
            V.checkbox(.failures, "Failed builds"),
            V.checkbox(.releases, "New releases"),
            V.checkbox(.digest, "Weekly digest").shortcut('d'),
        });
        // Keep the actions outside the scrolling area. With only one row,
        // give it to the fields. Ctrl+S and Escape still work.
        const actions = V.row(.{ .gap = 1 }, &.{
            V.custom(null, &self.window, range).fixed(if (c.w >= 20) 5 else 0),
            V.button(.save, if (c.w >= 32) "Save  Ctrl+S" else "Save"),
            V.button(.cancel, if (c.w >= 32) "Cancel  Esc" else "Cancel"),
        });
        const title = if (c.w >= 40) "Notifications   Tab move   Space toggle" else "Notifications";
        self.screen.draw(&self.settings, c, V.column(.{}, &.{
            V.text(title).accent().fixed(@intFromBool(c.h >= 4)),
            fields,
            actions.fixed(@intFromBool(c.h >= 2)),
        }));
    }
};

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    var model = Preferences{};
    const out = std.io.getStdOut();
    if (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--help")) return out.writeAll("usage: scroll-form [--snapshot]\n");
        if (!std.mem.eql(u8, arg, "--snapshot") or args.next() != null) return error.InvalidOption;
        var screen = try ui.testing.init(allocator, &model, 44, 5, .{});
        defer screen.deinit();
        _ = screen.step(0);
        const bytes = try screen.text(allocator);
        defer allocator.free(bytes);
        return ui.terminal.writeUtf8(out, bytes);
    }

    try ui.run(allocator, &model, .{
        .terminal = .{
            .standalone = true,
            // Keep redirected stdout for JSON. The UI uses /dev/tty on Linux
            // and macOS, or CONIN$ and CONOUT$ on an attached Windows console.
            .controlling_tty = !out.isTty() or !std.io.getStdIn().isTty(),
            .mouse = true,
            .focus = true,
        },
    });
    if (model.saved) {
        var writer = std.io.bufferedWriter(out.writer());
        try std.json.stringify(model.settings, .{}, writer.writer());
        try writer.writer().writeByte('\n');
        try writer.flush();
    }
}

test "edit the last setting on a three-row screen and save using the pinned footer" {
    const t = std.testing;
    var model = Preferences{};
    var screen = try ui.testing.init(t.allocator, &model, 28, 3, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try t.expectError(error.ControlUnavailable, screen.clickId(&model.screen, .digest));
    const save = model.screen.bounds(.save).?;
    screen.feed("\t\t\t\t\t ");
    _ = screen.step(0);
    try t.expect(model.settings.digest and model.window.first == 4);
    try screen.expectContains("[x] Weekly digest");
    try screen.expectContains("5-6/6");
    try t.expectEqual(save, model.screen.bounds(.save).?);
    try screen.clickId(&model.screen, .save);
    try t.expect(model.saved and screen.finished());
}

test "one row still supports keyboard editing and cancellation" {
    const t = std.testing;
    var model = Preferences{};
    var screen = try ui.testing.init(t.allocator, &model, 20, 1, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x1b[Z ");
    _ = screen.step(0);
    try screen.expectContains("[x] Weekly digest");
    try t.expect(screen.press(.escape) == .quit and !model.saved);
}

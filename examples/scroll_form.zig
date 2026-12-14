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
        const style = ui.Style{ .fg = theme.muted, .bg = theme.bg };
        const x = c.print(0, 0, "{d}-{d}", .{ window.first + 1, window.end }, style);
        if (c.w >= 5) _ = c.print(x, 0, "/{d}", .{std.meta.fields(Settings).len}, style);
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
        // At 15–16 columns omit the total to keep both gaps. Below 15
        // the optional range disappears before either button loses its name.
        const range_cells: usize = if (c.w == 15 or c.w == 16) 3 else 5;
        const buttons = V.row(.{ .gap = 1, .tracks = &.{
            .{ .min = range_cells, .max = range_cells, .priority = 1 },
            .{ .min = if (c.w >= 32) 12 else 4 },
            .{ .min = if (c.w >= 32) 11 else 6 },
        } }, &.{
            V.custom(null, &self.window, range),
            V.button(.save, if (c.w >= 32) "Save  Ctrl+S" else "Save").onRelease(),
            V.button(.cancel, if (c.w >= 32) "Cancel  Esc" else "Cancel").onRelease(),
        });
        const actions = if (c.w >= 10) buttons else V.text(if (c.w >= 6) "^S Esc" else "Esc");
        const title = switch (c.w) {
            0...15 => "^S  Esc",
            16...21 => "Ctrl+S save  Esc",
            22...31 => "Notifications  ^S  Esc",
            32...39 => "Notifications  Space toggle",
            else => "Notifications   Tab move   Space toggle",
        };
        self.screen.draw(&self.settings, c, V.column(.{}, &.{
            V.text(title).accent().fixed(@intFromBool(c.h >= 4 and c.w >= 10)),
            fields,
            actions.fixed(@intFromBool(c.h >= 2 and c.w >= 3)),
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
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return out.writeAll("usage: scroll-form [--snapshot]\nTab moves between settings. Esc quits.\n");
        if (!std.mem.eql(u8, arg, "--snapshot") or args.next() != null) return error.InvalidOption;
        var screen = try ui.testing.init(allocator, &model, 44, 5, .{});
        defer screen.deinit();
        _ = screen.step(0);
        const bytes = try screen.text(allocator);
        defer allocator.free(bytes);
        return ui.terminal.writeUtf8(out, bytes);
    }

    try ui.run(allocator, &model, .{
        .focused_input = true,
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
    try screen.resize(16, 4);
    _ = screen.step(0);
    try screen.expectContains("Ctrl+S save  Esc");
    try screen.expectContains("5-6 Save");
    try screen.expectContains(" Cancel");
    try screen.clickId(&model.screen, .save);
    try t.expect(model.saved and screen.finished());
}

test "a held save or cancel can be abandoned even across a resize" {
    const t = std.testing;
    for ([_]bool{ true, false }) |saving| {
        var model = Preferences{};
        var s = try ui.testing.init(t.allocator, &model, 44, 5, .{ .focused_input = true });
        defer s.deinit();
        _ = s.step(0);
        const down = if (saving) "\x1b[<0;11;5M" else "\x1b[<0;33;5M";
        const up = if (saving) "\x1b[<0;11;5m" else "\x1b[<0;33;5m";
        s.feed(down);
        _ = s.step(0);
        try t.expect(!s.finished() and !model.saved);
        s.feed("\x1b[<32;5;1M\x1b[<0;5;1m");
        _ = s.step(0);
        try t.expect(!s.finished() and !model.saved);
        s.feed(down);
        _ = s.step(0);
        s.feed("\x1b[O \x13");
        try t.expect(!s.finished() and !model.saved and model.settings.mentions);
        s.feed("\x1b[I");
        s.feed(up);
        try t.expect(!s.finished() and !model.saved);
        s.feed(down);
        _ = s.step(0);
        try s.resize(36, 5);
        _ = s.step(0);
        try s.expectContains("Notifications  Space toggle");
        s.feed(up);
        _ = s.step(0);
        try t.expect(!s.finished() and !model.saved);
        if (saving) try s.clickId(&model.screen, .save) else try s.clickId(&model.screen, .cancel);
        try t.expect(s.finished() and model.saved == saving);
    }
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
    try screen.resize(4, 2);
    _ = screen.step(0);
    try screen.expectContains("Esc");
    try screen.resize(20, 1);
    _ = screen.step(0);
    try screen.expectContains("[x] Weekly digest");
    try t.expect(screen.press(.escape) == .quit and !model.saved);
}

test "footer keeps both labels intact down to ten columns" {
    const t = std.testing;
    var model = Preferences{};
    var grid = try ui.Grid.init(t.allocator, 48, 3);
    defer grid.deinit();
    for (1..49) |width| {
        const c = grid.canvas().view(.{ .w = width, .h = 3 });
        model.draw(c, .{ .seconds = 0, .focused = true, .last = .{} });
        try t.expect(model.screen.last_error == null);
        if (width < 10) {
            try t.expect(model.screen.bounds(.save) == null and model.screen.bounds(.cancel) == null);
            continue;
        }
        const save = model.screen.bounds(.save).?;
        const cancel = model.screen.bounds(.cancel).?;
        try t.expect(save.w >= 4 and cancel.w >= 6);
        try t.expect(save.x + save.w <= cancel.x and cancel.x + cancel.w == width);
        try t.expectEqual(width >= 15, save.x != 0);
        if (width >= 15) try t.expectEqual(' ', c.get(save.x - 1, 2).cp);
        if (width > 10) try t.expect(save.x + save.w < cancel.x);
        if (width == 10) for ("SaveCancel", 0..) |ch, x| try t.expectEqual(ch, c.get(x, 2).cp);
    }
}

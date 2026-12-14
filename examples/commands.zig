//! An in-memory session dashboard with a modal command palette.
const std = @import("std");
const ui = @import("tidal");
const Palette = ui.CommandPalette;
const Id = enum(usize) { contrast = 10, overview = 20, activity = 30, export_report = 40 };
const commands = [_]Palette.Command{
    .{ .id = @intFromEnum(Id.activity), .title = "Show activity", .aliases = &.{ "log", "history" }, .shortcut = "a" },
    .{ .id = @intFromEnum(Id.overview), .title = "Show overview", .aliases = &.{ "home", "summary" }, .shortcut = "o" },
    .{ .id = @intFromEnum(Id.contrast), .title = "Toggle high contrast", .aliases = &.{ "theme", "accessibility" } },
    .{ .id = @intFromEnum(Id.export_report), .title = "Export report", .disabled = "Connect a workspace to export" },
};
const Storage = Palette.Storage(commands.len, 96);
const open = ui.input.Event{ .key = .{ .code = .char, .cp = 'p', .mods = .{ .ctrl = true } } };

const Dashboard = struct {
    palette: Palette,
    visible: bool = false,
    contrast: bool = false,
    activity: bool = false,

    pub fn event(self: *Dashboard, ev: ui.input.Event) ui.app.Action {
        if (self.visible) {
            switch (self.palette.handle(ev)) {
                .ignored => return .ignore,
                .changed, .rejected, .disabled => return .redraw,
                .cancelled => self.visible = false,
                .chosen => |id| {
                    self.visible = false;
                    switch (@as(Id, @enumFromInt(id))) {
                        .activity => self.activity = true,
                        .overview => self.activity = false,
                        .contrast => self.contrast = !self.contrast,
                        .export_report => unreachable, // disabled in this registry
                    }
                },
            }
        } else if (ev == .key and ev.key.isCtrl('p')) {
            self.palette.reset();
            self.visible = true;
        } else if (ev == .key and ev.key.code == .escape) {
            return .quit;
        } else if (ev == .key and ev.key.code == .char and !ev.key.mods.ctrl and !ev.key.mods.alt) {
            switch (ev.key.cp) {
                'a' => self.activity = true,
                'o' => self.activity = false,
                else => return .ignore,
            }
        } else return .ignore;
        return .redraw;
    }

    pub fn draw(self: *Dashboard, c: ui.Canvas, _: ui.app.Frame) void {
        const theme: ui.widgets.Theme = if (self.contrast) .highContrastDark else .{};
        c.clear(theme.normal());
        const title = if (self.activity) "Activity  /  Build passed · Tests passed" else "Overview  /  Two checks passed";
        ui.widgets.label(c, title, .left, theme.normal());
        if (!self.visible and c.h > 1) ui.widgets.label(c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 }), "Ctrl+P Commands   a Activity   o Overview   Esc Quit", .left, .{ .fg = theme.muted, .bg = theme.bg });
        if (!self.visible) return;
        const w = @min(c.w, 52);
        const h = @min(c.h, commands.len + 4);
        const modal = c.view(.{ .x = (c.w - w) / 2, .y = (c.h - h) / 2, .w = w, .h = h });
        const body = if (w >= 20 and h >= 5) ui.widgets.panel(modal, "Commands", theme) else modal;
        self.palette.draw(body, theme);
    }
};

pub fn main() !void {
    var storage: Storage = undefined;
    var app = Dashboard{ .palette = try storage.init(&commands) };
    const allocator = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    if (args.next()) |arg| {
        if (args.next() != null) return error.InvalidOption;
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return std.io.getStdOut().writeAll("usage: commands [--snapshot]\nCtrl+P opens commands. Esc closes the palette or quits.\n");
        if (!std.mem.eql(u8, arg, "--snapshot")) return error.InvalidOption;
        var screen = try ui.testing.init(allocator, &app, 60, 12, .{});
        defer screen.deinit();
        _ = screen.dispatch(open);
        _ = screen.step(0);
        const text = try screen.text(allocator);
        defer allocator.free(text);
        return ui.terminal.writeUtf8(std.io.getStdOut(), text);
    }
    try ui.run(allocator, &app, .{ .terminal = .{ .standalone = true, .mouse = true, .focus = true } });
}

test "batched events stay in the modal until cancellation or a valid choice" {
    const t = std.testing;
    var storage: Storage = undefined;
    var app = Dashboard{ .palette = try storage.init(&commands) };
    var screen = try ui.testing.init(t.allocator, &app, 60, 12, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.paste("\x10a");
    try t.expect(!app.visible and !app.activity);
    _ = screen.dispatch(open);
    _ = screen.step(20);
    try screen.expectContains("Search commands");
    screen.paste("export");
    _ = screen.press(.enter);
    _ = screen.step(1);
    try screen.expectContains("Connect a workspace");
    _ = screen.press(.escape);
    try t.expect(!app.visible and !screen.finished());
    _ = screen.dispatch(open);
    screen.paste("show log");
    screen.paste("bad\n");
    _ = screen.press(.enter);
    try t.expect(app.visible and !app.activity);
    try screen.resize(16, 4);
    _ = screen.step(10);
    try screen.expectContains("! Edit or move");
    _ = screen.press(.backspace);
    _ = screen.press(.enter);
    _ = screen.step(10);
    try screen.expectContains("Activity");
    try t.expect(!app.visible and app.activity);
    try t.expect(screen.step(1_000) == null);
    try t.expect(screen.press(.escape) == .quit);
}

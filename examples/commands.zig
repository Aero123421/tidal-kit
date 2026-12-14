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

    fn dashboard(self: *Dashboard, c: ui.Canvas, theme: ui.widgets.Theme) void {
        // Keep the palette and exit keys even when the page shortcut has to go.
        const footer = c.view(.{ .y = c.h -| 1, .w = c.w, .h = 1 });
        var hints = ui.hints.Options.themed(theme);
        hints.alignment = .center;
        _ = ui.hints.draw(footer, &.{
            .{ .key = if (c.w >= 10) "Ctrl+P" else "^P", .label = "Commands", .compact = if (c.w < 24) "" else null, .priority = 2 },
            .{ .key = if (self.activity) "o" else "a", .label = if (self.activity) "Overview" else "Activity" },
            .{ .key = "Esc", .label = "Quit", .compact = if (c.w < 15) "" else null, .priority = 3 },
        }, hints) catch unreachable;
        if (c.h < 3) return;

        const tip = c.h >= 10 and c.w >= 33;
        const available = c.h - 2 - @as(usize, @intFromBool(tip));
        const w = @min(c.w, 36);
        const h = @min(available, 5);
        const run = c.view(.{ .x = (c.w - w) / 2, .y = 1 + (available - h) / 2, .w = w, .h = h });
        var body = run;
        if (w >= 26 and h == 5) {
            const panel = ui.widgets.panel(run, "Sample run", theme);
            body = panel.view(panel.bounds().inset(1, 0));
        }
        const Row = struct { []const u8, []const u8 };
        const rows: [3]Row = if (self.activity)
            .{ .{ "Build started", "00:00" }, .{ "Build passed", "00:04" }, .{ "Tests passed", "00:06" } }
        else
            .{ .{ if (w < 17) "2/2 passed" else "Two checks passed", "6 s" }, .{ "Build", "4 s" }, .{ "Tests", "2 s" } };
        // Keep the latest activity on short screens. Drop times before labels.
        const first = if (self.activity) rows.len -| body.h else 0;
        for (rows[first..], 0..) |item, y| {
            const line = body.view(.{ .y = y, .w = body.w, .h = 1 });
            ui.widgets.label(line, item[0], .left, theme.normal());
            if (ui.width(item[0]) + ui.width(item[1]) < line.w)
                ui.widgets.label(line, item[1], .right, .{ .fg = theme.accent, .bg = theme.bg });
        }
        if (tip) {
            const line = c.view(.{ .y = c.h - 2, .w = c.w, .h = 1 });
            ui.widgets.label(line, if (self.activity) "Try \"home\" or \"theme\" in Commands" else "Try \"log\" or \"theme\" in Commands", .center, .{ .fg = theme.muted, .bg = theme.bg });
        }
    }

    pub fn draw(self: *Dashboard, c: ui.Canvas, _: ui.app.Frame) void {
        const theme: ui.widgets.Theme = if (self.contrast) .highContrastDark else .{};
        c.clear(theme.normal());
        ui.widgets.label(c, if (self.activity) "Activity" else "Overview", .left, .{ .fg = theme.accent, .bg = theme.bg, .attrs = .{ .bold = true } });
        // The setting should be visible even with NO_COLOR.
        if (c.w >= 16) {
            const status: []const u8 = if (c.w >= 26)
                (if (self.contrast) "High contrast on" else "High contrast off")
            else
                (if (self.contrast) "High" else "Normal");
            ui.widgets.label(c, status, .right, theme.normal());
        }
        if (!self.visible) return self.dashboard(c, theme);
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
    try screen.expectContains("Tests passed");
    try screen.expectContains("Ctrl+P");
    try screen.expectContains("Esc Quit");
    try t.expect(!app.visible and app.activity);
    try t.expect(screen.step(1_000) == null);
    try t.expect(screen.press(.escape) == .quit);
}

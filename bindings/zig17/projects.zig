const std = @import("std");
const t = @import("tidal");

const labels = [_][]const u8{ "Build pipeline", "日本語ガイド", "Release notes", "Keyboard navigation" };

const Projects = struct {
    picker: t.Picker,
    choice: ?usize = null,

    pub fn update(self: *Projects, input: t.App.Input) !t.App.Action {
        const event = switch (input) {
            .tick => return .keep,
            .event => |e| e,
        };
        switch (try self.picker.update(event)) {
            .ignored => return .keep,
            .changed, .rejected => return .redraw,
            .cancelled => return .quit,
            .chosen => |i| {
                self.choice = i;
                return .quit;
            },
        }
    }

    pub fn draw(self: Projects, canvas: t.Canvas) !void {
        const theme = t.c.tidal_theme{
            .bg = 0x0b0e18,
            .fg = 0xf2f1fc,
            .muted = 0x959fbc,
            .edge = 0x303a55,
            .accent = 0x69e1e5,
            .selected = 0x24223d,
        };
        canvas.clear(theme.bg);
        const header: u32 = @intFromBool(canvas.h >= 4);
        if (header != 0) {
            var buf: [128]u8 = undefined;
            const title = try std.fmt.bufPrint(&buf, "Projects ({d})   Enter print   Esc cancel", .{self.picker.count()});
            _ = try canvas.text(0, 0, title, .{ .fg = theme.accent, .bg = theme.bg, .attrs = t.c.TIDAL_BOLD });
        }
        try self.picker.draw(canvas, .{ .x = 0, .y = header, .w = canvas.w, .h = canvas.h - header }, true, &theme);
    }
};

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const arg = args.next();
    const flag = arg orelse "";
    const snapshot = std.mem.eql(u8, flag, "--snapshot");
    const in_place = std.mem.eql(u8, flag, "--inline");
    if ((arg != null and !snapshot and !in_place) or args.next() != null) return error.Usage;

    var model = Projects{ .picker = try t.Picker.init(init.gpa, &labels) };
    defer model.picker.deinit();
    const stdout = std.Io.File.stdout();
    if (snapshot) {
        var screen = try t.TestScreen(Projects).init(&model, 60, 8);
        defer screen.deinit();
        _ = try screen.step();
        var buf: [4096]u8 = undefined;
        return stdout.writeStreamingAll(init.io, try screen.snapshot(&buf));
    }
    try t.App.run(.{
        .standalone = true,
        .controlling_tty = true,
        .inline_rows = if (in_place) 8 else 0,
        .mouse = !in_place,
    }, &model);
    if (model.choice) |i| {
        try stdout.writeStreamingAll(init.io, labels[i]);
        try stdout.writeStreamingAll(init.io, "\n");
    }
}

test "split UTF-8 paste filters projects and prints the original label" {
    var model = Projects{ .picker = try t.Picker.init(std.testing.allocator, &labels) };
    defer model.picker.deinit();
    var screen = try t.TestScreen(Projects).init(&model, 60, 8);
    defer screen.deinit();
    try std.testing.expect(try screen.step());
    try std.testing.expect(!try screen.step());
    try screen.feed("\x1b[200~\xe6");
    try screen.feed("\x97\xa5本\x1b[201~");
    try std.testing.expect(try screen.step());
    var buf: [4096]u8 = undefined;
    const grid = try screen.snapshot(&buf);
    try std.testing.expect(std.mem.find(u8, grid, "日本語ガイド") != null);
    try std.testing.expect(std.mem.find(u8, grid, "Build pipeline") == null);
    try std.testing.expectEqual(1, model.picker.count());
    try std.testing.expectEqual(1, model.picker.selected().?);
    try screen.resize(1, 1);
    try std.testing.expect(try screen.step());
    // The selection is preserved, but Enter must never pick an invisible label.
    try screen.feed("\r");
    try std.testing.expect(!screen.finished and model.choice == null);
    try screen.resize(40, 1);
    try std.testing.expect(try screen.step());
    try std.testing.expect(std.mem.find(u8, try screen.snapshot(&buf), "日本語ガイド") != null);
    try screen.feed("\r");
    try std.testing.expect(screen.finished);
    try std.testing.expectEqual(1, model.choice.?);
}

test "rejected paste blocks Enter and lone Escape cancels" {
    var model = Projects{ .picker = try t.Picker.init(std.testing.allocator, &labels) };
    defer model.picker.deinit();
    var screen = try t.TestScreen(Projects).init(&model, 24, 4);
    defer screen.deinit();
    try screen.feed("\x1b[200~BAD\nDATA\x1b[201~\r");
    try std.testing.expect(!screen.finished);
    try screen.feed("\x1b");
    try screen.timeout();
    try std.testing.expect(screen.finished and model.choice == null);
}

test "empty picker, invalid labels and session validation" {
    const picker = try t.Picker.init(std.testing.allocator, &.{});
    defer picker.deinit();
    picker.reset();
    try std.testing.expect(picker.selected() == null);
    try std.testing.expectError(error.InvalidLabel, t.Picker.init(std.testing.allocator, &.{"embedded\x00NUL"}));
    try std.testing.expectError(error.InvalidLabel, t.Picker.init(std.testing.allocator, &.{"\xff"}));
    try std.testing.expectError(error.InvalidOptions, t.App.open(.{ .inline_rows = 1, .mouse = true }));
    try std.testing.expectError(error.InvalidOptions, t.App.open(.{ .inline_rows = 8193 }));
}

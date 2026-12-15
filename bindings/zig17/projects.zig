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
            // Paste boundaries can change the hint without editing the query.
            .ignored => return if (event.kind == t.c.TIDAL_PASTE_BEGIN or event.kind == t.c.TIDAL_PASTE_END) .redraw else .keep,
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
        try self.picker.draw(canvas, .{ .x = 0, .y = header, .w = canvas.w, .h = canvas.h - header }, true, &theme);
        if (header != 0) {
            // A resize can change which labels fit. Check the painted picker.
            const ready = if (self.picker.confirmation()) |state| state.canConfirm() else false;
            var buf: [128]u8 = undefined;
            const title = try std.fmt.bufPrint(&buf, "Projects ({d}){s}   Esc cancel", .{
                self.picker.count(), if (ready) "   Enter print" else "",
            });
            _ = try canvas.text(0, 0, title, .{ .fg = theme.accent, .bg = theme.bg, .attrs = t.c.TIDAL_BOLD });
        }
    }
};

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.skip();
    const arg = args.next();
    const flag = arg orelse "";
    const snapshot = std.mem.eql(u8, flag, "--snapshot");
    const in_place = std.mem.eql(u8, flag, "--inline");
    if (in_place and @import("builtin").os.tag == .windows)
        std.process.fatal("Windows requires full-screen mode. Run projects without --inline.", .{});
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

const has_confirmation = @hasDecl(t.c, "tidal_picker_confirmation");

fn expectHint(screen: *t.TestScreen(Projects), expected: t.Picker.Confirmation) !void {
    const state: ?t.Picker.Confirmation = screen.model.picker.confirmation();
    try std.testing.expectEqual(if (has_confirmation) expected else null, state);
    var buf: [4096]u8 = undefined;
    const grid = try screen.snapshot(&buf);
    try std.testing.expectEqual(has_confirmation and expected == .current, std.mem.find(u8, grid, "Enter print") != null);
    try std.testing.expect(std.mem.find(u8, grid, "Esc cancel") != null);
}

test "print hint follows paste boundaries, rejected input and no matches" {
    const expect = std.testing.expect;
    var model = Projects{ .picker = try t.Picker.init(std.testing.allocator, &labels) };
    defer model.picker.deinit();
    var screen = try t.TestScreen(Projects).init(&model, 60, 8);
    defer screen.deinit();
    try expect(try screen.step());
    try expectHint(&screen, .current);
    try screen.feed("\x1b[200~");
    try expect(try screen.step());
    try expectHint(&screen, .pending_paste);
    try screen.feed("\x1b[201~");
    try expect(try screen.step());
    try expectHint(&screen, .current);
    try screen.feed("\x1b[200~bad\ninput\x1b[201~");
    try expect(try screen.step());
    try expectHint(&screen, .rejected);
    try expect(model.picker.selected() == 0);
    try screen.feed("zzz");
    try expect(try screen.step());
    try expectHint(&screen, .no_matches);
    try screen.feed("\r");
    try expect(!screen.finished and model.choice == null);
}

test "unreadable highlighted labels do not advertise printing" {
    var model = Projects{ .picker = try t.Picker.init(std.testing.allocator, &.{" "}) };
    defer model.picker.deinit();
    var screen = try t.TestScreen(Projects).init(&model, 60, 8);
    defer screen.deinit();
    _ = try screen.step();
    try expectHint(&screen, .unreadable);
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
    try std.testing.expectEqual(if (has_confirmation) t.Picker.Confirmation.too_small else null, model.picker.confirmation());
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

test "compact preview needs repaint before confirming a new selection" {
    var model = Projects{ .picker = try t.Picker.init(std.testing.allocator, &labels) };
    defer model.picker.deinit();
    var screen = try t.TestScreen(Projects).init(&model, 40, 1);
    defer screen.deinit();
    _ = try screen.step();
    try screen.feed("\x1b[B");
    try std.testing.expectEqual(if (has_confirmation) t.Picker.Confirmation.stale else null, model.picker.confirmation());
    try std.testing.expect(model.picker.selected() == 1 and model.choice == null);
    try screen.resize(60, 8);
    _ = try screen.step();
    try expectHint(&screen, .current);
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
    if (@import("builtin").os.tag == .windows)
        try std.testing.expectError(error.InvalidOptions, t.App.open(.{ .inline_rows = 1 }));
}

// A separate example using the translated C API directly. The app owns
// the open dialogs and paints just the active layer in this small preview.
fn drawDialogs(canvas: t.Canvas, focus: *t.c.tidal_focus, depth: usize) !void {
    const c = t.c;
    if (!@hasDecl(c, "tidal_focus_sync_path")) return error.NestedFocusUnavailable;
    const dialogs = [_]u32{ 7, 9 }; // Review, then Help.
    const Button = struct { id: u32, label: []const u8 };
    const buttons: []const Button = switch (depth) {
        0 => &.{ .{ .id = 10, .label = "Filter" }, .{ .id = 11, .label = "Review" } },
        1 => &.{ .{ .id = 20, .label = "Cancel" }, .{ .id = 21, .label = "Help" } },
        2 => &.{.{ .id = 30, .label = "Close help" }},
        else => return error.InvalidDepth,
    };
    canvas.clear(0);
    var regions: [2]c.tidal_focus_region = undefined;
    const flags: u32 = if (depth == 0) c.TIDAL_FOCUS_CAPTURE else c.TIDAL_FOCUS_CAPTURE | c.TIDAL_FOCUS_MODAL;
    for (buttons, 0..) |button, i| {
        const y: u32 = @intCast(i);
        const width = try canvas.text(0, y, button.label, .{});
        regions[i] = .{
            .id = button.id,
            .area = .{ .x = 0, .y = y, .w = width, .h = 1 },
            .flags = flags,
        };
    }
    if (c.tidal_focus_sync_path(focus, canvas.ctx, &regions, @intCast(buttons.len), &dialogs, @intCast(depth)) != 1)
        return error.InvalidFocus;
}

test "closing Help restores its opener in Review, then Review restores its opener at home" {
    const c = t.c;
    const canvas = try t.Canvas.init(16, 2);
    defer canvas.deinit();
    const focus = c.tidal_focus_create(2) orelse return error.FocusCreateFailed;
    defer c.tidal_focus_destroy(focus);
    if (!@hasDecl(c, "tidal_focus_sync_path")) {
        try std.testing.expectError(error.NestedFocusUnavailable, drawDialogs(canvas, focus, 1));
        try std.testing.expect(c.tidal_focus_sync(focus, canvas.ctx, null, 0, 0) == 1);
        return;
    }

    const tab = t.Event{ .kind = c.TIDAL_KEY, .code = c.TIDAL_KEY_TAB };
    const enter = t.Event{ .kind = c.TIDAL_KEY, .code = c.TIDAL_KEY_ENTER };
    var result: c.tidal_focus_result = undefined;
    for ([_]usize{ 0, 1, 2, 1, 0 }, [_]u32{ 11, 21, 30, 21, 11 }, 0..) |depth, expected, step| {
        if (step != 0) {
            // Retire the old buttons immediately. A second Enter before
            // redraw must not select a button on either layer.
            c.tidal_focus_invalidate(focus);
            try std.testing.expect(c.tidal_focus_event(focus, &enter.words(), &result) == 1);
            try std.testing.expect(result.consumed == 1 and c.tidal_focus_confirmed(focus) == 0);
        }
        try drawDialogs(canvas, focus, depth);
        if (step < 2) try std.testing.expect(c.tidal_focus_event(focus, &tab.words(), &result) == 1);
        try std.testing.expectEqual(expected, c.tidal_focus_current(focus));
        if (step < 2) {
            try std.testing.expect(c.tidal_focus_event(focus, &enter.words(), &result) == 1);
            try std.testing.expectEqual(expected, c.tidal_focus_confirmed(focus));
        }
    }
}

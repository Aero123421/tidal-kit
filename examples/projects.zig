//! A project review queue. All changes last for this session.
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { search, review, confirm, back });

const Project = struct { name: []const u8, status: []const u8, percent: u8, owner: []const u8, activity: [7]f32, next: []const u8 };
const projects = [_]Project{
    .{ .name = "Release notes", .status = "In review", .percent = 85, .owner = "Emi Tan", .activity = .{ 0.1, 0.4, 0.3, 0.8, 1, 0.7, 0.5 }, .next = "Check the upgrade steps against a fresh install." },
    .{ .name = "Mobile checkout", .status = "Testing", .percent = 70, .owner = "Leo Park", .activity = .{ 0.3, 0.1, 0.8, 0.6, 0.4, 0.7, 1 }, .next = "Verify that a failed payment keeps the cart intact." },
    .{ .name = "Search ranking", .status = "Research", .percent = 25, .owner = "Mina Clark", .activity = .{ 0.1, 0.2, 0.3, 0.3, 0.4, 0.7, 0.3 }, .next = "Compare the first five results for common queries." },
    .{ .name = "Invoice export", .status = "In progress", .percent = 50, .owner = "Luca Bell", .activity = .{ 0.1, 0.7, 0.4, 0.4, 0.2, 1, 0.8 }, .next = "Add a sample CSV with two tax rates." },
    .{ .name = "日本語ガイド", .status = "Editing", .percent = 60, .owner = "Hana Ito", .activity = .{ 0.1, 0.4, 0.6, 1, 0.8, 0.5, 0.4 }, .next = "Review the Japanese installation guide." },
    .{ .name = "Keyboard access", .status = "Testing", .percent = 90, .owner = "Sam Lee", .activity = .{ 1, 0.8, 0.3, 0.6, 0.5, 0.6, 0.2 }, .next = "Verify focus order on the settings page." },
};
const names = blk: {
    var result: [projects.len][]const u8 = undefined;
    for (projects, 0..) |p, i| result[i] = p.name;
    break :blk result;
};
pub const Storage = ui.Picker.Storage(names.len, 96);

const Projects = struct {
    screen: V = .{ .theme = .{ .accent = 0x73ebcf, .edge = 0x425677, .selected = 0x183350 } },
    search: ui.Picker,
    done: [names.len]bool = @splat(false),
    reviewing: ?usize = null,

    pub fn event(self: *Projects, ev: ui.input.Event) ui.app.Action {
        if (ev == .key and ev.key.code == .char and ev.key.cp == 'Q' and !ev.key.mods.alt and !ev.key.mods.ctrl) return .quit;
        // Several inputs can arrive before the next draw.
        if (self.screen.modalActive() != (self.reviewing != null)) return .redraw;
        const r = self.screen.handle(self, ev);
        if (self.reviewing) |index| {
            if (r.activated == .confirm) self.done[index] = !self.done[index];
            if (r.cancelled or r.activated == .confirm or r.activated == .back) self.reviewing = null;
        } else if (r.cancelled) {
            if (self.search.query().len == 0) return .quit;
            self.search.reset();
            _ = self.screen.focus(.search);
            return .redraw;
        } else if (r.activated == .search or r.activated == .review) {
            // The button may still be enabled in the previous frame. The
            // retained selection is only a preview after a rejected paste.
            if (!self.search.rejected and !self.search.paste.active)
                self.reviewing = self.search.selected();
        }
        return r.action;
    }

    pub fn draw(self: *Projects, c: ui.Canvas, _: ui.app.Frame) void {
        if (c.w < 30 or c.h < 9 or (c.w < 60 and c.h < 14))
            return self.screen.draw(self, c, V.paragraph("Resize to 30×14 or larger. Q to quit.").accent());
        const selected = self.search.selected();
        const i = selected orelse 0;
        const p = projects[i];
        const percent = if (self.done[i]) 100 else p.percent;
        var count_buf: [32]u8 = undefined;
        var status_buf: [48]u8 = undefined;
        const count = std.fmt.bufPrint(&count_buf, "{d} of {d} projects", .{ self.search.count, names.len }) catch unreachable;
        const status = std.fmt.bufPrint(&status_buf, "{s}  {d}%", .{ if (self.done[i]) "Complete" else p.status, percent }) catch unreachable;
        const roomy = c.h >= 17 and c.w >= 60;
        const details = if (selected == null) V.text("Esc to clear the filter").muted() else V.column(.{}, &.{
            V.row(.{}, &.{ V.text(p.name).accent().flex(2), V.text(p.owner).muted().alignText(.right) }).fixed(1),
            V.text(status),
            V.progress(@as(f32, @floatFromInt(percent)) / 100),
            V.spacer().fixed(@intFromBool(roomy)),
            V.text("Next step").accent().fixed(@intFromBool(roomy and !self.done[i])),
            V.paragraph(if (self.done[i]) "All steps completed." else p.next).muted(),
            V.row(.{}, &.{ V.text("Activity · 7 days").muted(), V.sparkline(&p.activity).fixed(7) }).fixed(@intFromBool(roomy)),
            V.spacer().fixed(@intFromBool(roomy)),
            V.button(.review, if (self.done[i]) "Reopen" else "Mark complete").disabled(self.search.rejected),
        });
        const root = V.column(.{}, &.{
            V.row(.{}, &.{ V.text("Project review").accent(), V.text(count).alignText(.right).muted() }).fixed(1),
            V.row(.{ .gap = 1, .stack_below = 58 }, &.{
                V.panel("Projects", &.{V.picker(.search)}).flex(2),
                V.panel("Details", &.{details}).padding(1, 0).flex(3),
            }),
            V.text(if (c.w < 54) "↑↓ Move  Enter  Esc  Q Quit" else "Type to filter  ↑↓ Move  Enter Review  Esc / Q Quit").muted(),
        }).padding(@intFromBool(c.w >= 40), @intFromBool(c.h >= 20));
        self.screen.drawModal(self, c, root, if (self.reviewing) |n| .{
            .title = "Update project",
            .height = 6,
            .body = V.column(.{}, &.{
                V.text(projects[n].name).accent(),
                V.text("Changes last until you quit.").muted(),
                V.spacer(),
                V.row(.{ .gap = 1 }, &.{ V.button(.confirm, if (self.done[n]) "Reopen" else "Complete"), V.button(.back, "Cancel") }).fixed(1),
            }).padding(1, 0),
        } else null);
    }
};

/// Construct the same model for an interactive session or a scripted replay.
/// The caller keeps storage at a stable address for the model's lifetime.
pub fn init(storage: *Storage) !Projects {
    return .{ .search = try storage.init(&names) };
}

pub fn main() !void {
    var storage: Storage = undefined;
    var model = try init(&storage);
    const allocator = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    if (args.next()) |mode| {
        const out = std.io.getStdOut();
        const usage = "usage: projects [--snapshot | --svg] [columns rows]\n";
        if (std.mem.eql(u8, mode, "--help")) return out.writeAll(usage);
        const svg = std.mem.eql(u8, mode, "--svg");
        if (!svg and !std.mem.eql(u8, mode, "--snapshot")) return error.InvalidOption;
        const cols = args.next();
        const rows = args.next();
        if ((cols == null) != (rows == null) or args.next() != null) return error.ExpectedColumnsAndRows;
        const w = try std.fmt.parseUnsigned(usize, cols orelse "84", 10);
        const h = try std.fmt.parseUnsigned(usize, rows orelse "20", 10);
        var screen = try ui.testing.init(allocator, &model, w, h, .{});
        defer screen.deinit();
        _ = screen.step(0);
        if (@import("builtin").os.tag == .windows and !svg and out.isTty()) {
            const text = try screen.text(allocator);
            defer allocator.free(text);
            return ui.terminal.writeUtf8(out, text);
        }
        var buf = std.io.bufferedWriter(out.writer());
        if (svg) {
            try ui.snapshot.writeSvg(&screen.renderer.grid, buf.writer());
        } else {
            try ui.snapshot.write(&screen.renderer.grid, buf.writer());
        }
        return buf.flush();
    }
    try ui.run(allocator, &model, .{ .terminal = .{ .standalone = true, .focus = true, .mouse = true } });
}

test "search, review, cancel, and confirm in a narrow window" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 80, 22, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("In review  85%");
    screen.paste("invoice");
    _ = screen.step(0);
    try screen.expectContains("1 of 6 projects");
    try screen.expectContains("In progress  50%");
    try screen.resize(38, 17);
    _ = screen.step(0);
    try screen.expectContains("Invoice export");
    try screen.expectContains("In progress  50%");
    _ = screen.press(.enter);
    _ = screen.step(0);
    try screen.expectContains("Update project");
    _ = screen.press(.escape);
    _ = screen.step(0);
    try std.testing.expect(!model.done[3] and model.screen.focused() == .search);
    _ = screen.press(.enter);
    _ = screen.step(0);
    _ = screen.press(.enter);
    _ = screen.step(0);
    try screen.expectContains("Complete  100%");
    _ = screen.press(.escape);
    _ = screen.step(0);
    try screen.expectContains("6 of 6 projects");
    try std.testing.expect(screen.press(.escape) == .quit);
}

test "a rejected paste blocks review through both controls until the next edit" {
    for ([_]bool{ false, true }) |draw_before_tab| {
        var storage: Storage = undefined;
        var model = try init(&storage);
        var screen = try ui.testing.init(std.testing.allocator, &model, 80, 22, .{});
        defer screen.deinit();
        _ = screen.step(0);
        screen.paste("invoic");
        _ = screen.step(0);
        screen.paste("invalid\ninput");
        try std.testing.expect(model.search.rejected and model.search.selected() == 3);
        _ = screen.press(.enter);
        try std.testing.expect(model.reviewing == null);
        if (draw_before_tab) _ = screen.step(0);
        _ = screen.press(.tab);
        _ = screen.press(.enter);
        try std.testing.expect(model.reviewing == null and !model.done[3]);
        _ = screen.step(0);
        try std.testing.expect(model.screen.focused() == .search);
        screen.paste("e");
        _ = screen.step(0);
        try std.testing.expect(!model.search.rejected);
        _ = screen.press(.tab);
        try std.testing.expect(model.screen.focused() == .review);
        _ = screen.press(.enter);
        try std.testing.expect(model.reviewing == 3);
    }
}

test "a resize that hides the picker rejects the entire paste before review" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 80, 23, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x1b[200~invoic");
    try screen.resize(20, 6);
    _ = screen.step(0);
    try screen.resize(80, 23);
    _ = screen.step(0);

    // Both keyboard paths still see the previously enabled controls.
    screen.feed("e\x1b[201~\x10\r\t\r");
    try std.testing.expect(model.reviewing == null);
    try std.testing.expect(model.search.rejected and !model.search.paste.active);
    try std.testing.expect(model.search.query().len == 0 and model.search.selected() == 0);
    _ = screen.step(0);
    try screen.expectContains("Edit or move");
    try std.testing.expect(model.screen.focused() == .search);
    screen.feed("\t\r");
    try std.testing.expect(model.reviewing == null);

    screen.feed("invoice\r");
    try std.testing.expect(!model.search.rejected and model.reviewing == 3);
}

test "mouse, batched input, Unicode and tiny resizes" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 80, 22, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("Activity · 7 days");
    _ = screen.dispatch(.{ .mouse = .{ .x = 6, .y = 5, .kind = .press, .button = .left } });
    try std.testing.expect(model.search.selected() == 1);
    _ = screen.press(.enter);
    _ = screen.press(.down);
    try std.testing.expect(model.search.selected() == 1);
    _ = screen.step(0);
    _ = screen.press(.tab);
    _ = screen.press(.enter);
    _ = screen.step(0);
    try std.testing.expect(model.reviewing == null and !model.done[1]);
    screen.paste("Q");
    _ = screen.step(0);
    try screen.expectContains("No matches");
    _ = screen.press(.escape);
    screen.paste("日本");
    _ = screen.step(0);
    try std.testing.expect(model.search.selected() == 4);
    for (1..25) |n| {
        try screen.resize(n, n);
        _ = screen.step(0);
        try std.testing.expect(model.screen.last_error == null);
    }
    try screen.expectContains("Resize to 30×14");
    try std.testing.expect(model.screen.focused() == null);
    for ([_]usize{ 30, 60, 100 }) |w| {
        try screen.resize(w, 18);
        _ = screen.step(0);
        try screen.expectContains("日本語ガイド");
        try screen.expectContains("Editing  60%");
        try screen.expectContains("Mark complete");
        try std.testing.expect(model.screen.focused() == .search);
    }
    try std.testing.expect(screen.dispatch(.{ .key = .{ .code = .char, .cp = 'Q' } }) == .quit);
}

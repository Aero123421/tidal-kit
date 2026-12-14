//! A project review queue. All changes last for this session.
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { search, review, confirm, back });

const Project = struct { name: []const u8, status: []const u8, percent: u8, owner: []const u8, activity: [7]u8, next: []const u8 };
const projects = [_]Project{
    .{ .name = "Release notes", .status = "In review", .percent = 85, .owner = "Emi Tan", .activity = .{ 1, 4, 3, 8, 10, 7, 5 }, .next = "Check the upgrade steps against a fresh install." },
    .{ .name = "Mobile checkout", .status = "Testing", .percent = 70, .owner = "Leo Park", .activity = .{ 3, 1, 8, 6, 4, 7, 10 }, .next = "Verify that a failed payment keeps the cart intact." },
    .{ .name = "Search ranking", .status = "Research", .percent = 25, .owner = "Mina Clark", .activity = .{ 1, 2, 3, 3, 4, 7, 3 }, .next = "Compare the first five results for common queries." },
    .{ .name = "Invoice export", .status = "In progress", .percent = 50, .owner = "Luca Bell", .activity = .{ 1, 7, 4, 4, 2, 10, 8 }, .next = "Add a sample CSV with two tax rates." },
    .{ .name = "日本語ガイド", .status = "Editing", .percent = 60, .owner = "Hana Ito", .activity = .{ 1, 4, 6, 10, 8, 5, 4 }, .next = "Review the Japanese installation guide." },
    .{ .name = "Keyboard access", .status = "Testing", .percent = 90, .owner = "Sam Lee", .activity = .{ 10, 8, 3, 6, 5, 6, 2 }, .next = "Verify focus order on the settings page." },
};
const names = blk: {
    var result: [projects.len][]const u8 = undefined;
    for (projects, 0..) |p, i| result[i] = p.name;
    break :blk result;
};
pub const Storage = ui.Picker.Storage(names.len, 96);

const Theme = ui.widgets.Theme;
const melon = 0xffc18f;
const ink = Theme{ .bg = 0x101321, .fg = 0xe5e8f4, .muted = 0xa3adca, .accent = melon, .edge = 0x575e89, .selected = 0x252c45 };
const paper = Theme{ .bg = 0x1b2138, .fg = 0xe5e8f4, .muted = 0xa3adca, .accent = 0xfff7e7, .edge = 0x343e59, .selected = 0x3a4773 };
const pending = Theme{ .bg = paper.bg, .accent = melon };
const glass = 0x72e5bc;
const complete = Theme{ .bg = paper.bg, .edge = paper.edge, .accent = glass };
const filter = Theme{ .bg = ink.bg, .fg = ink.fg, .muted = ink.muted, .accent = 0xb1baff, .selected = ink.bg };

const Projects = struct {
    screen: V = .{ .theme = ink },
    search: ui.Picker,
    done: [names.len]bool = @splat(false),
    reviewing: ?usize = null,

    pub fn event(self: *Projects, ev: ui.input.Event) ui.app.Action {
        if (ev == .key) {
            const k = ev.key;
            if (k.isCtrl('q')) return .quit;
            // Keep the legacy shortcut outside the editable filter.
            if (self.screen.focused() != .search and k.code == .char and k.cp == 'Q' and !k.mods.alt and !k.mods.ctrl) return .quit;
        }
        // During a transition, block events on the old controls. A tiny
        // screen has no controls and still needs Escape to dismiss a review.
        if (self.screen.focused() != null and self.screen.modalActive() != (self.reviewing != null)) return .redraw;
        const r = self.screen.handle(self, ev);
        if (self.reviewing) |index| {
            // The two dialog buttons share a row. Leave arrows in the
            // search field to its own editor and result list.
            if (ev == .key and !ev.key.mods.ctrl and !ev.key.mods.alt and !ev.key.mods.shift and
                self.screen.moveFocus(ev.key.code)) return .redraw;
            if (r.activated == .confirm) self.done[index] = !self.done[index];
            if (r.cancelled or r.activated == .confirm or r.activated == .back) {
                self.reviewing = null;
                return .redraw;
            }
        } else if (r.cancelled) {
            if (self.search.query().len == 0) return .quit;
            self.search.reset();
            _ = self.screen.focus(.search);
            return .redraw;
        } else if (r.activated == .search or r.activated == .review) {
            // The old button may still be enabled after a failed paste
            // or a click on results that have just been filtered away.
            self.reviewing = self.search.confirmable();
        }
        return r.action;
    }

    fn sail(_: *Projects, c: ui.Canvas, t: Theme, _: bool) void {
        _ = c.text(0, 0, "▂▅█", .{ .fg = glass, .bg = t.bg });
        _ = c.text(3, 0, "▅▂", .{ .fg = melon, .bg = t.bg });
    }

    fn summary(self: *Projects, c: ui.Canvas, t: Theme, _: bool) void {
        var n: usize = 0;
        for (self.done) |done| n += @intFromBool(done);
        var buf: [40]u8 = undefined;
        const label = std.fmt.bufPrint(&buf, "{d} of {d} complete", .{ n, names.len }) catch unreachable;
        ui.widgets.label(c, label, .left, .{ .fg = t.muted, .bg = t.bg });
        for (self.done, 0..) |done, i| {
            const x = i * c.w / names.len;
            const w = (i + 1) * c.w / names.len - x -| 1;
            c.fill(.{ .x = x, .y = 1, .w = w, .h = 1 }, if (done) '█' else '─', .{ .fg = if (done) glass else t.edge, .bg = t.bg });
        }
    }

    // A week of edits for the selected project, Monday through Sunday.
    fn activity(p: *const Project, c: ui.Canvas, t: Theme, _: bool) void {
        var total: usize = 0;
        for (p.activity) |value| total += value;
        var buf: [24]u8 = undefined;
        const edits = std.fmt.bufPrint(&buf, "{d} edits", .{total}) catch unreachable;
        const muted = ui.Style{ .fg = t.muted, .bg = t.bg };
        ui.widgets.label(c, "Activity · 7 days", .left, muted);
        ui.widgets.label(c, edits, .right, t.normal());
        const peak = std.mem.max(u8, &p.activity);
        if (peak == 0) return;
        const values = c.h >= 6;
        const height = c.h - 2 - @as(usize, @intFromBool(values));
        for (p.activity, 0..) |value, i| {
            const x = i * (c.w + 1) / 7;
            const width = (i + 1) * (c.w + 1) / 7 - x - 1;
            const top = if (value == peak) melon else filter.accent;
            const eighths = (height * 8 * value + peak / 2) / peak;
            const base = c.h - 2;
            if (values) {
                const number = std.fmt.bufPrint(&buf, "{d}", .{value}) catch unreachable;
                ui.widgets.label(c.view(.{ .x = x, .y = base - (eighths + 7) / 8, .w = width, .h = 1 }), number, .center, .{ .fg = top, .bg = t.bg });
            }
            for (0..height) |y| {
                const units = @min(8, eighths -| y * 8);
                if (units == 0) break;
                const color = if (y == (eighths - 1) / 8) top else t.selected;
                c.fill(.{ .x = x, .y = base - y, .w = width, .h = 1 }, 0x2580 + @as(u21, units), .{ .fg = color, .bg = t.bg });
            }
            const day = c.view(.{ .x = x, .y = c.h - 1, .w = width, .h = 1 });
            ui.widgets.label(day, ("MonTueWedThuFriSatSun")[3 * i ..][0..3], .center, muted);
        }
    }

    fn hints(self: *Projects, c: ui.Canvas, t: Theme, _: bool) void {
        const filtered = self.search.query().len != 0;
        const narrow = c.w < 52;
        const hint: []const u8 = if (self.reviewing != null)
            (if (narrow) "←→ Swap  Enter  Esc Cancel" else "←→ Switch  Tab Cycle  Enter Select  Esc Cancel")
        else if (self.search.rejected or self.search.count == 0)
            (if (filtered) "Esc Clear  Ctrl+Q Quit" else "↑↓ Move  Esc Quit")
        else if (self.screen.focused() == .review)
            "Tab Filter  Enter  Q Quit"
        else if (narrow)
            (if (filtered) "↑↓ Move  Enter  Esc Clear" else "↑↓ Move  Enter  Esc Quit")
        else if (filtered)
            "↑↓ Move  Enter Review  Esc Clear  Ctrl+Q Quit"
        else
            "↑↓ Move  Enter Review  Tab Focus  Esc / Ctrl+Q Quit";
        const key = ui.Style{ .fg = filter.accent, .bg = t.selected, .attrs = .{ .bold = true } };
        var parts = std.mem.splitSequence(u8, hint, "  ");
        var x: usize = 0;
        while (parts.next()) |part| {
            const n = std.mem.indexOfScalar(u8, part, ' ') orelse part.len;
            x += c.text(x, 0, part[0..n], key);
            x += c.text(x, 0, part[n..], .{ .fg = t.muted, .bg = t.bg }) + 2;
        }
        if (c.w >= 68 and self.reviewing == null and !filtered and self.screen.focused() == .search)
            ui.widgets.label(c, "Type to filter", .right, .{ .fg = t.muted, .bg = t.bg });
    }

    pub fn draw(self: *Projects, c: ui.Canvas, _: ui.app.Frame) void {
        if (c.w < 30 or c.h < 9) {
            // Suspend interaction without losing the preferred focus or
            // the modal's return target, particularly when Cancel is focused.
            _ = self.screen.invalidate();
            c.clear(ink.normal());
            const hint = if (self.reviewing != null) "Esc cancels review. Resize to 30×14 for details." else "Resize to 30×14 for details. Q to quit.";
            _ = ui.widgets.paragraph(c, hint, .{ .fg = ink.accent, .bg = ink.bg, .attrs = .{ .bold = true } });
            return;
        }

        const wide = c.w >= 60;
        const roomy = wide and c.h >= 17;
        const margin: usize = if (c.w >= 80) 3 else 1;
        const inset: usize = if (c.h >= 24) 2 else if (c.h >= 19) 1 else 0;
        const gap: usize = @intFromBool(c.h >= 17);
        const rows = c.h - 2 * (inset + gap + 1);
        const spacious = rows >= 20;
        const show_next = roomy or (!wide and rows >= 13);
        const selected = self.search.selected();
        const i = selected orelse 0;
        const p = projects[i];
        const percent = if (self.done[i]) 100 else p.percent;
        var count_buf: [32]u8 = undefined;
        var status_buf: [48]u8 = undefined;
        const count = std.fmt.bufPrint(&count_buf, "{d} of {d}{s}", .{ self.search.count, names.len, if (c.w >= 34) @as([]const u8, " projects") else "" }) catch unreachable;
        const status = std.fmt.bufPrint(&status_buf, "{s}  {d}%", .{ if (self.done[i]) "Complete" else p.status, percent }) catch unreachable;

        const queue = V.column(.{}, &.{
            V.text("Projects").muted().fixed(@intFromBool(wide)),
            V.spacer().fixed(@intFromBool(spacious)),
            V.picker(.search).themed(filter),
            V.custom(null, self, summary).fixed(if (roomy) 2 else 0),
        });
        const action = V.button(.review, if (self.done[i]) "Reopen" else "Mark complete").onRelease().disabled(self.search.rejected);
        // Reserve room for the title, owner, status, three lines of notes and the action.
        const reserved: usize = if (spacious) 13 else 10;
        const chart_rows = if (roomy) @min(10, rows - reserved) else 0;
        const title = V.row(.{}, &.{ V.text(p.name).accent(), V.text(p.owner).muted().alignText(.right).fixed(10) });
        const details = if (selected == null) V.text("Esc to clear the filter").muted() else V.column(.{}, &.{
            V.text("Details").muted().fixed(@intFromBool(wide)),
            V.spacer().fixed(@intFromBool(spacious)),
            title.fixed(@intFromBool(wide or c.h >= 11)),
            V.row(.{ .gap = 1 }, &.{
                V.text(status).accent().themed(if (self.done[i]) complete else pending).fixed(17),
                V.progress(@as(f32, @floatFromInt(percent)) / 100).themed(complete),
            }).fixed(1),
            V.spacer().fixed(@intFromBool(show_next)),
            V.text("Next step").muted().fixed(@intFromBool(show_next and !self.done[i])),
            V.paragraph(if (self.done[i]) "All steps completed." else p.next),
            V.custom(null, &p, activity).fixed(chart_rows),
            V.spacer().fixed(@intFromBool(roomy or rows >= 15)),
            action,
        });
        const body = V.row(.{ .gap = if (wide) 2 else @intFromBool(c.h >= 12), .stack_below = 58 }, &.{
            queue.flex(2).padding(0, @intFromBool(spacious and wide)),
            details.flex(3).themed(paper).padding(if (wide) 2 else 1, @intFromBool(spacious)),
        });
        const root = V.column(.{ .gap = gap }, &.{
            V.row(.{}, &.{
                V.custom(null, self, sail).fixed(if (wide) 6 else 0),
                V.text("Project review").accent(),
                V.text(count).muted().alignText(.right).fixed(ui.width(count)),
            }).fixed(1),
            body,
            V.custom(null, self, hints).fixed(1),
        }).padding(margin, inset);
        self.screen.drawModal(self, c, root, if (self.reviewing) |n| .{
            .title = "Update project",
            .height = 6,
            .body = V.column(.{}, &.{
                V.text(projects[n].name).accent(),
                V.text("Changes last until exit.").muted(),
                V.spacer(),
                V.row(.{ .gap = 1 }, &.{
                    V.button(.confirm, if (self.done[n]) "Reopen" else "Complete").onRelease(),
                    V.button(.back, "Cancel").onRelease(),
                }).fixed(1),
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
        if (std.mem.eql(u8, mode, "--help") or std.mem.eql(u8, mode, "-h")) return out.writeAll(usage);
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

test "spatial navigation belongs to the dialog and never wraps from Cancel to Complete" {
    const t = std.testing;
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(t.allocator, &model, 84, 20, .{});
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.press(.right);
    try t.expect(model.screen.focused() == .search);
    _ = screen.press(.enter);
    _ = screen.step(0);
    _ = screen.press(.right);
    try t.expect(model.screen.focused() == .back);
    try screen.resize(30, 9);
    _ = screen.step(0);
    _ = screen.press(.left);
    try t.expect(model.screen.focused() == .confirm);
    _ = screen.press(.right);
    _ = screen.press(.right);
    _ = screen.press(.enter);
    _ = screen.step(0);
    try t.expect(model.reviewing == null and !model.done[0] and model.screen.focused() == .search);
}

test "search, review, cancel, and confirm in a narrow window" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 80, 22, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("In review  85%");
    try screen.expectContains("38 edits");
    screen.paste("invoice");
    _ = screen.step(0);
    try screen.expectContains("1 of 6 projects");
    try screen.expectContains("36 edits");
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
    try screen.resize(84, 20);
    _ = screen.step(0);
    try screen.expectContains("1 of 6 complete");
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
    _ = screen.dispatch(.{ .mouse = .{ .x = 6, .y = 6, .kind = .press, .button = .left } });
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
    try std.testing.expect(screen.dispatch(.{ .key = .{ .code = .char, .cp = 'Q' } }) == .redraw);
    try std.testing.expectEqualStrings("日本Q", model.search.query());
    try std.testing.expect(screen.dispatch(.{ .key = .{ .code = .char, .cp = 'q', .mods = .{ .ctrl = true } } }) == .quit);
}

test "Q stays bound to quit when the review button has focus" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 80, 22, .{});
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.press(.tab);
    _ = screen.step(0);
    try std.testing.expect(model.screen.focused() == .review);
    try screen.expectContains("Q Quit");
    try std.testing.expect(screen.dispatch(.{ .key = .{ .code = .char, .cp = 'Q' } }) == .quit);
}

test "every project keeps its full next step and review action across layout changes" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 30, 9, .{});
    defer screen.deinit();
    for ([_]usize{ 30, 59, 60, 84 }) |w| {
        for (9..28) |h| {
            try screen.resize(w, h);
            for (projects) |p| {
                _ = screen.step(0);
                try screen.expectContains(p.name);
                try screen.expectContains(p.next[std.mem.lastIndexOfScalar(u8, p.next, ' ').? + 1 ..]);
                try screen.expectContains("Mark complete");
                _ = screen.press(.down);
            }
            model.search.reset();
        }
    }
}

test "Review and picker Enter both refuse a click on a previous result until redraw" {
    const t = std.testing;
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(t.allocator, &model, 80, 22, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const q = model.screen.bounds(.search).?;
    screen.paste("invoic");
    screen.click(q.x + 2, q.y + 2);
    screen.feed("\r\t\r");
    try t.expect(model.reviewing == null and model.search.selected() == 3);
    try t.expect(model.screen.focused() == .review and model.search.confirmable() == null);
    _ = screen.step(0);
    _ = screen.press(.enter);
    try t.expect(model.reviewing == 3);
}

test "a tiny window suspends review, preserves Cancel focus and still allows Escape" {
    const t = std.testing;
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(t.allocator, &model, 80, 22, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("invoic\t\r");
    _ = screen.step(0);
    _ = screen.press(.tab);
    try t.expect(model.screen.focused() == .back);
    try screen.resize(20, 6);
    _ = screen.step(0);
    try screen.expectContains("Esc cancels review");
    try t.expect(model.screen.focused() == null);
    screen.feed("\r\t\r");
    try t.expect(model.reviewing == 3 and !model.done[3]);
    try screen.resize(80, 22);
    _ = screen.step(0);
    try t.expect(model.screen.focused() == .back);
    try screen.resize(1, 1);
    _ = screen.step(0);
    _ = screen.press(.escape);
    try t.expect(model.reviewing == null and !model.done[3]);
    try screen.resize(80, 22);
    _ = screen.step(0);
    try t.expect(model.screen.focused() == .review and model.search.selected() == 3);
    // Resize before even the first frame of a new modal.
    _ = screen.press(.enter);
    try screen.resize(20, 6);
    _ = screen.step(0);
    _ = screen.press(.escape);
    _ = screen.step(0);
    try screen.expectContains("Resize to 30×14");
    try t.expect(model.reviewing == null and !model.done[3]);
}

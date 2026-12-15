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

const theme = ui.design.preset(.harbor);
// Let the selected row carry the tint. Keep the cursor on the page background.
const system = ui.design.System{ .theme = theme, .styles = .{ .field = .{ .bg = theme.bg } } };
const Footer = ui.hints.Controller(enum { enter, tab, escape, quit });

const Projects = struct {
    screen: V = .{ .system = &system },
    footer: Footer = .{},
    search: ui.Picker,
    done: [names.len]bool = @splat(false),
    reviewing: ?usize = null,

    pub fn event(self: *Projects, ev: ui.input.Event) ui.app.Action {
        const bar = self.footer.handle(ev);
        if (bar.activated) |command| return switch (command) {
            .quit => .quit,
            .enter => self.dispatch(.{ .key = .{ .code = .enter } }),
            .tab => self.dispatch(.{ .key = .{ .code = .tab } }),
            .escape => self.dispatch(.{ .key = .{ .code = .escape } }),
        };
        if (bar.consumed) return .redraw;
        const result = self.dispatch(ev);
        return if (result == .ignore and bar.redraw) .redraw else result;
    }

    fn dispatch(self: *Projects, ev: ui.input.Event) ui.app.Action {
        if (ev == .key) {
            const k = ev.key;
            if (k.isCtrl('q')) return .quit;
            // Q remains a letter while the filter owns the keyboard.
            if (self.screen.focused() != .search and k.code == .char and k.cp == 'Q' and !k.mods.alt and !k.mods.ctrl) return .quit;
        }
        // A second key in this read may still see the previous controls.
        if (ev != .focus and self.screen.focused() != null and self.screen.modalActive() != (self.reviewing != null)) return .redraw;
        const editing = self.editingFilter();
        const focus = self.screen.focused();
        const r = self.screen.handle(self, ev);
        // An old click on "Esc Clear" must never become "Esc Quit".
        if (editing != self.editingFilter()) self.footer.invalidate();
        if (self.reviewing) |index| {
            const moved = self.screen.moveFocusForEvent(ev);
            // A pressed Enter hint belongs to the action it named.
            if (focus != self.screen.focused()) self.footer.invalidate();
            if (moved) return .redraw;
            if (r.activated == .confirm) self.done[index] = !self.done[index];
            if (r.cancelled or r.activated == .confirm or r.activated == .back) {
                self.reviewing = null;
                self.footer.invalidate();
                return .redraw;
            }
        } else if (r.cancelled) {
            if (self.search.query().len == 0 and !self.search.rejected) return .quit;
            self.search.reset();
            _ = self.screen.focusForEvent(ev, .search);
            self.footer.invalidate();
            return .redraw;
        } else if (r.activated == .search or r.activated == .review) {
            // Both the button and Enter validate the same visible choice.
            self.reviewing = self.search.confirmable();
            self.footer.invalidate();
        }
        return r.action;
    }

    // Reserve the percentage before fitting the status in terminal cells.
    fn progress(p: *const Project, c: ui.Canvas, _: ui.widgets.Theme, _: bool) void {
        const ink = system.style(.accent, .{});
        var buf: [6]u8 = undefined; // Two spaces, a u8 and '%'.
        const suffix = std.fmt.bufPrint(&buf, "  {d}%", .{p.percent}) catch unreachable;
        // Never turn "100%" into a misleading "0%" in a tiny view.
        if (c.w < suffix.len - 2) {
            c.put(0, 0, '…', ink);
            return;
        }
        const room = c.w -| suffix.len;
        const label = ui.widgets.fitLabel(p.status, room, .left);
        var x = c.text(0, 0, label.text, ink);
        if (label.clipped and x < room) {
            c.put(x, 0, '…', ink);
            x += 1;
        }
        _ = c.text(x, 0, suffix[suffix.len -| c.w..], ink);
    }

    // A week of edits for the selected project, Monday through Sunday.
    fn activity(p: *const Project, c: ui.Canvas, t: ui.widgets.Theme, _: bool) void {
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
            const top = if (value == peak) t.accent else t.muted;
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

    fn editingFilter(self: *const Projects) bool {
        return self.search.query().len != 0 or self.search.rejected;
    }

    fn hints(self: *Projects, c: ui.Canvas) void {
        const editing = self.editingFilter();
        const button = self.screen.focused() == .review;
        const action = Footer.Action;
        const quit = action{ .id = .quit, .key = if (button) "Q" else "Ctrl+Q", .label = "Quit", .priority = 1 };
        const leave = action{ .id = .escape, .key = "Esc", .label = if (editing) "Clear" else "Quit", .priority = 3 };
        const enter = action{ .id = .enter, .key = "Enter", .label = "Review", .priority = 4 };
        const move = action{ .key = "↑↓", .label = "Move" };
        const next = action{ .id = .tab, .key = "Tab", .label = if (button) "Filter" else "Focus" };
        const can_review = !self.search.rejected and self.search.count != 0;
        const actions: []const action = if (self.reviewing) |index| &.{
            .{ .key = "←→", .label = "Switch", .compact = "Move" },
            .{ .id = .enter, .key = "Enter", .label = if (self.screen.focused() == .back) "Cancel" else if (self.done[index]) "Reopen" else "Complete", .priority = 2 },
            .{ .id = .escape, .key = "Esc", .label = "Cancel", .priority = 3 },
        } else if (!can_review) &.{ leave, quit } else if (button)
            &.{ enter, next, if (editing) leave else quit }
        else if (editing)
            &.{ enter, if (self.search.count > 1) move else next, leave, quit }
        else
            &.{ enter, move, next, leave };
        _ = self.footer.draw(c, actions, .{
            .theme = system.theme,
            .primary = if (self.reviewing == null and can_review) 0 else null,
            .keep_gap = true,
            .trailing = if (self.reviewing == null and editing and can_review and !button) 2 else actions.len - 1,
        }) catch unreachable;
    }

    pub fn draw(self: *Projects, c: ui.Canvas, _: ui.app.Frame) void {
        if (c.w < 30 or c.h < (if (c.w < 36) @as(usize, 9) else 8)) {
            // Suspend the dialog without losing the current or return focus.
            _ = self.screen.invalidate();
            self.footer.invalidate();
            c.clear(system.style(.body, .{}));
            const hint = if (self.reviewing != null) "Esc cancels review. Resize to 30×9." else "Resize to 30×9. Ctrl+Q quits.";
            _ = ui.widgets.paragraph(c, hint, system.style(.title, .{}));
            return;
        }

        const wide = c.w >= 60;
        const inset = system.inset(c.w);
        const gap: usize = @intFromBool(wide and c.h >= 17);
        const rows = c.h - 2 - 2 * gap;
        const lines: usize = if (c.w < 36) 3 else 2;
        // In a stack, reserve the whole task and a single action row first.
        const results = @min(names.len + 1, rows - lines - 2);
        const spare = rows - results - lines - 2;
        const show_next = if (wide) rows >= 9 else spare >= 2;
        const chart_rows = if (wide and c.h >= 17) @min(8, rows - 9) else 0;
        const selected = self.search.selected();
        const i = selected orelse 0;
        const p = &projects[i];
        const done = self.done[i];
        var completed: usize = 0;
        for (self.done) |value| completed += @intFromBool(value);
        var count_buf: [32]u8 = undefined;
        var total_buf: [48]u8 = undefined;
        const count = if (selected != null) std.fmt.bufPrint(&count_buf, "{d}/{d}", .{ self.search.selection.index + 1, self.search.count }) catch unreachable else "";
        const total = std.fmt.bufPrint(&total_buf, "{d} of {d} complete", .{ completed, names.len }) catch unreachable;

        const header = V.row(.{}, &.{
            V.text("Project review").semantic(.title),
            V.text(count).muted().alignText(.right).fixed(ui.width(count)),
        });
        const queue = V.column(.{}, &.{
            V.picker(.search),
            V.text(total).muted().fixed(@intFromBool(wide and rows >= 9)),
        });
        const review_label: []const u8 = if (wide)
            (if (done) "Reopen" else "Mark complete")
        else
            (if (done) "Reopen…" else "Mark complete…");
        const state = if (done) V.text("Complete  100%").semantic(.success) else V.custom(null, p, progress);
        const details = if (selected == null) V.spacer() else V.column(.{}, &.{
            V.spacer().fixed(@intFromBool(!wide and spare >= 1)),
            V.row(.{ .gap = 1 }, &.{
                if (wide) V.text(p.name).semantic(.title) else state,
                V.text(p.owner).muted().alignText(.right).fixed(10),
            }).fixed(1),
            state.fixed(@intFromBool(wide)),
            V.spacer().fixed(@intFromBool(wide and show_next)),
            V.text("Next step").muted().fixed(@intFromBool(show_next and !done)),
            V.paragraph(if (done) "All steps completed." else p.next).fixed(lines),
            V.spacer().fixed(@intFromBool(chart_rows > 0)),
            V.custom(null, p, activity).fixed(chart_rows),
            V.spacer(),
            if (self.reviewing != null)
                V.spacer().fixed(1)
            else if (self.search.rejected)
                V.text("Edit filter to review").semantic(.warning).alignText(.center)
            else
                V.button(.review, review_label).onRelease(),
        });
        const body = if (wide)
            V.row(.{ .gap = 3 }, &.{ queue.fixed((c.w - 2 * inset) * 2 / 5), details })
        else
            V.column(.{}, &.{ queue.fixed(results), details });
        const root = V.column(.{ .gap = gap }, &.{ header.fixed(1), body, V.spacer().fixed(1) }).padding(inset, 0);
        self.screen.drawModal(self, c, root, if (self.reviewing) |n| .{
            .title = if (self.done[n]) "Reopen project?" else "Mark complete?",
            .height = 6,
            .body = V.column(.{}, &.{
                V.text(projects[n].name).semantic(.title),
                V.text("Changes last until exit.").muted(),
                V.spacer(),
                V.row(.{ .gap = 1 }, &.{
                    V.button(.confirm, if (self.done[n]) "Reopen" else "Complete").onRelease(),
                    V.button(.back, "Cancel").onRelease(),
                }).fixed(1),
            }).padding(1, 0),
        } else null);
        self.hints(c.view(.{ .x = inset, .y = c.h - 1, .w = c.w - 2 * inset, .h = 1 }));
    }
};

/// Construct the same model for an interactive session or a scripted replay.
/// The caller keeps storage at a stable address for the model's lifetime.
pub fn init(storage: *Storage) !Projects {
    return .{ .search = try storage.init(&names) };
}

const usage = "usage: {s} [--snapshot | --svg] [columns rows]\n";

fn invalidUsage(command: []const u8) noreturn {
    ui.terminal.printUtf8(std.io.getStdErr(), usage, .{command}) catch {};
    std.process.exit(1);
}

pub fn main() !void {
    var storage: Storage = undefined;
    var model = try init(&storage);
    const allocator = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    const command = ui.terminal.commandName(args.next(), "projects");
    if (args.next()) |mode| {
        const out = std.io.getStdOut();
        if (std.mem.eql(u8, mode, "--help") or std.mem.eql(u8, mode, "-h")) return ui.terminal.printUtf8(out, usage, .{command});
        const svg = std.mem.eql(u8, mode, "--svg");
        const cols = args.next();
        const rows = args.next();
        if ((!svg and !std.mem.eql(u8, mode, "--snapshot")) or
            (cols == null) != (rows == null) or args.next() != null)
        {
            invalidUsage(command);
        }
        const w = std.fmt.parseUnsigned(usize, cols orelse "84", 10) catch invalidUsage(command);
        const h = std.fmt.parseUnsigned(usize, rows orelse "20", 10) catch invalidUsage(command);
        var screen = ui.testing.init(allocator, &model, w, h, .{}) catch |err| switch (err) {
            error.InvalidSize => invalidUsage(command),
            else => return err,
        };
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
    try ui.run(allocator, &model, .{ .focused_input = true, .terminal = .{ .standalone = true, .mouse = true } });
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
    try screen.expectContains("1/1");
    try screen.expectContains("36 edits");
    try screen.expectContains("In progress  50%");
    try screen.resize(38, 17);
    _ = screen.step(0);
    try screen.expectContains("Invoice export");
    try screen.expectContains("In progress  50%");
    _ = screen.press(.enter);
    _ = screen.step(0);
    try screen.expectContains("Mark complete?");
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
    try screen.expectContains("1/6");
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
    const picker = model.screen.bounds(.search).?;
    screen.click(picker.x + 2, picker.y + 2);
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
    try screen.expectContains("Resize to 30×9");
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

// A task without word separators can wrap between any two glyphs.
fn taskEnding(text: []const u8) []const u8 {
    const end = std.mem.trimRight(u8, text, " ");
    return if (std.mem.lastIndexOfScalar(u8, end, ' ')) |i| end[i + 1 ..] else end[ui.unicode.previous(end)..];
}

test "translated project data keeps the percentage and accepts a task without spaces" {
    try std.testing.expectEqualStrings("る", taskEnding("リリース前に最新の更新手順を確認する"));
    var item = projects[0];
    item.status = "カ\u{3099}イドの最終確認をチームに依頼中です";
    item.percent = 100;
    var grid = try ui.Grid.init(std.testing.allocator, 48, 1);
    defer grid.deinit();
    const c = grid.canvas();
    Projects.progress(&item, c, theme, false);
    try std.testing.expectEqual('カ', c.get(0, 0).cp);
    try std.testing.expectEqual(0x3099, c.get(0, 0).tail.a);
    try std.testing.expectEqual('%', c.get(ui.width(item.status) + 5, 0).cp);

    const narrow = c.view(.{ .w = 17, .h = 1 });
    Projects.progress(&item, narrow, theme, false);
    try std.testing.expectEqual('…', narrow.get(10, 0).cp);
    for ("  100%", 11..) |ch, x| try std.testing.expectEqual(ch, narrow.get(x, 0).cp);
    c.clear(.{});
    Projects.progress(&item, c.view(.{ .w = 3, .h = 1 }), theme, false);
    try std.testing.expectEqual('…', c.get(0, 0).cp);
    try std.testing.expectEqual(' ', c.get(1, 0).cp);
}

test "every project keeps its full next step and review action across layout changes" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 30, 9, .{});
    defer screen.deinit();
    for ([_]usize{ 30, 35, 36, 37, 48, 56, 59, 60, 61, 84 }) |w| {
        const min_height: usize = if (w < 36) 9 else 8;
        for (min_height..28) |h| {
            try screen.resize(w, h);
            for (projects) |p| {
                _ = screen.step(0);
                try screen.expectContains(p.name);
                try screen.expectContains(taskEnding(p.next));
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
    try screen.expectContains("Resize to 30×9");
    try t.expect(model.reviewing == null and !model.done[3]);
}

test "a narrow review can be opened and cancelled from the visible hints" {
    const t = std.testing;
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(t.allocator, &model, 36, 8, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    const result = model.screen.bounds(.search).?;
    try t.expectEqual(@as(usize, 2), result.h);
    const canvas = screen.renderer.grid.canvas();
    try t.expect(canvas.get(result.x, result.y).style.attrs.reverse);
    try t.expectEqual(theme.bg, canvas.get(result.x + 2, result.y).style.bg);
    try t.expectEqual(theme.selected, canvas.get(result.x + 2, result.y + 1).style.bg);
    _ = screen.dispatch(.{ .mouse = .{ .x = result.x, .y = result.y + 1, .kind = .press, .button = .wheel_down } });
    _ = screen.step(0);
    try screen.expectContains("4/6");
    try screen.expectContains("Invoice export");
    _ = screen.dispatch(.{ .mouse = .{ .x = result.x, .y = result.y + 1, .kind = .press, .button = .wheel_up } });
    _ = screen.step(0);
    try screen.expectContains("1/6");
    _ = screen.press(.down);
    _ = screen.step(0);
    try screen.expectContains("2/6");
    try screen.expectContains("Mobile checkout");
    try screen.clickId(&model.footer, .enter);
    _ = screen.step(0);
    try screen.expectContains("Mark complete?");
    try t.expect(model.reviewing == 1 and model.screen.focused() == .confirm);
    _ = screen.dispatch(.{ .focus = false });
    screen.feed("\t\r");
    _ = screen.dispatch(.{ .focus = true });
    _ = screen.step(0);
    try t.expect(model.reviewing == 1 and model.screen.focused() == .confirm);
    try screen.clickId(&model.footer, .escape);
    _ = screen.step(0);
    try t.expect(model.reviewing == null and !model.done[1] and model.search.selected() == 1);
    try screen.clickId(&model.screen, .review);
    _ = screen.step(0);
    try screen.clickId(&model.screen, .confirm);
    _ = screen.step(0);
    try screen.expectContains("All steps completed.");
    try t.expect(model.done[1] and model.screen.focused() == .review);
    try screen.clickId(&model.footer, .enter);
    _ = screen.step(0);
    try screen.expectContains("Reopen project?");
    _ = screen.press(.enter);
    _ = screen.step(0);
    try t.expect(!model.done[1] and model.search.selected() == 1);
    try screen.expectContains("Testing  70%");
}

test "a click on Esc Clear cannot quit after a batched Backspace" {
    const t = std.testing;
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(t.allocator, &model, 56, 16, .{});
    defer screen.deinit();
    _ = screen.step(0);
    for (names) |name| try screen.expectContains(name);
    screen.feed("Q");
    _ = screen.step(0);
    try screen.expectContains("No matches");
    try t.expect(model.screen.bounds(.review) == null and model.footer.bounds(.enter) == null);
    const clear = model.footer.bounds(.escape).?;
    _ = screen.press(.backspace);
    screen.click(clear.x, clear.y);
    _ = screen.step(0);
    try t.expect(!screen.finished());
    try screen.expectContains("1/6");
    screen.paste("bad\ninput");
    _ = screen.step(0);
    try screen.expectContains("Edit filter to review");
    try t.expect(model.search.rejected and model.search.query().len == 0);
    try t.expectError(error.ControlUnavailable, screen.clickId(&model.screen, .review));
    try screen.clickId(&model.footer, .escape);
    _ = screen.step(0);
    try t.expect(!screen.finished() and !model.search.rejected);
    try screen.expectContains("Mark complete");
    screen.paste("invoice");
    _ = screen.step(0);
    try screen.expectContains("Tab Focus");
    try screen.clickId(&model.footer, .tab);
    _ = screen.step(0);
    try t.expect(model.screen.focused() == .review and model.search.selected() == 3);
    try screen.clickId(&model.footer, .escape);
    _ = screen.step(0);
    try t.expect(model.screen.focused() == .search and model.search.query().len == 0);
    try screen.clickId(&model.footer, .escape);
    try t.expect(screen.finished());
}

test "compact review signals a second step for both project changes" {
    const t = std.testing;
    var storage: Storage = undefined;
    var model = try init(&storage);
    var s = try ui.testing.init(t.allocator, &model, 30, 9, .{ .mode = .mono });
    defer s.deinit();
    for ([_]bool{ false, true }) |done| {
        _ = s.step(0);
        try s.expectContains(if (done) "Reopen…" else "Mark complete…");
        try s.clickId(&model.screen, .review);
        _ = s.step(0);
        try t.expect(model.done[0] == done);
        try s.expectContains(if (done) "Enter Reopen" else "Enter Complete");
        try s.expectContains("Esc Cancel");
        try s.clickId(&model.footer, .enter);
        try t.expect(model.done[0] != done);
    }
}

test "a held Enter Cancel hint cannot complete a project after moving left" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var s = try ui.testing.init(std.testing.allocator, &model, 30, 9, .{});
    defer s.deinit();
    _ = s.step(0);
    _ = s.press(.enter);
    _ = s.step(0);
    _ = s.press(.right);
    _ = s.step(0);
    try s.expectContains("Enter Cancel");
    const hit = model.footer.bounds(.enter).?;
    _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = hit.x, .y = hit.y } });
    _ = s.press(.left);
    _ = s.step(0);
    try s.expectContains("Enter Complete");
    _ = s.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = hit.x, .y = hit.y } });
    try std.testing.expect(model.reviewing == 0 and !model.done[0]);
}

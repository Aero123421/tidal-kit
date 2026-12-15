//! Read a finite, uncolored patch from stdin. Patch paths are never opened.
const std = @import("std");
const ui = @import("tidal");
const chrome = @import("review/chrome.zig");
const Pick = @import("changes_pick.zig");

const sample =
    \\diff --git a/src/prompt.zig b/src/prompt.zig
    \\--- a/src/prompt.zig
    \\+++ b/src/prompt.zig
    \\@@ -3,3 +3,4 @@
    \\ const title = "海辺";
    \\-const prompt = "Start";
    \\+const prompt = "Open a project";
    \\+const hint = "Enter to continue";
    \\ const width = 32;
    \\@@ -20 +21 @@ fn draw() void {
    \\-    show(prompt);
    \\+    showWithHint(prompt, hint);
    \\diff --git a/docs/example.txt b/docs/example.txt
    \\new file mode 100644
    \\--- /dev/null
    \\+++ b/docs/example.txt
    \\@@ -0,0 +1 @@
    \\+Open a project  •  Enter to continue
;

const Model = struct {
    const Footer = ui.hints.Controller(enum { reset, layout, other, pick, quit });
    view: ui.diff.View,
    footer: Footer = .{},
    painted_row: ?usize = null,
    focused: bool = true,
    pick: ?Pick = null,

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
        const bar = self.footer.handle(ev);
        if (ev == .focus) {
            self.focused = ev.focus;
            if (self.pick) |*p| p.ready = null;
            return .redraw;
        }
        if (!self.focused) return if (bar.redraw) .redraw else .ignore;
        if (bar.activated) |action| {
            if (action == .pick) return self.dispatch(.{ .key = .{ .code = .enter } });
            if (action == .other and self.painted_row != self.view.selectedRow()) return .redraw;
            return self.dispatch(.{ .key = .{
                .code = .char,
                .cp = switch (action) {
                    .reset => '0',
                    .layout => 's',
                    .other => 't',
                    .pick => unreachable,
                    .quit => 'q',
                },
            } });
        }
        if (bar.consumed) return .redraw;
        const result = self.dispatch(ev);
        return if (result == .ignore and bar.redraw) .redraw else result;
    }

    fn dispatch(self: *Model, ev: ui.input.Event) ui.app.Action {
        if (ev == .key) {
            const k = ev.key;
            if (k.code == .escape or (k.code == .char and !k.mods.alt and !k.mods.ctrl and
                (k.cp == 'q' or k.cp == 'Q'))) return .quit;
        }
        if (self.pick) |*p| {
            if (p.suspended) return .ignore;
            if (ev == .key and ev.key.code == .enter and ev.key.activates())
                return p.confirm(&self.view);
        }
        const result = self.navigate(ev);
        if (result == .redraw) {
            if (self.pick) |*p| p.ready = null;
        }
        return result;
    }

    fn navigate(self: *Model, ev: ui.input.Event) ui.app.Action {
        if (ev == .mouse and ev.mouse.kind == .press) {
            const m = ev.mouse;
            switch (m.button) {
                .left => return if (self.view.selectAt(m.x, m.y)) .redraw else .ignore,
                .wheel_up, .wheel_down => {
                    for (0..3) |_| _ = self.view.handle(.{ .key = .{ .code = if (m.button == .wheel_up) .up else .down } });
                    return .redraw;
                },
                else => return .ignore,
            }
        }
        if (ev == .key) {
            const k = ev.key;
            if (k.code == .char and !k.mods.alt and !k.mods.ctrl and k.cp == 's') {
                if (self.view.viewport_width < ui.diff.View.split_min_width) return .ignore;
                self.view.layout = if (self.view.layout == .split) .unified else .split;
                return .redraw;
            }
        }
        return if (self.view.handle(ev)) .redraw else .ignore;
    }

    fn heading(self: *Model, c: ui.Canvas) void {
        const stats = self.view.patch.stats;
        const theme = chrome.theme;
        const bg = chrome.rail;
        c.clear(chrome.ink(theme.fg, bg));
        const split = self.view.layout == .split;
        const mode: []const u8 = if (split and c.w >= ui.diff.View.split_min_width)
            "Split   Old │ New"
        else if (split and c.w >= 54)
            "Unified (narrow)"
        else
            "Unified";
        const start: usize = @intFromBool(c.w > 1);
        var x = start + c.text(start, 0, "Changes", chrome.bold(theme.accent, bg)) + 2;
        var right = c.w -| 1;
        if (x + ui.width(mode) <= right) {
            right -= ui.width(mode);
            if (split and c.w >= ui.diff.View.split_min_width) {
                _ = c.text(right, 0, "Split", chrome.bold(theme.fg, bg));
                _ = c.text(right + 8, 0, "Old", chrome.ink(chrome.palette.removed, bg));
                c.put(right + 12, 0, '│', chrome.ink(theme.muted, bg));
                _ = c.text(right + 14, 0, "New", chrome.ink(chrome.palette.added, bg));
            } else _ = c.text(right, 0, mode, chrome.bold(theme.fg, bg));
            right -|= 2;
        }
        const totals = chrome.Counts{ .added = stats.additions, .removed = stats.deletions };
        const count = totals.width();
        if (x + count > right) return;
        totals.draw(chrome.part(c, x, count), bg);
        x += count + 2;
        var buf: [80]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d} file{s}   {d} hunk{s}", .{
            stats.files, if (stats.files == 1) "" else "s", stats.hunks, if (stats.hunks == 1) "" else "s",
        }) catch unreachable;
        if (x + text.len + 12 <= right) {
            totals.bar(chrome.part(c, x, 10), bg);
            x += 12;
        }
        if (x + text.len <= right) _ = c.text(x, 0, text, chrome.ink(0xb8c3dc, bg));
    }

    pub fn draw(self: *Model, c: ui.Canvas, frame: ui.app.Frame) void {
        const header: usize = @intFromBool(c.h >= 5);
        const footer: usize = @intFromBool(c.h >= 2);
        if (self.pick) |*p| {
            if (!p.fits(c)) {
                self.painted_row = null;
                self.view.invalidatePointer();
                return self.footer.invalidate();
            }
        } else if (header != 0) self.heading(chrome.line(c, 0));
        self.view.draw(c.view(.{ .y = header, .w = c.w, .h = c.h - header - footer }), chrome.palette);
        self.focused = frame.focused;
        if (self.pick) |*p| p.heading(chrome.line(c, 0), &self.view, frame.focused);
        const row = self.view.selectedRow();
        // Consecutive replacements can have identical button labels.
        // Retire holds and partial mouse input when the target row changes.
        if (self.painted_row != row) self.footer.invalidate();
        self.painted_row = row;
        if (footer == 0) return self.footer.invalidate();
        self.shortcuts(chrome.line(c, c.h - 1), frame.mode == .mono);
    }

    fn shortcuts(self: *Model, bar: ui.Canvas, mono: bool) void {
        const Action = Footer.Action;
        const hunk = Action{ .key = "n/p", .label = "Hunk", .priority = 1 };
        const move = Action{ .key = "↑↓", .label = "Move", .priority = 3 };
        const reset = Action{ .id = .reset, .key = "0", .label = "Reset", .priority = 3 };
        const pan = Action{ .key = "←→", .label = "Pan", .priority = 2 };
        const quit = Action{ .id = .quit, .key = "q", .label = if (bar.w < 6) "" else "Quit", .priority = 4 };
        const layout = Action{ .id = .layout, .key = "s", .label = if (self.view.split_active) "Unified" else "Split" };
        const page = Action{ .key = "PgUp/PgDn", .label = "Page" };
        // Keep the shorter shortcut visible while making room for Page.
        const ends = Action{ .key = "g/G", .label = "Ends", .priority = 1 };
        const movement = if (self.view.offset == 0) move else reset;
        const side = self.view.pairedSide();
        const other = Action{
            .id = .other,
            .key = if (side == null) "" else "t",
            .label = if (side == .old) "New" else "Old",
            .priority = 3,
        };
        const pick = Action{
            .id = .pick,
            .key = if (self.pick != null and self.pick.?.ready != null) "Enter" else "",
            .label = "Pick",
            .priority = 5,
        };
        // Keep Move (or Reset) ahead of Pan even one cell below its minimum.
        const actions: []const Action = if (self.pick != null and bar.w >= ui.diff.View.split_min_width)
            &.{ hunk, movement, pan, layout, other, ends, page, pick, quit }
        else if (self.pick != null)
            &.{ hunk, movement, pan, page, ends, pick, quit }
        else if (bar.w < 15)
            &.{ movement, quit }
        else if (bar.w < ui.diff.View.split_min_width)
            &.{ hunk, movement, pan, page, ends, quit }
        else if (side != null and bar.w < 79)
            // Use the last hint slot until both Ends and the new target fit.
            &.{ hunk, movement, pan, layout, page, other, quit }
        else
            &.{ hunk, movement, pan, layout, page, ends, other, quit };

        const surface = chrome.ink(chrome.theme.muted, chrome.rail);
        bar.clear(surface);
        // Add outer margins only after all four core hints fit in 33 cells.
        const margin: usize = @intFromBool(bar.w >= 35);
        _ = self.footer.draw(chrome.part(bar, margin, bar.w - 2 * margin), actions, .{
            .theme = chrome.theme,
            .surface = surface,
            .key = chrome.bold(if (mono) chrome.theme.fg else chrome.blue, chrome.rail),
            .label = chrome.ink(0xb8c3dc, chrome.rail),
            .keep_gap = true,
            .trailing = if (bar.w >= 6) actions.len - 1 else null,
        }) catch unreachable;
    }
};

const usage =
    \\usage: changes [--sample] [--split] [--once | --pick | --snapshot | --svg] [--width COLS] [--height ROWS]
    \\       git diff --no-color | changes --split
    \\       git diff --no-color | changes --split --pick > line.json
    \\  --once      Print a summary
    \\  --pick      Select a source line on the controlling terminal (32 × 6 or larger).
    \\              Enter writes one JSON record with the full text after exit.
    \\              Esc or q cancels without output. Do not trust patch paths.
    \\              A patch without source lines also writes nothing.
    \\  --snapshot  Print a plain text preview
    \\  --svg       Export the preview as a standalone SVG
    \\  --width     Set the column count for --snapshot or --svg (default 96)
    \\  --height    Set the row count for --snapshot or --svg (default 16)
    \\At 72 columns or wider, press s to switch between unified and split views.
    \\In a split replacement, press t to switch sides. Arrows move and pan.
    \\
;

fn dimension(value: ?[]const u8) !usize {
    const n = std.fmt.parseUnsigned(usize, value orelse return error.Usage, 10) catch return error.Usage;
    if (n == 0 or n > ui.Grid.max_axis) return error.Usage;
    return n;
}

fn review() !void {
    const allocator = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    var demo = false;
    var split = false;
    var width: ?usize = null;
    var height: ?usize = null;
    var output: enum { automatic, once, pick, snapshot, svg } = .automatic;
    const stdout = std.io.getStdOut();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--sample")) {
            demo = true;
        } else if (std.mem.eql(u8, arg, "--split")) {
            split = true;
        } else if (std.mem.eql(u8, arg, "--width") and width == null) {
            width = try dimension(args.next());
        } else if (std.mem.eql(u8, arg, "--height") and height == null) {
            height = try dimension(args.next());
        } else if (std.mem.eql(u8, arg, "--once") and output == .automatic) {
            output = .once;
        } else if (std.mem.eql(u8, arg, "--pick") and output == .automatic) {
            output = .pick;
        } else if (std.mem.eql(u8, arg, "--snapshot") and output == .automatic) {
            output = .snapshot;
        } else if (std.mem.eql(u8, arg, "--svg") and output == .automatic) {
            output = .svg;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return stdout.writeAll(usage);
        } else return error.Usage;
    }

    if ((width != null or height != null) and output != .snapshot and output != .svg) return error.Usage;
    const cols = width orelse 96;
    const rows = height orelse 16;
    if (cols > ui.Grid.max_cells / rows) return error.Usage;
    const stdin = std.io.getStdIn();
    if (!demo and stdin.isTty()) return error.Usage;
    const limits = ui.diff.Limits{};
    const buffer = if (demo) null else try allocator.alloc(u8, limits.max_bytes + 1);
    defer if (buffer) |buf| allocator.free(buf);
    const bytes = if (buffer) |buf| buf[0..try stdin.readAll(buf)] else sample;
    var patch = try ui.diff.Patch.parse(allocator, bytes, limits);
    defer patch.deinit();

    if (output == .snapshot or output == .svg) {
        var app = Model{ .view = try patch.splitView() };
        if (!split) app.view.layout = .unified;
        var screen = try ui.testing.init(allocator, &app, cols, rows, .{});
        defer screen.deinit();
        _ = screen.step(0);
        if (output == .svg) {
            var out = std.io.bufferedWriter(stdout.writer());
            try screen.writeSvg(out.writer());
            return out.flush();
        }
        const text = try screen.text(allocator);
        defer allocator.free(text);
        return ui.terminal.writeUtf8(stdout, text);
    }
    const picking = output == .pick;
    if (picking) {
        // Empty ranges may still leave headers and notes in patch.rows.
        for (patch.rows) |row| {
            if (row.old != 0 or row.new != 0) break;
        } else return;
    }
    if (!picking and (output == .once or !stdout.isTty() or patch.rows.len == 0)) {
        const s = patch.stats;
        return stdout.writer().print("files={d} hunks={d} additions={d} deletions={d}\n", .{ s.files, s.hunks, s.additions, s.deletions });
    }
    var model = Model{ .view = try patch.splitView() };
    if (!split) model.view.layout = .unified;
    if (picking) model.pick = .{};
    try ui.run(allocator, &model, .{ .focused_input = true, .terminal = .{
        .controlling_tty = picking or !stdin.isTty(),
        .mouse = true,
        .standalone = true,
        .focus = true,
        .quit_during_output = true,
    } });
    if (model.pick) |p| {
        var out = std.io.bufferedWriter(stdout.writer());
        try p.write(&patch, out.writer());
        try out.flush();
    }
}

pub fn main() u8 {
    review() catch |err| {
        if (err == error.Usage) {
            std.debug.print("{s}", .{usage});
        } else {
            const message = switch (@as(anyerror, err)) {
                error.PatchTooLarge => "input exceeds 8 MiB",
                error.TooManyRows => "more than 100000 review rows",
                error.TooManyHunks => "more than 10000 hunks",
                error.InvalidUtf8 => "expected UTF-8 input",
                error.NoTextHunks => "no unified text hunks found (use --no-color)",
                error.BadHunk, error.IncompleteHunk, error.ExcessChanges => "invalid unified hunk or line counts",
                error.NotATerminal, error.NotForeground => "use --once without a foreground terminal",
                else => @errorName(err),
            };
            std.debug.print("changes: {s}\n", .{message});
        }
        return 1;
    };
    return 0;
}

test "sample totals and compact layout" {
    var patch = try ui.diff.Patch.parse(std.testing.allocator, sample, .{});
    defer patch.deinit();
    try std.testing.expectEqual(ui.diff.Stats{ .files = 2, .hunks = 3, .additions = 4, .deletions = 2 }, patch.stats);
    var model = Model{ .view = .{ .patch = &patch } };
    var grid = try ui.Grid.init(std.testing.allocator, 80, 16);
    defer grid.deinit();
    const c = grid.canvas();
    for (0..17) |h| model.draw(c.view(.{ .w = h * 5, .h = h }), .{ .seconds = 0, .focused = true, .last = .{} });
    try std.testing.expectEqual('C', c.get(1, 0).cp);
    try std.testing.expectEqual(ui.app.Action.quit, model.event(.{ .key = .{ .code = .escape } }));
}

test "new-side selection survives switching layouts and resizing" {
    const t = std.testing;
    var patch = try ui.diff.Patch.parse(t.allocator, sample, .{});
    defer patch.deinit();
    var model = Model{ .view = try patch.splitView() };
    var screen = try ui.testing.init(t.allocator, &model, 96, 16, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("Split   Old │ New");
    screen.click(76, 4);
    try t.expectEqual(@as(?usize, 3), model.view.selectedRow());
    screen.click(21, 4);
    try t.expectEqual(@as(?usize, 2), model.view.selectedRow());
    const chart = model.view.overview_rect;
    screen.click(chart.x + chart.w - 1, chart.y);
    try t.expectEqual(@as(?usize, patch.hunks[2].row), model.view.selectedRow());
    screen.click(chart.x, chart.y);
    screen.feed("s");
    _ = screen.step(0);
    try screen.expectContains("Unified");
    screen.feed("jjj");
    _ = screen.step(0);
    try t.expectEqual(@as(?usize, 3), model.view.selectedRow());
    screen.feed("s");
    _ = screen.step(0);
    try t.expect(model.view.split_active);
    try screen.resize(60, 8);
    _ = screen.step(0);
    try screen.expectContains("Unified (narrow)");
    try t.expectEqual(@as(?usize, 3), model.view.selectedRow());
    try screen.resize(16, 4);
    _ = screen.step(0);
    try screen.expectContains("↑↓ Move   q Quit");
    try screen.expectContains(">  4 + const");
    try screen.resize(4, 2);
    _ = screen.step(0);
    try t.expectEqual('+', screen.renderer.canvas().get(0, 0).cp);
    try t.expectEqual('q', screen.renderer.canvas().get(0, 1).cp);
    try screen.resize(96, 12);
    _ = screen.step(0);
    try t.expect(model.view.split_active);
    try t.expectEqual(@as(?usize, 3), model.view.selectedRow());
}

test "narrow pan, reset and hunk navigation survive the split threshold" {
    const t = std.testing;
    var patch = try ui.diff.Patch.parse(t.allocator, sample, .{});
    defer patch.deinit();
    var model = Model{ .view = try patch.splitView() };
    var screen = try ui.testing.init(t.allocator, &model, 36, 8, .{});
    defer screen.deinit();
    for (36..38) |w| {
        try screen.resize(w, 8);
        _ = screen.step(0);
        try screen.expectContains("n/p Hunk  ↑↓ Move  ←→ Pan");
        try screen.expectContains("const prompt = \"Open a proj");
        try t.expect(model.footer.bounds(.layout) == null);
    }
    screen.feed("s\x1b[C");
    _ = screen.step(0);
    try screen.expectContains("Open a project\";");
    try screen.expectContains("n/p Hunk  0 Reset  ←→ Pan");
    screen.feed("0");
    _ = screen.step(0);
    try screen.expectContains("const prompt = \"Open a proj");
    try t.expectEqual(0, model.view.offset);
    try t.expect(model.footer.bounds(.reset) == null);
    _ = screen.press(.right);
    _ = screen.step(0);
    try screen.clickId(&model.footer, .reset);
    try t.expectEqual(0, model.view.offset);

    screen.feed("n");
    for ([_]usize{ 37, 71, 72, 71 }) |w| {
        try screen.resize(w, 8);
        _ = screen.step(0);
        try screen.expectContains("Hunk 2/3");
        try screen.expectContains("> @@ -20 +21 @@");
        try t.expectEqual(patch.hunks[1].row, model.view.selectedRow().?);
        try t.expectEqual(w >= 72, model.view.split_active);
        try t.expectEqual(w >= 72, model.footer.bounds(.layout) != null);
        if (w == 72) {
            try screen.expectContains("s Unified");
            try screen.clickId(&model.footer, .layout);
            _ = screen.step(0);
            try screen.expectContains("s Split");
            screen.feed("s");
            _ = screen.step(0);
            try screen.expectContains("s Unified");
        }
    }
    try screen.clickId(&model.footer, .quit);
    try t.expect(screen.finished());
}

test "side action stays on a visible pair and cannot follow the pointer to another row" {
    const t = std.testing;
    var patch = try ui.diff.Patch.parse(t.allocator, "@@ -1,2 +1,2 @@\n-a\n-b\n+c\n+d", .{});
    defer patch.deinit();
    var m = Model{ .view = try patch.splitView() };
    var s = try ui.testing.init(t.allocator, &m, 72, 10, .{});
    defer s.deinit();
    for ([_]usize{ 72, 73, 78, 79, 80, 96, 120 }) |w| {
        try s.resize(w, 10);
        s.feed("g");
        _ = s.step(0);
        const layout = m.footer.bounds(.layout).?;
        const quit = m.footer.bounds(.quit).?;
        try t.expect(m.footer.bounds(.other) == null);
        s.feed("j");
        _ = s.step(0);
        try s.expectContains("t New");
        try t.expectEqual(layout, m.footer.bounds(.layout).?);
        try t.expectEqual(quit, m.footer.bounds(.quit).?);
        const button = m.footer.bounds(.other).?;
        try s.clickId(&m.footer, .other);
        _ = s.step(0);
        try s.expectContains("t Old");
        try t.expectEqual(button, m.footer.bounds(.other).?);
        try t.expectEqual(3, m.view.selectedRow().?);
        _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = button.x, .y = button.y } });
        try t.expect(m.view.selectRow(4));
        _ = s.step(0);
        _ = s.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = button.x, .y = button.y } });
        try t.expectEqual(4, m.view.selectedRow().?);
        s.feed("t");
        _ = s.step(0);
        try t.expectEqual(2, m.view.selectedRow().?);
    }
    try s.resize(71, 10);
    _ = s.step(0);
    try t.expect(m.footer.bounds(.other) == null);
}

test "line picking requires a focused, painted source row" {
    const t = std.testing;
    var patch = try ui.diff.Patch.parse(t.allocator, sample, .{});
    defer patch.deinit();
    var m = Model{ .view = try patch.splitView(), .pick = .{} };
    var s = try ui.testing.init(t.allocator, &m, 72, 12, .{ .focused_input = true });
    defer s.deinit();
    _ = s.step(0);
    try s.expectContains("Select a line");
    try t.expect(m.footer.bounds(.pick) == null);
    s.feed("\rjj\r");
    try t.expect(!s.finished());
    _ = s.step(0);
    try s.expectContains("Old 4");
    // Even if the cursor returns to the same row, do not guess what the
    // user saw while a batch of navigation keys was still in flight.
    s.feed("tt\r");
    try t.expect(!s.finished());
    _ = s.step(0);
    s.feed("t\r");
    try t.expect(!s.finished());
    _ = s.step(0);
    try s.expectContains("New 4");
    s.paste("\rq");
    for ([_]ui.input.Mods{ .{ .alt = true }, .{ .ctrl = true }, .{ .shift = true } }) |mods|
        _ = s.dispatch(.{ .key = .{ .code = .enter, .mods = mods } });
    try t.expect(!s.finished());
    s.feed("\x1b[O\r\x1b[I\r");
    try t.expect(!s.finished());
    _ = s.step(0);
    s.feed("s\r");
    try t.expect(!s.finished());
    _ = s.step(0);
    try s.expectContains("Unified");
    _ = s.press(.enter);
    try t.expect(s.finished());
    try t.expectEqual(@as(?usize, 3), m.pick.?.accepted);
}

test "a held Pick cannot move with the selection or survive a resize" {
    const t = std.testing;
    var patch = try ui.diff.Patch.parse(t.allocator, sample, .{});
    defer patch.deinit();
    var m = Model{ .view = try patch.splitView(), .pick = .{} };
    var s = try ui.testing.init(t.allocator, &m, 36, 8, .{ .focused_input = true });
    defer s.deinit();
    _ = s.step(0);
    s.feed("jjj");
    _ = s.step(0);
    const button = m.footer.bounds(.pick).?;
    _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = button.x, .y = button.y } });
    s.feed("j");
    _ = s.step(0);
    try t.expectEqual(button, m.footer.bounds(.pick).?);
    _ = s.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = button.x, .y = button.y } });
    try t.expect(!s.finished());
    _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = button.x, .y = button.y } });
    try s.resize(31, 6);
    _ = s.step(0);
    try s.expectContains("Grow to 32 × 6");
    try t.expect(m.footer.bounds(.pick) == null);
    s.feed("k\r");
    try s.resize(36, 8);
    _ = s.step(0);
    _ = s.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = button.x, .y = button.y } });
    try t.expect(!s.finished());
    _ = s.step(0);
    try s.expectContains("New 5");
    try s.clickId(&m.footer, .pick);
    try t.expect(s.finished());
    try t.expectEqual(@as(?usize, 4), m.pick.?.accepted);
}

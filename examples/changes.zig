//! Read a finite, uncolored patch from stdin. Patch paths are never opened.
const std = @import("std");
const ui = @import("tidal");
const chrome = @import("review/chrome.zig");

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
    view: ui.diff.View,

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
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
                self.view.layout = if (self.view.layout == .split) .unified else .split;
                return .redraw;
            }
            if (k.code == .escape or (k.code == .char and !k.mods.alt and !k.mods.ctrl and
                (k.cp == 'q' or k.cp == 'Q'))) return .quit;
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
        if (header != 0) self.heading(chrome.line(c, 0));
        self.view.draw(c.view(.{ .y = header, .w = c.w, .h = c.h - header - footer }), chrome.palette);
        if (footer != 0) {
            const bar = chrome.line(c, c.h - 1);
            bar.clear(chrome.ink(chrome.theme.muted, chrome.rail));
            // Keep movement ahead of layout if the first four hints won't fit.
            const hints: []const chrome.Hint = if (bar.w < 37) &.{
                .{ "q", "quit" }, .{ "↑↓", "move" }, .{ "n/p", "hunk" }, .{ "←/→", "pan" },
            } else &.{
                .{ "q", "quit" },      .{ "s", "layout" }, .{ "n/p", "hunk" },       .{ "j/k", "line" },
                .{ "←/→", "pan" }, .{ "0", "reset" },  .{ "PgUp/PgDn", "page" }, .{ "g/G", "ends" },
            };
            chrome.hints(bar, hints, frame.mode == .mono);
        }
    }
};

const usage =
    \\usage: changes [--sample] [--split] [--once | --snapshot | --svg] [--width COLS] [--height ROWS]
    \\       git diff --no-color | changes --split
    \\  --once      Print a summary
    \\  --snapshot  Print a plain text preview
    \\  --svg       Export the preview as a standalone SVG
    \\  --width     Set the column count for --snapshot or --svg (default 96)
    \\  --height    Set the row count for --snapshot or --svg (default 16)
    \\Press s to switch layouts. Narrow terminals use unified lines.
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
    var output: enum { automatic, once, snapshot, svg } = .automatic;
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
    if (output == .once or !stdout.isTty() or patch.rows.len == 0) {
        const s = patch.stats;
        return stdout.writer().print("files={d} hunks={d} additions={d} deletions={d}\n", .{ s.files, s.hunks, s.additions, s.deletions });
    }
    var model = Model{ .view = try patch.splitView() };
    if (!split) model.view.layout = .unified;
    try ui.run(allocator, &model, .{ .terminal = .{
        .controlling_tty = !stdin.isTty(),
        .mouse = true,
        .standalone = true,
        .focus = true,
        .quit_during_output = true,
    } });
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
    try screen.expectContains("q quit  ↑↓ move");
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

//! Pipe build output into an interactive, bounded log viewer. No file spooling.
const std = @import("std");
const ui = @import("tidal");
const Text = []const u8;
const limit = 512;
const Lines = ui.stream.Lines(limit);
const Job = ui.stream.Worker(Lines.Line, 128);
const batch_size = 64;
const sample =
    \\Build started   workspace/app
    \\  compile   src/render.zig
    \\  compile   src/terminal.zig
    \\  test      01  split UTF-8  海🌊
    \\  test      02  layout      passed
    \\  test      03  snapshots
    \\  ERROR     mismatch at row 8
    \\  inspect   reports/diff.txt
    \\Build failed   2 passed, 1 failed
;

fn demo(_: void, sender: *Job.Sender) !void {
    var lines = Lines{};
    var chunk: Text = sample;
    while (lines.next(&chunk)) |line| {
        try sender.send(line);
        try sender.sleep(250 * std.time.ns_per_ms);
    }
    if (lines.finish()) |last| try sender.send(last);
}

const Stats = struct {
    total: u64 = 0,
    errors: u64 = 0,
    clipped: u64 = 0,
    repaired: u64 = 0,

    // Count, search and draw the same retained text. Never search hidden
    // hyperlink targets or let an SGR change break up a diagnostic.
    fn add(self: *Stats, line: *const Lines.Line, view: ?*ui.data.LogView) void {
        var buffer: [limit]u8 = undefined;
        const plain = ui.ansi.plainText(line.text(), &buffer, 4);
        const clipped = line.truncated or plain.truncated;
        self.total +|= 1;
        if (std.ascii.indexOfIgnoreCase(plain.text, "error") != null) self.errors +|= 1;
        if (clipped) self.clipped +|= 1;
        if (line.repaired) self.repaired +|= 1;
        if (view) |log| log.appendRecord(plain.text, clipped);
    }
};

const Model = struct {
    job: *Job,
    view: ui.data.LogView,
    area: ui.Rect = .{},
    stats: Stats = .{},
    done: bool = false,
    failure: ?anyerror = null,
    no_match: bool = false,
    focused: bool = true,

    pub fn onWake(self: *Model) ui.app.Action {
        // A full drain rearms the worker. During HOLD, let the bounded
        // queue fill and sleep until the user explicitly resumes.
        if (self.done or !self.view.following()) return .ignore;
        var lines: [batch_size]Lines.Line = undefined;
        const batch = self.job.drain(&lines);
        for (lines[0..batch.count]) |*line| self.stats.add(line, &self.view);
        self.done = batch.done;
        self.failure = batch.failure;
        if (batch.count > 0) self.no_match = false;
        // Focus-in invalidates the terminal and shows the latest state.
        return if (self.focused and (batch.count > 0 or batch.done)) .redraw else .ignore;
    }

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
        if (ev == .focus) {
            self.focused = ev.focus;
            return .ignore;
        }
        if (ev == .key) {
            const k = ev.key;
            if (k.code == .escape) return .quit;
            if (k.code == .char and !k.mods.alt and !k.mods.ctrl) switch (k.cp) {
                'q', 'Q' => return .quit,
                'e', 'E' => {
                    self.no_match = self.view.find("error", .next, self.area.h) == null;
                    return .redraw;
                },
                else => {},
            };
        }
        const held = !self.view.following();
        if (self.area.h == 0 and ev == .key and !ev.key.mods.ctrl and !ev.key.mods.alt and
            (ev.key.code == .end or (ev.key.code == .char and ev.key.cp == ' ')))
        {
            // A resize can temporarily hide every log row during HOLD.
            if (held or ev.key.code == .end) self.view.follow() else self.view.pause();
        } else if (!self.view.handle(ev, self.area)) return .ignore;
        // A wake consumed while held might be the last one (full queue
        // or EOF). Drain once on resume without waiting for another send.
        if (held and self.view.following()) _ = self.onWake();
        self.no_match = false;
        return .redraw;
    }

    pub fn draw(self: *Model, c: ui.Canvas, _: ui.app.Frame) void {
        const theme = ui.widgets.Theme{};
        c.clear(theme.normal());
        if (c.h == 1) {
            self.area = .{};
            _ = c.text(0, 0, if (c.w >= 6) "Q quit" else "Q", theme.normal());
            return;
        }
        const bands = ui.layout.split(c, .vertical, 0, &.{ .{ .fixed = 1 }, .{ .flex = 1 }, .{ .fixed = 1 } });
        const state: Text = if (self.failure) |err| @errorName(err) else if (self.done) "DONE" else if (self.view.following()) "LIVE" else "HOLD";
        const header = ui.Style{ .fg = theme.accent, .bg = theme.selected, .attrs = .{ .bold = true } };
        bands[0].clear(header);
        self.area = ui.data.area(bands[1]);
        _ = self.view.draw(bands[1], theme);
        // Keep counters together with their units. A failed search can
        // temporarily displace counters without hiding the keyboard hints.
        const values = [_]u64{ self.stats.total, self.stats.errors, self.stats.clipped, self.stats.repaired, self.view.log.dropped };
        var digits: [values.len][20]u8 = undefined;
        var count: [values.len]Text = undefined;
        for (values, 0..) |value, i| count[i] = std.fmt.bufPrint(&digits[i], "{d}", .{value}) catch unreachable;
        var offset: [21]u8 = undefined;
        const pan = if (self.view.offset == 0) "" else std.fmt.bufPrint(&offset, "+{d}", .{self.view.offset}) catch unreachable;
        const inset: usize = @intFromBool(c.w > 4);
        _ = ui.hints.draw(bands[0].view(.{ .x = inset, .w = c.w - inset, .h = 1 }), &.{
            .{ .key = state },
            .{ .key = if (self.no_match) "No match" else "", .label = "in retained lines", .compact = "" },
            .{ .key = pan, .label = "cols", .compact = "" },
            .{ .key = count[0], .label = if (self.stats.total == 1) "line" else "lines" },
            .{ .key = count[1], .label = if (self.stats.errors == 1) "error" else "errors" },
            .{ .key = count[2], .label = "clipped" },
            .{ .key = count[3], .label = "repaired" },
            .{ .key = count[4], .label = "evicted" },
        }, .{ .gap = 3, .key = header, .label = header }) catch unreachable;

        const following = self.view.following();
        const short_exit = !self.done and c.w >= 15 and c.w < 19;
        const muted = ui.Style{ .fg = theme.muted, .bg = theme.bg };
        _ = ui.hints.draw(bands[2], &.{
            .{ .key = if (self.done) "" else "Space", .label = if (following) "pause" else "resume", .compact = if (c.w < 16) "" else null, .priority = 4 },
            .{ .key = "↑↓", .label = "scroll", .compact = if (self.done) null else "", .priority = if (self.done) 4 else 2 },
            .{ .key = "←→", .label = "pan", .compact = "", .priority = 1 },
            .{ .key = if (self.done or !following) "0" else "", .label = "reset" },
            .{ .key = "E", .label = "next error", .compact = "err", .priority = 3 },
            .{ .key = if (self.done or !following) "End" else "", .label = if (self.done) "last" else "follow" },
            .{ .key = if (short_exit) "Esc" else "Q", .label = if (short_exit or c.w < 6) "" else "quit", .priority = 5 },
        }, .{ .alignment = .center, .gap = 3, .key = muted, .label = muted }) catch unreachable;
    }
};

fn summarize(reader: anytype, out: anytype) !void {
    var stats = Stats{};
    var lines = Lines{};
    var buffer: [8192]u8 = undefined;
    while (true) {
        const n = try reader.read(&buffer);
        if (n == 0) break;
        var chunk: Text = buffer[0..n];
        while (lines.next(&chunk)) |line| stats.add(&line, null);
    }
    if (lines.finish()) |line| stats.add(&line, null);
    try out.print("lines={d} errors={d} clipped={d} repaired={d}\n", .{ stats.total, stats.errors, stats.clipped, stats.repaired });
}

pub fn main() u8 {
    runViewer() catch |err| {
        const message = switch (@as(anyerror, err)) {
            error.UnknownOption => "unknown option. Usage: stream [--sample] [--once]",
            error.ExpectedPipe => "expected a pipe. Try cat file | stream or stream --once < file",
            error.NotATerminal, error.NotForeground => "use --once without a foreground terminal",
            error.UnsupportedPlatform => "live pipes require Linux or macOS. Use --once for counts or --sample for a demo",
            error.PipeReadFailed => "could not read the input pipe",
            else => @errorName(err),
        };
        std.debug.print("stream: {s}\n", .{message});
        return 1;
    };
    return 0;
}

fn runViewer() !void {
    const allocator = std.heap.page_allocator;
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    const stdin = std.io.getStdIn();
    const stdout = std.io.getStdOut();
    var use_sample = stdin.isTty();
    var once = !stdout.isTty();
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--once")) {
            once = true;
        } else if (std.mem.eql(u8, arg, "--sample")) {
            use_sample = true;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return stdout.writeAll(
                \\stream [--sample] [--once]
                \\Interactive viewer for a Linux or macOS pipe. A terminal on stdin selects the sample.
                \\--once or redirected stdout prints counts only. Each line keeps up to 512 UTF-8 bytes.
                \\
            );
        } else return error.UnknownOption;
    }
    if (once) {
        if (!use_sample) return summarize(stdin.reader(), stdout.writer());
        var source = std.io.fixedBufferStream(sample);
        return summarize(source.reader(), stdout.writer());
    }
    if (!use_sample and !ui.stream.supports_pipe) return error.UnsupportedPlatform;
    var waker = try ui.Waker.init();
    defer waker.deinit();
    var job = Job.initWithWaker(&waker);
    var model = Model{ .job = &job, .view = try ui.data.LogView.init(allocator, 1024, limit) };
    defer model.view.deinit();
    model.view.pan_keys = true;
    if (use_sample) try job.start({}, demo) else try job.startPipe(stdin);
    defer job.deinit();
    try ui.run(allocator, &model, .{ .waker = &waker, .max_redraw_fps = 30, .terminal = .{
        .standalone = true,
        .controlling_tty = !stdin.isTty(),
        .quit_during_output = true,
        .mouse = true,
        .focus = true,
    } });
    if (model.failure) |err| return err;
}

test "summary never echoes untrusted data, counts errors only inside the retained prefix" {
    var input = std.io.fixedBufferStream("\x1b[0mERROR error\r\n" ++ ("a" ** limit) ++ "error\n\xff");
    var buf: [100]u8 = undefined;
    var out = std.io.fixedBufferStream(&buf);
    try summarize(input.reader(), out.writer());
    try std.testing.expectEqualStrings("lines=3 errors=1 clipped=1 repaired=1\n", out.getWritten());
}

test "reduced motion still drains one batch per turn, pauses for review and honors Ctrl+C" {
    const t = std.testing;
    const Producer = struct {
        fn run(ready: *std.Thread.ResetEvent, sender: *Job.Sender) !void {
            var lines = Lines{};
            var chunk: Text = "error: 海\n" ** 128;
            while (lines.next(&chunk)) |line| try sender.send(line);
            ready.set();
        }
    };
    var ready = std.Thread.ResetEvent{};
    var job = Job{};
    try job.start(&ready, Producer.run);
    defer job.deinit();
    try ready.timedWait(5 * std.time.ns_per_s);
    var model = Model{ .job = &job, .view = try ui.data.LogView.init(t.allocator, 100, limit) };
    defer model.view.deinit();
    var screen = try ui.testing.init(t.allocator, &model, 80, 12, .{ .reduced_motion = true });
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.wake();
    _ = screen.step(0);
    try screen.expectContains("64 lines");
    try screen.expectContains("error: 海");
    _ = screen.press(.up);
    try t.expect(screen.wake() == .ignore);
    _ = screen.step(1000);
    try screen.expectContains("HOLD");
    try t.expect(screen.step(1000) == null);
    _ = screen.press(.end);
    _ = screen.step(0);
    try screen.expectContains("128 lines");
    try t.expectEqual(28, model.view.log.dropped);
    screen.paste("q");
    try t.expect(!screen.finished());
    try t.expect(screen.dispatch(.{ .key = .{ .code = .char, .mods = .{ .ctrl = true }, .cp = 'c' } }) == .quit);
}

test "host replies from an older query cannot replace current results" {
    const t = std.testing;
    const Reply = struct { generation: u64, matches: usize };
    const Search = struct {
        replies: ui.Mailbox(Reply, 8) = .{},
        generation: u64 = 0,
        matches: ?usize = null,

        pub fn event(self: *@This(), ev: ui.input.Event) ui.app.Action {
            if (ev != .key or ev.key.code != .char) return .ignore;
            self.generation += 1;
            self.matches = null;
            return .redraw;
        }

        pub fn tickIntervalMs(_: *const @This()) ?u32 {
            return 33;
        }

        pub fn onTick(self: *@This(), _: ui.app.Frame) ui.app.Action {
            var buffer: [4]Reply = undefined;
            const batch = self.replies.drain(&buffer);
            var action: ui.app.Action = .ignore;
            for (buffer[0..batch.count]) |reply| {
                if (reply.generation != self.generation) continue;
                self.matches = reply.matches;
                action = .redraw;
            }
            return action;
        }

        pub fn draw(self: *@This(), c: ui.Canvas, _: ui.app.Frame) void {
            c.clear(.{});
            if (self.matches) |n| _ = c.print(0, 0, "{d} matches", .{n}, .{});
        }
    };
    var search = Search{};
    defer search.replies.close();
    var screen = try ui.testing.init(t.allocator, &search, 20, 2, .{});
    defer screen.deinit();
    _ = screen.dispatch(.{ .key = .{ .code = .char, .cp = 'z' } });
    const old = search.generation;
    _ = screen.dispatch(.{ .key = .{ .code = .char, .cp = 'i' } });
    try search.replies.trySend(.{ .generation = search.generation, .matches = 7 });
    try search.replies.trySend(.{ .generation = old, .matches = 400 });
    _ = screen.step(0);
    try screen.expectContains("7 matches");
    try search.replies.trySend(.{ .generation = old, .matches = 401 });
    try t.expect(screen.step(33) == null);
    try screen.expectContains("7 matches");
}

test "the stream footer keeps its main action and exit while scrolling, searching and resizing" {
    const t = std.testing;
    var job = Job{};
    var model = Model{ .job = &job, .view = try ui.data.LogView.init(t.allocator, 4, limit) };
    defer model.view.deinit();
    model.view.append("building");
    model.stats.total = 1;
    var screen = try ui.testing.init(t.allocator, &model, 16, 4, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("LIVE   1 line");
    try screen.expectContains("Space pause  Esc");
    screen.feed(" e");
    _ = screen.step(0);
    try screen.expectContains("HOLD   No match");
    try screen.expectContains("Space resume Esc");
    screen.feed(" ");
    try screen.resize(26, 6);
    _ = screen.step(0);
    try screen.expectContains("Space pause  E err  Q quit");
    try screen.resize(40, 10);
    _ = screen.step(0);
    try screen.expectContains("Space pause ↑↓ ←→ E next error Q quit");
    model.done = true;
    try screen.resize(16, 4);
    _ = screen.step(0);
    try screen.expectContains("DONE");
    try screen.expectContains("↑↓ scroll Q quit");
    try screen.resize(96, 24);
    _ = screen.step(0);
    try screen.expectContains("↑↓ scroll   ←→ pan   0 reset   E next error   End last   Q quit");
    try screen.resize(1, 1);
    _ = screen.step(0);
    try screen.expectText("Q");
    screen.feed("q");
    try t.expect(screen.finished());
}

test "styled errors and hidden links agree across the summary, viewer and search" {
    const t = std.testing;
    const source = "ok\x1b]8;;https://example.org/error\x07 link\x1b]8;;\x1b\\\r\n" ++
        "海\tEr\x1b[1mRor\x1b[0m: this one\n" ++
        "retried\roperation\x1b]0;hidden ERROR\n" ++
        "x" ** (limit - 6) ++ "\x1b[31mERROR\n" ++
        "\t" ** 128 ++ "error\n" ++
        "err\rOr\xff";
    var input = std.io.fixedBufferStream(source);
    var bytes: [100]u8 = undefined;
    var out = std.io.fixedBufferStream(&bytes);
    try summarize(input.reader(), out.writer());
    try t.expectEqualStrings("lines=6 errors=2 clipped=2 repaired=1\n", out.getWritten());

    var view = try ui.data.LogView.init(t.allocator, 6, limit);
    defer view.deinit();
    var lines = Lines{};
    var stats = Stats{};
    // Every escape, scalar and CRLF is split across reads.
    for (0..source.len) |i| {
        var chunk: Text = source[i..][0..1];
        while (lines.next(&chunk)) |line| stats.add(&line, &view);
    }
    if (lines.finish()) |line| stats.add(&line, &view);
    try t.expectEqual(2, stats.errors);
    try t.expectEqualStrings("ok link", view.log.get(0).?);
    try t.expectEqualStrings("海  ErRor: this one", view.log.get(1).?);
    try t.expectEqualStrings("retriedoperation", view.log.get(2).?);
    try t.expect(view.log.truncated(3) and view.log.truncated(4));
    try t.expectEqualStrings("errOr�", view.log.get(5).?);
    try t.expectEqual(1, view.find("error", .next, 6).?);
    try t.expectEqual(5, view.find("error", .next, 6).?);
    try t.expectEqual(1, view.find("error", .next, 6).?);
}

test "holding a full batch through a resize still allows keyboard resume" {
    const t = std.testing;
    var job = Job{};
    var model = Model{ .job = &job, .view = try ui.data.LogView.init(t.allocator, 100, limit) };
    defer model.view.deinit();
    var screen = try ui.testing.init(t.allocator, &model, 40, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed(" ");
    _ = screen.step(0);
    try screen.expectContains("HOLD");
    try screen.resize(1, 1);
    _ = screen.step(0);
    for (0..batch_size) |_| try job.sender.send(.{});
    try t.expect(screen.wake() == .ignore);
    try t.expectEqual(0, model.stats.total);
    _ = screen.press(.end);
    try t.expectEqual(batch_size, model.stats.total);
    _ = screen.dispatch(.{ .focus = false });
    _ = screen.step(0);
    try job.sender.send(.{});
    try t.expect(screen.wake() == .ignore);
    try t.expectEqual(batch_size + 1, model.stats.total);
    try t.expect(screen.step(1000) == null);
    _ = screen.dispatch(.{ .focus = true });
    try screen.resize(40, 8);
    _ = screen.step(0);
    try screen.expectContains("65 lines");
}

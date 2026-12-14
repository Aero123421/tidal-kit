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

    fn add(self: *Stats, line: *const Lines.Line) void {
        self.total +|= 1;
        if (std.ascii.indexOfIgnoreCase(line.text(), "error") != null) self.errors +|= 1;
        if (line.truncated) self.clipped +|= 1;
        if (line.repaired) self.repaired +|= 1;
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

    pub fn tickIntervalMs(self: *const Model) ?u32 {
        return if (self.done or !self.view.following()) null else 33;
    }

    pub fn onTick(self: *Model, _: ui.app.Frame) ui.app.Action {
        var lines: [batch_size]Lines.Line = undefined;
        const batch = self.job.drain(&lines);
        for (lines[0..batch.count]) |*line| {
            self.stats.add(line);
            self.view.appendRecord(line.text(), line.truncated);
        }
        self.done = batch.done;
        self.failure = batch.failure;
        if (batch.count > 0) self.no_match = false;
        return if (batch.count > 0 or batch.done) .redraw else .ignore;
    }

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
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
        if (!self.view.handle(ev, self.area)) return .ignore;
        self.no_match = false;
        return .redraw;
    }

    pub fn draw(self: *Model, c: ui.Canvas, _: ui.app.Frame) void {
        const theme = ui.widgets.Theme{};
        c.clear(theme.normal());
        const bands = ui.layout.split(c, .vertical, 0, &.{ .{ .fixed = 1 }, .{ .flex = 1 }, .{ .fixed = 1 } });
        const state: Text = if (self.failure) |err| @errorName(err) else if (self.done) "DONE" else if (self.view.following()) "LIVE" else "HOLD";
        const header = ui.Style{ .fg = theme.accent, .bg = theme.selected, .attrs = .{ .bold = true } };
        bands[0].clear(header);
        self.area = ui.data.area(bands[1]);
        _ = self.view.draw(bands[1], theme);
        var x = 1 + bands[0].print(1, 0, "{s}   ", .{state}, header);
        if (self.view.offset != 0) x += bands[0].print(x, 0, "+{d} cols   ", .{self.view.offset}, header);
        _ = bands[0].print(x, 0, "{d} lines   {d} errors   {d} clipped   {d} repaired   {d} evicted", .{
            self.stats.total, self.stats.errors, self.stats.clipped, self.stats.repaired, self.view.log.dropped,
        }, header);
        const help: Text = if (self.no_match) "No error in retained lines   End follow   Q quit" else if (self.done)
            "↑↓ scroll   ←→ pan   0 reset   E next error   End last   Q quit"
        else if (self.view.following())
            "Space pause   ↑↓ scroll   ←→ pan   E next error   Q quit"
        else
            "Space resume   ↑↓ scroll   ←→ pan   0 reset   E next error   End follow   Q quit";
        ui.widgets.label(bands[2], help, .center, .{ .fg = theme.muted, .bg = theme.bg });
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
        while (lines.next(&chunk)) |line| stats.add(&line);
    }
    if (lines.finish()) |line| stats.add(&line);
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
    var job = Job{};
    var model = Model{ .job = &job, .view = try ui.data.LogView.init(allocator, 1024, limit) };
    defer model.view.deinit();
    model.view.pan_keys = true;
    if (use_sample) try job.start({}, demo) else try job.startPipe(stdin);
    defer job.deinit();
    try ui.run(allocator, &model, .{ .terminal = .{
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
    try screen.expectContains("64 lines");
    try screen.expectContains("error: 海");
    _ = screen.press(.up);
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

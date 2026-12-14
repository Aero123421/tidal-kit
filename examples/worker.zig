//! Compute a file digest off the UI thread. No polling tick or animation.
//! Use "worker < file" in sh or cmd.exe and capture stdout in a pipeline.
const std = @import("std");
const ui = @import("tidal");
const Sha256 = std.crypto.hash.sha2.Sha256;
const Digest = [Sha256.digest_length]u8;
const Message = union(enum) { progress: u64, digest: Digest };
const Job = ui.stream.Worker(Message, 8);

fn hash(file: ?std.fs.File, sender: *Job.Sender) !void {
    var hasher = Sha256.init(.{});
    if (file) |source| {
        var buffer: [256 * 1024]u8 = undefined;
        var total: u64 = 0;
        while (true) {
            try sender.check();
            const n = try source.read(&buffer);
            if (n == 0) break;
            hasher.update(buffer[0..n]);
            total += n;
            try sender.send(.{ .progress = total });
        }
    } else hasher.update("abc");
    try sender.send(.{ .digest = hasher.finalResult() });
}

const Model = struct {
    job: *Job,
    source: ?std.fs.File,
    started: bool = false,
    bytes: u64 = 0,
    digest: ?Digest = null,
    failure: ?anyerror = null,

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
        if (ev != .key) return .ignore;
        if (ev.key.code == .escape) return .quit;
        if (ev.key.code != .enter or self.started or ev.key.mods.alt or ev.key.mods.ctrl) return .ignore;
        self.job.start(self.source, hash) catch |err| {
            self.failure = err;
            return .quit;
        };
        self.started = true;
        return .redraw;
    }

    pub fn onWake(self: *Model) ui.app.Action {
        var batch: [4]Message = undefined;
        const result = self.job.drain(&batch);
        for (batch[0..result.count]) |msg| switch (msg) {
            .progress => |total| self.bytes = total,
            .digest => |digest| {
                self.digest = digest;
                return .quit;
            },
        };
        if (result.done) {
            self.failure = result.failure orelse error.MissingDigest;
            return .quit;
        }
        return if (result.count != 0) .redraw else .ignore;
    }

    pub fn draw(self: *Model, c: ui.Canvas, _: ui.app.Frame) void {
        const theme = ui.widgets.Theme{};
        c.clear(theme.normal());
        // A POSIX prompt has one row, even when the terminal is tall.
        const style = if (self.started) theme.normal() else ui.Style{ .fg = theme.accent, .bg = theme.bg };
        var buffer: [24]u8 = undefined;
        const amount = std.fmt.bufPrint(&buffer, "{d} MiB", .{self.bytes >> 20}) catch unreachable;
        _ = ui.hints.draw(c, &.{
            .{ .key = if (self.started) "SHA-256" else if (c.w >= 27) "Ready" else "" },
            .{ .key = if (self.started) amount else "Enter", .label = if (self.started) "" else "hash", .compact = if (c.w < 14) "" else null, .priority = if (self.started) 0 else 1 },
            .{ .key = if (c.w < 3) "⎋" else "Esc", .label = "cancel", .compact = "", .priority = 2 },
        }, .{ .gap = 3, .key = style, .label = style }) catch unreachable;
        if (!self.started and self.source == null and c.h > 1 and c.w >= 10) {
            _ = c.text(0, 1, if (c.w >= 18) "Sample input   abc" else "Sample abc", theme.normal());
        }
    }
};

const usage =
    \\usage: worker < file  |  worker --sample  |  worker --snapshot
    \\  Enter starts SHA-256. Escape or Ctrl+C cancels without printing a hash.
    \\  Redirect a regular file. The sample hashes "abc".
    \\
;

fn run() !void {
    const allocator = std.heap.page_allocator;
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    const stdout = std.io.getStdOut();
    if (args.len > 2) return error.Usage;
    const flag = if (args.len == 2) args[1] else "";
    if (std.mem.eql(u8, flag, "--help") or std.mem.eql(u8, flag, "-h")) return stdout.writeAll(usage);
    const stdin = std.io.getStdIn();
    var waker = try ui.Waker.init();
    defer waker.deinit();
    var job = Job.initWithWaker(&waker);
    defer job.deinit();
    var model = Model{ .job = &job, .source = null };
    if (std.mem.eql(u8, flag, "--snapshot")) {
        var screen = try ui.testing.init(allocator, &model, 60, 1, .{});
        defer screen.deinit();
        _ = screen.step(0);
        const text = try screen.text(allocator);
        defer allocator.free(text);
        return stdout.writeAll(text);
    }
    if (args.len == 2 and !std.mem.eql(u8, flag, "--sample")) return error.Usage;
    if (args.len == 1 and !stdin.isTty()) {
        if ((try stdin.stat()).kind != .file) return error.ExpectedRegularFile;
        model.source = stdin;
    }
    try ui.run(allocator, &model, .{
        .waker = &waker,
        .max_redraw_fps = 30,
        .terminal = .{
            .focus = true,
            .standalone = true,
            .controlling_tty = true,
            .inline_rows = if (ui.stream.supports_pipe) 1 else 0,
        },
    });
    if (model.failure) |err| return err;
    if (model.digest) |digest| try stdout.writer().print("{s}\n", .{std.fmt.bytesToHex(digest, .lower)});
}

pub fn main() u8 {
    run() catch |err| {
        std.debug.print("worker: {s}\n{s}", .{ @errorName(err), usage });
        return 1;
    };
    return 0;
}

test "the unmodified sample is hashed after Enter, never as part of a paste" {
    const t = std.testing;
    var waker = try ui.Waker.init();
    defer waker.deinit();
    var job = Job.initWithWaker(&waker);
    defer job.deinit();
    var model = Model{ .job = &job, .source = null };
    var screen = try ui.testing.init(t.allocator, &model, 60, 1, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("Ready");
    screen.paste("\r");
    try t.expect(!model.started);
    screen.feed("\x1b[O\r");
    try t.expect(model.started);
    try job.completed.timedWait(5 * std.time.ns_per_s);
    try t.expect(screen.wake() == .quit);
    try t.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", &std.fmt.bytesToHex(model.digest.?, .lower));
}

test "the hash prompt and progress keep Escape visible in a single narrow row" {
    const t = std.testing;
    var job = Job{};
    var model = Model{ .job = &job, .source = null };
    var screen = try ui.testing.init(t.allocator, &model, 16, 4, .{ .terminal = .{ .inline_rows = 1 } });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectText("Enter hash   Esc");
    try screen.resize(1, 1);
    _ = screen.step(0);
    try screen.expectText("⎋");
    try screen.resize(26, 6);
    _ = screen.step(0);
    try screen.expectContains("Enter hash   Esc cancel");
    try screen.resize(60, 1);
    _ = screen.step(0);
    try screen.expectText("Ready   Enter hash   Esc cancel" ++ " " ** 29);
    model.started = true;
    model.bytes = 42 << 20;
    try screen.resize(40, 10);
    _ = screen.step(0);
    try screen.expectContains("SHA-256   42 MiB   Esc cancel");
    model.bytes = std.math.maxInt(u64);
    try screen.resize(16, 4);
    _ = screen.step(0);
    try screen.expectContains("SHA-256   Esc");
    try t.expect(screen.press(.escape) == .quit);
}

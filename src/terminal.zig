//! Single-owner terminal driver (POSIX or Windows console). No allocator.
//! Process signal handling requires explicit standalone opt-in. Use a single
//! owner of stdin/stdout until deinit. Do not copy an open Terminal.
//!
//! Call size() each frame and give next() a finite timeout for animation and
//! resize polling. A resize is not an input event. Ctrl+C is delivered as a
//! key in raw mode. Normal exits and returned errors can run deferred cleanup,
//! but hard termination or a panic can leave the terminal in raw mode.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const standalone = @import("standalone.zig");
const input = @import("input.zig");
const ms = std.time.ns_per_ms;
const forever = std.math.maxInt(u64);

pub const Size = struct { w: usize, h: usize };

pub const Options = struct {
    alt_screen: bool = true,
    /// Report button presses, releases, button drags, and wheel events.
    mouse: bool = false,
    focus: bool = false,
    /// Request bracketed paste. This is a framing hint, not authentication.
    paste: bool = true,
    /// Maximum idle time in an incomplete escape sequence.
    escape_ms: u16 = 35,
    /// Separate grace period for a split UTF-8 scalar or UTF-16 surrogate
    /// pair, e.g. over SSH. Does not affect standalone Escape latency.
    unicode_ms: u16 = 500,
    /// Standalone foreground POSIX apps only. Scope SIGTERM, SIGHUP and
    /// SIGINT handlers to this session and use interruptible frame output.
    /// An isolated Ctrl+C after 500 ms of paste silence requests recovery.
    standalone: bool = false,
    /// Standalone viewers where Q and Ctrl+C always quit. Inspect bounded
    /// input while a stalled frame waits for room, without calling the model.
    quit_during_output: bool = false,
};

const windows_backend = @import("windows.zig");
pub const Terminal = if (builtin.os.tag == .windows) windows_backend.Terminal else PosixTerminal;

const PosixTerminal = struct {
    const Self = @This();
    options: Options,
    saved: posix.termios,
    clock: std.time.Timer,
    parser: input.Parser = .{},
    bytes: [2048]u8 = undefined,
    cursor: usize = 0,
    used: usize = 0,
    last_input: u64 = 0,
    active: bool = true,
    guard: ?standalone.Guard = null,
    cleanup_deadline: ?u64 = null,
    cancelled: bool = false,
    discarding_paste: bool = false,
    // Retain input order when checking for quit during slow output.
    pending: [128]input.Event = undefined,
    pending_pos: usize = 0,
    pending_len: usize = 0,

    /// Enter raw mode. Input pending at the mode switch is flushed.
    /// Immediately pair with defer terminal.deinit().
    pub fn init(options: Options) !Self {
        if (!posix.isatty(posix.STDIN_FILENO) or !posix.isatty(posix.STDOUT_FILENO))
            return error.NotATerminal;
        var self = Self{
            .options = options,
            .saved = try posix.tcgetattr(posix.STDIN_FILENO),
            .clock = try std.time.Timer.start(),
        };
        if (options.standalone) self.guard = try standalone.Guard.install();
        posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, rawMode(self.saved)) catch |err| {
            if (self.guard) |*guard| guard.release() catch {};
            return err;
        };
        errdefer self.deinit();
        try self.setModes(true);
        return self;
    }

    /// Restore saved termios and return the VT modes touched here to their
    /// conventional shell defaults. Both are attempted even if output fails.
    pub fn restore(self: *Self) !void {
        if (!self.active) return;
        beginCleanup(self);
        const output = self.setModes(false);
        if (self.guard) |*guard| {
            standalone.flushInput();
            const input_mode = posix.tcsetattr(posix.STDIN_FILENO, .NOW, self.saved);
            const flags = guard.release();
            self.active = false;
            try input_mode;
            try flags;
            // Saturated output cannot accept VT cleanup. After the
            // shared deadline, termios takes priority over further writes.
            output catch |err| if (err != error.WouldBlock) return err;
        } else {
            try posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, self.saved);
            self.active = false;
            try output;
        }
    }

    /// Idempotent best-effort cleanup. Use restore() to check for errors.
    pub fn deinit(self: *Self) void {
        self.restore() catch {};
    }

    /// Raw byte sink, intended for renderer output only. Route untrusted
    /// strings through Canvas.text, never directly through this writer.
    pub fn writer(_: *const Self) std.fs.File.Writer {
        return std.io.getStdOut().writer();
    }

    fn stopped(self: *const Self) bool {
        return self.cancelled or if (self.guard) |*guard| guard.stopped() else false;
    }

    const FrameWriter = std.io.Writer(*Self, anyerror, writeFrame);

    fn writeFrame(self: *Self, bytes: []const u8) !usize {
        if (!self.active) return error.TerminalClosed;
        const fd = if (self.guard) |*guard| guard.out else return self.writer().write(bytes);
        while (true) {
            if (self.cleanup_deadline == null and self.stopped()) return error.TerminalStopped;
            return posix.write(fd, bytes) catch |err| switch (err) {
                error.WouldBlock => {
                    if (self.cleanup_deadline) |deadline| {
                        const delay = pollDelay(self.clock.read(), deadline);
                        if (delay == 0) return error.WouldBlock;
                        var fds = [_]posix.pollfd{.{ .fd = fd, .events = posix.POLL.OUT, .revents = 0 }};
                        if (try posix.poll(&fds, delay) == 0) return error.WouldBlock;
                    } else try self.waitOutput(fd);
                    continue;
                },
                else => return err,
            };
        }
    }

    // Only read ahead for models with unconditional quit keys. Do not run
    // application callbacks recursively in the middle of a presentation.
    fn waitOutput(self: *Self, fd: posix.fd_t) !void {
        const inspect = self.options.quit_during_output and self.pending_len < self.pending.len;
        var fds = [_]posix.pollfd{
            .{ .fd = fd, .events = posix.POLL.OUT, .revents = 0 },
            .{ .fd = posix.STDIN_FILENO, .events = posix.POLL.IN, .revents = 0 },
        };
        const buffered_input = self.cursor != self.used or self.parser.retry != null;
        const count: usize = if (inspect) 2 else 1;
        _ = try posix.poll(fds[0..count], if (inspect and buffered_input) 0 else 32);
        if (fds[0].revents & (posix.POLL.HUP | posix.POLL.ERR | posix.POLL.NVAL) != 0) return error.OutputDisconnected;
        if (!inspect or (!buffered_input and fds[1].revents == 0)) return;
        while (self.pending_len < self.pending.len) {
            const ev = (self.readEvent(0) catch |err| switch (err) {
                error.EndOfStream, error.PasteInterrupted => {
                    self.cancelled = true;
                    return error.TerminalStopped;
                },
                else => return err,
            }) orelse return;
            if (ev == .key and (ev.key.isCtrl('c') or
                (ev.key.code == .char and !ev.key.mods.ctrl and !ev.key.mods.alt and (ev.key.cp == 'q' or ev.key.cp == 'Q'))))
            {
                self.cancelled = true;
                return error.TerminalStopped;
            }
            self.pending[self.pending_len] = ev;
            self.pending_len += 1;
        }
    }

    fn setModes(self: *Self, enable: bool) !void {
        var buf: [96]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buf);
        try writeModes(stream.writer(), self.options, enable);
        try frameWriter(self).writeAll(stream.getWritten());
    }

    /// Query the current stdout window in columns and rows. Either can be zero
    /// on a newly opened pseudo-terminal.
    pub fn size(self: *const Self) !Size {
        if (!self.active) return error.TerminalClosed;
        var ws: posix.winsize = undefined;
        while (true) {
            const rc = if (builtin.os.tag == .linux and !builtin.link_libc)
                std.os.linux.ioctl(posix.STDOUT_FILENO, posix.T.IOCGWINSZ, @intFromPtr(&ws))
            else
                std.c.ioctl(posix.STDOUT_FILENO, posix.T.IOCGWINSZ, &ws);
            switch (posix.errno(rc)) {
                .SUCCESS => return .{ .w = ws.col, .h = ws.row },
                .INTR => continue,
                .NOTTY => return error.NotATerminal,
                else => return error.WindowSizeUnavailable,
            }
        }
    }

    // Start the deadline at the partial scalar or control sequence, after
    // dispatching earlier events from the same read. In particular, a costly
    // image paint between input batches must not count against that timeout.
    fn buffered(self: *Self) ?input.Event {
        if (self.parser.drain()) |event| return event;
        while (self.cursor < self.used) {
            const byte = self.bytes[self.cursor];
            self.cursor += 1;
            const event = self.parser.feed(byte);
            if (self.cursor == self.used and (self.parser.needsTimeout() or self.parser.inPaste()))
                self.last_input = self.clock.read();
            if (event) |e| return e;
            if (self.parser.drain()) |e| return e;
        }
        return null;
    }

    fn sequenceDeadline(self: *const Self) u64 {
        if (!self.parser.needsTimeout()) return forever;
        const gap: u64 = if (self.parser.pendingUtf8()) self.options.unicode_ms else self.options.escape_ms;
        return self.last_input +| (gap * ms);
    }

    /// One event, null on timeout, or error.EndOfStream on disconnect or
    /// standalone shutdown. In standalone mode error.PasteInterrupted starts
    /// quarantine, error.PasteResumed ends it without committing the paste.
    /// Zero polls without blocking, a negative timeout waits indefinitely.
    /// Sequence deadlines persist across frames so a short frame timeout
    /// cannot split an arrow key into an Escape and printable characters.
    pub fn next(self: *Self, timeout_ms: i32) !?input.Event {
        if (!self.active) return error.TerminalClosed;
        if (self.stopped()) return error.EndOfStream;
        if (self.pending_pos < self.pending_len) {
            const ev = self.pending[self.pending_pos];
            self.pending_pos += 1;
            if (self.pending_pos == self.pending_len) {
                self.pending_pos = 0;
                self.pending_len = 0;
            }
            return ev;
        }
        return self.readEvent(timeout_ms);
    }

    fn readEvent(self: *Self, timeout_ms: i32) !?input.Event {
        const deadline = if (timeout_ms < 0) forever else self.clock.read() +| (@as(u64, @intCast(timeout_ms)) * ms);
        var polled = false;
        while (true) {
            if (self.stopped()) return error.EndOfStream;
            if (self.buffered()) |e| {
                if (!self.discarding_paste) return e;
                if (e == .paste_end) {
                    self.discarding_paste = false;
                    return error.PasteResumed;
                }
                continue;
            }
            const now = self.clock.read();
            var escape_deadline = self.sequenceDeadline();
            if (now >= escape_deadline) {
                escape_deadline = forever;
                if (self.parser.timeout()) |event| return event;
                if (self.parser.drain()) |event| return event;
            }
            if (polled and now >= deadline) return null;
            const wake = if (self.guard != null) now +| 100 * ms else forever;
            const delay = pollDelay(now, @min(deadline, escape_deadline, wake));
            var fds = [_]posix.pollfd{.{ .fd = posix.STDIN_FILENO, .events = posix.POLL.IN, .revents = 0 }};
            polled = true;
            if (try posix.poll(&fds, delay) == 0) continue;
            // POLLIN and POLLHUP may coexist. Drain readable input first.
            if (fds[0].revents & posix.POLL.IN == 0) return error.EndOfStream;
            self.used = posix.read(posix.STDIN_FILENO, &self.bytes) catch |err| switch (err) {
                error.WouldBlock => continue,
                else => return err,
            };
            self.cursor = 0;
            if (self.used == 0) return error.EndOfStream;
            if (self.guard != null and self.parser.inPaste() and self.used == 1 and
                self.bytes[0] == 3 and self.clock.read() -| self.last_input >= 500 * ms)
            {
                self.cursor = self.used;
                self.last_input = self.clock.read();
                if (self.discarding_paste) {
                    self.parser.reset();
                    self.discarding_paste = false;
                    return error.PasteResumed;
                }
                // Keep discarding through the terminator or a second,
                // deliberate recovery gesture. Never replay bytes as keys.
                self.parser.restartPaste();
                self.discarding_paste = true;
                return error.PasteInterrupted;
            }
        }
    }
};

/// Output used by the built-in loops. Raw writer() keeps its original type.
pub fn frameWriter(tty: *Terminal) if (builtin.os.tag == .windows) std.fs.File.Writer else PosixTerminal.FrameWriter {
    if (builtin.os.tag == .windows) return tty.writer();
    return .{ .context = tty };
}

/// Share one bounded wait for Kitty repair, deletion and VT mode resets.
pub fn beginCleanup(tty: *Terminal) void {
    if (builtin.os.tag != .windows and tty.guard != null and tty.cleanup_deadline == null)
        tty.cleanup_deadline = tty.clock.read() +| 80 * ms;
}

pub fn stopRequested(tty: *const Terminal) bool {
    return builtin.os.tag != .windows and tty.stopped();
}

/// Convert a monotonic deadline in ns to a bounded poll timeout in ms.
pub fn pollDelay(now: u64, deadline: u64) i32 {
    if (deadline == forever) return -1;
    const remaining = deadline -| now;
    return @intCast(@min((remaining +| (ms - 1)) / ms, std.math.maxInt(i32)));
}

fn rawMode(saved: posix.termios) posix.termios {
    var raw = saved;
    raw.iflag.IGNBRK = false;
    raw.iflag.BRKINT = false;
    raw.iflag.PARMRK = false;
    raw.iflag.ISTRIP = false;
    raw.iflag.INLCR = false;
    raw.iflag.IGNCR = false;
    raw.iflag.ICRNL = false;
    raw.iflag.IXON = false;
    raw.oflag.OPOST = false;
    raw.lflag.ECHO = false;
    raw.lflag.ECHONL = false;
    raw.lflag.ICANON = false;
    raw.lflag.ISIG = false;
    raw.lflag.IEXTEN = false;
    raw.cflag.PARENB = false;
    raw.cflag.CSIZE = .CS8;
    raw.cc[@intFromEnum(posix.V.MIN)] = 1;
    raw.cc[@intFromEnum(posix.V.TIME)] = 0;
    return raw;
}

/// Emit the VT session flags paired by both native backends.
pub fn writeModes(out: anytype, flags: Options, enable: bool) !void {
    if (enable) {
        if (flags.alt_screen) try out.writeAll("\x1b[?1049h");
        try out.writeAll("\x1b[?25l\x1b[?7l");
        if (flags.paste) try out.writeAll("\x1b[?2004h");
        if (flags.focus) try out.writeAll("\x1b[?1004h");
        if (flags.mouse) try out.writeAll("\x1b[?1006h\x1b[?1002h");
    } else {
        try out.writeAll("\x1b[0m");
        if (flags.mouse) try out.writeAll("\x1b[?1002l\x1b[?1006l");
        if (flags.focus) try out.writeAll("\x1b[?1004l");
        if (flags.paste) try out.writeAll("\x1b[?2004l");
        try out.writeAll("\x1b[?7h\x1b[?25h");
        if (flags.alt_screen) try out.writeAll("\x1b[?1049l");
    }
}

test "poll rounds up, saturates and handles infinite waits" {
    try std.testing.expectEqual(@as(i32, -1), pollDelay(1, forever));
    try std.testing.expectEqual(@as(i32, 0), pollDelay(2, 1));
    try std.testing.expectEqual(@as(i32, 1), pollDelay(2, 3));
    try std.testing.expectEqual(@as(i32, 2), pollDelay(2, 2 + 2 * ms));
    try std.testing.expectEqual(@as(i32, 3), pollDelay(2, 3 + 2 * ms));
    try std.testing.expectEqual(std.math.maxInt(i32), pollDelay(0, forever - 1));
}

test "VT modes are paired and disabled features untouched" {
    var buf: [96]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    const basic = Options{ .alt_screen = false, .paste = false };
    try writeModes(stream.writer(), basic, true);
    try writeModes(stream.writer(), basic, false);
    try std.testing.expectEqualStrings("\x1b[?25l\x1b[?7l\x1b[0m\x1b[?7h\x1b[?25h", stream.getWritten());
    const all = Options{ .mouse = true, .focus = true };
    inline for (.{ true, false }) |on| {
        stream.reset();
        try writeModes(stream.writer(), all, on);
        inline for (.{ "1049", "2004", "1004", "1006", "1002" }) |id| {
            const token = "\x1b[?" ++ id ++ if (on) "h" else "l";
            try std.testing.expect(std.mem.indexOf(u8, stream.getWritten(), token) != null);
        }
    }
}

test "raw mode keeps input unmodified and uses a blocking one-byte minimum" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var initial = std.mem.zeroes(posix.termios);
    initial.iflag.ICRNL = true;
    initial.iflag.IXON = true;
    initial.lflag.ECHO = true;
    initial.lflag.ICANON = true;
    initial.lflag.ISIG = true;
    const raw = rawMode(initial);
    try std.testing.expect(!raw.iflag.ICRNL and !raw.iflag.IXON);
    try std.testing.expect(!raw.lflag.ECHO and !raw.lflag.ICANON and !raw.lflag.ISIG);
    try std.testing.expectEqual(1, raw.cc[@intFromEnum(posix.V.MIN)]);
    try std.testing.expectEqual(0, raw.cc[@intFromEnum(posix.V.TIME)]);
}

test "buffered input, drain order and closed state" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    std.testing.refAllDecls(Terminal);
    var terminal = Terminal{
        .options = .{},
        .saved = std.mem.zeroes(posix.termios),
        .clock = try std.time.Timer.start(),
    };
    const packet = "\x1b[A\x1b[200~\x1b[2!\x1b[201~z";
    @memcpy(terminal.bytes[0..packet.len], packet);
    terminal.used = packet.len;
    try std.testing.expectEqual(input.Code.up, (try terminal.next(0)).?.key.code);
    try std.testing.expect((try terminal.next(0)).? == .paste_begin);
    for ("\x1b[2!") |b| try std.testing.expectEqual(b, (try terminal.next(0)).?.paste_byte);
    try std.testing.expect((try terminal.next(0)).? == .paste_end);
    try std.testing.expectEqual('z', (try terminal.next(0)).?.key.cp);
    terminal.options.escape_ms = 0;
    terminal.bytes[0] = 0xc3;
    terminal.bytes[1] = 0x1b;
    terminal.used = 2;
    terminal.cursor = 0;
    try std.testing.expectEqual(0xfffd, (try terminal.next(0)).?.key.cp);
    try std.testing.expectEqual(input.Code.escape, (try terminal.next(0)).?.key.code);
    terminal.active = false;
    terminal.deinit();
    try std.testing.expectError(error.TerminalClosed, terminal.next(0));
    try std.testing.expectError(error.TerminalClosed, terminal.size());
}

test "a split scalar gets its own grace period from the end of buffered input" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const t = std.testing;
    var tty = Terminal{
        .options = .{ .escape_ms = 25, .unicode_ms = 450 },
        .saved = std.mem.zeroes(posix.termios),
        .clock = try std.time.Timer.start(),
    };
    @memcpy(tty.bytes[0..3], "a海"[0..3]);
    tty.used = 3;
    try t.expectEqual('a', tty.buffered().?.key.cp);
    tty.last_input = forever;
    try t.expect(tty.buffered() == null);
    try t.expect(tty.last_input != forever);
    try t.expectEqual(tty.last_input + 450 * ms, tty.sequenceDeadline());
    tty.bytes[3] = "海"[2];
    tty.bytes[4] = 27;
    tty.used = 5;
    try t.expectEqual('海', tty.buffered().?.key.cp);
    try t.expect(tty.buffered() == null);
    try t.expectEqual(tty.last_input + 25 * ms, tty.sequenceDeadline());
    const at = tty.last_input;
    try t.expect(tty.buffered() == null);
    try t.expectEqual(at, tty.last_input);
}

test {
    _ = windows_backend;
}

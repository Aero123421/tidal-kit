//! Single-owner terminal driver (POSIX or Windows console). No allocator.
//! Process signal handling requires explicit standalone opt-in. Use a single
//! owner of the selected TTY until deinit. Do not copy an open Terminal.
//!
//! Call viewport(&tty) each frame and give next() a finite timeout for
//! animation and resize polling. A resize is not an input event. Ctrl+C is delivered as a
//! key in raw mode. Normal exits and returned errors can run deferred cleanup,
//! but hard termination or a panic can leave the terminal in raw mode.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const standalone = @import("standalone.zig");
const render = @import("renderer.zig");
const Waker = @import("waker.zig");
const input = @import("input.zig");
const pointer = @import("pointer.zig");
pub const MousePixels = pointer.Mode;
const ms = std.time.ns_per_ms;
const forever = std.math.maxInt(u64);

/// Write complete UTF-8 text after the terminal session ends. Attached
/// Win32 consoles receive UTF-16 regardless of the restored code page.
/// Files, pipes and POSIX terminals receive the original bytes. This
/// routine does not escape control codes or append a newline.
pub fn writeUtf8(file: std.fs.File, text: []const u8) !void {
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    if (builtin.os.tag == .windows) return @import("windows.zig").writeUtf8(file, text);
    return file.writeAll(text);
}

/// Display name for usage messages. Pass argv[0] and a printable default.
/// Borrows the basename (without a Windows .exe suffix) or the default.
pub fn commandName(arg0: ?[]const u8, fallback: []const u8) []const u8 {
    return displayName(arg0 orelse return fallback, fallback, builtin.os.tag == .windows);
}

fn displayName(path: []const u8, fallback: []const u8, windows: bool) []const u8 {
    var name = if (windows) std.fs.path.basenameWindows(path) else std.fs.path.basenamePosix(path);
    if (windows and std.ascii.endsWithIgnoreCase(name, ".exe")) name = name[0 .. name.len - 4];
    const unicode = @import("unicode.zig");
    const view = std.unicode.Utf8View.init(name) catch return fallback;
    var it = view.iterator();
    var visible = false;
    while (it.nextCodepoint()) |cp| {
        const safe = if (visible) unicode.continuation(cp) else unicode.scalar(cp);
        if (safe != cp) return fallback;
        if (!unicode.spaceSeparator(cp)) visible = true;
    }
    return if (visible) name else fallback;
}

/// Format short messages for writeUtf8, including on Windows consoles.
/// Buffers the complete message, using the page allocator above 512 bytes.
/// Use bounded chunks instead for large or unbounded output.
pub fn printUtf8(file: std.fs.File, comptime fmt: []const u8, args: anytype) !void {
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt, args) catch {
        const a = std.heap.page_allocator;
        const longer = try std.fmt.allocPrint(a, fmt, args);
        defer a.free(longer);
        return writeUtf8(file, longer);
    };
    return writeUtf8(file, text);
}

test "command names respect native separators and reject unsafe terminal text" {
    const t = std.testing;
    try t.expectEqualStrings("jobs", commandName(null, "jobs"));
    try t.expectEqualStrings("pick 日本語", displayName("C:\\My Apps\\pick 日本語.EXE", "jobs", true));
    try t.expectEqualStrings("pick.exe", displayName("/tmp/pick.exe", "jobs", false));
    try t.expectEqualStrings("a\\b", displayName("/tmp/a\\b", "jobs", false));
    for ([_][]const u8{ "", "/", "  ", "\u{3000}", "\u{200d}", "x\n", "bad\x1b[31m", "a\x7f", "b\xc2\x9b", "c\u{202e}", "d\xff" }) |name|
        try t.expectEqualStrings("jobs", commandName(name, "jobs"));
}

test "formatted terminal messages validate UTF-8 before writing short or long output" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile("out", .{ .read = true });
    defer file.close();
    try t.expectError(error.InvalidUtf8, printUtf8(file, "bad {s}", .{"\xff"}));
    try t.expectError(error.InvalidUtf8, printUtf8(file, "{s}", .{"a" ** 512 ++ "\xff"}));
    try printUtf8(file, "usage: {s}\n", .{"選択"});
    try printUtf8(file, "{s}", .{"海" ** 180});
    try file.seekTo(0);
    const data = try file.readToEndAlloc(t.allocator, 1024);
    defer t.allocator.free(data);
    try t.expectEqualStrings("usage: 選択\n" ++ "海" ** 180, data);
}

pub const Size = struct { w: usize, h: usize };

/// Maximum grid for output-only progress on a fresh line. Reserve a
/// column for normal wrapping. Never change device modes or query stdin.
/// Return null for files, pipes, TERM=dumb, unknown dimensions and Win32
/// consoles without VT processing. Check again before drawing after a resize.
pub fn liveSize(file: std.fs.File) ?Size {
    var term: [128]u8 = undefined;
    if (std.ascii.eqlIgnoreCase(@import("environment.zig").get("TERM", &term), "dumb")) return null;
    const screen: Size = if (builtin.os.tag == .windows)
        windows_backend.outputSize(file) orelse return null
    else size: {
        const ws = PosixTerminal.windowFor(file.handle) catch return null;
        break :size .{ .w = ws.col, .h = ws.row };
    };
    if (screen.w < 2 or screen.h == 0) return null;
    return .{ .w = screen.w - 1, .h = screen.h };
}

pub const Options = struct {
    alt_screen: bool = true,
    /// Use /dev/tty in a foreground Linux or macOS process, or CONIN$ and
    /// CONOUT$ in an attached Windows console. Leave stdin and stdout alone.
    controlling_tty: bool = false,
    /// Values 1..8192 reserve up to this many rows from the current blank line
    /// down. Overrides alt_screen. POSIX cells only, without mouse tracking.
    /// Use terminal.present() for manual rendering.
    inline_rows: u16 = 0,
    /// Report button presses, releases, button drags, and wheel events.
    mouse: bool = false,
    /// With mouse enabled, include unpressed motion (button = .none).
    hover: bool = false,
    /// With mouse enabled, request subcell input. Uses cell events unless
    /// both the pixel protocol and integral cell dimensions are confirmed.
    mouse_pixels: MousePixels = .off,
    focus: bool = false,
    /// Request bracketed paste. This is a framing hint, not authentication.
    paste: bool = true,
    /// Maximum idle time in an incomplete escape sequence.
    escape_ms: u16 = 35,
    /// Separate grace period for a split UTF-8 scalar or UTF-16 surrogate
    /// pair, e.g. over SSH. Does not affect standalone Escape latency.
    unicode_ms: u16 = 500,
    /// Standalone apps can interrupt a stalled bracketed paste with an
    /// isolated Ctrl+C after 500 ms of silence. Embedded hosts opt out by default.
    /// On POSIX, scope SIGTERM, SIGHUP and SIGINT handlers to this foreground
    /// session and use interruptible frame output.
    /// SIGWINCH also invalidates the next viewport, even at the same size.
    /// Yield to the shell on SIGTSTP and repaint in the foreground on SIGCONT.
    standalone: bool = false,
    /// Recognize an isolated Ctrl+C after 500 ms of silence inside a
    /// bracketed paste without taking ownership of process signals.
    /// Also enabled by standalone. Leave off for byte-exact pastes.
    interrupt_paste: bool = false,
    /// Standalone viewers where Q and Ctrl+C always quit. Inspect bounded
    /// input while a stalled frame waits for room, without calling the model.
    /// Only on a full queue, adjacent moves with the same button and
    /// modifiers share a slot and keep their most recent position.
    quit_during_output: bool = false,

    pub fn canInterruptPaste(self: Options) bool {
        return self.standalone or self.interrupt_paste;
    }
};

const windows_backend = @import("windows.zig");
pub const Terminal = if (builtin.os.tag == .windows) windows_backend.Terminal else PosixTerminal;

extern "c" fn tcgetpgrp(fd: c_int) posix.pid_t;
extern "c" fn getpgrp() posix.pid_t;

// A harness can attach a PTY without making it the controlling terminal.
// In that case ordinary stdio has no job-control group to compare against.
fn foreground(fd: posix.fd_t, private: bool) !bool {
    if (builtin.os.tag != .linux and builtin.os.tag != .macos) return true;
    const syscall = builtin.os.tag == .linux and !builtin.link_libc;
    while (true) {
        // A disconnected Linux PTY may report EIO, including during
        // teardown. Zig 0.14's posix.tcgetpgrp treats it as unexpected.
        var group: posix.pid_t = undefined;
        const result = if (syscall) std.os.linux.tcgetpgrp(fd, &group) else blk: {
            group = tcgetpgrp(fd);
            break :blk group;
        };
        switch (posix.errno(result)) {
            .SUCCESS => return if (syscall)
                group > 0 and @as(usize, @intCast(group)) == std.os.linux.syscall1(.getpgid, 0)
            else
                group == getpgrp(),
            .INTR => continue,
            .NOTTY => return if (private) error.NotATerminal else true,
            else => return error.NotATerminal,
        }
    }
}

fn openControlling() !posix.fd_t {
    if (builtin.os.tag != .linux and builtin.os.tag != .macos) return error.UnsupportedTerminalOptions;

    // No controlling terminal normally gives ENXIO. Zig 0.14's posix.open
    // treats that as an unexpected errno, logging diagnostics in debug builds.
    const fd: posix.fd_t = while (true) {
        const rc = posix.system.open("/dev/tty", .{
            .ACCMODE = .RDWR,
            .CLOEXEC = true,
            .NOCTTY = true,
            .NONBLOCK = true,
        }, @as(posix.mode_t, 0));
        switch (posix.errno(rc)) {
            .INTR => continue,
            .SUCCESS => break @intCast(rc),
            .MFILE => return error.ProcessFdQuotaExceeded,
            .NFILE => return error.SystemFdQuotaExceeded,
            .ACCES, .PERM => return error.AccessDenied,
            else => return error.NotATerminal,
        }
    };
    errdefer posix.close(fd);
    if (fd > posix.STDERR_FILENO) return fd;
    // A caller may have deliberately closed one of its standard streams.
    const dup_cloexec = if (builtin.os.tag == .linux) 1030 else posix.F.DUPFD_CLOEXEC;
    const private = try posix.fcntl(fd, dup_cloexec, 3);
    posix.close(fd);
    return @intCast(private);
}

// Darwin's poll uses kqueue, which rejects the indirect /dev/tty device.
// select forwards readiness to the actual controlling terminal instead.
// The extended Darwin ABI accepts sets larger than FD_SETSIZE (1024).
const DarwinFdSet = struct {
    const capacity = 10240; // Darwin OPEN_MAX
    words: [capacity / 32]u32 = @splat(0),

    fn set(self: *DarwinFdSet, fd: usize) void {
        self.words[fd / 32] |= @as(u32, 1) << @intCast(fd % 32);
    }

    fn has(self: *const DarwinFdSet, fd: usize) bool {
        return self.words[fd / 32] & (@as(u32, 1) << @intCast(fd % 32)) != 0;
    }
};

extern "c" fn @"select$DARWIN_EXTSN"(n: c_int, reads: [*]u32, writes: [*]u32, except: ?[*]u32, timeout: ?*posix.timeval) c_int;

fn waitControlling(fds: []posix.pollfd, timeout: i32) !usize {
    var reads = DarwinFdSet{};
    var writes = DarwinFdSet{};
    var n: c_int = 0;
    for (fds) |*p| {
        p.revents = 0;
        if (p.fd < 0) continue;
        if (p.fd >= DarwinFdSet.capacity) return error.SystemResources;
        const fd: usize = @intCast(p.fd);
        if (p.events & posix.POLL.IN != 0) reads.set(fd);
        if (p.events & posix.POLL.OUT != 0) writes.set(fd);
        n = @max(n, p.fd + 1);
    }
    var tv = posix.timeval{ .sec = @divTrunc(timeout, 1000), .usec = @rem(timeout, 1000) * 1000 };
    const rc = @"select$DARWIN_EXTSN"(n, &reads.words, &writes.words, null, if (timeout < 0) null else &tv);
    switch (posix.errno(rc)) {
        .SUCCESS => {},
        .INTR => return 0, // Let the caller recheck cancellation and its deadline.
        .BADF => return error.EndOfStream,
        else => return error.SystemResources,
    }
    for (fds) |*p| {
        if (p.fd < 0) continue;
        const fd: usize = @intCast(p.fd);
        if (reads.has(fd)) p.revents |= p.events & posix.POLL.IN;
        if (writes.has(fd)) p.revents |= p.events & posix.POLL.OUT;
    }
    return @intCast(rc);
}

// This FIFO is only used by loops that inspect input while writing.
// A stalled mouse stream must leave room behind it for a quit key.
const ReadAhead = struct {
    const capacity = 128;
    const Entry = struct { event: input.Event, first: bool };
    entries: [capacity]Entry = undefined,
    first: bool = true,
    after_press: bool = false,
    head: usize = 0,
    len: usize = 0,

    fn full(self: *const ReadAhead) bool {
        return self.len == capacity;
    }

    fn push(self: *ReadAhead, ev: input.Event, coalesce: bool) void {
        std.debug.assert(!self.full());
        self.entries[(self.head + self.len) % capacity] = .{ .event = ev, .first = self.first };
        self.first = false;
        self.len += 1;
        if (!coalesce or !self.full()) return;

        // An EAGAIN may last only a few microseconds, even on a local PTY.
        // Keep every sample until the read-ahead space is actually exhausted.
        // Compact in place, handling wrapped runs as one sequence.
        var kept: usize = 1;
        for (1..capacity) |i| {
            const entry = self.entries[(self.head + i) % capacity];
            const current = entry.event;
            const last = &self.entries[(self.head + kept - 1) % capacity].event;
            if (current == .mouse and current.mouse.kind == .move and last.* == .mouse and
                last.mouse.kind == .move and last.mouse.button == current.mouse.button and
                std.meta.eql(last.mouse.mods, current.mouse.mods))
            {
                last.* = current;
            } else {
                if (kept != i) self.entries[(self.head + kept) % capacity] = entry;
                kept += 1;
            }
        }
        self.len = kept;
    }

    pub fn startsInPaste(self: *const ReadAhead) bool {
        if (self.len == 0) return false;
        const first = self.entries[self.head].event;
        return first == .paste_byte or first == .paste_end;
    }

    // Output pressure can leave decoded events ahead of the unread bytes.
    // On resize retire entire unstarted pastes. For a started paste keep
    // the matching end event even when suppressing adjacent Enter keys.
    pub fn retire(self: *ReadAhead, boundary: *@import("input_boundary.zig").Boundary, comptime kind: enum { mouse, paste, tail }) void {
        if (self.len == 0) return;
        // Each pass runs in FIFO order. A trailing guard belongs to the
        // unread bytes, never to the first key of an earlier queued read.
        const tail = boundary.skip_enter;
        boundary.skip_enter = self.after_press;
        self.after_press = false;
        var kept: usize = 0;
        var separated = false;
        for (0..self.len) |i| {
            var entry = self.entries[(self.head + i) % capacity];
            const ev = entry.event;
            if (entry.first) boundary.skip_enter = false;
            // Filtering a mouse report must not make a later key appear
            // adjacent to an earlier paste in the next retirement pass.
            entry.first = entry.first or separated;
            separated = true;
            if (boundary.adjacentSubmit(ev)) continue;
            switch (ev) {
                .mouse => |m| if (kind == .mouse and !boundary.pointer(m, m.kind == .press)) continue,
                .paste_begin => if (kind == .paste) {
                    boundary.dropping = true;
                    continue;
                },
                .paste_byte, .paste_end => if ((kind == .paste or (kind == .tail and boundary.orphaned)) and
                    !boundary.deliver(ev)) continue,
                else => {},
            }
            self.entries[(self.head + kept) % capacity] = entry;
            kept += 1;
            separated = false;
        }
        self.len = kept;
        boundary.skip_enter = tail or (!self.first and boundary.skip_enter);
        self.first = self.first or separated;
    }

    fn pop(self: *ReadAhead) ?input.Event {
        if (self.len == 0) return null;
        const ev = self.entries[self.head].event;
        self.head = (self.head + 1) % capacity;
        self.len -= 1;
        return ev;
    }
};

const PosixTerminal = struct {
    const Self = @This();
    options: Options,
    private_fd: ?posix.fd_t = null,
    // Embedded stdio hosts keep their descriptors' original blocking mode.
    private_output: ?posix.fd_t = null,
    external_stop: std.atomic.Value(bool) = .init(false),
    ctrl_c_during_output: bool = false,
    entry: enum { unsent, partial, ready } = .ready,
    frame_pressure_since: ?u64 = null,
    cancel_output: ?*Waker = null,
    signals: ?SignalPipe = null,
    last_window: ?Size = null,
    saved: posix.termios,
    clock: std.time.Timer,
    parser: input.Parser = .{},
    boundary: @import("input_boundary.zig").Boundary = .{},
    tracking: pointer.Tracker = .{},
    bytes: [2048]u8 = undefined,
    input_generation: usize = 0,
    cursor: usize = 0,
    used: usize = 0,
    last_input: u64 = 0,
    active: bool = true,
    suspended: bool = false,
    guard: ?standalone.Guard = null,
    cleanup_deadline: ?u64 = null,
    cancelled: bool = false,
    discarding_paste: bool = false,
    pending: ReadAhead = .{},

    // A host runtime can deliver a signal as one byte on its own self-pipe.
    // Its language-level handler may be deferred until the foreign call
    // returns. Consume bounded batches even while the terminal cannot write.
    const SignalPipe = struct {
        fd: posix.fd_t,
        stop_mask: u32,

        fn valid(fd: posix.fd_t) bool {
            if (fd < 3) return false;
            const flags: u32 = while (true) {
                const rc = posix.system.fcntl(fd, posix.F.GETFL, @as(usize, 0));
                switch (posix.errno(rc)) {
                    .INTR => continue,
                    .SUCCESS => break @intCast(rc),
                    else => return false,
                }
            };
            const mode: posix.O = @bitCast(flags);
            if (!mode.NONBLOCK or mode.ACCMODE != .RDONLY) return false;
            const st = posix.fstat(fd) catch return false;
            return posix.S.ISFIFO(st.mode);
        }
    };

    fn drainSignals(self: *Self) !void {
        const pipe = self.signals orelse return;
        var bytes: [1024]u8 = undefined;
        const n = posix.read(pipe.fd, &bytes) catch |err| switch (err) {
            error.WouldBlock => return,
            else => return err,
        };
        if (n == 0) self.signals = null;
        for (bytes[0..n]) |sig| {
            if (sig < 32 and (pipe.stop_mask >> @intCast(sig)) & 1 != 0) {
                self.cancelled = true;
                return error.TerminalStopped;
            }
        }
    }

    fn inputFd(self: *const Self) posix.fd_t {
        return self.private_fd orelse posix.STDIN_FILENO;
    }

    fn outputFd(self: *const Self) posix.fd_t {
        return self.private_fd orelse posix.STDOUT_FILENO;
    }

    /// Enter raw mode. Input pending at the mode switch is flushed.
    /// Immediately pair with defer terminal.deinit().
    pub fn init(options: Options) !Self {
        var self: Self = undefined;
        try self.openInto(options, null, null);
        return self;
    }

    // null means a manual Terminal owner, without a loop to consume a stop.
    noinline fn openInto(self: *Self, options: Options, ctrl_c: ?bool, cancel: ?*Waker) !void {
        if (options.inline_rows > @import("core.zig").Grid.max_axis) return error.InvalidSize;
        if (options.inline_rows != 0 and options.mouse) return error.InlineMouseUnsupported;
        const clock = try std.time.Timer.start();
        const private = options.controlling_tty;
        if (!private and (!posix.isatty(posix.STDIN_FILENO) or !posix.isatty(posix.STDOUT_FILENO)))
            return error.NotATerminal;
        const fd = if (private) try openControlling() else posix.STDIN_FILENO;
        self.* = blk: {
            errdefer if (private) posix.close(fd);
            // A background tcsetattr can stop the job or, if SIGTTOU is
            // ignored, silently put the foreground shell into raw mode.
            if (!try foreground(fd, private)) return error.NotForeground;
            const saved = try posix.tcgetattr(fd);
            var guard = if (options.standalone) try standalone.Guard.install(if (private) fd else null) else null;
            errdefer if (guard) |*g| g.release() catch {};
            const output = if (private or guard != null) null else standalone.independentOutput();
            errdefer if (output) |out| posix.close(out);
            const interruptible = private or guard != null or output != null;
            if (interruptible) standalone.flushInput(fd);
            try posix.tcsetattr(fd, if (interruptible) .NOW else .FLUSH, rawMode(saved));
            break :blk Self{
                .options = options,
                .private_fd = if (private) fd else null,
                .private_output = output,
                .saved = saved,
                .clock = clock,
                .guard = guard,
                .entry = if (interruptible) .unsent else .partial,
                .ctrl_c_during_output = ctrl_c orelse false,
                .cancel_output = cancel,
            };
        };
        errdefer self.deinit();
        if (self.enterModes()) |_| {
            self.entry = .ready;
        } else |err| {
            if (err != error.TerminalStopped) return err;
            if (ctrl_c == null) {
                try self.restore();
                return err;
            }
            // A managed loop observes the stop before its first draw and
            // restores the tty on its usual exit path, including pull hosts.
            self.cancelled = true;
        }
        self.cancel_output = null;
    }

    fn enterModes(self: *Self) !void {
        self.tracking = .{};
        if (self.options.mouse and self.options.mouse_pixels != .off) {
            if (originFor(self.options)) |origin| {
                if (self.pixelGrid() != null) self.tracking = pointer.Tracker.start(origin, self.clock.read());
            }
        }
        try self.setModes(true);
    }

    /// Restore saved termios and return the VT modes touched here to their
    /// conventional shell defaults. Both are attempted even if output fails.
    pub fn restore(self: *Self) !void {
        if (!self.active) return;
        defer self.active = false;
        defer if (self.private_fd) |fd| posix.close(fd);
        defer if (self.private_output) |fd| posix.close(fd);
        const modes = if (!self.suspended) self.leaveModes() else {};
        const flags = if (self.guard) |*guard| guard.release() else {};
        try modes;
        try flags;
    }

    fn leaveModes(self: *Self) !void {
        if (!try foreground(self.inputFd(), self.private_fd != null)) return error.NotForeground;
        beginCleanup(self);
        // A stop before the first successful write needs only termios
        // restoration. Partial setup must still attempt all VT resets.
        const output = if (self.entry == .unsent) {} else self.setModes(false);
        if (self.interruptibleFd() != null) {
            standalone.flushInput(self.inputFd());
            try posix.tcsetattr(self.inputFd(), .NOW, self.saved);
            if (builtin.os.tag == .macos and self.saved.lflag.ICANON and !self.saved.lflag.PENDIN) {
                // Darwin sets PENDIN when TCSANOW restores canonical input.
                // Ask the line discipline to process it without reading any
                // user bytes or waiting for output to drain (TCSAFLUSH).
                const FIONREAD = 0x4004667f; // _IOR('f', 127, int)
                var available: c_int = 0;
                _ = std.c.ioctl(self.inputFd(), FIONREAD, &available);
            }
            // Saturated output cannot accept VT cleanup. After the
            // shared deadline, termios takes priority over further writes.
            output catch |err| if (err != error.WouldBlock or self.guard == null) return err;
        } else {
            try posix.tcsetattr(self.inputFd(), .FLUSH, self.saved);
            try output;
        }
    }

    // Only at an input or viewport boundary, never inside a partial write
    // or a signal handler. Keep the application and its input parser alive.
    fn serviceJob(self: *Self) !bool {
        const g = if (self.guard) |*guard| guard else return false;
        switch (g.takeJob()) {
            .running => return false,
            .suspend_requested => {
                try self.leaveModes();
                self.cleanup_deadline = null;
                self.suspended = true;
                try g.pause();
            },
            .continued => {}, // SIGSTOP bypassed the normal suspend path.
        }
        // "bg" sends SIGCONT too. Stay stopped until the shell actually
        // gives us the terminal. Never change the foreground process group.
        while (!g.stopped() and !try foreground(self.inputFd(), self.private_fd != null))
            try posix.raise(posix.SIG.STOP);
        if (g.stopped()) return true;
        try g.resumed();
        try posix.tcsetattr(self.inputFd(), .NOW, rawMode(self.saved));
        if (!self.suspended and self.tracking.touched) try frameWriter(self).writeAll(pointer.reset);
        self.suspended = false;
        try self.enterModes();
        return true;
    }

    /// Idempotent best-effort cleanup. Use restore() to check for errors.
    pub fn deinit(self: *Self) void {
        self.restore() catch {};
    }

    /// Raw byte sink, intended for renderer output only. Route untrusted
    /// strings through Canvas.text, never directly through this writer.
    pub fn writer(self: *const Self) std.fs.File.Writer {
        return (std.fs.File{ .handle = self.outputFd() }).writer();
    }

    fn stopped(self: *const Self) bool {
        return self.external_stop.load(.acquire) or self.cancelled or if (self.guard) |*guard| guard.stopped() else false;
    }

    fn interruptibleFd(self: *const Self) ?posix.fd_t {
        if (self.guard) |*g| return g.out;
        return self.private_fd orelse self.private_output;
    }

    const FrameWriter = std.io.Writer(*Self, anyerror, writeFrame);

    fn poll(self: *const Self, fds: []posix.pollfd, timeout: i32) !usize {
        if (builtin.os.tag == .macos and self.private_fd != null) return waitControlling(fds, timeout);
        return standalone.poll(fds, timeout);
    }

    fn writeFrame(self: *Self, bytes: []const u8) !usize {
        if (!self.active or self.suspended) return error.TerminalClosed;
        const fd = self.interruptibleFd() orelse return self.writer().write(bytes);
        var stalled_since: ?u64 = null;
        while (true) {
            if (self.cleanup_deadline == null and self.stopped()) return error.TerminalStopped;
            const written = posix.write(fd, bytes) catch |err| switch (err) {
                error.WouldBlock => {
                    if (self.cleanup_deadline) |deadline| {
                        const delay = pollDelay(self.clock.read(), deadline);
                        if (delay == 0) return error.WouldBlock;
                        var fds = [_]posix.pollfd{.{ .fd = fd, .events = posix.POLL.OUT, .revents = 0 }};
                        // EINTR also wakes a standalone poll. Recheck the
                        // absolute deadline before giving up on cleanup.
                        _ = try self.poll(&fds, delay);
                    } else {
                        // Bound a complete loss of progress even during entry
                        // before a host has a live session to cancel.
                        const now = self.clock.read();
                        if (stalled_since == null) stalled_since = now;
                        const stalled = now -| stalled_since.?;
                        if ((self.entry != .ready or self.guard == null) and stalled >= 2 * std.time.ns_per_s) return error.OutputStalled;
                        // A slow reader can make progress every few milliseconds
                        // for an entire multi-megabyte frame. Progress restarts
                        // the no-output timeout but not the Ctrl+C grace period.
                        if (self.frame_pressure_since == null) self.frame_pressure_since = now;
                        try self.waitOutput(fd, now -| self.frame_pressure_since.?);
                    }
                    continue;
                },
                else => return err,
            };
            if (self.entry == .unsent and written != 0) self.entry = .partial;
            return written;
        }
    }

    // Only read ahead for models with unconditional quit keys. Do not run
    // application callbacks recursively in the middle of a presentation.
    fn waitOutput(self: *Self, fd: posix.fd_t, pressure: u64) !void {
        try self.drainSignals();
        // Only a one-shot picker's waker signals cancellation. Worker
        // notifications must remain available to the next event batch.
        if (self.cancel_output) |cancel| if (try cancel.take()) {
            self.cancelled = true;
            return error.TerminalStopped;
        };
        const viewer = self.options.quit_during_output;
        const inspect = (viewer or (self.ctrl_c_during_output and pressure >= 64 * ms)) and !self.pending.full();
        var fds = [_]posix.pollfd{
            .{ .fd = fd, .events = posix.POLL.OUT, .revents = 0 },
            .{ .fd = self.inputFd(), .events = posix.POLL.IN, .revents = 0 },
        };
        const buffered_input = self.cursor != self.used or self.parser.retry != null;
        const count: usize = if (inspect) 2 else 1;
        _ = try self.poll(fds[0..count], if (inspect and buffered_input) 0 else 32);
        if (fds[0].revents & (posix.POLL.HUP | posix.POLL.ERR | posix.POLL.NVAL) != 0) return error.OutputDisconnected;
        if (!inspect or (!buffered_input and fds[1].revents == 0)) return;
        // Recheck output even if every event replaces a previous move.
        for (0..ReadAhead.capacity) |_| {
            if (self.pending.full()) return;
            const ev = (self.readEvent(0, null, true) catch |err| switch (err) {
                error.EndOfStream, error.PasteInterrupted => {
                    self.cancelled = true;
                    return error.TerminalStopped;
                },
                else => return err,
            }) orelse return;
            if (ev == .key and (ev.key.isCtrl('c') or
                (viewer and ev.key.code == .char and !ev.key.mods.ctrl and !ev.key.mods.alt and (ev.key.cp == 'q' or ev.key.cp == 'Q'))))
            {
                self.cancelled = true;
                return error.TerminalStopped;
            }
            self.pending.push(ev, viewer);
        }
    }

    fn originFor(options: Options) ?u1 {
        switch (options.mouse_pixels) {
            .off => return null,
            .zero_based => return 0,
            .one_based => return 1,
            .auto => {
                const environment = @import("environment.zig");
                if (options.controlling_tty or !environment.has("KITTY_WINDOW_ID") or
                    environment.remote() or environment.multiplexer()) return null;
                var buf: [96]u8 = undefined;
                const term = environment.get("TERM", &buf);
                return if (std.mem.eql(u8, term, "xterm-kitty")) 0 else null;
            },
        }
    }

    fn setModes(self: *Self, enable: bool) !void {
        var buf: [96]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buf);
        if (!enable and self.tracking.touched) try stream.writer().writeAll(pointer.reset);
        try writeModes(stream.writer(), self.options, enable);
        if (enable and self.tracking.listening()) try stream.writer().writeAll(pointer.query);
        try frameWriter(self).writeAll(stream.getWritten());
    }

    /// Query the current drawing area in columns and rows. Either can be zero
    /// on a newly opened pseudo-terminal.
    pub fn size(self: *const Self) !Size {
        return self.area(try self.window());
    }

    fn area(self: *const Self, physical: Size) Size {
        const cap = self.options.inline_rows;
        return .{ .w = physical.w, .h = if (cap == 0) physical.h else @min(cap, physical.h) };
    }

    fn window(self: *const Self) !Size {
        const ws = try self.windowInfo();
        return .{ .w = ws.col, .h = ws.row };
    }

    fn pixelGrid(self: *const Self) ?pointer.Geometry {
        const ws = self.windowInfo() catch return null;
        return pointer.Geometry.init(ws.col, ws.row, ws.xpixel, ws.ypixel);
    }

    fn windowInfo(self: *const Self) !posix.winsize {
        if (!self.active) return error.TerminalClosed;
        return windowFor(self.outputFd());
    }

    fn windowFor(fd: posix.fd_t) !posix.winsize {
        var ws: posix.winsize = undefined;
        while (true) {
            const rc = if (builtin.os.tag == .linux and !builtin.link_libc)
                std.os.linux.ioctl(fd, posix.T.IOCGWINSZ, @intFromPtr(&ws))
            else
                std.c.ioctl(fd, posix.T.IOCGWINSZ, &ws);
            switch (posix.errno(rc)) {
                .SUCCESS => return ws,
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
            self.boundary.byte(byte);
            var answer: ?input.Report = null;
            const event = self.parser.feedReport(byte, if (self.tracking.listening()) &answer else null);
            if (answer) |report| switch (report) {
                .mode_1016 => |status| self.tracking.response(status),
                .pointer => |m| {
                    const grid = if (self.tracking.needsGeometry()) self.pixelGrid() else null;
                    if (self.tracking.event(m, grid)) |e| return e;
                },
            };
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

    /// One event, null on timeout (or early standalone resize wakeup
    /// during a finite wait), or error.EndOfStream on disconnect or
    /// standalone shutdown. With recovery enabled error.PasteInterrupted starts
    /// quarantine, error.PasteResumed ends it without committing the paste.
    /// Zero polls without blocking, a negative timeout waits indefinitely.
    /// Sequence deadlines persist across frames so a short frame timeout
    /// cannot split an arrow key into an Escape and printable characters.
    pub fn next(self: *Self, timeout_ms: i32) !?input.Event {
        return self.nextWithWaker(timeout_ms, null);
    }

    /// Also return null when the waker becomes ready. No notification is
    /// consumed. Check waker.take() at the start of the next event batch.
    pub fn nextWithWaker(self: *Self, timeout_ms: i32, waker: ?*const Waker) !?input.Event {
        if (!self.active) return error.TerminalClosed;
        if (self.stopped()) return error.EndOfStream;
        if (self.pending.pop()) |ev| return ev;
        return self.readEvent(timeout_ms, waker, false);
    }

    fn readEvent(self: *Self, timeout_ms: i32, waker: ?*const Waker, comptime reading_during_output: bool) !?input.Event {
        const deadline = if (timeout_ms < 0) forever else self.clock.read() +| (@as(u64, @intCast(timeout_ms)) * ms);
        var polled = false;
        while (true) {
            if (self.stopped()) return error.EndOfStream;
            if (!reading_during_output and try self.serviceJob()) {
                if (self.stopped()) return error.EndOfStream;
                if (timeout_ms >= 0) return null;
            }
            if (self.buffered()) |e| {
                // An outer host may have enabled mouse reporting. Inline
                // prompts have no window-relative origin for those events.
                if (e == .mouse and self.options.inline_rows != 0) continue;
                if (!self.discarding_paste) {
                    if (self.boundary.deliver(e)) return e;
                    continue;
                }
                if (e == .paste_end) {
                    self.discarding_paste = false;
                    _ = self.boundary.finishPaste(.delimiter);
                    return error.PasteResumed;
                }
                continue;
            }
            const now = self.clock.read();
            // waitOutput can inspect input while a frame is only partially
            // written. In that path never interleave control bytes or enter
            // the frame writer recursively.
            if (!reading_during_output and self.tracking.listening()) {
                const can_enable = self.tracking.phase == .ready and !self.parser.inPaste() and
                    !self.parser.needsTimeout() and self.pixelGrid() != null;
                const reply = self.tracking.output(now, can_enable);
                if (reply.len != 0) {
                    try frameWriter(self).writeAll(reply);
                    continue;
                }
            }
            var escape_deadline = self.sequenceDeadline();
            // A host callback can outlast the sequence deadline while the
            // suffix is already queued. Give it one zero-time poll on
            // reentry. Resolve a lone Esc first so later keys stay separate.
            if (now >= escape_deadline and (polled or self.parser.loneEscape())) {
                escape_deadline = forever;
                if (self.parser.timeout()) |event| return event;
                if (self.parser.drain()) |event| return event;
            }
            if (polled and now >= deadline) return null;
            if (timeout_ms > 0) {
                if (self.guard) |*g| if (g.latchResize()) return null;
            }
            const wake = if (self.guard != null) now +| 100 * ms else forever;
            const mode_expiry = if (reading_during_output) forever else self.tracking.deadline;
            const delay = pollDelay(now, @min(deadline, escape_deadline, wake, mode_expiry));
            var fds = [_]posix.pollfd{
                .{ .fd = self.inputFd(), .events = posix.POLL.IN, .revents = 0 },
                .{ .fd = if (waker) |w| w.handle[0] else -1, .events = posix.POLL.IN, .revents = 0 },
                .{ .fd = if (self.signals) |pipe| pipe.fd else -1, .events = posix.POLL.IN, .revents = 0 },
            };
            polled = true;
            const count: usize = if (self.signals != null) 3 else if (waker != null) 2 else 1;
            if (try self.poll(fds[0..count], delay) == 0) continue;
            if (fds[2].revents != 0) {
                try self.drainSignals();
                if (fds[0].revents == 0 and fds[1].revents == 0) continue;
            }
            // When both are ready, give input a turn even during a flood of
            // notifications. The next bounded batch checks the waker again.
            if (fds[0].revents == 0 and fds[1].revents != 0) {
                // A stream of wakes must not keep an expired prefix alive.
                if (now >= escape_deadline) return self.parser.timeout();
                return null;
            }
            // POLLIN and POLLHUP may coexist. Drain readable input first.
            if (fds[0].revents & posix.POLL.IN == 0) return error.EndOfStream;
            self.used = posix.read(self.inputFd(), &self.bytes) catch |err| switch (err) {
                error.WouldBlock => continue,
                else => return err,
            };
            self.cursor = 0;
            if (self.used == 0) return error.EndOfStream;
            self.boundary.beginRead();
            self.pending.first = true;
            self.input_generation +%= 1;
            if (self.options.canInterruptPaste() and self.parser.inPaste() and self.used == 1 and
                self.bytes[0] == 3 and self.clock.read() -| self.last_input >= 500 * ms)
            {
                self.cursor = self.used;
                self.last_input = self.clock.read();
                if (self.discarding_paste) {
                    self.parser.reset();
                    self.discarding_paste = false;
                    _ = self.boundary.finishPaste(.gesture);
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

/// Install the loop's output policy before the first VT write. Only a
/// one-shot picker may supply a cancel waker, borrowed during this call.
/// Pair with deinit even when stopRequested is already true on return.
pub fn initManaged(options: Options, ctrl_c: bool, cancel: ?*Waker) !Terminal {
    var tty: Terminal = undefined;
    try initManagedInto(&tty, options, ctrl_c, cancel);
    return tty;
}

/// Set up the read-ahead queue in its final location, keeping setup
/// temporaries off the stack during the event loop. Pass an uninitialized
/// slot. Only call tty.deinit() after this function succeeds.
pub fn initManagedInto(tty: *Terminal, options: Options, ctrl_c: bool, cancel: ?*Waker) !void {
    if (builtin.os.tag == .windows) {
        tty.* = try Terminal.init(options);
        return;
    }
    try tty.openInto(options, ctrl_c, cancel);
}

/// A stop during VT setup returns null after restoring the terminal.
pub fn initForLoop(options: Options) !?Terminal {
    return Terminal.init(options) catch |err| {
        if (@as(anyerror, err) == error.TerminalStopped) return null;
        return err;
    };
}

pub const Viewport = struct { size: Size, invalidate: bool = false };

/// Windows console resize events, standalone SIGWINCH and changes under an inline height cap
/// invalidate content even when the final logical size has not changed.
pub fn viewport(tty: *Terminal) !Viewport {
    if (builtin.os.tag == .windows) {
        const size = try tty.size();
        return .{ .size = size, .invalidate = tty.takeResize() };
    }
    // Consume before querying size, so a concurrent signal survives until
    // the next frame instead of hiding a second geometry change.
    _ = try tty.serviceJob();
    const resized = if (tty.guard) |*g| g.takeResize() else false;
    if (tty.options.inline_rows == 0) return .{ .size = try tty.size(), .invalidate = resized };
    const current = try tty.window();
    const changed = if (tty.last_window) |prev| prev.w != current.w or prev.h != current.h else false;
    tty.last_window = current;
    return .{ .size = tty.area(current), .invalidate = changed or resized };
}

/// Present a cell frame in the active terminal's coordinate system.
pub fn present(tty: *Terminal, r: *render.Renderer) !render.Stats {
    if (builtin.os.tag != .windows and tty.options.inline_rows != 0) {
        if (r.grid.h > tty.options.inline_rows) return error.InvalidFrame;
        return r.presentInline(frameWriter(tty));
    }
    return r.present(frameWriter(tty));
}

/// Output used by the built-in loops. Raw writer() keeps its original type.
pub fn frameWriter(tty: *Terminal) if (builtin.os.tag == .windows) std.fs.File.Writer else PosixTerminal.FrameWriter {
    if (builtin.os.tag == .windows) return tty.writer();
    tty.frame_pressure_since = null;
    return .{ .context = tty };
}

/// Share one bounded wait for Kitty repair, deletion and VT mode resets.
pub fn beginCleanup(tty: *Terminal) void {
    if (builtin.os.tag != .windows and tty.interruptibleFd() != null and tty.cleanup_deadline == null)
        tty.cleanup_deadline = tty.clock.read() +| 80 * ms;
}

pub fn stopRequested(tty: *const Terminal) bool {
    if (builtin.os.tag == .windows) return tty.external_stop.load(.acquire);
    return tty.stopped();
}

/// One-way thread-safe stop. Keep tty alive until all callers finish.
/// Notify a waker as well to end a blocking input wait immediately.
pub fn requestStop(tty: *Terminal) void {
    tty.external_stop.store(true, .release);
}

/// Borrow a host's nonblocking self-pipe until detached or closed. The host
/// owns the signal handler, the pipe and both file descriptors.
pub fn watchSignals(tty: *Terminal, fd: i32, stop_mask: u32) bool {
    if (builtin.os.tag != .linux and builtin.os.tag != .macos) return false;
    if (fd == -1) {
        tty.signals = null;
        return true;
    }
    if (stop_mask == 0 or !PosixTerminal.SignalPipe.valid(fd)) return false;
    tty.signals = .{ .fd = fd, .stop_mask = stop_mask };
    return true;
}

/// Match the host's key policy even under terminal output backpressure.
pub fn outputCancellation(tty: *Terminal, ctrl_c: bool, cancel: ?*Waker) void {
    if (builtin.os.tag == .windows) return;
    tty.ctrl_c_during_output = ctrl_c;
    tty.cancel_output = cancel;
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
        if (flags.alt_screen and flags.inline_rows == 0) try out.writeAll("\x1b[?1049h");
        try out.writeAll("\x1b[?25l\x1b[?7l");
        if (flags.paste) try out.writeAll("\x1b[?2004h");
        if (flags.focus) try out.writeAll("\x1b[?1004h");
        if (flags.mouse) try out.writeAll(if (flags.hover) "\x1b[?1006h\x1b[?1003h" else "\x1b[?1006h\x1b[?1002h");
    } else {
        try out.writeAll("\x1b[0m");
        if (flags.inline_rows != 0) try out.writeAll("\r\x1b[J");
        if (flags.mouse) try out.writeAll(if (flags.hover) "\x1b[?1003l\x1b[?1006l" else "\x1b[?1002l\x1b[?1006l");
        if (flags.focus) try out.writeAll("\x1b[?1004l");
        if (flags.paste) try out.writeAll("\x1b[?2004l");
        try out.writeAll("\x1b[?7h\x1b[?25h");
        if (flags.alt_screen and flags.inline_rows == 0) try out.writeAll("\x1b[?1049l");
    }
}

test "plain UTF-8 results preserve bytes in files and reject invalid text before writing" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile("result", .{ .read = true });
    defer file.close();
    const draft = "波の音🌊\n";
    try writeUtf8(file, draft);
    try writeUtf8(file, "");
    try std.testing.expectError(error.InvalidUtf8, writeUtf8(file, "bad\xff"));
    try file.seekTo(0);
    var bytes: [32]u8 = undefined;
    const len = try file.readAll(&bytes);
    try std.testing.expectEqualStrings(draft, bytes[0..len]);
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

test "recovery after a paste loses its owner ignores adjacent submit" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const t = std.testing;
    const boundary = @import("input_boundary.zig");
    var tty = Terminal{
        .options = .{ .interrupt_paste = true },
        .saved = std.mem.zeroes(posix.termios),
        .clock = try std.time.Timer.start(),
    };
    const packet = "\x1b[200~x\x1b[201~\r\x13";
    @memcpy(tty.bytes[0..packet.len], packet);
    tty.used = packet.len;
    const opener = tty.buffered().?;
    try t.expect(boundary.hold(&tty, opener));
    boundary.retire(&tty, false, true);
    try t.expect(!boundary.resumeHeld(&tty, opener));
    // An isolated Ctrl+C restarts the parser in quarantine.
    tty.parser.restartPaste();
    tty.discarding_paste = true;
    try t.expectError(error.PasteResumed, tty.next(0));
    // The adjacent submit still belongs to the discarded paste.
    try t.expect((try tty.next(0)).?.key.isCtrl('s'));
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

test "inline overrides alternate screen and rejects absolute mouse input before opening" {
    const t = std.testing;
    const flags = Options{ .inline_rows = 4, .paste = false };
    var buf: [96]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try writeModes(stream.writer(), flags, true);
    try writeModes(stream.writer(), flags, false);
    try t.expectEqualStrings("\x1b[?25l\x1b[?7l\x1b[0m\r\x1b[J\x1b[?7h\x1b[?25h", stream.getWritten());
    if (builtin.os.tag == .windows) {
        try t.expectError(error.UnsupportedTerminalOptions, Terminal.init(flags));
    } else {
        try t.expectError(error.InvalidSize, Terminal.init(.{ .inline_rows = 8193 }));
        try t.expectError(error.InlineMouseUnsupported, Terminal.init(.{ .inline_rows = 1, .mouse = true }));
    }
}

test "attach a borrowed signal pipe, filter bytes and detach without closing" {
    if (builtin.os.tag != .linux and builtin.os.tag != .macos) return error.SkipZigTest;
    const t = std.testing;
    var tty: Terminal = .{ .options = .{}, .clock = try std.time.Timer.start(), .saved = undefined };
    const pipe = try posix.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer for (pipe) |fd| posix.close(fd);
    const mask = @as(u32, 1) << posix.SIG.TERM;
    try t.expect(!watchSignals(&tty, -2, mask));
    try t.expect(!watchSignals(&tty, std.math.maxInt(i32), mask));
    try t.expect(!watchSignals(&tty, pipe[1], mask));
    try t.expect(!watchSignals(&tty, pipe[0], 0));
    try t.expect(watchSignals(&tty, pipe[0], mask));
    try tty.drainSignals();
    _ = try posix.write(pipe[1], &.{ 0, posix.SIG.WINCH, 32, 255 });
    try tty.drainSignals();
    try t.expect(!stopRequested(&tty));
    try t.expect(watchSignals(&tty, -1, 0));
    _ = try posix.write(pipe[1], &.{posix.SIG.TERM});
    try tty.drainSignals();
    try t.expect(watchSignals(&tty, pipe[0], mask));
    try t.expectError(error.TerminalStopped, tty.drainSignals());
    try t.expect(stopRequested(&tty));
}

test "resize filters queued clicks and pastes across wrapped read-ahead slots" {
    const t = std.testing;
    var queue: ReadAhead = .{ .head = ReadAhead.capacity - 2 };
    var boundary: @import("input_boundary.zig").Boundary = .{};
    const release: input.Event = .{ .mouse = .{ .kind = .release, .button = .left, .x = 2, .y = 1 } };
    const enter: input.Event = .{ .key = .{ .code = .enter } };
    queue.push(release, false);
    queue.push(.{ .mouse = .{ .kind = .press, .button = .left, .x = 2, .y = 1 } }, false);
    queue.push(release, false);
    queue.push(.paste_begin, false);
    queue.push(.{ .paste_byte = 3 }, false);
    queue.push(.paste_end, false);
    queue.push(enter, false);
    queue.first = true;
    queue.push(enter, false);
    queue.push(.paste_begin, false);
    queue.push(.{ .paste_byte = 'x' }, false);
    queue.retire(&boundary, .mouse);
    queue.retire(&boundary, .paste);
    try t.expectEqualDeep(release, queue.pop().?);
    try t.expectEqualDeep(enter, queue.pop().?);
    try t.expect(queue.pop() == null);
    try t.expect(!boundary.deliver(.{ .paste_byte = 13 }));
    try t.expect(!boundary.deliver(.paste_end));
    try t.expect(!boundary.deliver(enter));
    try t.expect(boundary.deliver(.{ .key = .{ .code = .enter, .mods = .{ .ctrl = true } } }));
    try t.expect(boundary.deliver(enter));
}

test "retiring a delivered paste preserves queued framing and the next independent Enter" {
    const t = std.testing;
    const wire = @import("input_boundary.zig");
    const enter = input.Event{ .key = .{ .code = .enter } };
    for ([_]bool{ true, false }) |resizing| {
        var tty = struct {
            parser: input.Parser = .{},
            boundary: wire.Boundary = .{},
            pending: ReadAhead = .{},
        }{};
        var q = &tty.pending;
        q.head = ReadAhead.capacity - 2;
        q.push(.{ .paste_byte = 13 }, false);
        q.push(.paste_end, false);
        q.push(enter, false);
        q.push(enter, false);
        q.first = true;
        q.push(enter, false);
        if (resizing) wire.resized(&tty);
        wire.retire(&tty, false, true);
        try t.expectEqualDeep(input.Event{ .paste_byte = 13 }, q.pop().?);
        try t.expect(q.pop().? == .paste_end);
        try t.expectEqualDeep(enter, q.pop().?);
        try t.expect(q.pop() == null);
        try t.expect(!tty.boundary.orphaned and !tty.boundary.skip_enter);
    }
}

test "ordinary applications retain every queued move under backpressure" {
    var queue: ReadAhead = .{};
    for (0..ReadAhead.capacity) |i| {
        queue.push(.{ .mouse = .{ .kind = .move, .button = .left, .x = i, .y = 4 } }, false);
    }
    try std.testing.expect(queue.full());
    for (0..ReadAhead.capacity) |i| try std.testing.expectEqual(i, queue.pop().?.mouse.x);
}

test "output stalls retain the latest compatible move and all input boundaries" {
    var queue: ReadAhead = .{};
    const t = std.testing;
    // Advance the last three slots across the end of the ring buffer.
    for (0..ReadAhead.capacity - 1) |i| queue.push(.{ .paste_byte = @intCast(i) }, true);
    for (0..ReadAhead.capacity - 1) |i| try t.expectEqual(i, queue.pop().?.paste_byte);
    var m = input.Mouse{ .kind = .move, .button = .none, .x = 0, .y = 42 };
    for (0..ReadAhead.capacity - 8) |i| {
        m.x = i;
        queue.push(.{ .mouse = m }, true);
    }
    m.button = .left;
    m.kind = .press;
    queue.push(.{ .mouse = m }, true);
    m.kind = .move;
    queue.push(.{ .mouse = m }, true);
    m.x = 18;
    m.pixel = .{ .x = 151, .y = 672, .cell_w = 8, .cell_h = 16 };
    queue.push(.{ .mouse = m }, true);
    m.mods.shift = true;
    queue.push(.{ .mouse = m }, true);
    m.button = .right;
    queue.push(.{ .mouse = m }, true);
    queue.push(.{ .focus = false }, true);
    queue.push(.{ .mouse = m }, true);
    m.kind = .release;
    queue.push(.{ .mouse = m }, true);
    queue.push(.{ .key = .{ .code = .char, .cp = 'x' } }, true);
    try t.expectEqual(ReadAhead.capacity - 9, queue.pop().?.mouse.x);
    try t.expectEqual(.press, queue.pop().?.mouse.kind);
    const moved = queue.pop().?.mouse;
    try t.expectEqual(151, moved.pixel.?.x);
    try t.expect(moved.x == 18 and !moved.mods.shift);
    try t.expect(queue.pop().?.mouse.mods.shift);
    try t.expectEqual(.right, queue.pop().?.mouse.button);
    try t.expect(!queue.pop().?.focus);
    try t.expectEqual(.move, queue.pop().?.mouse.kind);
    try t.expectEqual(.release, queue.pop().?.mouse.kind);
    try t.expectEqual('x', queue.pop().?.key.cp);
    try t.expect(queue.pop() == null);
    m.kind = .move;
    for (0..ReadAhead.capacity - 1) |i| {
        m.x = i;
        queue.push(.{ .mouse = m }, true);
    }
    for (0..ReadAhead.capacity - 1) |i| try t.expectEqual(i, queue.pop().?.mouse.x);
    for (0..ReadAhead.capacity) |_| queue.push(.paste_end, true);
    try t.expect(queue.full());
}

test "read-ahead keeps click and paste submit guards on the correct side of each read" {
    const t = std.testing;
    const wire = @import("input_boundary.zig");
    const press: input.Event = .{ .mouse = .{ .kind = .press, .button = .left, .x = 0, .y = 0 } };
    const release: input.Event = .{ .mouse = .{ .kind = .release, .button = .left, .x = 0, .y = 0 } };
    const enter: input.Event = .{ .key = .{ .code = .enter } };
    const key: input.Event = .{ .key = .{ .code = .char, .cp = 'k' } };
    for ([_]bool{ false, true }) |popped| {
        var tty = struct {
            parser: input.Parser = .{},
            boundary: wire.Boundary = .{},
            pending: ReadAhead = .{ .head = ReadAhead.capacity - 3 },
        }{};
        const q = &tty.pending;
        q.push(press, false);
        q.push(enter, false);
        q.push(enter, false);
        q.first = true;
        q.push(enter, false); // deliberate key in another read
        q.push(release, false);
        q.push(enter, false);
        q.push(key, false);
        q.push(enter, false); // text separates this from the release
        q.push(press, false);
        if (popped) try t.expect(!wire.hold(&tty, q.pop().?));
        wire.resized(&tty);
        wire.retire(&tty, true, true); // a second pass must not eat the first key
        try t.expectEqualDeep(enter, q.pop().?);
        try t.expectEqualDeep(key, q.pop().?);
        try t.expectEqualDeep(enter, q.pop().?);
        try t.expect(q.pop() == null);
        try t.expect(!tty.boundary.deliver(enter)); // undecoded tail
        tty.boundary.beginRead();
        try t.expect(tty.boundary.deliver(enter));
        try t.expect(!tty.boundary.deliver(release));
        try t.expect(!tty.boundary.deliver(enter));
    }
}

test "discarded right press still separates an orphaned paste from intentional keys" {
    const t = std.testing;
    const enter: input.Event = .{ .key = .{ .code = .enter } };
    const other: input.Event = .{ .mouse = .{ .kind = .press, .button = .right, .x = 0, .y = 0 } };
    for ([_]bool{ true, false }) |queued_enter| {
        var boundary: @import("input_boundary.zig").Boundary = .{};
        var q: ReadAhead = .{};
        q.push(.paste_begin, false);
        q.push(.paste_end, false);
        q.first = true;
        q.push(other, false);
        if (queued_enter) q.push(enter, false);
        q.retire(&boundary, .mouse);
        q.retire(&boundary, .paste);
        if (queued_enter) {
            try t.expect(q.pop() != null);
        } else {
            try t.expect(boundary.deliver(enter));
        }
        try t.expect(q.pop() == null);
    }
}

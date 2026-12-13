//! POSIX support for a single, foreground, standalone terminal application.
//! Only Guard installs handlers, and only with explicit opt-in. No allocation,
//! terminal I/O, cleanup or callbacks run on a signal handler's stack.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const stdout = posix.STDOUT_FILENO;
const nonblock = @as(usize, 1) << @bitOffsetOf(posix.O, "NONBLOCK");
const signals = [_]u6{ posix.SIG.TERM, posix.SIG.HUP, posix.SIG.INT, posix.SIG.WINCH, posix.SIG.TSTP, posix.SIG.CONT };
const Job = enum(u8) { running, suspend_requested, continued };

var in_use = std.atomic.Value(bool).init(false);
var cancelled = std.atomic.Value(bool).init(false);
var resized = std.atomic.Value(bool).init(false);
var job = std.atomic.Value(Job).init(.running);

fn handleSignal(sig: i32) callconv(.c) void {
    switch (sig) {
        posix.SIG.WINCH => resized.store(true, .monotonic),
        posix.SIG.TSTP => job.store(.suspend_requested, .monotonic),
        posix.SIG.CONT => job.store(.continued, .monotonic),
        else => cancelled.store(true, .monotonic),
    }
}

pub const Guard = struct {
    previous: [signals.len]posix.Sigaction = undefined,
    out: posix.fd_t = stdout,
    owns_output: bool = false,
    repaint: bool = false,
    original_flags: ?usize = null,

    pub fn install(borrowed_out: ?posix.fd_t) !Guard {
        if (in_use.swap(true, .acq_rel)) return error.TerminalBusy;
        var g: Guard = .{};
        cancelled.store(false, .monotonic);
        resized.store(false, .monotonic);
        job.store(.running, .monotonic);
        const action: posix.Sigaction = .{
            .handler = .{ .handler = handleSignal },
            .mask = posix.empty_sigset,
            .flags = 0,
        };
        for (signals, &g.previous) |sig, *old| {
            if (sig == posix.SIG.TSTP or sig == posix.SIG.CONT) {
                // Respect inherited ignores and existing job-control handlers.
                posix.sigaction(sig, null, old);
                if (old.handler.handler != null) continue;
            }
            posix.sigaction(sig, &action, old);
        }
        errdefer g.release() catch {};
        if (borrowed_out) |fd| {
            g.out = fd;
        } else if (independentOutput()) |fd| {
            g.owns_output = true;
            g.out = fd;
        } else {
            // Hosts without /proc or a reopenable terminal path. Like raw
            // input, exclusive access to this file description is required.
            const flags = try posix.fcntl(stdout, posix.F.GETFL, 0);
            if (flags & nonblock == 0) {
                _ = try posix.fcntl(stdout, posix.F.SETFL, flags | nonblock);
                g.original_flags = flags;
            }
        }
        return g;
    }

    pub fn stopped(_: *const Guard) bool {
        return cancelled.load(.monotonic);
    }

    pub fn takeJob(_: *Guard) Job {
        if (job.load(.monotonic) == .running) return .running;
        return job.swap(.running, .monotonic);
    }

    /// Called after returning the terminal to the shell. Stop only this
    /// process, never its parent, sibling jobs or the whole process group.
    pub fn pause(g: *Guard) !void {
        if (g.original_flags) |flags| _ = try posix.fcntl(stdout, posix.F.SETFL, flags);
        if (g.stopped() or job.load(.monotonic) == .continued) return;
        const normal: posix.Sigaction = .{
            .handler = .{ .handler = null },
            .mask = posix.empty_sigset,
            .flags = 0,
        };
        var ours: posix.Sigaction = undefined;
        posix.sigaction(posix.SIG.TSTP, &normal, &ours);
        defer posix.sigaction(posix.SIG.TSTP, &ours, null);
        try posix.raise(posix.SIG.TSTP);
    }

    pub fn resumed(g: *Guard) !void {
        _ = job.cmpxchgStrong(.continued, .running, .monotonic, .monotonic);
        if (g.original_flags) |flags| _ = try posix.fcntl(stdout, posix.F.SETFL, flags | nonblock);
        g.repaint = true;
    }

    // Wake a finite input wait once per burst. A caller that only uses
    // next() and size() must never spin on an unconsumed repaint request.
    pub fn latchResize(g: *Guard) bool {
        if (!resized.swap(false, .monotonic)) return false;
        g.repaint = true;
        return true;
    }

    pub fn takeResize(g: *Guard) bool {
        defer g.repaint = false;
        return g.latchResize() or g.repaint;
    }

    pub fn release(g: *Guard) !void {
        defer {
            for (signals, &g.previous) |sig, *old| posix.sigaction(sig, old, null);
            in_use.store(false, .release);
        }
        if (g.owns_output) posix.close(g.out);
        if (g.original_flags) |flags| _ = try posix.fcntl(stdout, posix.F.SETFL, flags);
    }
};

// std.posix.poll restarts the entire timeout after EINTR. Return to the
// loop so it can check signal flags and recompute its absolute deadlines.
pub fn poll(fds: []posix.pollfd, timeout: i32) !usize {
    const rc = posix.system.poll(fds.ptr, @intCast(fds.len), timeout);
    return switch (posix.errno(rc)) {
        .SUCCESS => @intCast(rc),
        .INTR => {
            for (fds) |*fd| fd.revents = 0;
            return 0;
        },
        .NOMEM => error.SystemResources,
        else => |err| posix.unexpectedErrno(err),
    };
}

// Reopen the same TTY with a private file description. dup() would share
// O_NONBLOCK with a parent shell. A PTY need not be the controlling terminal.
pub fn independentOutput() ?posix.fd_t {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const name = switch (builtin.os.tag) {
        .linux => "/proc/self/fd/1",
        .macos => blk: {
            _ = posix.fcntl(stdout, posix.F.GETPATH, @intFromPtr(&path)) catch return null;
            break :blk std.mem.sliceTo(&path, 0);
        },
        else => return null,
    };
    const old = posix.fstat(stdout) catch return null;
    const fd = posix.open(name, .{ .ACCMODE = .WRONLY, .NONBLOCK = true, .CLOEXEC = true, .NOCTTY = true }, 0) catch return null;
    const current = posix.fstat(fd) catch {
        posix.close(fd);
        return null;
    };
    if (old.dev != current.dev or old.ino != current.ino or old.rdev != current.rdev or !posix.isatty(fd)) {
        posix.close(fd);
        return null;
    }
    // Do not leave a private terminal on stderr if the host closed it.
    if (fd > posix.STDERR_FILENO) return fd;
    defer posix.close(fd);
    const dup_cloexec = if (builtin.os.tag == .linux) 1030 else if (builtin.os.tag == .macos) posix.F.DUPFD_CLOEXEC else return null;
    return @intCast(posix.fcntl(fd, dup_cloexec, 3) catch return null);
}

/// TCSA.FLUSH can wait for output indefinitely, even during shutdown.
/// Discard pending input separately before applying TCSA.NOW.
pub fn flushInput(fd: posix.fd_t) void {
    if (builtin.os.tag == .linux) {
        _ = std.os.linux.ioctl(fd, std.os.linux.T.CFLSH, 0);
    } else {
        _ = tcflush(fd, if (builtin.os.tag == .macos) 1 else 0);
    }
}
extern "c" fn tcflush(fd: c_int, queue: c_int) c_int;

test "standalone coalesces resizes without requesting stop and restores the prior handler" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const t = std.testing;
    var previous: posix.Sigaction = undefined;
    const Prior = struct {
        fn callback(_: i32) callconv(.c) void {}
    };
    const ignored: posix.Sigaction = .{
        .handler = .{ .handler = Prior.callback },
        .mask = posix.empty_sigset,
        .flags = 0,
    };
    posix.sigaction(posix.SIG.WINCH, &ignored, &previous);
    defer posix.sigaction(posix.SIG.WINCH, &previous, null);
    {
        // A borrowed descriptor keeps this test independent of terminal I/O.
        var guard = try Guard.install(stdout);
        defer guard.release() catch unreachable;
        handleSignal(posix.SIG.WINCH);
        handleSignal(posix.SIG.WINCH);
        try t.expect(guard.latchResize());
        try t.expect(!guard.latchResize());
        try t.expect(guard.takeResize());
        try t.expect(!guard.takeResize() and !guard.stopped());
        handleSignal(posix.SIG.TSTP);
        handleSignal(posix.SIG.CONT);
        try t.expect(guard.takeJob() == .continued);
        try t.expect(guard.takeJob() == .running);
        handleSignal(posix.SIG.TSTP);
        try guard.resumed();
        try t.expect(guard.takeJob() == .suspend_requested);
        try t.expect(guard.takeResize() and !guard.stopped());
    }
    var restored: posix.Sigaction = undefined;
    posix.sigaction(posix.SIG.WINCH, null, &restored);
    try t.expect(restored.handler.handler == Prior.callback);
}

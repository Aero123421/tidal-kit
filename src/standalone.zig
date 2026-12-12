//! POSIX support for a single, foreground, standalone terminal application.
//! This module is dormant unless the host explicitly opts in. No allocation,
//! terminal I/O, cleanup or callbacks run on a signal handler's stack.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const stdout = posix.STDOUT_FILENO;
const signals = [_]u6{ posix.SIG.TERM, posix.SIG.HUP, posix.SIG.INT };

var in_use = std.atomic.Value(bool).init(false);
var cancelled = std.atomic.Value(bool).init(false);

fn requestStop(_: i32) callconv(.c) void {
    cancelled.store(true, .monotonic);
}

pub const Guard = struct {
    previous: [signals.len]posix.Sigaction = undefined,
    out: posix.fd_t = stdout,
    original_flags: ?usize = null,

    pub fn install() !Guard {
        if (in_use.swap(true, .acq_rel)) return error.TerminalBusy;
        var g: Guard = .{};
        cancelled.store(false, .monotonic);
        const action: posix.Sigaction = .{
            .handler = .{ .handler = requestStop },
            .mask = posix.empty_sigset,
            .flags = 0,
        };
        for (signals, &g.previous) |sig, *old| posix.sigaction(sig, &action, old);
        errdefer g.release() catch {};
        if (independentOutput()) |fd| {
            g.out = fd;
        } else {
            // Hosts without /proc or a reopenable terminal path. Like raw
            // input, exclusive access to this file description is required.
            const flags = try posix.fcntl(stdout, posix.F.GETFL, 0);
            const mask = @as(usize, 1) << @bitOffsetOf(posix.O, "NONBLOCK");
            if (flags & mask == 0) {
                _ = try posix.fcntl(stdout, posix.F.SETFL, flags | mask);
                g.original_flags = flags;
            }
        }
        return g;
    }

    pub fn stopped(_: *const Guard) bool {
        return cancelled.load(.monotonic);
    }

    pub fn release(g: *Guard) !void {
        defer {
            for (signals, &g.previous) |sig, *old| posix.sigaction(sig, old, null);
            in_use.store(false, .release);
        }
        if (g.out != stdout) posix.close(g.out);
        if (g.original_flags) |flags| _ = try posix.fcntl(stdout, posix.F.SETFL, flags);
    }
};

// Reopen the same TTY with a private file description. dup() would share
// O_NONBLOCK with a parent shell. A PTY need not be the controlling terminal.
fn independentOutput() ?posix.fd_t {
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
    return fd;
}

/// TCSA.FLUSH can wait for output indefinitely, even during shutdown.
/// Discard pending input separately before applying TCSA.NOW.
pub fn flushInput() void {
    if (builtin.os.tag == .linux) {
        _ = std.os.linux.ioctl(posix.STDIN_FILENO, std.os.linux.T.CFLSH, 0);
    } else {
        _ = tcflush(posix.STDIN_FILENO, if (builtin.os.tag == .macos) 1 else 0);
    }
}
extern "c" fn tcflush(fd: c_int, queue: c_int) c_int;

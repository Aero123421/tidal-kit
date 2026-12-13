//! Coalesced notification from any number of workers to one UI thread.
//! Publish work into a synchronized queue *before* calling notify. The UI
//! drains that queue on wake. A notification carries no data of its own.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const win = std.os.windows;
const windows = builtin.os.tag == .windows;
const Waker = @This();

handle: if (windows) win.HANDLE else [2]posix.fd_t,
pending: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

extern "kernel32" fn SetEvent(handle: win.HANDLE) callconv(.winapi) win.BOOL;
extern "kernel32" fn ResetEvent(handle: win.HANDLE) callconv(.winapi) win.BOOL;

/// Keep the returned value at a stable address before sharing it.
pub fn init() !Waker {
    if (windows) return .{ .handle = try win.CreateEventExW(null, null, win.CREATE_EVENT_MANUAL_RESET, win.SYNCHRONIZE | win.EVENT_MODIFY_STATE) };
    var pair = try posix.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    errdefer for (pair) |fd| posix.close(fd);
    // A host can run without stdin/stdout/stderr. Don't leave a notification
    // pipe where unrelated libraries expect one of those streams.
    for (&pair) |*fd| {
        if (fd.* > posix.STDERR_FILENO) continue;
        const dup_cloexec = if (builtin.os.tag == .linux) 1030 else posix.F.DUPFD_CLOEXEC;
        const private = try posix.fcntl(fd.*, dup_cloexec, 3);
        posix.close(fd.*);
        fd.* = @intCast(private);
    }
    return .{ .handle = pair };
}

/// Stop the receiver and join every producer before destroying the waker.
pub fn deinit(self: *Waker) void {
    if (windows) win.CloseHandle(self.handle) else for (self.handle) |fd| posix.close(fd);
    self.* = undefined;
}

/// Nonblocking. Multiple pending notifications wake the receiver once.
pub fn notify(self: *Waker) !void {
    if (self.pending.swap(true, .acq_rel)) return;
    errdefer self.pending.store(false, .release);
    if (windows) {
        if (SetEvent(self.handle) == 0) return error.SignalFailed;
    } else if (try posix.write(self.handle[1], &.{1}) != 1) return error.SignalFailed;
}

/// Receiver only. Clear the OS object *before* accepting new notifications.
/// Producers racing the reset are folded into this wake, or publish a new
/// marker. In particular, don't clear pending when a writer is between its
/// atomic swap and the system call.
pub fn take(self: *Waker) !bool {
    if (!self.pending.load(.acquire)) return false;
    if (windows) {
        switch (win.kernel32.WaitForSingleObject(self.handle, 0)) {
            win.WAIT_TIMEOUT => return false,
            win.WAIT_OBJECT_0 => if (ResetEvent(self.handle) == 0) return error.SignalFailed,
            else => return error.SignalFailed,
        }
    } else {
        var byte: [1]u8 = undefined;
        const count = posix.read(self.handle[0], &byte) catch |err| switch (err) {
            error.WouldBlock => return false,
            else => return err,
        };
        if (count != 1) return error.SignalFailed;
    }
    _ = self.pending.swap(false, .acq_rel);
    return true;
}

test "burst coalesces and next notification rearms" {
    var w = try init();
    defer w.deinit();
    try std.testing.expect(!try w.take());
    for (0..100_000) |_| try w.notify();
    try std.testing.expect(try w.take());
    try std.testing.expect(!try w.take());
    try w.notify();
    try std.testing.expect(try w.take());
    try std.testing.expect(!try w.take());
}

test "concurrent producers publish before notifying a single receiver" {
    if (builtin.single_threaded) return error.SkipZigTest;
    const Source = struct {
        count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
        fn produce(self: *@This(), w: *Waker) void {
            for (0..10_000) |_| {
                _ = self.count.fetchAdd(1, .release);
                w.notify() catch @panic("notify failed");
            }
        }
    };
    var w = try init();
    defer w.deinit();
    var source = Source{};
    var threads: [4]std.Thread = undefined;
    var started: usize = 0;
    {
        defer for (threads[0..started]) |thread| thread.join();
        for (&threads) |*thread| {
            thread.* = try std.Thread.spawn(.{}, Source.produce, .{ &source, &w });
            started += 1;
        }
        var timer = try std.time.Timer.start();
        var received: usize = 0;
        while (received < 40_000 and timer.read() < 10 * std.time.ns_per_s) {
            if (try w.take()) received = source.count.load(.acquire) else std.Thread.yield() catch {};
        }
        try std.testing.expectEqual(@as(usize, 40_000), received);
    }
    _ = try w.take();
    try std.testing.expect(!try w.take());
}

//! Bounded handoff from workers to the UI. Only the UI thread owns the model.
const std = @import("std");

/// A fixed-size FIFO. Messages are copied by value, including any pointers.
/// Use inline data or arrange ownership separately. Keep the mailbox at a
/// stable address. Close it before joining producers on every exit path.
pub fn Mailbox(comptime T: type, comptime capacity: usize) type {
    if (capacity == 0) @compileError("Mailbox needs at least one slot");
    return struct {
        const Self = @This();
        mutex: std.Thread.Mutex = .{},
        space: std.Thread.Condition = .{},
        slots: [capacity]T = undefined,
        head: usize = 0,
        len: usize = 0,
        closed: bool = false,

        /// Worker side only. Wait for space, or return Closed without
        /// transferring this value if the consumer has stopped.
        pub fn send(self: *Self, value: T) error{Closed}!void {
            self.mutex.lock();
            defer self.mutex.unlock();
            while (self.len == capacity and !self.closed) self.space.wait(&self.mutex);
            if (self.closed) return error.Closed;
            self.push(value);
        }

        /// Return Full immediately instead of waiting for the UI to drain.
        pub fn trySend(self: *Self, value: T) error{ Closed, Full }!void {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (self.closed) return error.Closed;
            if (self.len == capacity) return error.Full;
            self.push(value);
        }

        fn push(self: *Self, value: T) void {
            self.slots[(self.head + self.len) % capacity] = value;
            self.len += 1;
        }

        /// Does not wait for data. null = empty for now, Closed = drained.
        pub fn tryReceive(self: *Self) error{Closed}!?T {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (self.len == 0) return if (self.closed) error.Closed else null;
            const value = self.slots[self.head];
            self.head = (self.head + 1) % capacity;
            self.len -= 1;
            self.space.signal();
            return value;
        }

        pub const Batch = struct {
            count: usize,
            /// No further values remain, including those buffered on close.
            done: bool,
        };

        /// Copy up to out.len messages in FIFO order, under one lock.
        /// Never waits for data. A zero-length slice only checks for completion.
        pub fn drain(self: *Self, out: []T) Batch {
            self.mutex.lock();
            defer self.mutex.unlock();
            const n = @min(out.len, self.len);
            const first = @min(n, capacity - self.head);
            @memcpy(out[0..first], self.slots[self.head..][0..first]);
            @memcpy(out[first..n], self.slots[0 .. n - first]);
            self.head = (self.head + n) % capacity;
            self.len -= n;
            if (n == 1) self.space.signal() else if (n > 1) self.space.broadcast();
            return .{ .count = n, .done = self.closed and self.len == 0 };
        }

        /// Idempotent. Buffered values remain readable. Wake every sender.
        pub fn close(self: *Self) void {
            self.mutex.lock();
            defer self.mutex.unlock();
            self.closed = true;
            self.space.broadcast();
        }
    };
}

test "bounded queue preserves order on wrap, rejects overflow and drains after close" {
    const t = std.testing;
    var inbox = Mailbox(u8, 2){};
    try t.expect(try inbox.tryReceive() == null);
    try inbox.trySend(1);
    try inbox.send(2);
    try t.expectError(error.Full, inbox.trySend(3));
    try t.expectEqual(1, (try inbox.tryReceive()).?);
    try inbox.trySend(3);
    inbox.close();
    inbox.close();
    try t.expectError(error.Closed, inbox.trySend(4));
    try t.expectEqual(2, (try inbox.tryReceive()).?);
    try t.expectEqual(3, (try inbox.tryReceive()).?);
    try t.expectError(error.Closed, inbox.tryReceive());
}

test "a worker can stop while its last send is backpressured" {
    if (@import("builtin").single_threaded) return error.SkipZigTest;
    const Channel = Mailbox(usize, 1);
    const Worker = struct {
        fn run(inbox: *Channel) void {
            for (0..1000) |i| inbox.send(i) catch return;
        }
    };
    var inbox = Channel{};
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&inbox});
    defer thread.join();
    defer inbox.close();
    var next: usize = 0;
    while (next < 100) {
        const value = try inbox.tryReceive() orelse {
            std.Thread.yield() catch {};
            continue;
        };
        try std.testing.expectEqual(next, value);
        next += 1;
    }
}

test "bounded drains span both ends and deliver completion with the final value" {
    const t = std.testing;
    var q = Mailbox(u8, 3){};
    var out: [4]u8 = undefined;
    try t.expect(!q.drain(&out).done);
    for ("abc") |b| try q.send(b);
    try t.expectEqual(2, q.drain(out[0..2]).count);
    try t.expectEqualStrings("ab", out[0..2]);
    for ("de") |b| try q.send(b);
    q.close();
    try t.expect(!q.drain(&.{}).done);
    const final = q.drain(&out);
    try t.expect(final.done);
    try t.expectEqualStrings("cde", out[0..final.count]);
    try t.expect(q.drain(&.{}).done);
}

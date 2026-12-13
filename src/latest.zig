const std = @import("std");

/// One pending request, any number of publishers, exactly one consumer.
/// Keep the queue at a stable address. Values are shallow copies. The caller
/// owns every value returned by replace, take or close.
pub fn Latest(comptime T: type) type {
    return struct {
        const Self = @This();
        mutex: std.Thread.Mutex = .{},
        ready: std.Thread.ResetEvent = .{},
        pending: ?T = null,
        closed: bool = false,

        /// Replace any unclaimed request and return it for disposal.
        /// After close the caller gets its own value back.
        pub fn replace(self: *Self, value: T) ?T {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (self.closed) return value;
            const previous = self.pending;
            self.pending = value;
            self.ready.set();
            return previous;
        }

        /// Only the consumer calls take. With wait=false, null means idle.
        pub fn take(self: *Self, wait: bool) error{Cancelled}!?T {
            if (wait) self.ready.wait() else if (!self.ready.isSet()) return null;
            self.mutex.lock();
            defer self.mutex.unlock();
            if (self.closed) return error.Cancelled;
            const value = self.pending;
            self.pending = null;
            // Only this thread can wait. Reset under the same lock as
            // publication so a newer request cannot lose its signal.
            self.ready.reset();
            return value;
        }

        /// Check between chunks of work. True if another request arrived
        /// since the last successful take, or the queue was closed.
        pub fn superseded(self: *const Self) bool {
            return self.ready.isSet();
        }

        /// Wake the consumer and return the unclaimed request once.
        /// Call before joining a worker that may be waiting in take.
        pub fn close(self: *Self) ?T {
            self.mutex.lock();
            defer self.mutex.unlock();
            self.closed = true;
            const previous = self.pending;
            self.pending = null;
            self.ready.set();
            return previous;
        }
    };
}

test "latest returns displaced, claimed, abandoned and rejected values to their owners" {
    const t = std.testing;
    var q = Latest(*u8){};
    defer if (q.close()) |p| t.allocator.destroy(p);
    try t.expect(try q.take(false) == null);
    try t.expect(!q.superseded());
    for (0..2) |i| {
        const request = try t.allocator.create(u8);
        request.* = @intCast(i);
        if (q.replace(request)) |old| {
            defer t.allocator.destroy(old);
            try t.expectEqual(0, old.*);
        }
    }
    const claimed = (try q.take(false)).?;
    defer t.allocator.destroy(claimed);
    try t.expectEqual(1, claimed.*);
    try t.expect(!q.superseded());
    const abandoned = try t.allocator.create(u8);
    try t.expect(q.replace(abandoned) == null);
    try t.expect(q.superseded());
    t.allocator.destroy(q.close().?);
    try t.expect(q.close() == null);
    const rejected = try t.allocator.create(u8);
    t.allocator.destroy(q.replace(rejected).?);
    try t.expect(q.superseded());
    try t.expectError(error.Cancelled, q.take(false));
    try t.expectError(error.Cancelled, q.take(true));
}

test "latest transfers every request exactly once across concurrent publishers" {
    if (@import("builtin").single_threaded) return error.SkipZigTest;
    const count = 4096;
    const Counter = std.atomic.Value(u32);
    const State = struct {
        queue: Latest(usize) = .{},
        seen: [count * 2]Counter = @splat(Counter.init(0)),

        fn record(self: *@This(), id: usize) void {
            _ = self.seen[id].fetchAdd(1, .monotonic);
        }
        fn publish(self: *@This(), base: usize) void {
            for (base..base + count) |id| {
                if (self.queue.replace(id)) |old| self.record(old);
            }
        }
        fn consume(self: *@This()) void {
            var last: [2]?usize = .{ null, null };
            while (self.queue.take(true) catch return) |id| {
                const prev = &last[id / count];
                if (prev.*) |p| std.debug.assert(p < id);
                prev.* = id;
                self.record(id);
            }
        }
    };
    var state = State{};
    {
        const consumer = try std.Thread.spawn(.{}, State.consume, .{&state});
        defer consumer.join();
        defer if (state.queue.close()) |last| state.record(last);
        const writer = try std.Thread.spawn(.{}, State.publish, .{ &state, count });
        state.publish(0);
        writer.join();
    }
    for (&state.seen) |*n| try std.testing.expectEqual(1, n.load(.monotonic));
}

//! One bounded background producer, drained in batches by the model.
//! No hidden executor. Keep the worker stationary from start through deinit.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const Mailbox = @import("mailbox.zig").Mailbox;
const Waker = @import("waker.zig");

pub const Lines = @import("stream_lines.zig").Lines;
pub const Latest = @import("latest.zig").Latest;
pub const supports_pipe = builtin.os.tag == .linux or builtin.os.tag == .macos;

/// One-shot worker. The owner calls start, drain, cancel and deinit from
/// one thread. The callback alone uses Sender. Messages are shallow copies;
/// prefer inline data. If values own resources, release every delivered
/// value and use deinitWith to dispose of any remaining messages.
pub fn Worker(comptime T: type, comptime capacity: usize) type {
    return struct {
        const Self = @This();
        sender: Sender = .{},
        thread: ?std.Thread = null,
        completed: std.Thread.ResetEvent = .{},
        failure: ?anyerror = null,
        wake: ?[2]i32 = null,

        /// Opt into event-driven delivery. Pass the same waker to ui.run
        /// and drain a nonempty buffer in onWake. The waker must outlive
        /// this worker and the app loop. No per-message allocation.
        pub fn initWithWaker(waker: *Waker) Self {
            return .{ .sender = .{ .waker = waker } };
        }

        pub const Sender = struct {
            waker: ?*Waker = null,
            inbox: Mailbox(T, capacity) = .{},
            stop: std.Thread.ResetEvent = .{},

            fn signal(self: *Sender) void {
                // Publication already transferred ownership. A live, private
                // waker has room for its single marker. Never ask the sender
                // to retry a successfully queued value.
                if (self.waker) |w| w.notify() catch {};
            }

            /// Wait for room. On cancellation no ownership transfers.
            pub fn send(self: *Sender, value: T) error{Cancelled}!void {
                self.inbox.send(value) catch return error.Cancelled;
                self.signal();
            }

            /// Call periodically in CPU-bound loops, even between sends.
            pub fn check(self: *const Sender) error{Cancelled}!void {
                if (self.stop.isSet()) return error.Cancelled;
            }

            /// Interruptible delay in nanoseconds.
            pub fn sleep(self: *Sender, ns: u64) error{Cancelled}!void {
                self.stop.timedWait(ns) catch return;
                return error.Cancelled;
            }
        };

        /// Context is copied into the thread. Any pointers it contains must
        /// remain valid through deinit. Propagate Sender errors with try.
        pub fn start(self: *Self, context: anytype, comptime produce: fn (@TypeOf(context), *Sender) anyerror!void) !void {
            if (self.thread != null or self.completed.isSet()) return error.AlreadyStarted;
            const Context = @TypeOf(context);
            const Runner = struct {
                fn run(worker: *Self, ctx: Context) void {
                    produce(ctx, &worker.sender) catch |err| {
                        worker.failure = err;
                    };
                    worker.sender.inbox.close();
                    worker.completed.set();
                    worker.sender.signal();
                }
            };
            self.thread = try std.Thread.spawn(.{}, Runner.run, .{ self, context });
        }

        /// For Worker(Lines(n).Line, capacity), decode a borrowed Linux or
        /// macOS pipe. Reserve it exclusively for this reader until deinit.
        /// Cancellation wakes an idle poll without closing the input.
        pub fn startPipe(self: *Self, file: std.fs.File) !void {
            if (!supports_pipe) return error.UnsupportedPlatform;
            if (self.thread != null or self.completed.isSet()) return error.AlreadyStarted;
            if ((try file.stat()).kind != .named_pipe) return error.ExpectedPipe;
            const fds = try posix.pipe2(.{ .CLOEXEC = true });
            errdefer {
                posix.close(fds[0]);
                posix.close(fds[1]);
            }
            try self.start(Pipe{ .file = file, .interrupt = fds[0] }, Pipe.run);
            self.wake = fds;
        }

        const Pipe = struct {
            file: std.fs.File,
            interrupt: i32,

            fn run(pipe: Pipe, sender: *Sender) !void {
                var fds = [_]posix.pollfd{
                    .{ .fd = pipe.file.handle, .events = posix.POLL.IN, .revents = 0 },
                    .{ .fd = pipe.interrupt, .events = posix.POLL.IN, .revents = 0 },
                };
                var buffer: [8192]u8 = undefined;
                var lines = T.Decoder{};
                while (true) {
                    _ = try posix.poll(&fds, -1);
                    if (fds[1].revents != 0) return error.Cancelled;
                    if (fds[0].revents & (posix.POLL.ERR | posix.POLL.NVAL) != 0) return error.PipeReadFailed;
                    // POLLIN and POLLHUP can arrive together. Read through EOF.
                    const n = pipe.file.read(&buffer) catch |err| switch (err) {
                        error.WouldBlock => continue,
                        else => return err,
                    };
                    if (n == 0) break;
                    var chunk: []const u8 = buffer[0..n];
                    while (lines.next(&chunk)) |line| try sender.send(line);
                }
                if (lines.finish()) |last| try sender.send(last);
            }
        };

        pub const Batch = struct {
            count: usize,
            done: bool,
            /// Available only with done. Process the final count first.
            failure: ?anyerror,
        };

        /// Never waits for new messages. After done, stop scheduling ticks.
        pub fn drain(self: *Self, out: []T) Batch {
            // Acquire before draining: the producer may complete between
            // these two operations. In that case report done on the next turn.
            const completed = self.completed.isSet();
            const batch = self.sender.inbox.drain(out);
            const done = completed and batch.done;
            // Several sends may share a single wake. Rearm if this turn
            // used its full budget, including when the producer has exited.
            if (!done and out.len != 0 and batch.count == out.len) self.sender.signal();
            return .{ .count = batch.count, .done = done, .failure = if (done) self.failure else null };
        }

        /// Stop accepting values, preserving queued ones. Does not join.
        pub fn cancel(self: *Self) void {
            if (self.thread == null) return;
            self.sender.stop.set();
            self.sender.inbox.close();
            if (supports_pipe) if (self.wake) |fds| {
                // Hang up the private pipe to wake poll. Keep the read
                // end alive until the worker returns.
                if (fds[1] >= 0) {
                    posix.close(fds[1]);
                    self.wake.?[1] = -1;
                }
            };
        }

        /// Cancel, join and release internal resources. An arbitrary blocking
        /// operation in a custom producer must arrange its own interruption.
        pub fn deinit(self: *Self) void {
            const thread = self.thread orelse return;
            self.cancel();
            thread.join();
            self.thread = null;
            if (supports_pipe) if (self.wake) |fds| {
                posix.close(fds[0]);
                self.wake = null;
            };
        }

        /// Cancel and join like deinit, then dispose of each message that
        /// the producer successfully sent but the consumer never drained.
        /// The disposer runs on the caller's thread without the queue lock.
        /// A failed send is always the producer's responsibility.
        pub fn deinitWith(self: *Self, context: anytype, comptime dispose: fn (@TypeOf(context), T) void) void {
            self.deinit();
            while (self.sender.inbox.tryReceive() catch null) |message| {
                dispose(context, message);
            }
        }
    };
}

test "latest requests supersede active work and close interrupts a waiting worker" {
    if (builtin.single_threaded) return error.SkipZigTest;
    const t = std.testing;
    const Job = Worker(u32, 1);
    const Producer = struct {
        requests: Latest(u32) = .{},
        active: std.Thread.ResetEvent = .{},
        sent: std.Thread.ResetEvent = .{},

        fn run(self: *@This(), sender: *Job.Sender) !void {
            const first = (try self.requests.take(true)).?;
            self.active.set();
            while (!self.requests.superseded()) try sender.check();
            const next = (try self.requests.take(true)).?;
            try sender.send(first + next);
            self.sent.set();
            _ = try self.requests.take(true);
        }
    };
    var producer = Producer{};
    var job = Job{};
    try job.start(&producer, Producer.run);
    defer job.deinit();
    defer _ = producer.requests.close();
    try t.expect(producer.requests.replace(20) == null);
    try producer.active.timedWait(5 * std.time.ns_per_s);
    try t.expect(producer.requests.replace(22) == null);
    try producer.sent.timedWait(5 * std.time.ns_per_s);
    try t.expect(producer.requests.close() == null);
    try job.completed.timedWait(5 * std.time.ns_per_s);
    var buf: [1]u32 = undefined;
    const batch = job.drain(&buf);
    try t.expect(batch.done and batch.failure.? == error.Cancelled);
    try t.expectEqual(1, batch.count);
    try t.expectEqual(42, buf[0]);
}

test "owned messages are released exactly once on cancellation and early return" {
    if (builtin.single_threaded) return error.SkipZigTest;
    const t = std.testing;
    // Zig 0.14 cannot always unwind past a Linux pthread entry point.
    // Retain cross-thread leak and double-free checks without backtraces.
    var heap: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
    defer std.debug.assert(heap.deinit() == .ok);
    const Job = Worker(*u8, 2);
    const Owner = struct {
        allocator: std.mem.Allocator,
        full: std.Thread.ResetEvent = .{},
        dropped: u8 = 0,

        fn run(self: *@This(), sender: *Job.Sender) !void {
            for (0..4) |i| {
                const value = try self.allocator.create(u8);
                errdefer self.allocator.destroy(value);
                value.* = @intCast(i);
                if (i == 2) self.full.set();
                try sender.send(value);
            }
        }
        fn drop(self: *@This(), value: *u8) void {
            self.dropped |= @as(u8, 1) << @intCast(value.*);
            self.allocator.destroy(value);
        }
    };
    var owner = Owner{ .allocator = heap.allocator() };
    var job = Job{};
    try job.start(&owner, Owner.run);
    defer job.deinitWith(&owner, Owner.drop);
    try owner.full.timedWait(5 * std.time.ns_per_s);
    job.cancel();
    var batch: [1]*u8 = undefined;
    try t.expectEqual(1, job.drain(&batch).count);
    try t.expectEqual(0, batch[0].*);
    owner.allocator.destroy(batch[0]);
    job.deinitWith(&owner, Owner.drop);
    try t.expectEqual(2, owner.dropped);
}

test "a full queue cancels without losing its buffered value" {
    if (builtin.single_threaded) return error.SkipZigTest;
    const t = std.testing;
    const Job = Worker(u8, 1);
    const Producer = struct {
        fn run(ready: *std.Thread.ResetEvent, sender: *Job.Sender) !void {
            try sender.send(7);
            ready.set();
            try sender.send(8);
        }
    };
    var ready = std.Thread.ResetEvent{};
    var job = Job{};
    try job.start(&ready, Producer.run);
    defer job.deinit();
    try t.expectError(error.AlreadyStarted, job.start(&ready, Producer.run));
    try ready.timedWait(5 * std.time.ns_per_s);
    job.cancel();
    job.cancel();
    try job.completed.timedWait(5 * std.time.ns_per_s);
    var values: [2]u8 = undefined;
    const batch = job.drain(&values);
    try t.expect(batch.done and batch.failure.? == error.Cancelled);
    try t.expectEqualSlices(u8, &.{7}, values[0..batch.count]);
}

test "failure is delivered after the last bounded batch" {
    if (builtin.single_threaded) return error.SkipZigTest;
    const t = std.testing;
    const Job = Worker(u8, 3);
    const Producer = struct {
        fn run(_: void, sender: *Job.Sender) !void {
            for ("abc") |b| try sender.send(b);
            return error.SourceFailed;
        }
    };
    var job = Job{};
    try job.start({}, Producer.run);
    defer job.deinit();
    try job.completed.timedWait(5 * std.time.ns_per_s);
    var buf: [2]u8 = undefined;
    const one = job.drain(&buf);
    try t.expect(!one.done and one.failure == null);
    try t.expectEqualStrings("ab", buf[0..one.count]);
    const two = job.drain(&buf);
    try t.expect(two.done and two.failure.? == error.SourceFailed);
    try t.expectEqualStrings("c", buf[0..two.count]);
}

test "cancel interrupts long delays" {
    if (builtin.single_threaded) return error.SkipZigTest;
    const Job = Worker(u8, 1);
    const Producer = struct {
        fn run(ready: *std.Thread.ResetEvent, sender: *Job.Sender) !void {
            try sender.check();
            ready.set();
            try sender.sleep(30 * std.time.ns_per_s);
        }
    };
    var ready = std.Thread.ResetEvent{};
    var job = Job{};
    try job.start(&ready, Producer.run);
    defer job.deinit();
    try ready.timedWait(5 * std.time.ns_per_s);
    job.cancel();
    try job.completed.timedWait(5 * std.time.ns_per_s);
    try std.testing.expect(job.drain(&.{}).failure.? == error.Cancelled);
}

test "pipe cancellation interrupts a silent producer without taking ownership" {
    if (builtin.single_threaded or !supports_pipe) return error.SkipZigTest;
    const fds = try posix.pipe();
    defer posix.close(fds[0]);
    defer posix.close(fds[1]);
    var job = Worker(Lines(32).Line, 1){};
    try job.startPipe(.{ .handle = fds[0] });
    defer job.deinit();
    job.cancel();
    try job.completed.timedWait(5 * std.time.ns_per_s);
    try std.testing.expect(job.drain(&.{}).failure.? == error.Cancelled);
    job.deinit();
    try std.testing.expectEqual(1, try posix.write(fds[1], "a"));
}

test "pipe close drains pending bytes including an unfinished final line" {
    if (builtin.single_threaded or !supports_pipe) return error.SkipZigTest;
    const t = std.testing;
    const fds = try posix.pipe();
    defer posix.close(fds[0]);
    const Line = Lines(7).Line;
    {
        const writer = std.fs.File{ .handle = fds[1] };
        defer writer.close();
        try writer.writeAll("🦀\r\nlast");
    }
    var job = Worker(Line, 2){};
    try job.startPipe(.{ .handle = fds[0] });
    defer job.deinit();
    try job.completed.timedWait(5 * std.time.ns_per_s);
    var buf: [2]Line = undefined;
    const batch = job.drain(&buf);
    try t.expect(batch.done and batch.failure == null);
    try t.expectEqual(2, batch.count);
    try t.expectEqualStrings("🦀", buf[0].text());
    try t.expectEqualStrings("last", buf[1].text());
}

test "bounded drains rearm a coalesced wake and expose the final error" {
    if (builtin.single_threaded) return error.SkipZigTest;
    const t = std.testing;
    const Job = Worker(u8, 8);
    const Producer = struct {
        fn run(_: void, sender: *Job.Sender) !void {
            for (0..7) |i| try sender.send(@intCast(i));
            return error.SourceClosed;
        }
    };
    var waker = try Waker.init();
    defer waker.deinit();
    var job = Job.initWithWaker(&waker);
    try job.start({}, Producer.run);
    defer job.deinit();
    try job.completed.timedWait(5 * std.time.ns_per_s);
    var received: [7]u8 = undefined;
    for (0..4) |i| {
        try t.expect(try waker.take());
        const batch = job.drain(received[i * 2 .. @min(received.len, i * 2 + 2)]);
        try t.expectEqual(@as(usize, if (i == 3) 1 else 2), batch.count);
        try t.expectEqual(i == 3, batch.done);
        if (i == 3) try t.expectEqual(@as(?anyerror, error.SourceClosed), batch.failure);
    }
    try t.expectEqualSlices(u8, &.{ 0, 1, 2, 3, 4, 5, 6 }, &received);
}

test "empty completion wakes the observer even without a message" {
    if (builtin.single_threaded) return error.SkipZigTest;
    const t = std.testing;
    const Job = Worker(u8, 2);
    const Producer = struct {
        fn run(_: void, _: *Job.Sender) !void {}
    };
    var waker = try Waker.init();
    defer waker.deinit();
    var job = Job.initWithWaker(&waker);
    try job.start({}, Producer.run);
    defer job.deinit();
    var timer = try std.time.Timer.start();
    while (!try waker.take()) {
        try t.expect(timer.read() < 5 * std.time.ns_per_s);
        std.Thread.yield() catch {};
    }
    var buffer: [1]u8 = undefined;
    const batch = job.drain(&buffer);
    try t.expect(batch.done and batch.count == 0 and batch.failure == null);
}

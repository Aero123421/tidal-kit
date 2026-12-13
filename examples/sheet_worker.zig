//! Coalesce sort requests without closing over mutable application state.
//! The index and its original bytes must outlive this worker.
const std = @import("std");
const ui = @import("tidal");
const Order = @import("sheet_order.zig");
const Worker = @This();

pub const Request = struct { sort: ?ui.DataGrid.Sort, id: u64 };
pub const Result = struct {
    request: Request,
    order: ?Order = null,
    failure: ?anyerror = null,

    pub fn dispose(_: void, result: Result) void {
        if (result.order) |o| o.deinit();
    }
};

const Job = ui.stream.Worker(Result, 1);
const Inbox = ui.stream.Latest(Request);

job: Job,
queue: Inbox = .{},
allocator: std.mem.Allocator,
data: *const ui.records.Delimited,
header: bool,

pub fn init(a: std.mem.Allocator, data: *const ui.records.Delimited, header: bool, waker: *ui.Waker) Worker {
    return .{ .job = Job.initWithWaker(waker), .allocator = a, .data = data, .header = header };
}

pub fn start(self: *Worker) !void {
    try self.job.start(self, work);
}

pub fn deinit(self: *Worker) void {
    _ = self.queue.close();
    self.job.deinitWith({}, Result.dispose);
}

pub fn submit(self: *Worker, request: Request) void {
    _ = self.queue.replace(request);
}

pub fn take(self: *Worker) ?Result {
    var batch: [1]Result = undefined;
    if (self.job.drain(&batch).count == 0) return null;
    return batch[0];
}

fn work(self: *Worker, sender: *Job.Sender) !void {
    while (try self.queue.take(true)) |req| {
        const sorted = Order.build(self.allocator, self.data, self.header, req.sort, &self.queue, cancelled) catch |err| {
            if (err == error.Cancelled) continue;
            try sender.send(.{ .request = req, .failure = err });
            continue;
        };
        errdefer sorted.deinit();
        try sender.send(.{ .request = req, .order = sorted });
    }
}

fn cancelled(queue: *Inbox) bool {
    return queue.superseded();
}

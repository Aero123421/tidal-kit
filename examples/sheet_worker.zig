//! One worker serializes sorts and searches. A search borrows a snapshot
//! of the current permutation. Only this worker can publish its replacement,
//! so the UI cannot release that permutation while a search is using it.
//! Join before destroying the table, index or original bytes.
const std = @import("std");
const ui = @import("tidal");
const Order = @import("sheet_order.zig");
const Find = @import("sheet_find.zig");
const Worker = @This();

pub const Request = struct {
    id: u64 = 0,
    sort: ?ui.DataGrid.Sort = null,
    search: ?struct { query: Find.Query, order: Order } = null,

    pub fn run(
        req: *const Request,
        a: std.mem.Allocator,
        data: *const ui.records.Delimited,
        header: bool,
        context: anytype,
        comptime check: fn (@TypeOf(context)) bool,
    ) !Result {
        if (req.search) |*search| return .{
            .request = req.*,
            .hits = try Find.build(a, data, search.order, &search.query, context, check),
        };
        return .{ .request = req.*, .order = try Order.build(a, data, header, req.sort, context, check) };
    }
};
pub const Result = struct {
    request: Request,
    order: ?Order = null,
    hits: ?Find = null,
    failure: ?anyerror = null,

    pub fn dispose(_: void, result: Result) void {
        if (result.hits) |h| h.deinit();
        if (result.order) |o| o.deinit();
    }
};

const Job = ui.stream.Worker(Result, 1);
const Inbox = ui.stream.Latest(union(enum) { run: Request, cancel });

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
    _ = self.queue.replace(.{ .run = request });
}

pub fn cancel(self: *Worker) void {
    _ = self.queue.replace(.cancel);
}

pub fn take(self: *Worker) ?Result {
    var batch: [1]Result = undefined;
    if (self.job.drain(&batch).count == 0) return null;
    return batch[0];
}

fn work(self: *Worker, sender: *Job.Sender) !void {
    while (try self.queue.take(true)) |op| {
        const req = switch (op) {
            .cancel => continue,
            .run => |*req| req,
        };
        const result = req.run(self.allocator, self.data, self.header, &self.queue, cancelled) catch |err| {
            if (err == error.Cancelled) continue;
            try sender.send(.{ .request = req.*, .failure = err });
            continue;
        };
        errdefer Result.dispose({}, result);
        try sender.send(result);
    }
}

fn cancelled(queue: *Inbox) bool {
    return queue.superseded();
}

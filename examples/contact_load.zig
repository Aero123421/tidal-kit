//! One PNG decode at a time. Keep the loader stationary after start.
//! Paths, their bytes, the waker and the thread-safe allocator must stay
//! alive until deinit joins the worker.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("tidal");
const Loader = @This();
const Allocator = std.mem.Allocator;
const win = std.os.windows;
const batch_bytes = 128 * 1024;
const max_bytes = 16 * 1024 * 1024;

pub const Result = struct {
    index: usize,
    generation: u64 = 0,
    bitmap: ?ui.png.Bitmap = null,
    width: usize = 0,
    height: usize = 0,
    size: usize = 0,
    failure: ?anyerror = null,

    pub fn deinit(self: *Result, a: Allocator) void {
        if (self.bitmap) |*image| image.deinit(a);
        self.bitmap = null;
    }

    fn dispose(a: Allocator, value: Result) void {
        var result = value;
        result.deinit(a);
    }
};

const Job = ui.stream.Worker(Result, 1);
job: Job,
queue: ui.stream.Latest(struct { index: ?usize, generation: u64 }) = .{},
// Only the UI thread reads or changes this counter.
generation: u64 = 0,
allocator: Allocator,
paths: []const []const u8,

pub fn init(a: Allocator, paths: []const []const u8, waker: *ui.Waker) Loader {
    return .{ .job = Job.initWithWaker(waker), .allocator = a, .paths = paths };
}

pub fn start(self: *Loader) !void {
    try self.job.start(self, work);
}

pub fn deinit(self: *Loader) void {
    _ = self.queue.close();
    self.job.deinitWith(self.allocator, Result.dispose);
}

/// Replace the pending request and interrupt the current one. Null retires
/// work when the new layout needs no further reads.
pub fn submit(self: *Loader, index: ?usize) void {
    self.generation +%= 1;
    _ = self.queue.replace(.{ .index = index, .generation = self.generation });
}

/// Transfers ownership to the caller. Release with Result.deinit.
pub fn take(self: *Loader) ?Result {
    var batch: [1]Result = undefined;
    if (self.job.drain(&batch).count == 0) return null;
    // Publication may race a page change, even a round trip to the
    // same index. A full drain rearms the waker for the next result.
    if (batch[0].generation != self.generation) {
        batch[0].deinit(self.allocator);
        return null;
    }
    return batch[0];
}

fn work(self: *Loader, sender: *Job.Sender) !void {
    while (try self.queue.take(true)) |request| {
        const index = request.index orelse continue;
        var result = Result{ .index = index, .generation = request.generation };
        if (index >= self.paths.len) {
            result.failure = error.InvalidIndex;
        } else {
            decode(self.allocator, self.paths[index], &result, &self.queue) catch |err| {
                if (err == error.Cancelled) continue;
                result.failure = err;
            };
        }
        if (self.queue.superseded()) {
            result.deinit(self.allocator);
            continue;
        }
        errdefer result.deinit(self.allocator);
        try sender.send(result);
    }
}

/// Synchronous equivalent of one worker request, including decode failures.
pub fn load(a: Allocator, path: []const u8, index: usize) Result {
    var result = Result{ .index = index };
    decode(a, path, &result, null) catch |err| {
        result.failure = err;
    };
    return result;
}

extern "kernel32" fn GetFileType(handle: win.HANDLE) callconv(.winapi) win.DWORD;

fn openFile(path: []const u8) !std.fs.File {
    if (std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
    const dir = std.fs.cwd();
    if (builtin.os.tag == .windows) {
        const file = try dir.openFile(path, .{});
        errdefer file.close();
        // File.stat alone does not distinguish consoles or pipes on Windows.
        if (GetFileType(file.handle) != 1) return error.ExpectedRegularFile; // FILE_TYPE_DISK
        return file;
    }
    // Avoid opening devices. A FIFO substituted after stat must not wait
    // for a writer. Check the actual handle again before reading.
    if ((try dir.statFile(path)).kind != .file) return error.ExpectedRegularFile;
    return .{ .handle = try std.posix.open(path, .{ .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true }, 0) };
}

fn check(queue: anytype) !void {
    if (@TypeOf(queue) != @TypeOf(null) and queue.superseded()) return error.Cancelled;
}

fn decode(a: Allocator, path: []const u8, result: *Result, queue: anytype) !void {
    try check(queue);
    const file = try openFile(path);
    defer file.close();
    const stat = try file.stat();
    if (stat.kind != .file) return error.ExpectedRegularFile;
    result.size = std.math.cast(usize, stat.size) orelse return error.ImageTooLarge;
    if (result.size > max_bytes) return error.ImageTooLarge;

    // Allocate exactly once for the input. Never chase a growing file.
    const bytes = try a.alloc(u8, result.size);
    defer a.free(bytes);
    var pos: usize = 0;
    while (pos < bytes.len) {
        try check(queue);
        const n = try file.read(bytes[pos..@min(pos + batch_bytes, bytes.len)]);
        if (n == 0) return error.FileChanged;
        pos += n;
    }
    try check(queue);
    if (try file.getEndPos() != stat.size) return error.FileChanged;
    var decoder: ui.png.Decoder = undefined;
    try decoder.init(a, bytes, .{
        .max_width = 1024,
        .max_height = 640,
        .background = 0xffffff,
        .allow_tall = true,
    }, false);
    defer decoder.deinit();
    const rows = @max(1, batch_bytes / (decoder.rowBytes() + 1));
    while (true) {
        try check(queue);
        if (try decoder.step(rows)) break;
    }
    result.bitmap = decoder.finish().?;
    // The decoder has checked the signature, first IHDR and CRC. Its
    // bitmap dimensions may be smaller than the source dimensions.
    result.width = std.mem.readInt(u32, bytes[16..20], .big);
    result.height = std.mem.readInt(u32, bytes[20..24], .big);
}

const t = std.testing;

fn writeSample(dir: std.fs.Dir) !usize {
    const file = try dir.createFile("wide.png", .{});
    defer file.close();
    const row = [_]u8{ 12, 30, 44 } ** 1025;
    try ui.png.encode(file.writer(), .{ .w = 1025, .h = 1, .bytes = &row });
    return @intCast(try file.getEndPos());
}

fn checkSample(a: Allocator, path: []const u8, size: usize) !void {
    var result = load(a, path, 7);
    defer result.deinit(a);
    if (result.failure) |err| return err;
    try t.expectEqual(7, result.index);
    try t.expectEqual(size, result.size);
    try t.expectEqual(1025, result.width);
    try t.expectEqual(1, result.height);
    const image = result.bitmap.?;
    try t.expectEqual(1024, image.width);
    try t.expectEqual(1, image.height);
    try t.expectEqualSlices(u8, &.{ 12, 30, 44 }, image.rgb[0..3]);
}

test "contact loader keeps source dimensions and releases partial decodes" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const size = try writeSample(tmp.dir);
    const path = try tmp.dir.realpathAlloc(t.allocator, "wide.png");
    defer t.allocator.free(path);
    try t.checkAllAllocationFailures(t.allocator, checkSample, .{ path, size });
}

test "contact loader rejects nonfiles, malformed and oversized input" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var directory = load(t.allocator, ".", 0);
    defer directory.deinit(t.allocator);
    try t.expect(directory.failure != null and directory.bitmap == null);

    try tmp.dir.writeFile(.{ .sub_path = "bad.png", .data = "oops" });
    const path = try tmp.dir.realpathAlloc(t.allocator, "bad.png");
    defer t.allocator.free(path);
    var bad = load(t.allocator, path, 3);
    defer bad.deinit(t.allocator);
    try t.expectEqual(3, bad.index);
    try t.expectEqual(4, bad.size);
    try t.expect(bad.failure.? == error.InvalidPng and bad.bitmap == null);

    {
        const file = try tmp.dir.createFile("bad.png", .{});
        defer file.close();
        try file.setEndPos(max_bytes + 1);
    }
    var large = load(t.allocator, path, 3);
    defer large.deinit(t.allocator);
    try t.expect(large.failure.? == error.ImageTooLarge and large.bitmap == null);
}

extern "c" fn mkfifo(path: [*:0]const u8, mode: std.posix.mode_t) c_int;

test "contact loader returns without a FIFO writer" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(dir);
    const path = try std.fs.path.joinZ(t.allocator, &.{ dir, "fifo" });
    defer t.allocator.free(path);
    if (builtin.os.tag == .linux and !builtin.link_libc) {
        const linux = std.os.linux;
        try t.expectEqual(0, linux.mknodat(tmp.dir.fd, "fifo", linux.S.IFIFO | 0o600, 0));
    } else if (builtin.link_libc) {
        try t.expectEqual(0, mkfifo(path, 0o600));
    } else return error.SkipZigTest;
    var result = load(t.allocator, path, 1);
    defer result.deinit(t.allocator);
    try t.expect(result.failure.? == error.ExpectedRegularFile and result.bitmap == null);
}

fn awaitWake(waker: *ui.Waker) !void {
    var timer = try std.time.Timer.start();
    while (!try waker.take()) {
        if (timer.read() > 5 * std.time.ns_per_s) return error.WorkerTimeout;
        std.Thread.sleep(std.time.ns_per_ms);
    }
}

test "contact worker delivers a result and disposes an unclaimed bitmap on shutdown" {
    if (builtin.single_threaded) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    _ = try writeSample(tmp.dir);
    const path = try tmp.dir.realpathAlloc(t.allocator, "wide.png");
    defer t.allocator.free(path);
    var waker = try ui.Waker.init();
    defer waker.deinit();
    // Avoid unwinding through libc thread entry frames on Zig 0.14.
    var heap: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
    defer std.debug.assert(heap.deinit() == .ok);
    const allocator = heap.allocator();
    var loader = init(allocator, &.{ "missing", path }, &waker);
    defer loader.deinit();
    try loader.start();
    loader.submit(1);
    try awaitWake(&waker);
    var result = loader.take().?;
    defer result.deinit(allocator);
    try t.expect(result.index == 1 and result.bitmap != null);
    _ = try waker.take(); // Drain the automatic rearm after a full batch.
    loader.submit(1);
    try awaitWake(&waker);
}

test "contact worker retains responsibility for a bitmap when send is cancelled" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    _ = try writeSample(tmp.dir);
    const path = try tmp.dir.realpathAlloc(t.allocator, "wide.png");
    defer t.allocator.free(path);
    var waker = try ui.Waker.init();
    defer waker.deinit();
    var loader = init(t.allocator, &.{path}, &waker);
    defer loader.deinit();
    loader.submit(0);
    // Force the publication race deterministically on this thread.
    loader.job.sender.inbox.close();
    try t.expectError(error.Cancelled, loader.work(&loader.job.sender));
    try t.expect(loader.take() == null);
}

test "contact loader stops between file reads and between scanline batches" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const pixels = try t.allocator.alloc(u8, 1025 * 64 * 3);
    defer t.allocator.free(pixels);
    @memset(pixels, 81);
    {
        const file = try tmp.dir.createFile("two.png", .{});
        defer file.close();
        try ui.png.encode(file.writer(), .{ .w = 1025, .h = 64, .bytes = pixels });
    }
    const path = try tmp.dir.realpathAlloc(t.allocator, "two.png");
    defer t.allocator.free(path);
    // First checkpoint precedes open, then two reads, then validation
    // and two steps. Simulate replacement and shutdown without sleeps.
    const Probe = struct {
        queue: ui.stream.Latest(usize) = .{},
        count: usize = 0,
        at: usize,

        fn superseded(self: *@This()) bool {
            self.count += 1;
            if (self.count == self.at) {
                if (self.at == 3) {
                    _ = self.queue.replace(7);
                } else {
                    _ = self.queue.close();
                }
            }
            return self.queue.superseded();
        }
    };
    for ([_]usize{ 3, 6 }) |at| {
        var probe = Probe{ .at = at };
        var result = Result{ .index = 1 };
        defer result.deinit(t.allocator);
        try t.expectError(error.Cancelled, decode(t.allocator, path, &result, &probe));
        try t.expect(result.bitmap == null and result.failure == null);
    }
}

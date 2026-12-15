//! A worker owns file I/O and document indexing. The UI holds at most one
//! complete document. A new selection supersedes pending read requests.
const std = @import("std");
const ui = @import("tidal");
const Hits = @import("log_search.zig");
const Allocator = std.mem.Allocator;
const Text = []const u8;
pub const limit = 64;
pub const max_bytes = 4 * 1024 * 1024;
pub const sample_names = [_]Text{ "build.log", "review.log", "テスト.log" };
const samples = [_]Text{
    \\08:47:00  Read timetable   river-line.zip
    \\08:47:00  Service window   01 Apr – 30 Jun
    \\08:47:00  Check agency.txt
    \\08:47:00  Check calendar.txt
    \\08:47:00  Check routes.txt
    \\08:47:00  Check stops.txt
    \\08:47:00  WARN  Stop P12 has no platform number
    \\08:47:00  Check trips.txt
    \\08:47:00  Check stop_times.txt
    \\08:47:01  Normalize local departure times
    \\08:47:01  Index 418 stops on 26 routes
    \\08:47:01  Match child platforms to stations
    \\08:47:01  WARN  West Quay uses two spellings
    \\08:47:01  WARN  West Quay platform 2 has no parent
    \\08:47:01  Check connections on route R7
    \\08:47:01  Trip R7-0612   Market → South Pier
    \\08:47:01  Row 1280   06:16   East Bank     S17
    \\08:47:01  Row 1281   06:19   Slipway       S18
    \\08:47:01  Row 1282   06:21   Ferry Road    S19
    \\08:47:01  ERROR  Stop S19 absent from stops.txt
    \\08:47:01         Referenced in stop_times.txt:1282
    \\08:47:01         Nearest name   Ferry Rd  (S019)
    \\08:47:01  WARN  Skipped segment S18 → S19
    \\08:47:01  WARN  Skipped segment S19 → S20
    \\08:47:01  Check outbound trips
    \\08:47:02  Trip R7-0642   Market → South Pier
    \\08:47:02  ERROR  Unknown S19 in row 1356
    \\08:47:02  Trip R7-0712   Market → South Pier
    \\08:47:02  ERROR  Unknown S19 in row 1430
    \\08:47:02  Check inbound trips
    \\08:47:02  Trip R7-0825   South Pier → Market
    \\08:47:02  Stop S019   Ferry Rd
    \\08:47:02  Return journey complete
    \\08:47:02  Check Saturday departures
    \\08:47:02  Check Sunday departures
    \\08:47:02  Rebuild route geometry
    \\08:47:02  WARN  Shape R7-A has a gap at Ferry Road
    \\08:47:02  Calculate service intervals
    \\08:47:02  Check connection times
    \\08:47:02  Inspect route termini
    \\08:47:02  Save report   checks/river-line.txt
    \\08:47:02  ERROR  Cannot publish incomplete trips
    \\08:47:02  Current timetable retained
    ,
    "Reviewing documentation\nWARN missing reference\nERROR broken link: guide.md\n",
    "テスト開始\nError: 期待した値と異なります\n",
};

const Matches = struct {
    failed: bool,
    warning: bool,

    fn classify(line: Text) Matches {
        const failure = comptime ui.ansi.Query.init("error") catch unreachable;
        const warning = comptime ui.ansi.Query.init("warn") catch unreachable;
        return .{
            .failed = line.len >= 5 and ui.ansi.find(line, &failure, 4) != null,
            .warning = line.len >= 4 and ui.ansi.find(line, &warning, 4) != null,
        };
    }
};

pub const Report = struct {
    lines: usize = 0,
    errors: usize = 0,
    warnings: usize = 0,
    first_error: usize = 0,
    failure: ?anyerror = null,

    pub fn scan(bytes: Text) Report {
        var result = Report{};
        var it = ui.data.LineIndex.Iterator{ .rest = bytes };
        while (it.next()) |line| {
            const hit = Matches.classify(line);
            result.lines += 1;
            result.warnings += @intFromBool(hit.warning);
            if (hit.failed) {
                result.errors += 1;
                if (result.first_error == 0) result.first_error = result.lines;
            }
        }
        return result;
    }

    // Keep the machine-readable result independent of the file contents.
    pub fn write(self: Report, index: usize, out: anytype) !void {
        if (self.failure) |err| return out.print("file={d} failure={s}\n", .{ index + 1, @errorName(err) });
        try out.print("file={d} lines={d} error_lines={d} warn_lines={d} first_error={d}\n", .{ index + 1, self.lines, self.errors, self.warnings, self.first_error });
    }
};

pub const Document = struct {
    const threshold = 8 * 1024;
    const Long = struct { row: usize, line: ui.ansi.IndexedLine, after: ui.data.LineIndex.Iterator };

    lines: ui.data.LineIndex,
    // The worker prepares only long rows. Their indexes share the
    // document lifetime, even if a search is still reading a former file.
    pool: std.heap.ArenaAllocator,
    long: []const Long,
    errors: ui.data.Marks,
    warnings: ui.data.Marks,
    owned: bool,
    // A search pins the same immutable snapshot the UI displays. Changing
    // files never has to join a reader or wait for its final scan.
    refs: std.atomic.Value(usize) = std.atomic.Value(usize).init(1),

    fn retain(self: *Document) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    pub fn release(self: *Document) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        const a = self.lines.allocator;
        self.deinit();
        a.destroy(self);
    }

    pub fn init(a: Allocator, bytes: Text, owned: bool) !Document {
        var lines = try ui.data.LineIndex.init(a, bytes);
        errdefer lines.deinit();
        var errors = try ui.data.Marks.init(a, lines.len);
        errdefer errors.deinit();
        var warnings = try ui.data.Marks.init(a, lines.len);
        errdefer warnings.deinit();
        var pool = std.heap.ArenaAllocator.init(a);
        errdefer pool.deinit();
        var long = std.ArrayListUnmanaged(Long){};
        var it = lines.iterator(0);
        var i: usize = 0;
        while (it.next()) |raw| : (i += 1) {
            const hit = Matches.classify(raw);
            if (hit.failed) try errors.set(i);
            if (hit.warning) try warnings.set(i);
            if (raw.len >= threshold) try long.append(pool.allocator(), .{
                .row = i,
                .line = try ui.ansi.IndexedLine.init(pool.allocator(), raw, 4),
                .after = it,
            });
        }
        return .{
            .lines = lines,
            .errors = errors,
            .warnings = warnings,
            .owned = owned,
            .pool = pool,
            .long = long.items,
        };
    }

    pub fn deinit(self: *Document) void {
        self.pool.deinit();
        self.errors.deinit();
        self.warnings.deinit();
        if (self.owned) self.lines.allocator.free(self.lines.bytes);
        self.lines.deinit();
        self.* = undefined;
    }

    pub const Row = struct {
        bytes: Text,
        index: ?*const ui.ansi.IndexedLine = null,

        pub fn widthAtMost(self: Row, columns: usize) usize {
            if (self.index) |index| return @min(columns, index.columns);
            return ui.ansi.widthAtMost(self.bytes, 4, columns);
        }

        pub fn draw(self: Row, c: ui.Canvas, options: ui.ansi.Options) void {
            _ = if (self.index) |index| index.draw(c, options) else ui.ansi.drawLine(c, self.bytes, options);
        }
    };

    pub const Iterator = struct {
        plain: ui.data.LineIndex.Iterator,
        long: []const Long,
        pos: usize,

        pub fn next(self: *Iterator) ?Row {
            if (self.long.len != 0 and self.long[0].row == self.pos) {
                const entry = &self.long[0];
                self.long = self.long[1..];
                self.plain = entry.after;
                self.pos += 1;
                return .{ .bytes = entry.line.bytes, .index = &entry.line };
            }
            const bytes = self.plain.next() orelse return null;
            self.pos += 1;
            return .{ .bytes = bytes };
        }
    };

    /// Jump over a large row without searching for its line ending again,
    /// even when the viewport starts just below it. Elsewhere the ordinary
    /// 64-row checkpoints are close enough. Look up long rows once per page.
    pub fn iterator(self: *const Document, first: usize) Iterator {
        var lo: usize = 0;
        var hi = self.long.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.long[mid].row < first) lo = mid + 1 else hi = mid;
        }
        const plain = if (lo > 0 and first - self.long[lo - 1].row <= 64) blk: {
            const prev = &self.long[lo - 1];
            var it = prev.after;
            for (prev.row + 1..first) |_| _ = it.next() orelse break;
            break :blk it;
        } else self.lines.iterator(first);
        return .{ .plain = plain, .long = self.long[lo..], .pos = first };
    }

    pub fn line(self: *const Document, row: usize) ?Row {
        var it = self.iterator(row);
        return it.next();
    }

    pub fn report(self: *const Document) Report {
        return .{
            .lines = self.lines.len,
            .errors = self.errors.count(),
            .warnings = self.warnings.count(),
            .first_error = if (self.errors.select(0)) |i| i + 1 else 0,
        };
    }

    pub fn totals(self: *const Document, r: ui.charts.Range) ui.charts.Bar {
        return .{
            .up = self.errors.rank(r.end) - self.errors.rank(r.first),
            .down = self.warnings.rank(r.end) - self.warnings.rank(r.first),
        };
    }
};

pub const Source = struct {
    names: []const Text,
    sample: bool = false,

    pub const demo = Source{ .names = &sample_names, .sample = true };

    fn read(self: Source, a: Allocator, i: usize) !Text {
        if (self.sample) return samples[i];
        const path = self.names[i];
        const dir = std.fs.cwd();
        if ((try dir.statFile(path)).kind != .file) return error.ExpectedRegularFile;
        return dir.readFileAlloc(a, path, max_bytes);
    }

    pub fn report(self: Source, a: Allocator, i: usize) Report {
        const bytes = self.read(a, i) catch |err| return .{ .failure = err };
        defer if (!self.sample) a.free(bytes);
        return Report.scan(bytes);
    }

    fn detail(self: Source, a: Allocator, i: usize) !*Document {
        const bytes = try self.read(a, i);
        errdefer if (!self.sample) a.free(bytes);
        const doc = try a.create(Document);
        errdefer a.destroy(doc);
        doc.* = try Document.init(a, bytes, !self.sample);
        return doc;
    }

    pub fn load(self: Source, a: Allocator, request: Request) Message {
        const doc = self.detail(a, request.index) catch |err| return .{
            .index = request.index,
            .generation = request.generation,
            .report = .{ .failure = err },
        };
        return .{ .index = request.index, .generation = request.generation, .report = doc.report(), .document = doc };
    }
};

const Search = struct {
    doc: *Document,
    term: Hits.Term,
    id: u64,
};
pub const Request = struct {
    index: usize,
    generation: u64,
    search: ?Search = null,

    fn release(self: Request) void {
        if (self.search) |s| s.doc.release();
    }
};

pub const Result = struct {
    id: u64,
    hits: ?Hits = null,
    failure: ?anyerror = null,
};

pub const Message = struct {
    index: usize,
    generation: ?u64 = null,
    report: Report = .{},
    document: ?*Document = null,
    result: ?Result = null,

    pub fn dispose(_: void, msg: Message) void {
        if (msg.document) |doc| doc.release();
        if (msg.result) |result| if (result.hits) |hits| {
            var owned = hits;
            owned.deinit();
        };
    }
};

// One reader sleeps on a replaceable request slot between scans. The UI
// consumes at most one result per wake, including background file summaries.
pub const Reader = struct {
    const Job = ui.stream.Worker(Message, 1);
    job: Job,
    source: Source,
    allocator: Allocator,
    queue: ui.stream.Latest(Request) = .{},

    pub fn init(a: Allocator, source: Source, waker: *ui.Waker) Reader {
        return .{ .job = Job.initWithWaker(waker), .source = source, .allocator = a };
    }

    pub fn start(self: *Reader) !void {
        try self.job.start(self, work);
    }

    pub fn deinit(self: *Reader) void {
        if (self.queue.close()) |pending| pending.release();
        self.job.deinitWith({}, Message.dispose);
    }

    pub fn request(self: *Reader, value: Request) void {
        if (value.search) |search| search.doc.retain();
        if (self.queue.replace(value)) |old| old.release();
    }

    fn serve(self: *Reader, value: Request) ?Message {
        defer value.release();
        const search = value.search orelse return self.source.load(self.allocator, value);
        var result = Result{ .id = search.id };
        result.hits = Hits.scan(self.allocator, &search.doc.lines, search.term.value(), &self.queue) catch |err| blk: {
            if (err == error.Cancelled) return null;
            result.failure = err;
            break :blk null;
        };
        return .{ .index = value.index, .generation = value.generation, .result = result };
    }

    fn work(self: *Reader, sender: *Job.Sender) !void {
        var scanned = [_]bool{false} ** limit;
        var next: usize = 0;
        while (true) {
            try sender.check();
            while (next < self.source.names.len and scanned[next]) next += 1;
            if (try self.queue.take(next == self.source.names.len)) |value| {
                const msg = self.serve(value) orelse continue;
                errdefer Message.dispose({}, msg);
                try sender.send(msg);
                scanned[value.index] = true;
            }
            // Give the file list a turn even during repeated navigation.
            while (next < self.source.names.len and scanned[next]) next += 1;
            if (next < self.source.names.len) {
                try sender.check();
                try sender.send(.{ .index = next, .report = self.source.report(self.allocator, next) });
                next += 1;
            }
        }
    }
};

test "single pass and indexed reports count overlapping terms, CRLF, invalid bytes and no final LF" {
    const t = std.testing;
    const bytes = "\nWarn\r\n\x1b[31mERROR error WARN\r\nend\xff";
    const report = Report.scan(bytes);
    var buf: [128]u8 = undefined;
    var out = std.io.fixedBufferStream(&buf);
    try report.write(1, out.writer());
    try t.expectEqualStrings("file=2 lines=4 error_lines=1 warn_lines=2 first_error=3\n", out.getWritten());
    try t.expectEqual(0, Report.scan("").lines);
    const styled = Report.scan("ER\x1b[31mROR\x1b[m\n\x1b]8;;hidden warn\x07address");
    try t.expectEqual(1, styled.errors);
    try t.expectEqual(0, styled.warnings);
    for ([_]Text{ bytes, "", "\n", "NO ERRORS\r", &.{0}, "\n" ** 1024 } ++ samples) |text| {
        var doc = try Document.init(t.allocator, text, false);
        defer doc.deinit();
        try t.expectEqualDeep(Report.scan(text), doc.report());
    }
}

test "seek from every row across consecutive long lines, CRLF, checkpoints and final lines" {
    const t = std.testing;
    const large = "x" ** Document.threshold;
    const raw = "\r\n" ++ large ++ "\r\n" ++ large ++ "\n" ++ "a\r\n\n" ** 36 ++
        large ++ "\n" ++ "b\n" ** 63 ++ large ++ "\r";
    var doc = try Document.init(t.allocator, raw, false);
    defer doc.deinit();
    try t.expectEqual(4, doc.long.len);
    for (0..doc.lines.len + 2) |first| {
        var expected = doc.lines.iterator(first);
        var rows = doc.iterator(first);
        while (expected.next()) |bytes| {
            const row = rows.next() orelse return error.RowMissing;
            try t.expectEqual(bytes.ptr, row.bytes.ptr);
            try t.expectEqual(bytes.len, row.bytes.len);
            try t.expectEqual(bytes.len >= Document.threshold, row.index != null);
        }
        try t.expect(rows.next() == null);
    }
    try t.expect(doc.line(std.math.maxInt(usize)) == null);
}

test "early exit with a queued document or a waiting reader releases every allocation" {
    if (@import("builtin").single_threaded) return error.SkipZigTest;
    // Zig 0.14 can fail to unwind Linux pthreads. Keep leak and double-free checks.
    var heap: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
    defer std.debug.assert(heap.deinit() == .ok);
    const t = std.testing;
    var wake = try ui.Waker.init();
    defer wake.deinit();
    for ([_]usize{ 0, 1, 3 }) |drained| {
        var reader = Reader.init(heap.allocator(), Source.demo, &wake);
        defer reader.deinit();
        reader.request(.{ .index = 0, .generation = 1 });
        reader.request(.{ .index = 2, .generation = 2 });
        try reader.start();
        var seen: usize = 0;
        var clock = try std.time.Timer.start();
        while (seen < drained) {
            if (clock.read() > 2 * std.time.ns_per_s) return error.NoProgress;
            var batch: [1]Message = undefined;
            if (reader.job.drain(&batch).count == 0) {
                std.Thread.yield() catch {};
                continue;
            }
            defer Message.dispose({}, batch[0]);
            if (seen == 0) try t.expectEqual(2, batch[0].generation.?);
            seen += 1;
        }
    }
}

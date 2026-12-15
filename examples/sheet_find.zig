//! One bit per present data cell in displayed order. Checkpoints let a
//! long jump skip both empty stretches and dense runs of matches.
const std = @import("std");
const ui = @import("tidal");
const Table = @import("sheet_table.zig");
const Find = @This();
const Cell = ui.DataGrid.Cell;
const Data = ui.records.Delimited;
const Allocator = std.mem.Allocator;
const Text = []const u8;

/// Owned so an editor may change while the worker is searching. Fold only
/// ASCII. Valid UTF-8 matches begin and end on scalar boundaries, and byte
/// lengths never change, even when matching inside a composed glyph.
pub const Query = struct {
    pub const capacity = 256;
    bytes: [capacity]u8 = undefined,
    fallback: [capacity]u8 = undefined,
    len: usize,

    pub fn init(raw: Text) !Query {
        if (raw.len == 0) return error.EmptyQuery;
        if (raw.len > capacity) return error.QueryTooLong;
        if (!std.unicode.utf8ValidateSlice(raw)) return error.InvalidUtf8;
        var q = Query{ .len = raw.len };
        @memcpy(q.bytes[0..raw.len], raw);
        q.fallback[0] = 0;
        for (1..raw.len) |i| q.fallback[i] = @intCast(q.step(q.fallback[i - 1], raw[i]));
        return q;
    }

    pub fn text(self: *const Query) Text {
        return self.bytes[0..self.len];
    }

    // Reuse the longest matching prefix on a mismatch (KMP).
    fn step(self: *const Query, matched: usize, byte: u8) usize {
        var n = matched;
        while (std.ascii.toLower(self.bytes[n]) != std.ascii.toLower(byte)) {
            if (n == 0) return 0;
            n = self.fallback[n - 1];
        }
        return n + 1;
    }

    /// First half-open byte span in the decoded value, never the CSV spelling.
    pub fn find(self: *const Query, value: Text) ?ui.search.Match {
        if (value.len < self.len) return null;
        var n: usize = 0;
        for (value, 1..) |byte, end| {
            n = self.step(n, byte);
            if (n == self.len) return .{ .start = end - n, .end = end };
        }
        return null;
    }
};

const stride = 128;
const Checkpoint = struct { bit: u32, hits: u32 };

allocator: Allocator,
data: *const Data,
order: Table.Order,
query: Query,
words: []u64,
blocks: []Checkpoint,
count: usize = 0,

/// Borrow data and the immutable Order permutation until deinit. Scan only
/// real fields. Poll before each field, including within very wide rows.
pub fn build(
    a: Allocator,
    data: *const Data,
    order: Table.Order,
    query: *const Query,
    context: anytype,
    comptime cancelled: fn (@TypeOf(context)) bool,
) !Find {
    if (cancelled(context)) return error.Cancelled;
    var total: usize = 0;
    // The total is independent of sort order. Count in file order for locality.
    for (order.first..order.first + order.len()) |r| {
        if (r % stride == 0 and cancelled(context)) return error.Cancelled;
        total += data.columns(r);
    }
    const words = try a.alloc(u64, (total + 63) / 64);
    errdefer a.free(words);
    @memset(words, 0);
    const blocks = try a.alloc(Checkpoint, (order.len() + stride - 1) / stride);
    errdefer a.free(blocks);
    var result = Find{ .allocator = a, .data = data, .order = order, .query = query.*, .words = words, .blocks = blocks };
    // Only doubled quotes require a decode buffer. Do not borrow the UI's.
    var scratch: []u8 = &.{};
    defer a.free(scratch);
    var bit: usize = 0;
    for (0..order.len()) |i| {
        if (i % stride == 0) blocks[i / stride] = .{ .bit = @intCast(bit), .hits = @intCast(result.count) };
        const row = order.source(i);
        for (0..data.columns(row)) |j| {
            if (cancelled(context)) return error.Cancelled;
            const field = data.cell(row, j).?;
            const value = field.value(scratch) catch blk: {
                if (scratch.len != 0) return error.FieldTooLong;
                scratch = try a.alloc(u8, Table.field_limit);
                break :blk try field.value(scratch);
            };
            if (query.find(value) != null) {
                words[bit / 64] |= @as(u64, 1) << @truncate(bit);
                result.count += 1;
            }
            bit += 1;
        }
    }
    if (cancelled(context)) return error.Cancelled;
    return result;
}

pub fn deinit(self: Find) void {
    self.allocator.free(self.blocks);
    self.allocator.free(self.words);
}

/// Zero-based rank of the first hit at or after the cursor, wrapping once.
/// Missing trailing cells sort after every present field on their row.
pub fn first(self: *const Find, at: Cell) ?usize {
    if (self.count == 0) return null;
    if (at.row >= self.order.len()) return 0;
    const block = self.blocks[at.row / stride];
    var end: usize = block.bit;
    for (at.row - at.row % stride..at.row) |i| end += self.data.columns(self.order.source(i));
    end += @min(at.column, self.data.columns(self.order.source(at.row)));
    var rank: usize = block.hits;
    var pos: usize = block.bit;
    while (pos < end) : (pos = (pos | 63) + 1) {
        var word = self.words[pos / 64] >> @truncate(pos);
        if (end - pos < 64) word &= (@as(u64, 1) << @intCast(end - pos)) - 1;
        rank += @popCount(word);
    }
    return if (rank == self.count) 0 else rank;
}

/// Resolve a display-order rank without rescanning any field values.
pub fn cell(self: *const Find, rank: usize) ?Cell {
    if (rank >= self.count) return null;
    // Last checkpoint with at most rank hits before it. Empty blocks can
    // have the same cumulative count as a distant nonempty block.
    var lo: usize = 0;
    var hi = self.blocks.len;
    while (lo + 1 < hi) {
        const mid = (lo + hi) / 2;
        if (self.blocks[mid].hits <= rank) lo = mid else hi = mid;
    }
    const block = self.blocks[lo];
    var skip = rank - block.hits;
    var pos: usize = block.bit;
    while (true) : (pos = (pos | 63) + 1) {
        var word = self.words[pos / 64] >> @truncate(pos);
        const n = @popCount(word);
        if (skip < n) {
            for (0..skip) |_| word &= word - 1;
            pos += @ctz(word);
            break;
        }
        skip -= n;
    }
    var column = pos - block.bit;
    for (lo * stride..self.order.len()) |row| {
        const width = self.data.columns(self.order.source(row));
        if (column < width) return .{ .row = row, .column = column };
        column -= width;
    }
    unreachable;
}

const t = std.testing;
fn never(_: void) bool {
    return false;
}

test "find decodes CSV before matching and returns one hit per cell in sorted order" {
    const csv = "entry,price,note\r\n10,0007,\"a\"\"b\r\nENTRY entry\"\r\n1,7,entry\r\n9,,\"\"\r\n2";
    var table = try Table.init(t.allocator, csv, ',', true, .{ .column = 0 });
    defer table.deinit();
    var bytes = "Entry".*;
    const q = try Query.init(&bytes);
    const hits = try build(t.allocator, &table.data, table.order, &q, {}, never);
    defer hits.deinit();
    @memset(&bytes, 'x');
    try t.expectEqualStrings("Entry", hits.query.text());
    try t.expectEqual(2, hits.count);
    try t.expectEqual(Cell{ .row = 0, .column = 2 }, hits.cell(0).?);
    try t.expectEqual(Cell{ .row = 3, .column = 2 }, hits.cell(1).?);
    try t.expect(hits.cell(2) == null);
    try t.expectEqual(1, hits.first(.{ .row = 1, .column = 2 }).?);
    try t.expectEqual(1, hits.first(.{ .row = 3, .column = 2 }).?);
    try t.expectEqual(0, hits.first(.{ .row = 3, .column = 3 }).?);
    var scratch: [32]u8 = undefined;
    const value = try table.data.cell(table.order.source(3), 2).?.value(&scratch);
    try t.expectEqual(ui.search.Match{ .start = 5, .end = 10 }, hits.query.find(value).?);
    for ([_]Text{ "0007", "a\"b\r\ne", "—", "\"\"", "↵" }, [_]usize{ 1, 1, 0, 0, 0 }) |needle, expected| {
        const other = try build(t.allocator, &table.data, table.order, &try Query.init(needle), {}, never);
        defer other.deinit();
        try t.expectEqual(expected, other.count);
        if (expected == 0) try t.expect(other.first(.{}) == null);
    }
}

test "find is ASCII-insensitive but preserves exact non-ASCII bytes and decoded ranges" {
    try t.expectError(error.InvalidUtf8, Query.init("\xff"));
    try t.expectError(error.QueryTooLong, Query.init("a" ** (Query.capacity + 1)));
    try t.expectError(error.EmptyQuery, Query.init(""));
    const q = try Query.init("か\u{3099}K");
    try t.expect(q.find("がk") == null);
    try t.expect(q.find("か\u{3099}K") == null);
    try t.expectEqual(ui.search.Match{ .start = 3, .end = 10 }, q.find("駅か\u{3099}k").?);
    const mark = try Query.init("\u{3099}");
    try t.expectEqual(ui.search.Match{ .start = 3, .end = 6 }, mark.find(q.text()).?);
    var table = try Table.init(t.allocator, "駅\t入口", '\t', true, null);
    defer table.deinit();
    const empty = try build(t.allocator, &table.data, table.order, &try Query.init("駅"), {}, never);
    defer empty.deinit();
    try t.expect(empty.cell(0) == null and empty.first(.{}) == null);
}

test "find reaches the last byte in a maximum-size TSV value" {
    const s = try t.allocator.alloc(u8, Table.field_limit + 2);
    defer t.allocator.free(s);
    @memset(s, 'a');
    s[1] = '\t';
    s[s.len - 1] = 'b';
    var table = try Table.init(t.allocator, s, '\t', false, null);
    defer table.deinit();
    const q = try Query.init("a" ** (Query.capacity - 1) ++ "B");
    const hits = try build(t.allocator, &table.data, table.order, &q, {}, never);
    defer hits.deinit();
    try t.expectEqual(1, hits.count);
    try t.expectEqual(Cell{ .row = 0, .column = 1 }, hits.cell(0).?);
    try t.expectEqual(ui.search.Match{ .start = Table.field_limit - Query.capacity, .end = Table.field_limit }, q.find(s[2..]).?);
}

test "find ranks agree across partial words, skipped checkpoints and missing cells" {
    const bytes = "x,x\n" ++ "z\n" ** (stride * 4) ++ "x," ** 255 ++ "x\nx\n";
    var table = try Table.init(t.allocator, bytes, ',', false, null);
    defer table.deinit();
    const hits = try build(t.allocator, &table.data, table.order, &try Query.init("x"), {}, never);
    defer hits.deinit();
    try t.expectEqual(259, hits.count);
    try t.expectEqual(2, hits.first(.{ .row = 1, .column = 255 }).?);
    try t.expectEqual(Cell{ .row = stride * 4 + 1, .column = 255 }, hits.cell(257).?);
    for (0..hits.count) |i| {
        const rank = hits.count - 1 - i;
        try t.expectEqual(rank, hits.first(hits.cell(rank).?).?);
    }
    try t.expectEqual(0, hits.first(.{ .row = stride * 4 + 2, .column = 1 }).?);
}

test "find releases its allocations on failure and cancellation inside a wide row" {
    var table = try Table.init(t.allocator, "\"a\"\"x\"," ** 255 ++ "x", ',', false, null);
    defer table.deinit();
    const Trial = struct {
        fn run(a: Allocator, data: *const Data, order: Table.Order) !void {
            const hits = try build(a, data, order, &try Query.init("x"), {}, never);
            defer hits.deinit();
            try t.expectEqual(256, hits.count);
        }
        fn cancel(calls: *usize) bool {
            calls.* += 1;
            return calls.* == 10;
        }
    };
    try t.checkAllAllocationFailures(t.allocator, Trial.run, .{ &table.data, table.order });
    var calls: usize = 0;
    try t.expectError(error.Cancelled, build(t.allocator, &table.data, table.order, &try Query.init("x"), &calls, Trial.cancel));
}

//! A permutation of data rows. Never move the source or include its header.
//! Only the u32 permutation survives a sort. Identity order owns no storage.
const std = @import("std");
const ui = @import("tidal");
const Order = @This();
const Table = ui.records.Delimited;
const Sort = ui.DataGrid.Sort;
const Allocator = std.mem.Allocator;
const Text = []const u8;

allocator: Allocator,
first: usize,
count: usize,
ids: ?[]u32 = null,

pub fn deinit(self: Order) void {
    if (self.ids) |ids| self.allocator.free(ids);
}

pub fn len(self: Order) usize {
    return self.count;
}

/// Zero-based row in the original file, including any header.
pub fn source(self: Order, i: usize) usize {
    return self.first + if (self.ids) |ids| ids[i] else i;
}

/// Recover the selected record once when switching orders.
pub fn index(self: Order, src: usize) ?usize {
    if (src < self.first or src - self.first >= self.count) return null;
    const i = src - self.first;
    return if (self.ids) |ids| std.mem.indexOfScalar(u32, ids, @intCast(i)) else i;
}

fn trim(text: Text) Text {
    return std.mem.trim(u8, text, &std.ascii.whitespace);
}

/// Accept decimal literals only. parseFloat also accepts hex and underscores.
pub fn number(text: Text) ?f64 {
    const s = trim(text);
    for (s) |ch| switch (ch) {
        '0'...'9', '+', '-', '.', 'e', 'E' => {},
        else => return null,
    };
    const x = std.fmt.parseFloat(f64, s) catch return null;
    return if (std.math.isFinite(x)) x else null;
}

/// Missing and ASCII-whitespace-only values sort last. Preserve all other
/// whitespace when comparing text. The worker owns the returned order.
pub fn build(
    a: Allocator,
    d: *const Table,
    header: bool,
    spec: ?Sort,
    context: anytype,
    comptime cancelled: fn (@TypeOf(context)) bool,
) !Order {
    if (cancelled(context)) return error.Cancelled;
    const first = @intFromBool(header and d.row_count != 0);
    const n = d.row_count - first;
    var result = Order{ .allocator = a, .first = first, .count = n };
    const sort = spec orelse return result;
    if (n < 2 or sort.column >= d.column_count) return result;

    const ids = try a.alloc(u32, n);
    errdefer a.free(ids);
    result.ids = ids;

    // A doubled quote cannot be numeric. Stop parsing at the first text
    // value and release numeric keys before building the text index.
    numeric: {
        const values = try a.alloc(f64, n);
        defer a.free(values);
        for (values, first..) |*key, r| {
            if (cancelled(context)) return error.Cancelled;
            const field = d.cell(r, sort.column);
            const s = if (field) |f| f.value(&.{}) catch break :numeric else "";
            key.* = if (trim(s).len == 0) std.math.nan(f64) else number(s) orelse break :numeric;
        }
        try merge(a, ids, Numbers{ .values = values }, sort.descending, context, cancelled);
        return result;
    }

    // One contiguous buffer for this column. Raw lengths bound the space
    // needed after decoding, even for embedded quotes and line breaks.
    var size: usize = 0;
    for (first..d.row_count) |r| {
        if (cancelled(context)) return error.Cancelled;
        if (d.cell(r, sort.column)) |f| size += f.raw().len;
    }
    const bytes = try a.alloc(u8, size);
    defer a.free(bytes);
    const offsets = try a.alloc(u32, n + 1);
    defer a.free(offsets);
    var used: usize = 0;
    for (offsets[0..n], first..) |*offset, r| {
        if (cancelled(context)) return error.Cancelled;
        offset.* = @intCast(used);
        const field = d.cell(r, sort.column) orelse continue;
        const dst = bytes[used..];
        const s = try field.value(dst);
        if (trim(s).len == 0) continue;
        if (s.ptr != dst.ptr) @memcpy(dst[0..s.len], s);
        used += s.len;
    }
    offsets[n] = @intCast(used);
    try merge(a, ids, Strings{ .bytes = bytes, .offsets = offsets }, sort.descending, context, cancelled);
    return result;
}

const Numbers = struct {
    values: []const f64,

    fn left(self: Numbers, i: usize, j: usize, desc: bool) bool {
        const a = self.values[i];
        const b = self.values[j];
        // NaN represents only blanks, which always trail real values.
        if (std.math.isNan(b)) return true;
        if (std.math.isNan(a)) return false;
        return if (desc) a >= b else a <= b;
    }
};

const Strings = struct {
    bytes: Text,
    offsets: []const u32,

    fn get(self: Strings, i: usize) Text {
        return self.bytes[self.offsets[i]..self.offsets[i + 1]];
    }

    fn left(self: Strings, i: usize, j: usize, desc: bool) bool {
        const a = self.get(i);
        const b = self.get(j);
        if (b.len == 0) return true;
        if (a.len == 0) return false;
        const cmp = std.mem.order(u8, a, b);
        return if (desc) cmp != .lt else cmp != .gt;
    }
};

// Bottom-up merge gives cancellation points even inside the final run.
// Taking the left key on ties preserves file order in either direction.
fn merge(
    a: Allocator,
    ids: []u32,
    keys: anytype,
    desc: bool,
    context: anytype,
    comptime cancelled: fn (@TypeOf(context)) bool,
) !void {
    const scratch = try a.alloc(u32, ids.len);
    defer a.free(scratch);
    var from = ids;
    var to = scratch;
    for (ids, 0..) |*id, i| {
        if (i % 256 == 0 and cancelled(context)) return error.Cancelled;
        id.* = @intCast(i);
    }
    var width: usize = 1;
    while (width < ids.len) : (width *= 2) {
        var start: usize = 0;
        while (start < ids.len) : (start += 2 * width) {
            const mid = @min(start + width, ids.len);
            const stop = @min(mid + width, ids.len);
            var l = start;
            var r = mid;
            for (to[start..stop], start..) |*out, i| {
                // Even a pair of matching 64 KiB fields can be expensive.
                if (i % 32 == 0 and cancelled(context)) return error.Cancelled;
                if (r == stop or (l < mid and keys.left(from[l], from[r], desc))) {
                    out.* = from[l];
                    l += 1;
                } else {
                    out.* = from[r];
                    r += 1;
                }
            }
        }
        std.mem.swap([]u32, &from, &to);
    }
    if (from.ptr != ids.ptr) @memcpy(ids, from);
    if (cancelled(context)) return error.Cancelled;
}

const t = std.testing;

fn never(_: void) bool {
    return false;
}

test "finite decimal grammar" {
    try t.expectEqual(12.5, number(" +.125E+2\t").?);
    try t.expectEqual(-0.01, number("-1.e-2").?);
    try t.expectEqual(19, number("0019").?);
    for ([_]Text{ "", " ", "+", "-.", ".e1", "1e", "1e+", "1 2", "1.2.3", "0x1p2", "1_000", "Infinity", "nan", "-inf", "1e999" }) |s| {
        try t.expect(number(s) == null);
    }
}

fn expectRows(o: Order, expected: []const usize) !void {
    try t.expectEqual(expected.len, o.len());
    for (expected, 0..) |r, i| {
        try t.expectEqual(r, o.source(i));
        try t.expectEqual(i, o.index(r).?);
    }
    try t.expect(o.index(std.math.maxInt(usize)) == null);
}

test "identity order borrows no allocation and skips only an actual header" {
    var none = std.heap.FixedBufferAllocator.init(&.{});
    for ([_]Text{ "", "header", "header\na\nb" }) |input| {
        var d = try Table.init(t.allocator, input, .{});
        defer d.deinit();
        const o = try build(none.allocator(), &d, true, null, {}, never);
        defer o.deinit();
        try t.expect(o.index(0) == null);
        try expectRows(o, if (d.row_count > 1) &.{ 1, 2 } else &.{});
    }
}

test "numeric values and blanks stay stable in both directions" {
    var d = try Table.init(t.allocator, "id,value\na,10\nb,\"+2\"\nc,\nd,-1\ne,2e0\nf\ng,   \nh,\"\"", .{});
    defer d.deinit();
    for ([_]bool{ false, true }) |desc| {
        const o = try build(t.allocator, &d, true, .{ .column = 1, .descending = desc }, {}, never);
        defer o.deinit();
        try t.expect(o.index(0) == null);
        try expectRows(o, if (desc) &.{ 1, 2, 5, 4, 3, 6, 7, 8 } else &.{ 4, 2, 5, 1, 3, 6, 7, 8 });
    }
}

test "a nonnumeric value switches the whole column to decoded ordinal text" {
    var d = try Table.init(t.allocator, "2\n10\n\n海\n\"2\"\n\"a\"\"b\"\n\"a\r\nb\"\na\n", .{});
    defer d.deinit();
    for ([_]bool{ false, true }) |desc| {
        const o = try build(t.allocator, &d, false, .{ .column = 0, .descending = desc }, {}, never);
        defer o.deinit();
        try expectRows(o, if (desc) &.{ 3, 5, 6, 7, 0, 4, 1, 2 } else &.{ 1, 0, 4, 7, 6, 5, 3, 2 });
    }
}

test "allocation failure and cancellation release all partial orders" {
    const Trial = struct {
        calls: usize = 0,
        limit: usize = std.math.maxInt(usize),

        fn stop(self: *@This()) bool {
            self.calls += 1;
            return self.calls == self.limit;
        }
        fn run(a: Allocator, d: *const Table) !void {
            const o = try build(a, d, false, .{ .column = 0 }, {}, never);
            defer o.deinit();
        }
    };
    for ([_]Text{ "3\n1\n2\n0\n4", "1\n2\n3\n4\nx" }) |input| {
        var d = try Table.init(t.allocator, input, .{});
        defer d.deinit();
        try t.checkAllAllocationFailures(t.allocator, Trial.run, .{&d});
        var probe = Trial{};
        const o = try build(t.allocator, &d, false, .{ .column = 0 }, &probe, Trial.stop);
        defer o.deinit();
        for (1..probe.calls + 1) |k| {
            var stop = Trial{ .limit = k };
            try t.expectError(error.Cancelled, build(t.allocator, &d, false, .{ .column = 0 }, &stop, Trial.stop));
        }
    }
}

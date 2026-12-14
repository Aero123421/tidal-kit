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

    // Pick one comparison rule for the whole column. Pairwise fallback
    // would make mixed integer and rounded decimal ties non-transitive.
    integers: {
        // Keep the common case (including nanosecond timestamps) to one
        // machine comparison per key. Retry with digit spans on overflow.
        compact: {
            const values = try a.alloc(i64, n);
            defer a.free(values);
            for (values, first..) |*key, r| {
                if (cancelled(context)) return error.Cancelled;
                const field = d.cell(r, sort.column);
                const s = if (field) |f| f.value(&.{}) catch break :integers else "";
                key.* = CompactIntegers.parse(trim(s)) catch |err| switch (err) {
                    error.Invalid => break :integers,
                    error.Overflow => break :compact,
                };
            }
            try merge(a, ids, CompactIntegers{ .values = values }, sort.descending, context, cancelled);
            return result;
        }
        const keys = try a.alloc(Integer, n);
        defer a.free(keys);
        for (keys, first..) |*key, r| {
            if (cancelled(context)) return error.Cancelled;
            const field = d.cell(r, sort.column);
            const s = if (field) |f| f.value(&.{}) catch break :integers else "";
            key.* = Integer.parse(d.bytes, trim(s)) orelse break :integers;
        }
        try merge(a, ids, Integers{ .bytes = d.bytes, .keys = keys }, sort.descending, context, cancelled);
        return result;
    }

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

const CompactIntegers = struct {
    values: []const i64,
    const blank = std.math.minInt(i64);

    fn parse(s: Text) error{ Invalid, Overflow }!i64 {
        if (s.len == 0) return blank;
        const digits = s[@intFromBool(s[0] == '-' or s[0] == '+')..];
        if (digits.len == 0) return error.Invalid;
        // Every 19-digit magnitude fits u64. Larger keys, including the
        // reserved sentinel, use the exact variable-length comparison.
        if (digits.len > 19) return error.Overflow;
        var n: u64 = 0;
        for (digits) |ch| {
            if (!std.ascii.isDigit(ch)) return error.Invalid;
            n = n * 10 + (ch - '0');
        }
        if (n > std.math.maxInt(i64)) return error.Overflow;
        const magnitude: i64 = @intCast(n);
        return if (s[0] == '-') -magnitude else magnitude;
    }

    fn left(self: CompactIntegers, i: usize, j: usize, desc: bool) bool {
        const a = self.values[i];
        const b = self.values[j];
        if (b == blank) return true;
        if (a == blank) return false;
        return if (desc) a >= b else a <= b;
    }
};

// Integer fields borrow their digits directly from the input. Signed digit
// counts order different magnitudes without converting to a fixed-width type.
// Keep one digit for zero (even -000) and reserve a count of zero for blanks.
const Integer = struct {
    offset: u32,
    count: i32,

    fn parse(bytes: Text, s: Text) ?Integer {
        if (s.len == 0) return .{ .offset = 0, .count = 0 };
        const start: usize = @intFromBool(s[0] == '-' or s[0] == '+');
        if (start == s.len) return null;
        var digits = s[start..];
        for (digits) |ch| if (!std.ascii.isDigit(ch)) return null;
        while (digits.len > 1 and digits[0] == '0') digits = digits[1..];
        const n: i32 = @intCast(digits.len);
        return .{
            .offset = @intCast(@intFromPtr(digits.ptr) - @intFromPtr(bytes.ptr)),
            .count = if (s[0] == '-' and digits[0] != '0') -n else n,
        };
    }

    fn digitsOf(self: Integer, bytes: Text) Text {
        return bytes[self.offset..][0..@abs(self.count)];
    }
};

const Integers = struct {
    bytes: Text,
    keys: []const Integer,

    fn left(self: Integers, i: usize, j: usize, desc: bool) bool {
        const a = self.keys[i];
        const b = self.keys[j];
        if (b.count == 0) return true;
        if (a.count == 0) return false;
        if (a.count != b.count) return if (desc) a.count > b.count else a.count < b.count;
        const cmp = std.mem.order(u8, a.digitsOf(self.bytes), b.digitsOf(self.bytes));
        return if (desc != (a.count < 0)) cmp != .lt else cmp != .gt;
    }
};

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

test "signed integers keep equal spellings and absent fields in file order" {
    const data = "id,n\na,-0010\nb,\nc,-2\nd,+09\ne, -0 \nf,-09\ng,000\nh\ni,09\nj,  \nk,-10\nl,2";
    var d = try Table.init(t.allocator, data, .{});
    defer d.deinit();
    for ([_]bool{ false, true }) |desc| {
        const o = try build(t.allocator, &d, true, .{ .column = 1, .descending = desc }, {}, never);
        defer o.deinit();
        try expectRows(o, if (desc) &.{ 4, 9, 12, 5, 7, 3, 6, 1, 11, 2, 8, 10 } else &.{ 1, 11, 6, 3, 5, 7, 12, 4, 9, 2, 8, 10 });
    }
}

test "signed limits are distinct from blanks and survive a switch to digit comparison" {
    const data = "9223372036854775807\n\n-9223372036854775808\n9223372036854775808\n-9223372036854775809\n-00009223372036854775808";
    var d = try Table.init(t.allocator, data, .{});
    defer d.deinit();
    for ([_]bool{ false, true }) |desc| {
        const o = try build(t.allocator, &d, false, .{ .column = 0, .descending = desc }, {}, never);
        defer o.deinit();
        try expectRows(o, if (desc) &.{ 3, 0, 2, 5, 4, 1 } else &.{ 4, 2, 5, 0, 3, 1 });
    }
}

test "a decimal or exponent switches every key to the same finite float order" {
    for ([_]Text{ ".0", "e0" }) |suffix| {
        const data = try std.mem.concat(t.allocator, u8, &.{ "9007199254740993\n9007199254740992\n9007199254740992", suffix, "\n2" });
        defer t.allocator.free(data);
        var d = try Table.init(t.allocator, data, .{});
        defer d.deinit();
        for ([_]bool{ false, true }) |desc| {
            const o = try build(t.allocator, &d, false, .{ .column = 0, .descending = desc }, {}, never);
            defer o.deinit();
            try expectRows(o, if (desc) &.{ 0, 1, 2, 3 } else &.{ 3, 0, 1, 2 });
        }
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
    for ([_]Text{ "3\n1\n2\n0\n4", "3\n1\n2\n0\n9223372036854775808", "3\n1\n2\n0\n4.5", "1\n2\n3\n4\nx" }) |input| {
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

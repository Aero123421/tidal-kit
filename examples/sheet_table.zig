//! Keep file order, displayed order and selection coordinates distinct.
//! The first *data* cell is A1 whether or not a header is present.
const std = @import("std");
const ui = @import("tidal");
pub const Order = @import("sheet_order.zig");
const Table = @This();
const Grid = ui.DataGrid;
const Text = []const u8;
const Delimited = ui.records.Delimited;
pub const max_bytes = 16 * 1024 * 1024;
pub const field_limit = 64 * 1024;

data: Delimited,
header: bool,
delimiter: u8,
order: Order,

pub fn init(a: std.mem.Allocator, bytes: Text, delimiter: u8, header: bool, sort: ?Grid.Sort) !Table {
    if (bytes.len > max_bytes) return error.InputTooLarge;
    var data = try Delimited.init(a, bytes, .{ .delimiter = delimiter, .max_field_bytes = field_limit });
    errdefer data.deinit();
    if (data.row_count == 0) return error.EmptyInput;
    if (sort) |s| if (s.column >= data.column_count) return error.UnknownColumn;
    return .{
        .data = data,
        .header = header,
        .delimiter = delimiter,
        .order = try Order.build(a, &data, header, sort, {}, never),
    };
}

pub fn deinit(self: *Table) void {
    self.order.deinit();
    self.data.deinit();
    self.* = undefined;
}

fn never(_: void) bool {
    return false;
}

pub fn value(self: *const Table, row: usize, column: usize, buf: *[field_limit]u8) ?Text {
    const field = self.data.cell(self.order.source(row), column) orelse return null;
    return field.value(buf) catch unreachable;
}

pub fn heading(self: *const Table, column: usize, buf: *[field_limit]u8) Text {
    if (self.header) {
        if (self.data.cell(0, column)) |f| {
            const name = f.value(buf) catch unreachable;
            if (name.len != 0) return name;
        }
    }
    return letters(column, buf[0..2]);
}

pub fn full(self: *const Table) Grid.Selection {
    return .{ .row_end = self.order.len(), .column_end = self.data.column_count };
}

/// Machine output only. Preserve quoting, field contents and cell order,
/// including CRLF inside quotes. Missing trailing cells become empty.
pub fn write(self: *const Table, range: Grid.Selection, writer: anytype) !void {
    for (range.row_start..range.row_end) |i| {
        const r = self.order.source(i);
        if (range.column_start == 0 and range.column_end == self.data.columns(r)) {
            try writer.writeAll(self.data.row(r).?);
        } else {
            for (range.column_start..range.column_end) |j| {
                if (j != range.column_start) try writer.writeByte(self.delimiter);
                if (self.data.cell(r, j)) |f| try writer.writeAll(f.raw());
            }
        }
        try writer.writeByte('\n');
    }
}

pub const Stats = struct {
    empty: usize = 0,
    missing: usize = 0,
    count: usize = 0,
    sum: f64 = 0,
    low: f64 = std.math.inf(f64),
    high: f64 = -std.math.inf(f64),
};

/// Bound work while extending a range. Never show a partial total.
pub fn stats(self: *const Table, range: Grid.Selection) ?Stats {
    const cells = (range.row_end - range.row_start) * (range.column_end - range.column_start);
    if (cells > 4096) return null;
    var result = Stats{};
    var correction: f64 = 0;
    var budget: usize = 128 * 1024;
    for (range.row_start..range.row_end) |i| {
        for (range.column_start..range.column_end) |j| {
            const field = self.data.cell(self.order.source(i), j) orelse {
                result.missing += 1;
                continue;
            };
            if (field.raw().len > budget) return null;
            budget -= field.raw().len;
            const raw = field.value(&.{}) catch continue;
            if (raw.len == 0) {
                result.empty += 1;
                continue;
            }
            const x = Order.number(raw) orelse continue;
            result.low = @min(result.low, x);
            result.high = @max(result.high, x);
            result.count += 1;
            const next = result.sum + x;
            correction += if (@abs(result.sum) >= @abs(x))
                (result.sum - next) + x
            else
                (x - next) + result.sum;
            result.sum = next;
        }
    }
    result.sum += correction;
    if (!std.math.isFinite(result.sum)) return null;
    return result;
}

pub fn letters(column: usize, buf: *[2]u8) Text {
    std.debug.assert(column < Grid.max_columns);
    buf[1] = 'A' + @as(u8, @intCast(column % 26));
    if (column < 26) return buf[1..];
    buf[0] = 'A' - 1 + @as(u8, @intCast(column / 26));
    return buf;
}

pub fn address(cell: Grid.Cell, buf: *[16]u8) Text {
    var tmp: [2]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s}{d}", .{ letters(cell.column, &tmp), cell.row + 1 }) catch unreachable;
}

pub const Area = struct {
    start: Grid.Cell,
    finish: Grid.Cell,

    pub fn apply(self: Area, grid: *Grid) !void {
        for ([_]Grid.Cell{ self.start, self.finish }) |c| {
            if (c.row >= grid.rows or c.column >= grid.columns) return error.RangeOutsideTable;
        }
        _ = grid.select(self.start, false);
        _ = grid.select(self.finish, true);
    }
};

pub fn parseColumn(s: Text) !usize {
    if (s.len == 0 or s.len > 2) return error.InvalidColumn;
    var col: usize = 0;
    for (s) |ch| {
        if (!std.ascii.isAlphabetic(ch)) return error.InvalidColumn;
        col = col * 26 + (std.ascii.toUpper(ch) - 'A' + 1);
    }
    if (col > Grid.max_columns) return error.InvalidColumn;
    return col - 1;
}

fn parseCell(s: Text) !Grid.Cell {
    var i: usize = 0;
    while (i < s.len and std.ascii.isAlphabetic(s[i])) i += 1;
    const col = try parseColumn(s[0..i]);
    var row: usize = 0;
    for (s[i..]) |c| {
        if (!std.ascii.isDigit(c)) return error.InvalidRow;
        row = row *| 10 +| (c - '0');
    }
    if (row == 0 or row > 1_000_000) return error.InvalidRow;
    return .{ .row = row - 1, .column = col };
}

pub fn parseArea(raw: Text) !Area {
    const s = std.mem.trim(u8, raw, " \t");
    var parts = std.mem.splitScalar(u8, s, ':');
    const start = try parseCell(parts.next().?);
    const finish = if (parts.next()) |end| try parseCell(end) else start;
    if (parts.next() != null) return error.InvalidRange;
    return .{ .start = start, .finish = finish };
}

const t = std.testing;

test "ranges use displayed rows and preserve source spellings" {
    const raw = "\xef\xbb\xbfid,name,note\r\n2,\"Ada, D.\",\"b\"\"b\"\r\n1,海,\"a\r\nc\"\r\n3\n";
    var table = try init(t.allocator, raw, ',', true, .{ .column = 0 });
    defer table.deinit();
    var g = try Grid.init(3, &.{ 2, 3, 4 }, 0);
    try (try parseArea("c3:B1")).apply(&g);
    var storage: [128]u8 = undefined;
    var out = std.io.fixedBufferStream(&storage);
    try table.write(g.selection(), out.writer());
    try t.expectEqualStrings("海,\"a\r\nc\"\n\"Ada, D.\",\"b\"\"b\"\n,\n", out.getWritten());
    const saved = g.selection();
    try t.expectError(error.RangeOutsideTable, (try parseArea("A2:D1")).apply(&g));
    try t.expectEqual(saved, g.selection());
    try t.expectEqual(3, table.stats(table.full()).?.count);
    try t.expectEqual(6, table.stats(table.full()).?.sum);
}

test "all column labels round trip and invalid input never wraps" {
    var buf: [16]u8 = undefined;
    for (0..Grid.max_columns) |col| {
        const cell = Grid.Cell{ .column = col, .row = 999_999 };
        try t.expectEqual(cell, (try parseArea(address(cell, &buf))).start);
    }
    try t.expectEqualStrings("IV1000000", buf[0..9]);
    for ([_]Text{ "", "A", ":A1", "A0", "a1:", "A1x", "100", "A1:B2:C3", "IW5", "A-3", "A9999999999999999999999" }) |s| {
        if (parseArea(s)) |_| return error.BadRangeAccepted else |_| {}
    }
}

test "statistics compensate cancellation and never display incomplete results" {
    var d = try init(t.allocator, "1e20,1,-1e20\nx,NaN,4", ',', false, null);
    defer d.deinit();
    try t.expectEqual(5, d.stats(d.full()).?.sum);
    var big = try init(t.allocator, "1e308,1e308", ',', false, null);
    defer big.deinit();
    try t.expect(big.stats(big.full()) == null);
    var many = try init(t.allocator, "1\n" ** 4097, ',', false, null);
    defer many.deinit();
    try t.expect(many.stats(many.full()) == null);
}

test {
    _ = Order;
}

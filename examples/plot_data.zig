//! Immutable numeric columns for plotting, with original records for export.
const std = @import("std");
const ui = @import("tidal");
const Data = @This();
const Text = []const u8;
const Table = ui.records.Delimited;
const Label = [128]u8;
const field_limit = 64 * 1024;
pub const max_bytes = 16 * 1024 * 1024;
pub const max_series = 4;

xs: []const f64,
ys: [max_series][]const f64 = @splat(&.{}),
count: usize,
names: [max_series + 1]Text = @splat(""),

table: Table,
header: bool,
values: []f64,
labels: []Label,

/// Keep bytes alive and unchanged until deinit. The widest record determines
/// the series count. Missing trailing samples and blank y cells are gaps.
pub fn init(a: std.mem.Allocator, bytes: Text, delimiter: u8, header: bool) !Data {
    if (bytes.len > max_bytes) return error.InputTooLarge;
    var table = try Table.init(a, bytes, .{
        .delimiter = delimiter,
        .max_rows = 1_000_000,
        .max_columns = max_series + 1,
        .max_field_bytes = field_limit,
    });
    errdefer table.deinit();
    if (table.row_count == 0) return error.EmptyInput;
    const start = @intFromBool(header);
    const n = table.row_count - start;
    if (n == 0) return error.NoDataRows;
    if (table.column_count < 2) return error.MissingSeries;

    // At most five columns of a million f64 values in one allocation.
    const values = try a.alloc(f64, n * table.column_count);
    errdefer a.free(values);
    const labels = try a.alloc(Label, table.column_count);
    errdefer a.free(labels);
    var data = Data{
        .table = table,
        .header = header,
        .values = values,
        .labels = labels,
        .xs = values[0..n],
        .count = table.column_count - 1,
    };
    var have_y = false;
    for (labels, 0..) |*label, col| {
        data.names[col] = heading(label, if (header) table.cell(0, col) else null, col);
        const column = values[n * col ..][0..n];
        if (col != 0) data.ys[col - 1] = column;
        const bad = if (col == 0) error.InvalidX else error.InvalidY;
        for (column, 0..) |*sample, i| {
            const field = table.cell(start + i, col);
            // Doubled quotes require scratch to decode and cannot be numeric.
            const raw = if (field) |f| f.value(&.{}) catch return bad else "";
            const text = std.mem.trim(u8, raw, " \t");
            if (col != 0 and text.len == 0) {
                sample.* = std.math.nan(f64);
                continue;
            }
            sample.* = decimal(text) orelse return bad;
            if (col == 0) {
                if (i > 0 and sample.* < column[i - 1]) return error.DecreasingX;
            } else have_y = true;
        }
    }
    if (!have_y) return error.NoValues;
    return data;
}

pub fn deinit(self: *Data) void {
    const a = self.table.allocator;
    a.free(self.labels);
    a.free(self.values);
    self.table.deinit();
    self.* = undefined;
}

fn decimal(text: Text) ?f64 {
    if (std.mem.indexOfNone(u8, text, "0123456789.eE+-") != null) return null;
    const value = std.fmt.parseFloat(f64, text) catch return null;
    if (!std.math.isFinite(value)) return null;
    // Don't silently replace a nonzero measurement with zero on underflow.
    if (value == 0) {
        const mantissa = text[0 .. std.mem.indexOfAny(u8, text, "eE") orelse text.len];
        if (std.mem.indexOfAny(u8, mantissa, "123456789") != null) return null;
    }
    return value;
}

// Copy whole display glyphs, including attached marks. Replace unsafe
// controls using the same policy as the cell renderer, even in plain text.
fn heading(dest: *Label, field: ?Table.Field, col: usize) Text {
    var scratch: [field_limit]u8 = undefined;
    const text = if (field) |f| f.value(&scratch) catch unreachable else "";
    var rest = std.mem.trim(u8, text, " \t\r\n");
    var used: usize = 0;
    var cells: usize = 0;
    while (ui.unicode.next(rest)) |g| {
        const glyph = if (g.cp == 0xfffd) "�" else rest[0..g.len];
        rest = rest[g.len..];
        // Keep room for one ellipsis until the last glyph fits.
        const reserve: usize = @intFromBool(rest.len != 0);
        if (cells + g.width + reserve > 32 or used + glyph.len + reserve * "…".len > dest.len) {
            @memcpy(dest[used..][0.."…".len], "…");
            return dest[0 .. used + "…".len];
        }
        @memcpy(dest[used..][0..glyph.len], glyph);
        used += glyph.len;
        cells += g.width;
    }
    if (used == 0) {
        dest[0] = "ABCDE"[col];
        return dest[0..1];
    }
    return dest[0..used];
}

/// Export [first, end) in data-row coordinates. Preserve the original header
/// and raw fields, including embedded line breaks. Omit any file BOM and
/// normalize record terminators to LF. Only write this to a data stream.
pub fn write(self: *const Data, first: usize, end: usize, writer: anytype) !void {
    if (first > end or end > self.xs.len) return error.InvalidRange;
    if (self.header) {
        try writer.writeAll(self.table.row(0).?);
        try writer.writeAll("\n");
    }
    const start = @intFromBool(self.header);
    for (first..end) |i| {
        try writer.writeAll(self.table.row(start + i).?);
        try writer.writeAll("\n");
    }
}

const t = std.testing;

test "ragged input, equal x and quoted decimals preserve the exact selected records" {
    const header = "\"時刻\",\"power\"\"A\",,temp,flags";
    const records = "\"-0\",\" +.50 \",,3\r\n0,\t,2E-1,\n1.\n2e1,,,,-4";
    var d = try init(t.allocator, "\xef\xbb\xbf" ++ header ++ "\r\n" ++ records, ',', true);
    defer d.deinit();
    try t.expectEqual(4, d.count);
    try t.expectEqualStrings("時刻", d.names[0]);
    try t.expectEqualStrings("power\"A", d.names[1]);
    try t.expectEqualStrings("C", d.names[2]);
    try t.expectEqualSlices(f64, &.{ 0, 0, 1, 20 }, d.xs);
    for (d.ys, 0..) |ys, col| {
        const row = [_]usize{ 0, 1, 0, 3 };
        const value = [_]f64{ 0.5, 0.2, 3, -4 };
        for (ys, 0..) |y, i| {
            if (i == row[col]) try t.expectEqual(value[col], y) else try t.expect(std.math.isNan(y));
        }
    }
    var out: [256]u8 = undefined;
    var s = std.io.fixedBufferStream(&out);
    try d.write(1, 3, s.writer());
    try t.expectEqualStrings(header ++ "\n0,\t,2E-1,\n1.\n", s.getWritten());
    s.reset();
    try d.write(4, 4, s.writer());
    try t.expectEqualStrings(header ++ "\n", s.getWritten());
    s.reset();
    try t.expectError(error.InvalidRange, d.write(2, 1, s.writer()));
    try t.expectError(error.InvalidRange, d.write(0, std.math.maxInt(usize), s.writer()));
    try t.expectEqual(0, s.pos);
    var short = std.io.fixedBufferStream(out[0..5]);
    try t.expectError(error.NoSpaceLeft, d.write(0, 2, short.writer()));
}

test "headerless TSV includes its first and last row, including finite extremes" {
    const row = "-1.7976931348623157e308\t5e-324\t";
    var d = try init(t.allocator, row ++ "\r\n+1.7976931348623157e308\t0e-999", '\t', false);
    defer d.deinit();
    try t.expectEqual(2, d.count);
    try t.expectEqualStrings("A", d.names[0]);
    try t.expectEqualStrings("B", d.names[1]);
    try t.expectEqualStrings("C", d.names[2]);
    try t.expectEqualStrings("", d.names[3]);
    try t.expectEqualSlices(f64, &.{ -std.math.floatMax(f64), std.math.floatMax(f64) }, d.xs);
    try t.expectEqualSlices(f64, &.{ std.math.floatTrueMin(f64), 0 }, d.ys[0]);
    try t.expect(std.math.isNan(d.ys[1][0]) and std.math.isNan(d.ys[1][1]));
    try t.expectEqual(0, d.ys[2].len);
    var out: [128]u8 = undefined;
    var s = std.io.fixedBufferStream(&out);
    try d.write(0, d.xs.len, s.writer());
    try t.expectEqualStrings(row ++ "\n+1.7976931348623157e308\t0e-999\n", s.getWritten());
}

test "display names replace controls and truncate only between glyphs, separate from raw export" {
    const header = "\"X\r\n\x1b\u{202e}Y\"," ++ "波" ** 18 ++ "," ++ "a" ** 30 ++ "e\u{301}xy," ++ "👨‍👩‍👧‍👦" ** 12;
    var d = try init(t.allocator, header ++ "\r\n0,1,2,3,4", ',', true);
    defer d.deinit();
    try t.expectEqualStrings("X����Y", d.names[0]);
    try t.expectEqualStrings("波" ** 15 ++ "…", d.names[1]);
    try t.expectEqualStrings("a" ** 30 ++ "e\u{301}…", d.names[2]);
    try t.expectEqualStrings("👨‍👩‍👧‍👦" ** 5 ++ "…", d.names[3]);
    try t.expectEqualStrings("E", d.names[4]);
    var out: [512]u8 = undefined;
    var s = std.io.fixedBufferStream(&out);
    try d.write(0, 1, s.writer());
    try t.expectEqualStrings(header ++ "\n0,1,2,3,4\n", s.getWritten());
}

test "reject invalid structure, missing x, decreasing x and all gaps" {
    try t.expectError(error.EmptyInput, init(t.allocator, "", ',', false));
    try t.expectError(error.NoDataRows, init(t.allocator, "x,y\n", ',', true));
    try t.expectError(error.MissingSeries, init(t.allocator, "1\n2", ',', false));
    try t.expectError(error.TooManyColumns, init(t.allocator, "1,2,3,4,5,", ',', false));
    try t.expectError(error.NoValues, init(t.allocator, "x,y\n1, \t\n2\n3,\"\"", ',', true));
    try t.expectError(error.DecreasingX, init(t.allocator, "1,2\n-1", ',', false));
    try t.expectError(error.InvalidX, init(t.allocator, " \t,1", ',', false));
    try t.expectError(error.InvalidX, init(t.allocator, "1,2\n\n3,4", ',', false));
    try t.expectError(error.InvalidUtf8, init(t.allocator, "x,\xff\n1,2", ',', true));
    try t.expectError(error.UnterminatedQuote, init(t.allocator, "1,\"2", ',', false));
    try t.expectError(error.InvalidDelimiter, init(t.allocator, "1;2", ';', false));
    try t.expectError(error.FieldTooLong, init(t.allocator, "1," ++ "0" ** (field_limit + 1), ',', false));
    for ([_]Text{ "NaN", "-inf", "1e309", "1e-999", "-1e-999", "1_2", "0x1p2", "1 2", "+", ".", "2e", "1%", "\"1\n\"", "\"1\"\"2\"" }) |bad| {
        var buf: [32]u8 = undefined;
        try t.expectError(error.InvalidX, init(t.allocator, try std.fmt.bufPrint(&buf, "{s},2", .{bad}), ',', false));
        try t.expectError(error.InvalidY, init(t.allocator, try std.fmt.bufPrint(&buf, "1,2,{s}", .{bad}), ',', false));
    }
}

test "byte and row limits precede allocating columns" {
    const raw = try t.allocator.alloc(u8, max_bytes + 1);
    defer t.allocator.free(raw);
    try t.expectError(error.InputTooLarge, init(t.allocator, raw, ',', false));
    const rows = raw[0..1_000_001];
    @memset(rows, '\n');
    try t.expectError(error.TooManyRows, init(t.allocator, rows, ',', true));
}

test "every allocation failure unwinds" {
    try t.checkAllAllocationFailures(t.allocator, struct {
        fn run(a: std.mem.Allocator) !void {
            var d = try init(a, "x,\"a\"\"b\"\n1,0", ',', true);
            defer d.deinit();
            try t.expectEqualStrings("a\"b", d.names[1]);
        }
    }.run, .{});
}

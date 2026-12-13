//! Immutable UTF-8 CSV and TSV index. Rows and cells are zero-based.
//! LF and CRLF end records outside quotes. A final terminator adds no row.
//! Text may contain control characters. Render it through a safe text API.
const std = @import("std");
const Delimited = @This();
const Text = []const u8;

allocator: std.mem.Allocator,
bytes: Text,
// First cell index per row, followed by the byte offset of every actual cell.
offsets: []const u32,
row_count: usize,
/// Width of the widest row, including trailing empty fields.
column_count: usize,

pub const Options = struct {
    delimiter: u8 = ',',
    max_rows: usize = 1_000_000,
    max_columns: usize = 256,
    max_cells: usize = 8_000_000,
    /// Decoded UTF-8 bytes. A scratch buffer of this size always suffices.
    max_field_bytes: usize = 64 * 1024,
    /// Reject rows whose widths differ from the first row, or keep them as-is.
    ragged: enum { allow, reject } = .allow,
};

pub const Field = struct {
    spelling: Text,

    /// Exact field bytes, including any surrounding and doubled quotes.
    pub fn raw(self: Field) Text {
        return self.spelling;
    }

    /// Borrow the input unless doubled quotes need decoding. In that case
    /// borrow scratch, which must be disjoint from the original input.
    pub fn value(self: Field, scratch: []u8) error{InsufficientStorage}!Text {
        const s = self.spelling;
        if (s.len == 0 or s[0] != '"') return s;
        const body = s[1 .. s.len - 1];
        const pairs = std.mem.count(u8, body, "\"\"");
        if (pairs == 0) return body;
        const len = body.len - pairs;
        if (len > scratch.len) return error.InsufficientStorage;
        _ = std.mem.replace(u8, body, "\"\"", "\"", scratch);
        return scratch[0..len];
    }
};

/// Keep bytes alive and unchanged until deinit. Skip one leading UTF-8 BOM.
/// Empty input has zero rows. Each blank line has one empty cell.
/// Validate before allocating exactly four bytes per row and per cell.
pub fn init(allocator: std.mem.Allocator, bytes: Text, options: Options) !Delimited {
    if (options.delimiter != ',' and options.delimiter != '\t') return error.InvalidDelimiter;
    if (bytes.len > std.math.maxInt(u32)) return error.InputTooLarge;
    if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
    const data = if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) bytes[3..] else bytes;
    const size = try scan(data, options, null);
    const max_offsets = std.math.maxInt(usize) / @sizeOf(u32);
    if (size.rows > max_offsets or size.cells > max_offsets - size.rows) return error.InputTooLarge;
    const offsets = try allocator.alloc(u32, size.rows + size.cells);
    errdefer allocator.free(offsets);
    _ = try scan(data, options, .{ .rows = offsets[0..size.rows], .cells = offsets[size.rows..] });
    return .{
        .allocator = allocator,
        .bytes = data,
        .offsets = offsets,
        .row_count = size.rows,
        .column_count = size.width,
    };
}

pub fn deinit(self: *Delimited) void {
    self.allocator.free(self.offsets);
    self.* = undefined;
}

fn first(self: *const Delimited, r: usize) usize {
    return if (r == self.row_count) self.offsets.len - self.row_count else self.offsets[r];
}

/// Number of actual cells in a record, or zero for an absent row.
pub fn columns(self: *const Delimited, r: usize) usize {
    return if (r < self.row_count) self.first(r + 1) - self.first(r) else 0;
}

fn end(self: *const Delimited, next: usize) usize {
    const starts = self.offsets[self.row_count..];
    var pos = if (next == starts.len) self.bytes.len else starts[next];
    if (self.bytes[pos - 1] == '\n') {
        pos -= 1;
        if (pos != 0 and self.bytes[pos - 1] == '\r') pos -= 1;
    }
    return pos;
}

/// Exact record without leading file BOM or terminating LF/CRLF. Length
/// counts original bytes, including delimiters, quotes and inner newlines.
pub fn row(self: *const Delimited, r: usize) ?Text {
    if (r >= self.row_count) return null;
    const start = self.offsets[self.row_count + self.first(r)];
    return self.bytes[start..self.end(self.first(r + 1))];
}

/// Missing cells return null. A present empty cell has a zero-length value.
pub fn cell(self: *const Delimited, r: usize, c: usize) ?Field {
    if (c >= self.columns(r)) return null;
    const i = self.first(r) + c;
    const starts = self.offsets[self.row_count..];
    const stop = if (i + 1 == self.first(r + 1)) self.end(i + 1) else starts[i + 1] - 1;
    return .{ .spelling = self.bytes[starts[i]..stop] };
}

const Shape = struct { rows: usize = 0, cells: usize = 0, width: usize = 0 };
const Index = struct { rows: []u32, cells: []u32 };

fn scan(data: Text, opt: Options, out: ?Index) !Shape {
    var size = Shape{};
    var pos: usize = 0;
    while (pos < data.len) {
        if (size.rows == opt.max_rows) return error.TooManyRows;
        const base = size.cells;
        if (out) |index| index.rows[size.rows] = @intCast(base);
        while (true) {
            if (size.cells - base == opt.max_columns) return error.TooManyColumns;
            if (size.cells == opt.max_cells) return error.TooManyCells;
            if (size.cells == std.math.maxInt(u32)) return error.InputTooLarge;
            if (out) |index| index.cells[size.cells] = @intCast(pos);
            size.cells += 1;
            pos = try fieldEnd(data, pos, opt);
            if (pos == data.len) break;
            const sep = data[pos];
            pos += 1;
            if (sep == opt.delimiter) continue;
            if (sep == '\r') {
                if (pos == data.len or data[pos] != '\n') return error.InvalidLineEnding;
                pos += 1;
            }
            break;
        }
        const width = size.cells - base;
        if (opt.ragged == .reject and size.rows != 0 and width != size.width) return error.RaggedRow;
        size.width = @max(size.width, width);
        size.rows += 1;
    }
    return size;
}

fn fieldEnd(data: Text, start: usize, opt: Options) !usize {
    var pos = start;
    const quoted = pos < data.len and data[pos] == '"';
    if (quoted) pos += 1;
    var len: usize = 0;
    while (pos < data.len) : (pos += 1) {
        const b = data[pos];
        if (b == '"') {
            if (!quoted) return error.UnexpectedQuote;
            pos += 1;
            if (pos == data.len or data[pos] == opt.delimiter or data[pos] == '\r' or data[pos] == '\n') return pos;
            if (data[pos] != '"') return error.TrailingDataAfterQuote;
        } else if (!quoted and (b == opt.delimiter or b == '\r' or b == '\n')) return pos;
        if (len == opt.max_field_bytes) return error.FieldTooLong;
        len += 1;
    }
    if (quoted) return error.UnterminatedQuote;
    return pos;
}

const t = std.testing;

test "raw rows and cells preserve original bytes and distinguish absent from empty" {
    for ([_]Text{ "", "\xef\xbb\xbf" }) |empty| {
        var d = try init(t.allocator, empty, .{});
        defer d.deinit();
        try t.expect(d.row_count == 0 and d.column_count == 0);
        try t.expect(d.row(0) == null and d.cell(0, 0) == null);
    }
    const record = " \""; // A quote after leading space is not an opening quote.
    try t.expectError(error.UnexpectedQuote, init(t.allocator, record, .{}));
    const first_row = "\"a,\r\nb\",\"x\"\"y\",";
    var d = try init(t.allocator, "\xef\xbb\xbf" ++ first_row ++ "\r\n\n東京,", .{});
    defer d.deinit();
    try t.expect(d.row_count == 3 and d.column_count == 3);
    try t.expectEqualStrings(first_row, d.row(0).?);
    try t.expectEqualStrings("", d.row(1).?);
    try t.expectEqualStrings("東京,", d.row(2).?);
    const a = d.cell(0, 0).?;
    try t.expectEqualStrings("\"a,\r\nb\"", a.raw());
    const borrowed = try a.value(&.{});
    try t.expectEqualStrings("a,\r\nb", borrowed);
    try t.expect(borrowed.ptr == a.raw().ptr + 1);
    const b = d.cell(0, 1).?;
    var buf: [3]u8 = undefined;
    try t.expectError(error.InsufficientStorage, b.value(buf[0..2]));
    try t.expectEqualStrings("x\"y", try b.value(&buf));
    try t.expectEqualStrings("\"x\"\"y\"", b.raw());
    try t.expectEqualStrings("", d.cell(0, 2).?.raw());
    try t.expectEqualStrings("", d.cell(1, 0).?.raw());
    try t.expectEqualStrings("", d.cell(2, 1).?.raw());
    try t.expect(d.cell(1, 1) == null and d.cell(2, 2) == null);
    const huge = std.math.maxInt(usize);
    try t.expect(d.row(huge) == null and d.columns(huge) == 0 and d.cell(huge, huge) == null);
}

test "strict delimiters, quotes, UTF-8 and independent limits" {
    const a = t.allocator;
    try t.expectError(error.InvalidDelimiter, init(a, "a", .{ .delimiter = '"' }));
    try t.expectError(error.InvalidUtf8, init(a, "\"\xc0\x80\"", .{}));
    try t.expectError(error.UnexpectedQuote, init(a, "a\"b", .{}));
    try t.expectError(error.UnterminatedQuote, init(a, "\"a\n\"\"", .{}));
    try t.expectError(error.TrailingDataAfterQuote, init(a, "\"a\" ,b", .{}));
    try t.expectError(error.InvalidLineEnding, init(a, "a\rb", .{}));
    try t.expectError(error.InvalidLineEnding, init(a, "\"a\"\r", .{}));
    try t.expectError(error.RaggedRow, init(a, "a\nb,c", .{ .ragged = .reject }));
    try t.expectError(error.TooManyRows, init(a, "a\n\n", .{ .max_rows = 1 }));
    try t.expectError(error.TooManyColumns, init(a, "a,", .{ .max_columns = 1 }));
    try t.expectError(error.TooManyCells, init(a, ",\na,", .{ .max_cells = 3 }));
    try t.expectError(error.FieldTooLong, init(a, "山", .{ .max_field_bytes = 2 }));
    try t.expectError(error.FieldTooLong, init(a, "\"\"\"\"", .{ .max_field_bytes = 0 }));
    var exact = try init(a, "\"\"\"\",\n", .{ .max_rows = 1, .max_columns = 2, .max_cells = 2, .max_field_bytes = 1 });
    defer exact.deinit();
    try t.expectEqual(1, exact.row_count);
    try t.expectEqual(2, exact.columns(0));
}

test "random ragged CSV and TSV round-trip independently encoded records" {
    const values = [_]Text{ "", "hello", "🦀", "a,b", "a\tb", "a\"b", "\"\"", "\r", "\n", "\r\n", " 海 " };
    var rng = std.Random.DefaultPrng.init(782);
    const random = rng.random();
    for (",\t") |sep| {
        var data: [64 * 1024]u8 = undefined;
        var stream = std.io.fixedBufferStream(&data);
        const w = stream.writer();
        var expected: [256][10]Text = undefined;
        var widths: [expected.len]usize = undefined;
        var records: [expected.len]Text = undefined;
        for (&expected, &widths, &records) |*cells, *width, *record| {
            width.* = random.intRangeAtMost(usize, 1, cells.len);
            const start = stream.pos;
            for (cells[0..width.*], 0..) |*v, i| {
                if (i != 0) try w.writeByte(sep);
                v.* = values[random.uintLessThan(usize, values.len)];
                if (random.boolean() or std.mem.indexOfAny(u8, v.*, &.{ sep, '"', '\n', '\r' }) != null) {
                    try w.writeByte('"');
                    for (v.*) |b| {
                        if (b == '"') try w.writeByte('"');
                        try w.writeByte(b);
                    }
                    try w.writeByte('"');
                } else try w.writeAll(v.*);
            }
            record.* = data[start..stream.pos];
            try w.writeAll(if (random.boolean()) "\n" else "\r\n");
        }
        var d = try init(t.allocator, stream.getWritten(), .{ .delimiter = sep });
        defer d.deinit();
        try t.expectEqual(expected.len, d.row_count);
        try t.expectEqual(std.mem.max(usize, &widths), d.column_count);
        var scratch: [16]u8 = undefined;
        for (&expected, widths, records, 0..) |*cells, width, record, r| {
            try t.expectEqualStrings(record, d.row(r).?);
            try t.expectEqual(width, d.columns(r));
            for (cells[0..width], 0..) |v, c| try t.expectEqualStrings(v, try d.cell(r, c).?.value(&scratch));
        }
    }
}

test "index allocation failure releases all storage" {
    const Trial = struct {
        fn run(a: std.mem.Allocator) !void {
            var d = try init(a, "a,b\r\nc,\"d\"\"e\"", .{});
            defer d.deinit();
        }
    };
    try t.checkAllAllocationFailures(t.allocator, Trial.run, .{});
}

test "100k rows use one word per row and per present field with direct last-cell access" {
    const line = "abc,山,3\n";
    const n = 100_000;
    const data = try t.allocator.alloc(u8, n * line.len);
    defer t.allocator.free(data);
    for (0..n) |i| @memcpy(data[i * line.len ..][0..line.len], line);
    var d = try init(t.allocator, data, .{});
    defer d.deinit();
    try t.expectEqual(n, d.row_count);
    try t.expectEqual(n * 4, d.offsets.len);
    for (0..1000) |i| try t.expectEqualStrings("山", d.cell(n - i - 1, 1).?.raw());
}

//! Sparse checkpoints for a borrowed, immutable byte slice. LF and CRLF
//! end a line. A bare CR is data, as are NUL and invalid UTF-8. A final
//! separator never starts an extra empty line. No decoding or sanitization.
const std = @import("std");
const builtin = @import("builtin");
const LineIndex = @This();
const stride = 64;

allocator: std.mem.Allocator,
bytes: []const u8,
/// Byte offset of line 64, 128, ... Line zero always starts at byte zero.
starts: []usize,
/// Number of lines. An empty input has no lines.
len: usize,

/// Keep bytes alive and unchanged until deinit. Count first for an exact
/// allocation without a growing offset table or scratch buffer.
pub fn init(allocator: std.mem.Allocator, bytes: []const u8) !LineIndex {
    var len: usize = 0;
    for (bytes) |b| len += @intFromBool(b == '\n');
    if (bytes.len != 0 and bytes[bytes.len - 1] != '\n') len += 1;
    const starts = try allocator.alloc(usize, (len -| 1) / stride);
    var pos: usize = 0;
    for (starts) |*start| {
        pos = advance(bytes, pos, stride);
        start.* = pos;
    }
    return .{ .allocator = allocator, .bytes = bytes, .starts = starts, .len = len };
}

pub fn deinit(self: *LineIndex) void {
    self.allocator.free(self.starts);
    self.* = undefined;
}

fn nextLf(bytes: []const u8) ?usize {
    if (bytes.len != 0 and bytes[0] == '\n') return 0;
    // x86 can turn the equality mask directly into a bit scan. Only
    // load whole vectors within the slice, even for unaligned line starts.
    const n = @min(32, std.simd.suggestVectorLength(u8) orelse 0);
    if (comptime n > 0 and builtin.cpu.arch.isX86() and builtin.zig_backend == .stage2_llvm) {
        const lf: @Vector(n, u8) = @splat('\n');
        var i: usize = 0;
        while (bytes.len - i >= n) : (i += n) {
            const block: @Vector(n, u8) = bytes[i..][0..n].*;
            const matches: std.meta.Int(.unsigned, n) = @bitCast(block == lf);
            if (matches != 0) return i + @ctz(matches);
        }
        return std.mem.indexOfScalarPos(u8, bytes, i, '\n');
    }
    return std.mem.indexOfScalar(u8, bytes, '\n');
}

fn advance(bytes: []const u8, from: usize, rows: usize) usize {
    var pos = from;
    for (0..rows) |_| pos += (nextLf(bytes[pos..]) orelse unreachable) + 1;
    return pos;
}

/// Zero-based byte offset of a line, or null for an invalid line number.
/// Search at most 63 preceding line endings from the nearest checkpoint.
pub fn offset(self: *const LineIndex, index: usize) ?usize {
    if (index >= self.len) return null;
    const block = index / stride;
    const start = if (block == 0) 0 else self.starts[block - 1];
    return advance(self.bytes, start, index % stride);
}

fn content(bytes: []const u8) []const u8 {
    if (bytes[bytes.len - 1] != '\n') return bytes;
    const lf = bytes.len - 1;
    const cr = lf != 0 and bytes[lf - 1] == '\r';
    return bytes[0 .. lf - @intFromBool(cr)];
}

/// Borrow a line without its separator. A real blank line has length zero.
pub fn line(self: *const LineIndex, index: usize) ?[]const u8 {
    const start = self.offset(index) orelse return null;
    // Avoid rescanning a large final line or a one-line document on redraw.
    const end = if (index + 1 == self.len)
        self.bytes.len
    else if ((index + 1) % stride == 0)
        self.starts[index / stride]
    else
        advance(self.bytes, start, 1);
    return content(self.bytes[start..end]);
}

/// Scan sequentially from a zero-based line. Starting beyond the last
/// line yields an empty iterator. No more checkpoint lookups are needed.
pub fn iterator(self: *const LineIndex, from: usize) Iterator {
    return .{ .rest = self.bytes[self.offset(from) orelse self.bytes.len ..] };
}

pub const Iterator = struct {
    rest: []const u8,

    pub fn next(self: *Iterator) ?[]const u8 {
        const bytes = self.rest;
        if (bytes.len == 0) return null;
        const end = if (nextLf(bytes)) |lf| lf + 1 else bytes.len;
        self.rest = bytes[end..];
        return content(bytes[0..end]);
    }
};

const t = std.testing;

fn checkLines(allocator: std.mem.Allocator, source: []const u8, expected: []const []const u8) !void {
    var index = try init(allocator, source);
    defer index.deinit();
    try t.expectEqual(expected.len, index.len);
    var it = index.iterator(0);
    for (expected, 0..) |text, row| {
        const value = index.line(row).?;
        try t.expectEqualStrings(text, value);
        try t.expectEqualStrings(text, it.next().?);
        try t.expect(value.ptr == source.ptr + index.offset(row).?);
    }
    try t.expect(it.next() == null and it.next() == null);
    for ([_]usize{ expected.len, std.math.maxInt(usize) }) |bad| {
        try t.expect(index.offset(bad) == null and index.line(bad) == null);
        var empty = index.iterator(bad);
        try t.expect(empty.next() == null);
    }
}

test "line index distinguishes blank, unterminated, CRLF and binary rows" {
    try checkLines(t.allocator, "", &.{});
    try checkLines(t.allocator, "\n", &.{""});
    try checkLines(t.allocator, "\r\n\n", &.{ "", "" });
    try checkLines(t.allocator, "\x00\xff\r\nA\rB\n\r\r\nZ\r", &.{ "\x00\xff", "A\rB", "\r", "Z\r" });
}

test "line index checkpoints and sequential scans agree at boundaries" {
    var bytes: [2048]u8 = undefined;
    var pos: [258]usize = undefined;
    var stream = std.io.fixedBufferStream(&bytes);
    const out = stream.writer();
    for (&pos, 0..) |*start, i| {
        start.* = stream.pos;
        if (i % 5 != 0) try out.print("{d}", .{i});
        if (i % 3 == 0) try out.writeByte('\r');
        try out.writeByte('\n');
    }
    for ([_]usize{ 63, 64, 65, 127, 128, 129, 255, 256, 257 }) |n| {
        var index = try init(t.allocator, bytes[0..pos[n]]);
        defer index.deinit();
        try t.expectEqual(n, index.len);
        try t.expectEqual((n - 1) / stride, index.starts.len);
        for (pos[0..n], 0..) |start, row| {
            try t.expectEqual(start, index.offset(row).?);
            var it = index.iterator(row);
            const expected = std.mem.trimRight(u8, bytes[start..pos[row + 1]], "\r\n");
            try t.expectEqualStrings(expected, it.next().?);
            try t.expectEqualStrings(expected, index.line(row).?);
            if (row + 1 < n) try t.expectEqualStrings(index.line(row + 1).?, it.next().?);
        }
    }
}

test "line index handles long rows, dense empty lines and allocation failure" {
    const src = "\n" ** 4096 ++ "x" ** 65536 ++ "\r\nend";
    var too_small = std.heap.FixedBufferAllocator.init(&.{});
    try t.expectError(error.OutOfMemory, init(too_small.allocator(), src));
    try checkLines(too_small.allocator(), "one", &.{"one"});
    var index = try init(t.allocator, src);
    defer index.deinit();
    try t.expectEqual(4098, index.len);
    try t.expectEqualStrings("", index.line(4095).?);
    try t.expectEqual(65536, index.line(4096).?.len);
    try t.expectEqualStrings("end", index.line(4097).?);
}

test "newline scan matches scalar search on unaligned tails and arbitrary bytes" {
    var random = std.Random.DefaultPrng.init(0x11ae);
    const rng = random.random();
    var buf: [513]u8 = undefined;
    for (0..500) |_| {
        rng.bytes(&buf);
        const from = rng.uintLessThan(usize, 32);
        const slice = buf[from .. rng.uintAtMost(usize, buf.len - from) + from];
        var expected: ?usize = null;
        for (slice, 0..) |b, i| {
            if (b == '\n') {
                expected = i;
                break;
            }
        }
        try t.expectEqual(expected, nextLf(slice));
    }
}

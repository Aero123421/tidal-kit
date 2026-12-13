//! Incremental framing for UTF-8 text. No allocations or borrowed output.
const std = @import("std");

/// Feed chunks to next() until it returns null. At EOF call finish() once.
/// LF ends a line, as does CRLF even if split across chunks. Empty lines
/// are meaningful. Bare CR is data. Invalid UTF-8 consumes one byte per
/// U+FFFD. The byte cap applies to the encoded output, at scalar boundaries.
pub fn Lines(comptime max_bytes: usize) type {
    if (max_bytes == 0) @compileError("Lines needs a positive byte cap");
    return struct {
        const Self = @This();
        // Look ahead far enough to distinguish a split scalar at the cap
        // from a malformed sequence, and to strip CR in an exact fit.
        raw: [max_bytes + 3]u8 = undefined,
        used: usize = 0,

        pub const Line = struct {
            pub const Decoder = Self;
            bytes: [max_bytes]u8 = undefined,
            len: usize = 0,
            truncated: bool = false,
            repaired: bool = false,

            /// Borrowed until this particular Line is moved or overwritten.
            /// May contain control characters. Render with Canvas.text().
            pub fn text(self: *const Line) []const u8 {
                return self.bytes[0..self.len];
            }
        };

        /// Advances chunk past the next delimiter or consumes the entire
        /// chunk. The caller may recycle its buffer once this returns null.
        pub fn next(self: *Self, chunk: *[]const u8) ?Line {
            const end = std.mem.indexOfScalar(u8, chunk.*, '\n');
            const n = end orelse chunk.len;
            const keep = @min(n, self.raw.len - self.used);
            @memcpy(self.raw[self.used..][0..keep], chunk.*[0..keep]);
            self.used += keep;
            chunk.* = chunk.*[n..];
            if (end == null) return null;
            chunk.* = chunk.*[1..];
            if (self.used > 0 and self.raw[self.used - 1] == '\r') self.used -= 1;
            return self.emit();
        }

        /// Returns a final unterminated line, if any, and resets the decoder.
        pub fn finish(self: *Self) ?Line {
            return if (self.used > 0) self.emit() else null;
        }

        fn emit(self: *Self) Line {
            var line = Line{};
            var rest: []const u8 = self.raw[0..self.used];
            self.used = 0;
            if (rest.len <= max_bytes and std.unicode.utf8ValidateSlice(rest)) {
                @memcpy(line.bytes[0..rest.len], rest);
                line.len = rest.len;
                return line;
            }
            while (rest.len > 0) {
                const n = std.unicode.utf8ByteSequenceLength(rest[0]) catch 0;
                const valid = n > 0 and n <= rest.len and std.unicode.utf8ValidateSlice(rest[0..n]);
                const scalar = if (valid) rest[0..n] else "�";
                if (scalar.len > max_bytes - line.len) {
                    line.truncated = true;
                    break;
                }
                @memcpy(line.bytes[line.len..][0..scalar.len], scalar);
                line.len += scalar.len;
                if (!valid) line.repaired = true;
                rest = rest[if (valid) n else 1..];
            }
            return line;
        }
    };
}

test "all two-chunk splits preserve CRLF, blank lines, Unicode and final fragment" {
    const t = std.testing;
    const input = "\r\n海🌊\r\n\na\xFFx\n\xf0\x9f\nlast\r";
    const expected = [_][]const u8{ "", "海🌊", "", "a�x", "��", "last\r" };
    for (0..input.len + 1) |split| {
        var lines = Lines(7){};
        var i: usize = 0;
        for ([_][]const u8{ input[0..split], input[split..] }) |part| {
            var chunk = part;
            while (lines.next(&chunk)) |line| {
                try t.expectEqualStrings(expected[i], line.text());
                try t.expect(!line.truncated);
                try t.expectEqual(i == 3 or i == 4, line.repaired);
                i += 1;
            }
            try t.expectEqual(0, chunk.len);
        }
        try t.expectEqual(expected.len - 1, i);
        const last = lines.finish().?;
        try t.expectEqualStrings(expected[i], last.text());
        try t.expect(lines.finish() == null);
    }
}

test "long lines keep a valid prefix, consume to LF, then resynchronize" {
    const t = std.testing;
    var lines = Lines(4){};
    for (0..1024) |_| {
        var part: []const u8 = "a🌊" ** 128;
        try t.expect(lines.next(&part) == null);
    }
    var chunk: []const u8 = "\n🌊\r\n\xFF\xFF\n";
    const first = lines.next(&chunk).?;
    try t.expect(first.truncated and !first.repaired);
    try t.expectEqualStrings("a", first.text());
    const second = lines.next(&chunk).?;
    try t.expect(!second.truncated);
    try t.expectEqualStrings("🌊", second.text());
    const third = lines.next(&chunk).?;
    try t.expect(third.truncated and third.repaired);
    try t.expectEqualStrings("�", third.text());
    try t.expect(lines.finish() == null);
}

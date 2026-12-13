//! Bounded candidate lists for pipeline pickers. Borrow input bytes and keep
//! separate, single-line display labels indexed in the original order.
const std = @import("std");
const unicode = @import("unicode.zig");
const Query = @import("casefold.zig").LineQuery;
const Text = []const u8;
pub const Delimited = @import("delimited.zig");

test {
    _ = Delimited;
}

pub const max_bytes = 256 * 1024;
pub const max_records = 4096;
pub const max_length = 4096;

pub const Format = enum {
    /// Nonempty UTF-8 lines, LF or CRLF. Reject C0, DEL and C1.
    lines,
    /// Nonempty NUL-separated byte strings, including non-UTF-8 filenames.
    nul,
};

/// A pipeline result writer. Open before requesting input, write only after
/// closing the UI. Lines are checked UTF-8 labels. NUL records are raw bytes
/// and require a pipe or file. The caller retains the file and must flush.
pub const Output = struct {
    format: Format,
    buffer: std.io.BufferedWriter(4096, std.fs.File.Writer),
    console: bool,

    pub fn init(file: std.fs.File, format: Format) !Output {
        const tty = file.isTty();
        if (format == .nul and (tty or file.isCygwinPty())) return error.RawTerminalOutput;
        return .{
            .format = format,
            .buffer = std.io.bufferedWriter(file.writer()),
            .console = @import("builtin").os.tag == .windows and tty,
        };
    }

    pub fn write(self: *Output, record: Text) !void {
        if (record.len == 0) return error.EmptyRecord;
        switch (self.format) {
            .lines => {
                try validateLine(record);
                if (self.console) {
                    const file = self.buffer.unbuffered_writer.context;
                    try @import("terminal.zig").writeUtf8(file, record);
                    return file.writeAll("\r\n");
                }
            },
            .nul => if (std.mem.indexOfScalar(u8, record, 0) != null) return error.EmbeddedNul,
        }
        try self.buffer.writer().writeAll(record);
        try self.buffer.writer().writeByte(if (self.format == .nul) 0 else '\n');
    }

    pub fn flush(self: *Output) !void {
        try self.buffer.flush();
    }
};

test "pipeline results validate an entire record before writing its first byte" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile("result", .{ .read = true });
    defer file.close();
    var lines = try Output.init(file, .lines);
    try t.expectError(error.EmptyRecord, lines.write(""));
    try t.expectError(error.InvalidUtf8, lines.write("broken\xff"));
    try t.expectError(error.ControlCharacterInLabel, lines.write("first\nsecond"));
    try t.expectError(error.ControlCharacterInLabel, lines.write("a" ** 4800 ++ "\x1b"));
    try lines.write("試験");
    try lines.flush();
    var raw = try Output.init(file, .nul);
    try t.expectError(error.EmbeddedNul, raw.write("one\x00two"));
    try raw.write("name\n\xff");
    try raw.flush();
    try file.seekTo(0);
    var buf: [128]u8 = undefined;
    try t.expectEqualStrings("試験\nname\n\xff\x00", buf[0..try file.readAll(&buf)]);
}

pub const List = struct {
    /// Original bytes without record separators. Never send these to a terminal.
    values: []const Text,
    /// UTF-8 display strings for Picker.initLinePrompt.
    labels: []const Text,
    storage: []u8,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *List) void {
        self.allocator.free(self.storage);
        self.allocator.free(self.labels);
        self.allocator.free(self.values);
        self.* = undefined;
    }

    /// Return indices in input order using the picker's Unicode simple folding.
    /// Provide one slot per record. An empty query matches every label.
    pub fn matching(self: List, text: Text, indices: []usize) ![]const usize {
        if (indices.len < self.labels.len) return error.InsufficientStorage;
        if (text.len > max_length) return error.QueryTooLong;
        try validateLine(text);
        const query = Query.init(text);
        var count: usize = 0;
        for (self.labels, 0..) |label, i| {
            if (query.indexOf(label) == null) continue;
            indices[count] = i;
            count += 1;
        }
        return indices[0..count];
    }
};

/// Keep data immutable until List.deinit. An optional final delimiter does
/// not add an empty record. Validate the whole list before returning it.
pub fn parse(allocator: std.mem.Allocator, data: Text, format: Format) !List {
    if (data.len == 0 or data.len > max_bytes) return error.InvalidInputSize;
    const delimiter: u8 = if (format == .nul) 0 else '\n';
    const count = std.mem.count(u8, data, &.{delimiter}) + @as(usize, @intFromBool(data[data.len - 1] != delimiter));
    if (count > max_records) return error.TooManyLabels;

    const values = try allocator.alloc(Text, count);
    errdefer allocator.free(values);
    const labels = try allocator.alloc(Text, count);
    errdefer allocator.free(labels);
    // Worst case: every byte becomes a four-character hex escape.
    const storage = try allocator.alloc(u8, if (format == .nul) data.len * 4 else 0);
    errdefer allocator.free(storage);
    var out = std.io.fixedBufferStream(storage);
    var records = std.mem.splitScalar(u8, data, delimiter);
    for (values, labels) |*value, *label| {
        var raw = records.next().?;
        if (format == .lines and records.peek() != null and std.mem.endsWith(u8, raw, "\r")) raw = raw[0 .. raw.len - 1];
        if (raw.len == 0 or raw.len > max_length) return error.InvalidLabelLength;
        value.* = raw;
        if (format == .lines) {
            try validateLine(raw);
            label.* = raw;
        } else {
            const start = out.pos;
            try writeLabel(out.writer(), raw);
            label.* = storage[start..out.pos];
        }
    }
    return .{ .values = values, .labels = labels, .storage = storage, .allocator = allocator };
}

fn validateLine(text: Text) !void {
    var it = (try std.unicode.Utf8View.init(text)).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 32 or (cp >= 127 and cp <= 159)) return error.ControlCharacterInLabel;
    }
}

/// Write a safe UTF-8 label for arbitrary bytes. Backslashes always double,
/// so literal escape-looking filenames remain distinct. Hex escapes describe
/// individual bytes, including every byte of a disallowed Unicode scalar.
pub fn writeLabel(writer: anytype, raw: Text) !void {
    var start: usize = 0;
    var i: usize = 0;
    while (i < raw.len) {
        const b = raw[i];
        const n = std.unicode.utf8ByteSequenceLength(b) catch 0;
        if (b != '\\' and n != 0 and n <= raw.len - i) {
            const cp = std.unicode.utf8Decode(raw[i..][0..n]) catch 0;
            const edge_space = b == ' ' and (i == 0 or i == raw.len - 1);
            if (!edge_space and unicode.scalar(cp) == cp) {
                i += n;
                continue;
            }
        }
        try writer.writeAll(raw[start..i]);
        switch (b) {
            '\n' => try writer.writeAll("\\n"),
            '\t' => try writer.writeAll("\\t"),
            '\r' => try writer.writeAll("\\r"),
            '\\' => try writer.writeAll("\\\\"),
            else => {
                const hex = "0123456789abcdef";
                try writer.writeAll(&.{ '\\', 'x', hex[b >> 4], hex[b & 15] });
            },
        }
        i += 1;
        start = i;
    }
    try writer.writeAll(raw[start..]);
}

const t = std.testing;

test "line labels keep spaces, duplicates and original indices" {
    var list = try parse(t.allocator, " 東京 \r\nCAFÉ\ncafé\nCAFÉ", .lines);
    defer list.deinit();
    try t.expectEqualStrings(" 東京 ", list.labels[0]);
    var indices: [4]usize = undefined;
    try t.expectEqualSlices(usize, &.{ 1, 2, 3 }, try list.matching("fé", &indices));
    try t.expectEqualSlices(usize, &.{ 0, 1, 2, 3 }, try list.matching("", &indices));
    try t.expectError(error.InsufficientStorage, list.matching("a", indices[0..3]));
    try t.expectError(error.QueryTooLong, list.matching("x" ** (max_length + 1), &indices));
}

test "filename labels cannot confuse literal escapes with original bytes" {
    const name = " 海\n\t\r\x1b\xff\xc2\x9b\u{202e} ";
    var list = try parse(t.allocator, name ++ "\x00\\n\x00\n\x00\\xff\x00\xff\x00", .nul);
    defer list.deinit();
    try t.expectEqualStrings(name, list.values[0]);
    try t.expectEqualStrings("\\x20海\\n\\t\\r\\x1b\\xff\\xc2\\x9b\\xe2\\x80\\xae\\x20", list.labels[0]);
    try t.expectEqualStrings("\\\\n", list.labels[1]);
    try t.expectEqualStrings("\\n", list.labels[2]);
    try t.expectEqualStrings("\\\\xff", list.labels[3]);
    try t.expectEqualStrings("\\xff", list.labels[4]);
    var longest = try parse(t.allocator, "\xff" ** max_length, .nul);
    defer longest.deinit();
    try t.expectEqual(4 * max_length, longest.labels[0].len);
}

test "malformed lines or empty records fail without leaking earlier labels" {
    try t.expectError(error.InvalidInputSize, parse(t.allocator, "", .nul));
    try t.expectError(error.InvalidLabelLength, parse(t.allocator, "a\x00\x00", .nul));
    try t.expectError(error.InvalidLabelLength, parse(t.allocator, "valid\n\r\n", .lines));
    try t.expectError(error.InvalidUtf8, parse(t.allocator, "ok\n\xff", .lines));
    try t.expectError(error.ControlCharacterInLabel, parse(t.allocator, "ok\nlast\r", .lines));
    try t.expectError(error.TooManyLabels, parse(t.allocator, "a\x00" ** (max_records + 1), .nul));
}

test "allocation failures release partially constructed lists" {
    const trial = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var list = try parse(allocator, "one\x00two\xff", .nul);
            defer list.deinit();
            try t.expectEqualStrings("two\\xff", list.labels[1]);
        }
    };
    try t.checkAllAllocationFailures(t.allocator, trial.run, .{});
}

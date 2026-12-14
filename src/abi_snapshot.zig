//! A bounded UTF-8 SVG for foreign callers. The streaming Zig API in
//! snapshot.zig has no file size limit and shares this exact encoder.
const std = @import("std");
const Grid = @import("core.zig").Grid;
const snapshot = @import("snapshot.zig");

const limit = 64 * 1024 * 1024;

// Keep both passes in one encoder, without a second full-size allocation.
// Every write accepts the entire chunk, so formatting never needs to retry.
const Writer = struct {
    len: *usize,
    dest: ?[]u8 = null,

    pub const Error = error{SnapshotTooLarge};

    pub noinline fn writeAll(self: Writer, chunk: []const u8) Error!void {
        const start = self.len.*;
        if (chunk.len > limit - start) return error.SnapshotTooLarge;
        if (self.dest) |buf| @memcpy(buf[start..][0..chunk.len], chunk);
        self.len.* += chunk.len;
    }

    pub fn writeByte(self: Writer, byte: u8) Error!void {
        try self.writeAll(&.{byte});
    }

    pub fn writeBytesNTimes(self: Writer, bytes: []const u8, n: usize) Error!void {
        for (0..n) |_| try self.writeAll(bytes);
    }

    pub fn print(self: Writer, comptime format: []const u8, args: anytype) Error!void {
        try std.fmt.format(self, format, args);
    }
};

/// Count first so that short buffers and oversized exports stay untouched.
pub fn svg(grid: *const Grid, options: snapshot.SvgOptions, dest: ?[]u8) Writer.Error!u32 {
    var size: usize = 0;
    try snapshot.writeSvgWithOptions(grid, Writer{ .len = &size }, options);
    if (dest) |buf| {
        if (buf.len >= size) {
            var written: usize = 0;
            const writer = Writer{ .len = &written, .dest = buf[0..size] };
            snapshot.writeSvgWithOptions(grid, writer, options) catch unreachable;
            std.debug.assert(written == size);
        }
    }
    return @intCast(size);
}

test "SVG count stops at the limit before allocating a host string" {
    var len: usize = limit - 1;
    const count = Writer{ .len = &len };
    try count.writeAll("a");
    try std.testing.expectError(error.SnapshotTooLarge, count.writeAll("b"));
    try std.testing.expectEqual(limit, len);
}

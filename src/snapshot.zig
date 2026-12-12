//! Non-consuming plain UTF-8 snapshots of the cell grid. No terminal IO,
//! colors or image overlays. Preserve spaces, separate rows with LF.
const std = @import("std");
const core = @import("core.zig");
const unicode = @import("unicode.zig");

fn scalar(writer: anytype, cp: u21) !void {
    var bytes: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &bytes) catch unreachable;
    try writer.writeAll(bytes[0..n]);
}

/// Wide cells have one glyph followed by a reserved continuation cell.
pub fn write(grid: *const core.Grid, writer: anytype) !void {
    for (0..grid.h) |y| {
        if (y != 0) try writer.writeByte('\n');
        for (grid.cells[y * grid.w ..][0..grid.w]) |cell| {
            if (cell.cp == 0) continue;
            try scalar(writer, unicode.scalar(cell.cp));
            for ([_]u21{ cell.tail.a, cell.tail.b, cell.tail.c }) |token| {
                if (token == 0) break;
                for (unicode.unpack(token)) |cp| {
                    if (cp != 0) try scalar(writer, cp);
                }
            }
        }
    }
}

/// Exact destination length for write(). Neither operation consumes a diff.
pub fn length(grid: *const core.Grid) usize {
    var count = std.io.countingWriter(std.io.null_writer);
    write(grid, count.writer()) catch unreachable;
    return @intCast(count.bytes_written);
}

test "snapshot preserves blank cells, Japanese and emoji without committing a frame" {
    var grid = try core.Grid.init(std.testing.allocator, 6, 2);
    defer grid.deinit();
    grid.canvas().clear(.{});
    _ = grid.canvas().text(1, 0, "海e\u{301}", .{});
    _ = grid.canvas().text(0, 1, "👩‍💻!", .{});
    const expected = " 海e\u{301}  \n👩‍💻!   ";
    try std.testing.expectEqual(expected.len, length(&grid));
    var dest: [expected.len]u8 = undefined;
    var out = std.io.fixedBufferStream(&dest);
    try write(&grid, out.writer());
    try std.testing.expectEqualStrings(expected, &dest);
    try std.testing.expect(grid.rows.lo < grid.rows.hi);
}

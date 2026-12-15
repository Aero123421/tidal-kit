//! Non-consuming plain UTF-8 snapshots of the cell grid. No terminal IO,
//! colors or image overlays. Preserve spaces, separate rows with LF.
const std = @import("std");
const core = @import("core.zig");
const unicode = @import("unicode.zig");

/// Write the current grid as a static, standalone SVG at 10 × 20 pixels
/// per cell. Only the text layer is included. Fonts are supplied by the viewer.
pub const writeSvg = @import("snapshot_svg.zig").write;

/// As writeSvg with a renderer mode. Indexed uses the standard xterm
/// palette. Monochrome assumes white on black before reverse and dim.
pub const writeSvgMode = @import("snapshot_svg.zig").writeMode;

pub const SvgOptions = @import("snapshot_svg.zig").Options;
/// As writeSvgMode, optionally drawing Braille dots as vector circles.
pub const writeSvgWithOptions = @import("snapshot_svg.zig").writeWithOptions;

test {
    _ = @import("snapshot_svg.zig");
}

/// Parse an explicit COLS ROWS pair for starter previews. Keep this CLI
/// budget separate from the larger grids supported by the renderer.
pub fn parseSize(cols: []const u8, rows: ?[]const u8) ?@import("terminal.zig").Size {
    const height = rows orelse return null;
    for ([_][]const u8{ cols, height }) |arg| {
        for (arg) |ch| if (!std.ascii.isDigit(ch)) return null;
    }
    const w = std.fmt.parseUnsigned(usize, cols, 10) catch return null;
    const h = std.fmt.parseUnsigned(usize, height, 10) catch return null;
    if (w == 0 or w > 256 or h == 0 or h > 128) return null;
    return .{ .w = w, .h = h };
}

test "starter snapshot dimensions require a complete decimal pair" {
    const t = std.testing;
    try t.expectEqual(@as(usize, 1), parseSize("1", "1").?.w);
    try t.expectEqual(@as(usize, 128), parseSize("256", "128").?.h);
    try t.expect(parseSize("80", null) == null);
    for ([_][]const u8{ "", "+1", "-1", "0", "1_0", " 1", "257", "1" ** 50 }) |bad|
        try t.expect(parseSize(bad, "1") == null and parseSize("1", bad) == null);
    try t.expect(parseSize("1", "129") == null);
}

const max_cell_bytes = unicode.max_glyph_bytes;

/// Encode one lead cell, including its stored combining marks and emoji.
/// The second column of a wide glyph has no text of its own.
pub fn cellText(cell: core.Cell, buffer: *[max_cell_bytes]u8) []const u8 {
    return buffer[0..encode(&.{cell}, buffer)];
}

inline fn scalar(dest: ?[]u8, cp: u21) usize {
    if (dest) |bytes| return std.unicode.utf8Encode(cp, bytes) catch unreachable;
    return std.unicode.utf8CodepointSequenceLength(cp) catch unreachable;
}

// Specialize the same traversal for exact sizing (null) and UTF-8 output.
inline fn encode(cells: []const core.Cell, dest: ?[]u8) usize {
    var n: usize = 0;
    for (cells) |*cell| {
        const cp = cell.cp;
        if (cp == 0) continue; // Reserved column after a wide glyph.
        if (cp >= 0x20 and cp < 0x7f) {
            if (dest) |bytes| bytes[n] = @intCast(cp);
            n += 1;
        } else {
            n += scalar(if (dest) |bytes| bytes[n..] else null, @call(.always_inline, unicode.scalar, .{cp}));
        }
        if (cell.tail.a == 0) continue;
        for ([_]u21{ cell.tail.a, cell.tail.b, cell.tail.c }) |token| {
            if (token == 0) break;
            for (unicode.expand(token)) |extra| {
                if (extra != 0) n += scalar(if (dest) |bytes| bytes[n..] else null, extra);
            }
        }
    }
    return n;
}

/// Stream bounded chunks instead of calling the writer per scalar.
pub fn write(grid: *const core.Grid, writer: anytype) !void {
    return writeRows(grid, writer, false);
}

/// Plain CLI output. Retain leading indentation, empty rows and combining
/// marks on spaces. Trim only unadorned trailing ASCII spaces. End every row.
pub fn writeLines(grid: *const core.Grid, writer: anytype) !void {
    return writeRows(grid, writer, true);
}

fn writeRows(grid: *const core.Grid, writer: anytype, comptime lines: bool) !void {
    const chunk = 64;
    var buffer: [chunk * max_cell_bytes]u8 = undefined;
    for (0..grid.h) |y| {
        if (!lines and y != 0) try writer.writeAll("\n");
        var row = grid.cells[y * grid.w ..][0..grid.w];
        if (lines) while (row.len > 0) {
            const cell = row[row.len - 1];
            if (cell.cp != ' ' or cell.tail.a != 0) break;
            row = row[0 .. row.len - 1];
        };
        while (row.len > 0) {
            const count = @min(chunk, row.len);
            const n = encode(row[0..count], &buffer);
            try writer.writeAll(buffer[0..n]);
            row = row[count..];
        }
        if (lines) try writer.writeAll("\n");
    }
}

/// Stream one unstyled record, replacing controls as in Canvas.text.
/// No line terminator is added. The input need not fit on a single grid row.
pub fn writeRecord(value: []const u8, writer: anytype) !void {
    var buffer: [4096]u8 = undefined;
    var n: usize = 0;
    var rest = value;
    while (unicode.next(rest)) |g| {
        if (n + max_cell_bytes > buffer.len) {
            try writer.writeAll(buffer[0..n]);
            n = 0;
        }
        n += scalar(buffer[n..], g.cp);
        for (g.extra) |token| {
            if (token == 0) break;
            for (unicode.expand(token)) |extra| {
                if (extra != 0) n += scalar(buffer[n..], extra);
            }
        }
        rest = rest[g.len..];
    }
    if (n != 0) try writer.writeAll(buffer[0..n]);
}

/// Exact destination length for write(). Neither operation consumes a diff.
pub fn length(grid: *const core.Grid) usize {
    return encode(grid.cells, null) + (grid.h -| 1);
}

/// Return the required length, leaving a short destination untouched.
/// A worst-case buffer allows a single pass, even after the grid changes.
pub fn copy(grid: *const core.Grid, dest: []u8) usize {
    if (dest.len < grid.cells.len * max_cell_bytes + (grid.h -| 1)) {
        const required = length(grid);
        if (required > dest.len) return required;
    }
    var n: usize = 0;
    for (0..grid.h) |y| {
        if (y != 0) {
            dest[n] = '\n';
            n += 1;
        }
        n += encode(grid.cells[y * grid.w ..][0..grid.w], dest[n..]);
    }
    return n;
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

test "snapshot stream and exact or oversized copies agree across chunk and glyph boundaries" {
    var grid = try core.Grid.init(std.testing.allocator, 65, 2);
    defer grid.deinit();
    _ = grid.canvas().text(63, 0, "👨‍👩‍👧‍👦", .{});
    _ = grid.canvas().text(0, 1, "e\u{301}🇯🇵🧑🏾‍🤝‍🧑🏻", .{});
    grid.cells[grid.w + 5].cp = 0x1b; // Direct grid edits still require sanitizing.
    const expected = " " ** 63 ++ "👨‍👩‍👧‍👦\ne\u{301}🇯🇵🧑🏾‍🤝‍🧑🏻�" ++ " " ** 59;
    try std.testing.expectEqual(expected.len, length(&grid));

    var large = [_]u8{0xee} ** (65 * 2 * max_cell_bytes + 1);
    for (0..expected.len) |cap| {
        try std.testing.expectEqual(expected.len, copy(&grid, large[0..cap]));
    }
    try std.testing.expect(std.mem.allEqual(u8, &large, 0xee));
    try std.testing.expectEqual(expected.len, copy(&grid, &large));
    try std.testing.expectEqualStrings(expected, large[0..expected.len]);
    try std.testing.expect(std.mem.allEqual(u8, large[expected.len..], 0xee));

    var exact: [expected.len]u8 = undefined;
    try std.testing.expectEqual(expected.len, copy(&grid, &exact));
    try std.testing.expectEqualStrings(expected, &exact);
    var stream = std.io.fixedBufferStream(&exact);
    try write(&grid, stream.writer());
    try std.testing.expectEqualStrings(expected, stream.getWritten());
    try std.testing.expectError(error.NoSpaceLeft, write(&grid, stream.writer()));
}

test "long emoji survive every span split and use an exact snapshot destination" {
    const richtext = @import("richtext.zig");
    const s = "👩🏻‍❤️‍💋‍👨🏾";
    var grid = try core.Grid.init(std.testing.allocator, 2, 1);
    defer grid.deinit();
    const c = grid.canvas();
    for (0..s.len + 1) |split| {
        c.clear(.{});
        try std.testing.expectEqual(2, richtext.spans(c, &.{
            .{ .text = s[0..split], .style = .{ .fg = 0x123456 } },
            .{ .text = s[split..], .style = .{ .fg = 0x654321 } },
        }));
        try std.testing.expectEqual(@as(u32, if (split == 0) 0x654321 else 0x123456), c.get(0, 0).style.fg);
        try std.testing.expectEqual(s.len, length(&grid));
        var buf = [_]u8{0xee} ** s.len;
        try std.testing.expectEqual(s.len, copy(&grid, buf[0 .. s.len - 1]));
        try std.testing.expect(std.mem.allEqual(u8, &buf, 0xee));
        try std.testing.expectEqual(s.len, copy(&grid, &buf));
        try std.testing.expectEqualStrings(s, &buf);
    }
}

test "hand-edited cells with triple or invalid tokens remain bounded and inert" {
    var grid = try core.Grid.init(std.testing.allocator, 65, 1);
    defer grid.deinit();
    const token = unicode.next("👩🏻‍❤️‍💋‍👨🏾").?.extra[2];
    for (grid.cells) |*cell| {
        cell.* = .{ .cp = '👩', .tail = .{ .a = token, .b = token, .c = token } };
    }
    grid.cells[64] = .{ .cp = 0x1b, .tail = .{ .a = 0x1fffff, .b = 0x9b, .c = 0xd800 } };
    var buf: [65 * max_cell_bytes]u8 = undefined;
    var out = std.io.fixedBufferStream(&buf);
    try write(&grid, out.writer());
    try std.testing.expectEqualStrings(("👩" ++ "\u{200d}👨🏾" ** 3) ** 64 ++ "����", out.getWritten());
}

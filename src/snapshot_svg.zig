//! Static, allocation-free SVG snapshots of a terminal Grid. Text uses
//! local fonts. Panel borders, meters and pixel art use exact cell geometry.
const std = @import("std");
const core = @import("core.zig");
const unicode = @import("unicode.zig");
const renderer = @import("renderer.zig");
const Mode = renderer.Mode;

const cw = 10;
const ch = 20;

fn project(rgb: core.Color, mode: Mode, mono: core.Color) core.Color {
    return switch (mode) {
        .rgb => rgb & 0xffffff,
        .indexed => renderer.indexedColor(rgb).color,
        .mono => mono,
    };
}

fn background(s: core.Style, mode: Mode) core.Color {
    return if (s.attrs.reverse) project(s.fg, mode, 0xffffff) else project(s.bg, mode, 0);
}

fn foreground(s: core.Style, mode: Mode) core.Color {
    const fg = if (s.attrs.reverse) project(s.bg, mode, 0) else project(s.fg, mode, 0xffffff);
    return if (s.attrs.dim) core.mix(fg, background(s, mode), 0.5) else fg;
}

fn scalar(writer: anytype, cp: u21) !void {
    switch (cp) {
        '&' => try writer.writeAll("&amp;"),
        '<' => try writer.writeAll("&lt;"),
        '>' => try writer.writeAll("&gt;"),
        else => {
            var buf: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(cp, &buf) catch unreachable;
            try writer.writeAll(buf[0..len]);
        },
    }
}

const Kind = enum { text, wide, border, meter, braille };

fn kind(c: core.Cell, vector_dots: bool) Kind {
    if (c.tail.wide) return .wide;
    if (c.tail.a != 0) return .text;
    return switch (c.cp) {
        '─', '│', '╭', '╮', '╰', '╯' => .border,
        '▁'...'▏' => .meter,
        0x2800...0x28ff => if (vector_dots) .braille else .text,
        else => .text,
    };
}

// Coalesce horizontal lines and solid blocks, including long progress bars.
fn shapes(writer: anytype, cells: []const core.Cell, border: bool, bold: bool) !void {
    if (border) {
        try writer.print("<path fill=\"none\" stroke=\"currentColor\" stroke-width=\"{s}\" d=\"", .{if (bold) "2" else "1.5"});
    } else try writer.writeAll("<path d=\"");
    var i: usize = 0;
    while (i < cells.len) {
        const cp = cells[i].cp;
        const x = i * cw;
        i += 1;
        if (cp == '─' or cp == '█') {
            while (i < cells.len and cells[i].cp == cp) i += 1;
        }
        switch (cp) {
            '─' => try writer.print("M{d} 10H{d}", .{ x, i * cw }),
            '│' => try writer.print("M{d} 0V20", .{x + 5}),
            '╭' => try writer.print("M{d} 20v-5q0-5 5-5", .{x + 5}),
            '╮' => try writer.print("M{d} 10q5 0 5 5v5", .{x}),
            '╰' => try writer.print("M{d} 0v5q0 5 5 5", .{x + 5}),
            '╯' => try writer.print("M{d} 10q5 0 5-5V0", .{x}),
            '█' => try writer.print("M{d} 20V0H{d}V20Z", .{ x, i * cw }),
            '▁'...'▇' => try writer.print("M{d} 20V{d}h10V20Z", .{ x, (('█' - cp) * ch + 4) / 8 }),
            '▉'...'▏' => try writer.print("M{d} 20V0h{d}V20Z", .{ x, ((0x2590 - cp) * cw + 4) / 8 }),
            else => unreachable,
        }
    }
    try writer.writeAll("\"/>");
}

// Unicode numbers the top three dots in each column first, then the
// bottom pair. Each dot is centered in its own 5 × 5 subcell.
fn dots(writer: anytype, cells: []const core.Cell) !void {
    for (cells, 0..) |cell, col| {
        const mask: u8 = @truncate(cell.cp);
        for ([_]u3{ 0, 3, 1, 4, 2, 5, 6, 7 }, 0..) |bit, i| {
            if (mask & (@as(u8, 1) << bit) == 0) continue;
            try writer.print("<circle cx=\"{d}.5\" cy=\"{d}.5\" r=\"1.8\"/>", .{ col * cw + (i % 2) * 5 + 2, (i / 2) * 5 + 2 });
        }
    }
}

fn run(writer: anytype, cells: []const core.Cell, x: usize, y: usize, k: Kind, mode: Mode) !void {
    const s = cells[0].style;
    const a = s.attrs;
    const color = foreground(s, mode);
    const width = cells.len * cw;
    // A nested viewport clips font overhang without IDs or a defs table.
    try writer.print("<svg x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"20\" overflow=\"hidden\" color=\"#{x:0>6}\" fill=\"currentColor\">", .{ x * cw, y * ch, width, color });
    switch (k) {
        .border, .meter => try shapes(writer, cells, k == .border, a.bold),
        .braille => try dots(writer, cells),
        .text, .wide => {
            try writer.print("<text y=\"15\" textLength=\"{d}\" lengthAdjust=\"spacingAndGlyphs\"", .{width});
            if (a.bold) try writer.writeAll(" font-weight=\"bold\"");
            if (a.italic) try writer.writeAll(" font-style=\"italic\"");
            try writer.writeByte('>');
            for (cells) |c| {
                if (c.cp == 0) continue;
                try scalar(writer, @call(.always_inline, unicode.scalar, .{c.cp}));
                for ([_]u21{ c.tail.a, c.tail.b, c.tail.c }) |token| {
                    if (token == 0) break;
                    for (unicode.expand(token)) |extra| {
                        if (extra != 0) try scalar(writer, extra);
                    }
                }
            }
            try writer.writeAll("</text>");
        },
    }
    if (a.underline) try writer.print("<path d=\"M0 17h{d}v1H0Z\"/>", .{width});
    if (a.strike) try writer.print("<path d=\"M0 10h{d}v1H0Z\"/>", .{width});
    try writer.writeAll("</svg>\n");
}

fn blank(c: core.Cell) bool {
    return c.cp == ' ' and c.tail.a == 0 and !c.style.attrs.underline and !c.style.attrs.strike;
}

// Bit order matches image.zig: top left, top right, bottom left, bottom right.
fn quadrants(c: core.Cell) u4 {
    if (c.tail.wide or c.tail.a != 0) return 0;
    return switch (c.cp) {
        '▀' => 3,
        '▄' => 12,
        '▌' => 5,
        '▐' => 10,
        '█' => 15,
        '▖'...'▟' => ([_]u4{ 4, 8, 1, 13, 9, 7, 11, 2, 6, 14 })[c.cp - '▖'],
        else => 0,
    };
}

// Keep the existing compact meter paths for rows of ordinary sparklines.
fn hasPixels(row: []const core.Cell) bool {
    for (row) |c| switch (c.cp) {
        '▀', '▐', '▖'...'▟' => if (quadrants(c) != 0) return true,
        else => {},
    };
    return false;
}

// Draw in the root coordinate system. Adjacent nested viewports can leave
// hairline gaps when the browser scales the image to a fractional size.
fn pixels(writer: anytype, row: []const core.Cell, y: usize, mode: Mode) !void {
    var x: usize = 0;
    while (x < row.len) {
        const cell = row[x];
        const mask = quadrants(cell);
        const start = x;
        x += 1;
        if (mask == 0) continue;
        const color = foreground(cell.style, mode);
        if (color == background(cell.style, mode)) continue;
        const attrs = cell.style.attrs;
        // A solid upper scanline often spans many different lower colors.
        while (x < row.len and quadrants(row[x]) == mask and foreground(row[x].style, mode) == color and
            row[x].style.attrs.underline == attrs.underline and row[x].style.attrs.strike == attrs.strike) x += 1;
        try writer.print("<path fill=\"#{x:0>6}\" d=\"", .{color});
        const left = start * cw;
        const right = x * cw;
        for ([_]u4{ mask & 3, mask >> 2 }, 0..) |bits, half| {
            const top = y * ch + half * (ch / 2);
            switch (bits) {
                0 => {},
                1, 2 => {
                    const offset: usize = if (bits == 1) 0 else cw / 2;
                    for (start..x) |col| try writer.print("M{d} {d}h5v10h-5Z", .{ col * cw + offset, top });
                },
                3 => try writer.print("M{d} {d}H{d}v10H{0d}Z", .{ left, top, right }),
                else => unreachable,
            }
        }
        if (attrs.underline) try writer.print("M{d} {d}H{d}v1H{0d}Z", .{ left, y * ch + 17, right });
        if (attrs.strike) try writer.print("M{d} {d}H{d}v1H{0d}Z", .{ left, y * ch + 10, right });
        try writer.writeAll("\"/>\n");
    }
}

/// Write a self-contained SVG at 10 × 20 pixels per column and row.
/// Does not consume dirty spans. Use a buffered writer for file output.
pub fn write(grid: *const core.Grid, writer: anytype) !void {
    try writeMode(grid, writer, .rgb);
}

/// Use the renderer's xterm palette in indexed mode. Monochrome assumes
/// white on black. Reverse and dim apply after resolving the colors.
pub fn writeMode(grid: *const core.Grid, writer: anytype, mode: Mode) !void {
    try writeWithOptions(grid, writer, .{ .mode = mode });
}

pub const Options = struct {
    mode: Mode = .rgb,
    /// Draw standalone Braille glyphs as a 2 × 4 matrix of circles
    /// independent of viewer fonts. Combining sequences stay text.
    vector_dots: bool = false,
};

pub fn writeWithOptions(grid: *const core.Grid, writer: anytype, options: Options) !void {
    const mode = options.mode;
    try writer.print("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d}\" height=\"{d}\" viewBox=\"0 0 {0d} {1d}\" font-family=\"DejaVu Sans Mono, Noto Sans Mono CJK JP, ui-monospace, monospace\" font-size=\"16.6\" xml:space=\"preserve\" white-space=\"pre\">\n", .{ grid.w * cw, grid.h * ch });
    const base = background(grid.cells[0].style, mode);
    try writer.print("<rect width=\"100%\" height=\"100%\" fill=\"#{x:0>6}\"/>\n", .{base});
    for (0..grid.h) |y| {
        const row = grid.cells[y * grid.w ..][0..grid.w];
        const art = hasPixels(row);
        if (art) try writer.writeAll("<g shape-rendering=\"crispEdges\">\n");
        var x: usize = 0;
        while (x < row.len) {
            const start = x;
            const bg = background(row[x].style, mode);
            while (x < row.len and background(row[x].style, mode) == bg) x += 1;
            if (bg != base) try writer.print("<rect x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"20\" fill=\"#{x:0>6}\"/>\n", .{ start * cw, y * ch, (x - start) * cw, bg });
        }
        if (art) {
            try pixels(writer, row, y, mode);
            try writer.writeAll("</g>\n");
        }
        x = 0;
        while (x < row.len) {
            const start = x;
            const cell = row[x];
            x += 1;
            if (cell.cp == 0 or blank(cell) or (art and quadrants(cell) != 0)) continue;
            const k = kind(cell, options.vector_dots);
            // Isolate wide clusters so fallback fonts cannot shift adjacent text.
            if (k == .wide) {
                if (x < row.len and row[x].cp == 0) x += 1;
            } else {
                while (x < row.len and row[x].cp != 0 and cell.style.eql(row[x].style) and kind(row[x], options.vector_dots) == k) : (x += 1) {
                    if (art and quadrants(row[x]) != 0) break;
                    // Some HTML and SVG renderers collapse spaces. Give
                    // indented code and distant labels independent origins.
                    if (blank(row[x]) and x + 1 < row.len and blank(row[x + 1])) break;
                }
            }
            var end = x;
            while (blank(row[end - 1])) end -= 1;
            try run(writer, row[start..end], start, y, k, mode);
        }
    }
    try writer.writeAll("</svg>\n");
}

test "SVG preserves columns, escaped text, combining marks and packed wide glyphs" {
    var grid = try core.Grid.init(std.testing.allocator, 12, 1);
    defer grid.deinit();
    _ = grid.canvas().text(1, 0, "<&> e\u{301}海👩‍💻!", .{});
    grid.cells[11].cp = 0xd800;
    grid.cells[11].tail.a = '<';
    var buf: [4096]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try write(&grid, stream.writer());
    const svg = stream.getWritten();
    for ([_][]const u8{
        "viewBox=\"0 0 120 20\"",
        ">&lt;&amp;&gt; e\u{301}</text>",
        "x=\"60\" y=\"0\" width=\"20\"",
        ">海</text>",
        ">👩‍💻</text>",
        "x=\"100\" y=\"0\" width=\"20\"",
        ">!�&lt;</text>",
    }) |part| try std.testing.expect(std.mem.indexOf(u8, svg, part) != null);
    try std.testing.expectEqual(@as(usize, 1), grid.rows.hi);
    var small = std.io.fixedBufferStream(buf[0 .. svg.len - 1]);
    try std.testing.expectError(error.NoSpaceLeft, write(&grid, small.writer()));
}

test "SVG applies reverse before dim, and decorates spaces across clipped runs" {
    var grid = try core.Grid.init(std.testing.allocator, 8, 2);
    defer grid.deinit();
    const c = grid.canvas();
    _ = c.view(.{ .x = 1, .y = 1, .w = 3, .h = 1 }).text(0, 0, " X Y", .{
        .fg = 0xaa0000ff,
        .bg = 0xff0000,
        .attrs = .{ .reverse = true, .dim = true, .bold = true, .italic = true, .underline = true, .strike = true },
    });
    grid.markClean();
    var buf: [2048]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try write(&grid, stream.writer());
    const svg = stream.getWritten();
    for ([_][]const u8{
        "<rect x=\"10\" y=\"20\" width=\"30\" height=\"20\" fill=\"#0000ff\"",
        "color=\"#800080\"",
        "font-weight=\"bold\" font-style=\"italic\"> X </text>",
        "M0 17h30v1H0Z",
        "M0 10h30v1H0Z",
    }) |part| try std.testing.expect(std.mem.indexOf(u8, svg, part) != null);
    try std.testing.expectEqual(@as(usize, 0), grid.rows.hi);
}

test "SVG coalesces panel edges and draws meters on cell boundaries" {
    var grid = try core.Grid.init(std.testing.allocator, 84, 20);
    defer grid.deinit();
    _ = grid.canvas().text(0, 0, "╭──╮", .{});
    _ = grid.canvas().text(0, 1, "██▌▁▄", .{});
    var buf: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try write(&grid, stream.writer());
    const svg = stream.getWritten();
    try std.testing.expect(std.mem.indexOf(u8, svg, "M10 10H30") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "M0 20V0H20V20ZM20 20V0h5V20ZM30 20V18h10V20ZM40 20V10h10V20Z") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "<text") == null);
}

test "SVG keeps a long emoji inside a single wide text run" {
    var grid = try core.Grid.init(std.testing.allocator, 3, 1);
    defer grid.deinit();
    const s = "👩🏻‍❤️‍💋‍👨🏾";
    try std.testing.expectEqual(3, grid.canvas().text(0, 0, s ++ "!", .{}));
    var buf: [2048]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try write(&grid, stream.writer());
    try std.testing.expect(std.mem.indexOf(u8, stream.getWritten(), "textLength=\"20\" lengthAdjust=\"spacingAndGlyphs\">" ++ s ++ "</text>") != null);
    try std.testing.expect(std.mem.indexOf(u8, stream.getWritten(), "x=\"20\" y=\"0\" width=\"10\"") != null);
}

test "SVG gives labels after a gap independent positions in inline HTML" {
    var grid = try core.Grid.init(std.testing.allocator, 32, 1);
    defer grid.deinit();
    _ = grid.canvas().text(0, 0, "Items   4    Sort by name", .{});
    var bytes = std.ArrayList(u8).init(std.testing.allocator);
    defer bytes.deinit();
    try write(&grid, bytes.writer());
    for ([_][]const u8{
        "white-space=\"pre\"",
        ">Items</text>",
        "x=\"80\" y=\"0\" width=\"10\"",
        "x=\"130\" y=\"0\" width=\"120\"",
        ">Sort by name</text>",
    }) |part| try std.testing.expect(std.mem.indexOf(u8, bytes.items, part) != null);
}

test "SVG draws quadrant masks on the cell grid and clips adjacent wide text" {
    const blocks = [_]u21{ ' ', '▘', '▝', '▀', '▖', '▌', '▞', '▛', '▗', '▚', '▐', '▜', '▄', '▙', '▟', '█' };
    for (blocks, 0..) |cp, mask| try std.testing.expectEqual(mask, quadrants(.{ .cp = cp }));

    var grid = try core.Grid.init(std.testing.allocator, 10, 1);
    defer grid.deinit();
    const clip = grid.canvas().view(.{ .x = 1, .y = 0, .w = 8, .h = 1 });
    _ = clip.text(0, 0, "A▀海▄▐▚海", .{});
    var buf: [2048]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try write(&grid, stream.writer());
    const svg = stream.getWritten();
    for ([_][]const u8{
        "<g shape-rendering=\"crispEdges\">",
        "M20 0H30v10H20Z",
        "M50 10H60v10H50Z",
        "M65 0h5v10h-5ZM65 10h5v10h-5Z",
        "M70 0h5v10h-5ZM75 10h5v10h-5Z",
        ">A</text>",
        "x=\"30\" y=\"0\" width=\"20\" height=\"20\" overflow=\"hidden\"",
    }) |part| try std.testing.expect(std.mem.indexOf(u8, svg, part) != null);
    try std.testing.expectEqual(1, std.mem.count(u8, svg, "海"));
    try std.testing.expectEqual(2, std.mem.count(u8, svg, "<text"));
}

test "SVG merges upper pixels across backgrounds and respects dim reversed decorations" {
    var grid = try core.Grid.init(std.testing.allocator, 160, 2);
    defer grid.deinit();
    const c = grid.canvas();
    c.fill(.{ .x = 0, .y = 0, .w = 160, .h = 1 }, '▀', .{ .fg = 0xabcdef });
    c.put(49, 0, '▀', .{ .fg = 0xabcdef, .bg = 0x123456 });
    _ = c.text(1, 1, "▀▀", .{
        .fg = 0xff0000,
        .bg = 0x0000ff,
        .attrs = .{ .reverse = true, .dim = true, .underline = true, .strike = true },
    });
    c.put(3, 1, '▀', .{ .fg = 0x800080 });
    var buf: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try write(&grid, stream.writer());
    const svg = stream.getWritten();
    for ([_][]const u8{
        "x=\"490\" y=\"0\" width=\"10\" height=\"20\" fill=\"#123456\"",
        "fill=\"#abcdef\" d=\"M0 0H1600v10H0Z\"",
        "x=\"10\" y=\"20\" width=\"20\" height=\"20\" fill=\"#ff0000\"",
        "fill=\"#800080\" d=\"M10 20H30v10H10ZM10 37H30v1H10ZM10 30H30v1H10Z\"",
        "M30 20H40v10H30Z",
    }) |part| try std.testing.expect(std.mem.indexOf(u8, svg, part) != null);
    try std.testing.expectEqual(3, std.mem.count(u8, svg, "<path"));
    try std.testing.expect(std.mem.indexOf(u8, svg, "<text") == null);
}

test "SVG mode projects text, shapes, quadrants and backgrounds before reverse and dim" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 7, 2);
    defer grid.deinit();
    var style = core.Style{ .fg = 0xfe0101, .bg = 0x0101fe };
    _ = grid.canvas().text(0, 0, "A海─▁▀▞", style);
    style.attrs = .{ .reverse = true, .dim = true, .underline = true };
    _ = grid.canvas().text(0, 1, "B海─▁▀▞", style);

    inline for (.{
        .{ Mode.rgb, "fe0101", "0101fe", "800180" },
        .{ Mode.indexed, "ff0000", "0000ff", "800080" },
        .{ Mode.mono, "ffffff", "000000", "808080" },
    }) |case| {
        const mode, const fg, const bg, const dim = case;
        var buf: [4096]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buf);
        try writeMode(&grid, stream.writer(), mode);
        const svg = stream.getWritten();
        try t.expect(std.mem.indexOf(u8, svg, "height=\"100%\" fill=\"#" ++ bg ++ "\"") != null);
        try t.expect(std.mem.indexOf(u8, svg, "y=\"20\" width=\"70\" height=\"20\" fill=\"#" ++ fg ++ "\"") != null);
        inline for (.{ fg, dim }) |ink| {
            try t.expectEqual(4, std.mem.count(u8, svg, "color=\"#" ++ ink ++ "\""));
            try t.expectEqual(2, std.mem.count(u8, svg, "<path fill=\"#" ++ ink ++ "\""));
        }
        try t.expect(std.mem.indexOf(u8, svg, "M50 37H60v1H50Z") != null);
    }
}

test "SVG vector dots are opt-in, center each Braille bit and preserve decorated clusters" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 11, 1);
    defer grid.deinit();
    const text = "⠁⠂⠄⠈⠐⠠⡀⢀⠀⣿⠁\u{301}";
    _ = grid.canvas().text(0, 0, text, .{ .fg = 0x123456, .attrs = .{ .underline = true } });
    var buf: [2048]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try write(&grid, stream.writer());
    try t.expect(std.mem.indexOf(u8, stream.getWritten(), ">" ++ text ++ "</text>") != null);

    stream.reset();
    try writeWithOptions(&grid, stream.writer(), .{ .mode = .mono, .vector_dots = true });
    const svg = stream.getWritten();
    try t.expectEqual(16, std.mem.count(u8, svg, "<circle "));
    for ([_][]const u8{
        "cx=\"2.5\" cy=\"2.5\"",   "cx=\"12.5\" cy=\"7.5\"",  "cx=\"22.5\" cy=\"12.5\"",
        "cx=\"37.5\" cy=\"2.5\"",  "cx=\"47.5\" cy=\"7.5\"",  "cx=\"57.5\" cy=\"12.5\"",
        "cx=\"62.5\" cy=\"17.5\"", "cx=\"77.5\" cy=\"17.5\"", "cx=\"97.5\" cy=\"17.5\"",
        "M0 17h100v1H0Z",          ">⠁\u{301}</text>",      "color=\"#ffffff\"",
    }) |part| try t.expect(std.mem.indexOf(u8, svg, part) != null);
}

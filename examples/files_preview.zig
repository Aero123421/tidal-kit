//! Read-only preview. Styling never removes syntax or changes column positions.
const std = @import("std");
const ui = @import("tidal");
const System = ui.design.System;
const Part = ui.design.Part;
const Text = []const u8;
fn starts(s: Text, prefix: Text) bool {
    return std.mem.startsWith(u8, s, prefix);
}

pub fn gutter(count: usize, width: usize) usize {
    const digits = @max(2, std.fmt.count("{d}", .{count}));
    return if (width >= digits + 6) digits + 2 else 0;
}

/// Exact text viewport including the conditional overflow marker. On very
/// narrow panels keep the last four cells available for reading.
pub fn contentWidth(count: usize, width: usize) usize {
    const available = width - gutter(count, width);
    return if (available > 4) available - 1 else available;
}

const Format = enum {
    plain,
    markdown,
    diff,
    zig,

    fn detect(name: Text) Format {
        const ext = std.fs.path.extension(name);
        const eq = std.ascii.eqlIgnoreCase;
        if (eq(ext, ".md") or eq(ext, ".markdown") or eq(name, "README")) return .markdown;
        if (eq(ext, ".diff") or eq(ext, ".patch")) return .diff;
        if (eq(ext, ".zig") or eq(ext, ".zon")) return .zig;
        return .plain;
    }
};

const Span = struct {
    part: Part = .body,
    len: usize = std.math.maxInt(usize),
};

const Fence = struct {
    mark: u8 = 0,
    count: usize = 0,

    fn markdown(self: *Fence, line: Text) Span {
        const s = std.mem.trimLeft(u8, line, " ");
        const indent = line.len - s.len;
        if (s.len == 0 or indent >= 4) return .{};
        if (s[0] == '`' or s[0] == '~') {
            var n: usize = 1;
            while (n < s.len and s[n] == s[0]) n += 1;
            if (self.count == 0 and n >= 3) {
                self.* = .{ .mark = s[0], .count = n };
                return .{ .part = .secondary };
            }
            if (s[0] == self.mark and n >= self.count and std.mem.trim(u8, s[n..], " ").len == 0) {
                self.* = .{};
                return .{ .part = .secondary };
            }
        }
        if (self.count != 0) return .{};
        var hashes: usize = 0;
        while (hashes < s.len and s[hashes] == '#') hashes += 1;
        if (hashes > 0 and hashes <= 6 and (hashes == s.len or s[hashes] == ' ')) return .{ .part = .title };
        if (starts(s, "- ") or starts(s, "* ") or starts(s, "+ ")) return .{ .part = .accent, .len = indent + 1 };
        return .{};
    }
};

fn diff(line: Text) Span {
    if (starts(line, "@@")) return .{ .part = .accent };
    if (starts(line, "+++ ") or starts(line, "--- ")) return .{ .part = .title };
    if (starts(line, "+")) return .{ .part = .success };
    if (starts(line, "-")) return .{ .part = .danger };
    return .{};
}

fn code(s: Text) Span {
    if (starts(s, "//")) return .{ .part = .secondary };
    if (starts(s, "\\\\")) return .{ .part = .title };
    var n: usize = 1;
    if (s[0] == '"' or s[0] == '\'') {
        while (n < s.len) {
            const c = s[n];
            n += 1;
            if (c == s[0]) break;
            if (c == '\\' and n < s.len) n += 1;
        }
        return .{ .len = n, .part = .title };
    }
    if (std.ascii.isAlphanumeric(s[0]) or s[0] == '_') {
        while (n < s.len and (std.ascii.isAlphanumeric(s[n]) or s[n] == '_')) n += 1;
        if (std.zig.Token.keywords.has(s[0..n])) return .{ .len = n, .part = .accent };
    }
    return .{ .len = n };
}

fn paint(c: ui.Canvas, sys: *const System, y: usize, column: usize, line: Text, initial: Span, zig: bool) void {
    var span = initial;
    var style = sys.style(span.part, .{});
    var x: usize = 0;
    var i: usize = 0;
    while (i < line.len and x -| column < c.w) {
        if (i >= span.len) {
            span = if (zig) code(line[i..]) else .{};
            span.len +|= i;
            style = sys.style(span.part, .{});
        }
        const n = ui.grapheme.next(line[i..]).?;
        const cluster = line[i..][0..n];
        const cells = ui.width(cluster);
        // A wide cluster cut on the left leaves its visible half blank.
        if (x >= column) {
            const remaining = c.w - (x - column);
            // Decide before painting so an ellipsis never overwrites half a glyph.
            if (c.w >= 3 and (cells > remaining or (cells == remaining and i + n < line.len))) {
                c.put(c.w - 1, y, '…', sys.style(.secondary, .{}));
                break;
            }
            if (cells > remaining) break;
            _ = c.text(x - column, y, cluster, style);
        }
        x += cells;
        i += n;
    }
}

pub fn draw(c: ui.Canvas, sys: System, name: Text, lines: []const Text, first: usize, column: usize, focused: bool) void {
    c.clear(sys.style(.body, .{}));
    if (c.w == 0 or first >= lines.len) return;
    const left = gutter(lines.len, c.w);
    const body = c.view(.{ .x = left, .w = contentWidth(lines.len, c.w), .h = c.h });
    const format = Format.detect(name);
    var fence = Fence{};
    if (format == .markdown) {
        for (lines[0..first]) |line| _ = fence.markdown(line);
    }
    for (lines[first..][0..@min(c.h, lines.len - first)], 0..) |line, y| {
        if (left != 0) {
            var buf: [24]u8 = undefined;
            const number = std.fmt.bufPrint(&buf, "{d}", .{first + y + 1}) catch unreachable;
            _ = c.text(left - 2 - number.len, y, number, sys.style(.line_number, .{}));
            if (focused and y == 0) c.put(left - 1, y, ' ', sys.style(.marker, .{ .focused = true }));
        }
        const initial: Span = switch (format) {
            .markdown => fence.markdown(line),
            .diff => diff(line),
            .zig => .{ .len = 0 },
            .plain => .{},
        };
        paint(body, &sys, y, column, line, initial, format == .zig);
    }
}

const t = std.testing;

test "line numbers stay fixed and horizontal clipping keeps complete clusters" {
    var grid = try ui.Grid.init(t.allocator, 9, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const lines = [_]Text{"二e\u{301}xy二"} ** 100;
    try t.expectEqual(5, gutter(lines.len, c.w));
    try t.expectEqual(0, gutter(lines.len, 4));
    draw(c, .{}, "notes.txt", &lines, 98, 1, true);
    try t.expectEqual('9', c.get(1, 0).cp);
    try t.expectEqual('1', c.get(0, 1).cp);
    try t.expect(c.get(4, 0).style.attrs.reverse);
    try t.expectEqual(' ', c.get(5, 0).cp);
    try t.expectEqual('e', c.get(6, 0).cp);
    try t.expectEqual(0x301, c.get(6, 0).tail.a);
    try t.expectEqual('…', c.get(8, 0).cp);
    draw(c, .{}, "notes.txt", &lines, 99, 2, false);
    try t.expectEqual('…', c.get(8, 0).cp);
    try t.expectEqual(' ', c.get(1, 1).cp);
}

test "Markdown fences survive scrolling and plain text retains punctuation" {
    var grid = try ui.Grid.init(t.allocator, 20, 4);
    defer grid.deinit();
    const c = grid.canvas();
    const lines = [_]Text{ "```zig", "# literal", "```", "# Heading", "- item" };
    const sys = System{};
    draw(c, sys, "README.md", &lines, 1, 0, false);
    try t.expectEqual('#', c.get(4, 0).cp);
    try t.expectEqual(sys.style(.body, .{}), c.get(4, 0).style);
    try t.expectEqual(sys.style(.title, .{}), c.get(4, 2).style);
    try t.expectEqual(sys.style(.accent, .{}), c.get(4, 3).style);
    draw(c, sys, "plain.txt", &lines, 3, 0, false);
    try t.expectEqual(sys.style(.body, .{}), c.get(4, 0).style);
}

test "code and patch accents preserve context when horizontally scrolled" {
    var grid = try ui.Grid.init(t.allocator, 16, 3);
    defer grid.deinit();
    const c = grid.canvas();
    const sys = System{};
    draw(c, sys, "main.zig", &.{ "const x", "\"// text\"", "// note" }, 0, 2, false);
    try t.expectEqual(sys.style(.accent, .{}), c.get(4, 0).style);
    try t.expectEqual(sys.style(.title, .{}), c.get(4, 1).style);
    try t.expectEqual(sys.style(.secondary, .{}), c.get(4, 2).style);
    draw(c, sys, "edit.diff", &.{ "@@ hunk", "+line", "-line" }, 0, 1, false);
    try t.expectEqual(sys.style(.accent, .{}), c.get(4, 0).style);
    try t.expectEqual(sys.style(.success, .{}), c.get(4, 1).style);
    try t.expectEqual(sys.style(.danger, .{}), c.get(4, 2).style);
}

test "overflow marker yields to the last complete glyph at the end of a pan" {
    var grid = try ui.Grid.init(t.allocator, 11, 3);
    defer grid.deinit();
    const c = grid.canvas();
    const sys = System{ .styles = .{ .secondary = .{ .fg = 0x777777 } } };
    const lines = [_]Text{ "abcd二!", "abcd二", "abcde二" };
    const width = contentWidth(lines.len, c.w);
    try t.expectEqual(6, width);
    draw(c, sys, "test.txt", &lines, 0, 0, false);
    try t.expectEqual(' ', c.get(8, 0).cp);
    try t.expectEqual('…', c.get(9, 0).cp);
    try t.expectEqual(sys.style(.secondary, .{}), c.get(9, 0).style);
    try t.expectEqual('二', c.get(8, 1).cp);
    try t.expectEqual('…', c.get(9, 2).cp);
    for (0..3) |y| try t.expectEqual(' ', c.get(10, y).cp);
    draw(c, sys, "test.txt", &lines, 0, ui.width(lines[0]) - width, false);
    try t.expectEqual('二', c.get(7, 0).cp);
    try t.expectEqual('!', c.get(9, 0).cp);
    try t.expectEqual('二', c.get(8, 2).cp);
}

test "tiny viewports prioritize readable text over margins" {
    var grid = try ui.Grid.init(t.allocator, 2, 1);
    defer grid.deinit();
    const c = grid.canvas();
    try t.expectEqual(0, contentWidth(10, 0));
    try t.expectEqual(2, contentWidth(10, 2));
    draw(c, .{}, "a", &.{"二!"}, 0, 0, false);
    try t.expectEqual('二', c.get(0, 0).cp);
    draw(c.view(.{ .w = 1, .h = 1 }), .{}, "a", &.{"abc"}, 0, 1, false);
    try t.expectEqual('b', c.get(0, 0).cp);
}

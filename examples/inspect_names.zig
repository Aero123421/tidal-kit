//! Short, unambiguous A/B captions. Paths are only compared lexically.
const std = @import("std");
const ui = @import("tidal");
const label = @import("path_label.zig").label;
const Text = []const u8;
const Names = @This();
const path = std.fs.path;
const eql = std.mem.eql;

allocator: std.mem.Allocator,
labels: [2]Text,
shared: ?Text,
widths: [2]usize,
prefix: usize,

fn parent(p: Text) Text {
    var dir = p;
    while (path.dirname(dir)) |next| {
        dir = next;
        if (!eql(u8, path.basename(dir), ".")) return dir;
    }
    return ".";
}

fn component(p: Text) Text {
    const name = path.basename(p);
    return if (name.len == 0) p else name;
}

pub fn init(allocator: std.mem.Allocator, paths: [2]Text) !Names {
    var a = paths[0];
    var b = paths[1];
    const base = component(a);
    const same = eql(u8, base, component(b));
    while (eql(u8, component(a), component(b))) {
        a = parent(a);
        b = parent(b);
        if (eql(u8, a, b)) {
            a = paths[0];
            b = paths[1];
            break;
        }
    }
    const first = try label(allocator, component(a));
    errdefer allocator.free(first);
    const second = try label(allocator, component(b));
    errdefer allocator.free(second);
    const diff = std.mem.indexOfDiff(u8, first, second);
    const prefix = if (diff) |i| @min(ui.unicode.snap(first, i, false), ui.unicode.snap(second, i, false)) else first.len;
    return .{
        .allocator = allocator,
        .labels = .{ first, second },
        .shared = if (same and diff != null) try label(allocator, base) else null,
        .widths = .{ ui.width(first), ui.width(second) },
        .prefix = prefix,
    };
}

pub fn deinit(self: *Names) void {
    for (self.labels) |s| self.allocator.free(s);
    if (self.shared) |s| self.allocator.free(s);
    self.* = undefined;
}

const Caption = struct {
    text: Text,
    left: bool,
    right: bool,

    // A literal ellipsis at the edge can look just like a clip marker.
    fn content(self: Caption) Text {
        var s = self.text;
        if (!self.left and std.mem.startsWith(u8, s, "…")) s = s["…".len..];
        if (!self.right and std.mem.endsWith(u8, s, "…")) s = s[0 .. s.len - "…".len];
        return s;
    }

    fn paint(self: Caption, c: ui.Canvas, x: usize, style: ui.Style) usize {
        var end = x;
        if (self.left) end += c.text(end, 0, "…", style);
        end += c.text(end, 0, self.text, style);
        if (self.right) end += c.text(end, 0, "…", style);
        return end;
    }
};

// Keep the first differing glyph in view. Drop only as much of the common
// prefix as necessary, then truncate the remainder on a glyph boundary.
fn caption(self: *const Names, i: usize, width: usize) ?Caption {
    const name = self.labels[i];
    var start: usize = 0;
    var cells = self.widths[i];
    if (cells > width) {
        while (start < self.prefix and cells + 1 > width) {
            const g = ui.unicode.next(name[start..]).?;
            cells -= g.width;
            start += g.len;
        }
    }
    const fit = ui.unicode.fitPrefix(name[start..], width - @as(usize, @intFromBool(start > 0)), true);
    if (fit.bytes == 0) return null;
    return .{ .text = name[start..][0..fit.bytes], .left = start > 0, .right = start + fit.bytes < name.len };
}

fn tags(c: ui.Canvas, a: ui.Style, b: ui.Style, text: ui.Style) void {
    if (c.w < 3) return;
    c.put(0, 0, 'A', a);
    c.put(1, 0, '/', text);
    c.put(2, 0, 'B', b);
}

pub fn draw(self: *const Names, c: ui.Canvas, a: ui.Style, b: ui.Style, text: ui.Style, muted: ui.Style) void {
    if (eql(u8, self.labels[0], self.labels[1])) {
        tags(c, a, b, text);
        if (c.w > 4) ui.widgets.label(c.view(.{ .x = 4, .w = c.w - 4, .h = 1 }), self.labels[0], .left, text);
        return;
    }
    // Reserve "A " and "  B " and lend spare cells to the longer label.
    if (c.w < 8) return tags(c, a, b, text);
    const room = c.w - 6;
    const left = @min(self.widths[0], room - @min(self.widths[1], room / 2));
    const first = self.caption(0, left) orelse return tags(c, a, b, text);
    const second = self.caption(1, room - left) orelse return tags(c, a, b, text);
    if (first.left or first.right or second.left or second.right) {
        if (eql(u8, first.text, second.text) or eql(u8, first.content(), second.content())) return tags(c, a, b, text);
    }

    c.put(0, 0, 'A', a);
    const x = first.paint(c, 2, text) + 2;
    c.put(x, 0, 'B', b);
    const end = second.paint(c, x + 2, text);
    if (self.shared) |base| {
        if (end + 2 + ui.width(base) <= c.w) _ = c.text(end + 2, 0, base, muted);
    }
}

const t = std.testing;

fn expectRow(names: *const Names, w: usize, expected: Text) !void {
    var grid = try ui.Grid.init(t.allocator, w, 1);
    defer grid.deinit();
    grid.canvas().clear(.{});
    names.draw(grid.canvas(), .{}, .{}, .{}, .{});
    var buf: [512]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try ui.snapshot.write(&grid, stream.writer());
    try t.expectEqualStrings(expected, std.mem.trimRight(u8, stream.getWritten(), " "));
}

test "show distinct filenames or their closest differing parent and one common filename" {
    var files = try init(t.allocator, .{ "tmp/before.png", "tmp/after.png" });
    defer files.deinit();
    try expectRow(&files, 32, "A before.png  B after.png");
    var parents = try init(t.allocator, .{ "old/before/png/home.png", "new/after/png/home.png" });
    defer parents.deinit();
    try expectRow(&parents, 17, "A before  B after");
    try expectRow(&parents, 27, "A before  B after  home.png");
    var same = try init(t.allocator, .{ "./home.png", "home.png" });
    defer same.deinit();
    try expectRow(&same, 24, "A/B home.png");
    var relative = try init(t.allocator, .{ "home.png", "東京/home.png" });
    defer relative.deinit();
    try expectRow(&relative, 24, "A .  B 東京  home.png");
}

test "long common prefixes and suffixes do not hide the distinguishing glyph" {
    var names = try init(t.allocator, .{ "2026-04-23-東京-final.png", "2026-04-23-大阪-final.png" });
    defer names.deinit();
    try expectRow(&names, 14, "A …東…  B …大…");
    try expectRow(&names, 13, "A/B");
    try expectRow(&names, 2, "");
    try expectRow(&names, 18, "A …東京…  B …大阪…");
    var tail = try init(t.allocator, .{ "same-basename.jpg", "same-basename.png" });
    defer tail.deinit();
    try expectRow(&tail, 16, "A ….jpg  B ….png");
    var dots = try init(t.allocator, .{ "…a", "…aa" });
    defer dots.deinit();
    try expectRow(&dots, 10, "A/B");
    try expectRow(&dots, 11, "A …a  B …aa");
}

test "labels escape control bytes and own their storage on allocation failures" {
    const Trial = struct {
        fn run(a: std.mem.Allocator) !void {
            var names = try init(a, .{ "x\x1b\xff/name\n.png", "x\u{202e}/name\n.png" });
            defer names.deinit();
            try t.expectEqualStrings("x\\x1b\\xff", names.labels[0]);
            try t.expectEqualStrings("x\\xe2\\x80\\xae", names.labels[1]);
            try t.expectEqualStrings("name\\n.png", names.shared.?);
        }
    };
    try t.checkAllAllocationFailures(t.allocator, Trial.run, .{});
}

// Independent Zig consumer for review_parity.py.
const std = @import("std");
const ui = @import("tidal");
const Palette = ui.CommandPalette;
const expect = std.testing.expect;
const allocator = std.heap.page_allocator;

fn send(p: *Palette, bytes: []const u8) Palette.Result {
    var parser = ui.input.Parser{};
    var result: Palette.Result = .ignored;
    for (bytes) |b| {
        if (parser.feed(b)) |e| result = p.handle(e);
        while (parser.drain()) |e| result = p.handle(e);
    }
    return result;
}

fn frame(widget: anytype, w: usize, h: usize) !void {
    var grid = try ui.Grid.init(allocator, w, h);
    defer grid.deinit();
    widget.draw(grid.canvas(), .{});
    const stdout = std.io.getStdOut().writer();
    try ui.snapshot.write(&grid, stdout);
    try stdout.writeByte('\n');
}

pub fn main() !void {
    var storage: Palette.Storage(3, 1024) = undefined;
    var p = try storage.init(&.{
        .{ .id = 0, .title = "Open" },
        .{ .id = 1, .title = "Delete 海", .disabled = "Read only", .aliases = &.{"Équipe"} },
        .{ .id = 2, .title = "Review 👩‍💻", .shortcut = "Ctrl+R", .aliases = &.{ "inspect", "Équipe" } },
    });
    try expect(send(&p, "\x1b[200~éq\x1b[201~") == .changed);
    try expect(p.count() == 2 and p.selected().?.id == 1);
    try std.testing.expectEqualStrings("Read only", send(&p, "\r").disabled);
    try frame(&p, 48, 6);
    try expect(send(&p, "\x1b[B\r").chosen == 2);
    try frame(&p, 8, 2);
    try frame(&p, 48, 6);
    try expect(send(&p, "\x1b[200~bad\r\x1b[201~") == .rejected);
    try expect(send(&p, "\r") == .rejected);
    try std.testing.expectEqualStrings("éq", p.query());
    try frame(&p, 48, 6);
    p.reset();
    try expect(p.count() == 3 and p.query().len == 0 and p.selected().?.id == 0);
    try frame(&p, 48, 6);

    var patch = try ui.diff.Patch.parse(allocator, @embedFile("review.patch"), .{});
    defer patch.deinit();
    try expect(patch.rows.len == 8 and patch.stats.files == 1 and patch.stats.hunks == 2);
    try expect(patch.stats.additions == 3 and patch.stats.deletions == 2);
    var view = try patch.splitView();
    view.layout = .unified;
    for (0..3) |_| try expect(view.handle(.{ .key = .{ .code = .down } }));
    try frame(&view, 84, 10);
    view.layout = .split;
    for ([_]usize{ 84, 71, 1, 72, 84 }) |w| {
        if (w == 72) try expect(view.selectRow(7) and view.find("NEW", false));
        try frame(&view, w, if (w == 1) 1 else 10);
        if (w == 72) view.clearMatch();
        try expect(view.split_active == (w >= 72) and view.selectedRow().? == 3);
    }
    try expect(view.handle(.{ .key = .{ .code = .char, .cp = 'n' } }));
    view.layout = .unified;
    try frame(&view, 84, 10);
    try expect(!view.split_active and view.selectedRow().? == 5 and patch.rows[5].hunk == 1);
}

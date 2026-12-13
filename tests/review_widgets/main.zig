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

// A plain snapshot checks text. The ANSI commit also covers colors,
// attributes and incremental damage, including successive same-size frames.
fn emit(screen: *ui.Renderer) !void {
    const stdout = std.io.getStdOut().writer();
    try ui.snapshot.write(&screen.grid, stdout);
    try stdout.writeAll("\n\x00");
    _ = try screen.present(stdout);
    try stdout.writeByte(0);
}

fn frame(screen: *ui.Renderer, widget: anytype, w: usize, h: usize) !void {
    try screen.resize(w, h);
    widget.draw(screen.canvas(), .{});
    try emit(screen);
}

pub fn main() !void {
    var screen = try ui.Renderer.init(allocator, 1, 1);
    defer screen.deinit();
    var storage: Palette.Storage(3, 1024) = undefined;
    var p = try storage.init(&.{
        .{ .id = 0, .title = "Open" },
        .{ .id = 1, .title = "Delete 海", .disabled = "Read only", .aliases = &.{"Équipe"} },
        .{ .id = 2, .title = "Review 👩‍💻", .shortcut = "Ctrl+R", .aliases = &.{ "inspect", "Équipe" } },
    });
    try expect(send(&p, "\x1b[200~éq\x1b[201~") == .changed);
    try expect(p.count() == 2 and p.selected().?.id == 1);
    try std.testing.expectEqualStrings("Read only", send(&p, "\r").disabled);
    try frame(&screen, &p, 48, 6);
    try expect(send(&p, "\x1b[B\r").chosen == 2);
    try frame(&screen, &p, 8, 2);
    try frame(&screen, &p, 48, 6);
    try expect(send(&p, "\x1b[200~bad\r\x1b[201~") == .rejected);
    try expect(send(&p, "\r") == .rejected);
    try std.testing.expectEqualStrings("éq", p.query());
    try frame(&screen, &p, 48, 6);
    p.reset();
    try expect(p.count() == 3 and p.query().len == 0 and p.selected().?.id == 0);
    try frame(&screen, &p, 48, 6);

    var patch = try ui.diff.Patch.parse(allocator, @embedFile("review.patch"), .{});
    defer patch.deinit();
    try expect(patch.rows.len == 8 and patch.stats.files == 1 and patch.stats.hunks == 2);
    try expect(patch.stats.additions == 3 and patch.stats.deletions == 2);
    var view = try patch.splitView();
    view.layout = .unified;
    for (0..3) |_| try expect(view.handle(.{ .key = .{ .code = .down } }));
    try frame(&screen, &view, 84, 10);
    view.layout = .split;
    for ([_]usize{ 84, 71, 1, 72, 84 }) |w| {
        if (w == 72) try expect(view.selectRow(7) and view.find("NEW", false));
        try frame(&screen, &view, w, if (w == 1) 1 else 10);
        if (w == 72) view.clearMatch();
        try expect(view.split_active == (w >= 72) and view.selectedRow().? == 3);
    }
    try expect(view.handle(.{ .key = .{ .code = .char, .cp = 'n' } }));
    view.layout = .unified;
    try frame(&screen, &view, 84, 10);
    try expect(!view.split_active and view.selectedRow().? == 5 and patch.rows[5].hunk == 1);
    // Draw once to establish hit regions, then snapshot each click.
    view.layout = .split;
    const Click = struct { w: usize, x: usize, y: usize, row: usize, hunk: usize };
    for ([_]Click{
        .{ .w = 84, .x = 12, .y = 3, .row = 2, .hunk = 0 },
        .{ .w = 84, .x = 54, .y = 3, .row = 3, .hunk = 0 },
        .{ .w = 84, .x = 82, .y = 0, .row = 5, .hunk = 1 },
        .{ .w = 71, .x = 66, .y = 0, .row = 0, .hunk = 0 },
    }) |click| {
        try screen.resize(click.w, 10);
        view.draw(screen.canvas(), ui.diff.Theme.dusk);
        try expect(view.selectAt(click.x, click.y));
        view.draw(screen.canvas(), ui.diff.Theme.dusk);
        try expect(view.split_active == (click.w >= 72));
        try expect(view.selectedRow().? == click.row and patch.rows[click.row].hunk == click.hunk);
        try emit(&screen);
    }

    const bars = [_]ui.charts.Bar{ .{ .up = 10, .down = 5 }, .{ .down = 2 }, .{ .up = 1, .down = 1, .muted = true }, .{} };
    for ([_]usize{ 16, 3 }) |width| {
        try screen.resize(width, 10);
        const grouped = width < bars.len;
        const plot = ui.charts.divergingBars(screen.canvas(), &bars, .{
            .selected = 1,
            .scale = if (grouped) .logarithmic else .linear,
            .monochrome = grouped,
        });
        const band = plot.band(1).?;
        const hit = plot.at(band.x + band.w - 1, plot.axis).?;
        try expect(hit.first == (if (grouped) @as(usize, 0) else 1) and hit.end == 2);
        try emit(&screen);
    }
}

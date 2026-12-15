const std = @import("std");
const ui = @import("tidal");

pub fn main() !void {
    const a = std.heap.page_allocator;
    var repeated = try ui.ansi.IndexedLine.init(a, "aba\x1b[31mba ABA", 4);
    defer repeated.deinit(a);
    const first_hit = try repeated.find("aba") orelse return error.MissingHit;
    const last_exact = try repeated.findWithOptions("aba", .{ .backward = true, .case_sensitive = true }) orelse return error.MissingHit;
    const last_folded = try repeated.findWithOptions("aba", .{ .backward = true }) orelse return error.MissingHit;
    if (first_hit.start != 0 or first_hit.end != 3 or last_exact.start != 2 or
        last_exact.end != 5 or last_folded.start != 6 or last_folded.end != 9) return error.WrongHit;
    var grid = try ui.Grid.init(a, 14, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var first = try ui.ansi.IndexedLine.init(a, "!\t\x1b]0;hidden\x07\x1b[31mX\x00E\x1b[32mRR\x1b[0mOR海 details\nskip", 4);
    defer first.deinit(a);
    var second = try ui.ansi.IndexedLine.init(a, "\x1b[34m" ++ "x" ** 12288 ++ "tail海", 4);
    defer second.deinit(a);
    const hit = try first.find("error海") orelse return error.MissingHit;
    if (try first.find("hidden") != null or try first.find("skip") != null) return error.HiddenHit;
    const mark = ui.Style{ .fg = 0x123456, .bg = 0xabcdef, .attrs = .{ .bold = true } };
    const n = first.draw(c, .{ .ellipsis = true, .highlight = .{ .start = hit.start, .end = hit.end, .style = mark } });
    const m = second.draw(c.view(.{ .y = 1, .w = 14, .h = 1 }), .{ .scroll = second.columns - 14, .colors = .foreground });
    for ([_]usize{ 5, 7, 10 }) |x| if (!c.get(x, 0).style.eql(mark)) return error.WrongHighlight;
    const out = std.io.getStdOut().writer();
    try out.print("{d}|{d}|{d}|{d}|{d}|{d}|{d}|{d}|{d}\n", .{ first.columns, hit.start, hit.end, n, second.columns, m, c.get(4, 0).style.fg, c.get(7, 0).style.fg, c.get(0, 1).style.fg });
    try ui.snapshot.write(&grid, out);
    try out.writeAll("\n\x00");
}

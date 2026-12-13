const std = @import("std");
const t = @import("tidal");

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    const allocator = std.heap.page_allocator;
    var ui = try t.Renderer.init(allocator, 14, 3);
    defer ui.deinit();
    var doc = try t.Document.init(allocator, "Send now\r\nTo 海 e\u{301}ast!!", 12, .word);
    defer doc.deinit();
    const anchor = doc.row(1).?.start;
    var matches = try doc.matches("E", anchor);
    const m = matches.next().?;
    const sel = try doc.selection(m.end, m.start);
    try out.print("{d},{d},{d},{d},{d}\x00{s}\x00", .{ anchor, m.start, m.end, sel.start, sel.end, doc.text[sel.start..sel.end] });
    const link = t.Style{ .fg = 0x00aadd, .attrs = .{ .underline = true } };
    try doc.setSpans(&.{.{ .start = 13, .end = 16, .style = link, .tag = 0x89abcdef }});
    const paint = t.Document.Paint{ .highlight = .{ .start = m.start, .end = m.end, .style = .{ .attrs = .{ .reverse = true } } } };

    for ([_]usize{ 12, 6 }, [_]usize{ 12, 5 }) |width, clip| {
        _ = try doc.reflow(width, .word);
        const first = (try doc.locate(anchor)).?.row;
        const hit = doc.hit(4, first).?;
        const pane = ui.canvas().view(.{ .x = 1, .y = 1, .w = clip, .h = 2 });
        const count = try doc.draw(pane, first, paint);
        try out.print("{d},{d},{d},{d},{d},{d}\x00", .{ doc.rows(), first, hit.start, hit.end, hit.tag, count });
        try t.snapshot.write(&ui.grid, out);
        try out.writeByte(0);
        _ = try ui.present(out);
        try out.writeByte(0);
        _ = try doc.draw(pane, first, paint);
        if ((try ui.present(out)).bytes != 0) return error.UnexpectedRedraw;
    }
}

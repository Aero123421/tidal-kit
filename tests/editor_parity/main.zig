const std = @import("std");
const t = @import("tidal");

fn submission(area: *t.TextArea) !void {
    const out = std.io.getStdOut().writer();
    if (area.submission()) |text| {
        try std.testing.expect(area.submissionState() == .ready);
        try out.print("ready:{s}\x00", .{text});
    } else {
        try std.testing.expect(area.submissionState() == .rejected);
        try out.writeAll("blocked\x00");
    }
}

fn frame(area: *t.TextArea, renderer: *t.Renderer, rect: t.Rect) !void {
    try submission(area);
    area.draw(renderer.canvas().view(rect), true, .{});
    const s = area.state();
    const caret = renderer.grid.text_cursor orelse return error.MissingCaret;
    const out = std.io.getStdOut().writer();
    try out.print("{d},{d},{d},{d},{d},{d},{d}\x00{s}\x00", .{
        s.row, s.column, s.line_count, s.selection.start, s.selection.end, caret.x, caret.y, area.text(),
    });
    try t.snapshot.write(&renderer.grid, out);
    try out.writeByte(0);
    _ = try renderer.present(out);
    try out.writeByte(0);
    if ((try renderer.present(out)).bytes != 0) return error.UnexpectedRedraw;
}

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    var renderer = try t.Renderer.init(allocator, 16, 5);
    defer renderer.deinit();
    var area = try t.TextArea.init(allocator, "a海\r\n東京　大阪", 64);
    defer area.deinit();

    const full = t.Rect{ .x = 2, .y = 1, .w = 12, .h = 3 };
    _ = try area.handle(.{ .key = .{ .code = .left, .mods = .{ .ctrl = true, .shift = true } } });
    if (try area.pasteBytes("bad", true) != .rejected) return error.ExpectedRejection;
    try frame(&area, &renderer, full);
    if (try area.pasteBytes("🚢\re\u{301}\t42\r\nFin", false) != .edited) return error.ExpectedPaste;
    try frame(&area, &renderer, full);
    for ([_]bool{ false, true }) |redo| {
        _ = try area.handle(.{ .key = .{ .code = .char, .cp = 'z', .mods = .{ .ctrl = true, .shift = redo } } });
        try frame(&area, &renderer, full);
    }

    const narrow = t.Rect{ .x = 2, .y = 1, .w = 5, .h = 2 };
    try area.set("abc\nabcdefghij");
    for ([_]t.input.MouseKind{ .press, .release }) |kind| {
        area.draw(renderer.canvas().view(narrow), true, .{});
        _ = try area.handle(.{ .mouse = .{ .x = 2, .y = 1, .button = .left, .kind = kind } });
    }
    try area.insert("Y");
    try frame(&area, &renderer, narrow);

    try area.set("a海\r\ne\u{301}\t東京");
    const hit = t.search.Query.init("E").find(area.text()) orelse return error.MissingMatch;
    try area.selectBytes(hit.end, hit.start);
    try std.testing.expectEqualStrings("e\u{301}", area.selected());
    try frame(&area, &renderer, narrow);
    area.moveTo(.{ .row = 0, .column = 2 }, true);
    try frame(&area, &renderer, narrow);

    try area.set("ks\n海Kſ\nkS");
    for (0..2) |_| try std.testing.expect(try area.find("ks", .{ .backward = true, .ignore_case = true }));
    try std.testing.expect(!area.modified());
    try frame(&area, &renderer, narrow);
    try area.insert("A");
    const writing = area.revision();
    try area.insert("B");
    try area.markSavedAt(writing);
    try std.testing.expect(area.modified());
    try frame(&area, &renderer, narrow);
    _ = try area.handle(.{ .key = .{ .code = .char, .cp = 'z', .mods = .{ .ctrl = true } } });
    try std.testing.expect(!area.modified() and area.revision() == writing);
    try frame(&area, &renderer, narrow);

    const wrapped = t.Rect{ .x = 2, .y = 1, .w = 6, .h = 3 };
    const all = std.math.maxInt(usize);
    try std.testing.expect(area.wrap() == null);
    try area.setWrap(.word);
    try area.set("abc defg\r\n海\tZ");
    const saved = area.revision();
    try area.selectBytes(13, 5);
    try std.testing.expect(area.wrap() == .word and area.heightForWidth(6, all) == 3);
    try std.testing.expect(area.heightForWidth(0, all) == 0 and area.heightForWidth(6, 0) == 0);
    try std.testing.expect(area.heightForWidth(6, 2) == 2);
    try frame(&area, &renderer, wrapped);
    try std.testing.expect(area.heightForWidth(12, all) == 2);
    _ = try area.handle(.{ .key = .{ .code = .up, .mods = .{ .shift = true } } });
    try frame(&area, &renderer, wrapped);
    try area.setWrap(.glyph);
    try frame(&area, &renderer, wrapped);
    _ = try area.handle(.{ .key = .{ .code = .down, .mods = .{ .shift = true } } });
    try frame(&area, &renderer, wrapped);
    try frame(&area, &renderer, full);
    try area.setWrap(null);
    try std.testing.expect(area.heightForWidth(6, all) == 2 and !area.modified() and area.revision() == saved);

    const text = "a\r\n\u{1faea}क्षि";
    try area.set(text);
    _ = try area.handle(.{ .key = .{ .code = .left, .mods = .{ .shift = true } } });
    try frame(&area, &renderer, full);
    _ = try area.handle(.{ .key = .{ .code = .delete } });
    try frame(&area, &renderer, full);

    const prose = t.Rect{ .x = 2, .y = 1, .w = 4, .h = 3 };
    try area.setWrap(.prose);
    try area.set("海か\u{3099}。明日");
    try std.testing.expect(area.wrap() == .prose and area.heightForWidth(4, all) == 4);
    try area.selectBytes(9, 9);
    _ = try area.handle(.{ .key = .{ .code = .left, .mods = .{ .shift = true } } });
    try frame(&area, &renderer, prose);
    _ = try area.handle(.{ .key = .{ .code = .delete } });
    try frame(&area, &renderer, prose);

    const revision = area.revision();
    if (try area.pasteBytes("bad", true) != .rejected) return error.ExpectedRejection;
    try submission(&area);
    area.moveTo(.{ .row = 0, .column = 0 }, false);
    try submission(&area);
    _ = try area.pasteBytes("", false);
    try submission(&area);
    try std.testing.expect(area.acknowledgeRejection() and !area.acknowledgeRejection());
    try std.testing.expect(area.revision() == revision and area.modified());
    try submission(&area);
    try area.set("");
    try submission(&area);

    const out = std.io.getStdOut().writer();
    var rest: []const u8 = text;
    while (t.grapheme.next(rest)) |len| {
        try out.print("{s}\x00", .{rest[0..len]});
        rest = rest[len..];
    }

    try area.set("OK\n下書");
    _ = try area.handle(.{ .key = .{ .code = .left, .mods = .{ .shift = true } } });
    const sys = t.design.System{ .styles = .{
        .field = .{ .bg = 0x335577, .opacity = 128.0 / 255.0, .add = .{ .underline = true } },
    } };
    for ([_]bool{ false, true, false }) |disabled| {
        area.drawStyled(renderer.canvas().view(full), &sys, .{ .focused = true, .disabled = disabled });
        _ = try renderer.present(out);
        try out.writeByte(0);
        if ((try renderer.present(out)).bytes != 0) return error.UnexpectedRedraw;
    }
}

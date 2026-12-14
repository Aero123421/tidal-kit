const std = @import("std");
const t = std.testing;
const core = @import("core.zig");
const uni = @import("unicode.zig");

const ink = core.Style{ .fg = 0x81aeed, .bg = 0x082034, .attrs = .{ .italic = true, .underline = true } };

fn capture() !core.Layer {
    var source = try core.Grid.init(t.allocator, 14, 5);
    defer source.deinit();
    const view = source.canvas().view(.{ .x = 1, .y = 2, .w = 8, .h = 2 });
    view.clear(ink);
    _ = view.text(0, 0, "A海 👩‍💻e\u{301}!", ink);
    _ = view.text(0, 1, "می‌خواهم", ink);
    view.setTextCursor(0, 1);
    view.grid.markClean();
    const layer = try core.Layer.capture(t.allocator, view);
    try t.expect(source.rows.lo > source.rows.hi);
    view.clear(.{});
    return layer;
}

test "layer covers editor cursor only in copied runs, even when cells compare equal" {
    var layer = try capture();
    defer layer.deinit();
    var dst = try core.Grid.init(t.allocator, 10, 2);
    defer dst.deinit();
    const c = dst.canvas().view(.{ .x = 1, .y = 1, .w = 8, .h = 1 });
    layer.draw(c, .{});
    dst.markClean();
    c.setEditorCursor(3, 0);
    layer.draw(c, .{ .skip_spaces = true });
    try t.expectEqual(4, dst.text_cursor.?.x);
    layer.draw(c, .{});
    try t.expect(dst.text_cursor == null and dst.rows.lo > dst.rows.hi);
    c.setEditorCursor(0, 0);
    const tiny = c.view(.{ .w = 1, .h = 1 });
    layer.draw(tiny, .{ .source_x = 1 }); // Incomplete wide glyph.
    layer.draw(tiny, .{ .source_x = 2 }); // Continuation.
    try t.expect(dst.text_cursor != null);
    layer.draw(tiny, .{ .skip_spaces = true });
    try t.expect(dst.text_cursor == null);
}

test "a cell layer owns its crop after source destruction without moving the destination caret" {
    var layer = try capture();
    defer layer.deinit();
    try t.expect(layer.w == 8 and layer.h == 2);
    var dst = try core.Grid.init(t.allocator, 14, 4);
    defer dst.deinit();
    const c = dst.canvas().view(.{ .x = 2, .y = 1, .w = 10, .h = 2 });
    c.fill(c.bounds(), '.', .{});
    c.setTextCursor(3, 0);
    dst.markClean();
    layer.draw(c, .{ .skip_spaces = true });
    try t.expect(c.get(0, 0).cp == 'A' and c.get(3, 0).cp == '.' and c.get(7, 0).cp == '!');
    try t.expect(c.get(4, 0).tail.wide and c.get(5, 0).cp == 0 and c.get(5, 0).style.eql(ink));
    try t.expect(c.get(6, 0).tail.a == 0x301 and c.get(8, 0).cp == '.');
    try t.expect(dst.text_cursor.?.x == 5 and dst.text_cursor.?.y == 1);
    try t.expect(dst.rows.lo == 1 and dst.rows.hi == 3 and dst.dirty[1].lo == 2 and dst.dirty[1].hi == 10);
    layer.draw(c, .{});
    try t.expect(c.get(3, 0).cp == ' ' and c.get(3, 0).style.eql(ink));
    var buffer: [192]u8 = undefined;
    const snap = @import("snapshot.zig");
    const text = buffer[0..snap.copy(&dst, &buffer)];
    try t.expect(std.mem.indexOf(u8, text, "A海 👩‍💻e\u{301}!") != null);
    try t.expect(std.mem.indexOf(u8, text, "می‌خواهم") != null);
    dst.markClean();
    layer.draw(c, .{});
    layer.draw(c, .{ .source_y = std.math.maxInt(usize) });
    layer.draw(c, .{ .source_x = std.math.maxInt(usize) });
    try t.expect(dst.rows.lo > dst.rows.hi);
    layer.draw(c, .{ .source_y = 1 });
    try t.expect(c.get(0, 0).cp == 'م' and c.get(0, 1).cp == 'م');
}

test "empty captures, allocation failure and pending pictures are side-effect free" {
    var g = try core.Grid.init(t.allocator, 14, 4);
    defer g.deinit();
    const c = g.canvas();
    var zero = try core.Layer.capture(t.allocator, c.view(.{ .x = 15, .w = 3, .h = 8 }));
    defer zero.deinit();
    try t.expectEqual(0, zero.cells.len);
    zero.draw(c, .{});
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, core.Layer.capture(failing.allocator(), c));
    c.put(13, 3, ' ', .{ .attrs = .{ ._pad = 1 } });
    g.markClean();
    try t.expectError(error.PendingImage, core.Layer.capture(t.allocator, c));
    var outside = try core.Layer.capture(t.allocator, c.view(.{ .w = 13, .h = 4 }));
    defer outside.deinit();
    try t.expect(g.rows.lo > g.rows.hi and c.get(13, 3).style.attrs._pad == 1);
}

test "layer crops agree with complete glyph writes at every source and destination edge" {
    const line = "海e\u{301}  \u{301}👨‍👩‍👧‍👦 /京";
    var src = try core.Grid.init(t.allocator, uni.width(line), 1);
    defer src.deinit();
    try t.expectEqual(src.w, src.canvas().text(0, 0, line, ink));
    var dst = try core.Grid.init(t.allocator, 10, 1);
    defer dst.deinit();
    var expected = try core.Grid.init(t.allocator, 10, 1);
    defer expected.deinit();
    for (0..src.w + 1) |left| {
        for (left..src.w + 1) |right| {
            const slice = src.canvas().view(.{ .x = left, .w = right - left, .h = 1 });
            var layer = try core.Layer.capture(t.allocator, slice);
            defer layer.deinit();
            for (0..layer.w + 2) |offset| {
                for (0..dst.w + 1) |x| {
                    for ([_]bool{ false, true }) |skip| {
                        for ([_]*core.Grid{ &dst, &expected }) |grid| grid.canvas().fill(grid.canvas().bounds(), '既', .{});
                        dst.markClean();
                        const target = core.Rect{ .x = x, .w = @min(7, dst.w - x), .h = 1 };
                        layer.draw(dst.canvas().view(target), .{ .source_x = offset, .skip_spaces = skip });
                        // Independent reference by decoding the original UTF-8.
                        const first = left + offset;
                        const end = @min(right, first + target.w);
                        var bytes: usize = 0;
                        var col: usize = 0;
                        while (uni.next(line[bytes..])) |glyph| {
                            if (col >= first and col + glyph.width <= end and !(skip and glyph.cp == ' ' and glyph.len == 1))
                                _ = expected.canvas().text(x + col - first, 0, line[bytes..][0..glyph.len], ink);
                            col += glyph.width;
                            bytes += glyph.len;
                        }
                        for (expected.cells, dst.cells, 0..) |want, got, i| {
                            try t.expect(want.eql(got));
                            if (i < dst.dirty[0].lo or i >= dst.dirty[0].hi) {
                                try t.expectEqual(if (i % 2 == 0) @as(u21, '既') else 0, got.cp);
                            }
                        }
                    }
                }
            }
        }
    }
}

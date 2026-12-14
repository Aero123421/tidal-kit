const std = @import("std");
const t = std.testing;
const renderer = @import("renderer.zig");
const Renderer = renderer.Renderer;
const snapshot = @import("snapshot.zig");

const erase = "\r\x1b[0m\x1b[J";

test "live stays on the normal screen and commits exactly one trailing line break per row" {
    var r = try Renderer.init(t.allocator, 12, 2);
    defer r.deinit();
    var bytes: [1024]u8 = undefined;
    var output = std.io.fixedBufferStream(&bytes);
    const w = output.writer();

    try r.presentLive(w, .clear, .tty);
    try t.expectEqual(0, output.pos);
    try r.presentLive(w, .{ .log = "Build" }, .tty);
    try t.expectEqualStrings("Build\r\n", output.getWritten());
    output.reset();
    _ = r.canvas().text(0, 0, "Indexing", .{});
    _ = r.canvas().text(3, 1, "海 25%", .{});
    try r.presentLive(w, .update, .tty);
    try t.expect(std.mem.startsWith(u8, output.getWritten(), erase));
    try t.expect(std.mem.indexOf(u8, output.getWritten(), "Indexing") != null);
    try t.expect(std.mem.indexOf(u8, output.getWritten(), "\x1b[?") == null);
    try t.expect(std.mem.endsWith(u8, output.getWritten(), "\r\x1b[1A"));
    output.reset();
    try r.presentLive(w, .update, .tty);
    try t.expectEqual(0, output.pos);
    _ = r.canvas().text(6, 1, "50%", .{});
    try r.presentLive(w, .update, .tty);
    try t.expect(std.mem.indexOf(u8, output.getWritten(), "Indexing") == null);
    output.reset();
    try r.presentLive(w, .{ .log = "read \x1b[31m海\n" }, .tty);
    try t.expect(std.mem.startsWith(u8, output.getWritten(), erase ++ "read �[31m海�\r\n" ++ erase));
    try t.expect(std.mem.indexOf(u8, output.getWritten(), "Indexing") != null);
    try t.expect(std.mem.indexOf(u8, output.getWritten(), "海 50%") != null);
    output.reset();
    try r.presentLive(w, .finish, .tty);
    try t.expectEqualStrings("\r\n\n", output.getWritten());
    output.reset();
    try r.presentLive(w, .clear, .tty);
    try t.expectEqual(0, output.pos);
    try r.presentLive(w, .update, .tty);
    try t.expect(std.mem.startsWith(u8, output.getWritten(), erase));
    output.reset();
    try r.resize(9, 4);
    try r.presentLive(w, .clear, .tty);
    try r.presentLive(w, .clear, .tty);
    try t.expectEqualStrings(erase, output.getWritten());
}

test "plain live records preserve indentation, significant spaces, graphemes and pending diffs" {
    var r = try Renderer.init(t.allocator, 19, 3);
    defer r.deinit();
    const a = t.allocator;
    var out = std.ArrayList(u8).init(a);
    defer out.deinit();
    const w = out.writer();
    _ = r.canvas().text(2, 0, "👩‍💻 e\u{301}  ", .{});
    _ = r.canvas().text(1, 2, "海 \u{301}", .{});
    try r.presentLive(w, .update, .plain);
    try r.presentLive(w, .clear, .plain);
    try t.expectEqual(0, out.items.len);
    try r.presentLive(w, .finish, .plain);
    try t.expectEqualStrings("  👩‍💻 e\u{301}\n\n 海 \u{301}\n", out.items);
    try t.expect(!r.live_active);
    try r.presentLive(std.io.null_writer, .update, .tty);
    _ = r.canvas().text(0, 2, "3", .{});
    out.clearRetainingCapacity();
    try r.presentLive(w, .{ .log = " &\x00\x1b\x9b\r\n\xff👩‍💻 " }, .plain);
    try t.expectEqualStrings(" &������👩‍💻 \n", out.items);
    try r.presentLive(w, .finish, .plain);
    try r.presentLive(w, .clear, .plain);
    out.clearRetainingCapacity();
    try r.presentLive(w, .update, .tty);
    try t.expect(out.items.len > 0);
    try t.expect(std.mem.indexOf(u8, out.items, "👩") == null);
    try t.expect(std.mem.indexOfScalar(u8, out.items, '3') != null);
}

test "sanitized log lines cross multiple buffer boundaries without truncation" {
    var out = std.ArrayList(u8).init(t.allocator);
    defer out.deinit();
    const record = ("a" ** 4050 ++ "👩🏽‍💻" ++ "e\u{301}" ++ "日本語") ** 5;
    try snapshot.writeRecord(record, out.writer());
    try t.expectEqualStrings(record, out.items);
}

test "live and host-owned inline output never reuse each other's baseline" {
    var r = try Renderer.init(t.allocator, 8, 3);
    defer r.deinit();
    var bytes: [1024]u8 = undefined;
    var output = std.io.fixedBufferStream(&bytes);
    const w = output.writer();
    _ = try r.presentInline(w);
    output.reset();
    try r.presentLive(w, .update, .tty);
    try t.expect(output.pos > 0);
    try t.expectEqual(24, (try r.presentInline(w)).glyphs);
    try t.expect(!r.live_active);
    try r.presentLive(w, .update, .tty);
    try t.expectEqual(24, (try r.present(w)).glyphs);
    try t.expect(!r.live_active);
}

test "every interrupted status operation can repaint on a fresh line" {
    var r = try Renderer.init(t.allocator, 9, 2);
    defer r.deinit();
    _ = r.canvas().text(0, 0, "Recover", .{});
    for ([_]renderer.LiveAction{ .update, .{ .log = "line" }, .finish, .clear }) |action| {
        try r.presentLive(std.io.null_writer, .update, .tty);
        r.canvas().put(8, 0, '!', .{});
        r.invalidate();
        var short: [3]u8 = undefined;
        var failed = std.io.fixedBufferStream(&short);
        try t.expectError(error.NoSpaceLeft, r.presentLive(failed.writer(), action, .tty));
        try t.expect(r.full);
        var bytes: [1024]u8 = undefined;
        var complete = std.io.fixedBufferStream(&bytes);
        try r.presentLive(complete.writer(), .update, .tty);
        try t.expect(std.mem.indexOf(u8, complete.getWritten(), "Recover") != null);
    }
}

test "live protects the wrap column on a first paint, a sparse edit and a log repaint" {
    var r = try Renderer.init(t.allocator, 5, 1);
    defer r.deinit();
    r.setMode(.mono);
    var bytes: [512]u8 = undefined;
    var out = std.io.fixedBufferStream(&bytes);
    const w = out.writer();
    const c = r.canvas();
    _ = c.text(0, 0, "abc👩‍💻", .{});
    try r.presentLive(w, .update, .tty);
    try t.expectEqualStrings(erase ++ "\r\x1b[0mabc? \x1b[0m\r", out.getWritten());
    out.reset();
    try r.presentLive(w, .update, .tty);
    try t.expectEqual(0, out.pos);
    _ = c.text(3, 0, "海", .{});
    try r.presentLive(w, .update, .tty);
    try t.expectEqualStrings("\r\x1b[3C\x1b[0m海\x1b[0m\r", out.getWritten());
    out.reset();
    _ = c.text(3, 0, "🇯🇵", .{});
    try r.presentLive(w, .update, .tty);
    try t.expectEqualStrings("\r\x1b[3C\x1b[0m? \x1b[0m\r", out.getWritten());
    out.reset();
    try r.presentLive(w, .{ .log = "🇯🇵" }, .tty);
    try t.expectEqualStrings(erase ++ "🇯🇵\r\n" ++ erase ++ "\r\x1b[0mabc? \x1b[0m\r", out.getWritten());
    out.reset();
    try r.presentLive(w, .finish, .plain);
    try t.expectEqualStrings("abc🇯🇵\n", out.getWritten());
    for ([_]bool{ true, false }) |relative| {
        out.reset();
        const stats = if (relative) try r.presentInline(w) else try r.present(w);
        try t.expectEqual(4, stats.glyphs);
        try t.expect(std.mem.indexOf(u8, out.getWritten(), "🇯🇵") != null);
        out.reset();
        try r.presentLive(w, .update, .tty);
        try t.expectEqualStrings(erase ++ "\r\x1b[0mabc? \x1b[0m\r", out.getWritten());
    }
}

test "live keeps complete glyphs where adjacent cells can absorb their spill" {
    var r = try Renderer.init(t.allocator, 4, 1);
    defer r.deinit();
    r.setMode(.mono);
    var bytes: [512]u8 = undefined;
    var out = std.io.fixedBufferStream(&bytes);
    const w = out.writer();
    _ = r.canvas().text(0, 0, "👩‍💻XY", .{});
    try r.presentLive(w, .update, .tty);
    try t.expectEqualStrings(erase ++ "\r\x1b[0m\x1b[2X👩‍💻\r\x1b[2CXY\x1b[0m\r", out.getWritten());
    out.reset();
    _ = r.canvas().text(0, 0, "👩🏻‍❤️‍💋‍👨🏾", .{});
    try r.presentLive(w, .update, .tty);
    try t.expectEqualStrings("\r\x1b[0m? \x1b[0m\r", out.getWritten());
    out.reset();
    _ = r.canvas().text(0, 0, "🇯🇵", .{});
    try r.presentLive(w, .update, .tty);
    try t.expectEqualStrings("\r\x1b[0m\x1b[2X🇯🇵\r\x1b[2CXY\x1b[0m\r", out.getWritten());

    for ([_][]const u8{ "海", "🌊", "e\u{301}", "Ω", "❤️", "कि" }) |glyph| {
        r.canvas().clear(.{});
        _ = r.canvas().text(4 - @import("unicode.zig").width(glyph), 0, glyph, .{});
        out.reset();
        try r.presentLive(w, .update, .tty);
        try t.expect(std.mem.indexOf(u8, out.getWritten(), glyph) != null);
    }
    r.canvas().clear(.{});
    _ = r.canvas().text(3, 0, "✌︎", .{});
    out.reset();
    try r.presentLive(w, .finish, .tty);
    try t.expect(std.mem.endsWith(u8, out.getWritten(), "?\x1b[0m\r\r\n"));
}

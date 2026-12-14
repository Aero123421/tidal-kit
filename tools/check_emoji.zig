//! Optional offline audit. See docs/TEXT-WIDTH.md for the pinned input
//! and invocation. No external files are needed for ordinary Zig tests.
const std = @import("std");
const ui = @import("tidal");
const uni = ui.unicode;

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    if (args.len != 2) return error.ExpectedEmojiTestPath;
    const data = try std.fs.cwd().readFileAlloc(allocator, args[1], 2 << 20);
    defer allocator.free(data);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    const hash = std.fmt.bytesToHex(digest, .lower);
    const v15 = std.mem.eql(u8, &hash, "8445f23ac8388e096be19d0262e14fceff856ff52093f2356dc89485f1a853db");
    if (!v15 and !std.mem.eql(u8, &hash, "1d8a944f88d7952f7ef7c5167fef3c67995bcae24543949710231b03a201acda"))
        return error.ExpectedOriginalEmojiTest;

    var grid = try ui.Grid.init(allocator, 2, 1);
    defer grid.deinit();
    var full: usize = 0;
    var minimal: usize = 0;
    var filtered: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, data, '\n');
    while (lines.next()) |line| {
        const sep = std.mem.indexOfScalar(u8, line, ';') orelse continue;
        const is_full = std.mem.startsWith(u8, line[sep..], "; fully-qualified");
        if (!is_full and !std.mem.startsWith(u8, line[sep..], "; minimally-qualified")) continue;
        errdefer std.debug.print("Failed on {s}\n", .{line});
        var bytes: [uni.max_glyph_bytes]u8 = undefined;
        var n: usize = 0;
        var tags: usize = 0;
        var codes = std.mem.tokenizeScalar(u8, line[0..sep], ' ');
        while (codes.next()) |code| {
            const cp = try std.fmt.parseInt(u21, code, 16);
            if (cp >= 0xe0000 and cp <= 0xe007f) tags += 1;
            if (n + 4 > bytes.len) return error.GlyphTooLong;
            n += try std.unicode.utf8Encode(cp, bytes[n..]);
        }
        const text = bytes[0..n];
        const g = uni.next(text) orelse return error.EmptySequence;
        if (tags != 0) {
            if (g.cp != '🏴' or g.len != 4 or tags != 6) return error.UnexpectedTaggedSequence;
            var rest = text[g.len..];
            while (uni.next(rest)) |tag| {
                if (tag.cp != 0xfffd or tag.len != 4) return error.UnfilteredTag;
                rest = rest[tag.len..];
            }
            filtered += 1;
            continue;
        }
        if (g.width != 2 or g.len != n or uni.previous(text) != 0) return error.SplitGlyph;
        for (1..n) |i| {
            if (uni.snap(text, i, false) != 0 or uni.snap(text, i, true) != n) return error.InteriorBoundary;
        }
        var storage: [uni.max_glyph_bytes]u8 = undefined;
        var editor = ui.widgets.Editor.init(&storage);
        var it = (try std.unicode.Utf8View.init(text)).iterator();
        while (it.nextCodepointSlice()) |part| {
            if (!editor.insert(part)) return error.InputRejected;
        }
        if (!std.mem.eql(u8, text, editor.text()) or
            !editor.handle(.{ .code = .left }) or editor.cursor != 0 or
            !editor.handle(.{ .code = .right }) or editor.cursor != n or
            !editor.handle(.{ .code = .backspace }) or editor.text().len != 0) return error.SplitEdit;
        var result: [uni.max_glyph_bytes]u8 = undefined;
        if (grid.canvas().text(0, 0, text, .{}) != 2 or ui.snapshot.copy(&grid, &result) != n or
            !std.mem.eql(u8, text, result[0..n])) return error.RoundTripFailed;
        if (is_full) full += 1 else minimal += 1;
    }
    if (full != (if (v15) @as(usize, 3652) else 3941) or
        minimal != (if (v15) @as(usize, 827) else 1029) or filtered != 3) return error.UnexpectedCounts;
    std.debug.print("Emoji {s}: {d} fully qualified and {d} minimally qualified single wide glyphs round-tripped, {d} tag flags filtered.\n", .{ if (v15) "15.0" else "17.0", full, minimal, filtered });
}

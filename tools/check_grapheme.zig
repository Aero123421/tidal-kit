//! zig run --dep grapheme -Mroot=tools/check_grapheme.zig -Mgrapheme=src/grapheme.zig -- GraphemeBreakTest.txt
const std = @import("std");
const grapheme = @import("grapheme");

fn check(line: []const u8) !void {
    var bytes: [1024]u8 = undefined;
    var n: usize = 0;
    var start: usize = 0;
    var tokens = std.mem.tokenizeAny(u8, line, " \t\r");
    while (tokens.next()) |token| {
        if (std.mem.eql(u8, token, "×")) continue;
        if (std.mem.eql(u8, token, "÷")) {
            if (n == 0) continue;
            // The following cluster is not encoded yet. Verify the reverse
            // step now and check forward steps against the whole line below.
            if (grapheme.previous(bytes[0..n]) != start) return error.WrongPrevious;
            start = n;
        } else {
            if (n + 4 > bytes.len) return error.LongTest;
            n += try std.unicode.utf8Encode(try std.fmt.parseInt(u21, token, 16), bytes[n..]);
        }
    }
    const text = bytes[0..n];
    if (start != n or n == 0) return error.MissingBoundary;
    while (start != 0) {
        const end = start;
        start = grapheme.previous(text[0..end]);
        if (grapheme.next(text[start..]) != end - start) return error.WrongNext;
        for (start..end) |i| {
            if (grapheme.snap(text, i, false) != start or
                grapheme.snap(text, i, true) != (if (i == start) start else end)) return error.WrongSnap;
        }
    }
    if (grapheme.snap(text, n, false) != n or grapheme.snap(text, n, true) != n) return error.WrongEnd;
}

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    if (args.len != 2) return error.ExpectedGraphemeBreakTestPath;
    const data = try std.fs.cwd().readFileAlloc(allocator, args[1], 1 << 20);
    defer allocator.free(data);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    if (!std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), "e2d134d2c52919bace503ebb6a551c1855fe1a1faec18478c78fff254a1793ec"))
        return error.ExpectedOriginalGraphemeBreakTest17;
    var passed: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, data, '\n');
    while (lines.next()) |line| {
        const test_case = std.mem.trim(u8, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len], " \t\r");
        if (test_case.len == 0) continue;
        errdefer std.debug.print("Failed: {s}\n", .{line});
        try check(test_case);
        passed += 1;
    }
    if (passed != 766) return error.UnexpectedCount;
    std.debug.print("Unicode 17.0: {d} grapheme cases passed forward, backward and at every byte offset.\n", .{passed});
}

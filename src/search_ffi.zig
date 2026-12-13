//! Allocation-free Unicode search for host-owned records. Keep one packed
//! byte column and its offsets across queries. A result is a row number,
//! so callers can render just a visible slice of their own model.
const std = @import("std");
const LineQuery = @import("casefold.zig").LineQuery;
const max_data = 64 << 20;
const max_rows = 1 << 20;
const failed = std.math.maxInt(u32);

fn bytes(raw: ?[*]const u8, len: u32) ?[]const u8 {
    if (len == 0) return "";
    if (len > max_data) return null;
    return (raw orelse return null)[0..len];
}

fn query(raw: ?[*]const u8, len: u32) ?LineQuery {
    if (len > LineQuery.capacity) return null;
    const text = bytes(raw, len) orelse return null;
    if (!std.unicode.utf8ValidateSlice(text)) return null;
    return LineQuery.init(text);
}

export fn tidal_find(label: ?[*]const u8, len: u32, needle: ?[*]const u8, n: u32, out: ?*[2]u32) u32 {
    const dest = out orelse return failed;
    const row = bytes(label, len) orelse return failed;
    const q = query(needle, n) orelse return failed;
    const hit = q.find(row) orelse return 0;
    dest.* = .{ @intCast(hit.start), @intCast(hit.end) };
    return 1;
}

export fn tidal_filter(data: ?[*]const u8, len: u32, offsets: ?[*]const u32, count: u32, needle: ?[*]const u8, n: u32, indices: ?[*]u32, capacity: u32) u32 {
    if (count > max_rows or (capacity > 0 and indices == null)) return failed;
    const text = bytes(data, len) orelse return failed;
    const starts = (offsets orelse return failed)[0 .. count + 1];
    const q = query(needle, n) orelse return failed;
    // Check the entire index before exposing even a partial result.
    if (starts[0] != 0 or starts[count] != len) return failed;
    for (starts[0..count], starts[1..]) |a, b| if (a > b) return failed;
    if (n == 0) {
        for (0..@min(count, capacity)) |i| indices.?[i] = @intCast(i);
        return count;
    }

    var found: u32 = 0;
    for (starts[0..count], starts[1..], 0..) |a, b, i| {
        // The short-label algorithm is faster for small identifiers.
        // Bound the label and query length to keep repeated prefixes cheap.
        const row = text[a..b];
        const match = if (row.len <= 128 and n <= 16) q.base.indexOf(row) else q.indexOf(row);
        if (match == null) continue;
        if (found < capacity) indices.?[found] = @intCast(i);
        found += 1;
    }
    return found;
}

test "portable search returns original byte ranges and stable bounded indices" {
    const t = std.testing;
    var hit = [_]u32{99} ** 2;
    const samples = "海Kſ\x00KS\nß\xffks";
    const ends = [_]u32{ 0, 8, 8, 12, 14, samples.len };
    try t.expectEqual(1, tidal_find(samples, 8, "ks", 2, &hit));
    try t.expectEqual([_]u32{ 3, 8 }, hit);
    try t.expectEqual(0, tidal_find("ß", 2, "ss", 2, &hit));
    try t.expectEqual([_]u32{ 3, 8 }, hit);
    var out = [_]u32{99} ** 5;
    try t.expectEqual(3, tidal_filter(samples, samples.len, &ends, 5, "ks", 2, &out, 2));
    try t.expectEqual([_]u32{ 0, 2, 99, 99, 99 }, out);
    try t.expectEqual(3, tidal_filter(samples, samples.len, &ends, 5, "ks", 2, null, 0));
    try t.expectEqual(3, tidal_filter(samples, samples.len, &ends, 5, "ks", 2, &out, 5));
    try t.expectEqual([_]u32{ 0, 2, 4, 99, 99 }, out);
    try t.expectEqual(5, tidal_filter(samples, samples.len, &ends, 5, null, 0, &out, 5));
    try t.expectEqual([_]u32{ 0, 1, 2, 3, 4 }, out);
    try t.expectEqual(0, tidal_filter(null, 0, &.{0}, 0, null, 0, null, 0));
    try t.expectEqual(1, tidal_find(null, 0, null, 0, &hit));
    try t.expectEqual([_]u32{ 0, 0 }, hit);
}

test "invalid record boundaries, sizes and malformed queries never write partial results" {
    const t = std.testing;
    var out = [_]u32{99} ** 3;
    for ([_][4]u32{ .{ 1, 1, 2, 3 }, .{ 0, 1, 2, 2 }, .{ 0, 2, 1, 3 }, .{ 0, 1, 4, 3 } }) |bad|
        try t.expectEqual(failed, tidal_filter("abc", 3, &bad, 3, "a", 1, &out, 3));
    try t.expectEqual(failed, tidal_filter("abc", 3, null, 3, "a", 1, &out, 3));
    try t.expectEqual(failed, tidal_filter(null, 1, &.{ 0, 1 }, 1, null, 0, &out, 3));
    try t.expectEqual(failed, tidal_filter("a", 1, &.{ 0, 1 }, 1, "a", 1, null, 1));
    try t.expectEqual(failed, tidal_filter("a", 1, &.{ 0, 1 }, 1, "\xff", 1, &out, 3));
    try t.expectEqual(failed, tidal_filter(null, 0, &.{0}, max_rows + 1, null, 0, &out, 3));
    try t.expectEqual(failed, tidal_find("a", max_data + 1, "a", 1, out[0..2]));
    try t.expectEqual(failed, tidal_find("a", 1, "a", 513, out[0..2]));
    try t.expectEqual(failed, tidal_find("a", 1, null, 1, out[0..2]));
    try t.expectEqual(failed, tidal_find("a", 1, "a", 1, null));
    try t.expectEqual([_]u32{ 99, 99, 99 }, out);
}

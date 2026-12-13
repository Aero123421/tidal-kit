const std = @import("std");
const search = @import("tidal").search;

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    const data = @embedFile("labels");
    const count = comptime blk: {
        @setEvalBranchQuota(data.len * 8);
        var n: usize = 1;
        for (data) |b| n += @intFromBool(b == 0x1e);
        break :blk n;
    };
    var labels: [count][]const u8 = undefined;
    var iter = std.mem.splitScalar(u8, data, 0x1e);
    for (&labels) |*label| label.* = iter.next().?;
    var queries = std.mem.splitScalar(u8, @embedFile("queries"), 0x1e);
    while (queries.next()) |query| {
        // LineQuery also accepts larger strings, so use Pattern for the
        // same bounded-query contract as the portable ABI.
        if (query.len > 512) {
            try std.testing.expectError(error.QueryTooLong, search.Pattern.init(query));
            try out.writeAll("limit\n");
            continue;
        }
        _ = try search.Pattern.init(query);
        const q = search.LineQuery.init(query);
        var rows: [count]usize = undefined;
        const total = try q.filterFrom(&labels, 0, &rows);
        for (0..count + 1) |start| {
            var suffix: [count]usize = undefined;
            const n = try q.filterFrom(&labels, start, &suffix);
            var before: usize = 0;
            while (before < total and rows[before] < start) before += 1;
            try std.testing.expectEqualSlices(usize, rows[before..total], suffix[0..n]);
        }
        for (rows[0..total]) |i| {
            const hit = q.find(labels[i]).?;
            try out.print("{d}:{d}:{d} ", .{ i, hit.start, hit.end });
        }
        try out.writeByte('\n');
    }
}

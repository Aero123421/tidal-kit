const std = @import("std");
const search = @import("tidal").search;

pub fn main() !void {
    const out = std.io.getStdOut().writer();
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
        var labels = std.mem.splitScalar(u8, @embedFile("labels"), 0x1e);
        var i: usize = 0;
        while (labels.next()) |label| : (i += 1) {
            if (q.find(label)) |hit| try out.print("{d}:{d}:{d} ", .{ i, hit.start, hit.end });
        }
        try out.writeByte('\n');
    }
}

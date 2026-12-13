//! Find visible text, even when SGR controls split the query. Short rows
//! are measured again only when visible. Cache the first match on long
//! rows so repeated redraws do not search megabytes of off-screen text.
const std = @import("std");
const ui = @import("tidal");
const Allocator = std.mem.Allocator;
const Text = []const u8;
const Hits = @This();
pub const capacity = 512;
const long = 512;

pub const Term = struct {
    bytes: [capacity]u8 = undefined,
    len: usize = 0,

    pub fn init(text: Text) Term {
        var term = Term{ .len = text.len };
        @memcpy(term.bytes[0..text.len], text);
        return term;
    }

    pub fn value(term: *const Term) Text {
        return term.bytes[0..term.len];
    }
};

const Cached = struct { row: usize, range: ui.ansi.Match };

marks: ui.data.Marks,
pattern: ui.ansi.Query,
cache: std.ArrayListUnmanaged(Cached) = .{},

/// One bit per source row plus checkpoints. At most one extra cache entry
/// per 512 input bytes. The request can be superseded while scanning.
pub fn scan(a: Allocator, lines: *const ui.data.LineIndex, text: Text, queue: anytype) !Hits {
    const pattern = try ui.ansi.Query.init(text);
    var self = Hits{ .marks = try ui.data.Marks.init(a, lines.len), .pattern = pattern };
    errdefer self.deinit();
    var it = lines.iterator(0);
    var i: usize = 0;
    while (it.next()) |line| : (i += 1) {
        if (queue.superseded()) return error.Cancelled;
        const hit = ui.ansi.find(line, &self.pattern, 4) orelse continue;
        try self.marks.set(i);
        if (line.len >= long) try self.cache.append(a, .{ .row = i, .range = hit });
    }
    return self;
}

pub fn deinit(self: *Hits) void {
    self.cache.deinit(self.marks.allocator);
    self.marks.deinit();
    self.* = undefined;
}

pub fn range(self: *const Hits, row: usize, line: Text) ?ui.ansi.Match {
    if (!self.marks.has(row)) return null;
    if (line.len < long) return ui.ansi.find(line, &self.pattern, 4);
    var lo: usize = 0;
    var hi = self.cache.items.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const item = self.cache.items[mid];
        if (item.row == row) return item.range;
        if (item.row < row) lo = mid + 1 else hi = mid;
    }
    unreachable; // all marked long rows were cached from the same document
}

test "search uses display columns, ignores OSC payloads and caches only long matching rows" {
    const t = std.testing;
    const raw = "先\tK\x1b[1mſ\n\x1b]8;;ks\x07Name\n" ++ ("ab" ** 512) ++ "KS\n" ++ ("c" ** 512) ++ "ks\n";
    var lines = try ui.data.LineIndex.init(t.allocator, raw);
    defer lines.deinit();
    var queue = ui.stream.Latest(u8){};
    var hits = try scan(t.allocator, &lines, "ks", &queue);
    defer hits.deinit();
    try t.expectEqual(3, hits.marks.count());
    try t.expectEqual(2, hits.cache.items.len);
    try t.expectEqual(4, hits.range(0, lines.line(0).?).?.start);
    try t.expectEqual(6, hits.range(0, lines.line(0).?).?.end);
    try t.expect(hits.range(1, lines.line(1).?) == null);
    try t.expectEqual(1024, hits.range(2, lines.line(2).?).?.start);
    try t.expectEqual(514, hits.range(3, lines.line(3).?).?.end);
    _ = queue.close();
    try t.expectError(error.Cancelled, scan(t.allocator, &lines, "ks", &queue));
}

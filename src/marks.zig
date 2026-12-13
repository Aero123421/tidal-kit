//! Append-only row set for a read-only dataset. Mark matching source rows
//! in ascending order. Queries are valid after every set, including gaps
//! and the unvisited tail of a partially built filter. No source data is held.
const std = @import("std");
const Marks = @This();
const Block = struct {
    before: usize,
    words: [4]u64 = @splat(0),
};
const rows_per_block = 256;

allocator: std.mem.Allocator,
blocks: []Block,
/// Number of source rows, independent of how many have been marked.
len: usize,
total: usize = 0,
/// One past the last mark. Blocks beyond it need no initialization.
end: usize = 0,

fn blockCount(len: usize) usize {
    return len / rows_per_block + @as(usize, @intFromBool(len % rows_per_block != 0));
}

/// Reserve one block per 256 rows. No subsequent operation allocates.
pub fn init(allocator: std.mem.Allocator, len: usize) !Marks {
    return .{ .allocator = allocator, .blocks = try allocator.alloc(Block, blockCount(len)), .len = len };
}

pub fn deinit(self: *Marks) void {
    self.allocator.free(self.blocks);
    self.* = undefined;
}

pub fn count(self: *const Marks) usize {
    return self.total;
}

fn mask(index: usize) u64 {
    return @as(u64, 1) << @as(u6, @truncate(index));
}

/// Return false outside the source or past the last mark.
pub fn has(self: *const Marks, index: usize) bool {
    if (index >= self.end) return false;
    const block = &self.blocks[index / rows_per_block];
    return block.words[(index % rows_per_block) / 64] & mask(index) != 0;
}

/// Indices must be distinct and strictly increasing. Errors leave the set
/// unchanged. Each block receives its prefix exactly once, gaps included.
pub fn set(self: *Marks, index: usize) error{ IndexOutOfBounds, NotIncreasing }!void {
    if (index >= self.len) return error.IndexOutOfBounds;
    if (index < self.end) return error.NotIncreasing;
    const b = index / rows_per_block;
    const first = blockCount(self.end);
    if (first <= b) @memset(self.blocks[first .. b + 1], .{ .before = self.total });
    self.blocks[b].words[(index % rows_per_block) / 64] |= mask(index);
    self.total += 1;
    self.end = index + 1;
}

/// Count marks in [0, end), clamping end to the source. At most four
/// population counts, even when construction stopped before the final block.
pub fn rank(self: *const Marks, end: usize) usize {
    if (end >= self.end) return self.total;
    const block = &self.blocks[end / rows_per_block];
    const word = (end % rows_per_block) / 64;
    var n = block.before;
    for (block.words[0..word]) |bits| n += @popCount(bits);
    return n + @popCount(block.words[word] & (mask(end) - 1));
}

/// Source row of the zero-based n-th mark, or null if it does not exist.
pub fn select(self: *const Marks, n: usize) ?usize {
    if (n >= self.total) return null;
    if (self.total == self.end) return n;
    // Last prefix <= n. Several empty blocks may have equal prefixes.
    var lo: usize = 0;
    var hi = blockCount(self.end);
    while (lo + 1 < hi) {
        const mid = lo + (hi - lo) / 2;
        if (self.blocks[mid].before <= n) lo = mid else hi = mid;
    }
    const block = &self.blocks[lo];
    var skip = n - block.before;
    for (block.words, 0..) |word, i| {
        const size = @popCount(word);
        if (skip < size) {
            var bits = word;
            while (skip != 0) : (skip -= 1) bits &= bits - 1;
            return lo * rows_per_block + i * 64 + @ctz(bits);
        }
        skip -= size;
    }
    unreachable;
}

const t = std.testing;
const max_index = std.math.maxInt(usize);

test "marks reject out of range, duplicate and reversed indices without mutation" {
    var m = try init(t.allocator, 257);
    defer m.deinit();
    try t.expect(m.count() == 0 and m.rank(max_index) == 0 and m.select(0) == null);
    try m.set(64);
    try t.expectError(error.NotIncreasing, m.set(64));
    try t.expectError(error.NotIncreasing, m.set(63));
    try t.expectError(error.IndexOutOfBounds, m.set(257));
    try t.expectError(error.IndexOutOfBounds, m.set(max_index));
    try t.expect(m.count() == 1 and m.rank(64) == 0 and m.rank(65) == 1 and m.select(0) == 64);
    try m.set(256);
    try t.expect(m.rank(256) == 1 and m.has(256) and m.count() == 2);
    try t.expect(m.rank(max_index) == 2 and m.select(2) == null and !m.has(max_index));
}

test "sparse marks skip repeated prefixes and answer queries during construction" {
    const rows = [_]usize{ 1024, 1087, 1088, 1151, 1152, 1215, 1216, 1279, 1280, 8191, 12345 };
    var m = try init(t.allocator, 16000);
    defer m.deinit();
    for (rows, 0..) |row, i| {
        try m.set(row);
        var n: usize = 0;
        for (0..m.len) |pos| {
            try t.expectEqual(n, m.rank(pos));
            const marked = n <= i and rows[n] == pos;
            try t.expectEqual(marked, m.has(pos));
            if (marked) {
                try t.expectEqual(pos, m.select(n).?);
                n += 1;
            }
        }
        try t.expectEqual(i + 1, n);
        try t.expect(m.rank(m.len) == n and m.count() == n and m.select(n) == null);
    }
}

test "dense and randomized marks match the ordered source indices" {
    var random = std.Random.DefaultPrng.init(1234);
    const rng = random.random();
    for ([_]usize{ 0, 1, 63, 64, 65, 255, 256, 257, 4096, 4097 }) |len| {
        for ([_]u8{ 0, 1, 127, 254, 255 }) |threshold| {
            var m = try init(t.allocator, len);
            defer m.deinit();
            var expected: [4097]bool = undefined;
            for (expected[0..len], 0..) |*marked, i| {
                marked.* = rng.uintLessThan(u8, 255) < threshold;
                if (marked.*) try m.set(i);
            }
            var n: usize = 0;
            for (expected[0..len], 0..) |marked, i| {
                try t.expectEqual(marked, m.has(i));
                try t.expectEqual(n, m.rank(i));
                if (marked) {
                    try t.expectEqual(i, m.select(n).?);
                    n += 1;
                }
            }
            try t.expect(!m.has(len) and m.select(n) == null and m.select(max_index) == null);
            try t.expectEqual(n, m.rank(max_index));
            try t.expectEqual(n, m.count());
        }
    }
}

test "mark storage is bounded, rounds safely and handles allocation failures" {
    var none = std.heap.FixedBufferAllocator.init(&.{});
    var empty = try init(none.allocator(), 0);
    defer empty.deinit();
    try t.expectError(error.IndexOutOfBounds, empty.set(0));
    try t.expectError(error.OutOfMemory, init(none.allocator(), 1));
    try t.expectError(error.OutOfMemory, init(none.allocator(), max_index));
    try t.expectEqual(max_index / rows_per_block + 1, blockCount(max_index));
    try t.expect(@sizeOf(Block) <= 40);
}

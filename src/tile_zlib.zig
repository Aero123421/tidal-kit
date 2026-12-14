//! Output-only RFC 1950 stream for RGB tiles and PNGs. A fixed-code DEFLATE
//! block keeps work bounded. At most one probe per tile pixel, four per PNG pixel.
//! No heap allocation or dependency on the system's libz. The encoder is
//! deliberately optional. It returns null before any terminal I/O if the
//! staging buffer fills or if raw RGB would cost almost the same.
const std = @import("std");

const Bits = struct {
    buf: []u8,
    pos: usize = 2, // two-byte zlib header
    used: u6 = 0,
    pending: u64 = 0,

    // Callers reserve enough space for the fixed Huffman header and the
    // final word. Fall back to raw data if savings would be less than 1/16.
    fn init(dest: []u8, len: usize) Bits {
        const buf = dest[0..@min(dest.len, len - len / 16)];
        buf[0..2].* = .{ 0x78, 0x01 }; // 32 KiB window, no dictionary
        return .{ .buf = buf, .pending = 0b011, .used = 3 }; // BFINAL and fixed codes
    }

    fn finish(bits: *Bits, checksum: u32) ?[]const u8 {
        if (!bits.put(0, 7)) return null; // end of block, zero-padded to a byte
        const end = bits.pos + @as(usize, @intFromBool(bits.used != 0));
        std.mem.writeInt(u32, bits.buf[end..][0..4], checksum, .big);
        return bits.buf[0 .. end + 4];
    }

    // DEFLATE packs fields low bit first. A call appends <= 31 bits, leaving
    // < 8 pending. Reserve eight bytes for the word store including the
    // partial last byte and space for the checksum.
    inline fn put(b: *Bits, bits: u32, n: u6) bool {
        if (b.pos + 8 > b.buf.len) return false;
        const word = b.pending | (@as(u64, bits) << b.used);
        std.mem.writeInt(u64, b.buf[b.pos..][0..8], word, .little);
        const size = b.used + n;
        b.pos += size / 8;
        b.used = size % 8;
        b.pending = word >> (size & 0b111000);
        return true;
    }

    // RFC 1951 section 3.2.6. Literal codes have 8 or 9 bits. Emit one
    // complete RGB triplet in a single store.
    inline fn pixel(b: *Bits, rgb: *const [3]u8) bool {
        var bits: u32 = 0;
        var n: u5 = 0;
        for (rgb) |v| {
            const symbol = literals[v];
            bits |= @as(u32, symbol.bits) << n;
            n += symbol.n;
        }
        return b.put(bits, n);
    }

    // All lengths are multiples of three. The largest length code occupies
    // 8+5 bits. A distance occupies at most 5+13 bits.
    inline fn match(b: *Bits, len: usize, distance: u16) bool {
        const run = lengths[len / 3 - 1];
        const d = distance - 1;
        const extra: u4 = @intCast(14 -| @clz(d));
        const code: u5 = @intCast((@as(u16, extra) << 1) + (d >> extra));
        const low = d & ((@as(u16, 1) << extra) - 1);
        const dist = @as(u32, @bitReverse(code)) | (@as(u32, low) << 5);
        return b.put(run.bits | (dist << run.n), @as(u6, run.n) + 5 + extra);
    }
};

const Symbol = struct { bits: u16, n: u5 };
const literals = blk: {
    var table: [256]Symbol = undefined;
    for (0..256) |v| {
        table[v] = if (v < 144)
            .{ .bits = @bitReverse(@as(u8, @intCast(48 + v))), .n = 8 }
        else
            .{ .bits = @bitReverse(@as(u9, @intCast(400 + v - 144))), .n = 9 };
    }
    break :blk table;
};
const lengths = blk: {
    var table: [86]Symbol = undefined;
    for (0..table.len) |i| {
        const v: u8 = i * 3; // length minus 3
        const extra: u3 = if (v == 255) 0 else @intCast(5 -| @clz(v));
        const code: u16 = if (v == 255) 285 else 257 + (@as(u16, extra) << 2) + (v >> extra);
        const n: u4 = if (code < 280) 7 else 8;
        const huff: u16 = if (code < 280)
            @bitReverse(@as(u7, @intCast(code - 256)))
        else
            @bitReverse(@as(u8, @intCast(192 + code - 280)));
        const low = v & ((@as(u8, 1) << extra) - 1);
        table[i] = .{ .bits = huff | (@as(u16, low) << n), .n = @as(u5, n) + extra };
    }
    break :blk table;
};

inline fn key(bytes: []const u8) u32 {
    return std.mem.readInt(u32, bytes[0..4], .little);
}

// Photographs and dithered backgrounds are often poor candidates. Sample
// horizontally and across scanlines before building a hash table. A miss
// only changes bandwidth, never the pixels on the wire.
fn promising(source: []const u8, stride: usize, width: usize, len: usize) bool {
    if (len < 2048 or width < 9) return true;
    const step = (len / 3 - 2) / 64 * 3;
    var hits: usize = 0;
    for (0..64) |j| {
        const offset = j * step;
        const pos = offset / width * stride + @min(width - 9, offset % width);
        const value = key(source[pos..]);
        if (value == key(source[pos + 3 ..]) or
            (pos >= stride and value == key(source[pos - stride ..])))
        {
            hits += 1;
            if (hits >= 3) return true;
        }
    }
    return false;
}

fn common(a: []const u8, b: []const u8) usize {
    // The first four bytes were already checked. At most 258 bytes are
    // consumed by a single DEFLATE length/distance pair.
    const limit = @min(a.len, b.len, 258);
    var i: usize = 4;
    while (i + 8 <= limit) : (i += 8) {
        const x = std.mem.readInt(u64, a[i..][0..8], .little) ^ std.mem.readInt(u64, b[i..][0..8], .little);
        if (x != 0) return i + @ctz(x) / 8;
    }
    while (i < limit and a[i] == b[i]) i += 1;
    return i;
}

/// Source and destination must be disjoint. The returned stream borrows
/// destination. One encode call consumes at most an 8 KiB match table.
pub fn encode(source: []const u8, stride: usize, dest: []u8) ?[]const u8 {
    return encodeImpl(false, source, stride, source.len, 1, dest);
}

/// Read each tile row directly from an image, with no intermediate copy.
/// Source starts at the first RGB triplet in the tile.
pub fn encodeRows(source: []const u8, stride: usize, width: usize, rows: usize, dest: []u8) ?[]const u8 {
    if (rows == 0 or width == 0 or width > stride or width > source.len or
        rows - 1 > (source.len - width) / stride) return null;
    return encodeImpl(true, source, stride, width, rows, dest);
}

fn encodeImpl(comptime split: bool, source: []const u8, stride: usize, width: usize, rows: usize, dest: []u8) ?[]const u8 {
    const len = width * rows;
    if (len < 96 or width % 3 != 0 or dest.len < 12 or !promising(source, stride, width, len)) return null;
    var bits = Bits.init(dest, len);
    var index: [4096]u16 = @splat(0);
    var checksum = std.hash.Adler32.init();
    for (0..rows) |row| {
        const line = source[row * stride ..][0..width];
        var x: usize = 0;
        while (x < width) {
            if (x + 6 <= width) {
                const i = row * width + x;
                const word = key(line[x..]);
                const slot = (word *% 0x9e3779b1) >> 20;
                const offset: u16 = @truncate(i);
                const distance = offset -% index[slot];
                index[slot] = offset;
                // Offsets refer to the logical packed tile, not its parent
                // image. Recheck wrapped entries and stop at both row ends.
                if (distance > 0 and distance <= 32768 and distance <= i) {
                    const prev = i - distance;
                    const previous = if (split) source[prev / width * stride ..][0..width][prev % width ..] else source[prev..];
                    if (previous.len >= 6 and key(previous) == word) {
                        const run = common(line[x..], previous) / 3 * 3;
                        if (run >= 6) {
                            if (!bits.match(run, distance)) return null;
                            x += run;
                            continue;
                        }
                    }
                }
            }
            if (!bits.pixel(line[x..][0..3])) return null;
            x += 3;
        }
        checksum.update(line);
    }
    return bits.finish(checksum.final());
}

/// PNG rows have a one-byte prefix. For a chart with many colors, the
/// difference from the preceding row (filter Up) can be far more repetitive
/// than the colors themselves. Keep the first result and use only *unused*
/// output space for a second candidate and its small ring of filtered rows.
pub fn encodePngRows(source: []const u8, stride: usize, dest: []u8) ?[]const u8 {
    if (stride == 0 or stride % 3 != 0 or stride > 8192 * 3 or source.len % stride != 0 or
        source.len < 96 or dest.len < 12) return null;
    const plain = if (promising(source, stride, stride, source.len))
        pngStream(source, stride, dest, &.{})
    else
        null;
    const used = if (plain) |bytes| bytes.len else 0;
    const spare = dest[used..];
    if (source.len < 4096 or spare.len < 4 * stride or
        (used != 0 and used <= source.len / 6) or !upPromising(source, stride)) return plain;

    // Retain at most a DEFLATE window plus the current row. A shorter
    // history only affects compression. Both attempts use the same stack.
    const rows = @min(32768 / stride + 1, spare.len / (2 * stride));
    const at = spare.len - rows * stride;
    const limit = if (used != 0) @min(at, used) else at;
    const better = pngStream(source, stride, spare[0..limit], spare[at..]) orelse return plain;
    if (used != 0) @memcpy(dest[0..better.len], better);
    return dest[0..better.len];
}

// Sample consecutive horizontal pixels and compare the two vertical deltas.
// Skip flat colors which already compress well, and uncorrelated noise.
fn upPromising(source: []const u8, stride: usize) bool {
    if (stride < 6 or source.len < stride * 2) return false;
    const step = (source.len - stride) / 128 / 3 * 3;
    var hits: usize = 0;
    for (0..128) |i| {
        const at = i * step;
        const pos = at - at % stride + @min(at % stride, stride - 6);
        const a = source[pos..][0..6];
        const b = source[pos + stride ..][0..6];
        if (std.mem.eql(u8, a[0..3], a[3..]) or std.mem.eql(u8, a[0..3], b[0..3])) continue;
        for (0..3) |j| {
            if (b[j] -% a[j] != b[j + 3] -% a[j + 3]) break;
        } else {
            hits += 1;
            if (hits >= 2) return true;
        }
    }
    return false;
}

fn pngHash(pair: *const [6]u8) usize {
    const tail: u32 = std.mem.readInt(u16, pair[4..], .little);
    return ((key(pair) ^ (tail *% 0x165667b1)) *% 0x9e3779b1) >> 20;
}

// A PNG match stays inside both its source and destination scanline.
// Offsets in the 16 KiB index refer to unfiltered RGB positions modulo
// 65536. Always compare bytes again, including after a counter wrap.
const PngMatcher = struct {
    source: []const u8,
    stride: usize,
    ring: []u8,
    capacity: usize,
    index: [4096][2]u16 = @splat(.{ 0, 0 }),

    const Run = struct { len: usize = 0, distance: u16 = 0 };

    fn prepare(self: *const PngMatcher, row: usize) []const u8 {
        const start = row * self.stride;
        const raw = self.source[start..][0..self.stride];
        if (self.capacity == 0) return raw;
        const buf = self.ring[(row % self.capacity) * self.stride ..][0..self.stride];
        if (row == 0) {
            @memcpy(buf, raw);
        } else {
            const above = self.source[start - self.stride ..][0..self.stride];
            for (buf, raw, above) |*v, here, prev| v.* = here -% prev;
        }
        return buf;
    }

    fn find(self: *PngMatcher, line: []const u8, row: usize, x: usize) ?Run {
        if (x + 6 > line.len) return null;
        const i = row * self.stride + x;
        const slot = pngHash(line[x..][0..6]);
        const offset: u16 = @truncate(i);
        const recent = self.index[slot];
        self.index[slot] = .{ offset, recent[0] };
        var best = Run{};

        // Look left for runs of color, at the two most recent occurrences
        // of this color pair, and directly above for repeated rows.
        for ([_]u16{ 3, offset -% recent[0], offset -% recent[1], @intCast(self.stride) }) |distance| {
            if (distance == 0 or distance > 32768 or distance > i) continue;
            const prev = i - distance;
            const prior = prev / self.stride;
            // Every skipped row inserts one filter byte into the distance.
            const gap = row - prior;
            if (gap > 32768 - distance or (self.capacity != 0 and gap >= self.capacity)) continue;
            const data = if (self.capacity == 0)
                self.source[prior * self.stride ..]
            else
                self.ring[(prior % self.capacity) * self.stride ..];
            const span = data[0..self.stride][prev % self.stride ..];
            if (span.len <= best.len or span.len < 6 or key(span) != key(line[x..])) continue;
            const n = common(line[x..], span) / 3 * 3;
            if (n > best.len) {
                best = .{ .len = n, .distance = @intCast(distance + gap) };
                if (n == 258 or x + n == line.len) break;
            }
        }
        // A distant match for just one pixel can cost more than the literals.
        if (best.len == 0 or (best.len == 3 and best.distance >= 8192)) return null;
        // Remember color boundaries as well as the start of unfiltered runs.
        if (self.capacity == 0 and x + best.len < line.len) {
            const tail = pngHash(line[x + best.len - 3 ..][0..6]);
            if (tail != slot) self.index[tail] = .{ @truncate(i + best.len - 3), self.index[tail][0] };
        }
        return best;
    }
};

fn pngStream(source: []const u8, stride: usize, dest: []u8, ring: []u8) ?[]const u8 {
    if (dest.len < 12) return null;
    var bits = Bits.init(dest, source.len);
    var matcher = PngMatcher{ .source = source, .stride = stride, .ring = ring, .capacity = ring.len / stride };
    var checksum = std.hash.Adler32.init();
    for (0..source.len / stride) |row| {
        const line = matcher.prepare(row);
        const filter: u8 = if (ring.len != 0 and row != 0) 2 else 0;
        if (!bits.put(literals[filter].bits, literals[filter].n)) return null;
        checksum.update(&.{filter});
        var x: usize = 0;
        while (x < stride) {
            if (matcher.find(line, row, x)) |run| {
                if (!bits.match(run.len, run.distance)) return null;
                x += run.len;
                continue;
            }
            if (x >= 3 and std.mem.eql(u8, line[x - 3 ..][0..3], line[x..][0..3])) {
                if (!bits.match(3, 3)) return null;
            } else if (!bits.pixel(line[x..][0..3])) return null;
            x += 3;
        }
        checksum.update(line);
    }
    return bits.finish(checksum.final());
}

const testing = std.testing;
fn verify(input: []const u8, encoded: []const u8) !void {
    const out = try testing.allocator.alloc(u8, input.len);
    defer testing.allocator.free(out);
    var dst = std.io.fixedBufferStream(out);
    var src = std.io.fixedBufferStream(encoded);
    try std.compress.zlib.decompress(src.reader(), dst.writer());
    try testing.expectEqual(encoded.len, src.pos);
    try testing.expectEqualSlices(u8, input, dst.getWritten());
}

test "tile zlib lengths, distances, literal boundaries and 16-bit wrap" {
    const alloc = testing.allocator;
    const source = try alloc.alloc(u8, 72_007 * 3);
    defer alloc.free(source);
    const dest = try alloc.alloc(u8, source.len);
    defer alloc.free(dest);
    for (source, 0..) |*v, i| v.* = @truncate(i / 9);
    const zipped = encode(source, 3 * 72, dest).?;
    try testing.expect(zipped.len < source.len / 10);
    try verify(source, zipped);

    var prng = std.Random.DefaultPrng.init(1102);
    for (0..29) |group| {
        // Distance close to the start of each code's range.
        const extra = group / 2 -| 1;
        const span = ((group - 2 * extra) << @intCast(extra)) + 1;
        const n = (span + 2) / 3 * 3;
        const block = @max(n, 192);
        const len = block * 5;
        prng.random().bytes(source[0..n]);
        for (n..len) |i| source[i] = source[i - n];
        // Vary actual run lengths inside otherwise repeating rows.
        for (0..len / 270) |i| source[i * 270 + ((i * 3) % 258)] ^= 1;
        try verify(source[0..len], encode(source[0..len], n, dest).?);
    }
}
test "tile zlib falls back for noise and small buffers without writing past staging area" {
    var source: [64 * 48 * 3]u8 = undefined;
    var dest: [source.len]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(71);
    prng.random().bytes(&source);
    try testing.expectEqual(null, encode(&source, 64 * 3, &dest));
    @memset(&source, 233);
    for (0..200) |limit| {
        @memset(&dest, 0x7a);
        if (encode(&source, 64 * 3, dest[0..limit])) |encoded| try verify(&source, encoded);
        try testing.expect(std.mem.allEqual(u8, dest[limit..], 0x7a));
    }
}

test "strided rows preserve the packed bytes across wrapping entries and padding" {
    const width = 197 * 3;
    const stride = 241 * 3;
    const rows = 273;
    const alloc = testing.allocator;
    const source = try alloc.alloc(u8, stride * (rows - 1) + width);
    defer alloc.free(source);
    const expected = try alloc.alloc(u8, width * rows);
    defer alloc.free(expected);
    const dest = try alloc.alloc(u8, expected.len / 2);
    defer alloc.free(dest);
    var prng = std.Random.DefaultPrng.init(23);
    prng.random().bytes(source);
    for (0..rows) |i| {
        const line = source[i * stride ..][0..width];
        for (line[0 .. width - 21], 0..) |*v, j| v.* = @truncate((j + i % 6) / 87);
        @memcpy(expected[i * width ..][0..width], line);
    }
    const wire = encodeRows(source, stride, width, rows, dest).?;
    try verify(expected, wire);
    try testing.expectEqual(null, encodeRows(source, stride, width, rows, dest[0..100]));
    try testing.expectEqual(null, encodeRows(source, stride, width, rows + 1, dest));
    try testing.expectEqual(null, encodeRows(source, stride, stride + 3, rows, dest));
}

test "PNG scanline matching crosses counters and ring boundaries without copying a prefix byte" {
    // Two 5461-pixel RGB scanlines plus two filter bytes exactly span the
    // 32 KiB DEFLATE window. Exercise offset truncation and very small rings.
    const a = testing.allocator;
    var prng = std.Random.DefaultPrng.init(677);
    for ([_]usize{ 2, 31, 256, 5461, 5462, 8192 }) |width| {
        const stride = width * 3;
        const rows = @min(8192, 140000 / stride + 2);
        const raw = try a.alloc(u8, rows * stride);
        defer a.free(raw);
        const dest = try a.alloc(u8, raw.len + 2);
        defer a.free(dest);
        const filtered = try a.alloc(u8, raw.len + rows);
        defer a.free(filtered);
        const history = try a.alloc(u8, stride * 3);
        defer a.free(history);
        prng.random().bytes(raw[0..stride]);
        for (1..rows) |row| {
            const here = raw[row * stride ..][0..stride];
            const prev = raw[(row - 1) * stride ..][0..stride];
            for (here, prev, 0..) |*v, above, i| v.* = above +% @as(u8, @intCast((row + i) % 3));
        }
        for ([_]usize{ 2, 3 }) |capacity| {
            for (0..rows) |row| {
                const dst = filtered[row * (stride + 1) ..][0 .. stride + 1];
                dst[0] = if (row == 0) 0 else 2;
                const pos = row * stride;
                for (0..stride) |i| dst[1 + i] = raw[pos + i] -% if (row == 0) 0 else raw[pos + i - stride];
            }
            @memset(dest, 0xdd);
            const data = pngStream(raw, stride, dest[1 .. dest.len - 1], history[0 .. capacity * stride]) orelse return error.MissingCompression;
            try testing.expect(dest[0] == 0xdd and dest[dest.len - 1] == 0xdd);
            try verify(filtered, data);
        }
    }
}

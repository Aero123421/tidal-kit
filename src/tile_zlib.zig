//! Output-only RFC 1950 stream for RGB tiles or PNG scanlines. A single fixed-code DEFLATE
//! block keeps work bounded: one hash probe per pixel, at most 32 KiB back.
//! No heap allocation or dependency on the system's libz. The encoder is
//! deliberately optional. It returns null before any terminal I/O if the
//! staging buffer fills or if raw RGB would cost almost the same.
const std = @import("std");

const Bits = struct {
    buf: []u8,
    pos: usize = 2, // two-byte zlib header
    used: u6 = 0,
    pending: u64 = 0,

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
    return encodeImpl(.continuous, source, stride, source.len, 1, dest);
}

/// Read each tile row directly from an image, with no intermediate copy.
/// Source starts at the first RGB triplet in the tile.
pub fn encodeRows(source: []const u8, stride: usize, width: usize, rows: usize, dest: []u8) ?[]const u8 {
    if (rows == 0 or width == 0 or width > stride or width > source.len or
        rows - 1 > (source.len - width) / stride) return null;
    return encodeImpl(.tile, source, stride, width, rows, dest);
}

/// Include a filter byte (None) before every scanline in a packed RGB image.
/// Keep the index in source coordinates so the raw image need not be copied.
pub fn encodePngRows(source: []const u8, stride: usize, dest: []u8) ?[]const u8 {
    if (stride == 0 or source.len % stride != 0 or stride > 8192 * 3) return null;
    return encodeImpl(.png, source, stride, stride, source.len / stride, dest);
}

const Framing = enum { continuous, tile, png };

fn encodeImpl(comptime framing: Framing, source: []const u8, stride: usize, width: usize, rows: usize, dest: []u8) ?[]const u8 {
    const len = width * rows;
    if (len < 96 or width % 3 != 0 or dest.len < 12 or !promising(source, stride, width, len)) return null;
    var bits = Bits{ .buf = dest[0..@min(dest.len, len - len / 16)] };
    bits.buf[0..2].* = .{ 0x78, 0x01 }; // 32 KiB window, fastest, no dictionary
    if (!bits.put(0b011, 3)) return null; // BFINAL, fixed Huffman codes
    var index: [4096]u16 = @splat(0);
    var checksum = std.hash.Adler32.init();
    for (0..rows) |row| {
        const line = source[row * stride ..][0..width];
        if (framing == .png) {
            if (!bits.put(literals[0].bits, literals[0].n)) return null;
            checksum.update("\x00");
        }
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
                    const previous = if (framing == .continuous) source[prev..] else source[prev / width * stride ..][0..width][prev % width ..];
                    if (previous.len >= 6 and key(previous) == word) {
                        const run = common(line[x..], previous) / 3 * 3;
                        // PNG inserts a byte at every crossed row boundary.
                        // A valid RGB match can now be outside the 32 KiB window.
                        const gap = if (framing == .png) row - prev / width else 0;
                        if (run >= 6 and gap <= 32768 - distance) {
                            if (!bits.match(run, distance + @as(u16, @intCast(gap)))) return null;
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
    if (!bits.put(0, 7)) return null; // end of block, zero-padded to a byte
    const end = bits.pos + @as(usize, @intFromBool(bits.used != 0));
    std.mem.writeInt(u32, bits.buf[end..][0..4], checksum.final(), .big);
    return bits.buf[0 .. end + 4];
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

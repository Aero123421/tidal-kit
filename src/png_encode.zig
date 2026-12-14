//! Streaming, non-interlaced RGB24 PNGs for local snapshots. Stored DEFLATE
//! blocks keep streaming memory independent of image size, with no allocator or libz.
//! Output is 51 bytes + (3 * width + 1) * height + 17 bytes per block.
//! encodeBuffer can also compress a complete image directly into a buffer.
//! Large outputs can exceed the thumbnail decoder's input and pixel limits.
const std = @import("std");
const Image = @import("image.zig").Image;
const Crc = std.hash.Crc32;

fn be(n: u32) [4]u8 {
    return std.mem.toBytes(std.mem.nativeToBig(u32, n));
}

fn chunk(writer: anytype, kind: *const [4]u8, data: []const u8) !void {
    var crc = Crc.init();
    crc.update(kind);
    crc.update(data);
    try writer.writeAll(&be(@intCast(data.len)));
    try writer.writeAll(kind);
    try writer.writeAll(data);
    try writer.writeAll(&be(crc.final()));
}

fn writeHeader(writer: anytype, width: usize, height: usize) !void {
    var header: [13]u8 = @splat(0);
    header[0..4].* = be(@intCast(width));
    header[4..8].* = be(@intCast(height));
    header[8] = 8; // bits per sample
    header[9] = 2; // truecolor
    try writer.writeAll("\x89PNG\r\n\x1a\n");
    try chunk(writer, "IHDR", &header);
}

/// Maximum byte count for an RGB24 image with these dimensions. This is
/// also the exact size written by the row-at-a-time Encoder.
pub fn encodedSize(width: usize, height: usize) error{InvalidImage}!usize {
    if (width == 0 or height == 0 or width > 8192 or height > 8192) return error.InvalidImage;
    const stride = width * 3 + 1;
    const rows = 65535 / stride;
    const blocks = (height + rows - 1) / rows;
    return 51 + stride * height + 17 * blocks;
}

/// Borrow a destination of at least encodedSize(w,h) bytes disjoint from
/// the image. Try bounded lossless compression, falling back to stored
/// blocks for small images and noise. No heap allocation. Filtered rows use spare output space.
pub fn encodeBuffer(dest: []u8, image: Image) ![]const u8 {
    _ = try Image.init(image.w, image.h, image.bytes);
    const size = try encodedSize(image.w, image.h);
    if (dest.len < size) return error.NoSpaceLeft;
    var stream = std.io.fixedBufferStream(dest[0..size]);
    const writer = stream.writer();
    const idat_start = 8 + 25 + 8; // signature, IHDR and IDAT length + tag
    const tail = 4 + 12; // IDAT checksum and IEND
    const zlib = @import("tile_zlib.zig");
    if (zlib.encodePngRows(image.bytes, image.w * 3, dest[idat_start .. size - tail])) |payload| {
        try writeHeader(writer, image.w, image.h);
        try writer.writeAll(&be(@intCast(payload.len)));
        const tag = stream.pos;
        try writer.writeAll("IDAT");
        std.debug.assert(stream.pos == idat_start);
        stream.pos += payload.len;
        try writer.writeAll(&be(Crc.hash(dest[tag..stream.pos])));
        try chunk(writer, "IEND", "");
    } else try encode(writer, image);
    return stream.getWritten();
}

/// Supply rows from top to bottom. Pass the same writer to every call.
/// A buffered writer is recommended for files. Discard partial output on I/O
/// failure. Finishing the image does not flush or close the caller's writer.
pub const Encoder = struct {
    stride: usize,
    remaining: usize,
    block_rows: usize = 0,
    crc: Crc = Crc.init(),
    adler: std.hash.Adler32 = std.hash.Adler32.init(),
    closed: bool = false,

    /// Write the signature and RGB header. Each axis must be 1..8192. Row
    /// streaming also supports canvases larger than a single in-memory Image.
    pub fn init(writer: anytype, width: usize, height: usize) !Encoder {
        _ = try encodedSize(width, height);
        try writeHeader(writer, width, height);
        var self = Encoder{ .stride = width * 3, .remaining = height };
        try self.beginBlock(writer, true);
        return self;
    }

    fn append(self: *Encoder, writer: anytype, bytes: []const u8) !void {
        self.crc.update(bytes);
        try writer.writeAll(bytes);
    }

    // One IDAT per stored block. Group whole filtered rows under the 16-bit
    // LEN limit. All IDATs share one zlib header and Adler-32 trailer.
    fn beginBlock(self: *Encoder, writer: anytype, first: bool) !void {
        const row = self.stride + 1;
        self.block_rows = @min(self.remaining, 65535 / row);
        const last = self.block_rows == self.remaining;
        const len: u16 = @intCast(self.block_rows * row);
        var payload: u32 = @as(u32, len) + 5;
        if (first) payload += 2;
        if (last) payload += 4;
        self.crc = Crc.init();
        try writer.writeAll(&be(payload));
        try self.append(writer, "IDAT");
        if (first) try self.append(writer, "\x78\x01");
        var header: [5]u8 = undefined;
        header[0] = @intFromBool(last); // BFINAL, BTYPE=00 and zero padding
        std.mem.writeInt(u16, header[1..3], len, .little);
        std.mem.writeInt(u16, header[3..5], ~len, .little);
        try self.append(writer, &header);
    }

    /// Borrow exactly 3 * width bytes for this call. No row data is retained.
    pub fn writeRow(self: *Encoder, writer: anytype, rgb: []const u8) !void {
        if (self.closed or self.remaining == 0) return error.InvalidState;
        if (rgb.len != self.stride) return error.InvalidRow;
        errdefer self.closed = true;
        if (self.block_rows == 0) try self.beginBlock(writer, false);
        self.adler.update("\x00"); // filter type None
        self.adler.update(rgb);
        try self.append(writer, "\x00");
        try self.append(writer, rgb);
        self.remaining -= 1;
        self.block_rows -= 1;
        if (self.remaining == 0) try self.append(writer, &be(self.adler.final()));
        if (self.block_rows == 0) try writer.writeAll(&be(self.crc.final()));
    }

    /// Write IEND after exactly the declared number of rows.
    pub fn finish(self: *Encoder, writer: anytype) !void {
        if (self.closed) return error.InvalidState;
        if (self.remaining != 0) return error.IncompleteImage;
        self.closed = true;
        try chunk(writer, "IEND", "");
    }
};

/// Write an RGB24 Image as a PNG. Validate dimensions and byte length before
/// writing anything. The input may not overlap the writer's destination.
pub fn encode(writer: anytype, image: Image) !void {
    _ = try Image.init(image.w, image.h, image.bytes);
    var stream = try Encoder.init(writer, image.w, image.h);
    var rows = std.mem.window(u8, image.bytes, stream.stride, stream.stride);
    while (rows.next()) |row| try stream.writeRow(writer, row);
    try stream.finish(writer);
}

const t = std.testing;

test "PNG encode round trips RGB, exact stored block limit and multiple IDATs" {
    const png = @import("png.zig");
    var prng = std.Random.DefaultPrng.init(17);
    // 28 pixels + filter = 85 bytes. Exactly 771 rows fit into 65535 bytes.
    for ([_][2]usize{ .{ 1, 1 }, .{ 28, 771 }, .{ 28, 772 }, .{ 8192, 7 }, .{ 1, 8192 } }) |size| {
        const w, const h = size;
        const rgb = try t.allocator.alloc(u8, w * h * 3);
        defer t.allocator.free(rgb);
        prng.random().bytes(rgb);
        var bytes = std.ArrayList(u8).init(t.allocator);
        defer bytes.deinit();
        try encode(bytes.writer(), try Image.init(w, h, rgb));
        const blocks = std.math.divCeil(usize, h, 65535 / (3 * w + 1)) catch unreachable;
        try t.expectEqual(51 + rgb.len + h + 17 * blocks, bytes.items.len);
        var decoded = try png.decodeDetailed(t.allocator, bytes.items, .{ .max_width = w, .max_height = h });
        defer decoded.deinit(t.allocator);
        try t.expectEqual(w, decoded.width);
        try t.expectEqual(h, decoded.height);
        try t.expectEqualSlices(u8, rgb, decoded.rgb);
    }
}

test "PNG encode validates before writing and rejects incomplete or surplus rows" {
    var data: [128]u8 = undefined;
    var dst = std.io.fixedBufferStream(&data);
    const writer = dst.writer();
    try t.expectError(error.InvalidImage, Encoder.init(writer, 0, 1));
    try t.expectError(error.InvalidImage, Encoder.init(writer, 8192, 8193));
    try t.expectError(error.InvalidImage, encode(writer, .{ .w = 2, .h = 2, .bytes = "rgb" }));
    try t.expectEqual(0, dst.pos);
    var stream = try Encoder.init(writer, 1, 1);
    const start = dst.pos;
    try t.expectError(error.InvalidRow, stream.writeRow(writer, "rg"));
    try t.expectError(error.IncompleteImage, stream.finish(writer));
    try t.expectEqual(start, dst.pos);
    try stream.writeRow(writer, "rgb");
    try t.expectError(error.InvalidState, stream.writeRow(writer, "rgb"));
    try stream.finish(writer);
    try t.expectError(error.InvalidState, stream.finish(writer));
}

test "PNG encode propagates short writer failures at every byte" {
    const image = try Image.init(1, 1, "rgb");
    var data: [72]u8 = undefined;
    for (0..data.len) |n| {
        var dst = std.io.fixedBufferStream(data[0..n]);
        try t.expectError(error.NoSpaceLeft, encode(dst.writer(), image));
    }
    var dst = std.io.fixedBufferStream(&data);
    try encode(dst.writer(), image);
    try t.expectEqual(data.len, dst.pos);
}

test "PNG encode accepts a full-size streamed canvas and closes on row I/O failure" {
    // The header fits but the first row does not. No full image is needed.
    var data: [64]u8 = undefined;
    var dst = std.io.fixedBufferStream(&data);
    const writer = dst.writer();
    var stream = try Encoder.init(writer, 8192, 8192);
    const row = [_]u8{0} ** (8192 * 3);
    try t.expectError(error.NoSpaceLeft, stream.writeRow(writer, &row));
    try t.expectError(error.InvalidState, stream.writeRow(writer, &row));
    try t.expectError(error.InvalidState, stream.finish(writer));
}

test "PNG buffer encoding covers both deflate paths and exact bounds" {
    const png = @import("png.zig");
    var prng = std.Random.DefaultPrng.init(99);
    for ([_][2]usize{ .{ 1, 1 }, .{ 2, 84 }, .{ 28, 771 }, .{ 28, 772 }, .{ 640, 127 }, .{ 8192, 7 }, .{ 1, 8192 } }) |size| {
        const w, const h = size;
        const rgb = try t.allocator.alloc(u8, w * h * 3);
        defer t.allocator.free(rgb);
        const image = try Image.init(w, h, rgb);
        const limit = try encodedSize(w, h);
        const buf = try t.allocator.alloc(u8, limit + 2);
        defer t.allocator.free(buf);
        @memset(buf, 0xea);
        try t.expectError(error.NoSpaceLeft, encodeBuffer(buf[0 .. limit - 1], image));
        try t.expect(std.mem.allEqual(u8, buf, 0xea));
        for (0..3) |kind| {
            switch (kind) {
                0 => prng.random().bytes(rgb),
                1 => @memset(rgb, 155),
                else => {
                    prng.random().bytes(rgb[0 .. 3 * w]);
                    for (1..h) |row| @memcpy(rgb[row * 3 * w ..][0 .. 3 * w], rgb[0 .. 3 * w]);
                },
            }
            const bytes = try encodeBuffer(buf[1 .. limit + 1], image);
            try t.expect(bytes.len <= limit);
            try t.expect(buf[0] == 0xea and buf[limit + 1] == 0xea);
            if (kind == 0) try t.expectEqual(limit, bytes.len);
            if (kind != 0 and w == 640) try t.expect(bytes.len < limit / 10);
            var decoded = try png.decodeExact(t.allocator, bytes, 0);
            defer decoded.deinit(t.allocator);
            try t.expectEqualSlices(u8, rgb, decoded.rgb);
        }
    }
    try t.expectError(error.InvalidImage, encodedSize(0, 1));
    try t.expectError(error.InvalidImage, encodedSize(1, 8193));
    try t.expectError(error.InvalidImage, encodeBuffer(&.{}, .{ .w = 2, .h = 1, .bytes = "rgb" }));
}

test "a vertically shifted color ramp uses the spare output buffer and survives exact decoding" {
    const w = 401;
    const h = 97;
    const len = try encodedSize(w, h);
    const dest = try t.allocator.alloc(u8, len + 1);
    defer t.allocator.free(dest);
    dest[len] = 0x31;
    const rgb = try t.allocator.alloc(u8, w * h * 3);
    defer t.allocator.free(rgb);
    var random = std.Random.DefaultPrng.init(101);
    random.random().bytes(rgb[0 .. 3 * w]);
    for (3 * w..rgb.len) |i| rgb[i] = rgb[i - 3 * w] +% 1;
    const bytes = try encodeBuffer(dest[0..len], try Image.init(w, h, rgb));
    try t.expect(bytes.len < len / 8);
    try t.expectEqual(0x31, dest[len]);
    var decoded = try @import("png.zig").decodeExact(t.allocator, bytes, 0);
    defer decoded.deinit(t.allocator);
    try t.expectEqualSlices(u8, rgb, decoded.rgb);
}

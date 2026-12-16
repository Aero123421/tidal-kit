//! Bounded PNG thumbnails for static agent attachments. Pass file bytes to
//! decode(), then defer bitmap.deinit(allocator). No file or network access.
//! Supports noninterlaced 8-bit gray, RGB, indexed, gray-alpha and RGBA.
//! PLTE and tRNS are applied. Optional color profiles and EXIF are ignored.
//! The result is matted RGB24 in stored sample space. No gamma conversion.
//! Rejects animations, unknown critical chunks and trailing bytes.
//!
//! Caps: 16 MiB file, 8192 wide, 8192 high (32768 with allow_tall),
//! 16,777,216 source pixels. The output limits never change.
//! No source-sized decoded image. In addition to zlib's fixed history and
//! tables, decoding uses two filtered rows (<=64 KiB), one RGB sum row
//! (<=96 KiB, only when reducing), and the returned RGB surface.
const std = @import("std");
const Image = @import("image.zig").Image;

pub const encode = @import("png_encode.zig").encode;
pub const encodedSize = @import("png_encode.zig").encodedSize;
pub const encodeBuffer = @import("png_encode.zig").encodeBuffer;
pub const Encoder = @import("png_encode.zig").Encoder;
test {
    _ = @import("png_encode.zig");
}

pub const Options = struct {
    /// Bounding rectangle, 1..8192 each and at most 8,388,608 pixels total.
    max_width: usize = 1280,
    max_height: usize = 960,
    /// RGB24 matte, 0xRRGGBB.
    background: u32 = 0xffffff,
    /// Accept full-page screenshots up to 32768 rows. Always reduced above 8192.
    allow_tall: bool = false,
};

pub const Bitmap = struct {
    width: usize,
    height: usize,
    rgb: []u8,

    /// Borrowed view valid until deinit. The PNG input can already be freed.
    pub fn image(self: Bitmap) Image {
        return .{ .w = self.width, .h = self.height, .bytes = self.rgb };
    }
    pub fn deinit(self: *Bitmap, a: std.mem.Allocator) void {
        a.free(self.rgb);
        self.* = .{ .width = 0, .height = 0, .rgb = &.{} };
    }
};

const signature = "\x89PNG\r\n\x1a\n";
const max_file = 16 * 1024 * 1024;
const max_pixels = 16 * 1024 * 1024;
const RGB = [3]u8;
const Sum = [3]u32;

// Slicing-by-four CRC32. Precompute the contribution of a byte followed
// by zero to three zero bytes, then combine four independent lookups.
fn checksum(data: []const u8) u32 {
    const table = comptime blk: {
        @setEvalBranchQuota(20000);
        var tables: [4][256]u32 = undefined;
        for (0..256) |i| {
            var c = std.hash.Crc32{ .crc = i };
            for (&tables) |*tab| {
                c.update(&.{0});
                tab[i] = c.crc;
            }
        }
        break :blk tables;
    };
    var crc = std.hash.Crc32.init();
    var bytes = data;
    while (bytes.len >= 4) : (bytes = bytes[4..]) {
        // Reflected CRC32 consumes the low byte first on every host.
        const v = crc.crc ^ std.mem.readInt(u32, bytes[0..4], .little);
        crc.crc = table[3][v & 255] ^ table[2][v >> 8 & 255] ^ table[1][v >> 16 & 255] ^ table[0][v >> 24];
    }
    crc.update(bytes);
    return crc.final();
}

const Info = struct {
    width: usize,
    height: usize,
    format: u8,
    channels: usize,
    palette: []const u8 = &.{},
    alpha: []const u8 = &.{},
    chunks: []const u8 = &.{},

    fn header(data: []const u8, allow_tall: bool) !Info {
        if (data.len != 13) return error.InvalidPng;
        const w = std.mem.readInt(u32, data[0..4], .big);
        const h = std.mem.readInt(u32, data[4..8], .big);
        if (w == 0 or h == 0) return error.InvalidPng;
        // Check both axes before multiplying, including on 32-bit hosts.
        // The largest dimension product used for fitting is 32768 * 8192.
        const height_limit: u32 = if (allow_tall) 32768 else 8192;
        if (w > 8192 or h > height_limit or w * h > max_pixels) return error.ImageTooLarge;
        if (data[8] != 8 or data[10] != 0 or data[11] != 0 or data[12] != 0) return error.UnsupportedPng;
        return .{
            .width = w,
            .height = h,
            .format = data[9],
            .channels = switch (data[9]) {
                0, 3 => 1,
                2 => 3,
                4 => 2,
                6 => 4,
                else => return error.UnsupportedPng,
            },
        };
    }

    // Validate the chunk envelope and CRCs before reserving the output.
    // The IDAT run stays in caller memory, even if split into many chunks.
    fn parse(bytes: []const u8, allow_tall: bool) !Info {
        if (bytes.len > max_file) return error.ImageTooLarge;
        if (!std.mem.startsWith(u8, bytes, signature)) return error.InvalidPng;
        var info: Info = undefined;
        var pos: usize = signature.len;
        var first: ?usize = null;
        var end: usize = 0;
        while (pos < bytes.len) {
            const start = pos;
            const tail = bytes[pos..];
            if (tail.len < 12) return error.InvalidPng;
            const n: usize = std.mem.readInt(u32, tail[0..4], .big);
            if (n > tail.len - 12) return error.InvalidPng;
            const kind = tail[4..8];
            for (kind) |ch| if (!std.ascii.isAlphabetic(ch)) return error.InvalidPng;
            if (!std.ascii.isUpper(kind[2])) return error.InvalidPng;
            const data = tail[8..][0..n];
            if (checksum(tail[4 .. 8 + n]) != std.mem.readInt(u32, tail[8 + n ..][0..4], .big))
                return error.InvalidPng;
            pos += n + 12;
            const eql = std.mem.eql;
            if (start == signature.len) {
                if (!eql(u8, kind, "IHDR")) return error.InvalidPng;
                info = try header(data, allow_tall);
            } else if (eql(u8, kind, "IDAT")) {
                if (first == null) {
                    if (info.format == 3 and info.palette.len == 0) return error.InvalidPng;
                    first = start;
                } else if (start != end) return error.InvalidPng;
                end = pos;
            } else if (eql(u8, kind, "IEND")) {
                if (pos != bytes.len or n != 0) return error.InvalidPng;
                info.chunks = bytes[first orelse return error.InvalidPng .. end];
                return info;
            } else if (eql(u8, kind, "PLTE")) {
                if (first != null or info.palette.len != 0 or info.alpha.len != 0 or
                    info.format == 0 or info.format == 4 or n == 0 or n > 768 or n % 3 != 0) return error.InvalidPng;
                info.palette = data;
            } else if (eql(u8, kind, "tRNS")) {
                if (first != null or info.alpha.len != 0) return error.InvalidPng;
                switch (info.format) {
                    0 => if (n != 2 or data[0] != 0) return error.InvalidPng,
                    2 => if (n != 6 or data[0] != 0 or data[2] != 0 or data[4] != 0) return error.InvalidPng,
                    3 => if (n == 0 or n > info.palette.len / 3) return error.InvalidPng,
                    else => return error.InvalidPng,
                }
                info.alpha = data;
            } else if (eql(u8, kind, "IHDR")) {
                return error.InvalidPng;
            } else if (eql(u8, kind, "acTL") or eql(u8, kind, "fcTL") or eql(u8, kind, "fdAT")) {
                return error.AnimatedPng;
            } else if (std.ascii.isUpper(kind[0])) return error.UnsupportedPng;
        }
        return error.InvalidPng;
    }

    inline fn pixel(info: *const Info, bytes: []const u8, bg: RGB) !RGB {
        const v = bytes[0];
        const transparent = info.alpha;
        switch (info.format) {
            0 => return if (transparent.len != 0 and transparent[1] == v) bg else @as(RGB, @splat(v)),
            2 => {
                if (transparent.len != 0 and transparent[1] == v and transparent[3] == bytes[1] and transparent[5] == bytes[2])
                    return bg;
                return bytes[0..3].*;
            },
            3 => {
                const i = @as(usize, v) * 3;
                if (i >= info.palette.len) return error.InvalidPng;
                const color = info.palette[i..][0..3].*;
                return if (v < transparent.len) matte(color, transparent[v], bg) else color;
            },
            4 => return matte(@splat(v), bytes[1], bg),
            6 => return matte(bytes[0..3].*, bytes[3], bg),
            else => unreachable,
        }
    }
};

fn matte(rgb: RGB, alpha: u8, bg: RGB) RGB {
    if (alpha == 255) return rgb;
    if (alpha == 0) return bg;
    var result: RGB = undefined;
    const a: u32 = alpha;
    inline for (0..3) |i| result[i] = @intCast((rgb[i] * a + bg[i] * (255 - a) + 127) / 255);
    return result;
}

// All chunks in this interval were checked by Info.parse. Supply continuous
// compressed bytes to zlib even if the header or checksum spans chunks.
const Idat = struct {
    chunks: []const u8,
    data: []const u8 = &.{},

    fn read(self: *Idat, dest: []u8) error{}!usize {
        while (self.data.len == 0) {
            if (self.chunks.len == 0) return 0;
            const n: usize = std.mem.readInt(u32, self.chunks[0..4], .big);
            self.data = self.chunks[8..][0..n];
            self.chunks = self.chunks[n + 12 ..];
        }
        const count = @min(self.data.len, dest.len);
        @memcpy(dest[0..count], self.data[0..count]);
        self.data = self.data[count..];
        return count;
    }
    const Reader = std.io.Reader(*Idat, error{}, read);
    fn reader(self: *Idat) Reader {
        return .{ .context = self };
    }
};

fn paeth(left: u8, up: u8, diag: u8) u8 {
    const lo = @min(left, up);
    const hi = @max(left, up);
    // Paeth chooses the sample nearest left + up - diag. Comparing
    // with the two midpoints avoids absolute values and keeps both
    // tie breaks in favor of the horizontal or vertical neighbor.
    const threshold = 3 * @as(i16, diag) - @as(i16, left) - @as(i16, up);
    return if (threshold <= lo) hi else if (threshold >= hi) lo else diag;
}

fn unfilter(filter: u8, row: []u8, prev: []const u8, step: usize) !void {
    switch (filter) {
        0 => {},
        2 => for (row, prev) |*v, u| {
            v.* +%= u;
        },
        inline 1, 3, 4 => |id| switch (step) {
            inline 1...4 => |n| {
                // Keep the preceding pixel in registers. Each channel has
                // its own predictor, starting with zero at the left edge.
                const Pixel = [n]u8;
                var left: Pixel = @splat(0);
                var diag: Pixel = @splat(0);
                for (std.mem.bytesAsSlice(Pixel, row), std.mem.bytesAsSlice(Pixel, prev)) |*dest, up| {
                    // Flat runs are common in RGB screenshots. When up == diag,
                    // the Paeth estimate is exactly left for every channel.
                    if (id == 4 and n == 3 and std.mem.eql(u8, &diag, &up)) {
                        inline for (0..n) |i| left[i] +%= dest[i];
                    } else {
                        inline for (0..n) |i| left[i] = dest[i] +% switch (id) {
                            1 => left[i],
                            3 => @as(u8, @intCast((@as(u16, left[i]) + up[i]) / 2)),
                            4 => paeth(left[i], up[i], diag[i]),
                            else => unreachable,
                        };
                    }
                    diag = up;
                    dest.* = left;
                }
            },
            else => unreachable,
        },
        else => return error.InvalidPng,
    }
}

// Each input pixel spans out_w × out_h integer units, and each output pixel
// spans src_w × src_h. No rounding at fractional box boundaries. Even at the
// source pixel limit, 255 * area + area/2 fits u32. The wrapping operators
// on RGB sums avoid redundant overflow checks in Wasm. No sum can wrap:
// the weights are nonnegative and together cover at most one output box.
const Band = struct {
    comptime {
        std.debug.assert(255 * max_pixels + max_pixels / 2 <= std.math.maxInt(u32));
    }

    weight: u32,
    carry: u32,
    area: u32,
    sums: []Sum,
    dest: ?[]u8,

    // Choose the two common fast paths once per row.
    fn apply(b: Band, info: *const Info, row: []const u8, bg: RGB) !void {
        if (info.format == 2 and info.alpha.len == 0) return b.reduce(info, row, bg, .rgb);
        if (info.format == 6) return b.reduce(info, row, bg, .rgba);
        return b.reduce(info, row, bg, .other);
    }

    const Format = enum { rgb, rgba, other };
    inline fn pixelAt(info: *const Info, row: []const u8, bg: RGB, x: usize, comptime format: Format) !RGB {
        return switch (format) {
            .rgb => row[x * 3 ..][0..3].*,
            .rgba => matte(row[x * 4 ..][0..3].*, row[x * 4 + 3], bg),
            else => try info.pixel(row[x * info.channels ..], bg),
        };
    }

    fn reduce(b: Band, info: *const Info, row: []const u8, bg: RGB, comptime format: Format) !void {
        const width: u32 = @intCast(info.width);
        const out: u32 = @intCast(b.sums.len);

        var x: usize = 0;
        var room = width;
        var line: Sum = @splat(0);
        for (b.sums, 0..) |*sum, dx| {
            // All samples before the right edge have the same weight.
            // Add them first and multiply just once per channel.
            if (room > out) {
                var full: Sum = @splat(0);
                while (room > out) : (x += 1) {
                    const rgb = try pixelAt(info, row, bg, x, format);
                    inline for (0..3) |i| full[i] +%= rgb[i];
                    room -= out;
                }
                inline for (0..3) |i| line[i] +%= full[i] *% out;
            }
            // The last sample fills the box. Any spill seeds the next
            // horizontal sum, even when both edges cut through pixels.
            const rgb = try pixelAt(info, row, bg, x, format);
            x += 1;
            const spill = out - room;
            inline for (0..3) |i| {
                line[i] +%= rgb[i] *% room;
                const total = sum[i] +% line[i] *% b.weight;
                if (b.dest) |dest| {
                    dest[dx * 3 + i] = @intCast((total + b.area / 2) / b.area);
                    sum[i] = line[i] *% b.carry;
                } else sum[i] = total;
                line[i] = rgb[i] *% spill;
            }
            room = width - spill;
        }
        std.debug.assert(x == width);
    }
};

/// Returns a caller-owned thumbnail that fits the requested bounds. Retains
/// the original dimensions when possible. Output dimensions round down with
/// a minimum of one pixel. The input is borrowed only during the call.
/// Reports InvalidOptions, InvalidPng, UnsupportedPng, ImageTooLarge or
/// OutOfMemory. No partially decoded image escapes on error.
pub fn decode(a: std.mem.Allocator, bytes: []const u8, opts: Options) !Bitmap {
    return decodeDetailed(a, bytes, opts) catch |err| switch (err) {
        error.AnimatedPng => error.UnsupportedPng,
        else => |e| e,
    };
}

/// Same as decode(), distinguishing AnimatedPng from other UnsupportedPng errors.
pub fn decodeDetailed(a: std.mem.Allocator, bytes: []const u8, opts: Options) !Bitmap {
    return decodeAll(a, bytes, opts, false);
}

/// Decode an RGB24 bitmap at its original dimensions or return ImageTooLarge.
/// This path never reduces an image, even by one pixel. Use for exact
/// comparisons. Transparency is still flattened against the supplied matte.
pub fn decodeExact(a: std.mem.Allocator, bytes: []const u8, background: u32) !Bitmap {
    return decodeAll(a, bytes, .{ .background = background }, true);
}

fn decodeAll(a: std.mem.Allocator, bytes: []const u8, opts: Options, exact: bool) !Bitmap {
    var decoder: Decoder = undefined;
    try decoder.init(a, bytes, opts, exact);
    defer decoder.deinit();
    const done = try decoder.step(decoder.info.height);
    std.debug.assert(done);
    return decoder.finish().?;
}

/// Incremental decoder for hosts that yield between batches of scanlines.
/// Keep both this object and the borrowed PNG bytes at stable addresses
/// until deinit. The inflater's reader points into this object.
pub const Decoder = struct {
    const Inflate = std.compress.flate.inflate.Inflate(.zlib, u64, Idat.Reader);

    allocator: std.mem.Allocator,
    info: Info,
    bg: RGB,
    chunks: Idat,
    inflate: Inflate,
    output: Bitmap,
    lines: []u8,
    sums: []Sum,
    rows: usize,
    room: usize,
    offset: usize,
    state: enum { decoding, complete, failed },

    /// Validates all chunk envelopes and CRCs before allocation. Exact
    /// mode uses only the background option, as in decodeExact.
    pub fn init(self: *Decoder, a: std.mem.Allocator, bytes: []const u8, opts: Options, exact: bool) !void {
        if (opts.background > 0xffffff) return error.InvalidOptions;
        if (!exact and (opts.max_width == 0 or opts.max_height == 0 or opts.max_width > 8192 or opts.max_height > 8192 or
            opts.max_width * opts.max_height > 8 * 1024 * 1024))
            return error.InvalidOptions;
        const info = try Info.parse(bytes, !exact and opts.allow_tall);
        if (exact and info.width * info.height > 8 * 1024 * 1024) return error.ImageTooLarge;

        self.info = info;
        self.bg = .{ @truncate(opts.background >> 16), @truncate(opts.background >> 8), @truncate(opts.background) };
        self.chunks = .{ .chunks = info.chunks };
        var header = self.chunks;
        const z = header.reader().readInt(u16, .big) catch return error.InvalidPng;
        // PNG permits DEFLATE without a preset dictionary (RFC 1950).
        if (z % 31 != 0 or z & 0x20 != 0 or z & 0xf00 != 0x800 or z >> 12 > 7) return error.InvalidPng;
        // Zig 0.14.1 uses a fixed ~75 KiB zlib history / decoder.
        // A wider lookahead reduces small reads. IDAT is a bounded stream:
        // read-ahead beyond the zlib footer is rejected by unreadBytes below.
        self.inflate = Inflate.init(self.chunks.reader());
        var w = info.width;
        var h = info.height;
        const reduce = !exact and (w > opts.max_width or h > opts.max_height);
        if (reduce) {
            if (w * opts.max_height > h * opts.max_width) {
                h = @max(1, h * opts.max_width / w);
                w = opts.max_width;
            } else {
                w = @max(1, w * opts.max_height / h);
                h = opts.max_height;
            }
        }
        const rgb = try a.alloc(u8, w * h * 3);
        errdefer a.free(rgb);
        const stride = info.width * info.channels;
        const lines = try a.alloc(u8, stride * 2);
        errdefer a.free(lines);
        const sums = try a.alloc(Sum, if (reduce) w else 0);
        @memset(lines[0..stride], 0);
        @memset(sums, @splat(0));

        self.allocator = a;
        self.output = .{ .width = w, .height = h, .rgb = rgb };
        self.lines = lines;
        self.sums = sums;
        self.rows = 0;
        self.room = info.height;
        self.offset = 0;
        self.state = .decoding;
    }

    /// Bytes of pixel data per source scanline, excluding its filter byte.
    pub fn rowBytes(self: *const Decoder) usize {
        return self.info.width * self.info.channels;
    }

    /// Processes up to max_rows scanlines. True means the entire stream,
    /// including its zlib footer, passed validation. On error call deinit.
    pub fn step(self: *Decoder, max_rows: usize) !bool {
        if (max_rows == 0) return error.InvalidOptions;
        switch (self.state) {
            .complete => return true,
            .failed => return error.InvalidPng,
            .decoding => {},
        }
        errdefer self.state = .failed;
        const info = &self.info;
        const reader = self.inflate.reader();
        const bg = self.bg;
        const rgb = self.output.rgb;
        const w = self.output.width;
        const h = self.output.height;
        const stride = self.rowBytes();
        var prev = self.lines[0..stride];
        var row = self.lines[stride..];
        if (self.rows % 2 != 0) std.mem.swap([]u8, &prev, &row);
        const sums = self.sums;
        const reduce = sums.len != 0;
        const area: u32 = @intCast(info.width * info.height);
        var room = self.room;
        var offset = self.offset;
        const count = @min(max_rows, info.height - self.rows);
        for (0..count) |_| {
            const filter = reader.readByte() catch return error.InvalidPng;
            reader.readNoEof(row) catch return error.InvalidPng;
            try unfilter(filter, row, prev, info.channels);
            if (!reduce) {
                if (info.format == 2 and info.alpha.len == 0) {
                    @memcpy(rgb[offset..][0..stride], row);
                    offset += stride;
                } else if (info.format == 6) {
                    const dest = rgb[offset..][0 .. info.width * 3];
                    for (std.mem.bytesAsSlice(RGB, dest), std.mem.bytesAsSlice([4]u8, row)) |*pixel, src| {
                        pixel.* = matte(src[0..3].*, src[3], bg);
                    }
                    offset += dest.len;
                } else {
                    for (0..info.width) |x| {
                        rgb[offset..][0..3].* = try info.pixel(row[x * info.channels ..], bg);
                        offset += 3;
                    }
                }
            } else {
                const take = @min(room, h);
                const spill = h - take;
                const emit = room == take;
                const band = Band{
                    .weight = @intCast(take),
                    .carry = @intCast(spill),
                    .area = area,
                    .sums = sums,
                    .dest = if (emit) rgb[offset..][0 .. w * 3] else null,
                };
                try band.apply(info, row, bg);
                if (emit) offset += w * 3;
                room = if (emit) info.height - spill else room - take;
            }
            std.mem.swap([]u8, &prev, &row);
        }

        self.room = room;
        self.offset = offset;
        self.rows += count;
        if (self.rows < info.height) return false;
        // Request one more byte to force the zlib footer/Adler check and reject
        // both surplus decoded pixels and bytes after the single zlib stream.
        if ((self.inflate.get(1) catch return error.InvalidPng).len != 0 or self.inflate.unreadBytes() != 0)
            return error.InvalidPng;
        var extra: [1]u8 = undefined;
        if (try self.chunks.read(&extra) != 0 or offset != rgb.len) return error.InvalidPng;

        self.state = .complete;
        return true;
    }

    /// Transfers the validated bitmap to the caller once step returns true.
    /// Returns null if unvalidated or already taken.
    pub fn finish(self: *Decoder) ?Bitmap {
        if (self.state != .complete or self.output.rgb.len == 0) return null;
        const result = self.output;
        self.output.rgb = &.{};
        return result;
    }

    /// Required after successful init, including cancellation, error and finish.
    pub fn deinit(self: *Decoder) void {
        self.allocator.free(self.sums);
        self.allocator.free(self.lines);
        self.output.deinit(self.allocator);
        self.* = undefined;
    }
};

const t = std.testing;

const Fixture = struct {
    buf: [2048]u8 = undefined,
    n: usize = signature.len,

    fn init(w: u32, h: u32, format: u8) Fixture {
        var f = Fixture{};
        @memcpy(f.buf[0..signature.len], signature);
        var header: [13]u8 = @splat(0);
        std.mem.writeInt(u32, header[0..4], w, .big);
        std.mem.writeInt(u32, header[4..8], h, .big);
        header[8] = 8;
        header[9] = format;
        f.chunk("IHDR", &header);
        return f;
    }

    fn chunk(f: *Fixture, kind: *const [4]u8, bytes: []const u8) void {
        const dest = f.buf[f.n..];
        std.mem.writeInt(u32, dest[0..4], @intCast(bytes.len), .big);
        @memcpy(dest[4..8], kind);
        @memcpy(dest[8..][0..bytes.len], bytes);
        const end = 8 + bytes.len;
        std.mem.writeInt(u32, dest[end..][0..4], std.hash.Crc32.hash(dest[4..end]), .big);
        f.n += end + 4;
    }

    // Single stored DEFLATE block with zlib framing.
    fn rows(f: *Fixture, bytes: []const u8) void {
        var block: [512]u8 = undefined;
        block[0..3].* = .{ 0x78, 0x01, 1 };
        const n: u16 = @intCast(bytes.len);
        std.mem.writeInt(u16, block[3..5], n, .little);
        std.mem.writeInt(u16, block[5..7], ~n, .little);
        @memcpy(block[7..][0..n], bytes);
        std.mem.writeInt(u32, block[7 + n ..][0..4], std.hash.Adler32.hash(bytes), .big);
        f.chunk("IDAT", block[0 .. 11 + n]);
    }
    fn finish(f: *Fixture) []const u8 {
        f.chunk("IEND", "");
        return f.buf[0..f.n];
    }
    fn check(f: *Fixture, opts: Options, expected: []const u8) !void {
        var out = try decode(t.allocator, f.finish(), opts);
        defer out.deinit(t.allocator);
        try t.expectEqualSlices(u8, expected, out.image().bytes);
    }
};

test "PNG incremental decoding preserves predictors, box sums and matte across odd and even batches" {
    var bytes: [11 * (1 + 4 * 9)]u8 = undefined;
    var rng = std.Random.DefaultPrng.init(0x876fa);
    rng.random().bytes(&bytes);
    for (0..11) |y| bytes[y * (1 + 4 * 9)] = @intCast(y % 5);
    var f = Fixture.init(9, 11, 6);
    f.rows(&bytes);
    const data = f.finish();
    const opts = Options{ .max_width = 5, .max_height = 7, .background = 0x274386 };
    for ([_]bool{ false, true }) |exact| {
        var expected = if (exact) try decodeExact(t.allocator, data, opts.background) else try decode(t.allocator, data, opts);
        defer expected.deinit(t.allocator);
        var decoder: Decoder = undefined;
        try decoder.init(t.allocator, data, opts, exact);
        defer decoder.deinit();
        try t.expectEqual(36, decoder.rowBytes());
        try t.expectError(error.InvalidOptions, decoder.step(0));
        for ([_]usize{ 1, 2, 3, 4 }) |count| {
            try t.expect(!try decoder.step(count));
            try t.expect(decoder.finish() == null);
        }
        try t.expect(try decoder.step(std.math.maxInt(usize)));
        var actual = decoder.finish().?;
        defer actual.deinit(t.allocator);
        try t.expect(decoder.finish() == null);
        try t.expectEqual(expected.width, actual.width);
        try t.expectEqual(expected.height, actual.height);
        try t.expectEqualSlices(u8, expected.rgb, actual.rgb);
    }
}

test "PNG incremental cancellation frees all buffers and failed validation never publishes a bitmap" {
    for (0..3) |mode| {
        var f = Fixture.init(3, 2, 0);
        f.rows(&.{ 0, 20, 40, 60, 2, 1, 2, 3 });
        if (mode == 2) f.chunk("IDAT", &.{42});
        var decoder: Decoder = undefined;
        try decoder.init(t.allocator, f.finish(), .{ .max_width = 1 }, false);
        defer decoder.deinit();
        if (mode > 0) try t.expect(!try decoder.step(1));
        if (mode == 2) try t.expectError(error.InvalidPng, decoder.step(1));
        try t.expect(decoder.finish() == null);
    }
}

test "PNG chunk CRC agrees with the bytewise checksum at every alignment" {
    try t.expectEqual(0, checksum(""));
    try t.expectEqual(0xcbf43926, checksum("123456789"));
    var data: [513]u8 = undefined;
    var rng = std.Random.DefaultPrng.init(0x274a8);
    rng.random().bytes(&data);
    for (0..4) |start| {
        for (start..data.len + 1) |end| {
            const bytes = data[start..end];
            try t.expectEqual(std.hash.Crc32.hash(bytes), checksum(bytes));
        }
    }
}

test "PNG indexed color with alpha, multiple IDAT boundaries and empty chunks" {
    var f = Fixture.init(3, 2, 3);
    f.chunk("PLTE", &.{ 100, 32, 0, 255, 0, 0, 9, 8, 7 });
    f.chunk("tRNS", &.{ 0, 128 });
    f.chunk("tEXt", "Title\x00ignored");
    const compressed = "\x78\x9c\x63\x60\x60\x64\x62\x60\x62\x64\x00\x00\x00\x20\x00\x07";
    for (compressed) |b| {
        f.chunk("IDAT", "");
        f.chunk("IDAT", &.{b});
    }
    f.chunk("IDAT", "");
    try f.check(.{ .background = 0x0000ff }, &.{ 0, 0, 255, 128, 0, 127, 9, 8, 7, 9, 8, 7, 128, 0, 127, 0, 0, 255 });
}

test "PNG zlib lookahead never accepts a short footer or bytes beyond it" {
    // zlib.compress(bytes(2)), one black grayscale pixel.
    const stream = "\x78\x9c\x63\x60\x00\x00\x00\x02\x00\x01";
    var ok = Fixture.init(1, 1, 0);
    ok.chunk("IDAT", stream);
    try ok.check(.{}, &.{ 0, 0, 0 });
    for (1..5) |missing| {
        var short = Fixture.init(1, 1, 0);
        short.chunk("IDAT", stream[0 .. stream.len - missing]);
        try t.expectError(error.InvalidPng, decode(t.allocator, short.finish(), .{}));
    }
    const padded = stream ++ ("\x00" ** 9);
    for (1..10) |extra| {
        var trailing = Fixture.init(1, 1, 0);
        trailing.chunk("IDAT", padded[0 .. stream.len + extra]);
        try t.expectError(error.InvalidPng, decode(t.allocator, trailing.finish(), .{}));
    }
}

test "PNG gray and RGB transparency keys, gray alpha, RGBA and solid RGB" {
    const bg = Options{ .background = 0x001122 };
    var gray = Fixture.init(2, 1, 0);
    gray.chunk("tRNS", &.{ 0, 42 });
    gray.rows(&.{ 0, 42, 99 });
    try gray.check(bg, &.{ 0, 17, 34, 99, 99, 99 });
    var rgb = Fixture.init(2, 1, 2);
    rgb.chunk("tRNS", &.{ 0, 10, 0, 20, 0, 30 });
    rgb.rows(&.{ 0, 10, 20, 30, 10, 20, 31 });
    try rgb.check(bg, &.{ 0, 17, 34, 10, 20, 31 });
    var la = Fixture.init(2, 1, 4);
    la.rows(&.{ 0, 255, 128, 100, 0 });
    try la.check(.{ .background = 0 }, &.{ 128, 128, 128, 0, 0, 0 });
    var rgba = Fixture.init(2, 1, 6);
    rgba.rows(&.{ 0, 10, 20, 30, 255, 0, 0, 0, 128 });
    try rgba.check(.{}, &.{ 10, 20, 30, 127, 127, 127 });
    var solid = Fixture.init(2, 1, 2);
    solid.rows(&.{ 0, 10, 20, 30, 10, 20, 31 });
    try solid.check(.{}, &.{ 10, 20, 30, 10, 20, 31 });
}

test "PNG all filters, row dependencies and modulo-256 arithmetic" {
    var f = Fixture.init(3, 5, 0);
    f.rows(&.{
        0, 10,  20,  30,
        1, 254, 4,   98,
        2, 12,  18,  186,
        3, 5,   5,   5,
        4, 9,   253, 6,
    });
    const expected = [_]u8{ 10, 20, 30, 254, 2, 100, 10, 20, 30, 10, 20, 30, 19, 17, 36 };
    var out = try decode(t.allocator, f.finish(), .{});
    defer out.deinit(t.allocator);
    try t.expectEqual(3, out.width);
    try t.expectEqual(5, out.height);
    for (expected, 0..) |v, i| try t.expectEqualSlices(u8, &.{ v, v, v }, out.rgb[i * 3 ..][0..3]);
}

test "PNG horizontal predictors agree with bytewise reconstruction for every channel count" {
    var rng = std.Random.DefaultPrng.init(0xc8ed);
    var prev: [120]u8 = undefined;
    rng.random().bytes(&prev);
    for (1..5) |step| {
        // Exercise both flat and varying runs above the current pixel.
        for (step..60) |i| prev[i] = prev[i - step];
        for ([_]u8{ 1, 3, 4 }) |filter| {
            var row: [120]u8 = undefined;
            rng.random().bytes(&row);
            var expected = row;
            for (&expected, prev, 0..) |*v, up, i| {
                const left = if (i < step) 0 else expected[i - step];
                const diag = if (i < step) 0 else prev[i - step];
                v.* +%= switch (filter) {
                    1 => left,
                    3 => @intCast((@as(u16, left) + up) / 2),
                    4 => paeth(left, up, diag),
                    else => unreachable,
                };
            }
            try unfilter(filter, &row, &prev, step);
            try t.expectEqualSlices(u8, &expected, &row);
        }
    }
}

fn loadThumbnail(a: std.mem.Allocator, data: []const u8) !void {
    var out = try decode(a, data, .{ .max_width = 2, .max_height = 4 });
    defer out.deinit(a);
    try t.expectEqual(2, out.width);
    try t.expectEqual(2, out.height);
    for ([_]u8{ 40, 80, 160, 200 }, 0..) |v, i| try t.expectEqualSlices(u8, &.{ v, v, v }, out.rgb[i * 3 ..][0..3]);
}

test "PNG fractional box filter and cleanup on every allocation failure" {
    var f = Fixture.init(3, 3, 0);
    f.rows(&.{ 0, 0, 30, 60, 0, 90, 120, 150, 0, 180, 210, 240 });
    try t.checkAllAllocationFailures(t.allocator, loadThumbnail, .{f.finish()});
}

test "PNG dimension bounds and unsupported format checks precede output allocations" {
    var f = Fixture.init(4096, 4097, 0);
    try t.expectError(error.ImageTooLarge, decode(t.allocator, f.finish(), .{}));
    var w = Fixture.init(8193, 1, 0);
    try t.expectError(error.ImageTooLarge, decode(t.allocator, w.finish(), .{}));
    var g = Fixture.init(1, 1, 0);
    g.chunk("acTL", &.{ 0, 0, 0, 1, 0, 0, 0, 0 });
    try t.expectError(error.UnsupportedPng, decode(t.allocator, g.finish(), .{}));
    var unknown = Fixture.init(1, 1, 0);
    unknown.chunk("XXYY", "");
    try t.expectError(error.UnsupportedPng, decode(t.allocator, unknown.finish(), .{}));
    for ([_]Options{ .{ .max_width = 0 }, .{ .max_height = std.math.maxInt(usize) }, .{ .max_width = 4096, .max_height = 3000 }, .{ .background = 0xffffffff } }) |opts|
        try t.expectError(error.InvalidOptions, decode(t.allocator, "", opts));
}

test "PNG rejects invalid lengths, CRC, palette indices and surplus data" {
    var f = Fixture.init(1, 1, 0);
    f.rows(&.{ 0, 1 });
    const data = f.finish();
    for (0..data.len) |end| try t.expectError(error.InvalidPng, decode(t.allocator, data[0..end], .{}));
    try t.expectError(error.InvalidPng, decode(t.allocator, f.buf[0 .. data.len + 1], .{}));
    f.buf[43] ^= 1;
    try t.expectError(error.InvalidPng, decode(t.allocator, data, .{}));
    var g = Fixture.init(1, 1, 3);
    g.chunk("PLTE", &.{ 1, 2, 3 });
    g.rows(&.{ 0, 1 });
    try t.expectError(error.InvalidPng, decode(t.allocator, g.finish(), .{}));
    var h = Fixture.init(1, 1, 0);
    h.rows(&.{ 0, 1, 2 });
    try t.expectError(error.InvalidPng, decode(t.allocator, h.finish(), .{}));
    var k = Fixture.init(1, 1, 0);
    k.rows(&.{ 0, 1 });
    k.chunk("IDAT", &.{99});
    try t.expectError(error.InvalidPng, decode(t.allocator, k.finish(), .{}));
    var m = Fixture.init(1, 1, 0);
    m.rows(&.{ 0, 1 });
    m.chunk("tEXt", "Title\x00ignored");
    m.chunk("IDAT", "");
    try t.expectError(error.InvalidPng, decode(t.allocator, m.finish(), .{}));
}

test "PNG large decoded payload uses only row storage plus thumbnail from allocator" {
    // Python zlib.compress(bytes(257 * 256)), a dynamic Huffman block.
    const payload = "\x78\x9c\xed\xc1\x01\x01\x00\x00\x00\x80\x90\xfe\xaf\xee\x08\x0a" ++
        ("\x00" ** 63) ++ "\x18\x01\x0f\x00\x01";
    var f = Fixture.init(256, 256, 0);
    f.chunk("IDAT", payload);
    var workspace: [1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&workspace);
    var out = try decode(fixed.allocator(), f.finish(), .{ .max_width = 8, .max_height = 32 });
    defer out.deinit(fixed.allocator());
    try t.expectEqual(8, out.width);
    try t.expectEqual(8, out.height);
    try t.expect(std.mem.allEqual(u8, out.rgb, 0));
    var bad = Fixture.init(256, 256, 0);
    bad.chunk("IDAT", payload[0 .. payload.len - 1] ++ "\x00");
    try t.expectError(error.InvalidPng, decode(t.allocator, bad.finish(), .{}));
}

test "PNG full-page opt-in reduces all 32768 rows using a fixed buffer" {
    // zlib.compress(b'\x00\x00' * 16384 + b'\x00\xff' * 16384)
    const payload = "\x78\x9c\xed\xc1\x01\x01\x00\x00\x00\x82\x20\xff\x9f\xae\x23\x40\x01" ++
        ("\x00" ** 31) ++ "\x4d" ++ ("\x55" ** 31) ++ "\x3d\x1e\x10\xc3\xb2";
    var f = Fixture.init(1, 32768, 0);
    f.chunk("IDAT", payload);
    const bytes = f.finish();
    try t.expectError(error.ImageTooLarge, decode(t.allocator, bytes, .{}));
    var workspace: [32]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&workspace);
    var out = try decode(fixed.allocator(), bytes, .{ .allow_tall = true, .max_height = 3 });
    defer out.deinit(fixed.allocator());
    try t.expectEqual(1, out.width);
    try t.expectEqual(3, out.height);
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 128, 128, 128, 255, 255, 255 }, out.rgb);
}

test "PNG tall mode preserves source area, width and output limits" {
    const opts = Options{ .allow_tall = true };
    for ([_][2]u32{ .{ 1, 32769 }, .{ 8193, 1 }, .{ 513, 32768 }, .{ 0xffffffff, 0xffffffff } }) |size| {
        var f = Fixture.init(size[0], size[1], 0);
        try t.expectError(error.ImageTooLarge, decode(t.allocator, f.finish(), opts));
    }
    var f = Fixture.init(512, 32768, 0);
    const bytes = f.finish();
    // Exactly at the source area limit. The missing IDAT should be detected.
    try t.expectError(error.InvalidPng, decode(t.allocator, bytes, opts));
    try t.expectError(error.InvalidOptions, decode(t.allocator, bytes, .{ .allow_tall = true, .max_width = 1, .max_height = 8193 }));
    try t.expectError(error.InvalidOptions, decode(t.allocator, bytes, .{ .allow_tall = true, .max_width = 4096, .max_height = 2049 }));
}

test "exact decode flattens against the requested matte and never resizes" {
    var f = Fixture.init(2, 1, 6);
    f.rows(&.{ 0, 0, 128, 255, 0, 123, 234, 100, 255 });
    var result = try decodeExact(t.allocator, f.finish(), 0x987654);
    defer result.deinit(t.allocator);
    try t.expectEqual(2, result.width);
    try t.expectEqualSlices(u8, &.{ 0x98, 0x76, 0x54, 123, 234, 100 }, result.rgb);
    var oversized = Fixture.init(4096, 2049, 0);
    oversized.rows(&.{0});
    try t.expectError(error.ImageTooLarge, decodeExact(t.allocator, oversized.finish(), 0));
    try t.expectError(error.InvalidOptions, decodeExact(t.allocator, "", 0x1000000));
}

test "Paeth predictor agrees with nearest sample and PNG tie order" {
    // Translation does not affect any distance. Set the smallest sample
    // to zero in turn to cover all triplets without a 256^3 test.
    for (0..256) |x| for (0..256) |y| {
        const a: u8 = @intCast(x);
        const b: u8 = @intCast(y);
        for ([_]RGB{ .{ 0, a, b }, .{ a, 0, b }, .{ a, b, 0 } }) |v| {
            const p = @as(i16, v[0]) + v[1] - v[2];
            const left = @abs(p - v[0]);
            const up = @abs(p - v[1]);
            const diag = @abs(p - v[2]);
            const expected = if (left <= up and left <= diag) v[0] else if (up <= diag) v[1] else v[2];
            try t.expectEqual(expected, paeth(v[0], v[1], v[2]));
        }
    };
}

test "PNG scaled colors match exact RGB box integrals for all formats and filters" {
    var rng = std.Random.DefaultPrng.init(0x58c5719);
    const rand = rng.random();
    for ([_]u8{ 0, 2, 3, 4, 6 }, [_]usize{ 1, 3, 1, 2, 4 }) |format, channels| {
        for (0..16) |trial| {
            const w = rand.intRangeAtMost(u32, 1, 11);
            const h = rand.intRangeAtMost(u32, 1, 11);
            var f = Fixture.init(w, h, format);
            if (format == 3) {
                var palette: [768]u8 = undefined;
                rand.bytes(&palette);
                f.chunk("PLTE", &palette);
                f.chunk("tRNS", palette[0..128]);
            } else if (trial % 2 == 0) {
                if (format == 0) f.chunk("tRNS", &.{ 0, 0 });
                if (format == 2) f.chunk("tRNS", &.{ 0, 0, 0, 0, 0, 0 });
            }
            var data: [512]u8 = undefined;
            const stride = 1 + w * channels;
            const rows = data[0 .. h * stride];
            rand.bytes(rows);
            @memset(rows[1..][0..channels], 0);
            for (0..h) |y| rows[y * stride] = @intCast((trial + y) % 5);
            f.rows(rows);
            const bytes = f.finish();
            const bg = rand.int(u24);
            var src = try decodeExact(t.allocator, bytes, bg);
            defer src.deinit(t.allocator);
            var thumb = try decode(t.allocator, bytes, .{
                .max_width = rand.intRangeAtMost(u32, 1, w),
                .max_height = rand.intRangeAtMost(u32, 1, h),
                .background = bg,
            });
            defer thumb.deinit(t.allocator);

            // Directly sample the common integer lattice, with no shared
            // running sum, spill logic or row traversal from Band.
            for (0..thumb.height) |y| for (0..thumb.width) |x| {
                var total: Sum = @splat(0);
                for (0..h) |dy| for (0..w) |dx| {
                    const sy = (y * h + dy) / thumb.height;
                    const sx = (x * w + dx) / thumb.width;
                    for (0..3) |i| total[i] += src.rgb[(sy * w + sx) * 3 + i];
                };
                const area = w * h;
                for (0..3) |i| try t.expectEqual((total[i] + area / 2) / area, thumb.rgb[(y * thumb.width + x) * 3 + i]);
            };
        }
    }
}

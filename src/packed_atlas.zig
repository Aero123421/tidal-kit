//! A borrowed, validated table of fallback coverage at selected sizes.
//! TKA1 stores little-endian records in (size, scalar) order. One binary
//! search finds a mask without building an index or owning a file handle.
const std = @import("std");
const font = @import("typeface.zig");
const Self = @This();
const header = 8;
const stride = 20;
pub const max_bytes = 16 * 1024 * 1024;

bytes: []const u8,

/// The input must remain immutable and alive through the last lookup.
/// Validation reads O(number of records) bytes, independent of mask area.
pub fn init(bytes: []const u8) error{InvalidAtlas}!Self {
    if (bytes.len < header or bytes.len > max_bytes or
        !std.mem.eql(u8, bytes[0..6], "TKA1\x00\x00")) return error.InvalidAtlas;
    const count = read(u16, bytes, 6);
    if (count == 0 or count > 8192) return error.InvalidAtlas;
    var offset: usize = header + @as(usize, count) * stride;
    if (offset > bytes.len) return error.InvalidAtlas;

    var previous: u32 = 0;
    for (0..count) |i| {
        const row = record(bytes, i);
        const cp = read(u32, row, 0);
        const size = read(u16, row, 18);
        if (cp < 0xa0 or cp > 0x10ffff or (cp >= 0xd800 and cp <= 0xdfff) or
            size == 0 or size > 256) return error.InvalidAtlas;
        const key = keyOf(size, cp);
        if (key <= previous) return error.InvalidAtlas;
        previous = key;

        const w = read(u16, row, 8);
        const h = read(u16, row, 10);
        if (read(u32, row, 4) != offset or w > 512 or h > 512 or
            @abs(read(i16, row, 12)) > 512 or @abs(read(i16, row, 14)) > 512 or
            read(u16, row, 16) > 512 * 64) return error.InvalidAtlas;
        offset += @as(usize, w) * h;
        if (offset > bytes.len) return error.InvalidAtlas;
    }
    if (offset != bytes.len) return error.InvalidAtlas;
    return .{ .bytes = bytes };
}

/// The fallback borrows the atlas itself as well as its bytes.
pub fn fallback(self: *const Self) font.Fallback {
    return .{ .context = self, .lookup = lookup };
}

fn read(comptime T: type, bytes: []const u8, comptime at: usize) T {
    return std.mem.readInt(T, bytes[at..][0..@sizeOf(T)], .little);
}

fn record(bytes: []const u8, index: usize) *const [stride]u8 {
    return bytes[header + index * stride ..][0..stride];
}

fn keyOf(size: u16, cp: u32) u32 {
    return (@as(u32, size) << 21) | cp;
}

fn lookup(ctx: *const anyopaque, scalar: u21, size: f32, _: bool) ?font.Mask {
    const self: *const Self = @ptrCast(@alignCast(ctx));
    if (!(size >= 1 and size <= 256) or @trunc(size) != size) return null;
    const key = keyOf(@intFromFloat(size), scalar);
    var lo: usize = 0;
    var hi: usize = read(u16, self.bytes, 6);
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const row = record(self.bytes, mid);
        const at = keyOf(read(u16, row, 18), read(u32, row, 0));
        if (key == at) {
            const start = read(u32, row, 4);
            const w: usize = read(u16, row, 8);
            const h: usize = read(u16, row, 10);
            return .{
                .bytes = self.bytes[start..][0 .. w * h],
                .w = w,
                .h = h,
                .left = read(i16, row, 12),
                .top = read(i16, row, 14),
                .advance = @as(f32, @floatFromInt(read(u16, row, 16))) / 64,
            };
        }
        if (key < at) hi = mid else lo = mid + 1;
    }
    return null;
}

const two_sizes = "TKA1\x00\x00\x02\x00" ++
    "\x77\x6d\x00\x00\x30\x00\x00\x00\x03\x00\x02\x00\xff\xff\x02\x00\x10\x02\x10\x00" ++
    "\x77\x6d\x00\x00\x36\x00\x00\x00\x02\x00\x01\x00\x03\x00\xfe\xff\x20\x03\x18\x00" ++
    "\xff\x80\x00\x00\x40\xff\x22\x88";

test "borrowed atlas is exact-size, weight independent and unaligned" {
    const t = std.testing;
    var storage: [two_sizes.len + 1]u8 align(4) = undefined;
    @memcpy(storage[1..], two_sizes);
    const atlas = try init(storage[1..]);
    const f = atlas.fallback();
    const small = f.lookup(f.context, '海', 16, true).?;
    try t.expectEqualSlices(u8, two_sizes[48..54], small.bytes);
    try t.expectEqual(8.25, small.advance);
    try t.expectEqual(-1, small.left);
    try t.expectEqual(2, small.top);
    const large = f.lookup(f.context, '海', 24, false).?;
    try t.expectEqualSlices(u8, two_sizes[54..], large.bytes);
    try t.expectEqual(12.5, large.advance);
    try t.expectEqual(-2, large.top);
    for ([_]f32{ 0, 16.25, 23, 25, std.math.nan(f32) }) |size|
        try t.expect(f.lookup(f.context, '海', size, true) == null);
    try t.expect(f.lookup(f.context, '月', 16, false) == null);
}

test "reject every truncated prefix, holes, overlaps, invalid values and trailing data" {
    const t = std.testing;
    for (0..two_sizes.len) |len| try t.expectError(error.InvalidAtlas, init(two_sizes[0..len]));
    try t.expectError(error.InvalidAtlas, init(two_sizes ++ "\x00"));
    for ([_]struct { usize, u8 }{
        .{ 3, '2' }, .{ 4, 1 }, .{ 6, 0 }, .{ 7, 32 }, // version, reserved, count
        .{ 9, 0 }, .{ 9, 0xd8 }, .{ 10, 0x11 }, // ASCII, surrogate, > U+10ffff
        .{ 12, 49 }, .{ 13, 1 }, .{ 32, 53 }, .{ 32, 55 }, .{ 35, 0xff }, // offsets
        .{ 17, 3 }, .{ 19, 3 }, .{ 21, 0x80 }, .{ 23, 2 }, .{ 25, 0x80 }, // dimensions and metrics
        .{ 26, 0 }, .{ 27, 1 }, .{ 46, 15 }, .{ 46, 16 }, // size and order
    }) |change| {
        var broken = two_sizes.*;
        broken[change[0]] = change[1];
        try t.expectError(error.InvalidAtlas, init(&broken));
    }
}

//! RGB24 to SIXEL for terminals that support it. Each crop emits a single
//! transparent DCS. The caller owns terminal setup and recovery.
//! Crops of up to 256 colors retain each color to SIXEL's integer percent
//! precision. Larger palettes use adaptive RGB555 subdivision without dithering.
const std = @import("std");
const Image = @import("image.zig").Image;
const Rect = @import("core.zig").Rect;

pub const max_axis = 4096;
pub const max_pixels = 1024 * 1024;

/// An absolute pixel crop, displayed at a zero-based terminal cell.
pub const Region = struct { crop: Rect, column: usize, row: usize };

/// Reuse one encoder across frames. Do not copy it after reserving storage.
pub const Encoder = struct {
    allocator: std.mem.Allocator,
    scratch: ?*Scratch = null,

    pub fn init(allocator: std.mem.Allocator) Encoder {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Encoder) void {
        if (self.scratch) |s| self.allocator.destroy(s);
        self.scratch = null;
    }

    /// Allocate all workspace now, for example before entering raw mode.
    pub fn reserve(self: *Encoder) !void {
        if (self.scratch == null) self.scratch = try self.allocator.create(Scratch);
    }

    /// Emit a nonempty absolute crop in image pixels, without scaling.
    /// The whole source must fit max_axis per side and max_pixels in total.
    /// Validation and any initial allocation precede the first write.
    /// The image must remain unchanged until this call returns. Writer
    /// errors propagate and may leave the terminal inside a partial DCS.
    pub fn write(self: *Encoder, writer: anytype, image: Image, crop: Rect) !void {
        try validate(image);
        try checkCrop(image, crop);
        try self.reserve();
        const s = self.scratch.?;
        s.palette.build(image, crop, &s.quantizer);
        try s.encode(writer, image, crop);
    }

    /// Draw several parts of a picture around intervening text. Validate
    /// every crop and cursor position before output. Quantize the entire
    /// image once so colors stay unchanged when a menu opens or moves.
    /// Each packet starts with CUP. Restore the caret after the last one.
    pub fn writeRegions(self: *Encoder, writer: anytype, image: Image, regions: []const Region) !void {
        if (regions.len == 0) return;
        try validate(image);
        for (regions) |region| {
            try checkCrop(image, region.crop);
            if (region.row >= 65535 or region.column >= 65535) return error.InvalidPosition;
        }
        try self.reserve();
        const s = self.scratch.?;
        s.palette.build(image, .{ .w = image.w, .h = image.h }, &s.quantizer);
        for (regions) |region| {
            var buf: [16]u8 = undefined;
            try writer.writeAll(try std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ region.row + 1, region.column + 1 }));
            try s.encode(writer, image, region.crop);
        }
    }

    fn validate(image: Image) !void {
        _ = try Image.init(image.w, image.h, image.bytes);
        if (image.w > max_axis or image.h > max_axis or image.w * image.h > max_pixels)
            return error.InvalidImage;
    }

    fn checkCrop(image: Image, crop: Rect) !void {
        if (crop.w == 0 or crop.h == 0 or crop.w > image.w -| crop.x or crop.h > image.h -| crop.y)
            return error.InvalidCrop;
    }
};

// A single crop can use a local palette. A set of regions shares one
// palette over the whole image. Preserve flat colors before
// considering any histogram quantization. Slots store palette index + 1.
const Palette = struct {
    colors: [256]u32,
    len: usize,
    slots: [1024]u16,
    lookup: [bin_count]u8,
    exact: bool,

    fn slot(p: *const Palette, rgb: u32) usize {
        var i: usize = (rgb *% 0x9e3779b9) >> 22;
        while (p.slots[i] != 0 and p.colors[p.slots[i] - 1] != rgb)
            i = (i + 1) % p.slots.len;
        return i;
    }

    fn build(p: *Palette, image: Image, crop: Rect, quantizer: *Quantizer) void {
        @memset(&p.slots, 0);
        p.len = 0;
        p.exact = true;
        for (crop.y..crop.y + crop.h) |y| {
            for (crop.x..crop.x + crop.w) |x| {
                const rgb = image.pixel(x, y);
                const i = p.slot(rgb);
                if (p.slots[i] != 0) continue;
                if (p.len == p.colors.len) {
                    p.exact = false;
                    return quantizer.build(image, crop, p);
                }
                p.colors[p.len] = rgb;
                p.len += 1;
                p.slots[i] = @intCast(p.len);
            }
        }
    }

    fn index(p: *const Palette, rgb: u32) u8 {
        // Compute indices first. Zig 0.14 may snapshot the entire array
        // before evaluating a function call in a subscript.
        if (p.exact) {
            const i = p.slot(rgb);
            return @intCast(p.slots[i] - 1);
        }
        const i = bin(rgb);
        return p.lookup[i];
    }
};

// RGB555 histogram with a zero border for summed-volume queries. The four
// moments are full-resolution channel sums and population. Even four added
// corners fit in u32 at max_pixels.
const side = 33;
const bin_count = side * side * side;
const Sums = @Vector(4, u32);
const zero: Sums = @splat(0);

fn offset(r: usize, g: usize, b: usize) usize {
    return (r * side + g) * side + b;
}

fn bin(rgb: u32) usize {
    return offset(1 + (rgb >> 19), 1 + ((rgb >> 11) & 31), 1 + ((rgb >> 3) & 31));
}

const Box = struct {
    // Lower bound excluded, upper bound included.
    lo: [3]usize = @splat(0),
    hi: [3]usize = @splat(32),
};

const Cut = struct {
    gain: f64 = 0,
    axis: usize = 0,
    at: usize = 0,
};

const Quantizer = struct {
    bins: [bin_count]Sums,
    boxes: [256]Box,
    cuts: [256]Cut,

    fn accumulate(q: *Quantizer, image: Image, crop: Rect) void {
        @memset(&q.bins, zero);
        for (crop.y..crop.y + crop.h) |y| {
            for (crop.x..crop.x + crop.w) |x| {
                const rgb = image.pixel(x, y);
                q.bins[bin(rgb)] += .{ rgb >> 16, (rgb >> 8) & 255, rgb & 255, 1 };
            }
        }
        for (1..side) |r| {
            var plane: [side]Sums = @splat(zero);
            for (1..side) |g| {
                var line = zero;
                for (1..side) |b| {
                    const i = offset(r, g, b);
                    line += q.bins[i];
                    plane[b] += line;
                    q.bins[i] = q.bins[i - side * side] + plane[b];
                }
            }
        }
    }

    fn sums(q: *const Quantizer, box: Box) Sums {
        const r, const g, const b = box.hi;
        const x, const y, const z = box.lo;
        const v = &q.bins;
        return (v[offset(r, g, b)] + v[offset(x, y, b)] + v[offset(r, y, z)] + v[offset(x, g, z)]) -
            (v[offset(x, g, b)] + v[offset(r, y, b)] + v[offset(r, g, z)] + v[offset(x, y, z)]);
    }

    // Splitting a box preserves the sum of squared sample values. The
    // decrease in squared error is therefore the increase in this score.
    fn score(v: Sums) f64 {
        const r: f64 = @floatFromInt(v[0]);
        const g: f64 = @floatFromInt(v[1]);
        const b: f64 = @floatFromInt(v[2]);
        return (r * r + g * g + b * b) / @as(f64, @floatFromInt(v[3]));
    }

    fn bestCut(q: *const Quantizer, box: Box) Cut {
        const total = q.sums(box);
        var best = Cut{};
        const initial = score(total);
        for (0..3) |axis| {
            var left = box;
            for (box.lo[axis] + 1..box.hi[axis]) |at| {
                left.hi[axis] = at;
                const a = q.sums(left);
                if (a[3] == 0 or a[3] == total[3]) continue;
                const gain = score(a) + score(total - a) - initial;
                if (gain > best.gain) best = .{ .gain = gain, .axis = axis, .at = at };
            }
        }
        return best;
    }

    fn build(q: *Quantizer, image: Image, crop: Rect, palette: *Palette) void {
        q.accumulate(image, crop);
        q.boxes[0] = .{};
        q.cuts[0] = q.bestCut(q.boxes[0]);
        var n: usize = 1;
        while (n < 256) : (n += 1) {
            var best: usize = 0;
            for (1..n) |i| {
                if (q.cuts[i].gain > q.cuts[best].gain) best = i;
            }
            const cut = q.cuts[best];
            if (cut.gain == 0) break;
            q.boxes[n] = q.boxes[best];
            q.boxes[best].hi[cut.axis] = cut.at;
            q.boxes[n].lo[cut.axis] = cut.at;
            q.cuts[best] = q.bestCut(q.boxes[best]);
            q.cuts[n] = q.bestCut(q.boxes[n]);
        }
        palette.len = n;
        for (q.boxes[0..n], 0..) |box, i| {
            const s = q.sums(box);
            const mean = (s + @as(Sums, @splat(s[3] / 2))) / @as(Sums, @splat(s[3]));
            palette.colors[i] = (mean[0] << 16) | (mean[1] << 8) | mean[2];
            for (box.lo[0] + 1..box.hi[0] + 1) |r| {
                for (box.lo[1] + 1..box.hi[1] + 1) |g| {
                    const start = offset(r, g, box.lo[2] + 1);
                    @memset(palette.lookup[start..][0 .. box.hi[2] - box.lo[2]], @intCast(i));
                }
            }
        }
    }
};

// One node per nonempty (color, column) pair in the six-row band.
// Appending columns in order avoids a full raster pass for each color.
const none = std.math.maxInt(u16);
const Node = struct { x: u16, next: u16 = none, mask: u8 };
const Band = struct {
    nodes: [6 * max_axis]Node,
    heads: [256]u16,
    tails: [256]u16,

    fn collect(band: *Band, image: Image, crop: Rect, row: usize, palette: *const Palette) void {
        @memset(band.heads[0..palette.len], none);
        var count: u16 = 0;
        const height = @min(6, crop.h - row);
        for (0..crop.w) |x| {
            for (0..height) |dy| {
                const color = palette.index(image.pixel(crop.x + x, crop.y + row + dy));
                const bit = @as(u8, 1) << @intCast(dy);
                if (band.heads[color] == none) {
                    band.heads[color] = count;
                } else {
                    const last = &band.nodes[band.tails[color]];
                    if (last.x == x) {
                        last.mask |= bit;
                        continue;
                    }
                    last.next = count;
                }
                band.nodes[count] = .{ .x = @intCast(x), .mask = bit };
                band.tails[color] = count;
                count += 1;
            }
        }
    }

    fn emit(band: *const Band, out: *Buffer, writer: anytype, colors: usize) !void {
        var first = true;
        for (band.heads[0..colors], 0..) |head, color| {
            if (head == none) continue;
            try out.room(writer, 5);
            if (!first) out.byte('$');
            first = false;
            out.byte('#');
            out.number(color);
            var link = head;
            var x: usize = 0;
            while (link != none) {
                const node = band.nodes[link];
                if (node.x > x) try out.run(writer, '?', node.x - x);
                x = node.x + 1;
                link = node.next;
                while (link != none) {
                    const next = band.nodes[link];
                    if (next.x != x or next.mask != node.mask) break;
                    x += 1;
                    link = next.next;
                }
                try out.run(writer, '?' + node.mask, x - node.x);
            }
        }
    }
};

const Buffer = struct {
    bytes: [12 * 1024]u8,
    len: usize,

    fn flush(out: *Buffer, writer: anytype) !void {
        if (out.len != 0) try writer.writeAll(out.bytes[0..out.len]);
        out.len = 0;
    }

    fn room(out: *Buffer, writer: anytype, comptime n: usize) !void {
        if (out.len + n > out.bytes.len) try out.flush(writer);
    }

    fn byte(out: *Buffer, c: u8) void {
        out.bytes[out.len] = c;
        out.len += 1;
    }

    fn text(out: *Buffer, s: []const u8) void {
        @memcpy(out.bytes[out.len..][0..s.len], s);
        out.len += s.len;
    }

    fn number(out: *Buffer, value: usize) void {
        if (value >= 1000) out.byte('0' + @as(u8, @intCast(value / 1000)));
        if (value >= 100) out.byte('0' + @as(u8, @intCast(value / 100 % 10)));
        if (value >= 10) out.byte('0' + @as(u8, @intCast(value / 10 % 10)));
        out.byte('0' + @as(u8, @intCast(value % 10)));
    }

    fn run(out: *Buffer, writer: anytype, c: u8, count: usize) !void {
        var left = count;
        while (left != 0) {
            try out.room(writer, 5);
            const n = @min(255, left);
            if (n > 3) {
                out.byte('!');
                out.number(n);
                out.byte(c);
            } else for (0..n) |_| out.byte(c);
            left -= n;
        }
    }

    fn begin(out: *Buffer, crop: Rect, palette: *const Palette) void {
        // Square pixels, transparent background. Header and up to 256
        // palette definitions (at most 18 bytes each) fit one fresh buffer.
        out.len = 0;
        out.text("\x1bP7;1;0q\"1;1;");
        out.number(crop.w);
        out.byte(';');
        out.number(crop.h);
        for (palette.colors[0..palette.len], 0..) |rgb, i| {
            out.byte('#');
            out.number(i);
            out.text(";2");
            inline for (.{ 16, 8, 0 }) |shift| {
                out.byte(';');
                out.number((((rgb >> shift) & 255) * 100 + 127) / 255);
            }
        }
    }
};

const Scratch = struct {
    palette: Palette,
    quantizer: Quantizer,
    band: Band,
    out: Buffer,

    fn encode(s: *Scratch, writer: anytype, image: Image, crop: Rect) !void {
        s.out.begin(crop, &s.palette);
        var row: usize = 0;
        while (row < crop.h) : (row += 6) {
            if (row != 0) {
                try s.out.room(writer, 1);
                s.out.byte('-');
            }
            s.band.collect(image, crop, row, &s.palette);
            try s.band.emit(&s.out, writer, s.palette.len);
        }
        try s.out.room(writer, 2);
        s.out.text("\x1b\\");
        try s.out.flush(writer);
    }
};

const t = std.testing;

test "SIXEL square pixels with transparent short last band" {
    var encoder = Encoder.init(t.allocator);
    defer encoder.deinit();
    var bytes: [256]u8 = undefined;
    var target = std.io.fixedBufferStream(&bytes);
    const image = try Image.init(1, 7, &([_]u8{ 255, 128, 0 } ** 7));
    try encoder.write(target.writer(), image, .{ .w = 1, .h = 7 });
    try t.expectEqualStrings("\x1bP7;1;0q\"1;1;1;7#0;2;100;50;0#0~-#0@\x1b\\", target.getWritten());
}

test "SIXEL absolute crop uses only its own colors, masks and transparent skips" {
    const red = [3]u8{ 255, 0, 0 };
    const green = [3]u8{ 0, 255, 0 };
    const blue = [3]u8{ 0, 0, 255 };
    const white = [3]u8{ 255, 255, 255 };
    const data = [3][5][3]u8{
        @splat(white),
        .{ white, red, green, red, white },
        .{ white, green, green, blue, white },
    };
    const image = try Image.init(5, 3, std.mem.asBytes(&data));
    var encoder = Encoder.init(t.allocator);
    defer encoder.deinit();
    var bytes: [256]u8 = undefined;
    var target = std.io.fixedBufferStream(&bytes);
    try encoder.write(target.writer(), image, .{ .x = 1, .y = 1, .w = 3, .h = 2 });
    try t.expectEqualStrings("\x1bP7;1;0q\"1;1;3;2#0;2;100;0;0#1;2;0;100;0#2;2;0;0;100#0@?@$#1AB$#2??A\x1b\\", target.getWritten());
}

test "SIXEL splits runs at 255, including a maximum width band" {
    var encoder = Encoder.init(t.allocator);
    defer encoder.deinit();
    const image = try Image.init(max_axis, 1, &([_]u8{0} ** (max_axis * 3)));
    var buf: [256]u8 = undefined;
    for ([_]usize{ 255, 256, 258, 259, max_axis }, [_][]const u8{
        "!255@", "!255@@", "!255@@@@", "!255@!4@", "!255@" ** 16 ++ "!16@",
    }) |width, runs| {
        var target = std.io.fixedBufferStream(&buf);
        try encoder.write(target.writer(), image, .{ .w = width, .h = 1 });
        const bytes = target.getWritten();
        const start = std.mem.indexOf(u8, bytes, "#0!") orelse return error.MissingRun;
        try t.expectEqualStrings(runs, bytes[start + 2 .. bytes.len - 2]);
    }
}

test "SIXEL invalid input and allocation failures cannot start a DCS" {
    var fail = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var encoder = Encoder.init(fail.allocator());
    defer encoder.deinit();
    const image = try Image.init(1, 1, &.{ 1, 2, 3 });
    const all = Rect{ .w = 1, .h = 1 };
    var buf: [256]u8 = undefined;
    var target = std.io.fixedBufferStream(&buf);
    const writer = target.writer();
    for ([_]Rect{ .{}, .{ .x = 1, .w = 1, .h = 1 }, .{ .w = 1, .h = 2 }, .{ .y = std.math.maxInt(usize), .w = 1, .h = 1 } }) |bad| {
        try t.expectError(error.InvalidCrop, encoder.write(writer, image, bad));
    }
    const data = try t.allocator.alloc(u8, 1025 * 1024 * 3);
    defer t.allocator.free(data);
    for ([_]Image{
        .{ .w = 1, .h = 1, .bytes = &.{} },
        .{ .w = std.math.maxInt(usize), .h = 2, .bytes = image.bytes },
        try Image.init(1, 4097, data[0 .. 4097 * 3]),
        try Image.init(1025, 1024, data),
    }) |bad| {
        try t.expectError(error.InvalidImage, encoder.write(writer, bad, all));
    }
    try t.expectError(error.OutOfMemory, encoder.reserve());
    try t.expectError(error.OutOfMemory, encoder.write(writer, image, all));
    try t.expectEqual(0, target.pos);
}

test "SIXEL preserves 256 colors in one coarse bin and averages a 257th" {
    var encoder = Encoder.init(t.allocator);
    defer encoder.deinit();
    try encoder.reserve();
    var bytes: [257 * 3]u8 = undefined;
    const image = try Image.init(257, 1, &bytes);
    for (0..257) |i| {
        bytes[3 * i ..][0..3].* = .{ @intCast(i % 8), @intCast(i / 8 % 8), @intCast(i / 64) };
    }
    try encoder.write(std.io.null_writer, image, .{ .w = 256, .h = 1 });
    const p = &encoder.scratch.?.palette;
    try t.expect(p.exact and p.len == 256);
    for (0..256) |x| {
        const rgb = image.pixel(x, 0);
        try t.expectEqual(rgb, p.colors[p.index(rgb)]);
    }
    try encoder.write(std.io.null_writer, image, .{ .w = 257, .h = 1 });
    try t.expect(!p.exact and p.len == 1);
    try t.expectEqual(0x030302, p.colors[0]);
}

test "SIXEL adaptive palette limits gradient error" {
    var encoder = Encoder.init(t.allocator);
    defer encoder.deinit();
    var bytes: [64 * 64 * 3]u8 = undefined;
    for (0..64) |y| {
        for (0..64) |x| {
            const i = (y * 64 + x) * 3;
            bytes[i..][0..3].* = .{ @intCast(x * 4), @intCast(y * 4), @intCast((x + y) * 2) };
        }
    }
    const image = try Image.init(64, 64, &bytes);
    try encoder.write(std.io.null_writer, image, .{ .w = 64, .h = 64 });
    const p = &encoder.scratch.?.palette;
    try t.expect(!p.exact and p.len == 256);
    var error2: usize = 0;
    for (0..64) |y| {
        for (0..64) |x| {
            const rgb = image.pixel(x, y);
            const mapped = p.colors[p.index(rgb)];
            inline for (.{ 0, 8, 16 }) |shift| {
                const actual = (mapped >> shift) & 255;
                const expected = (rgb >> shift) & 255;
                const diff = @max(actual, expected) - @min(actual, expected);
                error2 += diff * diff;
            }
        }
    }
    try t.expect(error2 < 8 * 8 * bytes.len);
}

test "SIXEL bounded writes and clean reuse after a mid-frame error" {
    const Sink = struct {
        calls: usize = 0,
        last_len: usize = 0,
        limit: usize = 1,
        hash: std.hash.Wyhash = std.hash.Wyhash.init(1),

        pub fn writeAll(self: *@This(), bytes: []const u8) !void {
            if (self.calls == self.limit) return error.Disconnected;
            if (self.calls > 0) try t.expect(self.last_len >= 8192);
            try t.expect(bytes.len != 0 and bytes.len <= 16384);
            self.calls += 1;
            self.last_len = bytes.len;
            self.hash.update(bytes);
        }
    };
    try t.expect(@sizeOf(Scratch) <= 1280 * 1024);
    var once = t.FailingAllocator.init(t.allocator, .{ .fail_index = 1 });
    var encoder = Encoder.init(once.allocator());
    defer encoder.deinit();
    try encoder.reserve();
    try encoder.reserve();
    const data = try t.allocator.alloc(u8, max_axis * 6 * 3);
    defer t.allocator.free(data);
    var rng = std.Random.DefaultPrng.init(19);
    rng.random().bytes(data);
    const image = try Image.init(max_axis, 6, data);
    const crop = Rect{ .w = max_axis, .h = 6 };
    var broken = Sink{};
    try t.expectError(error.Disconnected, encoder.write(&broken, image, crop));
    try t.expectEqual(1, broken.calls);
    var a = Sink{ .limit = 32 };
    var b = a;
    try encoder.write(&a, image, crop);
    try encoder.write(&b, image, crop);
    try t.expect(a.calls > 1 and a.calls == b.calls);
    try t.expectEqual(a.hash.final(), b.hash.final());
}

test "SIXEL region plans reject invalid trailing commands before output and keep a common palette" {
    var encoder = Encoder.init(t.allocator);
    defer encoder.deinit();
    var wire = std.ArrayList(u8).init(t.allocator);
    defer wire.deinit();
    const im = try Image.init(2, 1, &.{ 255, 0, 0, 0, 255, 0 });
    const left = Region{ .crop = .{ .w = 1, .h = 1 }, .column = 0, .row = 9 };
    var right = Region{ .crop = .{ .x = 2, .w = 1, .h = 1 }, .column = 65534, .row = 65534 };
    try t.expectError(error.InvalidCrop, encoder.writeRegions(wire.writer(), im, &.{ left, right }));
    right.crop.x = 1;
    right.column += 1;
    try t.expectError(error.InvalidPosition, encoder.writeRegions(wire.writer(), im, &.{ left, right }));
    try encoder.writeRegions(wire.writer(), im, &.{});
    try t.expectEqual(0, wire.items.len);
    try t.expect(encoder.scratch == null);
    right.column -= 1;
    try encoder.writeRegions(wire.writer(), im, &.{ left, right });
    const header = "\x1bP7;1;0q\"1;1;1;1#0;2;100;0;0#1;2;0;100;0";
    try t.expectEqualStrings("\x1b[10;1H" ++ header ++ "#0@\x1b\\" ++
        "\x1b[65535;65535H" ++ header ++ "#1@\x1b\\", wire.items);
}

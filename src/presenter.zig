//! A terminal backend for RGB24 frames. Use one Presenter per alternate screen.
//! All state is inline. The host owns the writer, raw mode, timing and input.
//! No capability queries, file transfers or allocator are required.
const std = @import("std");
const builtin = @import("builtin");
const zlib = @import("tile_zlib.zig");
const Image = @import("image.zig").Image;
const Rect = @import("core.zig").Rect;
const visibility = @import("image_visibility.zig");
const terminal = @import("terminal.zig");
const posix = std.posix;

const max_axis = 16;
pub const max_tiles = max_axis * max_axis;
const sync_begin = "\x1b[?2026h";
const sync_end = "\x1b[?2026l";
const st = "\x1b\\";

const environment = @import("environment.zig");

pub const Hints = struct {
    tty: bool,
    term: []const u8 = "",
    program: []const u8 = "",
    kitty_window: bool = false,
    no_color: bool = false,
    remote: bool = false,
    multiplexer: bool = false,

    /// Pure policy for applications which already collect their own environment.
    pub fn supportsKitty(h: Hints) bool {
        if (!h.tty or h.remote or h.multiplexer or h.no_color) return false;
        const eq = std.ascii.eqlIgnoreCase;
        if (eq(h.term, "dumb") or eq(h.term, "linux") or
            std.ascii.startsWithIgnoreCase(h.term, "screen") or
            std.ascii.startsWithIgnoreCase(h.term, "tmux")) return false;
        return eq(h.term, "xterm-kitty") or eq(h.term, "xterm-ghostty") or
            eq(h.program, "ghostty") or eq(h.program, "kitty") or h.kitty_window;
    }
};

/// Conservative local hints. WezTerm, multiplexers, SSH and unknown terminals
/// can use the explicit pixel path when the host knows support is available.
pub fn autoKitty() bool {
    if (comptime builtin.os.tag == .freestanding or builtin.os.tag == .wasi) return false;
    var term: [96]u8 = undefined;
    var program: [96]u8 = undefined;
    return (Hints{
        .tty = std.io.getStdOut().isTty(),
        .term = environment.get("TERM", &term),
        .program = environment.get("TERM_PROGRAM", &program),
        .kitty_window = environment.has("KITTY_WINDOW_ID"),
        .no_color = environment.has("NO_COLOR"),
        .remote = environment.remote(),
        .multiplexer = environment.multiplexer(),
    }).supportsKitty();
}

/// Pixel extent of the same stdout grid, if the kernel knows it. No terminal
/// query or read from stdin. Reject stale geometry if a resize raced the call.
pub fn pixelSize(cols: usize, rows: usize) ?terminal.Size {
    if (comptime builtin.os.tag != .linux and builtin.os.tag != .macos) return null;
    if (cols == 0 or rows == 0) return null;
    var ws: posix.winsize = std.mem.zeroes(posix.winsize);
    while (true) {
        const rc = if (builtin.os.tag == .linux and !builtin.link_libc)
            std.os.linux.ioctl(posix.STDOUT_FILENO, posix.T.IOCGWINSZ, @intFromPtr(&ws))
        else
            std.c.ioctl(posix.STDOUT_FILENO, posix.T.IOCGWINSZ, &ws);
        switch (posix.errno(rc)) {
            .SUCCESS => return if (ws.col == cols and ws.row == rows and ws.xpixel >= cols and ws.ypixel >= rows)
                .{ .w = ws.xpixel, .h = ws.ypixel }
            else
                null,
            .INTR => continue,
            else => return null,
        }
    }
}

/// Pixel and cell edges are required to coincide. Partition only on multiples
/// of the smallest shared unit, even for non-integer device scale factors.
const Axis = struct {
    units: usize,
    cell_step: usize,
    pixel_step: usize,
    count: usize,

    fn init(cells: usize, pixels: usize, desired: usize, tiled: bool) Axis {
        const units = std.math.gcd(cells, pixels);
        const count = if (tiled) @min(max_axis, units, (cells + desired - 1) / desired) else 1;
        return .{ .units = units, .cell_step = cells / units, .pixel_step = pixels / units, .count = count };
    }
    const Range = struct { cell: usize, cells: usize, pixel: usize, pixels: usize };
    fn range(axis: Axis, slot: usize) Range {
        const start = slot * axis.units / axis.count;
        const len = (slot + 1) * axis.units / axis.count - start;
        return .{
            .cell = start * axis.cell_step,
            .cells = len * axis.cell_step,
            .pixel = start * axis.pixel_step,
            .pixels = len * axis.pixel_step,
        };
    }
};

const Layout = struct {
    first_id: u32,
    origin_x: usize,
    origin_y: usize,
    x: Axis,
    y: Axis,

    fn init(image: Image, cols: usize, rows: usize, p: *const Presenter) !Layout {
        _ = try Image.init(image.w, image.h, image.bytes);
        if (cols == 0 or rows == 0 or cols > 8192 or rows > 8192 or cols * rows > 1 << 20)
            return error.InvalidPlacement;
        if (p.origin_x > 8192 - cols or p.origin_y > 8192 - rows) return error.InvalidPlacement;
        const result = Layout{
            .origin_x = p.origin_x,
            .origin_y = p.origin_y,
            .x = Axis.init(cols, image.w, 14, p.tiled),
            .y = Axis.init(rows, image.h, 7, p.tiled),
            .first_id = p.first_id,
        };
        if (p.first_id == 0 or std.math.maxInt(u32) - p.first_id < result.count() - 1)
            return error.InvalidImageId;
        return result;
    }
    fn count(l: Layout) usize {
        return l.x.count * l.y.count;
    }
    fn tile(l: Layout, index: usize) Tile {
        var x = l.x.range(index % l.x.count);
        var y = l.y.range(index / l.x.count);
        x.cell += l.origin_x;
        y.cell += l.origin_y;
        return .{
            .id = l.first_id + @as(u32, @intCast(index)),
            .x = x,
            .y = y,
        };
    }
};

const Tile = struct {
    x: Axis.Range,
    y: Axis.Range,
    id: u32,

    fn row(t: Tile, im: Image, y: usize) []const u8 {
        const start = ((y + t.y.pixel) * im.w + t.x.pixel) * 3;
        return im.bytes[start..][0 .. t.x.pixels * 3];
    }

    fn digest(t: Tile, im: Image) u64 {
        var hash = std.hash.Wyhash.init(0);
        for (0..t.y.pixels) |y| hash.update(t.row(im, y));
        return hash.final();
    }

    const chunk_size = 3072; // 4096 Base64 bytes, no interior padding
    const more = "q=2,m=1;";
    const done = "q=2,m=0;";
    const compression = "o=z,";

    /// One writer call per command including cursor positioning on the first.
    fn emit(t: Tile, writer: anytype, bytes: []const u8, first: bool, last: bool, compressed: bool) !usize {
        var packet: [4096 + 128]u8 = undefined;
        const prefix = if (first)
            std.fmt.bufPrint(&packet, "\x1b[{d};{d}H\x1b_Ga=T,f=24,s={d},v={d},i={d},p=1,c={d},r={d},C=1,{s}", .{
                t.y.cell + 1,                        t.x.cell + 1, t.x.pixels, t.y.pixels, t.id, t.x.cells, t.y.cells,
                if (compressed) compression else "",
            }) catch unreachable
        else
            std.fmt.bufPrint(&packet, "\x1b_G", .{}) catch unreachable;
        const suffix = if (last) done else more;
        var used = prefix.len;
        @memcpy(packet[used..][0..suffix.len], suffix);
        used += suffix.len;
        used += std.base64.standard.Encoder.encode(packet[used..], bytes).len;
        @memcpy(packet[used..][0..st.len], st);
        used += st.len;
        try writer.writeAll(packet[0..used]);
        return used;
    }

    fn send(t: Tile, im: Image, writer: anytype) !usize {
        var count: usize = 0;
        var src: [chunk_size]u8 = undefined;
        var y: usize = 0;
        var x: usize = 0;
        while (y < t.y.pixels) {
            var len: usize = 0;
            while (len < src.len and y < t.y.pixels) {
                const scan = t.row(im, y);
                const n = @min(src.len - len, scan.len - x);
                @memcpy(src[len..][0..n], scan[x..][0..n]);
                len += n;
                x += n;
                if (x == scan.len) {
                    x = 0;
                    y += 1;
                }
            }
            count += try t.emit(writer, src[0..len], count == 0, y == t.y.pixels, false);
        }
        return count;
    }

    /// Stage the entire tile before committing to compressed transmission.
    /// Full-width tiles already have contiguous scanlines.
    fn encode(t: Tile, im: Image, scratch: []u8) ?[]const u8 {
        const stride = t.x.pixels * 3;
        const size = stride * t.y.pixels;
        if (stride == im.w * 3) {
            const start = t.y.pixel * stride;
            return zlib.encode(im.bytes[start..][0..size], stride, scratch);
        }
        // Prefer contiguous runs across row boundaries when space permits.
        // On a tight budget, reserve all scratch for the encoded stream.
        if (scratch.len < size + (size - size / 16)) {
            const start = (t.y.pixel * im.w + t.x.pixel) * 3;
            return zlib.encodeRows(im.bytes[start..], im.w * 3, stride, t.y.pixels, scratch);
        }
        for (0..t.y.pixels) |y| @memcpy(scratch[y * stride ..][0..stride], t.row(im, y));
        return zlib.encode(scratch[0..size], stride, scratch[size..]);
    }

    // Variable wire cost excludes the common first command header and trailer.
    fn cost(n: usize) usize {
        return ((n + 2) / 3) * 4 + (n - 1) / chunk_size * ("\x1b_G" ++ more ++ st).len;
    }

    fn sendAdaptive(t: Tile, im: Image, writer: anytype, scratch: []u8, stats: *Stats) !void {
        const encoded = t.encode(im, scratch) orelse {
            stats.bytes += try t.send(im, writer);
            return;
        };
        var offset: usize = 0;
        while (offset < encoded.len) {
            const end = @min(offset + chunk_size, encoded.len);
            stats.bytes += try t.emit(writer, encoded[offset..end], offset == 0, end == encoded.len, true);
            offset = end;
        }
        stats.compressed += 1;
        stats.saved_bytes += cost(t.x.pixels * t.y.pixels * 3) - cost(encoded.len) - compression.len;
    }
};

pub const Stats = struct {
    tiles: usize = 0,
    sent: usize = 0,
    /// Explicit crop placements of already transferred images.
    placed: usize = 0,
    deleted: usize = 0,
    bytes: usize = 0,
    /// Number of transmitted tiles sent as zlib instead of raw RGB.
    compressed: usize = 0,
    /// Wire bytes avoided by compression, including Base64 and chunk overhead.
    saved_bytes: usize = 0,
};

/// Treat as a single owner. Reserve [first_id, first_id + max_tiles) in the
/// alternate screen for each presenter. Mutating first_id also retires old IDs.
pub const Presenter = struct {
    first_id: u32 = 0x54494400,
    /// Zero-based cell coordinates relative to the screen, independent of
    /// the size (cols, rows) passed to present().
    origin_x: usize = 0,
    origin_y: usize = 0,
    tiled: bool = true,
    synchronized: bool = true,
    last: Stats = .{},

    active: ?Layout = null,
    owned: usize = 0,
    stamps: [max_tiles]u64 = undefined,
    visible: visibility.Storage = undefined,
    visible_count: usize = 0,
    stale: bool = false,
    repair: bool = false,
    syncing: bool = false,

    /// Call after a complete frame was dropped or the screen was cleared.
    pub fn invalidate(self: *Presenter) void {
        self.stale = true;
    }

    /// Use after a failed external flush if a partial command may have reached
    /// the terminal. In-method failures select this recovery path automatically.
    pub fn interrupted(self: *Presenter) void {
        self.repair = true;
    }

    fn write(self: *Presenter, writer: anytype, bytes: []const u8) !void {
        try writer.writeAll(bytes);
        self.last.bytes += bytes.len;
    }

    fn begin(self: *Presenter, writer: anytype) !void {
        if (self.synchronized and !self.syncing) {
            self.syncing = true;
            try self.write(writer, sync_begin);
        }
    }

    fn end(self: *Presenter, writer: anytype) !void {
        if (self.syncing) {
            try self.write(writer, sync_end);
            self.syncing = false;
        }
    }

    fn release(self: *Presenter, writer: anytype) !void {
        if (self.active) |l| {
            var packet: [64]u8 = undefined;
            for (0..self.owned) |i| {
                const id = l.first_id + @as(u32, @intCast(i));
                const bytes = std.fmt.bufPrint(&packet, "\x1b_Ga=d,d=I,i={d},q=2;\x1b\\", .{id}) catch unreachable;
                try self.write(writer, bytes);
                self.last.deleted += 1;
            }
        }
        self.active = null;
        self.owned = 0;
        self.visible_count = 0;
    }

    fn recover(self: *Presenter, writer: anytype) !void {
        if (!self.repair) return;
        // Finish an interrupted APC before any CUP or delete command. A
        // targeted delete also aborts a partially transmitted chunked image.
        try self.write(writer, st);
        if (self.syncing or self.synchronized) {
            self.syncing = true;
            try self.end(writer);
        }
        try self.release(writer);
        self.repair = false;
    }

    /// A changed geometry repaints every tile. A stationary frame emits
    /// nothing, including cursor or synchronization commands.
    pub fn present(self: *Presenter, writer: anytype, image: Image, cols: usize, rows: usize) !void {
        return self.presentFrame(writer, image, cols, rows, false, &.{}, &.{});
    }

    /// Draw visible parts of an RGB pane. Up to 16 disjoint rectangles in
    /// cells, relative to this placement. An empty slice means the entire
    /// pane. Partial panes require integral source pixels per cell. Reusing
    /// an unchanged tile sends placement commands only when its crops move.
    pub fn presentVisible(self: *Presenter, writer: anytype, image: Image, cols: usize, rows: usize, visible: []const Rect) !void {
        return self.presentFrame(writer, image, cols, rows, false, &.{}, visible);
    }

    /// As present(), with adaptive lossless zlib for each dirty tile. Use
    /// caller-owned scratch independent of the source and writer. One RGB
    /// frame's worth normally suffices. Short buffers fall back to raw.
    pub fn presentCompressed(self: *Presenter, writer: anytype, image: Image, cols: usize, rows: usize, scratch: []u8) !void {
        return self.presentFrame(writer, image, cols, rows, true, scratch, &.{});
    }

    fn presentFrame(self: *Presenter, writer: anytype, image: Image, cols: usize, rows: usize, comptime compress: bool, scratch: []u8, visible: []const Rect) !void {
        const next = try Layout.init(image, cols, rows, self);
        if (visible.len != 0 and (image.w % cols != 0 or image.h % rows != 0 or
            !visibility.valid(visible, cols, rows))) return error.InvalidPlacement;
        if (compress and scratch.len != 0) {
            const dest = @intFromPtr(scratch.ptr);
            const src = @intFromPtr(image.bytes.ptr);
            if (if (src <= dest) dest - src < image.bytes.len else src - dest < scratch.len)
                return error.OverlappingScratch;
        }
        self.last = .{ .tiles = next.count() };
        errdefer self.repair = true;
        try self.recover(writer);
        const full = self.stale or if (self.active) |old| !std.meta.eql(old, next) else true;
        if (full) {
            try self.begin(writer);
            try self.release(writer);
            self.active = next;
        }
        const previous = self.visible[0..self.visible_count];
        const moved = !visibility.same(previous, visible);
        for (0..next.count()) |index| {
            const tile = next.tile(index);
            const digest = tile.digest(image);
            const dirty = full or self.stamps[index] != digest;
            if (!dirty and !moved) continue;
            if (dirty) {
                try self.begin(writer);
                self.owned = @max(self.owned, index + 1);
                if (compress) {
                    try tile.sendAdaptive(image, writer, scratch, &self.last);
                } else {
                    self.last.bytes += try tile.send(image, writer);
                }
                self.stamps[index] = digest;
                self.last.sent += 1;
            }
            if (previous.len != 0 or visible.len != 0) {
                const area = Rect{
                    .x = tile.x.cell - next.origin_x,
                    .y = tile.y.cell - next.origin_y,
                    .w = tile.x.cells,
                    .h = tile.y.cells,
                };
                var old_buf: visibility.Storage = undefined;
                var new_buf: visibility.Storage = undefined;
                const before = visibility.tile(area, previous, &old_buf);
                const after = visibility.tile(area, visible, &new_buf);
                if (visibility.same(before, after) and (!dirty or visibility.whole(after, area))) continue;
                try self.remap(writer, tile, after);
            }
        }
        if (self.last.sent > 0 or self.last.placed > 0) try self.write(writer, "\x1b[H");
        try self.end(writer);
        std.mem.copyForwards(Rect, self.visible[0..visible.len], visible);
        self.visible_count = visible.len;
        self.stale = false;
    }

    fn remap(self: *Presenter, writer: anytype, tile: Tile, pieces: []const Rect) !void {
        try self.begin(writer);
        var packet: [192]u8 = undefined;
        // Lowercase i removes just this tile's placements. The image data
        // stays resident, even while the whole tile is hidden by a menu.
        const clear = std.fmt.bufPrint(&packet, "\x1b_Ga=d,d=i,i={d},q=2;\x1b\\", .{tile.id}) catch unreachable;
        try self.write(writer, clear);
        const dx = @divExact(tile.x.pixels, tile.x.cells);
        const dy = @divExact(tile.y.pixels, tile.y.cells);
        for (pieces, 1..) |r, id| {
            const bytes = std.fmt.bufPrint(&packet, "\x1b[{d};{d}H\x1b_Ga=p,i={d},p={d},x={d},y={d},w={d},h={d},c={d},r={d},C=1,q=2;\x1b\\", .{
                tile.y.cell + r.y + 1, tile.x.cell + r.x + 1, tile.id,  id,
                r.x * dx,              r.y * dy,              r.w * dx, r.h * dy,
                r.w,                   r.h,
            }) catch unreachable;
            try self.write(writer, bytes);
            self.last.placed += 1;
        }
    }

    /// Before leaving the alternate screen, remove only IDs we have used.
    /// Calling this twice after a successful close is a no-op.
    pub fn close(self: *Presenter, writer: anytype) !void {
        self.last = .{};
        errdefer self.repair = true;
        try self.recover(writer);
        try self.release(writer);
        try self.end(writer);
    }
};

const check = std.testing;
const Wire = struct {
    rest: []const u8,

    fn consume(self: *Wire, prefix: []const u8) !void {
        try check.expect(std.mem.startsWith(u8, self.rest, prefix));
        self.rest = self.rest[prefix.len..];
    }

    /// Validate each real control sequence and decode the full payload.
    fn checkTile(self: *Wire, head: []const u8, image: Image, x: usize, y: usize, width: usize, height: usize) !void {
        try self.consume(head);
        var decoded: usize = 0;
        const expected = width * height * 3;
        while (decoded < expected) {
            if (decoded != 0) try self.consume("\x1b_G");
            const count = @min(expected - decoded, 3072);
            try self.consume(if (decoded + count == expected) "q=2,m=0;" else "q=2,m=1;");
            const n = std.mem.indexOf(u8, self.rest, st) orelse return error.MissingTerminator;
            try check.expect(n <= 4096 and n % 4 == 0);
            const data = self.rest[0..n];
            try check.expectEqual(count, try std.base64.standard.Decoder.calcSizeForSlice(data));
            var buf: [3072]u8 = undefined;
            try std.base64.standard.Decoder.decode(buf[0..count], data);
            for (buf[0..count], decoded..) |byte, offset| {
                const row = offset / (width * 3);
                const col = offset % (width * 3);
                try check.expectEqual(image.bytes[((y + row) * image.w + x) * 3 + col], byte);
            }
            self.rest = self.rest[n..];
            try self.consume(st);
            decoded += count;
        }
    }
};

test "Kitty tile stream reconstructs RGB exactly, skips idle frames and updates one tile" {
    var frame: [96 * 56 * 3]u8 = undefined;
    for (&frame, 0..) |*p, i| p.* = @truncate((i * 79) ^ (i / 3));
    const im = try Image.init(96, 56, &frame);
    var p = Presenter{ .first_id = 11 };
    var bytes = std.ArrayList(u8).init(check.allocator);
    defer bytes.deinit();
    try p.present(bytes.writer(), im, 28, 14);
    try check.expectEqual(bytes.items.len, p.last.bytes);
    try check.expect(p.last.sent == 4 and p.last.deleted == 0);
    var wire = Wire{ .rest = bytes.items };
    const tail = "\x1b[8;15H\x1b_Ga=T,f=24,s=48,v=28,i=14,p=1,c=14,r=7,C=1,";
    try wire.consume(sync_begin);
    try wire.checkTile("\x1b[1;1H\x1b_Ga=T,f=24,s=48,v=28,i=11,p=1,c=14,r=7,C=1,", im, 0, 0, 48, 28);
    try wire.checkTile("\x1b[1;15H\x1b_Ga=T,f=24,s=48,v=28,i=12,p=1,c=14,r=7,C=1,", im, 48, 0, 48, 28);
    try wire.checkTile("\x1b[8;1H\x1b_Ga=T,f=24,s=48,v=28,i=13,p=1,c=14,r=7,C=1,", im, 0, 28, 48, 28);
    try wire.checkTile(tail, im, 48, 28, 48, 28);
    try wire.consume("\x1b[H" ++ sync_end);
    try check.expectEqual(0, wire.rest.len);

    bytes.clearRetainingCapacity();
    try p.present(bytes.writer(), im, 28, 14);
    try check.expect(p.last.bytes == 0 and p.last.sent == 0 and p.last.tiles == 4 and bytes.items.len == 0);
    frame[frame.len - 1] ^= 1;
    try p.present(bytes.writer(), im, 28, 14);
    try check.expect(p.last.sent == 1 and p.last.bytes == bytes.items.len);
    wire.rest = bytes.items;
    try wire.consume(sync_begin);
    try wire.checkTile(tail, im, 48, 28, 48, 28);
    try wire.consume("\x1b[H" ++ sync_end);
    try check.expectEqual(0, wire.rest.len);
    bytes.clearRetainingCapacity();
    p.invalidate();
    try p.present(bytes.writer(), im, 28, 14);
    try check.expect(p.last.sent == 4 and p.last.deleted == 4);
    try check.expect(std.mem.startsWith(u8, bytes.items, sync_begin ++ "\x1b_Ga=d,d=I,i=11,q=2;" ++ st));
    try check.expectEqual(1, std.mem.count(u8, bytes.items, sync_end));
}

test "resize and close use only the configured IDs, cleanup is idempotent" {
    const data = [_]u8{0xff} ** (56 * 14 * 3);
    const im = try Image.init(56, 14, &data);
    var p = Presenter{ .first_id = 42, .synchronized = false };
    var bytes = std.ArrayList(u8).init(check.allocator);
    defer bytes.deinit();
    try p.present(bytes.writer(), im, 28, 7);
    try check.expect(p.last.sent == 2 and std.mem.indexOf(u8, bytes.items, sync_begin) == null);
    bytes.clearRetainingCapacity();
    p.first_id = 99;
    try p.present(bytes.writer(), im, 12, 6);
    var wire = Wire{ .rest = bytes.items };
    try wire.consume("\x1b_Ga=d,d=I,i=42,q=2;" ++ st ++ "\x1b_Ga=d,d=I,i=43,q=2;" ++ st);
    try wire.checkTile("\x1b[1;1H\x1b_Ga=T,f=24,s=56,v=14,i=99,p=1,c=12,r=6,C=1,", im, 0, 0, 56, 14);
    try check.expectEqualStrings("\x1b[H", wire.rest);
    try check.expect(p.last.sent == 1 and p.last.deleted == 2 and p.last.bytes == bytes.items.len);
    bytes.clearRetainingCapacity();
    try p.close(bytes.writer());
    try check.expectEqualStrings("\x1b_Ga=d,d=I,i=99,q=2;" ++ st, bytes.items);
    bytes.clearRetainingCapacity();
    try p.close(bytes.writer());
    try check.expectEqual(0, bytes.items.len);
    try p.present(bytes.writer(), im, 12, 6);
    try check.expectEqual(1, p.last.sent);
}

test "interrupted command repairs the stream and retries all pixels" {
    var data: [1100 * 2 * 3]u8 = @splat(123);
    const im = try Image.init(1100, 2, &data);
    var p = Presenter{ .first_id = 9, .tiled = false };
    var scratch: [4200]u8 = undefined;
    var short = std.io.fixedBufferStream(&scratch);
    try check.expectError(error.NoSpaceLeft, p.present(short.writer(), im, 120, 2));
    var bytes = std.ArrayList(u8).init(check.allocator);
    defer bytes.deinit();
    try p.present(bytes.writer(), im, 120, 2);
    var wire = Wire{ .rest = bytes.items };
    try wire.consume(st ++ sync_end ++ "\x1b_Ga=d,d=I,i=9,q=2;" ++ st ++ sync_begin);
    try wire.checkTile("\x1b[1;1H\x1b_Ga=T,f=24,s=1100,v=2,i=9,p=1,c=120,r=2,C=1,", im, 0, 0, 1100, 2);
    try wire.consume("\x1b[H" ++ sync_end);
    try check.expectEqual(0, wire.rest.len);
    bytes.clearRetainingCapacity();
    try check.expectError(error.NoSpaceLeft, p.close(short.writer()));
    try p.close(bytes.writer());
    try check.expectEqualStrings(st ++ sync_end ++ "\x1b_Ga=d,d=I,i=9,q=2;" ++ st, bytes.items);
}

test "invalid geometry never partially paints or forgets prior IDs" {
    const im = try Image.init(2, 1, &.{ 1, 2, 3, 4, 5, 6 });
    var p = Presenter{ .first_id = std.math.maxInt(u32) };
    var bytes = std.ArrayList(u8).init(check.allocator);
    defer bytes.deinit();
    try check.expectError(error.InvalidImageId, p.present(bytes.writer(), im, 28, 1));
    try check.expectError(error.InvalidPlacement, p.present(bytes.writer(), im, 0, 1));
    try check.expectError(error.InvalidPlacement, p.present(bytes.writer(), im, 8192, 8192));
    try check.expectError(error.InvalidPlacement, p.present(bytes.writer(), im, std.math.maxInt(usize), 1));
    try check.expectError(error.InvalidImage, p.present(bytes.writer(), .{ .w = 3, .h = 1, .bytes = im.bytes }, 1, 1));
    try check.expectEqual(0, bytes.items.len);
    try p.present(bytes.writer(), im, 1, 1);
    bytes.clearRetainingCapacity();
    p.first_id = 0;
    try check.expectError(error.InvalidImageId, p.present(bytes.writer(), im, 1, 1));
    try p.close(bytes.writer());
    try check.expectEqualStrings("\x1b_Ga=d,d=I,i=4294967295,q=2;" ++ st, bytes.items);
}

test "shared pixel and cell edges cover fractional scales without gaps" {
    for ([_]usize{ 1, 3, 17, 28, 85, 119, 120, 1024, 8192 }) |cells| {
        for ([_]usize{ 1, 8, 25, 128, 800, 962, 1536, 8192 }) |pixels| {
            const axis = Axis.init(cells, pixels, 14, true);
            try check.expect(axis.count > 0 and axis.count <= max_axis);
            var x: usize = 0;
            var p: usize = 0;
            for (0..axis.count) |i| {
                const a = axis.range(i);
                try check.expect(a.cell == x and a.pixel == p);
                try check.expect(a.cells > 0 and a.pixels > 0 and a.cells * pixels == a.pixels * cells);
                x += a.cells;
                p += a.pixels;
            }
            try check.expect(x == cells and p == pixels);
        }
    }
}

test "automatic Kitty selection avoids remote, redirected and multiplexed paths" {
    try check.expect((Hints{ .tty = true, .term = "xterm-kitty" }).supportsKitty());
    try check.expect((Hints{ .tty = true, .program = "Ghostty" }).supportsKitty());
    for ([_]Hints{
        .{ .tty = false, .term = "xterm-kitty" },
        .{ .tty = true, .term = "xterm-256color" },
        .{ .tty = true, .term = "dumb", .kitty_window = true },
        .{ .tty = true, .term = "screen-256color", .program = "kitty" },
        .{ .tty = true, .term = "tmux", .program = "ghostty" },
        .{ .tty = true, .term = "xterm-kitty", .no_color = true },
        .{ .tty = true, .term = "xterm-kitty", .remote = true },
        .{ .tty = true, .term = "xterm-kitty", .multiplexer = true },
    }) |h| try check.expect(!h.supportsKitty());
    try check.expect(pixelSize(0, 0) == null);
    std.mem.doNotOptimizeAway(autoKitty());
}

fn checkCompressed(wire: *Wire, header: []const u8, raw: []const u8) !void {
    try wire.consume(header);
    try wire.consume(Tile.compression);
    var compressed = std.ArrayList(u8).init(check.allocator);
    defer compressed.deinit();
    while (true) {
        const final = std.mem.startsWith(u8, wire.rest, Tile.done);
        try wire.consume(if (final) Tile.done else Tile.more);
        const n = std.mem.indexOf(u8, wire.rest, st) orelse return error.MissingTerminator;
        try check.expect(n <= 4096 and n % 4 == 0 and (n == 4096 or final));
        const payload = wire.rest[0..n];
        const size = try std.base64.standard.Decoder.calcSizeForSlice(payload);
        try check.expect(final or size == Tile.chunk_size);
        try std.base64.standard.Decoder.decode(try compressed.addManyAsSlice(size), payload);
        wire.rest = wire.rest[n..];
        try wire.consume(st);
        if (final) break;
        try wire.consume("\x1b_G");
    }
    const buffer = try check.allocator.alloc(u8, raw.len);
    defer check.allocator.free(buffer);
    var out = std.io.fixedBufferStream(buffer);
    var source = std.io.fixedBufferStream(compressed.items);
    try std.compress.zlib.decompress(source.reader(), out.writer());
    try check.expectEqual(source.pos, compressed.items.len);
    try check.expectEqualSlices(u8, raw, out.getWritten());
}

test "offset pane mixes compressed RGB and raw noise, moves without scaling and retires its IDs" {
    const width = 96;
    const height = 60;
    const stride = width * 3;
    var data: [height * stride]u8 = undefined;
    var scratch: [data.len]u8 = undefined;
    var random = std.Random.DefaultPrng.init(993);
    random.random().bytes(&data);
    const blank: [data.len / 2]u8 = @splat(170);
    for (0..height) |y| @memset(data[y * stride ..][0 .. stride / 2], 170);

    const im = try Image.init(width, height, &data);
    var p = Presenter{ .first_id = 47, .origin_x = 20, .origin_y = 8, .synchronized = false };
    var plain = p;
    try plain.present(std.io.null_writer, im, 28, 7);
    var bytes = std.ArrayList(u8).init(check.allocator);
    defer bytes.deinit();
    try p.presentCompressed(bytes.writer(), im, 28, 7, &scratch);
    try check.expect(p.last.sent == 2 and p.last.compressed == 1);
    try check.expectEqual(p.last.bytes, bytes.items.len);
    try check.expectEqual(plain.last.bytes, p.last.bytes + p.last.saved_bytes);
    var wire = Wire{ .rest = bytes.items };
    try checkCompressed(&wire, "\x1b[9;21H\x1b_Ga=T,f=24,s=48,v=60,i=47,p=1,c=14,r=7,C=1,", &blank);
    try wire.checkTile("\x1b[9;35H\x1b_Ga=T,f=24,s=48,v=60,i=48,p=1,c=14,r=7,C=1,", im, 48, 0, 48, height);
    try check.expectEqualStrings("\x1b[H", wire.rest);
    bytes.clearRetainingCapacity();
    try p.presentCompressed(bytes.writer(), im, 28, 7, &scratch);
    try check.expect(p.last.sent == 0 and p.last.compressed == 0 and p.last.saved_bytes == 0 and bytes.items.len == 0);

    p.origin_x = 24;
    p.origin_y = 2;
    try p.presentCompressed(bytes.writer(), im, 28, 7, &scratch);
    try check.expect(p.last.sent == 2 and p.last.deleted == 2);
    wire.rest = bytes.items;
    try wire.consume("\x1b_Ga=d,d=I,i=47,q=2;" ++ st ++ "\x1b_Ga=d,d=I,i=48,q=2;" ++ st);
    try checkCompressed(&wire, "\x1b[3;25H\x1b_Ga=T,f=24,s=48,v=60,i=47,p=1,c=14,r=7,C=1,", &blank);
    try wire.checkTile("\x1b[3;39H\x1b_Ga=T,f=24,s=48,v=60,i=48,p=1,c=14,r=7,C=1,", im, 48, 0, 48, height);
    try check.expectEqualStrings("\x1b[H", wire.rest);
    bytes.clearRetainingCapacity();

    p.origin_y = std.math.maxInt(usize);
    try check.expectError(error.InvalidPlacement, p.present(bytes.writer(), im, 28, 7));
    p.origin_y = 2;
    try check.expectError(error.OverlappingScratch, p.presentCompressed(bytes.writer(), im, 28, 7, data[1..]));
    try p.present(bytes.writer(), im, 28, 7);
    try check.expect(bytes.items.len == 0);
    data[0] ^= 3;
    try p.presentCompressed(bytes.writer(), im, 28, 7, scratch[0..8]);
    try check.expect(p.last.sent == 1 and p.last.compressed == 0);
    wire.rest = bytes.items;
    try wire.checkTile("\x1b[3;25H\x1b_Ga=T,f=24,s=48,v=60,i=47,p=1,c=14,r=7,C=1,", im, 0, 0, 48, height);
    try check.expectEqualStrings("\x1b[H", wire.rest);
}

test "compressed chunk retry repairs and recovers a full contiguous frame" {
    const stride = 192 * 3;
    var frame: [stride * 72]u8 = @splat(0);
    var random = std.Random.DefaultPrng.init(109);
    random.random().bytes(frame[0 .. stride * 30]);
    var scratch: [frame.len]u8 = undefined;
    const im = try Image.init(192, 72, &frame);
    var p = Presenter{ .tiled = false, .first_id = 42 };
    var fragment: [4500]u8 = undefined;
    var short = std.io.fixedBufferStream(&fragment);
    try check.expectError(error.NoSpaceLeft, p.presentCompressed(short.writer(), im, 40, 10, &scratch));
    try check.expect(std.mem.indexOf(u8, &fragment, "o=z,q=2,m=1;") != null);
    var bytes = std.ArrayList(u8).init(check.allocator);
    defer bytes.deinit();
    try p.presentCompressed(bytes.writer(), im, 40, 10, &scratch);
    try check.expect(p.last.compressed == 1 and p.last.sent == 1 and p.last.deleted == 1);
    try check.expectEqual(bytes.items.len, p.last.bytes);
    var wire = Wire{ .rest = bytes.items };
    try wire.consume(st ++ sync_end ++ "\x1b_Ga=d,d=I,i=42,q=2;" ++ st ++ sync_begin);
    const start = bytes.items.len - wire.rest.len;
    try checkCompressed(&wire, "\x1b[1;1H\x1b_Ga=T,f=24,s=192,v=72,i=42,p=1,c=40,r=10,C=1,", &frame);
    try check.expectEqualStrings("\x1b[H" ++ sync_end, wire.rest);
    var raw = Presenter{ .tiled = false, .first_id = 42 };
    try raw.present(std.io.null_writer, im, 40, 10);
    try check.expectEqual(raw.last.bytes, p.last.bytes - start + sync_begin.len + p.last.saved_bytes);
}

test "split columns compress in scratch smaller than either raw tile" {
    var data: [96 * 60 * 3]u8 = @splat(99);
    var scratch: [1024]u8 = undefined;
    const left: [48 * 60 * 3]u8 = @splat(99);
    const right: [left.len]u8 = @splat(187);
    for (0..60) |i| @memset(data[(96 * i + 48) * 3 ..][0..144], 187);
    const im = try Image.init(96, 60, &data);
    var p = Presenter{ .first_id = 47, .synchronized = false };
    var buf = std.ArrayList(u8).init(check.allocator);
    defer buf.deinit();
    try p.presentCompressed(buf.writer(), im, 28, 7, &scratch);
    try check.expectEqual(2, p.last.compressed);
    var wire = Wire{ .rest = buf.items };
    try checkCompressed(&wire, "\x1b[1;1H\x1b_Ga=T,f=24,s=48,v=60,i=47,p=1,c=14,r=7,C=1,", &left);
    try checkCompressed(&wire, "\x1b[1;15H\x1b_Ga=T,f=24,s=48,v=60,i=48,p=1,c=14,r=7,C=1,", &right);
    try check.expectEqualStrings("\x1b[H", wire.rest);
}

test "coprime cell placement keeps a full 1280 by 820 capture compressed" {
    const data = try check.allocator.alloc(u8, 1280 * 820 * 3);
    defer check.allocator.free(data);
    for (data, 0..) |*v, i| v.* = @truncate(i / 216);
    const scratch = try check.allocator.alloc(u8, 200000);
    defer check.allocator.free(scratch);
    const im = try Image.init(1280, 820, data);
    var p = Presenter{ .first_id = 47, .synchronized = false };
    var buf = std.ArrayList(u8).init(check.allocator);
    defer buf.deinit();
    try p.presentCompressed(buf.writer(), im, 91, 29, scratch);
    try check.expectEqual(1, p.last.compressed);
    var wire = Wire{ .rest = buf.items };
    try checkCompressed(&wire, "\x1b[1;1H\x1b_Ga=T,f=24,s=1280,v=820,i=47,p=1,c=91,r=29,C=1,", data);
    try check.expectEqualStrings("\x1b[H", wire.rest);
}

test {
    _ = @import("presenter_crop_test.zig");
}

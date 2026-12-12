//! A failed write forces a full paint on the next call.
const std = @import("std");
const core = @import("core.zig");
const uni = @import("unicode.zig");
const Cell = core.Cell;
pub const Stats = struct { bytes: usize = 0, compared: usize = 0, glyphs: usize = 0, moves: usize = 0 };
pub const Mode = enum { rgb, indexed, mono };
pub const Renderer = struct {
    grid: core.Grid,
    previous: []Cell,
    full: bool = true,
    mode: Mode = .rgb,
    pub fn init(a: std.mem.Allocator, w: usize, h: usize) !Renderer {
        var g = try core.Grid.init(a, w, h);
        errdefer g.deinit();
        return .{ .grid = g, .previous = try a.alloc(Cell, w * h) };
    }
    pub fn deinit(r: *Renderer) void {
        r.grid.allocator.free(r.previous);
        r.grid.deinit();
        r.* = undefined;
    }
    /// Allocate before releasing old storage. Size changes start blank.
    pub fn resize(r: *Renderer, w: usize, h: usize) !void {
        if (w == r.grid.w and h == r.grid.h) return;
        var next = try init(r.grid.allocator, w, h);
        next.mode = r.mode;
        r.deinit();
        r.* = next;
    }
    pub fn canvas(r: *Renderer) core.Canvas {
        return r.grid.canvas();
    }
    pub fn invalidate(r: *Renderer) void {
        r.full = true;
    }
    pub fn setMode(r: *Renderer, mode: Mode) void {
        if (r.mode != mode) {
            r.mode = mode;
            r.invalidate();
        }
    }
    pub fn present(r: *Renderer, writer: anytype) !Stats {
        const first = if (r.full) 0 else r.grid.rows.lo;
        const last = if (r.full) r.grid.h else r.grid.rows.hi;
        if (first >= last) return .{};
        return r.emit(writer, first, last);
    }

    fn emit(r: *Renderer, writer: anytype, first: usize, last: usize) !Stats {
        errdefer r.invalidate();
        var buf: Buffer = .{};
        var stats: Stats = .{};
        var style: ?core.Style = null;
        for (r.grid.dirty[first..last], first..) |*d, y| {
            const start = if (r.full) 0 else d.lo;
            const end = if (r.full) r.grid.w else d.hi;
            if (end <= start) continue;
            var next: usize = r.grid.w;
            const base = y * r.grid.w;
            var repair_to: usize = 0;
            var x = start;
            while (x < @max(end, repair_to)) : (x += 1) {
                const i = base + x;
                const c = r.grid.cells[i];
                if (!r.full and x >= repair_to and c.eql(r.previous[i])) continue;
                r.previous[i] = c;
                if (c.cp == 0) continue;
                if (buf.n + 128 > buf.data.len) try buf.flush(writer, &stats);
                if (next != x) {
                    buf.str("\x1b[");
                    buf.num(y + 1);
                    buf.byte(';');
                    buf.num(x + 1);
                    buf.byte('H');
                    stats.moves += 1;
                }
                next = x + 1 + @as(usize, @intFromBool(c.tail.wide));
                buf.sgr(c.style, style, r.mode);
                style = c.style;
                buf.scalar(uni.scalar(c.cp));
                if (c.tail.a != 0) {
                    buf.token(c.tail.a);
                    if (c.tail.b != 0) buf.token(c.tail.b);
                    if (c.tail.c != 0) buf.token(c.tail.c);
                    if (uni.hasJoiner(c.tail.a) or uni.hasJoiner(c.tail.b) or uni.hasJoiner(c.tail.c)) {
                        // Re-anchor the following run even on full paints.
                        // If the terminal expanded a joiner into separate
                        // glyphs, restore any unchanged cells it overwrote.
                        // Each of three continuation tokens can carry a
                        // further double-width pictograph.
                        repair_to = @min(r.grid.w, next + 6);
                        next = r.grid.w;
                    }
                }
                stats.glyphs += 1;
            }
            stats.compared += x - start;
            d.* = .{};
        }
        if (style != null) {
            buf.str("\x1b[0m");
            try buf.flush(writer, &stats);
        }
        r.grid.rows = .{};
        r.full = false;
        return stats;
    }
};
// Per glyph: CUP (12), SGR (<56), UTF-8 (28), plus final reset (4).
const Buffer = struct {
    data: [8192]u8 = undefined,
    n: usize = 0,
    fn flush(b: *Buffer, writer: anytype, stats: *Stats) !void {
        try writer.writeAll(b.data[0..b.n]);
        stats.bytes += b.n;
        b.n = 0;
    }
    inline fn str(b: *Buffer, s: []const u8) void {
        @memcpy(b.data[b.n..][0..s.len], s);
        b.n += s.len;
    }
    inline fn byte(b: *Buffer, c: u8) void {
        b.data[b.n] = c;
        b.n += 1;
    }
    fn num(b: *Buffer, v: usize) void {
        if (v >= 1000) b.byte('0' + @as(u8, @intCast(v / 1000)));
        if (v >= 100) b.byte('0' + @as(u8, @intCast(v / 100 % 10)));
        if (v >= 10) b.byte('0' + @as(u8, @intCast(v / 10 % 10)));
        b.byte('0' + @as(u8, @intCast(v % 10)));
    }
    fn token(b: *Buffer, v: u21) void {
        const t = uni.unpack(v);
        b.scalar(t[0]);
        if (t[1] != 0) b.scalar(t[1]);
    }
    fn scalar(b: *Buffer, cp: u21) void {
        if (cp < 128) {
            b.byte(@intCast(cp));
            return;
        }
        const n = std.unicode.utf8Encode(cp, b.data[b.n..][0..4]) catch unreachable;
        b.n += n;
    }
    fn rgb(b: *Buffer, c: u32, mode: Mode) void {
        const red = c >> 16 & 255;
        const green = c >> 8 & 255;
        const blue = c & 255;
        if (mode == .indexed) {
            b.str("5;");
            b.num(16 + 36 * ((red + 25) / 51) + 6 * ((green + 25) / 51) + (blue + 25) / 51);
        } else {
            b.str("2;");
            b.num(red);
            b.byte(';');
            b.num(green);
            b.byte(';');
            b.num(blue);
        }
    }
    fn sgr(b: *Buffer, s: core.Style, prev: ?core.Style, mode: Mode) void {
        const reset = prev == null or prev.?.attrs != s.attrs;
        const fg = mode != .mono and (reset or prev.?.fg != s.fg);
        const bg = mode != .mono and (reset or prev.?.bg != s.bg);
        if (!reset and !fg and !bg) return;
        b.str("\x1b[");
        if (reset) {
            b.byte('0');
            if (s.attrs.bold) b.str(";1");
            if (s.attrs.dim) b.str(";2");
            if (s.attrs.italic) b.str(";3");
            if (s.attrs.underline) b.str(";4");
            if (s.attrs.reverse) b.str(";7");
            if (s.attrs.strike) b.str(";9");
        }
        if (fg) {
            if (reset) b.byte(';');
            b.str("38;");
            b.rgb(s.fg, mode);
        }
        if (bg) {
            if (reset or fg) b.byte(';');
            b.str("48;");
            b.rgb(s.bg, mode);
        }
        b.byte('m');
    }
};

const check = std.testing.expect;
test "diff commits once, resize is transactional, failed writes self-heal" {
    var a = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 3 });
    var r = try Renderer.init(a.allocator(), 7, 2);
    defer r.deinit();
    var storage: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&storage);
    const out = stream.writer();
    try check((try r.present(out)).glyphs == 14);
    try check((try r.present(out)).bytes == 0);
    try std.testing.expectError(error.OutOfMemory, r.resize(4, 4));
    try check(r.canvas().w == 7);
    try check(r.canvas().text(1, 0, "猫", .{}) == 2);
    const one = try r.present(out);
    try check(one.glyphs == 1 and one.compared == 2);
    r.canvas().put(2, 0, 'X', .{});
    var short = std.io.fixedBufferStream(storage[0..1]);
    try std.testing.expectError(error.NoSpaceLeft, r.present(short.writer()));
    try check((try r.present(out)).glyphs == 14);
    r.canvas().clear(.{});
    _ = try r.present(out);
    r.canvas().clear(.{});
    try check((try r.present(out)).bytes == 0);
}
test "only renderer controls may reach output, across all color modes" {
    var r = try Renderer.init(std.testing.allocator, 64, 1);
    defer r.deinit();
    _ = r.canvas().text(0, 0, "こんにちは\x1b]title\x07\n\r\x00\x9b\xff👩‍💻", .{ .attrs = .{ .underline = true } });
    var buf: [4096]u8 = undefined;
    for ([_]Mode{ .rgb, .mono, .indexed }) |mode| {
        r.setMode(mode);
        var stream = std.io.fixedBufferStream(&buf);
        const stats = try r.present(stream.writer());
        const bytes = stream.getWritten();
        try check(stats.bytes == bytes.len and std.unicode.utf8ValidateSlice(bytes));
        try check(std.mem.indexOf(u8, bytes, "こんにちは") != null);
        try check(std.mem.indexOf(u8, bytes, "👩‍💻") != null);
        try check((std.mem.indexOf(u8, bytes, "38;") != null) == (mode != .mono));
        for (bytes, 0..) |ch, i| {
            if (ch == 27) {
                try check(i + 1 < bytes.len and bytes[i + 1] == '[');
            } else try check(ch >= 32 and ch != 127);
        }
    }
}
test "large colorful frame is chunked cleanly and then stable" {
    var r = try Renderer.init(std.testing.allocator, 1000, 4);
    defer r.deinit();
    const c = r.canvas();
    for (0..c.h) |y| for (0..c.w) |x| {
        c.put(x, y, 0x28ff, .{ .fg = 0xffffff - @as(u32, @intCast(x)), .bg = @intCast(x), .attrs = @bitCast(@as(u8, @truncate(x))) });
    };
    var out = std.ArrayList(u8).init(std.testing.allocator);
    defer out.deinit();
    const stats = try r.present(out.writer());
    try check(stats.bytes == out.items.len and stats.bytes > 100000 and stats.moves == 4);
    try check(std.unicode.utf8ValidateSlice(out.items));
    try check((try r.present(out.writer())).bytes == 0);
}

test "family emoji survive a format buffer boundary as one wide glyph" {
    var r = try Renderer.init(std.testing.allocator, 270, 1);
    defer r.deinit();
    const msg = "👩‍👩‍👧‍👦";
    const c = r.canvas();
    try check(c.print(0, 0, "{s}{s}!", .{ "a" ** 247, msg }, .{}) == 250);
    try check(c.get(248, 0).cp == 0 and c.get(249, 0).cp == '!');
    var storage: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&storage);
    _ = try r.present(stream.writer());
    try check(std.mem.indexOf(u8, stream.getWritten(), msg ++ "\x1b[1;250H!") != null);
}

test "sparse row tracking produces identical diffs to scanning the entire grid" {
    var sparse = try Renderer.init(std.testing.allocator, 32, 45);
    defer sparse.deinit();
    var reference = try Renderer.init(std.testing.allocator, 32, 45);
    defer reference.deinit();
    var a = std.ArrayList(u8).init(std.testing.allocator);
    defer a.deinit();
    var b = std.ArrayList(u8).init(std.testing.allocator);
    defer b.deinit();
    var random = std.Random.DefaultPrng.init(16454);
    const rng = random.random();
    const words = [_][]const u8{ "🌿Z", "e\u{301}🏔️", "終点", "0️⃣", "zz", "Hello" };
    for (0..400) |frame| {
        const x = rng.uintLessThan(usize, 32);
        const y = rng.uintLessThan(usize, 45);
        for ([_]*Renderer{ &sparse, &reference }) |r| {
            const c = r.canvas();
            switch (frame % 5) {
                0 => c.put(x, y, '猫', .{}),
                1 => c.view(.{ .y = y, .x = x, .w = 8, .h = 4 }).clear(.{ .bg = 0x1234 }),
                2 => _ = c.text(x, y, words[frame % words.len], .{}),
                3 => c.fill(.{ .y = y, .w = c.w, .h = 1 }, '-', .{}),
                else => c.put(0, 44, 'X', .{}),
            }
        }
        reference.grid.markAll();
        if (frame % 103 == 0) {
            sparse.invalidate();
            reference.invalidate();
        }
        a.clearRetainingCapacity();
        b.clearRetainingCapacity();
        _ = try sparse.present(a.writer());
        _ = try reference.present(b.writer());
        try std.testing.expectEqualSlices(u8, b.items, a.items);
        try check((try sparse.present(a.writer())).bytes == 0);
    }
}

test "packed pairs round-trip across a formatting boundary and clip atomically" {
    var r = try Renderer.init(std.testing.allocator, 271, 1);
    defer r.deinit();
    const c = r.canvas();
    const glyphs = "🧑🏾‍🤝‍🧑🏻👩🏻‍❤️‍👨👨‍❤️‍👨🏽ｶﾞﾊﾟ";
    const x = 242;
    try check(c.print(0, 0, "{s}{s}!", .{ "x" ** x, glyphs }, .{}) == x + 11);
    var storage: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&storage);
    _ = try r.present(stream.writer());
    try check(std.mem.indexOf(u8, stream.getWritten(), "🧑🏾‍🤝‍🧑🏻\x1b[1;245H👩🏻‍❤️‍👨\x1b[1;247H👨‍❤️‍👨🏽\x1b[1;249Hｶﾞﾊﾟ!") != null);
    try check(c.text(270, 0, "ｶﾞ", .{}) == 0 and c.get(270, 0).cp == ' ');
    try check(c.text(x, 0, glyphs, .{}) == 10);
    try check((try r.present(stream.writer())).bytes == 0);
}

test "joined emoji re-anchor the next run and repair adjacent unchanged columns" {
    var r = try Renderer.init(std.testing.allocator, 12, 1);
    defer r.deinit();
    const c = r.canvas();
    var bytes: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&bytes);
    _ = c.text(0, 0, "👩‍💻 done", .{});
    _ = try r.present(stream.writer());
    try check(std.mem.indexOf(u8, stream.getWritten(), "👩‍💻\x1b[1;3H done") != null);
    stream.reset();
    _ = c.text(0, 0, "👩‍💻 next", .{});
    const diff = try r.present(stream.writer());
    try check(diff.glyphs == 4 and std.mem.startsWith(u8, stream.getWritten(), "\x1b[1;4H"));
    stream.reset();
    _ = c.text(0, 0, "👩‍👩‍👧‍👦", .{});
    _ = try r.present(stream.writer());
    try check(std.mem.indexOf(u8, stream.getWritten(), "👩‍👩‍👧‍👦\x1b[1;3H next") != null);
    try check((try r.present(stream.writer())).bytes == 0);
}

//! A failed write forces a full paint on the next call.
const std = @import("std");
const core = @import("core.zig");
const uni = @import("unicode.zig");
const Cell = core.Cell;
const snapshot = @import("snapshot.zig");
const erase_block = "\r\x1b[0m\x1b[J";
pub const Stats = struct { bytes: usize = 0, compared: usize = 0, glyphs: usize = 0, moves: usize = 0 };
pub const Mode = enum { rgb, indexed, mono };
pub const LiveAction = union(enum) { update, log: []const u8, finish, clear };
pub const LiveOutput = enum { tty, plain };
pub const Renderer = struct {
    grid: core.Grid,
    previous: []Cell,
    full: bool = true,
    /// The latest ANSI pass rewrote unchanged cells (including any blank
    /// cells under inline graphics) on a full paint or width repair.
    repainted: bool = false,
    inline_frame: bool = false,
    live_active: bool = false,
    mode: Mode = .rgb,
    last_cursor: ?core.Grid.TextCursor = null,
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
        next.grid.resize_epoch = r.grid.resize_epoch +% 1;
        next.mode = r.mode;
        next.live_active = r.live_active;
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
        r.leaveLive();
        return r.paint(writer, false);
    }

    /// Relative output for terminal.present. Each completed frame ends on
    /// the first owned row, at a requested input column or column one.
    /// No position queries or saved cursor slots are needed.
    pub fn presentInline(r: *Renderer, writer: anytype) !Stats {
        r.leaveLive();
        return r.paint(writer, true);
    }

    fn leaveLive(r: *Renderer) void {
        if (r.live_active) r.invalidate();
        r.live_active = false;
    }

    /// Output-only CLI status. No raw mode, queries or cursor-visibility
    /// changes. For .tty use a fresh line, leave at least one column spare
    /// for auto-wrap, and own the remaining display below the initial row.
    /// Restore a fresh line after a partial write. The caller handles flushing.
    /// Plain output is independent of the live diff and never emits VT.
    pub fn presentLive(r: *Renderer, writer: anytype, action: LiveAction, output: LiveOutput) !void {
        if (output == .plain) {
            switch (action) {
                .update, .clear => {},
                .log => |text| {
                    try snapshot.writeRecord(text, writer);
                    try writer.writeAll("\n");
                },
                .finish => try snapshot.writeLines(&r.grid, writer),
            }
            return;
        }

        errdefer r.invalidate();
        switch (action) {
            .clear => {
                if (r.live_active) try writer.writeAll(erase_block);
                r.leaveLive();
                return;
            },
            .log => |text| {
                if (r.live_active) try writer.writeAll(erase_block);
                try snapshot.writeRecord(text, writer);
                try writer.writeAll("\r\n");
                r.invalidate();
                if (!r.live_active) return;
            },
            .update, .finish => if (!r.live_active) r.invalidate(),
        }
        const was_active = r.live_active;
        r.live_active = true;
        _ = r.paint(writer, true) catch |err| {
            r.live_active = was_active;
            return err;
        };
        if (action == .finish) {
            // Inline paint returns to the first row. LF at the last row
            // scrolls the completed block naturally into terminal history.
            try writer.writeAll("\r");
            var remaining = r.grid.h;
            const lines = "\n" ** 128;
            while (remaining > 0) {
                const n = @min(remaining, lines.len);
                try writer.writeAll(lines[0..n]);
                remaining -= n;
            }
            r.leaveLive();
        }
    }

    fn textCursor(r: *const Renderer, comptime relative: bool) ?core.Grid.TextCursor {
        const point = r.grid.text_cursor orelse return null;
        if (relative and point.y != 0) return null;
        return point;
    }

    fn paint(r: *Renderer, writer: anytype, comptime relative: bool) !Stats {
        // Absolute and relative output address different parts of the
        // terminal. Never reuse a diff or cursor baseline across the two.
        if (r.inline_frame != relative) {
            r.inline_frame = relative;
            r.invalidate();
        }
        r.repainted = r.full;
        const first = if (r.full) 0 else r.grid.rows.lo;
        const last = if (r.full) r.grid.h else r.grid.rows.hi;
        if (first >= last) {
            if (std.meta.eql(r.last_cursor, r.textCursor(relative))) return .{};
            // Custom widgets can change the input position alone.
            return r.emit(writer, 0, 0, relative);
        }
        return r.emit(writer, first, last, relative);
    }

    fn emit(r: *Renderer, writer: anytype, first: usize, last: usize, comptime relative: bool) !Stats {
        errdefer r.invalidate();
        var buf: Buffer = .{};
        var stats: Stats = .{};
        var style: ?core.Style = null;
        var row: usize = 0;
        if (relative and r.full) buf.str(erase_block);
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
                    if (relative) {
                        // LF scrolls only when the block needs space. Dirty
                        // runs arrive in ascending row order even after gaps.
                        buf.byte('\r');
                        while (row < y) : (row += 1) {
                            if (buf.n + 128 > buf.data.len) try buf.flush(writer, &stats);
                            buf.byte('\n');
                        }
                        if (x != 0) {
                            buf.str("\x1b[");
                            buf.num(x);
                            buf.byte('C');
                        }
                    } else {
                        buf.position(x, y);
                    }
                    stats.moves += 1;
                }
                next = x + 1 + @as(usize, @intFromBool(c.tail.wide));
                buf.sgr(c.style, style, r.mode);
                style = c.style;
                if (c.tail.a == 0 and c.cp >= 0x20 and c.cp < 0x7f) {
                    buf.byte(@intCast(c.cp));
                } else if (c.tail.a == 0 and plainScalar(c.cp)) {
                    buf.scalar(c.cp);
                } else {
                    const room = if (relative and r.live_active) r.grid.w -| next else std.math.maxInt(usize);
                    const guard = buf.glyph(c, room);
                    // Re-anchor even on full paints. When a terminal instead
                    // expands a cluster, restore any adjacent cells it touched.
                    if (guard.spill != 0) {
                        repair_to = @max(repair_to, @min(r.grid.w, next + guard.spill));
                        r.repainted = true;
                    }
                    if (guard.erase or guard.spill != 0) next = r.grid.w;
                }
                stats.glyphs += 1;
            }
            stats.compared += x - start;
            d.* = .{};
        }
        if (style != null) {
            buf.str("\x1b[0m");
            if (relative) {
                buf.byte('\r');
                if (row != 0) {
                    buf.str("\x1b[");
                    buf.num(row);
                    buf.byte('A');
                }
            }
        }
        // XIM and other input methods can follow the terminal's hidden
        // cursor. Anchor it after the last changed cell, even on a full
        // repaint. Inline output uses only first-row horizontal movement.
        const cursor = r.textCursor(relative);
        if (style != null or !std.meta.eql(cursor, r.last_cursor)) {
            if (relative and style == null) buf.byte('\r');
            if (cursor) |point| {
                if (relative) {
                    if (point.x != 0) {
                        buf.str("\x1b[");
                        buf.num(point.x);
                        buf.byte('C');
                        stats.moves += 1;
                    }
                } else {
                    buf.position(point.x, point.y);
                    stats.moves += 1;
                }
            }
        }
        if (buf.n > 0) try buf.flush(writer, &stats);
        r.last_cursor = cursor;
        r.grid.rows = .{};
        r.full = false;
        return stats;
    }
};

const Guard = struct { erase: bool = false, spill: u8 = 0 };

// Visible, unambiguous scalars needing neither sanitizing nor width guards.
inline fn plainScalar(cp: u21) bool {
    return (cp >= 0x2500 and cp < 0x2600) or (cp >= 0x2800 and cp < 0x2900) or
        (cp >= 0x3041 and cp <= 0x3096) or (cp >= 0x30a0 and cp <= 0x30ff) or
        (cp >= 0x3400 and cp <= 0x9fff) or (cp >= 0xac00 and cp <= 0xd7a3);
}

fn widthGuard(c: Cell) Guard {
    const cp = c.cp;

    var guard: Guard = .{};
    // New emoji, symbols reclassified as wide, and recently encoded
    // scripts can occupy one column in an older emulator.
    if (c.tail.wide) {
        guard.erase = (cp >= 0x2630 and cp <= 0x2637) or (cp >= 0x268a and cp <= 0x268f) or
            cp == 0x3164 or cp >= 0x16fe0 or cp == 0x302e or cp == 0x302f or uni.textEmojiBase(cp);
    } else if ((cp >= 0x1160 and cp <= 0x11ff) or
        (cp >= 0xd7b0 and cp <= 0xd7fb) or cp == 0xffa0 or cp == 0x6de)
    {
        guard.erase = true;
    } else if (uni.textEmojiBase(cp) or (cp >= 0x3248 and cp <= 0x324f) or cp == 0x1f93b or cp == 0x1f946) {
        guard.spill = 1;
    }

    if (c.tail.a == 0) return guard;
    var occupied = false;
    for ([_]u21{ c.tail.a, c.tail.b, c.tail.c }) |token| {
        if (token == 0) break;
        for (uni.expand(token)) |part| {
            if (part == 0) break;
            switch (part) {
                // Selectors, keycaps and modifiers can change the
                // presentation of a one-column base without advancing.
                0xfe0e, 0xfe0f, 0x20e3 => guard.erase = true,
                0x200c, 0x200d, 0x300...0x36f, 0xff9e, 0xff9f, 0xe0100...0xe01ef => {},
                // Hangul V/T, recently added marks, skin tones, and every
                // pictograph in a chain can be separate printable glyphs.
                else => {
                    if (uni.spacingMark(part)) {
                        guard.erase = true;
                        if (occupied or uni.cellWidth(cp) == 2) guard.spill += 1;
                        occupied = true;
                    } else guard.spill += 2;
                },
            }
        }
    }
    return guard;
}

const cube = [_]u8{ 0, 95, 135, 175, 215, 255 };

inline fn squaredDifference(a: u32, b: u32) u32 {
    const delta = @as(i32, @intCast(a)) - @as(i32, @intCast(b));
    return @intCast(delta * delta);
}

// Squared distance separates by channel. Cache the closest cube coordinate
// and its error for each byte so the renderer only compares two candidates.
const cubeLookup = blk: {
    @setEvalBranchQuota(4096);
    var table: [256]struct { index: u8, level: u8, err: u16 } = undefined;
    var i: u8 = 0;
    for (&table, 0..) |*entry, value| {
        const v: u32 = @intCast(value);
        if (i + 1 < cube.len and 2 * v > @as(u32, cube[i]) + cube[i + 1]) i += 1;
        entry.* = .{ .index = i, .level = cube[i], .err = @intCast(squaredDifference(v, cube[i])) };
    }
    break :blk table;
};

/// Nearest standard xterm color in squared sRGB distance. Skip the sixteen
/// user-configurable entries and break ties in favor of the lowest index.
pub fn indexedColor(rgb: core.Color) struct { index: u8, color: core.Color } {
    const r = rgb >> 16 & 255;
    const g = rgb >> 8 & 255;
    const b = rgb & 255;
    const red = cubeLookup[r];
    const green = cubeLookup[g];
    const blue = cubeLookup[b];
    const cube_err = @as(u32, red.err) + green.err + blue.err;

    // The closest gray is the mean rounded to 8 + 10*k. Work with the
    // channel sum so 39 (mean 13) still rounds down to the first gray.
    const k: u32 = @min(23, ((r + g + b) -| 10) / 30);
    const gray = 8 + 10 * k;
    const gray_err = squaredDifference(r, gray) + squaredDifference(g, gray) + squaredDifference(b, gray);
    if (gray_err < cube_err) return .{ .index = @intCast(232 + k), .color = gray * 0x010101 };
    return .{
        .index = 16 + 36 * red.index + 6 * green.index + blue.index,
        .color = @as(u32, red.level) << 16 | @as(u32, green.level) << 8 | blue.level,
    };
}

// Per glyph: CUP (12), SGR (<56), ECH (4), UTF-8 (40), reset (4), final CUP (12).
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
    fn position(b: *Buffer, x: usize, y: usize) void {
        b.str("\x1b[");
        b.num(y + 1);
        b.byte(';');
        b.num(x + 1);
        b.byte('H');
    }
    fn glyph(b: *Buffer, c: Cell, spill_room: usize) Guard {
        const guard = widthGuard(c);
        // Live output leaves auto-wrap enabled. A decomposed glyph can
        // push the cursor down a row before we can repair its neighbours.
        // Keep the wrap column free even on consoles that wrap immediately.
        // Substitute a whole glyph, never part of a flag or a ZWJ chain.
        if (guard.spill > spill_room) {
            b.str(if (c.tail.wide) "? " else "?");
            return .{};
        }
        // ECH clears the allocated cells without moving the cursor.
        // Otherwise an older width table can leave part of the old label
        // visible underneath the replacement.
        if (guard.erase) b.str(if (c.tail.wide) "\x1b[2X" else "\x1b[1X");
        b.scalar(uni.scalar(c.cp));
        if (c.tail.a != 0) {
            b.token(c.tail.a);
            if (c.tail.b != 0) b.token(c.tail.b);
            if (c.tail.c != 0) b.token(c.tail.c);
        }
        return guard;
    }
    fn token(b: *Buffer, v: u21) void {
        for (uni.expand(v)) |cp| {
            if (cp == 0) break;
            b.scalar(cp);
        }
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
        if (mode == .indexed) {
            b.str("5;");
            b.num(indexedColor(c).index);
        } else {
            b.str("2;");
            b.num(c >> 16 & 255);
            b.byte(';');
            b.num(c >> 8 & 255);
            b.byte(';');
            b.num(c & 255);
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
    try check(std.mem.indexOf(u8, stream.getWritten(), "🧑🏾‍🤝‍🧑🏻\x1b[1;245H\x1b[2X👩🏻‍❤️‍👨\x1b[1;247H\x1b[2X👨‍❤️‍👨🏽\x1b[1;249Hｶﾞﾊﾟ!") != null);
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

test "width guards isolate new symbols and combining signs on full and sparse frames" {
    var r = try Renderer.init(std.testing.allocator, 10, 1);
    defer r.deinit();
    const c = r.canvas();
    var bytes: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&bytes);
    _ = c.text(0, 0, "कि|XY|ABCD", .{});
    _ = try r.present(stream.writer());
    try check(std.mem.indexOf(u8, stream.getWritten(), "\x1b[2Xकि\x1b[1;3H|XY|ABCD") != null);
    for ([_][]const u8{ "की", "खी", "🫪", "☰" }) |s| {
        stream.reset();
        try check(c.text(0, 0, s, .{}) == 2);
        const diff = try r.present(stream.writer());
        try check(diff.glyphs == 1 and !r.repainted);
        try check(std.mem.indexOf(u8, stream.getWritten(), "\x1b[2X") != null);
        try check(std.mem.indexOf(u8, stream.getWritten(), s) != null);
        try check((try r.present(stream.writer())).bytes == 0);
    }
    for ([_][]const u8{ "각", "か\u{3099}", "👋🏽" }) |s| {
        stream.reset();
        _ = c.text(0, 0, s, .{});
        _ = try r.present(stream.writer());
        try check(r.repainted);
        try check(std.mem.indexOf(u8, stream.getWritten(), "\x1b[1;3H|X") != null);
    }
    stream.reset();
    _ = try r.presentInline(stream.writer());
    try check(std.mem.indexOf(u8, stream.getWritten(), "👋🏽\r\x1b[2C|XY|ABCD") != null);
    stream.reset();
    _ = c.text(8, 0, "각", .{});
    const edge = try r.presentInline(stream.writer());
    try check(edge.compared == 2 and edge.glyphs == 1);
}

test "switching between prompt-relative and absolute destinations repaints even a clean screen" {
    var r = try Renderer.init(std.testing.allocator, 8, 2);
    defer r.deinit();
    var frame = std.ArrayList(u8).init(std.testing.allocator);
    defer frame.deinit();
    for (0..3) |_| {
        try std.testing.expectEqual(16, (try r.present(frame.writer())).glyphs);
        try std.testing.expect(std.mem.startsWith(u8, frame.items, "\x1b[1;1H"));
        try std.testing.expectEqual(0, (try r.present(frame.writer())).bytes);
        frame.clearRetainingCapacity();
        try std.testing.expectEqual(16, (try r.presentInline(frame.writer())).glyphs);
        try std.testing.expect(std.mem.startsWith(u8, frame.items, "\r\x1b[0m\x1b[J"));
        try std.testing.expect(std.mem.endsWith(u8, frame.items, "\r\x1b[1A"));
        try std.testing.expectEqual(0, (try r.presentInline(frame.writer())).bytes);
        frame.clearRetainingCapacity();
    }
}

test "inline sparse runs return to the first row and failed writes trigger a full paint" {
    const t = std.testing;
    var r = try Renderer.init(t.allocator, 4, 3);
    defer r.deinit();
    r.setMode(.mono);
    var bytes: [256]u8 = undefined;
    var out = std.io.fixedBufferStream(&bytes);
    const first = try r.presentInline(out.writer());
    try t.expectEqual(out.pos, first.bytes);
    try t.expectEqualStrings("\r\x1b[0m\x1b[J\r\x1b[0m    \r\n    \r\n    \x1b[0m\r\x1b[2A", out.getWritten());
    out.reset();
    r.canvas().put(1, 2, 'x', .{});
    const next = try r.presentInline(out.writer());
    try t.expectEqual(1, next.glyphs);
    try t.expectEqualStrings("\r\n\n\x1b[1C\x1b[0mx\x1b[0m\r\x1b[2A", out.getWritten());
    try t.expectEqual(0, (try r.presentInline(out.writer())).bytes);

    r.canvas().put(0, 1, 'y', .{});
    var short = std.io.fixedBufferStream(bytes[0..2]);
    try t.expectError(error.NoSpaceLeft, r.presentInline(short.writer()));
    out.reset();
    try t.expectEqual(12, (try r.presentInline(out.writer())).glyphs);
}

test "inline output tolerates a sparse run at the maximum row" {
    const rows = core.Grid.max_axis;
    var r = try Renderer.init(std.testing.allocator, 1, rows);
    defer r.deinit();
    _ = try r.presentInline(std.io.null_writer);
    r.canvas().put(0, rows - 1, 'x', .{});
    const stats = try r.presentInline(std.io.null_writer);
    try check(stats.glyphs == 1 and stats.bytes > rows);
}

test "input position follows clipped child views, survives a retry and stays silent when idle" {
    const t = std.testing;
    var r = try Renderer.init(t.allocator, 9, 4);
    defer r.deinit();
    var bytes: [1024]u8 = undefined;
    var out = std.io.fixedBufferStream(&bytes);
    const c = r.canvas();
    const child = c.view(.{ .x = 2, .y = 1, .w = 5, .h = 2 });
    child.setTextCursor(1, 1);
    child.setTextCursor(5, 0); // outside the view
    c.view(.{ .w = 2, .h = 4 }).clear(.{});
    _ = try r.present(out.writer());
    try t.expect(std.mem.endsWith(u8, out.getWritten(), "\x1b[3;4H"));
    try t.expectEqual(0, (try r.present(out.writer())).bytes);
    c.clear(.{});
    child.setTextCursor(1, 1);
    try t.expectEqual(0, (try r.present(out.writer())).bytes);
    out.reset();
    child.setTextCursor(3, 0);
    const stats = try r.present(out.writer());
    try t.expectEqual(1, stats.moves);
    try t.expectEqual(0, stats.glyphs);
    try t.expectEqualStrings("\x1b[2;6H", out.getWritten());
    child.setTextCursor(0, 0);
    var short = std.io.fixedBufferStream(bytes[0..3]);
    try t.expectError(error.NoSpaceLeft, r.present(short.writer()));
    out.reset();
    try t.expectEqual(36, (try r.present(out.writer())).glyphs);
    try t.expect(std.mem.endsWith(u8, out.getWritten(), "\x1b[2;3H"));
    child.clear(.{});
    try t.expect(r.grid.text_cursor == null);
    try t.expectEqual(0, (try r.present(out.writer())).bytes);
    c.setTextCursor(8, 3);
    try r.resize(1, 1);
    try t.expect(r.grid.text_cursor == null);
}

test "input on an inline prompt stays on the first row without an absolute move" {
    const t = std.testing;
    var r = try Renderer.init(t.allocator, 8, 3);
    defer r.deinit();
    var bytes: [1024]u8 = undefined;
    var out = std.io.fixedBufferStream(&bytes);
    const c = r.canvas();
    c.setTextCursor(3, 0);
    _ = try r.presentInline(out.writer());
    try t.expect(std.mem.endsWith(u8, out.getWritten(), "\r\x1b[2A\x1b[3C"));
    try t.expectEqual(0, (try r.presentInline(out.writer())).bytes);
    c.setTextCursor(2, 0);
    out.reset();
    _ = try r.presentInline(out.writer());
    try t.expectEqualStrings("\r\x1b[2C", out.getWritten());
    c.setTextCursor(2, 1);
    out.reset();
    _ = try r.presentInline(out.writer());
    try t.expectEqualStrings("\r", out.getWritten());
}

test "long emoji format atomically and re-anchor following text after a tone edit" {
    var r = try Renderer.init(std.testing.allocator, 246, 1);
    defer r.deinit();
    const c = r.canvas();
    const old = "👩🏻‍❤️‍💋‍👨🏾";
    const new = "👩🏻‍❤️‍💋‍👨🏻";
    try check(c.text(245, 0, old, .{}) == 0);
    try check(c.print(0, 0, "{s}{s}abcd", .{ "x" ** 240, old }, .{}) == 246);
    var buf: [1024]u8 = undefined;
    var out = std.io.fixedBufferStream(&buf);
    _ = try r.present(out.writer());
    try check(std.mem.indexOf(u8, out.getWritten(), old ++ "\x1b[1;243Habcd") != null);
    out.reset();
    try check(c.text(240, 0, new, .{}) == 2);
    _ = try r.present(out.writer());
    try check(std.mem.indexOf(u8, out.getWritten(), new ++ "\x1b[1;243Habcd") != null);
    try check((try r.present(out.writer())).bytes == 0);
}

test "indexed SGR uses the neutral ramp for dark backgrounds and ignores upper bits" {
    var buf: Buffer = .{};
    buf.sgr(.{ .fg = 0xff101321, .bg = 0x1b2138 }, null, .indexed);
    try std.testing.expectEqualStrings("\x1b[0;38;5;233;48;5;235m", buf.data[0..buf.n]);
}

test "indexed colors match a full xterm palette search including ties" {
    const Reference = struct {
        fn palette(index: u32) u32 {
            if (index >= 232) return (8 + (index - 232) * 10) * 0x010101;
            const levels = [_]u32{ 0, 95, 135, 175, 215, 255 };
            const n = index - 16;
            return levels[n / 36] << 16 | levels[n / 6 % 6] << 8 | levels[n % 6];
        }

        fn verify(rgb: u32) !void {
            var best: u32 = 16;
            var distance: u32 = std.math.maxInt(u32);
            for (16..256) |i| {
                const color = palette(@intCast(i));
                var sum: u32 = 0;
                inline for (.{ 0, 8, 16 }) |shift| {
                    const a: i32 = @intCast(rgb >> shift & 255);
                    const b: i32 = @intCast(color >> shift & 255);
                    sum += @intCast((a - b) * (a - b));
                }
                if (sum < distance) {
                    best = @intCast(i);
                    distance = sum;
                }
            }
            const actual = indexedColor(rgb);
            try std.testing.expectEqual(best, actual.index);
            try std.testing.expectEqual(palette(best), actual.color);
        }
    };
    for (16..256) |i| try Reference.verify(Reference.palette(@intCast(i)));
    for (0..256) |i| try Reference.verify(@as(u32, @intCast(i)) * 0x010101);
    const edges = [_]u32{ 0, 47, 48, 115, 116, 155, 156, 195, 196, 235, 236, 255 };
    for (edges) |r| for (edges) |g| for (edges) |b| {
        try Reference.verify(r << 16 | g << 8 | b);
    };
    var prng = std.Random.DefaultPrng.init(0);
    for (0..1024) |_| try Reference.verify(prng.random().int(u24));
}

test "ZWNJ survives clipped snapshots and ANSI repaint without an extra cell" {
    const t = std.testing;
    const joined = "می\u{200c}";
    var r = try Renderer.init(t.allocator, 2, 1);
    defer r.deinit();
    var buf: [256]u8 = undefined;
    var out = std.io.fixedBufferStream(&buf);
    try t.expectEqual(2, r.canvas().text(0, 0, joined ++ "خواهم", .{}));
    try t.expectEqualStrings(joined, buf[0..@import("snapshot.zig").copy(&r.grid, &buf)]);
    const stats = try r.present(out.writer());
    try t.expectEqual(2, stats.glyphs);
    try t.expect(std.mem.indexOf(u8, out.getWritten(), joined) != null);
    out.reset();
    _ = r.canvas().text(0, 0, "می", .{});
    try t.expectEqual(1, (try r.present(out.writer())).glyphs);
    try t.expect(std.mem.indexOf(u8, out.getWritten(), "\u{200c}") == null);
    out.reset();
    _ = r.canvas().text(0, 0, "x\u{200c}", .{});
    _ = try r.present(out.writer());
    try t.expect(std.mem.indexOf(u8, out.getWritten(), "x�") != null);
}

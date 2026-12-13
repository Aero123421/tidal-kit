//! Virtualized fixed-height lists and bounded append-only logs. No global state.
//! A draw invokes the supplied painter once per visible row, independent of
//! total item count. Each callback receives a local, one-line Canvas.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const uni = @import("unicode.zig");
const Canvas = core.Canvas;

pub const Range = struct {
    start: usize,
    /// Exclusive upper bound.
    end: usize,
    pub fn len(r: Range) usize {
        return r.end - r.start;
    }
};

pub const Viewport = struct {
    first: usize = 0,
    /// When true, stay at the newest row on append and resize.
    follow: bool = false,

    /// Clamp the offset and return the visible half-open range.
    pub fn visible(v: *Viewport, count: usize, rows: usize) Range {
        v.fit(count, rows);
        return .{ .start = v.first, .end = v.first + @min(rows, count - v.first) };
    }

    pub fn fit(v: *Viewport, count: usize, rows: usize) void {
        const last = count -| rows;
        v.first = if (v.follow) last else @min(v.first, last);
    }

    /// Manual scrolling away from the bottom releases tail-follow. Scrolling
    /// down to the last page reattaches it, even on an empty list.
    pub fn scroll(v: *Viewport, delta: isize, count: usize, rows: usize) void {
        v.fit(count, rows);
        if (delta == 0) return;
        if (delta < 0) {
            v.first -|= @abs(delta);
            v.follow = false;
        } else {
            const last = count -| rows;
            v.first = @min(last, v.first +| @as(usize, @intCast(delta)));
            v.follow = v.first == last;
        }
    }
    pub fn home(v: *Viewport) void {
        v.first = 0;
        v.follow = false;
    }
    pub fn end(v: *Viewport, count: usize, rows: usize) void {
        v.follow = true;
        v.fit(count, rows);
    }

    /// Bring an index into view with minimum scrolling. The item is clamped
    /// to the data set. Use end() instead to follow new rows.
    pub fn reveal(v: *Viewport, index: usize, count: usize, rows: usize) void {
        v.follow = false;
        v.fit(count, rows);
        if (count == 0 or rows == 0) return;
        const i = @min(index, count - 1);
        if (i < v.first) v.first = i else if (i - v.first >= rows) v.first = i + 1 - rows;
    }
    /// Preserve the same logical top item when old rows are discarded.
    pub fn pruned(v: *Viewport, n: usize) void {
        v.first -|= n;
    }

    /// Accept keyboard scroll commands and wheel presses. When a UI contains
    /// multiple lists route wheel events only to the list under the pointer.
    pub fn handle(v: *Viewport, event: input.Event, count: usize, rows: usize) bool {
        const page: isize = @intCast(@min(@max(1, rows -| 1), std.math.maxInt(isize)));
        switch (event) {
            .key => |k| {
                if (k.mods.alt or k.mods.shift) return false;
                switch (k.code) {
                    .up => v.scroll(-1, count, rows),
                    .down => v.scroll(1, count, rows),
                    .page_up => v.scroll(-page, count, rows),
                    .page_down => v.scroll(page, count, rows),
                    .home => v.home(),
                    .end => v.end(count, rows),
                    else => return false,
                }
            },
            .mouse => |m| {
                if (m.kind != .press) return false;
                switch (m.button) {
                    .wheel_up => v.scroll(-3, count, rows),
                    .wheel_down => v.scroll(3, count, rows),
                    else => return false,
                }
            },
            else => return false,
        }
        return true;
    }

    /// Clear the view, then call paintRow(ctx, row, index) in display order.
    /// The callback writes within the borrowed row and returns void.
    pub fn draw(v: *Viewport, c: Canvas, count: usize, ctx: anytype, comptime paintRow: anytype) usize {
        return v.drawStyled(c, count, .{}, ctx, paintRow);
    }
    pub fn drawStyled(v: *Viewport, c: Canvas, count: usize, style: core.Style, ctx: anytype, comptime paintRow: anytype) usize {
        const r = v.visible(count, c.h);
        if (c.w == 0 or c.h == 0) return 0;
        c.clear(style);
        for (r.start..r.end, 0..) |index, y| {
            paintRow(ctx, c.view(.{ .y = y, .w = c.w, .h = 1 }), index);
        }
        return r.len();
    }
};

const Meta = struct { used: usize, truncated: bool };

/// Bounded ring of single-line byte strings. Storage is allocated once.
/// It is safe to append a row returned by get(). The returned slice borrows
/// raw bytes and is valid until the next mutation. Use Canvas to display them.
pub const Log = struct {
    allocator: std.mem.Allocator,
    slots: []Meta,
    data: []u8,
    line_bytes: usize,
    head: usize = 0,
    len: usize = 0,
    dropped: u64 = 0,
    view: Viewport = .{ .follow = true },

    pub fn init(a: std.mem.Allocator, slot_count: usize, max_line_bytes: usize) !Log {
        if (slot_count == 0 or max_line_bytes == 0 or slot_count > std.math.maxInt(usize) / max_line_bytes or slot_count > std.math.maxInt(usize) / @sizeOf(Meta)) return error.InvalidCapacity;
        const slots = try a.alloc(Meta, slot_count);
        errdefer a.free(slots);
        const data = try a.alloc(u8, slot_count * max_line_bytes);
        return .{ .allocator = a, .slots = slots, .data = data, .line_bytes = max_line_bytes };
    }
    pub fn deinit(log: *Log) void {
        log.allocator.free(log.data);
        log.allocator.free(log.slots);
        log.* = undefined;
    }
    pub fn capacity(log: *const Log) usize {
        return log.slots.len;
    }
    /// Reset metadata. Previously retained bytes are not overwritten.
    pub fn clear(log: *Log) void {
        log.len = 0;
        log.head = 0;
        log.dropped = 0;
        log.view = .{ .follow = true };
    }
    /// Drop up to n old records. Reading history keeps its logical anchor
    /// unless the anchor was itself evicted.
    pub fn prune(log: *Log, n: usize) void {
        const removed = @min(n, log.len);
        log.head = log.index(removed);
        log.len -= removed;
        log.dropped +|= removed;
        log.view.pruned(removed);
    }
    fn index(log: *const Log, i: usize) usize {
        const n = log.slots.len - log.head;
        return if (i < n) log.head + i else i - n;
    }
    fn slot(log: *const Log, i: usize) []u8 {
        return log.data[i * log.line_bytes ..][0..log.line_bytes];
    }
    /// Retain one record. Long records stop at a complete display glyph.
    /// Embedded CR/LF bytes remain data and occupy replacement glyphs.
    pub fn append(log: *Log, bytes: []const u8) void {
        log.appendRecord(bytes, false);
    }

    /// Preserve clipping reported by a bounded input decoder.
    pub fn appendRecord(log: *Log, bytes: []const u8, truncated_input: bool) void {
        if (log.len == log.slots.len) log.prune(1);
        const i = log.index(log.len);
        var n = bytes.len;
        if (n > log.line_bytes) {
            n = 0;
            while (n < log.line_bytes) {
                const g = uni.next(bytes[n..]).?;
                if (g.len > log.line_bytes - n) break;
                n += g.len;
            }
        }
        // A borrowed record can be appended back into its own slot at
        // rollover. Its start then lies at or after the destination.
        std.mem.copyForwards(u8, log.slot(i)[0..n], bytes[0..n]);
        log.slots[i] = .{ .used = n, .truncated = truncated_input or n < bytes.len };
        log.len += 1;
    }
    pub fn get(log: *const Log, i: usize) ?[]const u8 {
        if (i >= log.len) return null;
        const k = log.index(i);
        return log.slot(k)[0..log.slots[k].used];
    }
    pub fn truncated(log: *const Log, i: usize) bool {
        return i < log.len and log.slots[log.index(i)].truncated;
    }
    pub fn handle(log: *Log, event: input.Event, rows: usize) bool {
        return log.view.handle(event, log.len, rows);
    }

    const Painter = struct {
        source: *const Log,
        style: core.Style,
        fn paint(self: Painter, row: Canvas, i: usize) void {
            const text = self.source.get(i) orelse return;
            const clipped = self.source.truncated(i);
            const body = row.view(.{ .w = row.w - @as(usize, @intFromBool(clipped)), .h = 1 });
            const x = body.text(0, 0, text, self.style);
            if (clipped) row.put(x, 0, '…', self.style);
        }
    };
    pub fn draw(log: *Log, c: Canvas, style: core.Style) usize {
        return log.view.drawStyled(c, log.len, style, Painter{ .source = log, .style = style }, Painter.paint);
    }
};

const expect = std.testing.expect;
test "one million rows call painter only for the visible slice" {
    var grid = try core.Grid.init(std.testing.allocator, 15, 8);
    defer grid.deinit();
    const Counter = struct {
        calls: usize = 0,
        fn paint(self: *@This(), row: Canvas, i: usize) void {
            self.calls += 1;
            _ = row.print(0, 0, "row {d}", .{i}, .{});
        }
    };
    var counter = Counter{};
    const c = grid.canvas();
    var v = Viewport{ .follow = true };
    try expect(v.draw(c, 1_000_000, &counter, Counter.paint) == 8);
    try expect(counter.calls == 8 and v.first == 999_992);
    try expect(c.get(9, 0).cp == '2' and c.get(9, 7).cp == '9');
    try expect(v.handle(.{ .key = .{ .code = .page_up } }, 1_000_000, 8));
    try expect(!v.follow and v.first == 999_985);
    try expect(v.draw(c, 1_000_200, &counter, Counter.paint) == 8);
    try expect(counter.calls == 16 and v.first == 999_985);
    try expect(v.draw(c.view(.{}), 1_000_200, &counter, Counter.paint) == 0 and counter.calls == 16);
    try expect(v.draw(c, 0, &counter, Counter.paint) == 0 and c.get(0, 0).cp == ' ');
}
test "viewport arithmetic saturates and handles mouse navigation" {
    var v = Viewport{};
    const max = std.math.maxInt(usize);
    v.end(max, 1);
    try expect(v.visible(max, 1).len() == 1);
    v.reveal(max, max, 1);
    try expect(v.first == max - 1);
    v.scroll(std.math.minInt(isize), max, 1);
    try expect(!v.follow and v.first < max - 1);
    v.home();
    try expect(v.handle(.{ .mouse = .{ .x = 0, .y = 0, .kind = .press, .button = .wheel_down } }, 10, 4) and v.first == 3);
    v.reveal(9, 10, 4);
    try expect(v.first == 6 and !v.follow);
    try expect(v.handle(.{ .key = .{ .code = .end } }, 10, 4) and v.follow);
    v.fit(10, 20);
    try expect(v.first == 0 and v.follow);
    try expect(v.visible(0, 0).len() == 0);
    try expect(!v.handle(.{ .key = .{ .code = .char, .cp = 'x' } }, 0, 0));
}
test "ring eviction retains history, tail follows, clipped UTF-8 ends cleanly" {
    var grid = try core.Grid.init(std.testing.allocator, 8, 2);
    defer grid.deinit();
    var log = try Log.init(std.testing.allocator, 4, 6);
    defer log.deinit();
    const c = grid.canvas();
    for ([_]u8{ 'a', 'b', 'c', 'd' }) |b| log.append(&.{b});
    try expect(log.draw(c, .{}) == 2 and c.get(0, 0).cp == 'c');
    try expect(log.handle(.{ .key = .{ .code = .up } }, 2));
    log.append("e");
    try expect(log.draw(c, .{}) == 2 and c.get(0, 0).cp == 'b' and log.dropped == 1);
    log.append("ab海猫");
    try expect(log.truncated(3));
    try std.testing.expectEqualStrings("ab海", log.get(3).?);
    try expect(log.handle(.{ .key = .{ .code = .end } }, 2));
    try expect(log.draw(c, .{}) == 2 and c.get(4, 1).cp == '…');
    log.prune(90);
    try expect(log.len == 0 and log.get(0) == null and log.dropped == 6);
    log.append("12345e\u{301}");
    try std.testing.expectEqualStrings("12345", log.get(0).?);
    log.clear();
    try expect(log.capacity() == 4 and log.dropped == 0 and log.view.follow);
}
test "invalid capacities and allocation failures do not leak" {
    try std.testing.expectError(error.InvalidCapacity, Log.init(std.testing.allocator, 0, 2));
    try std.testing.expectError(error.InvalidCapacity, Log.init(std.testing.allocator, std.math.maxInt(usize), 2));
    var fail = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 1 });
    try std.testing.expectError(error.OutOfMemory, Log.init(fail.allocator(), 2, 3));
}

test "one-slot ring can duplicate a borrowed substring" {
    var log = try Log.init(std.testing.allocator, 1, 8);
    defer log.deinit();
    log.append("hello");
    log.append(log.get(0).?[1..]);
    try std.testing.expectEqualStrings("ello", log.get(0).?);
    log.append(log.get(0).?);
    try std.testing.expectEqualStrings("ello", log.get(0).?);
}

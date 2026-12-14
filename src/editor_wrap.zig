//! Soft rows for an editable UTF-8 document. The view borrows validated
//! bytes only for one operation. All persistent positions are offsets.
const std = @import("std");
const grapheme = @import("grapheme.zig");
const uni = @import("unicode.zig");
const prose = @import("prose.zig");
pub const Wrap = @import("text_flow.zig").Wrap;

const Point = struct { number: u32 = 0, start: u32 = 0, column: u32 = 0 };
const Key = enum { start, number };

/// Keep one checkpoint per 192 rows or 2048 source bytes, whichever
/// comes first. Even at width one, storage is bounded by one sixteenth
/// of the reserved text size, before allocator rounding. No per-row list.
pub const Index = struct {
    points: std.ArrayListUnmanaged(Point) = .{},
    width: usize = 0,
    tab: u8 = 0,
    mode: Wrap = .word,
    total: ?usize = null,

    const block_rows = 192;
    const block_bytes = 2048;

    pub fn reserve(self: *Index, a: std.mem.Allocator, bytes: usize) !void {
        try self.points.ensureTotalCapacity(a, bytes / block_rows);
    }

    pub fn deinit(self: *Index, a: std.mem.Allocator) void {
        self.points.deinit(a);
        self.* = .{};
    }

    fn upper(self: *const Index, comptime field: Key, key: usize) usize {
        var lo: usize = 0;
        var hi = self.points.items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (@field(self.points.items[mid], @tagName(field)) <= key) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    /// A mark can join the glyph before the edit. Word wrapping may also
    /// have looked ahead from the previous row to find its last break.
    pub fn invalidate(self: *Index, byte: usize) void {
        self.points.shrinkRetainingCapacity(self.upper(.start, byte) -| 2);
        self.total = null;
    }

    /// Reuse the source column as well as the visual row. Limit the
    /// column search to the current logical line, where it is monotone.
    pub fn prefix(self: *const Index, base: usize, end: usize, col: usize) ?Point {
        var hi = self.upper(.start, end);
        if (hi == 0 or self.points.items[hi - 1].start < base) return null;
        if (self.points.items[hi - 1].column <= col) return self.points.items[hi - 1];
        const first = self.upper(.start, base);
        var lo = first;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.points.items[mid].column <= col) lo = mid + 1 else hi = mid;
        }
        return if (lo == first) null else self.points.items[lo - 1];
    }

    pub fn view(self: *Index, text: []const u8, width: usize, tab: u8, mode: Wrap) View {
        std.debug.assert(width != 0 and tab != 0);
        std.debug.assert(self.points.capacity >= text.len / block_rows);
        if (width != self.width or tab != self.tab or mode != self.mode) {
            self.width = width;
            self.tab = tab;
            self.mode = mode;
            self.invalidate(0);
        }
        return .{ .index = self, .text = text };
    }

    fn remember(self: *Index, number: usize, start: usize, logical_column: usize) void {
        const last = self.points.getLastOrNull() orelse Point{};
        if (number <= last.number) return;
        if (number - last.number < block_rows and start - last.start < block_bytes) return;
        self.points.appendAssumeCapacity(.{
            .number = @intCast(number),
            .start = @intCast(start),
            .column = @intCast(logical_column),
        });
    }
};

pub const Row = struct {
    number: usize,
    start: usize,
    end: usize,
    next: ?usize,
    next_column: usize,
    cells: usize,
    /// One cluster needs more columns than the entire view.
    ellipsis: bool = false,

    pub fn soft(self: Row) bool {
        return self.next != null and self.next.? == self.end;
    }
};

const Unit = struct { len: usize, cells: usize };

pub const View = struct {
    index: *Index,
    text: []const u8,

    // Tab stops restart on each visual row. The source tab stays intact,
    // even when the next stop falls beyond the right edge.
    fn unit(self: View, byte: usize, x: usize) Unit {
        const s = self.text[byte..];
        if (s[0] == '\t') return .{
            .len = 1,
            .cells = @min(self.index.width - x, self.index.tab - x % self.index.tab),
        };
        if (s[0] < 128 and (s.len == 1 or s[1] < 128)) return .{ .len = 1, .cells = 1 };
        const len = grapheme.next(s).?;
        return .{ .len = len, .cells = uni.width(s[0..len]) };
    }

    fn space(b: u8) bool {
        return b == ' ' or b == '\t';
    }

    fn read(self: View, number: usize, start: usize, initial_column: usize) Row {
        const width = self.index.width;
        var i = start;
        var x: usize = 0;
        var split: usize = 0;
        var split_x: usize = 0;
        var logical = initial_column;
        var split_logical: usize = 0;
        var in_text = false;
        var ellipsis = false;
        var prior: prose.Kind = .space;
        while (i < self.text.len) {
            const ch = self.text[i];
            if (ch == '\r' or ch == '\n') break;
            if (self.index.mode == .prose) {
                const kind = prose.first(self.text[i..]);
                if (prose.between(prior, kind)) {
                    split = i;
                    split_x = x;
                    split_logical = logical;
                }
                prior = kind;
            }
            if (x == width) break;
            const u = self.unit(i, x);
            if (u.cells > width - x) {
                if (i == start) {
                    i += u.len;
                    x = 1;
                    logical += u.cells;
                    ellipsis = true;
                }
                break;
            }
            x += u.cells;
            logical += if (ch == '\t') self.index.tab - logical % self.index.tab else u.cells;
            i += u.len;
            if (space(ch) and u.len == 1) {
                if (in_text) {
                    split = i;
                    split_x = x;
                    split_logical = logical;
                }
            } else in_text = true;
        }
        const hard = i == self.text.len or self.text[i] == '\n' or self.text[i] == '\r';
        var after: ?usize = i;
        if (hard and x < width) {
            logical = 0;
            if (i == self.text.len) {
                after = null;
                self.index.total = number + 1;
            } else after = i + @as(usize, if (self.text[i] == '\r') 2 else 1);
        } else if (!hard and self.index.mode != .glyph and split > start) {
            i = split;
            x = split_x;
            logical = split_logical;
            after = split;
        }
        // A completely full row continues at column zero. Even an
        // insertion just before a hard break needs a visible caret cell.
        if (after) |pos| std.debug.assert(pos > start);
        return .{ .number = number, .start = start, .end = i, .next = after, .next_column = logical, .cells = x, .ellipsis = ellipsis };
    }

    pub fn next(self: View, row: Row) ?Row {
        const start = row.next orelse return null;
        self.index.remember(row.number + 1, start, row.next_column);
        return self.read(row.number + 1, start, row.next_column);
    }

    fn find(self: View, comptime field: Key, key: usize) Row {
        const n = self.index.upper(field, key);
        const point = if (n == 0) Point{} else self.index.points.items[n - 1];
        var row = self.read(point.number, point.start, point.column);
        while (row.next) |after| {
            const next_key = if (field == .start) after else row.number + 1;
            if (next_key > key) break;
            row = self.next(row).?;
        }
        return row;
    }

    pub fn at(self: View, byte: usize) Row {
        return self.find(.start, byte);
    }

    pub fn rowAt(self: View, number: usize) Row {
        return self.find(.number, number);
    }

    pub fn height(self: View, cap: usize) usize {
        if (self.index.total) |total| return @min(total, cap);
        if (cap <= 1) return cap;
        if (self.index.points.getLastOrNull()) |p| if (p.number >= cap - 1) return cap;
        return self.rowAt(cap - 1).number + 1;
    }

    pub fn column(self: View, row: Row, byte: usize) usize {
        if (byte >= row.end) return row.cells;
        var i = row.start;
        var x: usize = 0;
        while (i < byte) {
            const u = self.unit(i, x);
            i += u.len;
            x += u.cells;
        }
        return x;
    }

    /// Vertical movement must land on the requested visual row. A drag
    /// past its right edge may instead extend through the final cluster.
    pub fn hit(self: View, row: Row, column_index: usize, past_right_edge: bool) usize {
        if (row.ellipsis) return if (past_right_edge or (!row.soft() and column_index > 0)) row.end else row.start;
        var i = row.start;
        var x: usize = 0;
        while (i < row.end) {
            const u = self.unit(i, x);
            if (column_index < x + u.cells and !past_right_edge) return i;
            if (i + u.len == row.end and row.soft() and !past_right_edge) return i;
            i += u.len;
            x += u.cells;
        }
        return row.end;
    }
};

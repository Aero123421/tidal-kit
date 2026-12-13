//! Interactive fixed-height views. Draw with a clipped Canvas. Route keys to
//! the focused view and pass the current screen-space rectangle to handle().
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const widgets = @import("widgets.zig");
const virtual = @import("virtual.zig");
const uni = @import("unicode.zig");
const Canvas = core.Canvas;
const Rect = core.Rect;
const Theme = widgets.Theme;
const Text = []const u8;
const Selection = widgets.Selection;
pub const Column = widgets.Column;
pub const LineIndex = @import("line_index.zig");
pub const Marks = @import("marks.zig");

test {
    _ = LineIndex;
    _ = Marks;
}

pub fn area(c: Canvas) Rect {
    return .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
}

fn plain(mods: input.Mods) bool {
    return !(mods.alt or mods.ctrl or mods.shift);
}

fn inside(m: input.Mouse, r: Rect) bool {
    return m.kind == .press and plain(m.mods) and m.x >= r.x and m.y >= r.y and m.x - r.x < r.w and m.y - r.y < r.h;
}

fn content(width: usize, count: usize, rows: usize) usize {
    return width - @as(usize, @intFromBool(width >= 3 and count > rows and rows > 0));
}

fn line(c: Canvas, y: usize, width: usize) Canvas {
    return c.view(.{ .w = width, .y = y, .h = 1 });
}

fn visible(s: *Selection, count: usize, rows: usize) virtual.Range {
    s.fit(count, rows);
    return .{ .start = s.first, .end = s.first + @min(rows, count - s.first) };
}

// A wheel moves the viewport immediately, carrying the cursor with it.
fn navigate(s: *Selection, ev: input.Event, count: usize, rows: usize) bool {
    const page: isize = @intCast(@min(rows, std.math.maxInt(isize)));
    switch (ev) {
        .key => |k| switch (k.code) {
            .up => s.move(-1, count),
            .down => s.move(1, count),
            .page_up => s.move(-page, count),
            .page_down => s.move(page, count),
            .home => s.index = 0,
            .end => s.index = count - 1,
            else => return false,
        },
        .mouse => |m| switch (m.button) {
            .wheel_up => {
                s.first -|= 3;
                s.move(-3, count);
            },
            .wheel_down => {
                s.first +|= 3;
                s.move(3, count);
            },
            else => return false,
        },
        else => return false,
    }
    s.fit(count, rows);
    return true;
}

const Span = struct { index: usize, x: usize, w: usize };

// A forward-only layout shared by header, body and pointer hit testing.
// Share surplus across flexible columns. Fixed widths clip at the edge.
const Columns = struct {
    columns: []const Column,
    width: usize,
    x: usize = 0,
    index: usize = 0,
    extra: usize,
    flexible: usize = 0,

    fn init(columns: []const Column, width: usize) Columns {
        const n = @min(columns.len, width / 2 + width % 2);
        var it = Columns{ .columns = columns[0..n], .width = width, .extra = width - (n -| 1) };
        for (it.columns) |col| {
            if (col.width == 0) it.flexible += 1 else it.extra -|= col.width;
        }
        return it;
    }

    fn next(it: *Columns) ?Span {
        if (it.x >= it.width or it.index >= it.columns.len) return null;
        var w = it.columns[it.index].width;
        if (w == 0) {
            w = @max(1, it.extra / it.flexible + @as(usize, @intFromBool(it.extra % it.flexible != 0)));
            it.extra -|= w;
            it.flexible -= 1;
        }
        w = @min(it.width - it.x, w);
        const span = Span{ .index = it.index, .x = it.x, .w = w };
        it.index += 1;
        it.x +|= w +| 1;
        return span;
    }
};

// Navigation can scroll the next frame before a queued press arrives.
// Keep the last painted rows independent of the live cursor. No row copies.
const PaintedRows = struct {
    bounds: Rect = .{},
    count: usize = 0,
    slice: virtual.Range = .{ .start = 0, .end = 0 },
    invalid: bool = false,
    stale_press: bool = false,

    fn invalidate(self: *PaintedRows) void {
        self.invalid = true;
    }

    // A discarded press must not turn a following Enter into confirmation
    // of a different row. Keyboard-only sessions need no initial draw.
    fn accepts(self: *PaintedRows, ev: input.Event, r: Rect, count: usize) bool {
        if (count != self.count or !std.meta.eql(r, self.bounds)) self.invalidate();
        if (self.invalid and ev == .mouse and ev.mouse.button == .left and
            (inside(ev.mouse, r) or inside(ev.mouse, self.bounds)))
        {
            self.stale_press = true;
            return false;
        }
        return !(self.stale_press and ev == .key and ev.key.code == .enter);
    }

    fn at(self: PaintedRows, y: usize) ?Selection {
        if (y >= self.slice.len()) return null;
        return .{ .first = self.slice.start, .index = self.slice.start + y };
    }
};

pub const Table = struct {
    /// Borrowed until replaced. Zero widths share the remaining space.
    columns: []const Column,
    selection: Selection = .{},
    /// Set after applying a sort request. No records are retained or reordered.
    sort: ?Sort = null,
    column: usize = 0,
    painted: PaintedRows = .{},
    painted_sort: ?Sort = null,

    pub const Sort = struct { column: usize, descending: bool = false };
    pub const Result = union(enum) {
        ignored,
        changed,
        activate: usize,
        sort: Sort,
    };

    /// Borrowed by a single paint callback. Consume cells in display order.
    pub const Row = struct {
        canvas: Canvas,
        layout: Columns,
        style: core.Style,
        selected: bool,

        /// Use for custom content, such as richtext.spans or a progress bar.
        pub fn next(row: *Row) ?Canvas {
            const span = row.layout.next() orelse return null;
            return row.canvas.view(.{ .x = span.x, .w = span.w, .h = 1 });
        }

        pub fn write(row: *Row, text: Text) void {
            const index = row.layout.index;
            const c = row.next() orelse return;
            widgets.label(c, text, row.layout.columns[index].alignment, row.style);
        }
    };

    /// Call after a same-size reorder, source change or column layout change.
    /// Draw again before accepting row clicks from the new data.
    pub fn invalidate(self: *Table) void {
        self.painted.invalidate();
    }

    /// Vertical half-open range for a nonempty layout, including header in height.
    pub fn range(self: *Table, count: usize, height: usize) virtual.Range {
        if (count != self.painted.count or height != self.painted.bounds.h) self.invalidate();
        return visible(&self.selection, count, height -| 1);
    }

    fn request(self: *Table, column: usize) Result {
        self.column = column;
        const descending = if (self.sort) |s| s.column == column and !s.descending else false;
        return .{ .sort = .{ .column = column, .descending = descending } };
    }

    fn layout(self: *Table, width: usize) Columns {
        const cols = Columns.init(self.columns, width);
        var it = cols;
        var last: usize = 0;
        while (it.next()) |span| last = span.index;
        self.column = @min(self.column, last);
        return cols;
    }

    /// Left/Right choose a header, 's' requests sorting, Enter activates a row.
    pub fn handle(self: *Table, ev: input.Event, r: Rect, count: usize) Result {
        if (self.columns.len == 0 or !std.meta.eql(self.sort, self.painted_sort)) self.invalidate();
        if (!self.painted.accepts(ev, r, count)) return .ignored;
        if (r.w == 0 or r.h == 0 or self.columns.len == 0) return .ignored;
        const rows = r.h - 1;
        const w = content(r.w, count, rows);
        self.selection.fit(count, rows);
        switch (ev) {
            .mouse => |m| {
                if (!inside(m, r)) return .ignored;
                if (m.button == .left) {
                    const x = m.x - r.x;
                    if (x >= w) return .ignored;
                    if (m.y == r.y) {
                        var it = Columns.init(self.columns, w);
                        while (it.next()) |span| {
                            if (x >= span.x and x - span.x < span.w) return self.request(span.index);
                        }
                        return .ignored;
                    }
                    self.selection = self.painted.at(m.y - r.y - 1) orelse return .ignored;
                    return .changed;
                }
            },
            .key => |k| {
                if (!plain(k.mods)) return .ignored;
                switch (k.code) {
                    .left, .right => {
                        _ = self.layout(w);
                        if (k.code == .left) self.column -|= 1 else self.column +|= 1;
                        _ = self.layout(w);
                        return .changed;
                    },
                    .char => if (k.cp == 's') {
                        _ = self.layout(w);
                        return self.request(self.column);
                    },
                    .enter => if (rows > 0 and count > 0) return .{ .activate = self.selection.index },
                    else => {},
                }
            },
            else => return .ignored,
        }
        if (rows == 0 or count == 0 or !navigate(&self.selection, ev, count, rows)) return .ignored;
        return .changed;
    }

    /// Call paint(ctx, *Row, index) exactly once for each visible record.
    pub fn draw(self: *Table, c: Canvas, count: usize, theme: Theme, ctx: anytype, comptime paint: anytype) usize {
        c.clear(theme.normal());
        const slice = self.range(count, c.h);
        self.painted = .{};
        if (c.w == 0 or c.h == 0 or self.columns.len == 0) return 0;
        self.painted = .{ .bounds = area(c), .count = count, .slice = slice };
        self.painted_sort = self.sort;
        const rows = c.h - 1;
        const w = content(c.w, count, rows);
        const cols = self.layout(w);
        var it = cols;
        while (it.next()) |span| {
            const col = self.columns[span.index];
            const style = core.Style{ .fg = if (self.column == span.index) theme.accent else theme.muted, .bg = theme.bg, .attrs = .{ .bold = true, .underline = self.column == span.index } };
            var width = span.w;
            if (self.sort) |s| {
                if (s.column == span.index) {
                    width -= 1;
                    c.put(span.x + width, 0, if (s.descending) '↓' else '↑', style);
                }
            }
            widgets.label(c.view(.{ .x = span.x, .w = width, .h = 1 }), col.title, col.alignment, style);
        }
        for (slice.start..slice.end, 1..) |i, y| {
            const active = i == self.selection.index;
            var row = Row{ .canvas = line(c, y, w), .layout = cols, .style = if (active) theme.selectionStyle(true) else theme.normal(), .selected = active };
            if (active) row.canvas.clear(row.style);
            paint(ctx, &row, i);
        }
        if (w < c.w) widgets.scrollbar(c.view(.{ .y = 1, .w = c.w, .h = rows }), count, slice.start, theme);
        return slice.len();
    }
};

/// Immutable forest topology, mutable expansion. Public node identifiers are
/// always original preorder indices. Labels and application records stay external.
pub const Tree = struct {
    allocator: std.mem.Allocator,
    nodes: []Node,
    index: []Block,
    cursor: Selection = .{},
    painted: PaintedRows = .{},

    pub const Item = struct { depth: usize, expanded: bool = false };
    pub const Result = union(enum) { ignored, changed, activate: usize };
    const Node = struct { depth: usize, parent: usize, end: usize, open: bool };

    // A segment stores the number of collapsed ancestors covering all its
    // leaves. Nested collapses remain recorded when an outer branch reopens.
    const Block = struct {
        covered: usize = 0,
        count: usize = 0,

        fn visibleCount(b: Block) usize {
            return if (b.covered == 0) b.count else 0;
        }
    };

    /// Copies just the structure. A depth increase must be exactly one level.
    pub fn init(a: std.mem.Allocator, items: []const Item) !Tree {
        const n = items.len;
        if (n > std.math.maxInt(usize) / @sizeOf(Node)) return error.TooManyNodes;
        const base = try std.math.ceilPowerOfTwo(usize, @max(1, n));
        if (base > std.math.maxInt(usize) / @sizeOf(Block) / 2) return error.TooManyNodes;
        const nodes = try a.alloc(Node, n);
        errdefer a.free(nodes);
        var parent = n;
        for (items, 0..) |item, i| {
            while (parent != n and nodes[parent].depth >= item.depth) {
                nodes[parent].end = i;
                parent = nodes[parent].parent;
            }
            const depth = if (parent == n) 0 else nodes[parent].depth + 1;
            if (item.depth != depth) return error.InvalidDepth;
            nodes[i] = .{ .depth = depth, .parent = parent, .end = n, .open = item.expanded };
            parent = i;
        }
        const index = try a.alloc(Block, base * 2);
        @memset(index, .{});
        for (index[base..][0..n]) |*leaf| leaf.count = 1;
        var i = base;
        while (i > 1) {
            i -= 1;
            index[i].count = index[2 * i].count + index[2 * i + 1].count;
        }
        var tree = Tree{ .allocator = a, .nodes = nodes, .index = index };
        for (nodes, 0..) |*node, id| {
            if (node.end == id + 1) {
                node.open = false;
            } else if (!node.open) {
                tree.cover(1, 0, base, id + 1, node.end, true);
            }
        }
        return tree;
    }

    pub fn deinit(self: *Tree) void {
        self.allocator.free(self.index);
        self.allocator.free(self.nodes);
        self.* = undefined;
    }

    fn cover(self: *Tree, b: usize, lo: usize, hi: usize, start: usize, end: usize, hide: bool) void {
        if (start <= lo and hi <= end) {
            if (hide) self.index[b].covered += 1 else self.index[b].covered -= 1;
            return;
        }
        const mid = lo + (hi - lo) / 2;
        if (start < mid) self.cover(2 * b, lo, mid, start, end, hide);
        if (mid < end) self.cover(2 * b + 1, mid, hi, start, end, hide);
        self.index[b].count = self.index[2 * b].visibleCount() + self.index[2 * b + 1].visibleCount();
    }

    pub fn count(self: *const Tree) usize {
        return self.index[1].visibleCount();
    }

    pub fn nodeAt(self: *const Tree, row: usize) ?usize {
        if (row >= self.count()) return null;
        var rank = row;
        var b: usize = 1;
        const base = self.index.len / 2;
        while (b < base) {
            b *= 2;
            const left = self.index[b].visibleCount();
            if (rank >= left) {
                rank -= left;
                b += 1;
            }
        }
        return b - base;
    }

    pub fn rowOf(self: *const Tree, id: usize) ?usize {
        if (id >= self.nodes.len) return null;
        var b = self.index.len / 2 + id;
        var rank: usize = 0;
        while (true) : (b /= 2) {
            if (self.index[b].covered != 0) return null;
            if (b == 1) return rank;
            if (b % 2 != 0) rank += self.index[b - 1].visibleCount();
        }
    }

    pub fn selected(self: *const Tree) ?usize {
        return self.nodeAt(self.cursor.index);
    }

    pub fn expanded(self: *const Tree, id: usize) bool {
        return id < self.nodes.len and self.nodes[id].open;
    }

    /// Return false for an unchanged state, a leaf, or an invalid identifier.
    /// Closing a branch containing the cursor moves focus to the branch.
    pub fn setExpanded(self: *Tree, id: usize, open: bool) bool {
        if (id >= self.nodes.len) return false;
        const node = &self.nodes[id];
        if (node.end == id + 1 or node.open == open) return false;
        const focus = self.selected() orelse return false;
        self.cover(1, 0, self.index.len / 2, id + 1, node.end, !open);
        node.open = open;
        self.painted.invalidate();
        self.cursor.index = self.rowOf(focus) orelse self.rowOf(id).?;
        return true;
    }

    /// Open the ancestor path and select the original node. Non-recursive even
    /// when the forest consists of one very deep chain.
    pub fn reveal(self: *Tree, id: usize) bool {
        if (id >= self.nodes.len) return false;
        var parent = self.nodes[id].parent;
        while (parent != self.nodes.len) : (parent = self.nodes[parent].parent) {
            _ = self.setExpanded(parent, true);
        }
        self.cursor.index = self.rowOf(id).?;
        return true;
    }

    fn indent(depth: usize, width: usize) usize {
        return @min(depth *| 2, width -| 3);
    }

    pub fn handle(self: *Tree, ev: input.Event, r: Rect) Result {
        const n = self.count();
        if (!self.painted.accepts(ev, r, n)) return .ignored;
        if (r.w == 0 or r.h == 0 or n == 0) return .ignored;
        self.cursor.fit(n, r.h);
        switch (ev) {
            .mouse => |m| {
                if (!inside(m, r)) return .ignored;
                if (m.button == .left) {
                    const w = content(r.w, n, r.h);
                    const x = m.x - r.x;
                    if (x >= w) return .ignored;
                    const clicked = self.painted.at(m.y - r.y) orelse return .ignored;
                    const id = self.nodeAt(clicked.index) orelse return .ignored;
                    self.cursor = clicked;
                    const node = self.nodes[id];
                    if (x == indent(node.depth, w)) _ = self.setExpanded(id, !node.open);
                    self.cursor.fit(self.count(), r.h);
                    return .changed;
                }
            },
            .key => |k| {
                if (!plain(k.mods)) return .ignored;
                const id = self.selected().?;
                const node = self.nodes[id];
                switch (k.code) {
                    .enter => return .{ .activate = id },
                    .right => if (node.open) {
                        self.cursor.index += 1;
                    } else if (!self.setExpanded(id, true)) return .ignored,
                    .left => if (node.open) {
                        _ = self.setExpanded(id, false);
                    } else if (self.rowOf(node.parent)) |rank| {
                        self.cursor.index = rank;
                    } else return .ignored,
                    .char => if (k.cp != ' ' or !self.setExpanded(id, !node.open)) return .ignored,
                    else => if (!navigate(&self.cursor, ev, n, r.h)) return .ignored,
                }
                self.cursor.fit(self.count(), r.h);
                return .changed;
            },
            else => return .ignored,
        }
        return if (navigate(&self.cursor, ev, n, r.h)) .changed else .ignored;
    }

    /// Call label(ctx, original_index) when space remains for text. Its borrowed
    /// result only needs to survive until the next callback.
    pub fn draw(self: *Tree, c: Canvas, theme: Theme, ctx: anytype, comptime label: anytype) usize {
        c.clear(theme.normal());
        const n = self.count();
        const slice = visible(&self.cursor, n, c.h);
        self.painted = .{ .bounds = area(c), .count = n, .slice = slice };
        if (c.w == 0 or c.h == 0) return 0;
        const w = content(c.w, n, c.h);
        for (slice.start..slice.end, 0..) |rank, y| {
            const id = self.nodeAt(rank).?;
            const node = self.nodes[id];
            const row = line(c, y, w);
            const active = self.cursor.index == rank;
            const style = if (active) theme.selectionStyle(true) else theme.normal();
            if (active) row.clear(style);
            var x = indent(node.depth, w);
            if (node.end > id + 1) {
                row.put(x, 0, if (node.open) '▾' else '▸', style);
                x += @as(usize, if (w > 2) 2 else 1);
            } else if (w > 2) x += 2;
            if (x < w) widgets.label(row.view(.{ .x = x, .w = w - x, .h = 1 }), label(ctx, id), .left, style);
        }
        if (w < c.w) widgets.scrollbar(c, n, slice.start, theme);
        return slice.len();
    }
};

/// An owned virtual.Log with a search cursor. Use append and clear on the
/// view so that the highlighted row tracks eviction. Draw never scans history.
pub const LogView = struct {
    log: virtual.Log,
    match: ?usize = null,
    rows: usize = 0,

    /// Horizontal position in display cells. Opt into Left, Right and 0
    /// when these keys are available in the host.
    offset: usize = 0,
    pan_keys: bool = false,
    target: ?struct { start: usize, end: usize } = null,

    pub const Direction = enum { next, previous };

    pub fn init(a: std.mem.Allocator, slots: usize, line_bytes: usize) !LogView {
        return .{ .log = try virtual.Log.init(a, slots, line_bytes) };
    }

    pub fn deinit(self: *LogView) void {
        self.log.deinit();
        self.* = undefined;
    }

    pub fn append(self: *LogView, bytes: Text) void {
        self.appendRecord(bytes, false);
    }

    /// Mark an already truncated input record without modifying searchable text.
    pub fn appendRecord(self: *LogView, bytes: Text, truncated_input: bool) void {
        if (self.log.len == self.log.capacity()) {
            if (self.match) |i| self.match = if (i == 0) null else i - 1;
        }
        self.log.appendRecord(bytes, truncated_input);
    }

    pub fn clear(self: *LogView) void {
        self.log.clear();
        self.offset = 0;
        self.match = null;
    }

    pub fn following(self: *const LogView) bool {
        return self.log.view.follow;
    }

    pub fn pause(self: *LogView) void {
        self.log.view.fit(self.log.len, @max(1, self.rows));
        self.log.view.follow = false;
    }

    pub fn follow(self: *LogView) void {
        self.match = null;
        self.offset = 0;
        self.log.view.end(self.log.len, @max(1, self.rows));
    }

    /// Search retained bytes with ASCII case folding. Start at the visible
    /// edge or after the last hit, wrapping once. Empty queries clear the hit.
    pub fn find(self: *LogView, query: Text, direction: Direction, rows: usize) ?usize {
        const n = self.log.len;
        if (n == 0 or query.len == 0) {
            self.match = null;
            return null;
        }
        self.rows = rows;
        const slice = self.log.view.visible(n, @max(1, rows));
        var i = switch (direction) {
            .next => if (self.match) |hit| (hit + 1) % n else slice.start,
            .previous => if (self.match) |hit| (if (hit == 0) n - 1 else hit - 1) else slice.end - 1,
        };
        for (0..n) |_| {
            const text = self.log.get(i).?;
            if (std.ascii.indexOfIgnoreCase(text, query)) |byte| {
                // Remember cell coordinates, never the borrowed query. A
                // substring can start or end inside a display glyph.
                const start = uni.snap(text, byte, false);
                const end = uni.snap(text, byte + query.len, true);
                const column = uni.width(text[0..start]);
                self.target = .{ .start = column, .end = column + uni.width(text[start..end]) };
                self.match = i;
                self.log.view.reveal(i, n, @max(1, rows));
                return i;
            }
            i = if (direction == .next) (i + 1) % n else if (i == 0) n - 1 else i - 1;
        }
        self.match = null;
        return null;
    }

    fn limit(self: *LogView, width: usize, height: usize) usize {
        const slice = self.log.view.visible(self.log.len, height);
        var longest: usize = 0;
        for (slice.start..slice.end) |i| {
            const marker: usize = @intFromBool(width > 2 and self.log.truncated(i));
            longest = @max(longest, uni.width(self.log.get(i).?) + marker);
        }
        return longest -| width;
    }

    fn pan(self: *LogView, k: input.Key, r: Rect) bool {
        const step = std.math.clamp(r.w -| 3, 1, 8);
        const next = switch (k.code) {
            .left => self.offset -| step,
            .right => @min(self.offset +| step, self.limit(r.w, r.h)),
            .char => if (k.cp == '0') @as(usize, 0) else return false,
            else => return false,
        };
        if (next != self.offset) {
            self.pause();
            self.offset = next;
            self.target = null;
        }
        return true;
    }

    pub fn handle(self: *LogView, ev: input.Event, r: Rect) bool {
        if (r.w == 0 or r.h == 0) return false;
        self.rows = r.h;
        switch (ev) {
            .mouse => |m| if (!inside(m, r)) return false,
            .key => |k| {
                if (!plain(k.mods)) return false;
                if (self.pan_keys and self.pan(k, r)) return true;
                if (k.code == .char and k.cp == ' ') {
                    if (self.following()) self.pause() else self.follow();
                    return true;
                }
            },
            else => return false,
        }
        if (!self.log.handle(ev, r.h)) return false;
        if (self.following()) self.offset = 0;
        self.match = null;
        return true;
    }

    pub fn draw(self: *LogView, c: Canvas, theme: Theme) usize {
        if (c.h == 0 or c.w == 0) return 0;
        self.rows = c.h;
        if (self.match) |i| {
            self.log.view.reveal(i, self.log.len, c.h);
            if (self.target) |hit| {
                // Leave room for the ellipsis and some surrounding context.
                const usable = c.w - @as(usize, @intFromBool(c.w > 2));
                const margin = (usable -| (hit.end - hit.start)) / 2;
                self.offset = if (hit.end <= usable) 0 else hit.start -| margin;
            }
        }
        if (self.offset != 0) self.offset = @min(self.offset, self.limit(c.w, c.h));
        const slice = self.log.view.visible(self.log.len, c.h);
        c.clear(theme.normal());
        for (slice.start..slice.end, 0..) |i, y| {
            const row = line(c, y, c.w);
            const active = self.match == i;
            const style = if (active) theme.selectionStyle(true) else theme.normal();
            if (active) row.clear(style);
            var text = self.log.get(i).?;
            var col: usize = 0;
            while (col < self.offset) {
                const glyph = uni.next(text) orelse break;
                col += glyph.width;
                text = text[glyph.len..];
            }
            // Leave one blank cell when a wide glyph crosses the left edge.
            const x = col -| self.offset;
            const show_hit = active and self.target != null and self.target.?.end - self.target.?.start >= c.w;
            if (c.w <= 2 or show_hit) {
                _ = row.text(x, 0, text, style);
            } else if (self.log.truncated(i) and col >= self.offset) {
                const used = line(row, 0, c.w - 1).text(x, 0, text, style);
                row.put(x + used, 0, '…', style);
            } else {
                widgets.label(row.view(.{ .x = x, .w = c.w - x, .h = 1 }), text, .left, style);
            }
        }
        return slice.len();
    }
};

const t = std.testing;
fn key(code: input.Code) input.Event {
    return .{ .key = .{ .code = code } };
}
fn press(x: usize, y: usize, button: input.MouseButton) input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .kind = .press, .button = button } };
}

const Probe = struct {
    fetched: [16]usize = undefined,
    calls: usize = 0,
    fn label(self: *Probe, id: usize) Text {
        self.fetched[self.calls] = id;
        self.calls += 1;
        return "海洋";
    }
    fn paint(self: *Probe, row: *Table.Row, id: usize) void {
        row.write(self.label(id));
        row.write("a");
        if (row.next()) |cell| _ = cell.text(0, 0, "♥", row.style);
    }
};

test "table clips flexible cells, draws only the active page and never orders records" {
    var grid = try core.Grid.init(t.allocator, 24, 8);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 4, .y = 2, .h = 4, .w = 14 });
    const r = area(c);
    var table = Table{ .columns = &.{
        .{ .title = "A", .width = 3 },
        .{ .title = "B", .alignment = .right },
        .{ .title = "C" },
    } };
    var probe = Probe{};
    const n = 100_000;
    try t.expect(table.handle(key(.end), r, n) == .changed);
    try t.expectEqual(3, table.draw(c, n, .{}, &probe, Probe.paint));
    try t.expectEqualSlices(usize, &.{ 99997, 99998, 99999 }, probe.fetched[0..probe.calls]);
    try t.expect(c.get(0, 1).cp == '海' and c.get(1, 1).cp == 0 and c.get(2, 1).cp == '…');
    try t.expect(c.get(7, 1).cp == 'a' and c.get(9, 1).cp == '♥');
    try t.expect(c.get(13, 3).cp == '┃');
    try t.expect(c.get(0, 0).style.attrs.underline and !c.get(9, 0).style.attrs.underline);
    try t.expect(c.get(0, 3).style.attrs.reverse and !c.get(0, 1).style.attrs.reverse);
    try t.expect(table.handle(press(3, 3, .left), r, n) == .ignored);
    try t.expect(table.handle(press(7, 2, .left), r, n) == .ignored);
    try t.expect(table.handle(press(17, 3, .left), r, n) == .ignored);
    try t.expect(table.handle(press(4, 3, .left), r, n) == .changed);
    try t.expectEqual(n - 3, table.handle(key(.enter), r, n).activate);
    const requested = table.handle(press(8, 2, .left), r, n).sort;
    try t.expect(table.sort == null and requested.column == 1 and !requested.descending);
    table.sort = requested;
    const sort_key = input.Event{ .key = .{ .code = .char, .cp = 's' } };
    try t.expect(table.handle(sort_key, r, n).sort.descending);
    try t.expect(table.handle(key(.right), r, n) == .changed);
    try t.expectEqual(2, table.handle(sort_key, r, n).sort.column);
    _ = table.draw(c, n, .{}, &probe, Probe.paint);
    try t.expectEqual('↑', c.get(7, 0).cp);
    try t.expect(!c.get(0, 0).style.attrs.underline and c.get(9, 0).style.attrs.underline);
    try t.expect(table.handle(press(7, 4, .wheel_up), r, n) == .changed);
    try t.expectEqual(n - 6, table.selection.first);
    try t.expect(table.handle(press(4, 5, .left), r, 2) == .ignored);
    try t.expect(table.handle(key(.enter), r, 2) == .ignored);
    _ = table.draw(c, 2, .{}, &probe, Probe.paint);
    try t.expect(table.handle(key(.enter), r, 2).activate == 1);
    try t.expect(table.handle(key(.enter), r, 0) == .ignored);
    try t.expectEqual(0, table.draw(c, 0, .{}, &probe, Probe.paint));
    try t.expectEqual(' ', c.get(0, 1).cp);
}

test "table resolves queued clicks against painted rows, not the pending scroll" {
    var grid = try core.Grid.init(t.allocator, 24, 4);
    defer grid.deinit();
    const c = grid.canvas();
    const r = area(c);
    const n = 100_000;
    var table = Table{ .columns = &.{.{ .title = "Project" }} };
    var probe = Probe{};
    _ = table.draw(c, n, .{}, &probe, Probe.paint);
    try t.expectEqualSlices(usize, &.{ 0, 1, 2 }, probe.fetched[0..probe.calls]);
    for ([_]input.Event{ key(.end), press(2, 1, .wheel_down) }) |scroll| {
        _ = table.handle(scroll, r, n);
        _ = table.range(n, r.h);
        try t.expect(table.selection.first > 0);
        try t.expect(table.handle(press(2, 2, .left), r, n) == .changed);
        try t.expectEqual(1, table.handle(key(.enter), r, n).activate);
        try t.expectEqual(0, table.selection.first);
    }
}

test "table blocks stale clicks and Enter until the changed data is painted" {
    var grid = try core.Grid.init(t.allocator, 24, 4);
    defer grid.deinit();
    const c = grid.canvas();
    const r = area(c);
    var table = Table{ .columns = &.{.{ .title = "Project" }} };
    var probe = Probe{};
    _ = table.handle(key(.end), r, 10);
    try t.expectEqual(9, table.handle(key(.enter), r, 10).activate);
    const click = press(2, 1, .left);
    for (0..4) |i| {
        _ = table.draw(c, 10, .{}, &probe, Probe.paint);
        const before = table.selection;
        var bounds = r;
        var n: usize = 10;
        switch (i) {
            0 => table.sort = table.handle(press(2, 0, .left), r, n).sort,
            1 => n = 2,
            2 => bounds.x = 1,
            else => table.invalidate(),
        }
        try t.expect(table.handle(click, bounds, n) == .ignored);
        try t.expect(table.handle(key(.enter), bounds, n) == .ignored);
        try t.expectEqual(before, table.selection);
        // Reverting the count or bounds alone does not publish a new frame.
        try t.expect(table.handle(click, r, 10) == .ignored);
    }
    _ = table.draw(c, 10, .{}, &probe, Probe.paint);
    try t.expect(table.handle(click, r, 10) == .changed);
    try t.expectEqual(7, table.handle(key(.enter), r, 10).activate);
}

test "table handles degenerate geometry, extreme indices and stale input" {
    var grid = try core.Grid.init(t.allocator, 2, 3);
    defer grid.deinit();
    const c = grid.canvas();
    const max = std.math.maxInt(usize);
    var table = Table{ .columns = &.{.{ .title = "海", .width = max }} };
    var probe = Probe{};
    try t.expect(table.handle(key(.end), area(c), max) == .changed);
    try t.expectEqual(2, table.draw(c, max, .{}, &probe, Probe.paint));
    try t.expectEqual(max - 1, probe.fetched[1]);
    try t.expect(table.handle(press(max, max, .wheel_down), area(c), max) == .ignored);
    try t.expect(table.handle(.{ .key = .{ .code = .home, .mods = .{ .ctrl = true } } }, area(c), max) == .ignored);
    try t.expect(table.handle(.{ .paste_byte = 's' }, area(c), max) == .ignored);
    for ([_]Rect{ .{}, .{ .w = 1, .h = 1 }, .{ .h = 3 } }) |rect| {
        try t.expectEqual(0, table.draw(c.view(rect), max, .{}, &probe, Probe.paint));
        try t.expect(table.handle(key(.enter), rect, max) == .ignored);
    }
    table.columns = &.{};
    try t.expectEqual(0, table.draw(c, max, .{}, &probe, Probe.paint));
    try t.expectEqual(2, probe.calls);
}

test "tree retains nested expansion, resolves original identifiers and restores focus" {
    var tree = try Tree.init(t.allocator, &.{
        .{ .depth = 0 }, .{ .depth = 1 }, .{ .depth = 2 }, .{ .depth = 2 }, .{ .depth = 1 }, .{ .depth = 0 },
    });
    defer tree.deinit();
    var grid = try core.Grid.init(t.allocator, 20, 8);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 12, .h = 4 });
    const r = area(c);
    var probe = Probe{};
    try t.expectEqual(2, tree.draw(c, .{}, &probe, Probe.label));
    try t.expectEqualSlices(usize, &.{ 0, 5 }, probe.fetched[0..probe.calls]);
    try t.expectEqual('▸', c.get(0, 0).cp);
    try t.expect(tree.handle(press(1, 1, .left), r) == .ignored);
    try t.expect(tree.handle(press(2, 4, .left), r) == .ignored);
    try t.expect(tree.handle(press(2, 1, .left), r) == .changed);
    try t.expect(tree.handle(key(.right), r) == .changed and tree.selected() == 1);
    _ = tree.draw(c, .{}, &probe, Probe.label);
    try t.expect(tree.handle(press(4, 2, .left), r) == .changed and tree.expanded(1));
    try t.expect(tree.handle(key(.right), r) == .changed and tree.selected() == 2);
    try t.expect(tree.handle(key(.left), r) == .changed and tree.selected() == 1);
    try t.expect(tree.handle(key(.left), r) == .changed and !tree.expanded(1));
    try t.expect(tree.reveal(3) and tree.handle(key(.enter), r).activate == 3);
    try t.expect(tree.setExpanded(0, false) and tree.selected() == 0 and tree.expanded(1));
    try t.expect(tree.setExpanded(1, false) and tree.count() == 2);
    try t.expect(tree.handle(key(.end), r) == .changed and tree.selected() == 5);
    try t.expect(tree.setExpanded(0, true) and tree.selected() == 5);
    try t.expect(tree.count() == 4 and tree.rowOf(2) == null);
    try t.expect(tree.handle(press(2, 2, .wheel_up), r) == .changed and tree.selected() == 0);
    try t.expect(!tree.reveal(6) and !tree.setExpanded(2, true));
    try t.expect(tree.handle(.{ .key = .{ .code = .char, .cp = ' ' } }, r) == .changed);
    try t.expect(tree.count() == 2);
}

test "tree resolves queued clicks against the original painted nodes" {
    var grid = try core.Grid.init(t.allocator, 24, 3);
    defer grid.deinit();
    const c = grid.canvas();
    const r = area(c);
    const roots = [_]Tree.Item{.{ .depth = 0 }} ** 10;
    var tree = try Tree.init(t.allocator, &roots);
    defer tree.deinit();
    var probe = Probe{};
    _ = tree.draw(c, .{}, &probe, Probe.label);
    _ = tree.handle(key(.end), r);
    try t.expect(tree.handle(press(2, 1, .left), r) == .changed);
    try t.expectEqual(1, tree.handle(key(.enter), r).activate);
    try t.expectEqual(0, tree.cursor.first);
    var moved = r;
    moved.x = 3;
    try t.expect(tree.handle(press(2, 2, .left), moved) == .ignored);
    try t.expect(tree.handle(key(.enter), moved) == .ignored);
    try t.expectEqual(1, tree.selected().?);
}

test "expanding a tree cannot redirect a queued click to an unseen child" {
    var grid = try core.Grid.init(t.allocator, 24, 3);
    defer grid.deinit();
    const c = grid.canvas();
    const r = area(c);
    var tree = try Tree.init(t.allocator, &.{ .{ .depth = 0 }, .{ .depth = 1 }, .{ .depth = 0 } });
    defer tree.deinit();
    var probe = Probe{};
    _ = tree.draw(c, .{}, &probe, Probe.label);
    try t.expectEqualSlices(usize, &.{ 0, 2 }, probe.fetched[0..probe.calls]);
    _ = tree.handle(key(.right), r);
    try t.expect(tree.handle(press(2, 1, .left), r) == .ignored);
    try t.expect(tree.handle(key(.enter), r) == .ignored);
    try t.expectEqual(0, tree.selected().?);
    // Returning to the old count must not revive stale hit regions.
    try t.expect(tree.setExpanded(0, false));
    try t.expect(tree.handle(press(2, 1, .left), r) == .ignored);
    _ = tree.draw(c, .{}, &probe, Probe.label);
    try t.expect(tree.handle(press(2, 1, .left), r) == .changed);
    try t.expectEqual(2, tree.handle(key(.enter), r).activate);
}

test "tree rank index agrees with naive visibility after arbitrary nested toggles" {
    var random = std.Random.DefaultPrng.init(2026);
    const rng = random.random();
    var items: [133]Tree.Item = undefined;
    var depth: usize = 0;
    for (&items, 0..) |*item, i| {
        if (i != 0) depth = if (rng.boolean()) depth + 1 else rng.uintLessThan(usize, depth + 1);
        item.* = .{ .depth = depth, .expanded = rng.boolean() };
    }
    var tree = try Tree.init(t.allocator, &items);
    defer tree.deinit();
    for (0..512) |_| {
        const id = rng.uintLessThan(usize, items.len);
        items[id].expanded = !items[id].expanded;
        _ = tree.setExpanded(id, items[id].expanded);
        var hidden: usize = items.len;
        var rank: usize = 0;
        for (items, 0..) |item, i| {
            if (item.depth > hidden) {
                try t.expect(tree.rowOf(i) == null);
                continue;
            }
            hidden = if (item.expanded) items.len else item.depth;
            try t.expect(tree.nodeAt(rank) == i and tree.rowOf(i) == rank);
            rank += 1;
        }
        try t.expect(rank == tree.count() and tree.nodeAt(rank) == null);
    }
}

test "tree validates topology and releases partially allocated storage" {
    try t.expectError(error.InvalidDepth, Tree.init(t.allocator, &.{.{ .depth = 1 }}));
    try t.expectError(error.InvalidDepth, Tree.init(t.allocator, &.{ .{ .depth = 0 }, .{ .depth = 2 } }));
    var fail = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 1 });
    try t.expectError(error.OutOfMemory, Tree.init(fail.allocator(), &.{.{ .depth = 0 }}));
    var tree = try Tree.init(t.allocator, &.{});
    defer tree.deinit();
    try t.expect(tree.selected() == null and tree.count() == 0 and !tree.reveal(0));
}

test "log search wraps, pauses and tracks eviction while appends continue" {
    var grid = try core.Grid.init(t.allocator, 12, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var view = try LogView.init(t.allocator, 4, 7);
    defer view.deinit();
    try t.expect(view.find("err", .next, 0) == null);
    for ([_]Text{ "ERR one", "ok", "err 海洋", "end" }) |msg| view.append(msg);
    try t.expect(view.find("ERR", .previous, 2) == 2 and !view.following());
    try t.expect(view.draw(c, .{}) == 2 and c.get(6, 0).cp == '…');
    try t.expect(c.get(0, 0).style.attrs.reverse);
    try t.expect(view.find("err", .next, 2) == 0);
    try t.expect(view.find("err", .previous, 2) == 2);
    view.append("new");
    try t.expect(view.match == 1 and view.log.view.first == 0);
    view.append("more");
    view.append("more");
    try t.expect(view.match == null and !view.following());
    try t.expect(view.find("err", .next, 2) == null);
    try t.expect(!view.handle(press(12, 1, .wheel_down), area(c)));
    try t.expect(view.handle(key(.end), area(c)) and view.following());
    const space = input.Event{ .key = .{ .code = .char, .cp = ' ' } };
    try t.expect(view.handle(space, area(c)) and !view.following());
    try t.expect(view.handle(space, area(c)) and view.following());
    view.clear();
    try t.expect(view.following() and view.match == null and view.log.len == 0);
}

test "deep paths keep a usable disclosure target through tiny resizes" {
    const n = 4096;
    const items = try t.allocator.alloc(Tree.Item, n);
    defer t.allocator.free(items);
    for (items, 0..) |*item, i| item.* = .{ .depth = i };
    var tree = try Tree.init(t.allocator, items);
    defer tree.deinit();
    try t.expect(tree.count() == 1 and tree.reveal(n - 1));
    try t.expect(tree.count() == n and tree.selected() == n - 1);
    var grid = try core.Grid.init(t.allocator, 5, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var probe = Probe{};
    try t.expect(tree.draw(c, .{}, &probe, Probe.label) == 2);
    try t.expectEqualSlices(usize, &.{ n - 2, n - 1 }, probe.fetched[0..probe.calls]);
    try t.expect(c.get(1, 0).cp == '▾' and c.get(3, 0).cp == '…');
    const tiny = c.view(.{ .w = 1, .h = 2 });
    try t.expect(tree.draw(tiny, .{}, &probe, Probe.label) == 2);
    try t.expect(tiny.get(0, 0).cp == '▾' and tiny.get(0, 1).cp == '…');
    try t.expect(tree.handle(press(1, 0, .left), area(tiny)) == .ignored);
    try t.expect(tree.handle(press(0, 0, .left), area(tiny)) == .changed);
    try t.expect(tree.count() == n - 1 and tree.selected() == n - 2);
    try t.expect(tree.draw(c.view(.{}), .{}, &probe, Probe.label) == 0);
    try t.expect(tree.setExpanded(0, false) and tree.selected() == 0);
}

test "log search survives a hidden viewport and smaller page" {
    var grid = try core.Grid.init(t.allocator, 10, 4);
    defer grid.deinit();
    const c = grid.canvas();
    var view = try LogView.init(t.allocator, 8, 16);
    defer view.deinit();
    for ([_]Text{ "a", "b", "海", "d" }) |msg| view.append(msg);
    try t.expectEqual(2, view.find("海", .next, c.h).?);
    try t.expectEqual(0, view.draw(c.view(.{}), .{}));
    try t.expectEqual(1, view.draw(c.view(.{ .w = 4, .h = 1 }), .{}));
    try t.expect(c.get(0, 0).cp == '海' and c.get(1, 0).cp == 0);
    try t.expect(view.handle(key(.up), area(c)) and view.match == null);
}

test "log search reveals a match by cell column, including across resizes" {
    var grid = try core.Grid.init(t.allocator, 48, 2);
    defer grid.deinit();
    var view = try LogView.init(t.allocator, 2, 128);
    defer view.deinit();
    view.append("海" ** 8 ++ "e\u{301}ERROR reason");
    view.append("other");
    try t.expectEqual(0, view.find("error", .next, 2).?);
    const c = grid.canvas();
    for (0..14) |width| {
        const small = c.view(.{ .w = width, .h = 2 });
        _ = view.draw(small, .{});
        if (width == 0) continue;
        const x = 17 - view.offset;
        for ("ERROR"[0..@min(5, width)], 0..) |ch, i| {
            try t.expectEqual(ch, small.get(x + i, 0).cp);
            try t.expect(small.get(x + i, 0).style.attrs.reverse);
        }
    }
    _ = view.draw(c, .{});
    try t.expectEqual(0, view.offset);
    try t.expectEqual('E', c.get(17, 0).cp);
}

test "log pan keeps glyphs whole, preserves input clipping and resets on follow" {
    var grid = try core.Grid.init(t.allocator, 12, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var view = try LogView.init(t.allocator, 2, 128);
    defer view.deinit();
    view.append("1234567海" ++ "a" ** 24);
    view.appendRecord("0123456789xyz", true);
    _ = view.draw(c, .{});
    try t.expectEqual('…', c.get(11, 0).cp);
    try t.expect(!view.handle(key(.right), area(c)));
    view.pan_keys = true;
    try t.expect(view.handle(key(.right), area(c)) and !view.following());
    _ = view.draw(c, .{});
    try t.expectEqual(8, view.offset);
    try t.expectEqual(' ', c.get(0, 0).cp);
    try t.expectEqual('a', c.get(1, 0).cp);
    try t.expectEqual('…', c.get(5, 1).cp);
    for (0..10) |_| _ = view.handle(key(.right), area(c));
    try t.expectEqual(21, view.offset);
    try t.expect(view.handle(key(.left), area(c)) and view.offset == 13);
    try t.expect(view.handle(.{ .key = .{ .code = .char, .cp = '0' } }, area(c)) and view.offset == 0);
    _ = view.handle(key(.right), area(c));
    try t.expect(view.handle(key(.end), area(c)) and view.following() and view.offset == 0);
    _ = view.handle(key(.right), area(c));
    view.follow();
    try t.expect(view.offset == 0 and view.following());
}

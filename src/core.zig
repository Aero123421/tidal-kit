//! Allocator-owned cell storage, borrowed views and single-line drawing.
//! A Grid must outlive its Canvases. All coordinates are in terminal columns.
const std = @import("std");
const unicode = @import("unicode.zig");

pub const width = unicode.width;
pub const Color = u32;

/// Blend two 0xRRGGBB colors in sRGB byte space, clamping t to [0, 1].
pub fn mix(a: Color, b: Color, t: f32) Color {
    if (!(t > 0)) return a & 0xffffff;
    if (t >= 1) return b & 0xffffff;
    const p: u32 = @intFromFloat(t * 256 + 0.5);
    const q = 256 - p;
    // Red and blue accumulate in independent 16-bit lanes.
    const rb = (a & 0xff00ff) * q + (b & 0xff00ff) * p + 0x800080;
    const g = (a & 0x00ff00) * q + (b & 0x00ff00) * p + 0x008000;
    return ((rb >> 8) & 0xff00ff) | ((g >> 8) & 0x00ff00);
}

pub const Attrs = packed struct(u8) {
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    reverse: bool = false,
    strike: bool = false,
    _pad: u2 = 0,
};

pub const Style = struct {
    fg: Color = 0xffffff,
    bg: Color = 0,
    attrs: Attrs = .{},

    pub inline fn eql(a: Style, b: Style) bool {
        return a.fg == b.fg and a.bg == b.bg and
            @as(u8, @bitCast(a.attrs)) == @as(u8, @bitCast(b.attrs));
    }
};

/// A partial update to colors and attributes. Color blending is in sRGB
/// byte space, independently of emphasis. Clear first, then add.
pub const StylePatch = struct {
    fg: ?Color = null,
    bg: ?Color = null,
    opacity: f32 = 1,
    add: Attrs = .{},
    remove: Attrs = .{},
};

pub const Rect = struct {
    x: usize = 0,
    y: usize = 0,
    w: usize = 0,
    h: usize = 0,

    pub fn inset(self: Rect, dx: usize, dy: usize) Rect {
        return .{
            .x = self.x +| @min(self.w, dx),
            .y = self.y +| @min(self.h, dy),
            .w = self.w -| dx -| dx,
            .h = self.h -| dy -| dy,
        };
    }

    pub fn intersect(self: Rect, b: Rect) Rect {
        const right = @min(self.x +| self.w, b.x +| b.w);
        const bottom = @min(self.y +| self.h, b.y +| b.h);
        const x = @min(right, @max(self.x, b.x));
        const y = @min(bottom, @max(self.y, b.y));
        return .{ .x = x, .y = y, .w = right - x, .h = bottom - y };
    }
};

pub const Cell = struct {
    /// A zero cp is reserved for the trailing column of a wide glyph.
    cp: u21 = ' ',
    style: Style = .{},
    tail: Tail = .{},

    pub const Tail = packed struct(u64) {
        a: u21 = 0,
        b: u21 = 0,
        c: u21 = 0,
        wide: bool = false,
    };

    /// Compare meaningful fields only. Struct padding may be undefined.
    pub inline fn eql(a: Cell, b: Cell) bool {
        return a.cp == b.cp and a.style.eql(b.style) and
            @as(u64, @bitCast(a.tail)) == @as(u64, @bitCast(b.tail));
    }
};

/// Half-open range of possibly changed columns. Empty when lo >= hi.
pub const Dirty = struct {
    lo: usize = std.math.maxInt(usize),
    hi: usize = 0,

    pub inline fn include(self: *Dirty, lo: usize, hi: usize) void {
        self.lo = @min(self.lo, lo);
        self.hi = @max(self.hi, hi);
    }
};

pub const Grid = struct {
    allocator: std.mem.Allocator,
    w: usize,
    h: usize,
    cells: []Cell,
    dirty: []Dirty,
    rows: Dirty = .{},
    /// Requested input position in grid coordinates. The rendered caret is
    /// still part of the cells, independent of terminal cursor visibility.
    text_cursor: ?TextCursor = null,
    /// Foreground state while painting. A keyboard owner can keep its
    /// viewport and selection when the terminal temporarily loses focus.
    window_focused: bool = true,
    // Zero for explicit input positions. Track both cells of a painted
    // editor caret so even a write to its continuation releases the anchor.
    editor_cursor_width: u2 = 0,
    // Frame-local routing identity, independent of cell content and style.
    input_targets: @import("input_boundary.zig").Targets = .{},
    /// Advanced by Renderer on each successful size change, including a
    /// shrink and restore between two paints of the same control.
    resize_epoch: u32 = 0,

    pub const TextCursor = struct { x: u16, y: u16 };

    pub const max_axis = 8192;
    pub const max_cells = 1024 * 1024;

    pub fn init(allocator: std.mem.Allocator, w: usize, h: usize) !Grid {
        if (w == 0 or h == 0 or w > max_axis or h > max_axis or w > max_cells / h) return error.InvalidSize;
        const cells = try allocator.alloc(Cell, w * h);
        errdefer allocator.free(cells);
        const dirty = try allocator.alloc(Dirty, h);
        @memset(cells, Cell{});
        @memset(dirty, Dirty{ .lo = 0, .hi = w });
        return .{ .allocator = allocator, .w = w, .h = h, .cells = cells, .dirty = dirty, .rows = .{ .lo = 0, .hi = h } };
    }

    pub fn deinit(self: *Grid) void {
        self.allocator.free(self.dirty);
        self.allocator.free(self.cells);
        self.* = undefined;
    }

    pub fn canvas(self: *Grid) Canvas {
        return .{ .grid = self, .w = self.w, .h = self.h };
    }

    fn releaseCursor(self: *Grid) void {
        self.text_cursor = null;
        self.editor_cursor_width = 0;
    }

    // Check once per written run or fill, independent of dirty tracking.
    // A later painter can cover a caret even with identical cell contents.
    inline fn coverEditor(self: *Grid, left: usize, right: usize, top: usize, bottom: usize) void {
        if (self.editor_cursor_width == 0) return;
        const pos = self.text_cursor orelse return;
        if (top <= pos.y and pos.y < bottom and left < right and
            pos.x < right and left < pos.x + self.editor_cursor_width) self.releaseCursor();
    }

    pub fn markAll(self: *Grid) void {
        self.rows = .{ .lo = 0, .hi = self.h };
        @memset(self.dirty, Dirty{ .lo = 0, .hi = self.w });
    }

    pub fn markClean(self: *Grid) void {
        self.rows = .{};
        @memset(self.dirty, Dirty{});
    }
};

/// A frozen copy of a cell rectangle. Capture an expensive chart, map or
/// text layout once, then draw it without keeping its source data alive.
/// This value owns storage. Do not modify its cells or deinit a copy.
pub const Layer = struct {
    allocator: std.mem.Allocator,
    w: usize,
    h: usize,
    cells: []const Cell,

    pub const Options = struct {
        source_x: usize = 0,
        source_y: usize = 0,
        /// Leave the destination under a plain U+0020 unchanged, even
        /// when styled. Preserve spaces with attached combining marks.
        skip_spaces: bool = false,
    };

    /// Copy cells only. A pending high-resolution placement belongs to its
    /// frame and cannot be copied. Empty views produce an empty layer.
    pub fn capture(allocator: std.mem.Allocator, source: Canvas) !Layer {
        const cells = try allocator.alloc(Cell, source.w * source.h);
        errdefer allocator.free(cells);
        for (0..source.h) |y| {
            const start = (source.oy + y) * source.grid.w + source.ox;
            const row = source.grid.cells[start..][0..source.w];
            for (row) |cell| if (cell.style.attrs._pad != 0) return error.PendingImage;
            @memcpy(cells[y * source.w ..][0..source.w], row);
        }
        return .{ .allocator = allocator, .w = source.w, .h = source.h, .cells = cells };
    }

    pub fn deinit(self: *Layer) void {
        self.allocator.free(self.cells);
        self.* = undefined;
    }

    fn blank(cell: Cell) bool {
        return cell.cp == ' ' and @as(u64, @bitCast(cell.tail)) == 0;
    }

    fn copyRun(c: Canvas, y: usize, x: usize, cells: []const Cell) void {
        const grid = c.grid;
        const row = grid.cells[y * grid.w ..][0..grid.w];
        const dirty = &grid.dirty[y];
        const end = x + cells.len;
        grid.coverEditor(x, end, y, y + 1);
        // Most apps clear before a draw. Skip the comparison for a span
        // the renderer already needs to inspect.
        if (x < dirty.lo or end > dirty.hi) {
            for (row[x..end], cells) |old, new| {
                if (!old.eql(new)) break;
            } else return;
        }
        Canvas.replace(row, dirty, x, end);
        @memcpy(row[x..end], cells);
        grid.rows.include(y, y + 1);
    }

    /// Paint a crop into the view without scaling. A glyph clipped by
    /// capture, source offset or destination bounds is skipped as a unit.
    /// Keep explicit input cursors. Covering an editor caret releases it.
    pub fn draw(self: Layer, c: Canvas, options: Options) void {
        const w = @min(c.w, self.w -| options.source_x);
        const h = @min(c.h, self.h -| options.source_y);
        if (w == 0 or h == 0) return;
        for (0..h) |y| {
            const start = (y + options.source_y) * self.w + options.source_x;
            const row = self.cells[start..][0..w];
            var x: usize = @intFromBool(row[0].cp == 0);
            const end = w - @intFromBool(row[w - 1].tail.wide);
            if (x >= end) continue;
            if (!options.skip_spaces) {
                copyRun(c, c.oy + y, c.ox + x, row[x..end]);
                continue;
            }
            while (x < end) {
                while (x < end and blank(row[x])) x += 1;
                const first = x;
                while (x < end and !blank(row[x])) x += 1;
                if (x > first) copyRun(c, c.oy + y, c.ox + first, row[first..x]);
            }
        }
    }
};

/// Non-owning view. Painting over just one half of a wide glyph also
/// clears its other half to a styled space, even across a view boundary.
pub const Canvas = struct {
    grid: *Grid,
    ox: usize = 0,
    oy: usize = 0,
    w: usize,
    h: usize,

    pub fn bounds(self: Canvas) Rect {
        return .{ .w = self.w, .h = self.h };
    }

    pub fn view(self: Canvas, rect: Rect) Canvas {
        const r = self.bounds().intersect(rect);
        return .{ .grid = self.grid, .ox = self.ox + r.x, .oy = self.oy + r.y, .w = r.w, .h = r.h };
    }

    pub fn get(self: Canvas, x: usize, y: usize) Cell {
        if (x >= self.w or y >= self.h) return .{};
        return self.grid.cells[(self.oy + y) * self.grid.w + self.ox + x];
    }

    /// Anchor input method popups to a visible insertion point. Draw the
    /// caret separately. Requests outside this view are ignored. The last
    /// request wins, and clearing the containing view releases it.
    pub fn setTextCursor(self: Canvas, x: usize, y: usize) void {
        if (x >= self.w or y >= self.h) return;
        self.grid.text_cursor = .{ .x = @intCast(self.ox + x), .y = @intCast(self.oy + y) };
        self.grid.editor_cursor_width = 0;
    }

    /// Anchor to the leading cell of a caret after painting it. A subsequent
    /// write over any part of this glyph releases the anchor. Restyling does
    /// not. Use setTextCursor for positions independent of painted content.
    pub fn setEditorCursor(self: Canvas, x: usize, y: usize) void {
        if (x >= self.w or y >= self.h) return;
        const cell = self.get(x, y);
        if (cell.cp == 0) return;
        self.setTextCursor(x, y);
        self.grid.editor_cursor_width = if (cell.tail.wide) 2 else 1;
    }

    /// Release a cursor in this view without changing any text or colors.
    pub fn clearTextCursor(self: Canvas) void {
        const pos = self.grid.text_cursor orelse return;
        if (pos.x >= self.ox and pos.x - self.ox < self.w and pos.y >= self.oy and pos.y - self.oy < self.h)
            self.grid.releaseCursor();
    }

    /// Mark a replacement span and repair any old wide glyph crossing an edge.
    inline fn replace(row: []Cell, dirty: *Dirty, start: usize, end: usize) void {
        var lo = start;
        var hi = end;
        if (start > 0 and row[start].cp == 0) {
            lo -= 1;
            row[lo] = .{ .style = row[lo].style };
        }
        if (end < row.len and row[end].cp == 0) {
            row[end] = .{ .style = row[end].style };
            hi += 1;
        }
        dirty.include(lo, hi);
    }

    inline fn draw(row: []Cell, dirty: *Dirty, x: usize, cell: Cell) void {
        if (cell.eql(row[x])) return;
        const end = x + 1 + @as(usize, @intFromBool(cell.tail.wide));
        replace(row, dirty, x, end);
        row[x] = cell;
        if (cell.tail.wide) row[x + 1] = .{ .cp = 0, .style = cell.style };
    }

    /// Draw a single scalar. A wide glyph that cannot fit is skipped.
    pub fn put(self: Canvas, x: usize, y: usize, cp: u21, style: Style) void {
        if (x >= self.w or y >= self.h) return;
        const safe = @call(.always_inline, unicode.scalar, .{cp});
        const wide = @call(.always_inline, unicode.cellWidth, .{safe}) == 2;
        if (wide and x + 1 >= self.w) return;
        const gy = self.oy + y;
        const start = gy * self.grid.w;
        const row = self.grid.cells[start..][0..self.grid.w];
        if (self.grid.dirty[gy].hi == 0) self.grid.rows.include(gy, gy + 1);
        self.grid.coverEditor(self.ox + x, self.ox + x + 1 + @as(usize, @intFromBool(wide)), gy, gy + 1);
        draw(row, &self.grid.dirty[gy], self.ox + x, .{ .cp = safe, .style = style, .tail = .{ .wide = wide } });
    }

    /// Fill a clipped rectangle. Wide glyphs tile from the left edge;
    /// a lone final column receives a styled space. Marks whole spans dirty.
    pub fn fill(self: Canvas, rect: Rect, cp: u21, style: Style) void {
        const r = self.bounds().intersect(rect);
        if (r.w == 0 or r.h == 0) return;
        const safe = @call(.always_inline, unicode.scalar, .{cp});
        const wide = unicode.cellWidth(safe) == 2;
        const cell: Cell = .{ .cp = safe, .style = style, .tail = .{ .wide = wide } };
        const left = self.ox + r.x;
        const right = left + r.w;
        const top = self.oy + r.y;
        self.grid.coverEditor(left, right, top, top + r.h);
        self.grid.rows.include(top, top + r.h);
        if (!wide and r.w == self.grid.w) {
            @memset(self.grid.cells[top * r.w .. (top + r.h) * r.w], cell);
            @memset(self.grid.dirty[top..][0..r.h], Dirty{ .lo = 0, .hi = r.w });
            return;
        }
        for (top..top + r.h) |gy| {
            const row = self.grid.cells[gy * self.grid.w ..][0..self.grid.w];
            replace(row, &self.grid.dirty[gy], left, right);
            if (wide) {
                var x = left;
                while (x + 1 < right) : (x += 2) {
                    row[x] = cell;
                    row[x + 1] = .{ .cp = 0, .style = style };
                }
                if (x < right) row[x] = .{ .style = style };
            } else @memset(row[left..right], cell);
        }
    }

    pub fn clear(self: Canvas, style: Style) void {
        self.clearTextCursor();
        self.fill(self.bounds(), ' ', style);
    }

    /// Restyle the complete glyphs in this view. Use a subview for a
    /// selection or hover range. A clipped half of a wide character,
    /// reserved image cells and the IME anchor are left alone. Repaint
    /// the base layer before reapplying a translucent patch.
    pub fn restyle(self: Canvas, patch: StylePatch) void {
        if (self.w == 0 or self.h == 0) return;
        const add = @as(u8, @bitCast(patch.add)) & 63;
        const remove = @as(u8, @bitCast(patch.remove)) & 63;
        if ((add | remove) == 0 and (!(patch.opacity > 0) or (patch.fg == null and patch.bg == null))) return;
        for (self.oy..self.oy + self.h) |y| {
            const row = self.grid.cells[y * self.grid.w + self.ox ..][0..self.w];
            const first: usize = @intFromBool(row[0].cp == 0);
            const end = self.w - @intFromBool(row[self.w - 1].tail.wide);
            if (end <= first) continue;
            var lo = end;
            var hi: usize = 0;
            for (row[first..end], first..) |*cell, x| {
                const current = cell.style;
                if (current.attrs._pad != 0) continue;
                var next = current;
                if (patch.fg) |fg| next.fg = mix(current.fg, fg, patch.opacity);
                if (patch.bg) |bg| next.bg = mix(current.bg, bg, patch.opacity);
                next.attrs = @bitCast((@as(u8, @bitCast(current.attrs)) & ~remove) | add);
                if (current.eql(next)) continue;
                cell.style = next;
                lo = @min(lo, x);
                hi = x + 1;
            }
            if (lo < hi) {
                self.grid.dirty[y].include(self.ox + lo, self.ox + hi);
                self.grid.rows.include(y, y + 1);
            }
        }
    }

    /// Draw a single sanitized line and return columns written (not bytes).
    pub fn text(self: Canvas, x: usize, y: usize, str: []const u8, style: Style) usize {
        if (x >= self.w or y >= self.h) return 0;
        const gy = self.oy + y;
        const row = self.grid.cells[gy * self.grid.w ..][0..self.grid.w];
        const start = self.ox + x;
        const end = self.ox + self.w;
        var pos = start;
        var bytes = str;
        if (self.grid.dirty[gy].hi == 0) self.grid.rows.include(gy, gy + 1);
        while (pos < end and bytes.len != 0) {
            // Look ahead one byte to keep keycaps and combining marks attached.
            if (bytes[0] >= 32 and bytes[0] < 127 and (bytes.len == 1 or bytes[1] < 128)) {
                draw(row, &self.grid.dirty[gy], pos, .{ .cp = bytes[0], .style = style });
                pos += 1;
                bytes = bytes[1..];
                continue;
            }
            const g = unicode.next(bytes) orelse break;
            if (pos + g.width > end) break;
            draw(row, &self.grid.dirty[gy], pos, .{
                .cp = g.cp,
                .style = style,
                .tail = .{ .a = g.extra[0], .b = g.extra[1], .c = g.extra[2], .wide = g.width == 2 },
            });
            bytes = bytes[g.len..];
            pos += g.width;
        }
        self.grid.coverEditor(start, pos, gy, gy + 1);
        return pos - start;
    }

    /// Format into a bounded streaming buffer. Clipping ends formatting early;
    /// a glyph can span multiple format arguments or buffer flushes.
    pub fn print(self: Canvas, x: usize, y: usize, comptime fmt: []const u8, args: anytype, style: Style) usize {
        if (x >= self.w or y >= self.h) return 0;
        var ctx: Format = .{ .canvas = self, .x = x, .y = y, .style = style };
        const writer: std.io.Writer(*Format, error{Clipped}, Format.write) = .{ .context = &ctx };
        std.fmt.format(writer, fmt, args) catch return ctx.x - x;
        return ctx.x - x + self.text(ctx.x, y, ctx.buf[0..ctx.len], style);
    }

    const Format = struct {
        canvas: Canvas,
        x: usize,
        y: usize,
        style: Style,
        buf: [256]u8 = undefined,
        len: usize = 0,

        fn write(self: *Format, bytes: []const u8) error{Clipped}!usize {
            if (self.len == self.buf.len) {
                // Leave enough lookahead for an entire glyph, even when
                // the formatter split an emoji chain between arguments.
                var drop: usize = 0;
                var cols: usize = 0;
                while (self.len - drop >= unicode.max_glyph_bytes) {
                    const g = unicode.next(self.buf[drop..self.len]).?;
                    drop += g.len;
                    cols += g.width;
                }
                const drawn = self.canvas.text(self.x, self.y, self.buf[0..drop], self.style);
                self.x += drawn;
                if (drawn < cols or self.x == self.canvas.w) return error.Clipped;
                self.len -= drop;
                std.mem.copyForwards(u8, self.buf[0..self.len], self.buf[drop..][0..self.len]);
            }
            const n = @min(bytes.len, self.buf.len - self.len);
            @memcpy(self.buf[self.len..][0..n], bytes[0..n]);
            self.len += n;
            return n;
        }
    };
};

test {
    _ = @import("layer_test.zig");
}

test "editor cursor follows only completed glyph writes and explicit anchors survive repaint" {
    const t = std.testing;
    var grid = try Grid.init(t.allocator, 9, 4);
    defer grid.deinit();
    const c = grid.canvas();
    const v = c.view(.{ .x = 3, .y = 1, .w = 3, .h = 2 });
    v.setEditorCursor(2, 1);
    v.put(2, 1, '海', .{}); // Clipped before writing.
    try t.expectEqual(2, v.text(0, 1, "ab海", .{}));
    v.fill(.{ .w = 3, .h = 1 }, ' ', .{});
    v.restyle(.{ .add = .{ .bold = true } });
    try t.expectEqual(Grid.TextCursor{ .x = 5, .y = 2 }, grid.text_cursor.?);
    _ = c.text(4, 2, "海", .{});
    try t.expect(grid.text_cursor == null);
    v.setEditorCursor(1, 1);
    v.setEditorCursor(2, 1); // A continuation cannot take ownership.
    v.put(0, 1, 'x', .{});
    try t.expectEqual(4, grid.text_cursor.?.x);
    try t.expectEqual(0, v.text(2, 1, "海", .{}));
    try t.expect(grid.text_cursor != null);
    v.view(.{ .x = 2, .y = 1, .w = 1, .h = 1 }).fill(.{ .w = 1, .h = 1 }, 'x', .{});
    try t.expect(grid.text_cursor == null and v.get(1, 1).cp == ' ');
    v.setEditorCursor(0, 0);
    c.fill(.{ .y = 1, .w = c.w, .h = 2 }, ' ', .{});
    try t.expect(grid.text_cursor == null);
    v.setEditorCursor(0, 0);
    v.setTextCursor(0, 0);
    c.fill(c.bounds(), '_', .{});
    v.put(0, 0, '海', .{});
    _ = v.text(0, 0, "123", .{});
    try t.expectEqual(Grid.TextCursor{ .x = 3, .y = 1 }, grid.text_cursor.?);
    v.clear(.{});
    try t.expect(grid.text_cursor == null);
}

test "invalid dimensions and partial allocation cleanup" {
    const t = std.testing;
    try t.expectError(error.InvalidSize, Grid.init(t.allocator, 0, 5));
    try t.expectError(error.InvalidSize, Grid.init(t.allocator, 52, 0));
    try t.expectError(error.InvalidSize, Grid.init(t.allocator, std.math.maxInt(usize), 1));
    try t.expectError(error.InvalidSize, Grid.init(t.allocator, Grid.max_axis, Grid.max_axis));
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 1 });
    try t.expectError(error.OutOfMemory, Grid.init(failing.allocator(), 48, 12));
}

test "saturating clips and nested views are local" {
    const t = std.testing;
    const max = std.math.maxInt(usize);
    var g = try Grid.init(t.allocator, 8, 3);
    defer g.deinit();
    const c = g.canvas();
    const v = c.view(.{ .x = 3, .y = 1, .w = max, .h = max });
    try t.expect(v.w == 5 and v.h == 2);
    const sub = v.view(.{ .x = 1, .w = 2, .h = 1 });
    sub.fill(.{ .w = max, .h = max }, 'A', .{});
    sub.put(max, max, 'B', .{});
    v.view(.{ .x = max, .y = max, .w = max, .h = max }).clear(.{ .bg = 0xff00ff });
    try t.expect(c.get(3, 1).cp == ' ' and c.get(6, 1).cp == ' ');
    try t.expect(c.get(4, 1).cp == 'A' and c.get(5, 1).cp == 'A');
    try t.expect(c.get(max, max).eql(.{}));
    try t.expect(c.bounds().inset(max, max).w == 0);
    try t.expect(c.text(max, 0, "Hello", .{}) == 0);
    try t.expect(c.print(0, max, "Hello", .{}, .{}) == 0);
}

test "single-cell changes mark only their row and retain style" {
    var g = try Grid.init(std.testing.allocator, 7, 2);
    defer g.deinit();
    const c = g.canvas();
    const st: Style = .{ .fg = 9, .bg = 1, .attrs = .{ .italic = true, .dim = true } };
    g.markClean();
    c.put(3, 1, 'x', st);
    try std.testing.expect(g.dirty[1].lo == 3 and g.dirty[1].hi == 4 and g.dirty[0].hi == 0);
    g.markClean();
    _ = c.text(3, 1, "x", st);
    try std.testing.expect(g.dirty[1].hi == 0);
    try std.testing.expect(c.get(3, 1).style.eql(st));
    c.put(3, 1, 'x', .{});
    try std.testing.expect(g.dirty[1].hi == 4);
    g.markAll();
    try std.testing.expect(g.dirty[0].lo == 0 and g.dirty[0].hi == g.w);
}

test "wide glyphs repair both edges and clip atomically" {
    const t = std.testing;
    var g = try Grid.init(t.allocator, 6, 1);
    defer g.deinit();
    const c = g.canvas();
    try t.expect(c.text(0, 0, "a星海b", .{ .bg = 0xff }) == 6);
    try t.expect(c.get(1, 0).tail.wide and c.get(2, 0).cp == 0);
    g.markClean();
    const inner = c.view(.{ .x = 2, .w = 2, .h = 1 });
    inner.put(0, 0, '山', .{});
    try t.expect(c.get(1, 0).cp == ' ' and c.get(4, 0).cp == ' ');
    try t.expect(c.get(1, 0).style.bg == 0xff and c.get(4, 0).style.bg == 0xff);
    try t.expect(g.dirty[0].lo == 1 and g.dirty[0].hi == 5);
    try t.expect(inner.text(1, 0, "星", .{}) == 0);
    inner.put(1, 0, '日', .{});
    try t.expect(inner.get(0, 0).cp == '山' and inner.get(1, 0).cp == 0);
    c.fill(.{ .x = 1, .w = 5, .h = 1 }, '海', .{});
    try t.expect(c.get(5, 0).cp == ' ');
    inner.clear(.{});
    for (1..6) |x| try t.expect(c.get(x, 0).cp == ' ');
}

test "formatting preserves glyphs spanning arguments and chunks" {
    var g = try Grid.init(std.testing.allocator, 600, 1);
    defer g.deinit();
    const c = g.canvas();
    const n = c.print(0, 0, "{s}{s}{s}{s}{d}", .{ "a" ** 254, "👩🏽", "‍💻", "b" ** 300, 42 }, .{});
    try std.testing.expect(n == 558);
    const emoji = c.get(254, 0);
    try std.testing.expect(emoji.cp == '👩' and emoji.tail.c == '💻' and emoji.tail.wide);
    try std.testing.expect(c.get(556, 0).cp == '4' and c.get(557, 0).cp == '2');
    try std.testing.expect(c.print(590, 0, "{s}", .{"a" ** 800}, .{}) == 10);
    try std.testing.expect(c.print(599, 0, "{s}", .{"海" ** 200}, .{}) == 0);
    try std.testing.expect(c.text(1, 0, "e\u{301}\x1b\u{202e}", .{}) == 3);
    try std.testing.expect(c.get(1, 0).tail.a == 0x301 and c.get(2, 0).cp == 0xfffd and c.get(3, 0).cp == 0xfffd);
}

test "color blend clamps inputs and isolates color channels" {
    try std.testing.expectEqual(@as(Color, 0x808080), mix(0xff00ff, 0x00ff00, 0.5));
    try std.testing.expectEqual(@as(Color, 0xffffff), mix(0xffffff, 0xffffff, 0.999));
    try std.testing.expectEqual(@as(Color, 0x000000), mix(0, 1, std.math.nan(f32)));
    try std.testing.expectEqual(@as(Color, 0x112233), mix(0, 0x112233, std.math.inf(f32)));
}

test "restyle clips whole glyphs, skips picture markers and preserves the IME anchor" {
    const t = std.testing;
    var grid = try Grid.init(t.allocator, 12, 3);
    defer grid.deinit();
    const c = grid.canvas();
    const initial = Style{ .fg = 0x112233, .bg = 0x002040, .attrs = .{ .bold = true, .dim = true } };
    _ = c.text(0, 1, "海e\u{301}👩‍💻ab波", initial);
    c.setTextCursor(2, 1);
    grid.cells[grid.w + 5].style.attrs._pad = 1;
    const before = grid.cells[grid.w..][0..12].*;
    grid.markClean();
    const body = c.view(.{ .x = 1, .y = 1, .w = 7, .h = 1 });
    body.restyle(.{ .bg = 0x204060, .opacity = 0.5, .remove = .{ .dim = true, .bold = true }, .add = .{ .underline = true, .bold = true } });
    for (before, 0..) |cell, x| {
        var want = cell;
        if (x == 2 or x == 3 or x == 4 or x == 6) {
            want.style.bg = 0x103050;
            want.style.attrs = .{ .bold = true, .underline = true };
        }
        try t.expect(c.get(x, 1).eql(want));
    }
    try t.expectEqualDeep(Dirty{ .lo = 2, .hi = 7 }, grid.dirty[1]);
    try t.expectEqualDeep(Dirty{ .lo = 1, .hi = 2 }, grid.rows);
    try t.expectEqualDeep(Grid.TextCursor{ .x = 2, .y = 1 }, grid.text_cursor.?);
    grid.markClean();
    body.restyle(.{ .bg = 0x103050, .add = .{ .bold = true } });
    c.restyle(.{ .fg = 0, .opacity = std.math.nan(f32) });
    c.view(.{ .x = 1, .y = 1, .w = 1, .h = 1 }).restyle(.{ .bg = 0 });
    c.view(.{ .x = 0, .y = 1, .w = 1, .h = 1 }).restyle(.{ .bg = 0 });
    try t.expectEqualDeep(Dirty{}, grid.rows);
}

test "every style rectangle leaves wide glyph pairs intact" {
    const t = std.testing;
    var grid = try Grid.init(t.allocator, 17, 2);
    defer grid.deinit();
    const c = grid.canvas();
    _ = c.text(0, 1, "👩‍💻a海b🇯🇵c東京e\u{301}ｶﾞ", .{});
    for (0..20) |left| for (0..20) |w| {
        const row = grid.cells[grid.w..][0..17].*;
        const region = c.view(.{ .x = left, .y = 1, .w = w, .h = 1 });
        const fg: Color = @intCast(1 + left * 20 + w);
        region.restyle(.{ .fg = fg });
        for (row, 0..) |cell, x| {
            const first = if (cell.cp != 0) x else x - 1;
            const end = x + 1 + @as(usize, @intFromBool(cell.tail.wide));
            var want = cell;
            if (first >= left and end <= left + w) want.style.fg = fg;
            try t.expect(c.get(x, 1).eql(want));
        }
    };
}

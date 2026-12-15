//! Virtual two-dimensional selection and input for host-owned records.
//! Store one controller per grid. Labels and sort order stay in the host.
//! Keyboard actions operate on the live cursor. Pointer hits use the last
//! successfully painted frame, even if input arrives in a burst.
const std = @import("std");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const input = @import("input.zig");
const layout = @import("grid_layout.zig");
const paint = @import("grid_paint.zig");
const Grid = @This();
const Rect = core.Rect;
pub const max_columns = layout.max_columns;
pub const max_rows = std.math.maxInt(u32);
pub const max_width = core.Grid.max_axis;
pub const Frame = layout.Frame;
pub const Span = layout.Span;
pub const Options = paint.Options;

pub const Cell = struct { row: usize = 0, column: usize = 0 };
pub const Sort = struct { column: usize, descending: bool = false };
pub const Selection = struct {
    row_start: usize = 0,
    row_end: usize = 0,
    column_start: usize = 0,
    column_end: usize = 0,

    pub fn contains(self: Selection, row: usize, column: usize) bool {
        return row >= self.row_start and row < self.row_end and
            column >= self.column_start and column < self.column_end;
    }
};

pub const Result = union(enum) {
    ignored,
    handled,
    changed,
    activate: Cell,
    sort: Sort,
    resized: struct { column: usize, width: usize },
};

const Drag = struct {
    x: usize,
    y: usize,
    kind: union(enum) {
        cells,
        thumb: usize,
        resize: struct { x: usize, column: usize, original: u16 },
    },
    cursor: Cell,
    anchor: Cell,
    scroll: layout.Scroll,

    pub fn selection(self: Drag, rows: usize) Selection {
        return selectionBetween(rows, self.anchor, self.cursor);
    }
};

rows: usize,
columns: usize,
frozen: usize,
widths: [max_columns]u16 = undefined,
cursor: Cell = .{},
anchor: Cell = .{},
sort: ?Sort = null,
scroll: layout.Scroll = .{},
window: layout.Layout = .{},
published: Rect = .{},
published_rows: usize = 0,
serial: u32 = 0,
pending: bool = false,
painted: bool = false,
// Navigation stays live between paints. A replaced data set needs a
// new keyboard choice or a repaint. A failed paint always needs a repaint.
enter: enum { live, replaced, wait_for_paint } = .live,
drag: ?Drag = null,

/// Copy widths in display cells, excluding the separator. The frozen
/// prefix is a preference. A narrow frame prioritizes the active column.
pub fn init(rows: usize, widths: []const u32, frozen: usize) error{InvalidDimensions}!Grid {
    if (rows > max_rows or widths.len == 0 or widths.len > max_columns or frozen > widths.len)
        return error.InvalidDimensions;
    var g = Grid{ .rows = rows, .columns = widths.len, .frozen = frozen };
    for (widths, 0..) |w, i| {
        if (w == 0 or w > max_width) return error.InvalidDimensions;
        g.widths[i] = @intCast(w);
    }
    return g;
}

pub fn selected(self: *const Grid) ?Cell {
    return if (self.rows == 0) null else self.cursor;
}

/// Absolute cells occupied by the live cursor in the last committed frame.
/// Use this before anchoring a popup or acting on a record that must be
/// visible. A changed data set, an unfinished frame or an off-screen
/// cursor returns null. No state changes and no layout is recomputed.
pub fn cursorBounds(self: *const Grid) ?Rect {
    if (!self.painted or self.enter != .live or self.rows == 0) return null;
    return self.window.frame(self.serial).cell(self.cursor.row, self.cursor.column);
}

pub fn selection(self: *const Grid) Selection {
    return selectionBetween(self.rows, self.anchor, self.cursor);
}

fn selectionBetween(rows: usize, a: Cell, b: Cell) Selection {
    if (rows == 0) return .{};
    return .{
        .row_start = @min(a.row, b.row),
        .row_end = @max(a.row, b.row) + 1,
        .column_start = @min(a.column, b.column),
        .column_end = @max(a.column, b.column) + 1,
    };
}

pub fn dragging(self: *const Grid) bool {
    return self.drag != null;
}

/// Call after replacing or reordering records, even if the count is the
/// same. To follow a stable ID, select its new position after this call.
pub fn setRows(self: *Grid, rows: usize) bool {
    if (rows > max_rows) return false;
    self.invalidate();
    if (self.serial != 0 and self.enter == .live) self.enter = .replaced;
    self.rows = rows;
    self.cursor.row = @min(self.cursor.row, rows -| 1);
    self.anchor = self.cursor;
    return true;
}

/// Grow an unchanged prefix of records by additional rows. Preserve the
/// cursor, anchor, sort indicator and drag. Redraw to expose new rows.
/// Existing cells and the scrollbar keep their last painted hit geometry.
/// Use setRows instead if any record changed position.
pub fn appendRows(self: *Grid, additional: usize) bool {
    if (additional > max_rows - self.rows) return false;
    if (additional != 0) {
        self.rows += additional;
        self.pending = false;
    }
    return true;
}

pub fn freeze(self: *Grid, count: usize) bool {
    if (count > self.columns) return false;
    self.invalidate();
    self.frozen = count;
    return true;
}

/// Move the active cell. A false return leaves the current range intact.
pub fn select(self: *Grid, cell: Cell, extend: bool) bool {
    if (cell.row >= self.rows or cell.column >= self.columns) return false;
    _ = self.cancelDrag();
    _ = self.move(cell, extend);
    self.pending = false;
    return true;
}

/// A sort request never reorders records. Publish the indicator after
/// sorting in the host. Old pointer targets remain disabled until commit.
pub fn setSort(self: *Grid, value: ?Sort) bool {
    if (value) |s| if (s.column >= self.columns) return false;
    self.invalidate();
    self.sort = value;
    self.anchor = self.cursor;
    return true;
}

pub fn setWidth(self: *Grid, column: usize, w: usize) bool {
    if (column >= self.columns or w == 0 or w > max_width) return false;
    self.invalidate();
    self.widths[column] = @intCast(w);
    return true;
}

pub fn width(self: *const Grid, column: usize) ?usize {
    return if (column < self.columns) self.widths[column] else null;
}

/// Discard an outstanding paint ticket and all targets after the hosting
/// viewport is resized or removed. Selection and scroll offset survive.
pub fn invalidateView(self: *Grid) void {
    self.invalidate();
    self.enter = .wait_for_paint;
}

fn invalidate(self: *Grid) void {
    _ = self.cancelDrag();
    self.pending = false;
    self.painted = false;
}

/// Begin a custom frame. Geometry is absolute, as in ui.data.area(canvas).
/// After painting all cells call commit(frame.ticket). If a callback fails,
/// abandon the frame. It never becomes a pointer target.
pub fn begin(self: *Grid, area: Rect) Frame {
    const limit = core.Grid.max_axis;
    const bounds = (Rect{ .w = limit, .h = limit }).intersect(area);
    if (!std.meta.eql(bounds, self.window.bounds)) _ = self.cancelDrag();
    self.serial +%= 1;
    if (self.serial == 0) self.serial = 1;
    self.pending = true;
    self.painted = false;
    self.enter = .wait_for_paint;
    self.window.compute(bounds, self.rows, self.widths[0..self.columns], self.frozen, self.cursor.row, self.cursor.column, &self.scroll);
    return self.window.frame(self.serial);
}

pub fn pendingFrame(self: *const Grid, ticket: u32) ?Frame {
    if (self.pending and ticket == self.serial) return self.window.frame(ticket);
    return null;
}

pub fn commit(self: *Grid, ticket: u32) bool {
    const frame = self.pendingFrame(ticket) orelse return false;
    self.published = self.window.bounds;
    self.published_rows = self.rows;
    self.pending = false;
    self.painted = true;
    self.enter = if (frame.cell(self.cursor.row, self.cursor.column) != null) .live else .wait_for_paint;
    return true;
}

/// Fetch only visible labels. A null row requests a column heading.
/// Borrowed text need only survive the current callback result. The same
/// buffer can be reused for the next cell. Do not mutate the grid in label.
pub fn draw(self: *Grid, c: core.Canvas, options: Options, context: anytype, comptime label: fn (@TypeOf(context), ?usize, usize) []const u8) Frame {
    const frame = self.begin(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h });
    paint.draw(self, frame, c, options, context, label);
    if (!self.commit(frame.ticket)) unreachable;
    return frame;
}

fn move(self: *Grid, target: Cell, extend: bool) Result {
    const anchor = if (extend) self.anchor else target;
    if (std.meta.eql(self.cursor, target) and std.meta.eql(self.anchor, anchor)) return .handled;
    self.cursor = target;
    self.anchor = anchor;
    self.pending = false;
    return .changed;
}

fn requestSort(self: *Grid, column: usize) Result {
    self.pending = false;
    _ = self.move(.{ .row = self.cursor.row, .column = column }, false);
    const descending = if (self.sort) |s| s.column == column and !s.descending else false;
    return .{ .sort = .{ .column = column, .descending = descending } };
}

fn key(self: *Grid, k: input.Key) Result {
    if (k.mods.alt) {
        if (k.mods.ctrl or k.mods.shift or (k.code != .left and k.code != .right)) return .ignored;
        const i = self.cursor.column;
        const old = self.widths[i];
        const w = if (k.code == .left) @max(1, old - 1) else @min(max_width, old + 1);
        if (w == old) return .handled;
        _ = self.setWidth(i, w);
        return .{ .resized = .{ .column = i, .width = w } };
    }
    const last = self.rows -| 1;
    const page = @max(1, self.window.body.h);
    var next = self.cursor;
    switch (k.code) {
        .left => next.column = if (k.mods.ctrl) 0 else next.column -| 1,
        .right => next.column = if (k.mods.ctrl) self.columns - 1 else @min(self.columns - 1, next.column + 1),
        .home => {
            next.row = 0;
            if (k.mods.ctrl) next.column = 0;
        },
        .end => {
            next.row = last;
            if (k.mods.ctrl) next.column = self.columns - 1;
        },
        else => {
            if (k.mods.ctrl) return .ignored;
            switch (k.code) {
                .up => next.row -|= 1,
                .down => next.row = @min(last, next.row +| 1),
                .page_up => next.row -|= page,
                .page_down => next.row = @min(last, next.row +| page),
                .char => {
                    if (k.cp == 's' and !k.mods.shift) return self.requestSort(next.column);
                    return .ignored;
                },
                .escape => {
                    if (std.meta.eql(self.cursor, self.anchor)) return .ignored;
                    return self.move(next, false);
                },
                .enter => {
                    if (k.mods.shift or self.rows == 0 or self.enter != .live) return .ignored;
                    return .{ .activate = next };
                },
                else => return .ignored,
            }
        },
    }
    if (self.enter == .replaced and !std.meta.eql(next, self.cursor)) self.enter = .live;
    return self.move(next, k.mods.shift and self.rows != 0);
}

fn capture(self: *Grid, m: input.Mouse, kind: @FieldType(Drag, "kind")) void {
    self.drag = .{ .x = m.x, .y = m.y, .kind = kind, .cursor = self.cursor, .anchor = self.anchor, .scroll = self.scroll };
    self.pending = false;
}

/// Restore the selection, scroll and width from before a drag. Call when
/// routing loses capture without delivering the final event to this grid.
/// True requests a repaint. With no drag, leave even pending paint intact.
pub fn cancelDrag(self: *Grid) bool {
    const drag = self.drag orelse return false;
    self.cursor = drag.cursor;
    self.anchor = drag.anchor;
    self.scroll = drag.scroll;
    if (drag.kind == .resize) {
        const s = drag.kind.resize;
        self.widths[s.column] = s.original;
    }
    self.drag = null;
    self.pending = false;
    return true;
}

fn inside(r: Rect, x: usize, y: usize) bool {
    return x >= r.x and y >= r.y and x - r.x < r.w and y - r.y < r.h;
}

fn continueDrag(self: *Grid, frame: Frame, m: input.Mouse) Result {
    if (m.button != .left and !(m.kind == .release and m.button == .none)) return .ignored;
    const d = self.drag.?;
    const release = m.kind == .release;
    if (release) {
        self.drag = null;
    } else {
        self.drag.?.x = m.x;
        self.drag.?.y = m.y;
    }
    self.pending = false;
    switch (d.kind) {
        .cells => {
            if (frame.first == frame.end or frame.spans.len == 0) return .handled;
            var target = self.cursor;
            if (m.x < frame.body.x) {
                target.column = self.cursor.column -| 1;
            } else if (m.x - frame.body.x >= frame.body.w) {
                target.column = @min(self.cursor.column + 1, self.columns - 1);
            } else if (frame.at(m.x)) |i| target.column = i;
            if (m.y < frame.body.y) {
                target.row = self.cursor.row -| 1;
            } else if (m.y - frame.body.y >= frame.body.h) {
                target.row = @min(self.cursor.row +| 1, self.published_rows - 1);
            } else target.row = @min(frame.end - 1, frame.first +| (m.y - frame.body.y));
            // Revealing a partially visible cell can change what lies
            // under a stationary pointer between press and release.
            if (d.x == m.x) target.column = self.cursor.column;
            if (d.y == m.y) target.row = self.cursor.row;
            const result = self.move(target, true);
            return if (release) .changed else result;
        },
        .thumb => |offset| {
            const bar = widgets.Scrollbar.init(self.published_rows, frame.body.h, frame.first) orelse return .handled;
            if (m.y == d.y or bar.travel == 0) return if (release) .changed else .handled;
            // Appending records can shrink the thumb under the pointer.
            const first = bar.firstAt(m.y -| frame.track.y -| @min(offset, bar.thumb - 1));
            const delta = @min(d.cursor.row -| d.scroll.first, frame.body.h - 1);
            self.scroll.first = first;
            _ = self.move(.{ .row = @min(self.rows - 1, first +| delta), .column = d.cursor.column }, false);
            return .changed;
        },
        .resize => |s| {
            const size = if (m.x < s.x) @max(1, s.original -| (s.x - m.x)) else @min(max_width, @as(usize, s.original) +| (m.x - s.x));
            self.widths[s.column] = @intCast(size);
            if (release and size != s.original) return .{ .resized = .{ .column = s.column, .width = size } };
            return .changed;
        },
    }
}

fn pointer(self: *Grid, m: input.Mouse) Result {
    // A buttonless move means the release was lost. Roll back even when
    // there is no published frame to hit-test, and retire its paint ticket.
    const lost_release = m.kind == .move and m.button == .none;
    const stale_end = !self.painted and (m.kind == .release or (m.kind == .press and m.button == .left));
    if (self.drag != null and (lost_release or stale_end)) {
        _ = self.cancelDrag();
        if (!self.painted) self.enter = .wait_for_paint;
        return .changed;
    }
    if (!self.painted) {
        if (m.kind == .press and m.button == .left and
            (inside(self.published, m.x, m.y) or inside(self.window.bounds, m.x, m.y)))
            self.enter = .wait_for_paint;
        return .ignored;
    }
    const frame = self.window.frame(self.serial);
    if (m.kind != .press) {
        if (self.drag != null) return self.continueDrag(frame, m);
        return .ignored;
    }
    // Some terminals drop the release when the pointer leaves the
    // window. Never silently publish a resize preview on the next press.
    if (m.button == .left and self.drag != null and self.drag.?.kind == .resize) {
        _ = self.cancelDrag();
        self.enter = .wait_for_paint;
        return .changed;
    }
    if (m.mods.alt or m.mods.ctrl or !inside(frame.bounds, m.x, m.y)) return .ignored;
    switch (m.button) {
        .wheel_up, .wheel_down, .wheel_left, .wheel_right => {
            var cell = self.cursor;
            switch (m.button) {
                .wheel_up => cell.row -|= 3,
                .wheel_down => cell.row = @min(self.rows -| 1, cell.row +| 3),
                .wheel_left => cell.column -|= 1,
                .wheel_right => cell.column = @min(self.columns - 1, cell.column + 1),
                else => unreachable,
            }
            return self.move(cell, m.mods.shift and self.rows != 0);
        },
        .left => {},
        else => return .ignored,
    }
    self.drag = null;
    if (inside(frame.track, m.x, m.y)) {
        if (inside(frame.thumb, m.x, m.y)) {
            self.capture(m, .{ .thumb = m.y - frame.thumb.y });
            return .changed;
        }
        return self.key(.{ .code = if (m.y < frame.thumb.y) .page_up else .page_down });
    }
    if (inside(frame.header, m.x, m.y)) {
        for (frame.spans) |span| {
            if (span.separator == m.x) {
                self.capture(m, .{ .resize = .{ .x = m.x, .column = span.column, .original = self.widths[span.column] } });
                return .changed;
            }
            if (span.contains(m.x)) return self.requestSort(span.column);
        }
    }
    if (!inside(frame.body, m.x, m.y)) return .ignored;
    const i = frame.first +| (m.y - frame.body.y);
    if (i >= frame.end) return .ignored;
    const j = frame.at(m.x) orelse return .ignored;
    self.capture(m, .cells);
    _ = self.move(.{ .row = i, .column = j }, m.mods.shift);
    return .changed;
}

/// Use only on a focused grid, or after hit-testing the pointer. Route
/// captured move/release events even if the pointer leaves its bounds.
pub fn handle(self: *Grid, ev: input.Event) Result {
    if (self.drag != null) {
        if (ev == .paste_begin or (ev == .focus and !ev.focus) or (ev == .key and ev.key.code == .escape)) {
            _ = self.cancelDrag();
            return .changed;
        }
        if (ev == .key) {
            if (self.drag.?.kind == .resize) {
                _ = self.cancelDrag();
                return switch (self.key(ev.key)) {
                    .ignored, .handled => .changed,
                    else => |result| result,
                };
            }
            self.drag = null;
            self.pending = false;
        }
    }
    return switch (ev) {
        .key => |k| self.key(k),
        .mouse => |m| self.pointer(m),
        else => .ignored,
    };
}

test {
    _ = @import("data_grid_test.zig");
}

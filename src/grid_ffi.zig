//! Batched virtual grid for C and WebAssembly. A layout ticket ties all
//! borrowed labels to the viewport calculated before the host fetched them.
const std = @import("std");
const builtin = @import("builtin");
const Grid = @import("data_grid.zig");
const draw = @import("abi_draw.zig");
const input = @import("abi_input.zig");
const Context = @import("ffi.zig").Context;
const Align = @import("widgets.zig").Align;
const Rect = draw.Rect;
const failed = std.math.maxInt(u32);
const allocator = if (builtin.target.cpu.arch.isWasm()) std.heap.wasm_allocator else if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;

const State = extern struct {
    rows: u32,
    columns: u32,
    frozen: u32,
    row: u32,
    column: u32,
    row_start: u32,
    row_end: u32,
    column_start: u32,
    column_end: u32,
    sort_column: u32,
    order: u32,
    dragging: u32,
};
const Effect = extern struct { row: u32 = 0, column: u32 = 0, value: u32 = 0 };
const Span = extern struct { column: u32, x: u32, width: u32, separator: u32 };
const Frame = extern struct {
    ticket: u32,
    first: u32,
    end: u32,
    count: u32,
    frozen: u32,
    header: Rect,
    body: Rect,
    track: Rect,
    thumb: Rect,
};

const OwnedGrid = struct {
    value: Grid,
    surface: @import("ffi.zig").SurfaceRef = .{},

    fn live(self: *OwnedGrid) *Grid {
        if (!self.surface.current()) {
            self.value.invalidateView();
            self.surface.bind(null);
        }
        return &self.value;
    }
};

export fn tidal_grid_create(rows: u32, widths: ?[*]const u32, columns: u32, frozen: u32) ?*OwnedGrid {
    if (columns == 0 or columns > Grid.max_columns) return null;
    const config = Grid.init(rows, (widths orelse return null)[0..columns], frozen) catch return null;
    const g = allocator.create(OwnedGrid) catch return null;
    g.* = .{ .value = config };
    return g;
}

export fn tidal_grid_destroy(grid: ?*OwnedGrid) void {
    const self = grid orelse return;
    self.surface.bind(null);
    allocator.destroy(self);
}

export fn tidal_grid_set_rows(grid: ?*OwnedGrid, rows: u32) u32 {
    return @intFromBool((grid orelse return 0).live().setRows(rows));
}

export fn tidal_grid_append_rows(grid: ?*OwnedGrid, additional: u32) u32 {
    return @intFromBool((grid orelse return 0).live().appendRows(additional));
}

export fn tidal_grid_cancel_drag(grid: ?*OwnedGrid) u32 {
    return @intFromBool((grid orelse return 0).value.cancelDrag());
}

export fn tidal_grid_freeze(grid: ?*OwnedGrid, frozen: u32) u32 {
    return @intFromBool((grid orelse return 0).live().freeze(frozen));
}

export fn tidal_grid_select(grid: ?*OwnedGrid, row: u32, column: u32, extend: u32) u32 {
    if (extend > 1) return 0;
    return @intFromBool((grid orelse return 0).live().select(.{ .row = row, .column = column }, extend == 1));
}

export fn tidal_grid_set_sort(grid: ?*OwnedGrid, column: u32, order: u32) u32 {
    const g = grid orelse return 0;
    const sort: ?Grid.Sort = switch (order) {
        0 => null,
        1, 2 => .{ .column = column, .descending = order == 2 },
        else => return 0,
    };
    return @intFromBool(g.live().setSort(sort));
}

export fn tidal_grid_set_width(grid: ?*OwnedGrid, column: u32, width: u32) u32 {
    return @intFromBool((grid orelse return 0).live().setWidth(column, width));
}

export fn tidal_grid_width(grid: ?*const OwnedGrid, column: u32) u32 {
    const self = grid orelse return 0;
    if (self.value.drag) |drag| {
        if (drag.kind == .resize and drag.kind.resize.column == column and !self.surface.current())
            return drag.kind.resize.original;
    }
    return @intCast(self.value.width(column) orelse 0);
}

fn orderOf(sort: Grid.Sort) u32 {
    return if (sort.descending) 2 else 1;
}

export fn tidal_grid_get_state(grid: ?*const OwnedGrid, out: ?*State) u32 {
    const self = grid orelse return 0;
    const g = &self.value;
    // Report the same rollback the next mutating call will apply, without
    // changing the controller during a read-only state query.
    const lost = if (self.surface.current()) null else g.drag;
    const cursor = if (lost) |drag| drag.cursor else g.cursor;
    const s = if (lost) |drag| drag.selection(g.rows) else g.selection();
    (out orelse return 0).* = .{
        .rows = @intCast(g.rows),
        .columns = @intCast(g.columns),
        .frozen = @intCast(g.frozen),
        .row = @intCast(cursor.row),
        .column = @intCast(cursor.column),
        .row_start = @intCast(s.row_start),
        .row_end = @intCast(s.row_end),
        .column_start = @intCast(s.column_start),
        .column_end = @intCast(s.column_end),
        .sort_column = if (g.sort) |v| @intCast(v.column) else 0,
        .order = if (g.sort) |v| orderOf(v) else 0,
        .dragging = @intFromBool(lost == null and g.dragging()),
    };
    return 1;
}

export fn tidal_grid_cursor_bounds(grid: ?*const OwnedGrid, out: ?*Rect) u32 {
    const self = grid orelse return 0;
    if (!self.surface.current()) return 0;
    const bounds = self.value.cursorBounds() orelse return 0;
    (out orelse return 0).* = Rect.fromRect(bounds);
    return 1;
}

export fn tidal_grid_event(grid: ?*OwnedGrid, words: ?*const [6]u32, out: ?*Effect) u32 {
    const g = grid orelse return failed;
    const ev = input.eventFromWords(words) orelse return failed;
    const dest = out orelse return failed;
    dest.* = .{};
    switch (g.live().handle(ev)) {
        .ignored => return 0,
        .handled => return 1,
        .changed => return 2,
        .activate => |c| {
            dest.* = .{ .row = @intCast(c.row), .column = @intCast(c.column) };
            return 3;
        },
        .sort => |s| {
            dest.* = .{ .column = @intCast(s.column), .value = orderOf(s) };
            return 4;
        },
        .resized => |v| {
            dest.* = .{ .column = @intCast(v.column), .value = @intCast(v.width) };
            return 5;
        },
    }
}

export fn tidal_grid_begin(grid: ?*OwnedGrid, ctx: ?*Context, area: ?*const Rect, out: ?*Frame, spans: ?[*]Span, capacity: u32) u32 {
    const self = grid orelse return 0;
    const g = &self.value;
    const a = area orelse return 0;
    const dest = out orelse return 0;
    const columns = spans orelse return 0;
    if (capacity < g.columns) return 0;
    if (!self.surface.matches(ctx)) g.invalidateView();
    self.surface.bind(ctx);
    const frame = g.begin(if (ctx) |context| Rect.from(draw.canvas(context, a).?).area() else a.area());
    dest.* = .{
        .ticket = frame.ticket,
        .first = @intCast(frame.first),
        .end = @intCast(frame.end),
        .count = @intCast(frame.spans.len),
        .frozen = @intCast(frame.frozen),
        .header = Rect.fromRect(frame.header),
        .body = Rect.fromRect(frame.body),
        .track = Rect.fromRect(frame.track),
        .thumb = Rect.fromRect(frame.thumb),
    };
    for (frame.spans, 0..) |s, i| columns[i] = .{
        .column = @intCast(s.column),
        .x = @intCast(s.x),
        .width = @intCast(s.width),
        .separator = if (s.separator) |x| @intCast(x) else failed,
    };
    return 1;
}

export fn tidal_grid_commit(grid: ?*OwnedGrid, ticket: u32) u32 {
    const self = grid orelse return 0;
    return @intFromBool(self.surface.current() and self.value.commit(ticket));
}

const Labels = struct {
    bytes: []const u8,
    offsets: []const u32,
    index: usize = 0,

    fn next(self: *Labels, _: ?usize, _: usize) []const u8 {
        const i = self.index;
        self.index += 1;
        return self.bytes[self.offsets[i]..self.offsets[i + 1]];
    }
};

export fn tidal_grid_paint(grid: ?*OwnedGrid, ctx: ?*Context, ticket: u32, data: ?[*]const u8, length: u32, offsets: ?[*]const u32, count: u32, alignments: ?[*]const u32, focused: u32, theme: ?*const draw.Theme) u32 {
    const self = grid orelse return 0;
    if (self.surface.life != null and !self.surface.matches(ctx)) return 0;
    const g = &self.value;
    const frame = g.pendingFrame(ticket) orelse return 0;
    const c = (ctx orelse return 0).renderer.canvas();
    if (!std.meta.eql(c.bounds().intersect(frame.bounds), frame.bounds)) return 0;
    if (length > 16 << 20 or focused > 1) return 0;
    // Subtract before adding the header so end = UINT32_MAX works in Wasm.
    if (count != (frame.header.h + (frame.end - frame.first)) * frame.spans.len) return 0;
    const bytes = if (length == 0) "" else (data orelse return 0)[0..length];
    const starts = (offsets orelse return 0)[0 .. count + 1];
    if (starts[0] != 0 or starts[count] != length) return 0;
    for (starts[1..], starts[0..count]) |b, a| if (a > b) return 0;
    var formats: [Grid.max_columns]Align = undefined;
    if (alignments) |raw| {
        for (raw[0..g.columns], 0..) |v, i| formats[i] = switch (v) {
            0 => .left,
            1 => .center,
            2 => .right,
            else => return 0,
        };
    }

    var labels = Labels{ .bytes = bytes, .offsets = starts };
    @import("grid_paint.zig").draw(g, frame, c.view(frame.bounds), .{
        .theme = draw.theme(theme),
        .alignments = if (alignments == null) &.{} else formats[0..g.columns],
        .focused = focused == 1,
    }, &labels, Labels.next);
    std.debug.assert(labels.index == count);
    if (!g.commit(ticket)) return 0;
    // A geometry-only begin may first acquire a real target at paint time.
    self.surface.bind(ctx);
    return 1;
}

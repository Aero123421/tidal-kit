//! A search is a reversible preview. Keep the original active endpoint,
//! selection direction and scroll until the user commits a match.
const ui = @import("tidal");
const Grid = ui.DataGrid;
const Find = @import("sheet_find.zig");
const Search = @This();

field: ui.Field,
feedback: enum { none, empty, missing, failed } = .none,
hits: ?Find = null,
rank: usize = 0,
shown: bool = false,
origin: ?struct {
    cursor: Grid.Cell,
    anchor: Grid.Cell,
    scroll: @FieldType(Grid, "scroll"),
} = null,

pub fn begin(self: *Search, grid: *Grid) void {
    _ = grid.cancelDrag();
    self.feedback = .none;
    if (self.origin == null) {
        self.origin = .{ .cursor = grid.cursor, .anchor = grid.anchor, .scroll = grid.scroll };
    }
    // A second search starts at the current match. Esc still goes back
    // to the range from before the first search.
    self.dropIndex();
    self.field.selectBytes(0, self.field.value().len) catch unreachable;
}

fn dropIndex(self: *Search) void {
    if (self.hits) |*hits| hits.deinit();
    self.hits = null;
    self.shown = false;
    self.rank = 0;
}

pub fn accept(self: *Search) void {
    self.dropIndex();
    self.origin = null;
    self.field.cancelPaste();
    self.field.cancelDrag();
}

pub fn restore(self: *const Search, grid: *Grid) void {
    const home = self.origin orelse return;
    _ = grid.select(home.anchor, false);
    _ = grid.select(home.cursor, true);
    grid.scroll = home.scroll;
}

pub fn show(self: *Search, grid: *Grid, hits: Find) void {
    self.hits = hits;
    self.select(grid, hits.first(grid.cursor).?);
}

fn select(self: *Search, grid: *Grid, rank: usize) void {
    self.rank = rank;
    self.shown = false;
    _ = grid.select(self.hits.?.cell(rank).?, false);
}

pub fn step(self: *Search, grid: *Grid, backward: bool) void {
    const n = self.hits.?.count;
    const next = if (backward) (self.rank + n - 1) % n else (self.rank + 1) % n;
    if (next != self.rank) self.select(grid, next);
}

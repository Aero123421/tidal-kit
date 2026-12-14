//! Paint-time pointer state shared by fields, picker queries and palettes.
//! Keep this separate from the UTF-8 editor so one model can have several views.
const std = @import("std");
const core = @import("core.zig");
const Mouse = @import("input.zig").Mouse;
const Editor = @import("widgets.zig").Editor;
const LinePointer = @This();

area: core.Rect = .{},
first: usize = 0,
drag: ?struct { x: usize, revision: usize } = null,

pub fn cancel(self: *LinePointer) void {
    self.drag = null;
}

pub fn painted(self: *LinePointer, editor: *const Editor, c: core.Canvas, focused: bool) void {
    const area = core.Rect{ .x = c.ox, .y = c.oy, .w = c.w, .h = @min(1, c.h) };
    if (!focused or !c.grid.window_focused or !std.meta.eql(self.area, area)) self.cancel();
    self.area = area;
    self.first = if (focused) editor.first else 0;
}

/// Accept a left press on the row and keep receiving movement through release.
pub fn handle(self: *LinePointer, editor: *Editor, m: Mouse) bool {
    const r = self.area;
    const inside = m.x >= r.x and m.x - r.x < r.w;
    if (m.kind == .press) {
        if (m.button != .left) return false;
        self.cancel();
        if (r.h == 0 or m.y != r.y or !inside) return false;
    } else {
        const last = self.drag orelse return false;
        // A buttonless move means we missed the release. Keep the last
        // selection, without extending it to the hover position.
        if (editor.revision != last.revision or (m.kind == .move and m.button == .none)) {
            self.cancel();
            return false;
        }
        if (m.button != .left and !(m.kind == .release and m.button == .none)) return false;
        if (m.kind == .release) self.cancel();
        // A redraw may have scrolled a different glyph under this cell.
        if (m.x == last.x and (inside or m.kind == .release)) return true;
    }
    editor.placeCaret(self.first, r, m, m.kind != .press or m.mods.shift);
    if (m.kind != .release) self.drag = .{ .x = m.x, .revision = editor.revision };
    return true;
}

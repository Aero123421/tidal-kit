//! Integer steps for a slider, scrubber or fader. No timer or allocation.
//! Pass the last painted track to sync, or let draw supply its clipped
//! bounds. The host routes keyboard events and captures the pointer from
//! preview through changed/cancelled, including motion outside the track.
const std = @import("std");
const input = @import("input.zig");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const Axis = @import("layout.zig").Axis;
const Slider = @This();

pub const Result = enum(u32) { ignored, preview, changed, cancelled };
pub const limit = std.math.maxInt(i32);
pub const Drag = struct {
    saved: u32,
    origin: u32,
    /// Zero for cell reports. Never mix pixel and cell units mid-drag.
    pixel_scale: u16,
};

maximum: u32,
value: u32,
page: u32,
area: core.Rect = .{},
axis: Axis = .horizontal,
drag: ?Drag = null,

/// A maximum of 100 means 101 stops, including both endpoints.
/// A page of 0 chooses one tenth of the travel rounded up.
pub fn init(maximum: u32, value: u32, page: u32) error{InvalidRange}!Slider {
    if (maximum == 0 or maximum > limit or value > maximum or page > maximum) return error.InvalidRange;
    return .{ .maximum = maximum, .value = value, .page = if (page == 0) (maximum + 9) / 10 else page };
}

pub fn set(self: *Slider, value: u32) error{InvalidRange}!void {
    if (value > self.maximum) return error.InvalidRange;
    self.value = value;
    self.drag = null;
}

pub fn dragging(self: Slider) bool {
    return self.drag != null;
}

pub fn fraction(self: Slider) f64 {
    return @as(f64, @floatFromInt(self.value)) / @as(f64, @floatFromInt(self.maximum));
}

pub fn cancel(self: *Slider) Result {
    const d = self.drag orelse return .ignored;
    self.value = d.saved;
    self.drag = null;
    return .cancelled;
}

/// Use absolute cell coordinates. An empty area disables pointer events.
/// Changing the track reverts a live preview before the next paint.
pub fn sync(self: *Slider, area: core.Rect, axis: Axis) Result {
    if (axis == self.axis and std.meta.eql(self.area, area)) return .ignored;
    self.area = area;
    self.axis = axis;
    return self.cancel();
}

fn extent(self: Slider) usize {
    return if (self.axis == .horizontal) self.area.w else self.area.h;
}

/// Preserve exact endpoints and half-up rounding, even for long sliders.
fn convert(value: u32, from: u32, to: u32) u32 {
    return @intCast((@as(u64, value) * to + from / 2) / from);
}

fn thumbIndex(self: Slider, value: u32) u32 {
    return convert(value, self.maximum, @intCast(self.extent() - 1));
}

/// Zero-based column from the left or row from the top, relative to the
/// last synced track. Empty or invalid tracks have no thumb. Round first,
/// then reverse the vertical direction.
pub fn thumbCell(self: Slider) ?usize {
    const area = self.area;
    if (area.w == 0 or area.h == 0 or area.w > core.Grid.max_axis -| area.x or
        area.h > core.Grid.max_axis -| area.y or area.w * area.h > core.Grid.max_cells or
        self.maximum == 0 or self.maximum > limit or self.value > self.maximum) return null;
    const index = self.thumbIndex(self.value);
    return if (self.axis == .horizontal) index else self.extent() - 1 - index;
}

fn travel(self: Slider, scale: u16) ?u32 {
    const size = self.extent();
    if (self.area.w == 0 or self.area.h == 0 or size > core.Grid.max_axis) return null;
    const n = @as(u32, @intCast(size)) * @max(scale, 1);
    return if (n > 1) n - 1 else null;
}

fn contains(self: Slider, m: input.Mouse) bool {
    const r = self.area;
    return m.x >= r.x and m.x - r.x < r.w and m.y >= r.y and m.y - r.y < r.h;
}

fn unit(self: Slider, m: input.Mouse, scale: u16, last: u32) u32 {
    const horizontal = self.axis == .horizontal;
    const pos: usize = if (m.pixel) |p| (if (horizontal) p.x else p.y) else (if (horizontal) m.x else m.y);
    const start = if (horizontal) self.area.x else self.area.y;
    const at: u32 = @intCast(@min(pos -| start *| @max(scale, 1), last));
    return if (horizontal) at else last - at;
}

fn seek(self: *Slider, at: u32, last: u32) void {
    const d = self.drag.?;
    // unit() already counts from the minimum, including for vertical rails.
    // Grab the whole painted thumb cell and retain the exact press offset.
    // A one-cell rail needs all its pixels for absolute seeks.
    const grabbed = d.origin == convert(d.saved, self.maximum, last) or
        (d.pixel_scale != 0 and self.extent() > 1 and d.origin / d.pixel_scale == self.thumbIndex(d.saved));
    if (!grabbed) {
        self.value = convert(at, last, self.maximum);
    } else if (at == d.origin) {
        // Pressing and releasing a quantized thumb must not round the model
        // to a coarser cell value, even if it shares a cell with an endpoint.
        self.value = d.saved;
    } else if (at == 0 or at == last) {
        self.value = if (at == 0) 0 else self.maximum;
    } else if (at > d.origin) {
        self.value = @min(self.maximum, d.saved + convert(at - d.origin, last, self.maximum));
    } else {
        self.value = d.saved -| convert(d.origin - at, last, self.maximum);
    }
}

fn update(self: *Slider, value: u32) Result {
    if (self.value == value) return .ignored;
    self.value = value;
    return .changed;
}

fn step(self: *Slider, up: bool, coarse: bool) Result {
    const delta = if (coarse) self.page else 1;
    return self.update(if (up) @min(self.maximum, self.value + delta) else self.value -| delta);
}

pub fn handle(self: *Slider, ev: input.Event) Result {
    switch (ev) {
        .focus => |focused| return if (!focused) self.cancel() else .ignored,
        .key => |k| {
            if (k.mods.alt or k.mods.ctrl) return .ignored;
            if (self.dragging()) return if (k.code == .escape) self.cancel() else .ignored;
            return switch (k.code) {
                .up, .right => self.step(true, k.mods.shift),
                .left, .down => self.step(false, k.mods.shift),
                .home => self.update(0),
                .end => self.update(self.maximum),
                .page_up => self.step(true, true),
                .page_down => self.step(false, true),
                else => .ignored,
            };
        },
        .mouse => |m| return self.pointer(m),
        else => return .ignored,
    }
}

fn pointer(self: *Slider, m: input.Mouse) Result {
    const scale = if (m.pixel) |p| blk: {
        if (p.cell_w == 0 or p.cell_h == 0 or p.x / p.cell_w != m.x or p.y / p.cell_h != m.y) return .ignored;
        break :blk if (self.axis == .horizontal) p.cell_w else p.cell_h;
    } else 0;
    if (self.drag) |d| {
        if (m.kind == .move and m.button == .none) return self.cancel();
        if (m.kind == .press or (m.button != .left and !(m.button == .none and m.kind == .release))) return .ignored;
        if (d.pixel_scale != scale) return self.cancel();
        const last = self.travel(scale) orelse return self.cancel();
        self.seek(self.unit(m, scale, last), last);
        if (m.kind == .move) return .preview;
        self.drag = null;
        return .changed;
    }
    if (m.kind != .press or !self.contains(m) or m.mods.alt or m.mods.ctrl) return .ignored;
    switch (m.button) {
        .wheel_up, .wheel_right => return self.step(true, m.mods.shift),
        .wheel_down, .wheel_left => return self.step(false, m.mods.shift),
        .left => {
            const last = self.travel(scale) orelse return .ignored;
            const at = self.unit(m, scale, last);
            self.drag = .{ .saved = self.value, .origin = at, .pixel_scale = scale };
            self.seek(at, last);
            return .preview;
        },
        else => return .ignored,
    }
}

/// Paint a centered rail and thumb with a shape cue in monochrome.
/// For a custom draw call sync and paint from thumbCell().
pub fn draw(self: *Slider, c: core.Canvas, axis: Axis, focused: bool, theme: widgets.Theme) Result {
    const result = self.sync(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h }, axis);
    const thumb = self.thumbCell() orelse return result;
    c.clear(theme.normal());
    const n = self.extent();
    const horizontal = axis == .horizontal;
    for (0..n) |i| {
        const x = if (horizontal) i else (c.w - 1) / 2;
        const y = if (horizontal) (c.h - 1) / 2 else i;
        const filled = if (horizontal) i < thumb else i > thumb;
        if (i == thumb) {
            const style = if (focused or self.dragging()) theme.focusStyle() else theme.normal();
            c.put(x, y, if (self.dragging()) '◆' else '●', style);
        } else if (filled) {
            c.put(x, y, if (horizontal) '━' else '┃', .{ .fg = theme.accent, .bg = theme.bg, .attrs = .{ .bold = true } });
        } else {
            c.put(x, y, if (horizontal) '─' else '│', .{ .fg = theme.muted, .bg = theme.bg });
        }
    }
    return result;
}

test {
    _ = @import("slider_test.zig");
}

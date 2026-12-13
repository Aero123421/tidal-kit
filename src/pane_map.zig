//! Continuous coordinates for a raster stretched over a terminal rectangle.
//! Compose this with image.Viewport for the underlying source image. Keep
//! the map that was actually painted until a replacement frame is ready.
const std = @import("std");
const core = @import("core.zig");
const Mouse = @import("input.zig").Mouse;
const Viewport = @import("viewport.zig");
const PaneMap = @This();
pub const Mode = enum(u32) { free, inside, clamp };
pub const Position = Viewport.Position;

area: core.Rect,
raster: Viewport.Size,

pub fn init(area: core.Rect, raster: Viewport.Size) error{InvalidSize}!PaneMap {
    const limit = core.Grid.max_axis;
    if (area.w == 0 or area.h == 0 or area.x > limit or area.y > limit or
        area.w > limit - area.x or area.h > limit - area.y or
        raster.w == 0 or raster.h == 0 or raster.w > 65535 or raster.h > 65535) return error.InvalidSize;
    return .{ .area = area, .raster = raster };
}

fn f(n: usize) f64 {
    return @floatFromInt(n);
}

/// Local raster position to absolute fractional cells. No clipping.
/// Supply .{.x = x + 0.5, .y = y + 0.5} for a pixel's center.
pub fn project(self: PaneMap, p: Position) Mouse.Position {
    return .{
        .x = f(self.area.x) + p.x * f(self.area.w) / f(self.raster.w),
        .y = f(self.area.y) + p.y * f(self.area.h) / f(self.raster.h),
    };
}

fn local(p: f64, start: usize, cells: usize, pixels: usize, mode: Mode) ?f64 {
    if (!std.math.isFinite(p)) return null;
    if (mode == .inside and (p < f(start) or p >= f(start + cells))) return null;
    const result = (p - f(start)) * f(pixels) / f(cells);
    if (mode == .free) return if (std.math.isFinite(result)) result else null;
    // A clamped drag and a value rounded up at the last subpixel must
    // still index the last pixel when a caller floors the coordinate.
    return if (result >= f(pixels)) std.math.nextAfter(f64, f(pixels), 0) else @max(result, 0);
}

/// Map a terminal position through the inverse transform. Use inside for
/// hit tests, clamp for a captured drag or free for offscreen geometry.
pub fn unproject(self: PaneMap, p: Mouse.Position, mode: Mode) ?Position {
    return .{
        .x = local(p.x, self.area.x, self.area.w, self.raster.w, mode) orelse return null,
        .y = local(p.y, self.area.y, self.area.h, self.raster.h, mode) orelse return null,
    };
}

/// The projected center of the event's pixel or, if absent, its cell.
pub fn pointer(self: PaneMap, mouse: Mouse, mode: Mode) ?Position {
    return self.unproject(mouse.position(), mode);
}

test "projection handles offsets, unlike aspect ratios, partial cells and the last pixel" {
    const t = std.testing;
    const area = core.Rect{ .x = 4, .y = 7, .w = 10, .h = 3 };
    const pane = try init(area, .{ .w = 40, .h = 24 });
    var m = Mouse{ .x = 6, .y = 8, .kind = .press, .button = .left };
    try t.expectEqual(Position{ .x = 10, .y = 12 }, pane.pointer(m, .inside).?);
    m.pixel = .{ .x = 60, .y = 168, .cell_w = 10, .cell_h = 21 };
    const p = pane.pointer(m, .inside).?;
    try t.expectApproxEqAbs(8.2, p.x, 1e-12);
    try t.expectApproxEqAbs(172.0 / 21.0, p.y, 1e-12);
    try t.expectEqual(m.position(), pane.project(p));
    try t.expect(pane.unproject(.{ .x = 14, .y = 7 }, .inside) == null);
    try t.expect(pane.unproject(.{ .x = 4, .y = 10 }, .inside) == null);
    const last = pane.unproject(.{ .x = -3, .y = 12 }, .clamp).?;
    try t.expect(last.x == 0 and last.y < 24 and @floor(last.y) == 23);
    try t.expectEqual(Position{ .x = -28, .y = 40 }, pane.unproject(.{ .x = -3, .y = 12 }, .free).?);
    try t.expect(pane.unproject(.{ .x = std.math.nan(f64), .y = 0 }, .clamp) == null);
    try t.expectError(error.InvalidSize, init(.{}, .{ .w = 10, .h = 10 }));
    try t.expectError(error.InvalidSize, init(.{ .x = std.math.maxInt(usize), .w = 2, .h = 1 }, .{ .w = 1, .h = 1 }));
    try t.expectError(error.InvalidSize, init(area, .{ .w = 65536, .h = 2 }));
}

test "projection and image viewport share source centers after zoom and resizing" {
    const t = std.testing;
    var view = try Viewport.init(.{ .w = 23, .h = 19 }, .{ .w = 1, .h = 1 });
    for ([_]usize{ 1, 2, 3, 7, 8, 94, 281 }) |cols| {
        const pane = try init(.{ .x = 12, .y = 25, .w = cols, .h = 5 }, .{ .w = cols * 8, .h = 5 * 21 });
        try view.resize(pane.raster);
        view.reset();
        for ([_]f64{ 1, 1.5, 4, 1024 }) |zoom| {
            view.zoomAt(zoom, .{ .x = 3.25, .y = 9.75 });
            for (0..view.source.w) |x| {
                for (0..view.source.h) |y| {
                    const center = Position{ .x = f(x) + 0.5, .y = f(y) + 0.5 };
                    const projected = pane.project(view.project(center));
                    const raster = pane.unproject(projected, .free).?;
                    const original = view.unproject(raster);
                    try t.expectApproxEqAbs(center.x, original.x, 1e-10);
                    try t.expectApproxEqAbs(center.y, original.y, 1e-10);
                    if (pane.unproject(projected, .inside)) |hit| {
                        try t.expectEqual(Viewport.Pixel{ .x = x, .y = y }, view.pixelAt(hit).?);
                    }
                }
            }
        }
    }
}

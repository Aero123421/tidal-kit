//! Geometry shared by pixel clients. Only numeric state crosses the ABI.
//! A Wasm caller may stage the record in unaligned transfer storage.
const std = @import("std");
const Viewport = @import("viewport.zig");
const Position = Viewport.Position;
const max_coord = @import("raster.zig").max_coordinate;

pub const View = extern struct {
    source_w: u32,
    source_h: u32,
    width: u32,
    height: u32,
    center_x: f64,
    center_y: f64,
    zoom: f64,

    fn encode(v: Viewport) View {
        return .{
            .source_w = @intCast(v.source.w),
            .source_h = @intCast(v.source.h),
            .width = @intCast(v.target.w),
            .height = @intCast(v.target.h),
            .center_x = v.center.x,
            .center_y = v.center.y,
            .zoom = v.zoom,
        };
    }

    pub fn decode(ptr: ?*align(1) const View) ?Viewport {
        const record = (ptr orelse return null).*;
        const v = Viewport{
            .source = .{ .w = record.source_w, .h = record.source_h },
            .target = .{ .w = record.width, .h = record.height },
            .center = .{ .x = record.center_x, .y = record.center_y },
            .zoom = record.zoom,
        };
        return if (v.valid()) v else null;
    }
};

const State = ?*align(1) View;
const Input = ?*align(1) const View;
const Output = ?*align(1) [2]f64;

fn point(x: f64, y: f64) ?Position {
    if (@abs(x) <= max_coord and @abs(y) <= max_coord) return .{ .x = x, .y = y };
    return null;
}

export fn tidal_pixels_view_init(state: State, sw: u32, sh: u32, width: u32, height: u32) u32 {
    const out = state orelse return 0;
    const v = Viewport.init(.{ .w = sw, .h = sh }, .{ .w = width, .h = height }) catch return 0;
    out.* = View.encode(v);
    return 1;
}

export fn tidal_pixels_view_resize(state: State, width: u32, height: u32) u32 {
    var v = View.decode(state) orelse return 0;
    v.resize(.{ .w = width, .h = height }) catch return 0;
    state.?.* = View.encode(v);
    return 1;
}

export fn tidal_pixels_view_reset(state: State) u32 {
    var v = View.decode(state) orelse return 0;
    v.reset();
    state.?.* = View.encode(v);
    return 1;
}

export fn tidal_pixels_view_move_to(state: State, x: f64, y: f64) u32 {
    var v = View.decode(state) orelse return 0;
    v.moveTo(point(x, y) orelse return 0);
    state.?.* = View.encode(v);
    return 1;
}

export fn tidal_pixels_view_drag(state: State, x: f64, y: f64) u32 {
    var v = View.decode(state) orelse return 0;
    v.drag(point(x, y) orelse return 0);
    state.?.* = View.encode(v);
    return 1;
}

export fn tidal_pixels_view_zoom_at(state: State, zoom: f64, x: f64, y: f64) u32 {
    var v = View.decode(state) orelse return 0;
    if (!(@abs(zoom) <= max_coord)) return 0;
    v.zoomAt(zoom, point(x, y) orelse return 0);
    state.?.* = View.encode(v);
    return 1;
}

export fn tidal_pixels_view_scale(state: Input) f64 {
    const v = View.decode(state) orelse return 0;
    return v.scale();
}

export fn tidal_pixels_view_project(state: Input, x: f64, y: f64, dest: Output) u32 {
    const v = View.decode(state) orelse return 0;
    const p = v.project(point(x, y) orelse return 0);
    (dest orelse return 0).* = .{ p.x, p.y };
    return 1;
}

export fn tidal_pixels_view_unproject(state: Input, x: f64, y: f64, dest: Output) u32 {
    const v = View.decode(state) orelse return 0;
    const p = v.unproject(point(x, y) orelse return 0);
    (dest orelse return 0).* = .{ p.x, p.y };
    return 1;
}

export fn tidal_pixels_view_pixel_at(state: Input, x: f64, y: f64, dest: ?*align(1) [2]u32) u32 {
    const invalid = std.math.maxInt(u32);
    const out = dest orelse return invalid;
    const v = View.decode(state) orelse return invalid;
    const p = v.pixelAt(point(x, y) orelse return invalid) orelse return 0;
    out.* = .{ @intCast(p.x), @intCast(p.y) };
    return 1;
}

test "view ABI is usable from unaligned Wasm scratch and guards all mutation" {
    const t = std.testing;
    try t.expectEqual(40, @sizeOf(View));
    var scratch: [58]u8 align(8) = @splat(0xcc);
    const v: *align(1) View = @ptrCast(&scratch[1]);
    const xy: *align(1) [2]f64 = @ptrCast(&scratch[41]);
    try t.expectEqual(0, tidal_pixels_view_init(null, 3, 2, 7, 7));
    try t.expectEqual(1, tidal_pixels_view_init(v, 3, 2, 7, 7));
    try t.expectEqual(1, tidal_pixels_view_zoom_at(v, 4, 3.5, 3.5));
    const original = v.*;
    const nan = std.math.nan(f64);
    try t.expectEqual(0, tidal_pixels_view_init(v, 8193, 2, 1, 1));
    try t.expectEqual(0, tidal_pixels_view_resize(v, 1, 65536));
    try t.expectEqual(0, tidal_pixels_view_resize(v, 0, 0));
    try t.expectEqual(0, tidal_pixels_view_zoom_at(v, nan, 0, 0));
    try t.expectEqual(0, tidal_pixels_view_zoom_at(v, 1, -std.math.inf(f64), 0));
    try t.expectEqual(0, tidal_pixels_view_drag(v, 1, 1048577));
    try t.expectEqual(0, tidal_pixels_view_move_to(v, nan, 0));
    try t.expectEqual(original, v.*);
    try t.expectEqual(1, tidal_pixels_view_project(v, 1.5, 1, xy));
    try t.expectEqual([2]f64{ 3.5, 3.5 }, xy.*);
    try t.expectEqual(1, tidal_pixels_view_unproject(v, xy[0], xy[1], xy));
    try t.expectEqual(0, tidal_pixels_view_project(v, 1, 1, null));
    try t.expectEqual(0, tidal_pixels_view_unproject(v, 0, nan, xy));
    try t.expectEqual([2]f64{ 1.5, 1 }, xy.*);
    try t.expectEqual(0xcc, scratch[0]);
    try t.expectEqual(0xcc, scratch[57]);

    var pixel = [2]u32{ 87, 192 };
    try t.expectEqual(0, tidal_pixels_view_pixel_at(v, -1, 0, &pixel));
    try t.expectEqual(0, tidal_pixels_view_pixel_at(v, 7, 7, &pixel));
    try t.expectEqual(std.math.maxInt(u32), tidal_pixels_view_pixel_at(v, 0, 0, null));
    v.center_x = 13.25;
    try t.expectEqual(std.math.maxInt(u32), tidal_pixels_view_pixel_at(v, 0, 0, &pixel));
    try t.expectEqual([2]u32{ 87, 192 }, pixel);
    try t.expectEqual(0, tidal_pixels_view_scale(v));
    try t.expectEqual(0, tidal_pixels_view_reset(v));
    v.* = original;
    try t.expectEqual(1, tidal_pixels_view_reset(v));
    try t.expectEqual(1, v.zoom);
    try t.expectEqual(1, tidal_pixels_view_drag(v, 1, -2));
    try t.expectEqual(1, tidal_pixels_view_resize(v, 21, 14));
    try t.expectEqual(7, tidal_pixels_view_scale(v));
    try t.expectEqual(1, tidal_pixels_view_move_to(v, 1.5, 1));
}

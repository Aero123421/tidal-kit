//! Fit, zoom and pan a pixel plane without losing the point under the pointer.
//! Coordinates are continuous. Pixel (x,y) has center (x+0.5,y+0.5).
//! No allocation, event handling, terminal assumptions or drawing required.
const std = @import("std");
const Viewport = @This();

pub const Position = struct { x: f64, y: f64 };
pub const Pixel = struct { x: usize, y: usize };
pub const Size = struct { w: usize, h: usize };

source: Size,
target: Size,
center: Position,
/// Relative to fit, independent of the current window dimensions.
zoom: f64 = 1,

pub fn init(source: Size, target: Size) !Viewport {
    if (source.w == 0 or source.h == 0 or source.w > 8192 or source.h > 8192) return error.InvalidSize;
    var result = Viewport{ .source = source, .target = undefined, .center = midpoint(source) };
    try result.resize(target);
    return result;
}

/// Check an externally supplied record before using it to index an image.
pub fn valid(v: Viewport) bool {
    if (v.source.w == 0 or v.source.h == 0 or v.source.w > 8192 or v.source.h > 8192 or
        v.target.w == 0 or v.target.h == 0 or v.target.w > 65535 or v.target.h > 65535 or
        !finite(v.center) or !(v.zoom >= 1 and v.zoom <= 8192)) return false;
    var clipped = v;
    clipped.moveTo(v.center);
    return v.center.x == clipped.center.x and v.center.y == clipped.center.y;
}

/// Resize the display, preserving zoom and center where the new bounds allow.
pub fn resize(v: *Viewport, target: Size) !void {
    if (target.w == 0 or target.h == 0 or target.w > 65535 or target.h > 65535) return error.InvalidSize;
    v.target = target;
    v.moveTo(v.center);
}

pub fn reset(v: *Viewport) void {
    v.center = midpoint(v.source);
    v.zoom = 1;
}

/// Number of display pixels per source pixel.
pub fn scale(v: Viewport) f64 {
    return v.zoom * @min(float(v.target.w) / float(v.source.w), float(v.target.h) / float(v.source.h));
}

pub fn project(v: Viewport, p: Position) Position {
    const mid = midpoint(v.target);
    const s = v.scale();
    return .{ .x = (p.x - v.center.x) * s + mid.x, .y = (p.y - v.center.y) * s + mid.y };
}

pub fn unproject(v: Viewport, p: Position) Position {
    const mid = midpoint(v.target);
    const s = v.scale();
    return .{ .x = (p.x - mid.x) / s + v.center.x, .y = (p.y - mid.y) / s + v.center.y };
}

/// Continuous source coordinates, excluding the margins and outside points.
pub fn sourceAt(v: Viewport, p: Position) ?Position {
    if (!inside(p, v.target)) return null;
    const pos = v.unproject(p);
    return if (inside(pos, v.source)) pos else null;
}

/// Hit-test inside the display. The letterbox and points outside return null.
pub fn pixelAt(v: Viewport, p: Position) ?Pixel {
    const pos = v.sourceAt(p) orelse return null;
    return .{ .x = @intFromFloat(pos.x), .y = @intFromFloat(pos.y) };
}

/// Move the source-space center. Do not scroll outside the image. Center
/// small images on either axis even when the other axis can scroll.
pub fn moveTo(v: *Viewport, center: Position) void {
    if (!finite(center)) return;
    const s = v.scale();
    v.center = .{
        .x = clampAxis(center.x, v.source.w, float(v.target.w) / s),
        .y = clampAxis(center.y, v.source.h, float(v.target.h) / s),
    };
}

/// Drag the displayed picture by a distance in display pixels.
pub fn drag(v: *Viewport, delta: Position) void {
    const s = v.scale();
    v.moveTo(.{ .x = v.center.x - delta.x / s, .y = v.center.y - delta.y / s });
}

/// Change magnification relative to fit, anchored in display coordinates.
/// 1 is the complete image. Non-finite input is ignored.
pub fn zoomAt(v: *Viewport, value: f64, anchor: Position) void {
    if (!std.math.isFinite(value) or !finite(anchor)) return;
    const point = Position{ .x = std.math.clamp(anchor.x, 0, float(v.target.w)), .y = std.math.clamp(anchor.y, 0, float(v.target.h)) };
    const before = v.unproject(point);
    v.zoom = std.math.clamp(value, 1, 8192);
    const after = v.unproject(point);
    v.moveTo(.{ .x = v.center.x + (before.x - after.x), .y = v.center.y + (before.y - after.y) });
}

fn finite(p: Position) bool {
    return std.math.isFinite(p.x) and std.math.isFinite(p.y);
}

fn inside(p: Position, size: Size) bool {
    return p.x >= 0 and p.y >= 0 and p.x < float(size.w) and p.y < float(size.h);
}

fn float(value: usize) f64 {
    return @floatFromInt(value);
}

fn midpoint(size: Size) Position {
    return .{ .x = float(size.w) / 2, .y = float(size.h) / 2 };
}

fn clampAxis(value: f64, extent: usize, visible: f64) f64 {
    const edge = @min(visible, float(extent)) / 2;
    return std.math.clamp(value, edge, float(extent) - edge);
}

const t = std.testing;

test "wide image letterbox and pixel centers" {
    const v = try init(.{ .w = 200, .h = 100 }, .{ .w = 400, .h = 400 });
    try t.expectEqual(2, v.scale());
    try t.expectEqual(Pixel{ .x = 0, .y = 0 }, v.pixelAt(.{ .x = 0, .y = 100 }).?);
    try t.expectEqual(Pixel{ .x = 199, .y = 99 }, v.pixelAt(.{ .x = 399.5, .y = 299.5 }).?);
    try t.expect(v.pixelAt(.{ .x = 0, .y = 300 }) == null);
    try t.expect(v.pixelAt(.{ .x = 10, .y = 99.999 }) == null);
    try t.expect(v.pixelAt(.{ .x = std.math.nan(f64), .y = 100 }) == null);
}

test "anchored zoom, pan limits, reversible projection and resize" {
    var v = try init(.{ .w = 900, .h = 600 }, .{ .w = 300, .h = 200 });
    const anchor = Position{ .x = 119.4, .y = 63.1 };
    const source = v.unproject(anchor);
    for ([_]f64{ 5, 1.5, 20, 8192, 1 }) |z| {
        v.zoomAt(z, anchor);
        const p = v.project(source);
        try t.expectApproxEqAbs(anchor.x, p.x, 1e-8);
        try t.expectApproxEqAbs(anchor.y, p.y, 1e-8);
    }
    v.zoomAt(4, anchor);
    v.drag(.{ .x = -10000, .y = 10000 });
    try t.expectEqual(Position{ .x = 787.5, .y = 75 }, v.center);
    try v.resize(.{ .w = 1, .h = 8000 });
    try t.expectEqual(300, v.center.y);
    try t.expectEqual(4, v.zoom);
    v.reset();
    const original = v;
    v.zoomAt(std.math.inf(f64), anchor);
    v.moveTo(.{ .x = 0, .y = std.math.nan(f64) });
    try t.expectError(error.InvalidSize, v.resize(.{ .w = 0, .h = 1 }));
    try t.expectEqual(original, v);
}

//! Thin browser host. State, typography, hit-testing and pixels live in Zig.
const std = @import("std");
const ui = @import("tidal");
const Studio = @import("studio_model.zig").Studio;
var m = Studio{};
var buffers = ui.hybrid.Buffers{};
var dirty = true;
export fn resize(w: u32, h: u32) u32 {
    if (w == 0 or h == 0 or w > 2048 or h > 2048 or w * h > 2073600) return 0;
    if (buffers.resize(std.heap.wasm_allocator, w, h) catch return 0) dirty = true;
    return 1;
}
export fn update(seconds: f64, reduce: u32) u32 {
    if (buffers.w == 0 or !std.math.isFinite(seconds)) return 0;
    if (!dirty and !m.animating() and (reduce != 0) == m.reduced) return 1;
    const s = buffers.surface();
    m.drawPixels(s.canvas(), .{ .clock = .{ .seconds = seconds, .last = .{}, .focused = true, .reduced_motion = reduce != 0 }, .cells = .{ .w = s.w, .h = s.h }, .scratch = buffers.scratch() }) catch return 0;
    dirty = false;
    return @intFromPtr(s.bytes.ptr);
}
/// Browser Tab traversal stops at the edges of the last painted group.
/// Return zero to leave the browser's native focus movement intact.
export fn traverse(reverse: u32) u32 {
    const group = &m.controls;
    if (m.hidden or group.len == 0) return 0;
    const back = reverse != 0;
    const edge = group.targets[if (back) 0 else group.len - 1].id;
    dirty = true;
    if (group.focus == edge) {
        group.focus = null;
        return 0;
    }
    group.next(back);
    return 1;
}

export fn key(k: u32, shift: u32) void {
    const code: ui.input.Code = switch (k) {
        8 => .left,
        10 => .right,
        11 => .up,
        12 => .down,
        13 => .enter,
        27 => .escape,
        else => .char,
    };
    _ = m.event(.{ .key = .{ .code = code, .cp = @truncate(k), .mods = .{ .shift = shift != 0 } } });
    dirty = true;
}
export fn pointer(p: u32, x: f32, y: f32) u32 {
    if (p > 3) return 0;
    if (m.interact(@enumFromInt(p), x, y)) dirty = true;
    return @intFromBool(m.controls.hover != null or m.hidden);
}
export fn status() u32 {
    return @as(u32, m.scene) | (@as(u32, @intFromBool(m.paused)) << 2) | (@as(u32, @intFromBool(m.panel)) << 3) | (@as(u32, @intFromBool(m.hidden)) << 4) | (@as(u32, @intFromBool(m.animating())) << 5) | (@as(u32, @intFromFloat(@round(m.speed * 100))) << 8);
}
// Keep the player status word stable. The two percentages match the
// Appearance panel, including its 25% minimum physical brightness.
export fn intensity() u32 {
    return @intFromFloat(@round(m.energy * 100));
}
export fn brightness() u32 {
    return @intFromFloat(@round((m.brightness - 0.25) / 0.75 * 100));
}
export fn focusedControl() u32 {
    return switch (m.controls.focus orelse return 0) {
        .orbit => 1,
        .silk => 2,
        .alpine => 3,
        .prev => 4,
        .play => 5,
        .next => 6,
        .speed => 7,
        .adjust => 8,
        .hide => 9,
        .energy => 10,
        .exposure => 11,
        .reset => 12,
    };
}
export fn sleep() void {
    m.last = null;
}

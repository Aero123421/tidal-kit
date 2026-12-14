//! A value-only layout operation shared by native clients and WebAssembly.
const std = @import("std");
const engine = @import("arrange.zig");
const Rect = @import("abi_draw.zig").Rect;
const Track = extern struct { min_cells: u32, max_cells: u32, weight: u32, priority: u32 };
const Result = extern struct { fits: u32, shown: u32, gap: u32, spare: u32 };

export fn tidal_arrange(
    bounds: ?*const Rect,
    axis: u32,
    gap: u32,
    tracks: ?[*]const Track,
    count: u32,
    rects: ?[*]Rect,
    out: ?*Result,
) u32 {
    const area = (bounds orelse return 0).area();
    const raw = tracks orelse return 0;
    const cells = rects orelse return 0;
    const result = out orelse return 0;
    if (count == 0 or count > engine.capacity or axis > 1) return 0;
    var specs: [engine.capacity]engine.TrackSpec = undefined;
    for (specs[0..count], raw[0..count]) |*s, t| {
        s.* = .{
            .min = t.min_cells,
            .max = t.max_cells,
            .weight = std.math.cast(u16, t.weight) orelse return 0,
            .priority = std.math.cast(u8, t.priority) orelse return 0,
        };
    }
    const layout = engine.arrange(area, if (axis == 0) .horizontal else .vertical, gap, specs[0..count]) catch return 0;
    for (cells[0..count], layout.items()) |*dst, r| dst.* = Rect.fromRect(r);
    result.* = .{
        .fits = @intFromBool(layout.fits),
        .shown = @intCast(layout.shown),
        .gap = @intCast(layout.gap),
        .spare = @intCast(layout.spare),
    };
    return 1;
}

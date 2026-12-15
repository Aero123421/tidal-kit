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

test "arrange validates the entire array before writing either output" {
    const testing = std.testing;
    const blank: Rect = .{ .x = 8, .y = 4, .w = 100, .h = 2 };
    var box = blank;
    const valid: Track = .{ .min_cells = 0, .max_cells = 0, .weight = 0, .priority = 0 };
    var specs = [_]Track{valid} ** 64;
    const sentinel = Result{ .fits = 9, .shown = 99, .gap = 999, .spare = 9999 };
    var info = sentinel;
    const empty = [_]Rect{blank} ** 65;
    var spans = empty;
    try testing.expectEqual(0, tidal_arrange(null, 0, 1, &specs, 2, &spans, &info));
    try testing.expectEqual(0, tidal_arrange(&box, 0, 1, null, 2, &spans, &info));
    try testing.expectEqual(0, tidal_arrange(&box, 0, 1, &specs, 2, null, &info));
    try testing.expectEqual(0, tidal_arrange(&box, 0, 1, &specs, 2, &spans, null));
    try testing.expectEqual(0, tidal_arrange(&box, 0, 1, &specs, 65, &spans, &info));
    try testing.expectEqual(0, tidal_arrange(&box, 0, 1, &specs, 0, &spans, &info));
    try testing.expectEqual(0, tidal_arrange(&box, 2, 1, &specs, 2, &spans, &info));
    try testing.expectEqual(0, tidal_arrange(&box, 0, 8193, &specs, 2, &spans, &info));
    box.w = 8185;
    try testing.expectEqual(0, tidal_arrange(&box, 0, 0, &specs, 2, &spans, &info));
    box = blank;
    inline for (.{ "min_cells", "max_cells", "weight", "priority" }, .{ 8193, 8193, 65536, 256 }) |field, n| {
        @field(specs[63], field) = n;
        try testing.expectEqual(0, tidal_arrange(&box, 0, 1, &specs, 64, &spans, &info));
        specs[63] = valid;
    }
    try testing.expectEqualDeep(empty, spans);
    try testing.expectEqualDeep(sentinel, info);
    try testing.expectEqual(1, tidal_arrange(&box, 0, 1, &specs, 64, &spans, &info));
    try testing.expectEqualDeep(Result{ .fits = 1, .shown = 64, .gap = 0, .spare = 0 }, info);
    try testing.expectEqualDeep(blank, spans[64]);
    try testing.expectEqual(2, spans[35].w);
    try testing.expectEqual(1, spans[36].w);
    try testing.expectEqual(107, spans[63].x);
}

const packing = @import("layout_flow.zig");
const FlowItem = extern struct { width: u32, height: u32 };
const FlowResult = extern struct { height: u32, lines: u32, shown: u32, row_gap: u32 };

export fn tidal_flow(
    bounds: ?*const Rect,
    gap: u32,
    row_gap: u32,
    alignment: u32,
    items: ?[*]const FlowItem,
    count: u32,
    rects: ?[*]Rect,
    out: ?*FlowResult,
) u32 {
    const area = (bounds orelse return 0).area();
    const raw = items orelse return 0;
    const cells = rects orelse return 0;
    const result = out orelse return 0;
    if (count == 0 or count > packing.capacity or alignment > 2) return 0;
    var sizes: [packing.capacity]packing.Item = undefined;
    for (sizes[0..count], raw[0..count]) |*s, item| {
        s.* = .{ .width = item.width, .height = item.height };
    }
    const layout = packing.flow(area, .{ .gap = gap, .row_gap = row_gap, .alignment = @enumFromInt(alignment) }, sizes[0..count]) catch return 0;
    for (cells[0..count], layout.items()) |*dst, r| dst.* = Rect.fromRect(r);
    result.* = .{
        .height = @intCast(layout.height),
        .lines = @intCast(layout.lines),
        .shown = @intCast(layout.shown),
        .row_gap = @intCast(layout.row_gap),
    };
    return 1;
}

test "flow validates hidden inputs before writing either output and clips the final line" {
    const t = std.testing;
    const bounds: Rect = .{ .x = 5, .y = 2, .w = 10, .h = 4 };
    var sizes = [_]FlowItem{.{ .width = 1, .height = 1 }} ** 64;
    sizes[0].width = 0;
    sizes[1] = .{ .width = 3, .height = 2 };
    sizes[2].height = 0;
    sizes[3].width = 4;
    sizes[4] = .{ .width = 15, .height = 3 };
    const sentinel = FlowResult{ .height = 8, .lines = 9, .shown = 10, .row_gap = 11 };
    var info = sentinel;
    const untouched = [_]Rect{bounds} ** 65;
    var cells = untouched;
    try t.expectEqual(0, tidal_flow(null, 1, 2, 2, &sizes, 6, &cells, &info));
    try t.expectEqual(0, tidal_flow(&bounds, 1, 2, 2, null, 6, &cells, &info));
    try t.expectEqual(0, tidal_flow(&bounds, 1, 2, 2, &sizes, 6, null, &info));
    try t.expectEqual(0, tidal_flow(&bounds, 1, 2, 2, &sizes, 6, &cells, null));
    try t.expectEqual(0, tidal_flow(&bounds, 1, 2, 2, &sizes, 0, &cells, &info));
    try t.expectEqual(0, tidal_flow(&bounds, 1, 2, 2, &sizes, 65, &cells, &info));
    try t.expectEqual(0, tidal_flow(&bounds, 1, 2, 3, &sizes, 6, &cells, &info));
    try t.expectEqual(0, tidal_flow(&bounds, 8193, 2, 2, &sizes, 6, &cells, &info));
    try t.expectEqual(0, tidal_flow(&bounds, 1, 8193, 2, &sizes, 6, &cells, &info));
    var bad = bounds;
    bad.y = 8189;
    try t.expectEqual(0, tidal_flow(&bad, 1, 2, 2, &sizes, 6, &cells, &info));
    inline for (.{ "width", "height" }) |field| {
        @field(sizes[63], field) = 8193;
        try t.expectEqual(0, tidal_flow(&bounds, 1, 2, 2, &sizes, 64, &cells, &info));
        @field(sizes[63], field) = 1;
    }
    try t.expectEqualDeep(untouched, cells);
    try t.expectEqualDeep(sentinel, info);
    try t.expectEqual(1, tidal_flow(&bounds, 1, 2, 2, &sizes, 6, &cells, &info));
    try t.expectEqualDeep(FlowResult{ .height = 4, .lines = 2, .shown = 3, .row_gap = 0 }, info);
    const zero = std.mem.zeroes(Rect);
    try t.expectEqualDeep([_]Rect{
        zero,                                 .{ .x = 7, .y = 2, .w = 3, .h = 2 },  zero,
        .{ .x = 11, .y = 2, .w = 4, .h = 1 }, .{ .x = 5, .y = 4, .w = 10, .h = 2 }, zero,
    }, cells[0..6].*);
    try t.expectEqualDeep(bounds, cells[6]);
}

//! Host-endian caller-owned geometry shared by the C and Wasm bindings.
const std = @import("std");
const Rect = @import("abi_draw.zig").Rect;
const limit = @import("core.zig").Grid.max_axis;
const Popup = @import("popup.zig");
const Options = extern struct { width: u32, height: u32, side: u32, alignment: u32, gap: u32, policy: u32 };
const Result = extern struct { area: Rect, side: u32 };

fn checked(rect: Rect) bool {
    return rect.x <= limit and rect.y <= limit and rect.w <= limit - rect.x and rect.h <= limit - rect.y;
}

export fn tidal_place_popup(bounds: ?*const Rect, anchor: ?*const Rect, options: ?*const Options, out: ?*Result) u32 {
    const b = (bounds orelse return 0).*;
    const a = (anchor orelse return 0).*;
    const o = (options orelse return 0).*;
    const dst = out orelse return 0;
    if (!checked(b) or !checked(a) or o.width > limit or o.height > limit or o.gap > limit) return 0;
    if (o.side > 3 or o.alignment > 2 or o.policy > 2) return 0;
    const popup = Popup.place(b.area(), a.area(), .{
        .width = o.width,
        .height = o.height,
        .side = @enumFromInt(o.side),
        .alignment = @enumFromInt(o.alignment),
        .gap = o.gap,
        .policy = @enumFromInt(o.policy),
    });
    dst.* = if (popup) |p|
        .{ .area = .fromRect(p.area), .side = @intFromEnum(p.side) }
    else
        .{ .area = .fromRect(.{}), .side = o.side };
    return 1;
}

test "popup validates dimensions and flags before writing and reports a hidden anchor" {
    const t = std.testing;
    const b = Rect{ .x = 3, .y = 2, .w = 20, .h = 8 };
    const a = Rect{ .x = 17, .y = 8, .w = 12, .h = 1 };
    var o = Options{ .width = 12, .height = 4, .side = 0, .alignment = 0, .gap = 1, .policy = 0 };
    var out: Result = undefined;
    try t.expectEqual(1, tidal_place_popup(&b, &a, &o, &out));
    const original = Result{ .area = .{ .x = 11, .y = 3, .w = 12, .h = 4 }, .side = 1 };
    try t.expectEqualDeep(original, out);
    try t.expectEqual(0, tidal_place_popup(null, &a, &o, &out));
    try t.expectEqual(0, tidal_place_popup(&a, null, &o, &out));
    try t.expectEqual(0, tidal_place_popup(&b, &a, null, &out));
    try t.expectEqual(0, tidal_place_popup(&b, &a, &o, null));
    var bad = a;
    bad.w = std.math.maxInt(u32);
    try t.expectEqual(0, tidal_place_popup(&b, &bad, &o, &out));
    bad.x = 8193;
    try t.expectEqual(0, tidal_place_popup(&bad, &a, &o, &out));
    inline for (std.meta.fields(Options)) |f| {
        var wrong = o;
        @field(wrong, f.name) = 8193;
        try t.expectEqual(0, tidal_place_popup(&b, &a, &wrong, &out));
        try t.expectEqualDeep(original, out);
    }
    o.side = 2;
    o.policy = 2;
    try t.expectEqual(1, tidal_place_popup(&b, &a, &o, &out));
    try t.expectEqualDeep(Result{ .area = .fromRect(.{}), .side = 2 }, out);
}

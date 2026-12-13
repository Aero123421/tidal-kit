//! Placement for menus, completions and tooltips. All coordinates are
//! absolute cells in one space. The result borrows no layout or screen.
const std = @import("std");
const Rect = @import("core.zig").Rect;
const Popup = @This();

area: Rect,
side: Side,

pub const Side = enum(u32) { below, above, right, left };
pub const Align = enum(u32) { start, center, end };
pub const Policy = enum(u32) {
    /// Prefer the requested side, then its opposite.
    flip,
    /// Also consider both sides on the other axis.
    around,
    /// Stay on the requested side, shrinking as necessary.
    fixed,
};
pub const Options = struct {
    width: usize,
    height: usize,
    side: Side = .below,
    alignment: Align = .start,
    gap: usize = 0,
    policy: Policy = .flip,
};

/// Return the largest visible rectangle next to the visible part of the
/// anchor. Keep the specified gap, shift along the other axis and prefer
/// earlier candidates on ties. No visible anchor or no room returns null.
pub fn place(bounds: Rect, anchor: Rect, opts: Options) ?Popup {
    if (opts.width == 0 or opts.height == 0) return null;
    // Clip oversized extents to the representable half-open coordinate space.
    const b = bounds.intersect(bounds);
    const a = b.intersect(anchor);
    if (a.w == 0 or a.h == 0) return null;
    const sides: [4]Side = switch (opts.side) {
        .below => .{ .below, .above, .right, .left },
        .above => .{ .above, .below, .right, .left },
        .right => .{ .right, .left, .below, .above },
        .left => .{ .left, .right, .below, .above },
    };
    const n: usize = switch (opts.policy) {
        .fixed => 1,
        .flip => 2,
        .around => 4,
    };
    var best: ?Popup = null;
    var score: u128 = 0;
    for (sides[0..n]) |side| {
        const r = candidate(b, a, opts, side);
        const cells = @as(u128, r.w) * r.h;
        if (cells > score) {
            best = .{ .side = side, .area = r };
            if (r.w == opts.width and r.h == opts.height) break;
            score = cells;
        }
    }
    return best;
}

/// If the two midpoints differ by half a cell, prefer left or top.
fn aligned(start: usize, len: usize, pos: usize, span: usize, size: usize, alignment: Align) usize {
    const origin = switch (alignment) {
        .start => pos,
        .end => pos + span -| size,
        .center => if (span >= size)
            pos + (span - size) / 2
        else
            pos -| (std.math.divCeil(usize, size - span, 2) catch unreachable),
    };
    return std.math.clamp(origin, start, start + len - size);
}

fn candidate(b: Rect, a: Rect, o: Options, side: Side) Rect {
    const width = @min(o.width, b.w);
    const height = @min(o.height, b.h);
    switch (side) {
        .above, .below => {
            const before = side == .above;
            const room = if (before) a.y - b.y else b.y + b.h - (a.y + a.h);
            const h = @min(height, room -| o.gap);
            if (h == 0) return .{};
            return .{
                .x = aligned(b.x, b.w, a.x, a.w, width, o.alignment),
                .y = if (before) a.y - o.gap - h else a.y + a.h + o.gap,
                .w = width,
                .h = h,
            };
        },
        .left, .right => {
            const before = side == .left;
            const room = if (before) a.x - b.x else b.x + b.w - (a.x + a.w);
            const w = @min(width, room -| o.gap);
            if (w == 0) return .{};
            return .{
                .x = if (before) a.x - o.gap - w else a.x + a.w + o.gap,
                .y = aligned(b.y, b.h, a.y, a.h, height, o.alignment),
                .w = w,
                .h = height,
            };
        },
    }
}

test "alignment uses the visible part of an anchor and slides against the far edge" {
    const t = std.testing;
    const b = Rect{ .x = 2, .y = 3, .w = 22, .h = 10 };
    const bottom = Rect{ .x = 20, .y = 11, .w = 3, .h = 1 };
    const p = place(b, bottom, .{ .width = 9, .height = 4 }).?;
    try t.expectEqualDeep(Popup{ .area = .{ .x = 15, .y = 7, .w = 9, .h = 4 }, .side = .above }, p);
    try t.expect(place(b, bottom, .{ .width = 9, .height = 4, .gap = 1, .policy = .fixed }) == null);
    const across = place(b, .{ .x = 3, .y = 6, .w = 3, .h = 3 }, .{
        .width = 9,
        .height = 5,
        .gap = 1,
        .alignment = .center,
        .policy = .around,
    }).?;
    try t.expectEqualDeep(Popup{ .area = .{ .x = 7, .y = 5, .w = 9, .h = 5 }, .side = .right }, across);
    const clipped = Rect{ .x = 0, .y = 3, .w = 11, .h = 2 };
    for ([_]Align{ .start, .center, .end }, [_]usize{ 2, 4, 7 }) |alignment, want| {
        const popup = place(b, clipped, .{ .width = 4, .height = 2, .alignment = alignment }).?;
        try t.expectEqual(want, popup.area.x);
        try t.expectEqual(5, popup.area.y);
    }
    try t.expect(place(b, b, .{ .width = 1, .height = 1, .policy = .around }) == null);
}

test "placement handles maximum dimensions on 32 and 64 bit targets" {
    const t = std.testing;
    const m = std.math.maxInt(usize);
    const b = Rect{ .x = 1, .y = 1, .w = m, .h = m };
    const a = Rect{ .x = 2, .y = m - 1, .w = 1, .h = m };
    const p = place(b, a, .{ .width = m, .height = m, .alignment = .center, .policy = .around }).?;
    try t.expectEqualDeep(Popup{ .side = .above, .area = .{ .x = 1, .y = 1, .w = m - 1, .h = m - 2 } }, p);
    try t.expect(place(b, a, .{ .width = 1, .height = 1, .gap = m, .policy = .around }) == null);
    try t.expect(place(b, .{ .x = m, .w = m, .h = m }, .{ .width = m, .height = m }) == null);
}

// Independent oracle for small viewports. Try every rectangle, including
// suboptimal positions, to check the maximum-area rule and tie order.
test "placement agrees with exhaustive search across nested viewports" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(0xfa950329);
    const rng = prng.random();
    for (0..2500) |_| {
        const b = Rect{ .x = 2, .y = 1, .w = rng.uintLessThan(usize, 9), .h = rng.uintLessThan(usize, 8) };
        const a = b.intersect(.{
            .x = rng.uintLessThan(usize, 11),
            .y = rng.uintLessThan(usize, 9),
            .w = rng.uintLessThan(usize, 6),
            .h = rng.uintLessThan(usize, 6),
        });
        const o = Options{
            .width = rng.uintLessThan(usize, 12),
            .height = rng.uintLessThan(usize, 9),
            .side = rng.enumValue(Side),
            .alignment = rng.enumValue(Align),
            .gap = rng.uintLessThan(usize, 3),
            .policy = rng.enumValue(Policy),
        };
        var best: usize = 0;
        var side: ?Side = null;
        var rank: u8 = 4;
        if (a.w != 0 and a.h != 0) {
            for (b.x..b.x + b.w) |x| for (b.y..b.y + b.h) |y| {
                for (1..1 + @min(o.width, b.x + b.w - x)) |w| for (1..1 + @min(o.height, b.y + b.h - y)) |h| {
                    const fits = [_]bool{ y >= a.y + a.h + o.gap, y + h + o.gap <= a.y, x >= a.x + a.w + o.gap, x + w + o.gap <= a.x };
                    for (fits, 0..) |ok, i| {
                        if (!ok) continue;
                        const s: Side = @enumFromInt(i);
                        const preference: u8 = if (s == o.side) 0 else if (i == @intFromEnum(o.side) ^ 1) 1 else @intCast(2 + i % 2);
                        if ((o.policy == .fixed and preference != 0) or (o.policy == .flip and preference > 1)) continue;
                        if (w * h > best or (w * h == best and preference < rank)) {
                            best = w * h;
                            side = s;
                            rank = preference;
                        }
                    }
                };
            };
        }
        if (place(b, a, o)) |p| {
            const r = p.area;
            try t.expectEqual(side.?, p.side);
            try t.expectEqual(best, r.w * r.h);
            try t.expectEqualDeep(r, b.intersect(r));
            try t.expect(r.w <= o.width and r.h <= o.height);
            try t.expect(switch (p.side) {
                .below => r.y == a.y + a.h + o.gap,
                .above => r.y + r.h + o.gap == a.y,
                .right => r.x == a.x + a.w + o.gap,
                .left => r.x + r.w + o.gap == a.x,
            });
        } else try t.expectEqual(0, best);
    }
}

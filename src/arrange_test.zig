const std = @import("std");
const t = std.testing;
const layout = @import("layout.zig");
const core = @import("core.zig");
const Rect = core.Rect;
const Spec = layout.TrackSpec;
const arrange = layout.arrange;

test "optional panes collapse before a required editor, with no empty gutters" {
    const tracks = [_]Spec{
        .{ .min = 12, .max = 16, .priority = 1 },
        .{ .min = 24 },
        .{ .min = 10, .max = 10, .priority = 2 },
    };
    const cases = [_]struct { usize, usize, [3]usize }{
        .{ 66, 2, .{ 16, 36, 10 } },
        .{ 46, 0, .{ 12, 24, 10 } },
        .{ 45, 2, .{ 0, 33, 10 } },
        .{ 35, 1, .{ 0, 24, 10 } },
        .{ 34, 0, .{ 0, 24, 10 } },
        .{ 33, 0, .{ 0, 33, 0 } },
        .{ 24, 0, .{ 0, 24, 0 } },
        .{ 23, 0, .{ 0, 0, 0 } },
        .{ 0, 0, .{ 0, 0, 0 } },
    };
    for (cases) |case| {
        const w, const gap, const sizes = case;
        const result = try arrange(.{ .x = 21, .y = 8, .w = w, .h = 3 }, .horizontal, 2, &tracks);
        try t.expectEqual(w >= 24, result.fits);
        try t.expectEqual(gap, result.gap);
        try t.expectEqual(if (result.fits) 0 else w, result.spare);
        try t.expectEqual(3, result.items().len);
        var x: usize = 21;
        var shown: usize = 0;
        for (result.items(), sizes, 0..) |rect, size, i| {
            if (size == 0) {
                try t.expectEqual(Rect{}, rect);
                continue;
            }
            try t.expectEqual(Rect{ .x = x, .y = 8, .w = size, .h = 3 }, rect);
            for (x..x + size) |col| try t.expectEqual(i, result.hit(col, 10));
            x += size;
            for (x..x + gap) |col| try t.expectEqual(null, result.hit(col, 10));
            x += gap;
            shown += 1;
        }
        try t.expectEqual(shown, result.shown);
        try t.expectEqual(null, result.hit(22, 7));
        try t.expectEqual(null, result.hit(21 + w, 9));
    }
}

test "skip an oversized optional pane, preserve tie order and redistribute up to caps" {
    const tracks = [_]Spec{
        .{ .min = 6, .max = 6, .priority = 2 },
        .{ .min = 12, .priority = 3 },
        .{ .min = 5, .priority = 2 },
        .{ .min = 1, .max = 2, .weight = 65535 },
    };
    const result = try arrange(.{ .w = 1, .h = 11 }, .vertical, 2, &tracks);
    try t.expectEqual(2, result.shown);
    try t.expectEqual(1, result.spare);
    try t.expectEqual(2, result.gap);
    try t.expectEqual(6, result.rects[0].h);
    try t.expectEqual(2, result.rects[3].h);
    try t.expectEqual(null, result.hit(0, 10));
    const on_edge = try arrange(.{ .x = 8191, .w = 1, .h = 8192 }, .vertical, 8192, &.{Spec.fixed(4)});
    try t.expectEqual(0, on_edge.gap);
    try t.expectEqual(8188, on_edge.spare);
    const hidden = try arrange(.{ .w = 3, .h = 4 }, .vertical, 0, tracks[0..3]);
    try t.expect(!hidden.fits);
    try t.expectEqual(4, hidden.spare);
}

test "layout rejects invalid sizes and counts even on an empty canvas" {
    const n = std.math.maxInt(usize);
    const too_many = [_]Spec{.{}} ** 65;
    try t.expectError(error.InvalidCount, arrange(.{}, .vertical, 1, &.{}));
    try t.expectError(error.InvalidCount, arrange(.{}, .vertical, 1, &too_many));
    try t.expectError(error.InvalidBounds, arrange(.{ .x = n }, .vertical, 1, &.{.{}}));
    try t.expectError(error.InvalidBounds, arrange(.{ .y = 8191, .h = 2 }, .vertical, 1, &.{.{}}));
    try t.expectError(error.InvalidGap, arrange(.{}, .vertical, n, &.{.{}}));
    try t.expectError(error.InvalidTrack, arrange(.{}, .vertical, 1, &.{.{ .min = n }}));
    try t.expectError(error.InvalidTrack, arrange(.{}, .vertical, 1, &.{.{ .max = n }}));
    try t.expectError(error.InvalidTrack, arrange(.{}, .vertical, 1, &.{.{ .min = 4, .max = 3, .priority = 255 }}));
    const empty = try arrange(.{ .w = 8192 }, .horizontal, 0, &.{.{}});
    try t.expect(!empty.fits);
    try t.expectEqual(8192, empty.spare);
}

// Deliberately allocate one cell at a time. This reference counts from
// each minimum and never divides, even for the heaviest possible weight.
fn award(specs: []const Spec, extras: []usize) bool {
    var index: ?usize = null;
    var best: u64 = 0;
    var cost: u64 = 1;
    for (specs, extras, 0..) |s, n, i| {
        if (s.max != 0 and n + @max(s.min, 1) >= s.max) continue;
        const weight: u64 = @max(1, s.weight);
        if (weight * cost <= best * (n + 1)) continue;
        best = weight;
        cost = n + 1;
        index = i;
    }
    extras[index orelse return false] += 1;
    return true;
}

test "weighted capped sizes match an independent per-cell allocator and never shrink at a fixed gap" {
    var prng = std.Random.DefaultPrng.init(7261);
    const rand = prng.random();
    for (0..750) |trial| {
        var specs: [64]Spec = undefined;
        const n = if (trial < 3) 64 else rand.intRangeAtMost(usize, 1, 14);
        var min: usize = 0;
        const gap = rand.intRangeAtMost(usize, 0, 2);
        for (specs[0..n]) |*s| {
            const base = rand.intRangeAtMost(usize, 0, 7);
            s.* = .{
                .min = base,
                .max = if (trial < 3 or rand.boolean()) 0 else @max(1, base) + rand.uintLessThan(usize, 21),
                .weight = switch (trial % 5) {
                    0 => 0,
                    1 => rand.int(u16),
                    2 => 65535,
                    else => rand.uintLessThan(u16, 9),
                },
            };
            min += @max(1, base);
        }
        const start = min + (n - 1) * gap;
        const stop = if (trial < 3) 8192 else start + 52;
        var extras = [_]usize{0} ** 64;
        var spare: usize = 0;
        for (start..stop + 1) |w| {
            if (w > start and !award(specs[0..n], extras[0..n])) spare += 1;
            if (trial < 3 and w < 8191) continue;
            const result = try arrange(.{ .w = w, .h = 1 }, .horizontal, gap, specs[0..n]);
            try t.expect(result.fits);
            try t.expectEqual(n, result.shown);
            try t.expectEqual(spare, result.spare);
            var x: usize = 0;
            for (result.items(), specs[0..n], 0..) |rect, s, i| {
                try t.expectEqual(@max(s.min, 1) + extras[i], rect.w);
                try t.expectEqual(x, rect.x);
                x += rect.w + gap;
            }
            try t.expectEqual(w, x - gap + spare);
        }
    }
}

test "mixed required and optional layouts transpose and preserve every admitted minimum" {
    var prng = std.Random.DefaultPrng.init(33225);
    const rand = prng.random();
    for (0..1500) |_| {
        var specs: [64]Spec = undefined;
        const n = rand.intRangeAtMost(usize, 1, specs.len);
        var required: usize = 0;
        for (specs[0..n]) |*s| {
            const min = rand.intRangeAtMost(usize, 1, 18);
            s.* = .{
                .min = min,
                .max = if (rand.boolean()) min + rand.intRangeAtMost(usize, 0, 32) else 0,
                .weight = rand.int(u16),
                .priority = rand.uintLessThan(u8, 5),
            };
            if (s.priority == 0) required += min;
        }
        const gap = rand.intRangeAtMost(usize, 0, 12);
        const len = rand.intRangeAtMost(usize, 0, 240);
        const a = try arrange(.{ .x = 7, .y = 39, .w = len, .h = 8 }, .horizontal, gap, specs[0..n]);
        const b = try arrange(.{ .x = 39, .y = 7, .w = 8, .h = len }, .vertical, gap, specs[0..n]);
        try t.expectEqual(a.fits, b.fits);
        try t.expectEqual(a.gap, b.gap);
        try t.expectEqual(a.spare, b.spare);
        try t.expect(a.gap <= gap);
        try t.expect(a.shown >= 2 or a.gap == 0);
        try t.expectEqual(a.fits, a.shown != 0);
        if (required != 0) try t.expectEqual(required <= len, a.fits);
        var end: usize = 7;
        var shown: usize = 0;
        for (a.items(), b.items(), specs[0..n]) |r, v, spec| {
            try t.expectEqual(Rect{ .x = r.y, .y = r.x, .w = r.h, .h = r.w }, v);
            if (r.w == 0) {
                try t.expect(!a.fits or spec.priority > 0);
                try t.expectEqual(Rect{}, r);
                continue;
            }
            if (shown != 0) end += a.gap;
            try t.expectEqual(end, r.x);
            try t.expect(r.w >= spec.min and (spec.max == 0 or r.w <= spec.max));
            try t.expectEqual(8, r.h);
            end += r.w;
            shown += 1;
        }
        try t.expectEqual(a.shown, shown);
        try t.expectEqual(7 + len, end + a.spare);
    }
}

test "flow retains source indices and shrinks line gaps before clipping" {
    const items = [_]layout.FlowItem{ .{ .width = 6 }, .{ .width = 5 }, .{ .width = 6 }, .{ .width = 10 } };
    const options = layout.FlowOptions{ .alignment = .center, .row_gap = 2 };
    var bounds = Rect{ .x = 2, .y = 3, .w = 30, .h = 5 };
    const wide = try layout.flow(bounds, options, &items);
    try t.expect(wide.lines == 1 and wide.shown == 4 and wide.height == 1 and wide.row_gap == 0);
    try t.expectEqual(22, wide.items()[3].x);
    bounds.w = 17;
    for (0..6) |height| {
        bounds.h = height;
        const result = try layout.flow(bounds, options, &items);
        try t.expectEqual(@min(2, height), result.lines);
        try t.expectEqual(2 * result.lines, result.shown);
        try t.expectEqual(@min(height, 4), result.height);
        try t.expectEqual(@min(height -| 2, 2), result.row_gap);
        if (height > 0) {
            try t.expectEqual(4, result.items()[0].x);
            try t.expectEqual(null, result.hit(10, 3));
            try t.expectEqual(1, result.hit(11, 3));
        }
        if (height > 1) {
            try t.expectEqual(2, result.hit(2, 4 + result.row_gap));
            try t.expectEqual(3, result.hit(18, 4 + result.row_gap));
        }
        for (result.items()[result.shown..]) |r| try t.expectEqual(Rect{}, r);
    }
}

test "flow handles maximum lines, oversize items and empty layouts" {
    const sizes = [_]layout.FlowItem{.{ .width = 8192 }} ** 64;
    const bounds = Rect{ .x = 8191, .w = 1, .h = 8192 };
    const tall = try layout.flow(bounds, .{ .gap = 8192, .row_gap = 8192 }, &sizes);
    try t.expect(tall.lines == 64 and tall.shown == 64 and tall.height == 8191 and tall.row_gap == 129);
    try t.expectEqual(63, tall.hit(8191, 8190));
    try t.expectEqual(null, tall.hit(8191, 8191));
    const hidden = try layout.flow(bounds, .{}, &.{ .{ .width = 0 }, .{ .width = 5, .height = 0 } });
    try t.expectEqual(layout.FlowResult{ .count = 2 }, hidden);
    const empty = try layout.flow(.{ .x = 8192, .h = 10 }, .{}, &sizes);
    try t.expectEqual(layout.FlowResult{ .count = 64 }, empty);
}

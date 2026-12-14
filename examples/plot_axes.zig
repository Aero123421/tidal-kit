//! Zoom by distance on the displayed scale. Keep half-open source row
//! ranges so an export never reconstructs records from rounded coordinates.
const std = @import("std");
const ui = @import("tidal");
const Data = @import("plot_data.zig");
const Spectrum = @import("plot_spectrum.zig");
const Scale = ui.Scale;
const math = std.math;
const Axes = @This();

pub const Range = ui.Series.Range;
pub const State = struct {
    rows: Range,
    x: Scale.Kind,
    y: Scale.Kind,
    solo: ?usize = null,

    pub fn len(s: State) usize {
        return s.rows.end - s.rows.first;
    }

    pub fn shows(s: State, i: usize) bool {
        return s.solo == null or s.solo == i;
    }
};

pub const Source = struct {
    xs: []const f64,
    ys: [Data.max_series][]const f64 = @splat(&.{}),
    names: [Data.max_series + 1][]const u8 = @splat(""),
    count: usize,
    spectrum: bool = false,

    pub fn file(t: *const Data) Source {
        return .{ .xs = t.xs, .ys = t.ys, .names = t.names, .count = t.count };
    }

    pub fn planck(s: *const Spectrum) Source {
        var out = Source{ .xs = &s.xs, .count = Spectrum.count, .spectrum = true };
        for (&s.ys, 0..) |*values, i| out.ys[i] = values;
        for (Spectrum.names, 0..) |name, i| out.names[i] = name;
        return out;
    }

    pub fn full(s: Source) Range {
        return .{ .first = 0, .end = s.xs.len };
    }

    pub fn at(s: Source, i: usize, state: State) []const f64 {
        return s.ys[i][state.rows.first..state.rows.end];
    }

    /// The parser validates all x coordinates once when loading the file.
    pub fn series(s: Source, rows: Range) ui.Series {
        return .{ .xs = s.xs[rows.first..rows.end] };
    }
};

/// Keep a lone point visible even at the extremes of binary64.
fn scale(kind: Scale.Kind, min: f64, max: f64) Scale {
    if (min != max) return Scale.init(kind, min, max, 0, 1).?;
    if (min == 0) return Scale.init(.linear, -1, 1, 0, 1).?;
    const delta = @max(@abs(min) * 0.1, math.floatTrueMin(f64));
    var left = min - delta;
    var right = max + delta;
    if (!math.isFinite(left) or (kind == .log and left <= 0)) left = min;
    if (!math.isFinite(right)) right = max;
    return Scale.init(kind, left, right, 0, 1).?;
}

fn horizontal(src: Source, s: State) Scale {
    return scale(s.x, src.xs[s.rows.first], src.xs[s.rows.end - 1]);
}

x: Scale,
y: ?Scale,

pub fn fit(src: Source, state: State) Axes {
    const x = horizontal(src, state);
    if (src.spectrum and state.y == .linear) return .{ .x = x, .y = scale(.linear, 0, 100) };
    var low = math.inf(f64);
    var high = -math.inf(f64);
    for (0..src.count) |i| {
        if (!state.shows(i)) continue;
        for (src.at(i, state)) |v| {
            if (!math.isFinite(v) or (state.y == .log and v <= 0)) continue;
            low = @min(low, v);
            high = @max(high, v);
        }
    }
    return .{ .x = x, .y = if (high >= low) scale(state.y, low, high) else null };
}

/// Remap the normalized interval to the local dot or pixel centers.
pub fn project(a: Axes, left: f64, right: f64, top: f64, bottom: f64) Axes {
    var axes = a;
    axes.x.range_start = left;
    axes.x.range_end = right;
    if (axes.y) |*y| {
        y.range_start = bottom;
        y.range_end = top;
    }
    return axes;
}

pub fn pick(a: Axes, src: Source, state: State, pixel: f64) usize {
    const local = src.series(state.rows).nearest(a.x, math.clamp(pixel, a.x.range_start, a.x.range_end));
    return state.rows.first + (local orelse 0);
}

pub fn span(src: Source, anchor: usize, head: usize, kind: Scale.Kind) Range {
    const first = @min(anchor, head);
    const last = @max(anchor, head);
    const a = src.xs[first];
    const b = src.xs[last];
    if (a == b) return .{ .first = first, .end = last + 1 };
    return src.series(src.full()).window(scale(kind, a, b)).?;
}

pub fn zoom(src: Source, state: State, anchor: usize, inward: bool) Range {
    const rows = state.rows;
    if (inward and state.len() <= 2) return rows;
    if (!inward and std.meta.eql(rows, src.full())) return rows;
    const xs = src.xs;
    const all = scale(state.x, xs[0], xs[xs.len - 1]);
    const lo = all.project(xs[rows.first]).?;
    const hi = all.project(xs[rows.end - 1]).?;
    const center = all.project(xs[anchor]).?;
    const factor: f64 = if (inward) 0.5 else 2;
    const left = all.invert(@max(0, center - (center - lo) * factor)).?;
    const right = all.invert(@min(1, center + (hi - center) * factor)).?;
    if (left < right) {
        const candidate = src.series(src.full()).window(scale(state.x, left, right)).?;
        var next = Range{ .first = @min(candidate.first, anchor), .end = @max(candidate.end, anchor + 1) };
        // Never shrink on a zoom out when a log round trip moves a boundary.
        if (!inward) {
            next.first = @min(next.first, rows.first);
            next.end = @max(next.end, rows.end);
        } else {
            next.first = @max(next.first, rows.first);
            next.end = @min(next.end, rows.end);
        }
        if (!std.meta.eql(next, rows) and next.end - next.first >= 2) return next;
    }
    // A zoom can land between sparse samples, or on equal timestamps.
    // Always make progress, pinning the cursor when all points coincide.
    const width = if (inward) @max(2, (state.len() + 1) / 2) else @min(xs.len, state.len() * 2);
    const lower = if (inward) rows.first else rows.end -| width;
    const upper = if (inward) rows.end - width else @min(rows.first, xs.len - width);
    const start = math.clamp(anchor -| (width / 2), lower, upper);
    return .{ .first = start, .end = start + width };
}

test "constant axes survive extreme floating-point inputs" {
    for ([_]f64{ -math.floatMax(f64), -math.floatTrueMin(f64), 0, math.floatTrueMin(f64), math.floatMax(f64) }) |v| {
        try std.testing.expect(scale(.linear, v, v).project(v) != null);
        if (v > 0) try std.testing.expect(scale(.log, v, v).project(v) != null);
    }
}

test "zoom preserves its anchor and makes progress for repeated, sparse and extreme timestamps" {
    for ([_][]const f64{
        &.{ 1, 1, 1, 1, 1, 1, 1 },
        &.{ 1, 4, 4, 4, 1e12, 1e125, 1e308 },
        &.{ math.floatTrueMin(f64), 1e-300, 1, 2, 2.1, 2.2, math.floatMax(f64) },
    }) |xs| {
        const s = Source{ .xs = xs, .count = 0 };
        for ([_]Scale.Kind{ .linear, .log }) |kind| {
            for (0..xs.len) |cursor| {
                var state = State{ .rows = s.full(), .x = kind, .y = .linear };
                for ([_]bool{ true, false }) |inward| {
                    while (if (inward) state.len() > 2 else state.len() < xs.len) {
                        const old = state.len();
                        state.rows = zoom(s, state, cursor, inward);
                        try std.testing.expect(state.rows.first <= cursor and cursor < state.rows.end);
                        try std.testing.expect(state.rows.end <= xs.len);
                        try std.testing.expect(if (inward) state.len() < old else state.len() > old);
                    }
                }
            }
        }
    }
}

//! Display contrast and perceptual color scales for 0xRRGGBB colors.
const std = @import("std");
const render = @import("renderer.zig");

/// Ratio of relative luminance from 1 (identical) to 21 (black on
/// white). Indexed mode uses the renderer's standard xterm mapping.
/// Monochrome leaves both colors to the terminal, so returns null.
pub fn contrastRatio(a: u32, b: u32, mode: render.Mode) ?f64 {
    if (mode == .mono) return null;
    return ratio(luminance(a, mode), luminance(b, mode));
}

/// Choose the original foreground with higher rendered contrast against bg.
/// Ties and monochrome return dark. Neither input is guaranteed to pass a
/// particular threshold. Use contrastRatio to check if needed.
pub fn ink(bg: u32, dark: u32, light: u32, mode: render.Mode) u32 {
    if (mode == .mono) return dark;
    const y = luminance(bg, mode);
    return if (ratio(y, luminance(light, mode)) > ratio(y, luminance(dark, mode))) light else dark;
}

fn ratio(x: f64, y: f64) f64 {
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

fn luminance(rgb: u32, mode: render.Mode) f64 {
    const c = if (mode == .indexed) render.indexedColor(rgb).color else rgb;
    return 0.2126 * linear[(c >> 16) & 255] +
        0.7152 * linear[(c >> 8) & 255] +
        0.0722 * linear[c & 255];
}

// Evaluate the sRGB transfer function at byte centers and rounding
// boundaries once. A contrast-only build needs just the first 2 KiB.
const linear = table(256, 0);
const boundaries = table(255, 0.5);

fn table(comptime n: usize, offset: f64) [n]f64 {
    @setEvalBranchQuota(100_000);
    var result: [n]f64 = undefined;
    for (&result, 0..) |*entry, i| {
        const x = (@as(f64, @floatFromInt(i)) + offset) / 255;
        entry.* = if (x <= 0.04045) x / 12.92 else std.math.pow(f64, (x + 0.055) / 1.055, 2.4);
    }
    return result;
}

// Eight comparisons round to the nearest sRGB byte and clip the gamut.
fn encode(x: f64) u32 {
    var byte: u32 = 0;
    inline for (.{ 128, 64, 32, 16, 8, 4, 2, 1 }) |bit| {
        if (x >= boundaries[byte + bit - 1]) byte += bit;
    }
    return byte;
}

/// Prepare a reusable sRGB palette from OKLab stops. The two slices
/// must be disjoint. One output entry takes the first stop. Empty stops
/// produce black. Two or more entries include both endpoints.
pub fn scale(stops: []const u32, out: []u32) void {
    const steps: f32 = @floatFromInt(@max(1, out.len -| 1));
    for (out, 0..) |*c, i| c.* = ramp(stops, @as(f32, @floatFromInt(i)) / steps);
}

/// Interpolate evenly spaced stops in OKLab and clip to sRGB. Empty scales
/// return black. NaN and t <= 0 take the first stop, t >= 1 the last.
/// Only the low 24 bits of each color are used.
pub fn ramp(stops: []const u32, t: f32) u32 {
    if (stops.len == 0) return 0;
    if (stops.len == 1 or !(t > 0)) return stops[0] & 0xffffff;
    if (t >= 1) return stops[stops.len - 1] & 0xffffff;

    const last: f64 = @floatFromInt(stops.len - 1);
    const pos = t * last;
    // Recognize exact stop positions even when i / last rounded to f32.
    const nearest = @round(pos);
    if (t == @as(f32, @floatCast(nearest / last))) return stops[@intFromFloat(nearest)] & 0xffffff;
    const i: usize = @intFromFloat(pos);
    const a = stops[i] & 0xffffff;
    const b = stops[i + 1] & 0xffffff;
    if (a == b) return a;
    const fraction = pos - @floor(pos);
    const start = roots(a);
    const end = roots(b);
    const l = interpolate(start[0], end[0], fraction);
    const m = interpolate(start[1], end[1], fraction);
    const s = interpolate(start[2], end[2], fraction);
    const r = encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s);
    const g = encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s);
    const blue = encode(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
    return (r << 16) | (g << 8) | blue;
}

// Björn Ottosson's OKLab matrices (https://bottosson.github.io/posts/oklab/).
// The final transform from cube-root LMS to OKLab is linear, so it and
// its inverse cancel when interpolating along a straight line.
fn roots(rgb: u32) [3]f64 {
    const r = linear[rgb >> 16];
    const g = linear[(rgb >> 8) & 255];
    const b = linear[rgb & 255];
    return .{
        std.math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b),
        std.math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b),
        std.math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b),
    };
}

fn interpolate(a: f64, b: f64, t: f64) f64 {
    const x = a + (b - a) * t;
    return x * x * x;
}

test "WCAG luminance, transfer curve and palette-dependent foreground" {
    const t = std.testing;
    try t.expectApproxEqAbs(@as(f64, 9.78655899725774), contrastRatio(0x123456, 0xfedcba, .rgb).?, 1e-12);
    try t.expectApproxEqAbs(@as(f64, 17.062860003954967), contrastRatio(0xeeeeee, 0x0a0b00, .rgb).?, 1e-12);
    try t.expectEqual(21, contrastRatio(0xff000000, 0xffffff, .rgb).?);
    try t.expectEqual(null, contrastRatio(0, 0xffffff, .mono));
    try t.expectEqual(0xffffff, ink(0x757575, 0, 0xffffff, .rgb));
    try t.expectEqual(0, ink(0x757575, 0, 0xffffff, .indexed));
    try t.expectEqual(0x111111, ink(0xffffff, 0x111111, 0x121212, .indexed));
    try t.expectEqual(0, ink(0, 0, 0xffffff, .mono));
}

test "sRGB lookup agrees with runtime transfer and rounds every byte" {
    for (linear, 0..) |v, i| {
        const x = @as(f64, @floatFromInt(i)) / 255;
        const expected = if (x <= 0.04045) x / 12.92 else std.math.pow(f64, (x + 0.055) / 1.055, 2.4);
        // Comptime and runtime powers can differ in the last few bits.
        try std.testing.expectApproxEqAbs(expected, v, 1e-15);
        try std.testing.expectEqual(i, encode(v));
    }
}

test "OKLab reference samples via XYZ D65 including out-of-gamut primaries" {
    const t = std.testing;
    try t.expectEqual(0x636363, ramp(&.{ 0, 0xffffff }, 0.5));
    try t.expectEqual(0x8c53a2, ramp(&.{ 0xff0000, 0x0000ff }, 0.5));
    try t.expectEqual(0x00aabf, ramp(&.{ 0x0000ff, 0x00ff00 }, 0.5));
    try t.expectEqual(0xd0a800, ramp(&.{ 0xff0000, 0x00ff00 }, 0.5));
    try t.expectEqual(0x4a5c70, ramp(&.{ 0x123456, 0xfedcba }, 0.25));
    try t.expectEqual(0x07080d, ramp(&.{ 0x050b01, 0x0b031a }, 0.5));
    try t.expectEqual(0xc6496d, ramp(&.{ 0, 0xff0000, 0x0000ff }, 0.625));
}

test "empty, single, repeated, exact and clamped stops" {
    const t = std.testing;
    const stops = [_]u32{ 0xff123456, 0xabcdef, 0x112233, 0x448899 };
    try t.expectEqual(0, ramp(&.{}, 0.5));
    try t.expectEqual(0x123456, ramp(stops[0..1], 0.5));
    try t.expectEqual(0x123456, ramp(&.{ 0x123456, 0x123456 }, 0.5));
    try t.expectEqual(0x123456, ramp(&stops, std.math.nan(f32)));
    try t.expectEqual(0x123456, ramp(&stops, -std.math.inf(f32)));
    try t.expectEqual(0x448899, ramp(&stops, std.math.inf(f32)));
    for (stops, 0..) |rgb, i| {
        try t.expectEqual(rgb & 0xffffff, ramp(&stops, @as(f32, @floatFromInt(i)) / 3));
    }
}

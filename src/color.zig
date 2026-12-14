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

// Cache the byte at each lower bin edge. The largest sRGB slope is
// 12.92 * 255, so a bin crosses at most one rounding boundary. The
// final comparison keeps every transition exact, including ties.
const bins = blk: {
    @setEvalBranchQuota(50_000);
    var entries: [4096]u8 = undefined;
    var byte: usize = 0;
    for (&entries, 0..) |*entry, i| {
        const x = @as(f64, @floatFromInt(i)) / entries.len;
        if (byte < boundaries.len and x >= boundaries[byte]) byte += 1;
        entry.* = @intCast(byte);
    }
    break :blk entries;
};

fn encode(x: f64) u32 {
    if (!(x >= boundaries[0])) return 0;
    if (x >= boundaries[254]) return 255;
    const byte: u32 = bins[@intFromFloat(x * bins.len)];
    return byte + @as(u32, @intFromBool(x >= boundaries[byte]));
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
    return RampStop.init(a).mix(RampStop.init(b), fraction);
}

/// Cache the nonlinear part of OKLab conversion once per source color.
/// Useful when a color scale is sampled many times between updates.
pub const RampStop = struct {
    rgb: u32,
    values: Triple,

    pub fn init(rgb: u32) RampStop {
        const c = rgb & 0xffffff;
        return .{ .rgb = c, .values = roots(c) };
    }

    pub fn mix(a: RampStop, b: RampStop, fraction: f64) u32 {
        if (!(fraction > 0) or a.rgb == b.rgb) return a.rgb;
        if (fraction >= 1) return b.rgb;
        return packRgb(linearRgb(
            interpolate(a.values[0], b.values[0], fraction),
            interpolate(a.values[1], b.values[1], fraction),
            interpolate(a.values[2], b.values[2], fraction),
        ));
    }
};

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

const Triple = [3]f64;

inline fn linearRgb(l: f64, m: f64, s: f64) Triple {
    return .{
        4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
    };
}

inline fn packRgb(rgb: Triple) u32 {
    return (encode(rgb[0]) << 16) | (encode(rgb[1]) << 8) | encode(rgb[2]);
}

inline fn cube(x: f64) f64 {
    return x * x * x;
}

inline fn finite(x: f64) f64 {
    return if (std.math.isFinite(x)) x else 0;
}

// Inverse of the neutral-preserving transform in fromRgb. At fixed
// lightness these are the changes in cube-root LMS per unit chroma.
inline fn direction(a: f64, b: f64) Triple {
    return .{
        0.3963377920102026 * a + 0.2158037579618179 * b,
        -0.1055613413860858 * a - 0.0638541742045684 * b,
        -0.0894841763236727 * a - 1.2914855343730300 * b,
    };
}

inline fn at(l: f64, d: Triple, c: f64) Triple {
    return linearRgb(cube(l + c * d[0]), cube(l + c * d[1]), cube(l + c * d[2]));
}

/// Cartesian OKLab to packed sRGB, clipping individual channels. Use for
/// known in-gamut colors or fast rasterization. For hue-preserving mapping
/// use Oklch.toRgb. Nonfinite components become zero. L is clamped to [0,1].
pub fn oklab(l: f64, a: f64, b: f64) u32 {
    return packRgb(at(std.math.clamp(finite(l), 0, 1), direction(finite(a), finite(b)), 1));
}

/// Cylindrical OKLab. Lightness l is in [0,1], chroma c is nonnegative
/// in OKLab units, and hue h is in degrees (zero along the positive a axis).
pub const Oklch = struct {
    l: f64,
    c: f64,
    h: f64,

    /// Convert the low 24 bits from sRGB. Hue is in [0,360). Grays have
    /// exactly zero chroma and hue, including black and white.
    pub fn fromRgb(rgb: u32) Oklch {
        const color = rgb & 0xffffff;
        if (color == (color & 255) * 0x010101)
            return .{ .l = std.math.cbrt(linear[color & 255]), .c = 0, .h = 0 };
        const p, const q, const s = roots(color);
        // Write the rounded OKLab rows as differences from q to enforce
        // row sums of 1, 0 and 0. This removes residual chroma near gray.
        const u = p - q;
        const v = s - q;
        const a = 1.9779984951 * u + 0.4505937099 * v;
        const b = 0.0259040371 * u - 0.8086757660 * v;
        const angle = std.math.atan2(b, a) * (180.0 / std.math.pi);
        return .{
            .l = q + 0.2104542553 * u - 0.0040720468 * v,
            .c = @sqrt(a * a + b * b),
            .h = if (angle < 0) angle + 360 else angle,
        };
    }

    fn ray(h: f64) Triple {
        const angle = @mod(finite(h), 360.0) * (std.math.pi / 180.0);
        return direction(@cos(angle), @sin(angle));
    }

    /// Test the linear sRGB channels, including the outer blue lobe.
    /// Allow for rounding in the conversion matrices. Nonfinite components
    /// and invalid lightness or chroma fail.
    pub fn inGamut(self: Oklch) bool {
        if (!std.math.isFinite(self.h) or !(self.l >= 0 and self.l <= 1 and self.c >= 0)) return false;
        if (self.c == 0) return true;
        if (self.l == 0 or self.l == 1 or self.c > 2 * self.l) return false;
        return fits(at(1, ray(self.h), self.c / self.l), cube(self.l));
    }

    /// Map to packed sRGB by reducing chroma only as far as needed at
    /// fixed lightness and hue. Nonfinite components become zero. Clamp
    /// lightness to [0,1] and negative chroma to zero. Hue wraps.
    pub fn toRgb(self: Oklch) u32 {
        const l = std.math.clamp(finite(self.l), 0, 1);
        if (l == 0) return 0;
        if (l == 1) return 0xffffff;
        const c = finite(self.c);
        if (c <= 0) return encode(cube(l)) * 0x010101;
        const d = ray(self.h);
        const t = @min(2 * l, c) / l;
        if (fits(at(1, d, t), cube(l))) return packRgb(at(l, d, c));
        return packRgb(at(l, d, l * boundary(l, d, t, .inward)));
    }

    /// End of the contiguous sRGB interval starting at neutral. Near blue
    /// a ray can leave and re-enter the gamut. Use inGamut for arbitrary
    /// colors. Returns zero outside 0 < l < 1. Nonfinite hue means zero.
    pub fn maxChroma(l: f64, h: f64) f64 {
        if (!(l > 0 and l < 1)) return 0;
        return l * boundary(l, ray(h), 2, .outward);
    }
};

// Parameterize a ray by t = C/L. For nonnegative RGB, the cube-root LMS
// ratios p/q and s/q lie between their extrema at the three primaries:
// [0.78, 1.25] and [0.74, 1.81]. Substituting into fromRgb gives L > 0.94q,
// |a| < 0.86q, |b| < 0.67q away from black, so t = 2 is safely outside.
// Compare after removing L^3 so the tolerance for the rounded RGB matrices
// never admits a negative primary just because a color is dark.
fn fits(rgb: Triple, l3: f64) bool {
    for (rgb) |v| if (v < -2e-9 or v * l3 > 1 + 2e-9) return false;
    return true;
}

const Search = enum { outward, inward };

// Each linear RGB channel divided by L^3 is 1 + 3p*t + 3q*t^2 + r*t^3.
// A plain bisection can jump across a narrow out-of-gamut interval. Use
// stationary points to bracket the first crossing in the search direction.
const Channel = struct {
    p: f64,
    q: f64,
    r: f64,

    fn side(self: Channel, t: f64, l3: f64) i8 {
        const v = 1 + t * (3 * self.p + t * (3 * self.q + t * self.r));
        return if (v < 0) -1 else if (v * l3 > 1) 1 else 0;
    }

    fn limit(self: Channel, end: f64, l3: f64, comptime search: Search) f64 {
        const side_end = self.side(end, l3);
        if (search == .inward and side_end == 0) return end;
        var lo: f64 = 0;
        var hi = end;
        const delta = self.q * self.q - self.p * self.r;
        if (delta > 0) {
            const u = -self.q - std.math.copysign(@sqrt(delta), self.q);
            for ([_]f64{ if (self.r == 0) 0 else u / self.r, self.p / u }) |turn| {
                if (turn <= 0 or turn >= end) continue;
                const side_turn = self.side(turn, l3);
                if (search == .outward) {
                    if (side_turn != 0) hi = @min(hi, turn);
                } else if (side_turn != side_end) lo = @max(lo, turn);
            }
        }
        if (search == .outward and hi == end and side_end == 0) return end;
        for (0..40) |_| {
            const mid = (lo + hi) * 0.5;
            const side_mid = self.side(mid, l3);
            const outside = if (search == .outward) side_mid != 0 else side_mid == side_end;
            if (outside) hi = mid else lo = mid;
        }
        return lo;
    }
};

fn boundary(l: f64, d: Triple, end: f64, comptime search: Search) f64 {
    const p = linearRgb(d[0], d[1], d[2]);
    const q = linearRgb(d[0] * d[0], d[1] * d[1], d[2] * d[2]);
    const r = linearRgb(cube(d[0]), cube(d[1]), cube(d[2]));
    var t = end;
    // Reducing chroma may push an earlier channel through another boundary.
    // Each change crosses at least one root of six cubic constraints.
    for (0..18) |_| {
        const previous = t;
        for (p, q, r) |a, b, c| {
            const channel = Channel{ .p = a, .q = b, .r = c };
            t = channel.limit(t, cube(l), search);
        }
        if (search == .outward or previous == t) break;
    }
    return t;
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

test "sRGB conversion rounds both sides of every half-byte and bin boundary" {
    const t = std.testing;
    try t.expectEqual(0, encode(std.math.nan(f64)));
    try t.expectEqual(0, encode(-std.math.inf(f64)));
    try t.expectEqual(255, encode(std.math.inf(f64)));
    for (boundaries, 0..) |value, i| {
        try t.expectEqual(i, encode(std.math.nextAfter(f64, value, 0)));
        try t.expectEqual(i + 1, encode(value));
        try t.expectEqual(i + 1, encode(std.math.nextAfter(f64, value, 1)));
    }
    for (bins, 0..) |byte, i| {
        const start = @as(f64, @floatFromInt(i)) / bins.len;
        try t.expectEqual(byte, encode(start));
        if (i > 0) try t.expect(encode(std.math.nextAfter(f64, start, 0)) <= byte);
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

test "OKLCH matches published OKLab primaries and preserves sRGB edges" {
    const t = std.testing;
    const primaries = [_]Oklch{
        .{ .l = 0.62795536, .c = 0.25768331, .h = 29.233885 },
        .{ .l = 0.86643961, .c = 0.29482724, .h = 142.495339 },
        .{ .l = 0.45201372, .c = 0.31321437, .h = 264.052021 },
    };
    for (primaries, [_]u32{ 0xff0000, 0x00ff00, 0x0000ff }) |ref, rgb| {
        const x = Oklch.fromRgb(rgb);
        try t.expectApproxEqAbs(ref.l, x.l, 1e-7);
        try t.expectApproxEqAbs(ref.c, x.c, 1e-7);
        try t.expectApproxEqAbs(ref.h, x.h, 1e-5);
        const angle = x.h * (std.math.pi / 180.0);
        try t.expectEqual(rgb, oklab(x.l, x.c * @cos(angle), x.c * @sin(angle)));
    }
    for (0..256) |i| {
        const rgb = @as(u32, @intCast(i)) * 0x010101;
        const gray = Oklch.fromRgb(rgb);
        try t.expect(gray.c == 0 and gray.h == 0 and gray.inGamut());
        try t.expectEqual(rgb, gray.toRgb());
        try t.expectEqual(rgb, oklab(gray.l, 0, 0));
    }
    const bytes = [_]u32{ 0, 1, 2, 127, 128, 253, 254, 255 };
    for (bytes) |r| {
        for (bytes) |g| {
            for (bytes) |b| {
                const rgb = (r << 16) | (g << 8) | b;
                const x = Oklch.fromRgb(0xaa000000 | rgb);
                try t.expect(x.inGamut() and x.h >= 0 and x.h < 360);
                try t.expectEqual(rgb, x.toRgb());
            }
        }
    }
}

test "OKLCH radial limits bracket the sRGB edge from near black to near white" {
    const t = std.testing;
    for ([_]f64{ 0.000001, 0.2, 0.6, 0.9, 0.999999 }) |l| {
        for (0..360) |i| {
            const h: f64 = @floatFromInt(i);
            var x = Oklch{ .l = l, .h = h, .c = Oklch.maxChroma(l, h) };
            try t.expect(x.c > 0 and x.inGamut());
            x.c += l * 1e-6;
            try t.expect(!x.inGamut());
        }
    }
    try t.expectApproxEqAbs(@as(f64, 0.12261436), Oklch.maxChroma(0.6, 90), 1e-7);
    // The Cartesian helper just clips the channels of the same yellow.
    try t.expectEqual(0xae7500, oklab(0.6, 0, 0.2));
    for ([_]f64{ -630, 90, 450, 1170 }) |h| {
        const x = Oklch{ .l = 0.6, .h = h, .c = 0.2 };
        try t.expectEqual(0x9d7c00, x.toRgb());
    }
}

test "OKLCH gap and outer lobe on the blue ray" {
    const t = std.testing;
    var x = Oklch.fromRgb(0x0000ff);
    try t.expectApproxEqAbs(@as(f64, 0.26559161), Oklch.maxChroma(x.l, x.h), 1e-7);
    x.c = 0.28;
    try t.expect(!x.inGamut());
    try t.expectEqual(0x0031e5, x.toRgb());
    x.c = 0.33;
    try t.expect(!x.inGamut());
    try t.expectEqual(0x0000ff, x.toRgb());
}

test "OKLCH handles extremes and invalid components deterministically" {
    const t = std.testing;
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    for ([_]f64{ -1, 0, 1, 2, nan, inf }) |l| {
        const x = Oklch{ .l = l, .c = 0.1, .h = 120 };
        try t.expectEqual(0, Oklch.maxChroma(l, x.h));
        try t.expect(!x.inGamut());
        try t.expectEqual(if (std.math.isFinite(l) and l >= 1) @as(u32, 0xffffff) else 0, x.toRgb());
    }
    for ([_]f64{ -1, -inf, inf, nan }) |c| {
        const x = Oklch{ .l = 0.5, .c = c, .h = 90 };
        try t.expect(!x.inGamut());
        try t.expectEqual(0x636363, x.toRgb());
    }
    const x = Oklch{ .l = 0.6, .c = std.math.floatMax(f64), .h = nan };
    try t.expect(!x.inGamut());
    try t.expectEqual(0xe6007a, x.toRgb());
    try t.expectEqual(0x636363, oklab(0.5, nan, inf));
}

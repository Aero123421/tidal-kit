//! Blackbody spectral radiance per unit wavelength in vacuum. Each ideal
//! emitter has its own 100% reference. Curves compare shapes, not power.
const std = @import("std");
const Spectrum = @This();

pub const count = 3;
pub const temperatures = [_]u16{ 2856, 5772, 9000 };
pub const names = [_][]const u8{ "Wavelength (nm)", "2856 K", "5772 K", "9000 K" };
const first_nm = 180;
pub const length = 2400 - first_nm + 1;

xs: [length]f64,
ys: [count][length]f64,

// SI defining constants (BIPM, SI Brochure, 9th ed.). Convert hc/k from
// metre kelvins to nanometre kelvins before evaluating the wavelength law.
const h = 6.62607015e-34; // J s
const c = 299792458; // m/s
const k = 1.380649e-23; // J/K
const c2_nm: f64 = h * c / k * 1e9;
const root: f64 = 4.965114231744276; // positive root of u = 5(1 - exp(-u))

/// Wien peak in nanometres for a temperature in kelvins. At zero kelvin
/// the limiting wavelength is infinite and there is no emitted spectrum.
pub fn peak(temperature: u16) f64 {
    if (temperature == 0) return std.math.inf(f64);
    return (c2_nm / root) / @as(f64, @floatFromInt(temperature));
}

// Planck's Bλ ∝ λ⁻⁵ / (exp(hc/λkT) - 1). Divide by Bλ at the analytical
// peak so the constant prefactor cancels. No sampled maximum or interpolation.
fn relative(nm: f64, peak_nm: f64) f64 {
    const ratio = peak_nm / nm;
    const square = ratio * ratio;
    return 100 * square * square * ratio * (@exp(root) - 1) / (@exp(root * ratio) - 1);
}

pub fn init() Spectrum {
    var s: Spectrum = undefined;
    for (&s.xs, first_nm..) |*x, nm| x.* = @floatFromInt(nm);
    for (&s.ys, temperatures) |*ys, temperature| {
        const peak_nm = peak(temperature);
        for (ys, s.xs) |*y, nm| y.* = relative(nm, peak_nm);
    }
    return s;
}

fn lobe(nm: f64, center: f64, left: f64, right: f64) f64 {
    const x = (nm - center) * (if (nm < center) left else right);
    return @exp(-0.5 * x * x);
}

fn srgb(linear: f64) u32 {
    const x = std.math.clamp(linear, 0, 1);
    const encoded = if (x <= 0.0031308) 12.92 * x else 1.055 * std.math.pow(f64, x, 1.0 / 2.4) - 0.055;
    return @intFromFloat(@round(255 * encoded));
}

/// Illustrative ribbon color (0xRRGGBB), independent of the radiance data.
/// Use the multi-lobe CIE 1931 2° fit from Wyman, Sloan & Shirley (2013),
/// "Simple Analytic Approximations to the CIE XYZ Color Matching Functions".
/// Hold the hue at either end where normalizing tiny XYZ tails is unreliable.
pub fn visible(nm: f64) ?u32 {
    if (!(nm >= 380 and nm <= 780)) return null;
    const w = std.math.clamp(nm, 410, 650);
    const x = 0.362 * lobe(w, 442, 0.0624, 0.0374) +
        1.056 * lobe(w, 599.8, 0.0264, 0.0323) -
        0.065 * lobe(w, 501.1, 0.0490, 0.0382);
    const y = 0.821 * lobe(w, 568.8, 0.0213, 0.0247) +
        0.286 * lobe(w, 530.9, 0.0613, 0.0322);
    const z = 1.217 * lobe(w, 437, 0.0845, 0.0278) +
        0.681 * lobe(w, 459, 0.0385, 0.0725);

    // XYZ to linear sRGB (D65). Normalize by the strongest channel and
    // clip negative channels. Fade the ends for display, not photometry.
    const r = 3.2406 * x - 1.5372 * y - 0.4986 * z;
    const g = -0.9689 * x + 1.8758 * y + 0.0415 * z;
    const b = 0.0557 * x - 0.2040 * y + 1.0570 * z;
    const edge = @min(1, (nm - 380) / 50, (780 - nm) / 170);
    const scale = (0.1 + 0.9 * edge * edge * (3 - 2 * edge)) / @max(r, g, b);
    return (srgb(r * scale) << 16) | (srgb(g * scale) << 8) | srgb(b * scale);
}

const t = std.testing;

test "wavelength law uses nanometres and the continuous maximum of each curve" {
    const s = init();
    try t.expectEqual(2221, s.xs.len);
    for (s.xs, 180..) |x, nm| try t.expectEqual(@as(f64, @floatFromInt(nm)), x);
    // Independently evaluated with 36-digit decimal arithmetic for
    // wavelength in metres. Include the deep UV and infrared tails.
    const peaks = [_]f64{ 1014.626034728702, 502.03949327532444, 321.9746616872414 };
    const samples = [_][3]f64{
        .{ 0.00005671132978034616, 20.61858828971728, 26.84942044372597 },
        .{ 2.32484221301288, 99.9959959442433, 3.123039819993016 },
        .{ 36.22186830644799, 67.1585717740035, 0.6533596399206165 },
    };
    for (s.ys, temperatures, peaks, samples) |ys, temp, expected, values| {
        try t.expectApproxEqAbs(expected, peak(temp), 1e-10);
        try t.expectApproxEqAbs(100, relative(expected, peak(temp)), 1e-10);
        for ([_]usize{ 180, 500, 2400 }, values) |nm, value|
            try t.expectApproxEqRel(value, ys[nm - 180], 1e-12);
        const imax = @as(usize, @intFromFloat(@round(expected))) - 180;
        try t.expect(ys[imax] > 99.999);
        for (ys, 0..) |v, i| {
            try t.expect(v > 0 and v < 100);
            if (i != 0) try t.expect(if (i <= imax) v > ys[i - 1] else v < ys[i - 1]);
        }
    }
    try t.expect(std.math.isInf(peak(0)));
    try t.expectApproxEqAbs(2_897_771.9551851727, peak(1), 1e-8);
}

test "ribbon is bounded, fades to violet and red, and rejects nonfinite wavelengths" {
    for ([_]f64{ -std.math.inf(f64), -1, 379.999, 780.001, std.math.floatMax(f64), std.math.inf(f64), std.math.nan(f64) }) |nm|
        try t.expect(visible(nm) == null);
    for (380..781) |nm| {
        const rgb = visible(@floatFromInt(nm)).?;
        try t.expect(rgb > 0 and rgb <= 0xffffff);
    }
    const violet = visible(380).?;
    try t.expect(violet >> 16 != 0 and violet & 255 > violet >> 16);
    try t.expect(violet & 255 < visible(430).? & 255);
    try t.expectEqual(0x0000ff, visible(460).?);
    try t.expectEqual(0x00ff00, visible(535).?);
    try t.expectEqual(0xff0000, visible(610).?);
    try t.expect(visible(780).? < visible(650).? and visible(780).? & 0xffff == 0);
}

//! Keep the requested RGB values separate from corrected theme colors.
//! At white, black or a neutral, remember the hue for the next edit.
const std = @import("std");
const ui = @import("tidal");
const Oklch = ui.color.Oklch;
const Color = ui.Color;
const Theme = ui.widgets.Theme;

pub const Role = enum {
    background,
    text,
    accent,

    pub fn title(role: Role) []const u8 {
        return switch (role) {
            .background => "Background",
            .text => "Text",
            .accent => "Accent",
        };
    }

    pub fn next(role: Role, backwards: bool) Role {
        const i: usize = @intFromEnum(role);
        return @enumFromInt((i + if (backwards) @as(usize, 2) else 1) % 3);
    }
};

pub const defaults = [3]Color{ 0x171a20, 0xf5f1e7, 0xff9364 };

pub fn parse(raw: []const u8) !Color {
    const str = std.mem.trim(u8, raw, " \t");
    const digits = if (str.len > 0 and str[0] == '#') str[1..] else str;
    if (digits.len != 6 and digits.len != 3) return error.ExpectedHex;
    var value: u32 = 0;
    for (digits) |c| {
        const digit = std.fmt.charToDigit(c, 16) catch return error.ExpectedHex;
        if (digits.len == 3) {
            value = (value << 8) | @as(u32, digit) * 17;
        } else value = (value << 4) | digit;
    }
    return value;
}

pub fn hex(rgb: Color) [7]u8 {
    var name: [7]u8 = undefined;
    _ = std.fmt.bufPrint(&name, "#{X:0>6}", .{rgb}) catch unreachable;
    return name;
}

pub const Seed = struct {
    rgb: Color,
    light: f64,
    hue: f64,
    /// Fraction of the continuous sRGB radius for this lightness and hue.
    radius: f64,
    /// An exact hex seed can be beyond the blue gap. Remember that chroma
    /// at the rim so opposing nudges still return to the original color.
    outer: f64 = 0,

    pub fn fromRgb(rgb: Color) Seed {
        const value = Oklch.fromRgb(rgb);
        const limit = Oklch.maxChroma(value.l, value.h);
        return .{
            .rgb = rgb,
            .light = value.l,
            .hue = value.h,
            .radius = if (limit == 0) 0 else @min(1, value.c / limit),
            .outer = if (value.c > limit + 1e-6) value.c else 0,
        };
    }

    pub fn change(seed: Seed, light: f64, hue: f64, radius: f64) Seed {
        const l = std.math.clamp(light, 0, 1);
        const h = @mod(hue, 360.0);
        const r = std.math.clamp(radius, 0, 1);
        if (l == seed.light and h == seed.hue and r == seed.radius) return seed;
        const edge = Oklch.maxChroma(l, h);
        const next = Oklch{ .l = l, .c = if (r == 1) @max(seed.outer, edge) else r * edge, .h = h };
        return .{ .rgb = next.toRgb(), .light = l, .hue = h, .radius = r, .outer = seed.outer };
    }
};

pub const Settings = struct {
    seeds: [3]Seed,
    high: bool,

    pub fn init(colors: [3]Color, high: bool) Settings {
        return .{ .seeds = .{ Seed.fromRgb(colors[0]), Seed.fromRgb(colors[1]), Seed.fromRgb(colors[2]) }, .high = high };
    }

    pub fn theme(s: Settings) !Theme {
        return Theme.fromColors(s.seeds[0].rgb, s.seeds[1].rgb, s.seeds[2].rgb, if (s.high) .high else .standard);
    }

    pub fn minimum(s: Settings) f64 {
        return if (s.high) 7 else 4.5;
    }

    /// An explicit recovery action. Look in both directions for a nearby
    /// background with enough contrast after xterm color quantization.
    pub fn repair(s: Settings) Settings {
        if (s.theme()) |_| return s else |_| {}
        const seed = s.seeds[0];
        var next = s;
        for (1..101) |step| {
            const delta = @as(f64, @floatFromInt(step)) / 100;
            for ([_]f64{ seed.light - delta, seed.light + delta }) |value| {
                next.seeds[0] = seed.change(value, seed.hue, seed.radius);
                if (next.theme()) |_| return next else |_| {}
            }
        }
        return s;
    }
};

/// Text must work on the background as well as on selected rows.
pub fn score(theme: Theme, ink: Color, mode: ui.renderer.Mode) f64 {
    return @min(ui.color.contrastRatio(ink, theme.bg, mode).?, ui.color.contrastRatio(ink, theme.selected, mode).?);
}

pub fn worst(theme: Theme, mode: ui.renderer.Mode) f64 {
    return @min(score(theme, theme.fg, mode), score(theme, theme.muted, mode), score(theme, theme.accent, mode));
}

test "CSS hex is explicit about alpha and invalid characters" {
    try std.testing.expectEqual(0xccff00, try parse("#cF0"));
    try std.testing.expectEqual(0x01abcd, try parse(" 01aBcD "));
    try std.testing.expectEqualStrings("#0123AB", &hex(0x0123ab));
    for ([_][]const u8{ "", "#", "#fxa", "#abcd", "ff112233", "0xabad", "-00001", "fac\n", "12__23" }) |raw|
        try std.testing.expectError(error.ExpectedHex, parse(raw));
}

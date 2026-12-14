//! Palette construction is independent of the output device. Keep one set
//! of RGB values valid for both truecolor and the renderer's xterm mapping.
const std = @import("std");
const widgets = @import("widgets.zig");
const core = @import("core.zig");
const color = @import("color.zig");
const Color = core.Color;

/// Preserve high contrast when the base palette supports it on both surfaces.
pub fn textMinimum(base: widgets.Theme) f64 {
    const surfaces = [_]Color{ base.bg, base.selected };
    for ([_]Color{ base.fg, base.accent, base.muted }) |ink| {
        if (score(ink, &surfaces) < 7) return 4.5;
    }
    return 7;
}

/// Lower bound across all supplied surfaces, before and after quantization.
pub fn score(ink: Color, surfaces: []const Color) f64 {
    var least: f64 = 21;
    for (surfaces) |bg| {
        least = @min(least, color.contrastRatio(ink, bg, .rgb).?, color.contrastRatio(ink, bg, .indexed).?);
    }
    return least;
}

/// Search from the original ink toward both endpoints. Never assume a
/// monotonic contrast curve through xterm cube/gray transitions. One tick
/// changes a channel by at most eight levels. Run once per palette change.
pub fn adjust(ink: Color, surfaces: []const Color, minimum: f64) ?Color {
    if (score(ink, surfaces) >= minimum) return ink;
    for (1..33) |step| {
        const weight = @as(f32, @floatFromInt(step)) / 32;
        const dark = core.mix(ink, 0, weight);
        if (score(dark, surfaces) >= minimum) return dark;
        const light = core.mix(ink, 0xffffff, weight);
        if (score(light, surfaces) >= minimum) return light;
    }
    return null;
}

/// Keep a divider secondary, but visible after palette quantization.
pub fn divider(bg: Color, ink: Color) Color {
    return adjust(core.mix(bg, ink, 0.45), &.{bg}, 3) orelse ink;
}

/// Prefer the original dark-theme ink when readable. The other color is
/// designed for light backgrounds, preserving hue and visual hierarchy.
/// For conflicting custom surfaces keep the best of the two alternatives.
pub fn semantic(surfaces: []const Color, light_ink: Color, dark_ink: Color, minimum: f64) Color {
    const light = score(light_ink, surfaces);
    if (light >= minimum) return light_ink;
    const dark = score(dark_ink, surfaces);
    if (dark >= minimum) return dark_ink;
    const better = if (dark >= light) dark_ink else light_ink;
    return adjust(better, surfaces, minimum) orelse better;
}

pub const Error = error{ InvalidColor, InsufficientContrast };

/// Keep the actual paper fixed. Try a tinted selection, backing off on
/// marginal backgrounds where quantization removes the remaining headroom.
pub fn derive(bg: Color, fg: Color, accent: Color, high: bool) Error!widgets.Theme {
    if ((bg | fg | accent) > 0xffffff) return error.InvalidColor;
    const minimum: f64 = if (high) 7 else 4.5;
    const pole: Color = if (score(0, &.{bg}) >= score(0xffffff, &.{bg})) 0 else 0xffffff;
    if (score(pole, &.{bg}) < minimum) return error.InsufficientContrast;
    const tint = adjust(accent, &.{bg}, minimum) orelse return error.InsufficientContrast;
    var selected = bg;
    for ([_]f32{ 0.14, 0.11, 0.08, 0.05, 0.025 }) |amount| {
        const candidate = core.mix(bg, tint, amount);
        if (score(pole, &.{candidate}) >= minimum) {
            selected = candidate;
            break;
        }
    }
    const paper = [_]Color{ bg, selected };
    const text = adjust(fg, &paper, minimum) orelse return error.InsufficientContrast;
    const focus = adjust(accent, &paper, minimum) orelse return error.InsufficientContrast;
    const secondary = core.mix(text, bg, 0.36);
    var result = widgets.Theme{
        .bg = bg,
        .selected = selected,
        .fg = text,
        .muted = adjust(secondary, &paper, minimum) orelse text,
        .accent = focus,
        .edge = bg,
    };
    if (!high) {
        // Soft borders. The same ink is also a progress track.
        const border = core.mix(text, focus, 0.3);
        for ([_]f32{ 0.22, 0.17, 0.12, 0.08, 0.04 }) |amount| {
            const candidate = core.mix(bg, border, amount);
            if (score(candidate, &.{focus}) >= 3) {
                result.edge = candidate;
                break;
            }
        }
        return result;
    }
    // A high-contrast edge must separate both the panel and progress
    // fill. Move the accent only as far as the track requires.
    for (1..65) |step| {
        const candidate = core.mix(bg, pole, @as(f32, @floatFromInt(step)) / 64);
        if (score(candidate, &.{bg}) < 3 or score(candidate, &.{pole}) < 3) continue;
        result.edge = candidate;
        for (0..33) |i| {
            const fill = core.mix(focus, pole, @as(f32, @floatFromInt(i)) / 32);
            if (score(fill, &.{candidate}) >= 3 and score(fill, &paper) >= minimum) {
                result.accent = fill;
                return result;
            }
        }
    }
    return error.InsufficientContrast;
}

fn expectReadable(grid: *core.Grid, minimum: f64) !void {
    var count: usize = 0;
    for (grid.cells) |cell| {
        // Dividers convey structure rather than text.
        const bound: f64 = switch (cell.cp) {
            0, ' ' => continue,
            '│', '─', '╭', '╰' => 3,
            else => minimum,
        };
        const s = cell.style;
        const contrast = score(s.fg, &.{s.bg});
        if (contrast < bound) {
            std.debug.print("U+{X} foreground #{x:0>6} background #{x:0>6} contrast {d:.2}\n", .{ cell.cp, s.fg, s.bg, contrast });
            return error.InsufficientContrast;
        }
        count += 1;
    }
    try std.testing.expect(count > 20);
}

test "high contrast includes text on code, change and selection surfaces" {
    const richtext = @import("richtext.zig");
    const diff = @import("diff.zig");
    var grid = try core.Grid.init(std.testing.allocator, 80, 10);
    defer grid.deinit();
    const c = grid.canvas();
    var patch = try diff.Patch.parse(std.testing.allocator, "--- a/task.rs\n+++ b/task.rs\n@@ -1,2 +1,2 @@\n ready\n-old task\n+new task\n", .{});
    defer patch.deinit();
    var view = try patch.splitView();
    for ([_]widgets.Theme{
        widgets.Theme.highContrastLight,
        widgets.Theme.highContrastDark,
        try widgets.Theme.fromColors(0xfaf3e8, 0x414b60, 0xee7400, .high),
        try widgets.Theme.fromColors(0x101820, 0x414b60, 0xf0cf00, .high),
        try widgets.Theme.fromColors(0x101820, 0xe4e9fa, 0x1f7af2, .high),
    }) |base| {
        const article = richtext.Theme.fromBase(base);
        _ = richtext.markdown(c, "# Plan\n## Details\n> Read [this](doc) or `help`\n```rust\nlet count = foo(42, \"海\"); // note\n```", article);
        try std.testing.expect(c.get(0, 1).cp == 'D' and c.get(2, 4).cp == 'l');
        try expectReadable(&grid, 7);
        const theme = diff.Theme.fromBase(base);
        try std.testing.expect(theme.added != theme.removed);
        for ([_]diff.Layout{ .split, .unified }) |layout| {
            view.layout = layout;
            for (0..patch.rows.len) |index| {
                _ = view.selectRow(index);
                view.draw(c, theme);
                try expectReadable(&grid, 7);
            }
        }
    }
}

fn checkPalette(t: widgets.Theme, high: bool) !void {
    const min: f64 = if (high) 7 else 4.5;
    const surfaces = [_]Color{ t.bg, t.selected };
    for ([_]Color{ t.fg, t.muted, t.accent }) |ink|
        try std.testing.expect(score(ink, &surfaces) >= min);
    try std.testing.expect(score(t.accent, &.{t.edge}) >= 3);
    if (high) {
        try std.testing.expect(score(t.edge, &.{t.bg}) >= 3);
        try std.testing.expect(t.disabledAttrs().italic and !t.disabledAttrs().dim);
    }
}

test "theme derivation retains paper and readable brand ink and rejects impossible or invalid requests" {
    const t = std.testing;
    const Theme = widgets.Theme;
    const navy = try Theme.fromColors(0x101820, 0xffffff, 0x70f5cd, .standard);
    try checkPalette(navy, false);
    try t.expectEqual(0x101820, navy.bg);
    try t.expectEqual(0xffffff, navy.fg);
    try t.expectEqual(0x70f5cd, navy.accent);
    try t.expect(navy.selected != navy.bg and navy.edge != navy.bg);
    try t.expectError(error.InvalidColor, Theme.fromColors(1 << 24, 0, 0, .standard));
    try t.expectError(error.InvalidColor, Theme.fromColors(0, 1 << 24, 0, .high));
    try t.expectError(error.InvalidColor, Theme.fromColors(0, 0, 1 << 24, .standard));
    try t.expectError(error.InsufficientContrast, Theme.fromColors(0x808080, 0, 0xffffff, .high));
    for ([_]Color{ 0xffffff, 0xfaf3e8, 0x101820, 0x000000 }) |bg| {
        for ([_]Color{ bg, 0x00b5aa, 0xfbbc55, 0x884db8, 0x007acc, 0x3d6aa9 }) |accent| {
            const theme = try Theme.fromColors(bg, bg, accent, .high);
            try checkPalette(theme, true);
            try t.expectEqual(bg, theme.bg);
        }
    }
}

test "a successful derived palette meets the advertised bounds after quantization" {
    var prng = std.Random.DefaultPrng.init(0x4e21_721c);
    const rng = prng.random();
    var successes = [_]usize{ 0, 0 };
    for (0..1024) |_| {
        const bg = rng.int(u24);
        const fg = rng.int(u24);
        const accent = rng.int(u24);
        for ([_]bool{ false, true }, 0..) |high, i| {
            const theme = derive(bg, fg, accent, high) catch |err| {
                try std.testing.expect(err == error.InsufficientContrast);
                continue;
            };
            successes[i] += 1;
            try std.testing.expectEqual(bg, theme.bg);
            try checkPalette(theme, high);
        }
    }
    try std.testing.expect(successes[0] > 900 and successes[1] > 200);
}

test "tinting a diff row does not hide the sign or the line number" {
    const diff = @import("diff.zig");
    var prng = std.Random.DefaultPrng.init(0x622f);
    const rng = prng.random();
    var grid = try core.Grid.init(std.testing.allocator, 36, 6);
    defer grid.deinit();
    var patch = try diff.Patch.parse(std.testing.allocator, "@@ -1 +1 @@\n-previous name\n+updated name\n", .{});
    defer patch.deinit();
    var view = try patch.splitView();
    for (0..128) |_| {
        const base = derive(rng.int(u24), rng.int(u24), rng.int(u24), rng.boolean()) catch continue;
        view.draw(grid.canvas(), diff.Theme.fromBase(base));
        try expectReadable(&grid, textMinimum(base));
    }
}

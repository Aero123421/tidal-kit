//! Palette construction is independent of the output device. Keep one set
//! of RGB values valid for both truecolor and the renderer's xterm mapping.
const core = @import("core.zig");
const color = @import("color.zig");
const Color = core.Color;

/// Preserve high contrast when the base palette supports it on both surfaces.
pub fn textMinimum(base: @import("widgets.zig").Theme) f64 {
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

const std = @import("std");
const widgets = @import("widgets.zig");

fn expectReadable(grid: *core.Grid, minimum: f64) !void {
    var count: usize = 0;
    for (grid.cells) |cell| {
        // Dividers convey structure rather than text.
        switch (cell.cp) {
            0, ' ', '│', '─', '╭', '╰' => continue,
            else => {},
        }
        const s = cell.style;
        const contrast = score(s.fg, &.{s.bg});
        if (contrast < minimum) {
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
    for ([_]widgets.Theme{ widgets.Theme.highContrastLight, widgets.Theme.highContrastDark }) |base| {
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

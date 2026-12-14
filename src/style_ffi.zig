//! Portable palette generation and allocation-free scrolling text.
const std = @import("std");
const color = @import("color.zig");
const renderer = @import("renderer.zig");
const WrappedText = @import("widgets.zig").WrappedText;
const max_axis = @import("core.zig").Grid.max_axis;
const draw = @import("abi_draw.zig");
const ffi = @import("ffi.zig");
const design = @import("design.zig");
const failed = std.math.maxInt(u32);

export fn tidal_theme_from_colors(bg: u32, fg: u32, accent: u32, high: u32, out: ?*draw.Theme) u32 {
    const dest = out orelse return 0;
    if (high > 1) return 0;
    const t = @import("widgets.zig").Theme.fromColors(bg, fg, accent, if (high == 1) .high else .standard) catch return 0;
    dest.* = draw.fromTheme(t);
    return 1;
}

export fn tidal_theme_preset(preset: u32, out: ?*draw.Theme) u32 {
    const dest = out orelse return 0;
    const p = std.meta.intToEnum(design.Preset, preset) catch return 0;
    dest.* = draw.fromTheme(design.preset(p));
    return 1;
}

export fn tidal_design_style(raw: ?*const draw.Theme, role: u32, state: u32, out: ?*draw.Style) u32 {
    const dest = out orelse return 0;
    const theme = draw.checkedTheme(raw) orelse return 0;
    const r = std.meta.intToEnum(design.Role, role) catch return 0;
    if (state > 31) return 0;
    dest.* = draw.Style.from(design.style(theme, r, .{
        .hovered = state & 1 != 0,
        .selected = state & 2 != 0,
        .focused = state & 4 != 0,
        .pressed = state & 8 != 0,
        .disabled = state & 16 != 0,
    }));
    return 1;
}

export fn tidal_restyle(ctx: ?*ffi.Context, area: ?*const draw.Rect, fg: u32, bg: u32, opacity: u32, add: u32, remove: u32) u32 {
    if ((fg > 0xffffff and fg != failed) or (bg > 0xffffff and bg != failed) or
        opacity > 255 or (add | remove) > 63) return 0;
    const c = draw.canvas(ctx, area) orelse return 0;
    c.restyle(.{
        .fg = if (fg == failed) null else fg,
        .bg = if (bg == failed) null else bg,
        .opacity = @as(f32, @floatFromInt(opacity)) / 255,
        .add = @bitCast(@as(u8, @intCast(add))),
        .remove = @bitCast(@as(u8, @intCast(remove))),
    });
    return 1;
}

export fn tidal_contrast_ratio(a: u32, b: u32, mode: u32) f64 {
    if (mode > 2) return 0;
    return color.contrastRatio(a, b, @enumFromInt(mode)) orelse 0;
}

export fn tidal_color_ink(bg: u32, dark: u32, light: u32, mode: u32) u32 {
    if (mode > 2) return failed;
    return color.ink(bg, dark, light, @enumFromInt(mode)) & 0xffffff;
}

export fn tidal_color_scale(stops: ?[*]const u32, count: u32, out: ?[*]u32, size: u32) u32 {
    if (count == 0 or count > 256 or size == 0 or size > 65536) return 0;
    color.scale((stops orelse return 0)[0..count], (out orelse return 0)[0..size]);
    return 1;
}

export fn tidal_oklch_from_rgb(rgb: u32, out: ?*[3]f64) u32 {
    const dest = out orelse return 0;
    if (rgb > 0xffffff) return 0;
    const value = color.Oklch.fromRgb(rgb);
    dest.* = .{ value.l, value.c, value.h };
    return 1;
}

export fn tidal_oklch_to_rgb(l: f64, c: f64, h: f64) u32 {
    return (color.Oklch{ .l = l, .c = c, .h = h }).toRgb();
}

export fn tidal_oklch_in_gamut(l: f64, c: f64, h: f64) u32 {
    return @intFromBool((color.Oklch{ .l = l, .c = c, .h = h }).inGamut());
}

export fn tidal_oklch_max_chroma(l: f64, h: f64) f64 {
    return color.Oklch.maxChroma(l, h);
}

export fn tidal_indexed_color(rgb: u32, out: ?*[2]u32) u32 {
    const dest = out orelse return 0;
    if (rgb > 0xffffff) return 0;
    const mapped = renderer.indexedColor(rgb);
    dest.* = .{ mapped.index, mapped.color };
    return 1;
}

fn block(ptr: ?[*]const u8, len: u32, wrap: u32) ?WrappedText {
    if (len > 1 << 20) return null;
    return .{
        .text = if (len == 0) "" else (ptr orelse return null)[0..len],
        .wrap = @import("text_flow.zig").Wrap.fromCode(wrap) orelse return null,
    };
}

export fn tidal_wrapped_height(text: ?[*]const u8, len: u32, width: u32, limit: u32, wrap: u32) u32 {
    if (width > max_axis) return failed;
    const body = block(text, len, wrap) orelse return failed;
    return @intCast(body.height(width, limit));
}

export fn tidal_wrapped_text(ctx: ?*ffi.Context, area: ?*const draw.Rect, text: ?[*]const u8, len: u32, first: u32, wrap: u32, fg: u32, bg: u32, attrs: u32) u32 {
    const c = draw.canvas(ctx, area) orelse return failed;
    const body = block(text, len, wrap) orelse return failed;
    return @intCast(body.draw(c, first, ffi.style(fg, bg, attrs)));
}

test "bad scale dimensions leave output untouched and wrap limits precede scanning" {
    const t = std.testing;
    const stops = [_]u32{ 0, 0xffffff };
    var scale = [_]u32{ 17, 42, 83 };
    try t.expectEqual(0, tidal_color_scale(&stops, 257, &scale, scale.len));
    try t.expectEqual(0, tidal_color_scale(&stops, 2, &scale, 65537));
    try t.expectEqual(0, tidal_color_scale(null, 2, &scale, 3));
    try t.expectEqualSlices(u32, &.{ 17, 42, 83 }, &scale);
    try t.expectEqual(1, tidal_color_scale(&stops, 2, &scale, 3));
    try t.expectEqualSlices(u32, &.{ 0, 0x636363, 0xffffff }, &scale);
    try t.expectEqual(failed, tidal_color_ink(0, 1, 2, 3));
    try t.expectEqual(0, tidal_contrast_ratio(0, 0xffffff, 2));
    try t.expectEqual(0, tidal_wrapped_height("abc", 3, 2, 0, 1));
    try t.expectEqual(0, tidal_wrapped_height(null, 0, 1, failed, 0));
    try t.expectEqual(failed, tidal_wrapped_height(null, 1, 1, 1, 1));
    try t.expectEqual(failed, tidal_wrapped_height("a", 1, 1, 1, 2));
    try t.expectEqual(failed, tidal_wrapped_height("a", 1, 8193, 1, 0));
}

test "bar design ABI maps presets and state bits and rejects bad inputs atomically" {
    const t = std.testing;
    var theme: draw.Theme = undefined;
    for (std.enums.values(design.Preset), 0..) |preset, i| {
        try t.expectEqual(1, tidal_theme_preset(@intCast(i), &theme));
        try t.expectEqual(draw.fromTheme(design.preset(preset)), theme);
    }
    const saved = theme;
    try t.expectEqual(0, tidal_theme_preset(6, &theme));
    try t.expectEqual(saved, theme);
    try t.expectEqual(0, tidal_theme_preset(0, null));

    var out: draw.Style = undefined;
    for ([_]design.State{ .{}, .{ .hovered = true }, .{ .selected = true }, .{ .focused = true }, .{ .pressed = true }, .{ .disabled = true } }, [_]u32{ 0, 1, 2, 4, 8, 16 }) |state, bits| {
        try t.expectEqual(1, tidal_design_style(&theme, 6, bits, &out));
        try t.expectEqual(draw.Style.from(design.style(draw.theme(&theme), .keycap, state)), out);
    }
    const before = out;
    try t.expectEqual(0, tidal_design_style(null, 0, 0, null));
    try t.expectEqual(0, tidal_design_style(null, 9, 0, &out));
    try t.expectEqual(0, tidal_design_style(null, 0, 32, &out));
    theme.accent = 1 << 24;
    try t.expectEqual(0, tidal_design_style(&theme, 6, 0, &out));
    try t.expectEqual(before, out);
}

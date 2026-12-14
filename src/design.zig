//! Shared styles for controls and custom painters.
//! Resolve a style once per control and reuse it.
const std = @import("std");
const core = @import("core.zig");
const Theme = @import("widgets.zig").Theme;
const Style = core.Style;

const system = @import("system.zig");
pub const System = system.System;
pub const Density = system.Density;
pub const Part = system.Part;
pub const Styles = system.Styles;

test {
    _ = system;
}

// Keep the order in sync with tidal_preset and tidal_role.
pub const Preset = enum(u32) {
    default,
    dusk,
    high_contrast_dark,
    high_contrast_light,
    paper,
    harbor,
};

pub const Role = enum(u32) {
    text,
    muted,
    accent,
    border,
    surface,
    control,
    keycap,
    selection,
    progress,
};

pub const State = struct {
    hovered: bool = false,
    selected: bool = false,
    focused: bool = false,
    pressed: bool = false,
    disabled: bool = false,
};

/// Return a copy. Changes to it never affect other controls.
pub fn preset(p: Preset) Theme {
    return switch (p) {
        .default => .{},
        .dusk => Theme.dusk,
        .high_contrast_dark => Theme.highContrastDark,
        .high_contrast_light => Theme.highContrastLight,
        .paper => .{
            .bg = 0xfff8e9,
            .fg = 0x30271f,
            .muted = 0x695849,
            .edge = 0xbfae95,
            .accent = 0x822719,
            .selected = 0xf4e2c4,
        },
        .harbor => .{
            .bg = 0x071b27,
            .fg = 0xe5f6ff,
            .muted = 0x99b8c6,
            .edge = 0x37647a,
            .accent = 0x5feac6,
            .selected = 0x133748,
        },
    };
}

pub fn style(theme: Theme, role: Role, state: State) Style {
    const base: Style = switch (role) {
        .text, .surface => .{ .fg = theme.fg, .bg = theme.bg },
        .muted => .{ .fg = theme.muted, .bg = theme.bg },
        .accent => .{ .fg = theme.accent, .bg = theme.bg, .attrs = .{ .bold = true } },
        .border => .{ .fg = theme.edge, .bg = theme.bg },
        .control => .{ .fg = theme.fg, .bg = theme.selected },
        .keycap => .{ .fg = theme.accent, .bg = theme.selected, .attrs = .{ .bold = true } },
        .selection => theme.selectionStyle(false),
        .progress => .{ .fg = theme.accent, .bg = theme.edge },
    };
    var interaction = state;
    if (role == .selection) interaction.selected = true;
    return apply(theme, base, interaction);
}

/// Disabled controls keep their surface. Pressed adds a line to the focus
/// cue. Selected rows keep their tinted background as focus moves.
pub fn apply(theme: Theme, base: Style, state: State) Style {
    if (state.disabled) return .{ .fg = theme.muted, .bg = base.bg, .attrs = theme.disabledAttrs() };
    if (state.pressed or state.focused) {
        var result = if (state.selected) theme.selectionStyle(true) else theme.focusStyle();
        result.attrs.underline = state.pressed;
        return result;
    }
    if (state.selected) return theme.selectionStyle(false);
    var result = base;
    if (state.hovered) {
        result.attrs.underline = true;
        // Bold underlined text already denotes selection in monochrome.
        if (base.attrs.bold) result.attrs.italic = true;
    }
    return result;
}

const expect = std.testing.expect;

test "paper and harbor retain readable inks and progress after quantization" {
    const score = @import("palette.zig").score;
    for ([_]Preset{ .paper, .harbor }) |p| {
        const t = preset(p);
        for ([_]core.Color{ t.fg, t.muted, t.accent }) |ink| {
            try expect(score(ink, &.{ t.bg, t.selected }) >= 4.5);
        }
        try expect(score(t.accent, &.{t.edge}) >= 3);
        try expect(score(t.bg, &.{t.selected}) > 1);
    }
}

test "presets and resting roles retain the original widget styles" {
    try std.testing.expectEqual(Theme{}, preset(.default));
    try std.testing.expectEqual(Theme.dusk, preset(.dusk));
    try std.testing.expectEqual(Theme.highContrastLight, preset(.high_contrast_light));
    try std.testing.expectEqual(Theme.highContrastDark, preset(.high_contrast_dark));
    for (std.enums.values(Preset)) |p| {
        const t = preset(p);
        const resting = [_]Style{
            .{ .fg = t.fg, .bg = t.bg },
            .{ .fg = t.muted, .bg = t.bg },
            .{ .fg = t.accent, .bg = t.bg, .attrs = .{ .bold = true } },
            .{ .fg = t.edge, .bg = t.bg },
            .{ .fg = t.fg, .bg = t.bg },
            .{ .fg = t.fg, .bg = t.selected },
            .{ .fg = t.accent, .bg = t.selected, .attrs = .{ .bold = true } },
            t.selectionStyle(false),
            .{ .fg = t.accent, .bg = t.edge },
        };
        for (std.enums.values(Role), resting) |role, expected| {
            try std.testing.expectEqual(expected, style(t, role, .{}));
        }
    }
}

test "all combinations keep state priority and cues without colors" {
    for (std.enums.values(Preset)) |p| {
        const t = preset(p);
        for (std.enums.values(Role)) |role| {
            const base = style(t, role, .{});
            for (0..32) |bits| {
                const state = State{
                    .hovered = bits & 1 != 0,
                    .selected = bits & 2 != 0,
                    .focused = bits & 4 != 0,
                    .pressed = bits & 8 != 0,
                    .disabled = bits & 16 != 0,
                };
                const result = style(t, role, state);
                const selected = state.selected or role == .selection;
                if (state.disabled) {
                    try std.testing.expectEqual(Style{ .fg = t.muted, .bg = base.bg, .attrs = t.disabledAttrs() }, result);
                    try expect(result.attrs.dim or result.attrs.italic);
                } else if (state.focused or state.pressed) {
                    try expect(result.attrs.bold and result.attrs.reverse);
                    try expect(result.attrs.underline == state.pressed);
                    try expect(result.fg == t.accent and result.bg == if (selected) t.selected else t.bg);
                } else if (selected) {
                    try std.testing.expectEqual(t.selectionStyle(false), result);
                } else if (state.hovered) {
                    try expect(result.attrs.underline);
                    try expect(!std.meta.eql(result.attrs, t.selectionStyle(false).attrs));
                } else try expect(base.eql(result));
            }
        }
    }
}

test "interaction honors custom resting attributes and clears stale emphasis" {
    const t = preset(.high_contrast_light);
    const custom = Style{ .fg = 0x112233, .bg = 0xfaffff, .attrs = .{ .strike = true, .reverse = true } };
    try expect(apply(t, custom, .{}).eql(custom));
    const hover = apply(t, custom, .{ .hovered = true });
    try expect(hover.attrs.strike and hover.attrs.underline and hover.attrs.reverse);
    const disabled = apply(t, custom, .{ .disabled = true, .pressed = true });
    try expect(disabled.bg == custom.bg and disabled.fg == t.muted);
    try std.testing.expectEqual(core.Attrs{ .italic = true }, disabled.attrs);
}

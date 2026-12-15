//! Shared paint and spacing for composed views. Keep a System beside the
//! view state and pass it by const pointer. No allocation or global state.
const std = @import("std");
const core = @import("core.zig");
const design = @import("design.zig");
const palette = @import("palette.zig");
const Theme = @import("widgets.zig").Theme;

pub const Density = enum { compact, regular, spacious };

pub const Part = enum {
    body,
    title,
    secondary,
    accent,
    rule,
    row,
    marker,
    line_number,
    match,
    success,
    warning,
    danger,
    field,
    button,
    tab,
    header,
    footer,
};

/// A named patch for each Part, e.g. .{ .title = .{ .fg = 0xffeecc } }.
pub const Styles = std.enums.EnumFieldStruct(Part, core.StylePatch, .{});

pub const System = struct {
    theme: Theme = design.preset(.harbor),
    density: Density = .regular,
    styles: Styles = .{},
    inset_cells: ?usize = null,
    gap_cells: ?usize = null,

    /// Per side, leaving at least one content cell when possible.
    pub fn inset(self: *const System, width: usize) usize {
        const cells = self.inset_cells orelse @intFromEnum(self.density);
        return @min(cells, (width -| 1) / 2);
    }

    /// Between two columns, leaving a cell for each when possible.
    pub fn gap(self: *const System, width: usize) usize {
        const cells = self.gap_cells orelse @as(usize, @intFromEnum(self.density)) + 1;
        return @min(cells, width -| 2);
    }

    /// Clear with .row, draw the label with .body or .title and reserve
    /// one .marker cell for focus. Pass the same state to all three.
    /// Patches apply after interaction, so an explicit color always wins.
    pub fn style(self: *const System, part: Part, state: design.State) core.Style {
        return self.patched(part, resolve(self.theme, part, state));
    }

    fn patched(self: *const System, part: Part, base: core.Style) core.Style {
        var result = base;
        const patch = switch (part) {
            inline else => |tag| &@field(self.styles, @tagName(tag)),
        };
        if (patch.fg) |fg| result.fg = core.mix(result.fg, fg, patch.opacity);
        if (patch.bg) |bg| result.bg = core.mix(result.bg, bg, patch.opacity);
        const attrs: u8 = @bitCast(result.attrs);
        const remove: u8 = @bitCast(patch.remove);
        const add: u8 = @bitCast(patch.add);
        result.attrs = @bitCast(((attrs & ~remove) | add) & 63);
        return result;
    }
};

/// Keep the editor's selection, placeholder, caret and input-method anchor.
/// The host's explicit part patch is applied last, even on disabled fields.
pub fn finishEditor(system: *const System, canvas: core.Canvas, disabled: bool) void {
    if (disabled) canvas.restyle(.{ .add = system.theme.disabledAttrs() });
    canvas.restyle(system.styles.field);
}

/// The workspace can afford a separate focus marker only when it has an
/// inset. With no margin the visible label may consist entirely of a match.
/// Keep focus distinct from a match even when all colors are stripped.
pub fn rowInk(system: *const System, part: Part, state: design.State, marker: bool) core.Style {
    var ink = resolve(system.theme, part, state);
    if (!state.disabled and !state.pressed) {
        if (state.focused and !marker) {
            ink.attrs.reverse = true;
            ink.attrs.underline = part == .match;
        } else if (part == .match and state.selected) {
            ink.attrs.underline = false;
        } else if (part == .title and state.hovered and !state.selected) {
            // Bold underlined text already denotes a selection in monochrome.
            ink.attrs.bold = false;
        }
    }
    return system.patched(part, ink);
}

fn resolve(t: Theme, part: Part, state: design.State) core.Style {
    const surfaces = [_]core.Color{ t.bg, t.selected };
    var s = t.normal();
    if (state.selected) s.bg = t.selected;
    switch (part) {
        .field, .button => return design.style(t, .control, state),
        .tab => if (!state.disabled) return design.style(t, .text, state),
        .body, .title => {
            if (state.selected) s = t.selectionStyle(false);
            if (part == .title) s.attrs.bold = true;
        },
        .secondary, .line_number, .footer => s.fg = t.muted,
        .rule => s.fg = t.edge,
        .header => {},
        .row => s.attrs.bold = state.selected,
        .accent, .marker, .match => {
            s.fg = t.accent;
            s.attrs.bold = true;
            s.attrs.underline = part == .match and !state.selected;
            s.attrs.reverse = (part == .marker and state.focused) or (part == .match and state.selected);
        },
        .success, .warning, .danger => {
            const minimum = palette.textMinimum(t);
            s.fg = switch (part) {
                .success => palette.semantic(&surfaces, 0x82edb3, 0x004326, minimum),
                .warning => palette.semantic(&surfaces, 0xffd287, 0x572e00, minimum),
                .danger => palette.semantic(&surfaces, 0xffa5b7, 0x780026, minimum),
                else => unreachable,
            };
            s.attrs.bold = part != .success;
            s.attrs.underline = part == .danger;
        },
    }
    if (state.disabled) {
        // A disabled control still has a value. Keep its caption identifiable
        // without relying on the background or suggesting keyboard focus.
        var muted = design.apply(t, s, state);
        if (state.selected) switch (part) {
            .tab, .body, .title, .match => muted.attrs.underline = true,
            else => {},
        };
        return muted;
    }
    if (part == .row or part == .marker) return s;
    if (state.pressed) return design.apply(t, s, state);
    if (state.hovered) s.attrs.underline = true;
    return s;
}

const expect = std.testing.expect;

test "row, label, metadata and marker share a surface but retain separate cues" {
    const sys = System{};
    try std.testing.expectEqual(design.preset(.harbor), sys.theme);
    for ([_]bool{ false, true }) |focused| {
        const state = design.State{ .selected = true, .focused = focused };
        for ([_]Part{ .row, .body, .title, .secondary, .line_number, .marker }) |part| {
            const s = sys.style(part, state);
            try expect(s.bg == sys.theme.selected);
            try expect(s.attrs.reverse == (focused and part == .marker));
            try expect(s.attrs.underline == (part == .body or part == .title));
        }
        try expect(sys.style(.secondary, state).fg == sys.theme.muted);
    }
}

test "patches blend after interaction and only affect the requested part" {
    const base = System{ .theme = design.preset(.paper) };
    var custom = base;
    custom.styles.title = .{
        .fg = 0,
        .opacity = 0.5,
        .remove = .{ .underline = true, .bold = true },
        .add = .{ .italic = true, .bold = true },
    };
    const selected = design.State{ .selected = true };
    const title = custom.style(.title, selected);
    try expect(title.fg == core.mix(base.theme.accent, 0, 0.5));
    try expect(title.bg == base.theme.selected);
    try expect(title.attrs.bold and title.attrs.italic and !title.attrs.underline);
    try expect(custom.style(.body, selected).eql(base.style(.title, selected)));
}

test "density and independent overrides leave room for content" {
    for (std.enums.values(Density), 0..) |density, i| {
        var sys = System{ .density = density };
        try expect(sys.inset(80) == i and sys.gap(80) == i + 1);
        sys.inset_cells = std.math.maxInt(usize);
        try expect(sys.gap(80) == i + 1);
        sys.gap_cells = std.math.maxInt(usize);
        for (0..10) |w| {
            try expect(sys.inset(w) * 2 <= w -| 1);
            try expect(sys.gap(w) <= w -| 2);
        }
    }
}

test "semantic status inks keep contrast on both surfaces and cues without color" {
    for (std.enums.values(design.Preset)) |p| {
        const sys = System{ .theme = design.preset(p) };
        const t = sys.theme;
        for ([_]Part{ .success, .warning, .danger }) |part| {
            const s = sys.style(part, .{});
            try expect(palette.score(s.fg, &.{ t.bg, t.selected }) >= palette.textMinimum(t));
            try expect(s.attrs.bold == (part != .success));
            try expect(s.attrs.underline == (part == .danger));
        }
    }
}

test "a disabled tab or row keeps a selection cue without a focus cue" {
    for (std.enums.values(design.Preset)) |preset| {
        var sys = System{ .theme = design.preset(preset) };
        for ([_]Part{ .tab, .body, .title, .match }) |part| {
            const inactive = sys.style(part, .{ .disabled = true });
            const current = sys.style(part, .{ .disabled = true, .selected = true, .focused = true, .pressed = true });
            var expected = sys.theme.disabledAttrs();
            try std.testing.expectEqual(expected, inactive.attrs);
            expected.underline = true;
            try std.testing.expectEqual(expected, current.attrs);
            try expect(current.fg == inactive.fg);
        }
        sys.styles.tab.remove.underline = true;
        try expect(!sys.style(.tab, .{ .disabled = true, .selected = true }).attrs.underline);
        try expect(sys.style(.body, .{ .disabled = true, .selected = true }).attrs.underline);
        try expect(!sys.style(.button, .{ .disabled = true, .selected = true }).attrs.underline);
    }
}

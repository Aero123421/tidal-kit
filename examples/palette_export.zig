//! Format the resolved theme, including any contrast adjustments, for stdout.
const std = @import("std");
const ui = @import("tidal");

pub const Format = enum { json, css, zig, c, rust, go, python, js, ts };

/// Source formats are value expressions so the caller can choose a variable
/// name, pass the theme to a widget or embed it in a larger configuration.
pub fn write(writer: anytype, format: Format, theme: ui.widgets.Theme) !void {
    const wrapper: [2][]const u8 = switch (format) {
        .json => .{ "{", "}" },
        .css => .{ ":root {\n", "}" },
        .zig => .{ "ui.widgets.Theme{ ", " }" },
        .c => .{ "(tidal_theme){ ", " }" },
        .rust => .{ "tidal_kit::Theme { ", " }" },
        .go => .{ "tidal.Theme{", "}" },
        .python => .{ "Theme(", ")" },
        .js, .ts => .{ "({ ", " })" },
    };
    try writer.writeAll(wrapper[0]);
    const names = .{ "bg", "fg", "muted", "edge", "accent", "selected" };
    const go_names = .{ "BG", "FG", "Muted", "Edge", "Accent", "Selected" };
    inline for (names, go_names, 0..) |name, go_name, i| {
        const value = @field(theme, name) & 0xffffff;
        if (i != 0 and format != .css) try writer.writeAll(if (format == .json) "," else ", ");
        switch (format) {
            .json => try writer.print("\"{s}\":\"#{x:0>6}\"", .{ name, value }),
            .css => try writer.print("  --tidal-{s}: #{x:0>6};\n", .{ name, value }),
            .zig, .c => try writer.print(".{s} = 0x{x:0>6}", .{ name, value }),
            .python => try writer.print("{s}=0x{x:0>6}", .{ name, value }),
            .go => try writer.print("{s}: 0x{x:0>6}", .{ go_name, value }),
            .rust => try writer.print("{s}: 0x{x:0>6}", .{ name, value }),
            .js, .ts => try writer.print("{s}: 0x{x:0>6}", .{ if (comptime std.mem.eql(u8, name, "selected")) "surface" else name, value }),
        }
    }
    try writer.writeAll(wrapper[1]);
    try writer.writeByte('\n');
}

test "every format exports the six actual colors with exactly one trailing newline" {
    const theme = ui.widgets.Theme{
        .bg = 0,
        .fg = 0xffffff,
        .muted = 0x010203,
        .edge = 0xabc,
        .accent = 0xa1b2c3,
        .selected = 0x456789,
    };
    const named = ".bg = 0x000000, .fg = 0xffffff, .muted = 0x010203, .edge = 0x000abc, .accent = 0xa1b2c3, .selected = 0x456789";
    const object = "({ bg: 0x000000, fg: 0xffffff, muted: 0x010203, edge: 0x000abc, accent: 0xa1b2c3, surface: 0x456789 })";
    for (std.enums.values(Format)) |format| {
        const expected: []const u8 = switch (format) {
            .json => "{\"bg\":\"#000000\",\"fg\":\"#ffffff\",\"muted\":\"#010203\",\"edge\":\"#000abc\",\"accent\":\"#a1b2c3\",\"selected\":\"#456789\"}",
            .css => ":root {\n  --tidal-bg: #000000;\n  --tidal-fg: #ffffff;\n  --tidal-muted: #010203;\n  --tidal-edge: #000abc;\n  --tidal-accent: #a1b2c3;\n  --tidal-selected: #456789;\n}",
            .zig => "ui.widgets.Theme{ " ++ named ++ " }",
            .c => "(tidal_theme){ " ++ named ++ " }",
            .rust => "tidal_kit::Theme { bg: 0x000000, fg: 0xffffff, muted: 0x010203, edge: 0x000abc, accent: 0xa1b2c3, selected: 0x456789 }",
            .go => "tidal.Theme{BG: 0x000000, FG: 0xffffff, Muted: 0x010203, Edge: 0x000abc, Accent: 0xa1b2c3, Selected: 0x456789}",
            .python => "Theme(bg=0x000000, fg=0xffffff, muted=0x010203, edge=0x000abc, accent=0xa1b2c3, selected=0x456789)",
            .js, .ts => object,
        };
        var buf: [256]u8 = undefined;
        var out = std.io.fixedBufferStream(&buf);
        try write(out.writer(), format, theme);
        try std.testing.expectEqual(expected.len + 1, out.getWritten().len);
        try std.testing.expectEqualStrings(expected, out.getWritten()[0..expected.len]);
        try std.testing.expectEqualStrings("\n", out.getWritten()[expected.len..]);
    }
}

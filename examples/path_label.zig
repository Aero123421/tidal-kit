const std = @import("std");
const ui = @import("tidal");

/// Escape what cannot be painted faithfully, but keep visible graphemes
/// together, including composed emoji and combining accents.
pub fn label(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    var out = try std.ArrayList(u8).initCapacity(a, name.len);
    errdefer out.deinit();
    var rest = name;
    while (ui.unicode.next(rest)) |g| {
        const glyph = rest[0..g.len];
        if (g.cp == ' ' and (rest.len == name.len or rest.len == g.len)) {
            try out.appendSlice("\\x20");
            try out.appendSlice(glyph[1..]);
        } else if (g.cp == 0xfffd or g.cp == '\\' or g.cp == '"' or
            (g.cp != ' ' and ui.unicode.spaceSeparator(g.cp)) or g.cp == 0x2800 or g.cp == 0x3164 or g.cp == 0xffa0)
        {
            try out.writer().print("{}", .{std.zig.fmtEscapes(glyph)});
        } else try out.appendSlice(glyph);
        rest = rest[g.len..];
    }
    return out.toOwnedSlice();
}

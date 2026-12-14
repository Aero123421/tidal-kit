//! A too-small terminal still needs a complete exit shortcut. Prefer
//! longer captions when they fit and give the last available row to the key.
const ui = @import("tidal");
const Text = []const u8;

fn line(c: ui.Canvas, y: usize, style: ui.Style, choices: []const Text) bool {
    for (choices) |text| {
        if (ui.width(text) > c.w) continue;
        _ = c.text(0, y, text, style);
        return true;
    }
    return false;
}

pub fn draw(c: ui.Canvas, title: ui.Style, sizes: []const Text, hint: ui.Style, keys: []const Text) void {
    const has_size = c.h >= 2 and line(c, 0, title, sizes);
    _ = line(c, @intFromBool(has_size), hint, keys);
}

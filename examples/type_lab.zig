//! Explore the difference between a terminal glyph, its scalar values and UTF-8.
const std = @import("std");
const ui = @import("tidal");
const chrome = @import("review/chrome.zig");

const Lab = @This();
const Text = []const u8;
const Canvas = ui.Canvas;
const Glyph = ui.unicode.Glyph;
const theme = chrome.theme;
const bg = theme.bg;
const ink = chrome.ink;
const bold = chrome.bold;
const line = chrome.line;
const part = chrome.part;

scalar: usize = 0,
field: ui.Rect = .{},
strip: ui.Rect = .{},
start: usize = 0,
unit: usize = 1,

pub fn changed(self: *Lab) void {
    self.* = .{};
}

fn inside(r: ui.Rect, x: usize, y: usize) bool {
    return x >= r.x and x - r.x < r.w and y >= r.y and y - r.y < r.h;
}

/// Both columns of a wide glyph belong to its first byte. The same scan
/// handles the real edit line and the magnified map below it.
pub fn select(self: *Lab, editor: *ui.widgets.Editor, x: usize, y: usize) bool {
    const input = inside(self.field, x, y);
    if (!input and !inside(self.strip, x, y)) return false;
    var cols = if (input) x - self.field.x else (x - self.strip.x) / self.unit;
    var at = if (input) editor.first else self.start;
    while (ui.unicode.next(editor.text()[at..])) |g| {
        if (g.width > cols) break;
        cols -= g.width;
        at += g.len;
    }
    editor.moveTo(at, false);
    self.scalar = 0;
    return true;
}

fn measure(self: *Lab, c: Canvas, text: Text, pos: usize, accent: ui.Color, mono: bool) void {
    const total = ui.width(text);
    const column = ui.width(text[0..pos]);
    // Center the selection in an overfull line. Keep the first and last
    // glyph intact even when the window starts in the middle of a wide one.
    const unit: usize = std.math.clamp((c.w - 4) / total, 4, 7);
    const room = (c.w - 4) / unit;
    const skip = @min(column -| room / 2, total -| room);
    var first: usize = 0;
    var i: usize = 0;
    while (first < skip) {
        const g = ui.unicode.next(text[i..]).?;
        first += g.width;
        i += g.len;
    }
    self.start = i;
    self.unit = unit;
    const x0 = (c.w - @min(total - first, room) * unit) / 2;
    const y = c.h / 2;
    const tint = if (mono) theme.fg else accent;
    var x = x0;
    var n = first;
    while (ui.unicode.next(text[i..])) |g| {
        const width = unit * g.width;
        if (x + width > c.w - 2) break;
        const active = i == pos;
        const wide = g.width == 2;
        const fill: ui.Color = if (active) accent else if (wide) 0x303855 else chrome.rail;
        const style = if (active) ui.Style{
            .fg = bg,
            .bg = tint,
            .attrs = .{ .bold = true, .reverse = mono },
        } else bold(if (wide) 0xe2dcff else theme.fg, fill);
        const label = if (g.cp == ' ') "·" else text[i..][0..g.len];
        if (c.h >= 5) {
            for (0..g.width) |j| {
                const ruler = part(line(c, 0), x + j * unit, unit - 1);
                var buf: [12]u8 = undefined;
                const num = std.fmt.bufPrint(&buf, "{d}", .{n + j + 1}) catch unreachable;
                ui.widgets.label(ruler, num, .center, ink(if (active) accent else theme.muted, bg));
            }
        }
        const tall = c.h >= 5;
        c.fill(.{ .x = x, .y = y - @as(usize, @intFromBool(tall)), .w = width - 1, .h = if (tall) 3 else 1 }, ' ', style);
        _ = c.text(x + (width - 1 - g.width) / 2, y, label, style);
        const center = x + (width - 2) / 2;
        if (active) c.put(center, c.h - 1, '▲', bold(accent, bg));
        if (wide and c.h >= 5) c.put(x + unit - 1, 0, '·', ink(theme.edge, bg));
        x += width;
        n += g.width;
        i += g.len;
    }
    if (first > 0) c.put(0, y, '‹', bold(theme.fg, bg));
    if (i < text.len) c.put(c.w - 1, y, '›', bold(theme.fg, bg));
    self.strip = .{ .x = c.ox + x0, .y = c.oy, .w = x - x0, .h = c.h };
}

// While editing, show the leading bits that specify the length of a UTF-8
// sequence and the payload bits of the currently selected Unicode scalar.
fn bits(c: Canvas, bytes: Text, palette: [3]u32) void {
    const unit = std.math.clamp((c.w / bytes.len - 2) / 8, 1, 3);
    const width = unit * 8;
    const gap: usize = @min(4, (c.w - width * bytes.len) / bytes.len);
    const offset = (c.w - bytes.len * (width + gap) + gap) / 2;
    const row: usize = if (c.h >= 5) 3 else 1;
    for (bytes, 0..) |byte, i| {
        const x = offset + i * (width + gap);
        var buf: [2]u8 = undefined;
        const hex = std.fmt.bufPrint(&buf, "{X:0>2}", .{byte}) catch unreachable;
        ui.widgets.label(part(line(c, 0), x, width), hex, .center, bold(theme.fg, bg));
        const prefix = if (i > 0) 2 else if (bytes.len == 1) 1 else bytes.len + 1;
        for (0..8) |j| {
            const one = byte & (@as(u8, 0x80) >> @intCast(j)) != 0;
            const tint = if (j < prefix) palette[2] else palette[0];
            const style = if (one) bold(bg, tint) else ink(theme.fg, ui.mix(chrome.rail, tint, 0.14));
            const left = x + j * unit;
            const thick = c.h >= 5;
            c.fill(.{ .x = left, .y = row - @as(usize, @intFromBool(thick)), .w = unit, .h = if (thick) 3 else 1 }, ' ', style);
            c.put(left + unit / 2, row, if (one) '1' else '0', style);
        }
    }
}

fn inspect(self: *Lab, c: Canvas, bytes: Text, g: Glyph, colors: [3]u32) void {
    const view = std.unicode.Utf8View.initUnchecked(bytes);
    var it = view.iterator();
    const count = std.unicode.utf8CountCodepoints(bytes) catch unreachable;
    self.scalar %= count;
    for (0..self.scalar) |_| _ = it.nextCodepointSlice().?;
    const source = it.nextCodepointSlice().?;
    const cp = std.unicode.utf8Decode(source) catch unreachable;
    const h = line(c, 0);
    h.clear(ink(theme.fg, chrome.rail));
    var x = 1 + h.print(1, 0, "U+{X:0>4}", .{cp}, bold(colors[0], chrome.rail));
    if (count > 1) {
        x += 2 + h.print(x + 2, 0, "{d}/{d}  ^N next", .{ self.scalar + 1, count }, ink(theme.fg, chrome.rail));
    }
    var buf: [48]u8 = undefined;
    const summary = if (c.w < 50 and count > 1)
        std.fmt.bufPrint(&buf, "{d}c  {d}B", .{ g.width, g.len }) catch unreachable
    else
        std.fmt.bufPrint(&buf, "{d} cell{s}   {d} byte{s}", .{
            g.width, if (g.width == 1) @as(Text, "") else "s",
            g.len,   if (g.len == 1) @as(Text, "") else "s",
        }) catch unreachable;
    ui.widgets.label(part(h, x + 1, h.w - x - 2), summary, .right, ink(theme.fg, chrome.rail));
    const y: usize = if (c.h >= 5) 2 else 1;
    bits(c.view(.{ .y = y, .w = c.w, .h = c.h - y }), source, colors);
    if (c.h >= 9) {
        _ = c.text(c.w / 2 - 15, c.h - 1, "■ prefix", ink(colors[2], bg));
        _ = c.text(c.w / 2 - 4, c.h - 1, "■ payload", ink(colors[0], bg));
        _ = c.text(c.w / 2 + 8, c.h - 1, "UTF-8", ink(theme.muted, bg));
    }
}

pub fn draw(self: *Lab, canvas: Canvas, editor: *ui.widgets.Editor, colors: [3]u32, bad: bool, mono: bool) void {
    const c = ui.layout.center(canvas, @min(canvas.w, 104), @min(canvas.h, 24));
    const msg = editor.text();
    const h = line(c, 0);
    _ = h.text(1, 0, "Glyph inspector", bold(theme.fg, bg));
    var buf: [64]u8 = undefined;
    const columns = ui.width(msg);
    const size = if (c.w < 50)
        std.fmt.bufPrint(&buf, "{d} col  {d} B", .{ columns, msg.len }) catch unreachable
    else
        std.fmt.bufPrint(&buf, "{d} column{s}   {d}/{d} bytes", .{ columns, if (columns == 1) @as(Text, "") else "s", msg.len, editor.storage.len }) catch unreachable;
    ui.widgets.label(part(h, 17, h.w - 18), size, .right, ink(theme.muted, bg));
    const input_y: usize = if (c.h >= 15) 2 else 1;
    const field = part(line(c, input_y), 2, c.w - 4);
    self.field = .{ .x = field.ox, .y = field.oy, .w = field.w, .h = 1 };
    var t = theme;
    t.accent = colors[0];
    line(c, input_y).clear(ink(theme.fg, theme.selected));
    c.put(0, input_y, '›', bold(colors[0], theme.selected));
    ui.widgets.field(field, editor, "Type or paste a line…", true, t);
    self.strip = .{};
    const guide_y = input_y + 1 + @as(usize, @intFromBool(c.h >= 17));
    const guide = line(c, guide_y);
    if (bad) {
        _ = guide.text(1, 0, if (c.w < 50) "One line, 512 byte limit" else "Use a single UTF-8 line within the byte limit.", ink(colors[2], bg));
    } else if (msg.len > 0) {
        _ = guide.text(1, 0, "Cell map", bold(colors[0], bg));
        ui.widgets.label(part(guide, 12, guide.w - 13), if (editor.cursor == msg.len) (if (guide.w >= 40) @as(Text, "End of line  /  last glyph") else "Last glyph") else "← → or click a glyph", .right, ink(theme.muted, bg));
    }
    if (msg.len == 0) {
        ui.widgets.label(line(c, c.h / 2), "Try e + ◌́  or  海", .center, ink(theme.muted, bg));
        return;
    }
    const pos = if (editor.cursor == msg.len) ui.unicode.previous(msg) else editor.cursor;
    const g = ui.unicode.next(msg[pos..]).?;
    const band_h: usize = if (c.h >= 19) 7 else if (c.h >= 14) 5 else 3;
    const map_y = guide_y + 1 + @as(usize, @intFromBool(c.h >= 21));
    self.measure(c.view(.{ .y = map_y, .w = c.w, .h = band_h }), msg, pos, colors[0], mono);
    const bottom = map_y + band_h + @as(usize, @intFromBool(c.h >= 12));
    self.inspect(c.view(.{ .y = bottom, .w = c.w, .h = c.h - bottom }), msg[pos..][0..g.len], g, colors);
}

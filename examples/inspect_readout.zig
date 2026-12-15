//! Inspect keeps global counts above the picture and the sampled pixel below.
//! Reserve space for the largest value so adjusting a threshold or moving the
//! cursor never evicts a label merely because a number acquired another digit.
const std = @import("std");
const ui = @import("tidal");
const Names = @import("inspect_names.zig");
const Canvas = ui.Canvas;
const Index = ui.compare.Index;
const Text = []const u8;
pub const ink = 0x102630;
pub const panel = 0x173541;
pub const paper = 0xf0f4ec;
pub const muted = 0xb4cdd0;
pub const accent = 0xffd075;
pub const crimson = 0xff997b;
pub const mint = 0x80e1c4;

pub fn style(fg: u32, bg: u32, bold: bool) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = bold } };
}

fn decimal(buf: *[16]u8, n: usize) Text {
    // The union of two images contains at most 33,554,432 coordinates.
    var start: usize = buf.len;
    var rest = n;
    while (true) {
        start -= 1;
        buf[start] = '0' + @as(u8, @intCast(rest % 10));
        rest /= 10;
        if (rest == 0) return buf[start..];
        if ((buf.len - start) % 4 == 3) {
            start -= 1;
            buf[start] = ',';
        }
    }
}

/// Returns the space left for identifying the two images. The short toolbar
/// reuses the same readout when there isn't room for a separate title row.
pub fn totals(c: Canvas, index: *const Index, bg: u32) usize {
    const stats = index.stats;
    const margin: usize = @intFromBool(c.w >= 26);
    const gap: usize = if (c.w >= 36) 3 else 1;
    const end = c.w - margin;
    const tint: u32 = if (stats.changed == 0) mint else accent;
    var digits: [16]u8 = undefined;
    const widest = decimal(&digits, stats.pixels).len;
    const changed = decimal(&digits, stats.changed);
    if (c.w < 5) {
        if (changed.len <= c.w) _ = c.text(0, 0, changed, style(tint, bg, true));
        return 0;
    }
    const spare = end -| (widest + 2 * gap + " changed".len + "T 255".len);
    // Keep room for the title before spelling out the abbreviated readouts.
    const caption = if (spare >= " Inspect".len + 8) "Threshold " else "T ";
    const x = end - caption.len - 3;
    _ = c.print(x, 0, "{s}{d}", .{ caption, index.threshold }, style(paper, bg, true));
    const right = x -| gap;
    if (right < widest) return 0;
    const percent = c.w >= 69;
    const amount_end = if (percent) right - 7 - gap else right;
    const unit = if (spare >= " Inspect".len + 11) " px changed" else if (amount_end >= widest + " changed".len) " changed" else "";
    const count = amount_end - unit.len - widest;
    _ = c.print(count + widest - changed.len, 0, "{s}{s}", .{ changed, unit }, style(tint, bg, true));
    if (percent) {
        const ratio = @as(f64, @floatFromInt(stats.changed)) * 100 / @as(f64, @floatFromInt(stats.pixels));
        var buf: [24]u8 = undefined;
        const value = if (stats.changed > 0 and ratio < 0.01)
            "<0.01%"
        else if (stats.changed < stats.pixels and ratio > 99.99)
            "<100%"
        else
            std.fmt.bufPrint(&buf, "{d:.2}%", .{ratio}) catch unreachable;
        _ = c.text(right - value.len, 0, value, style(tint, bg, true));
    }
    return count -| gap;
}

pub fn title(c: Canvas, index: *const Index, names: ?*const Names) void {
    const available = totals(c, index, ink);
    if (available <= 1) return;
    const room = c.view(.{ .x = 1, .w = available - 1, .h = 1 });
    if (names) |pair| {
        pair.draw(room, style(crimson, ink, true), style(mint, ink, true), style(paper, ink, false), style(muted, ink, false));
        return;
    }
    if (room.w < "Inspect".len) return;
    _ = room.text(0, 0, "Inspect", style(paper, ink, true));
    const label = "Alder Inlet  /  sample";
    if (c.w >= 49 and room.w >= 10 + "Sample".len)
        _ = room.text(10, 0, if (room.w >= 10 + label.len) label else "Sample", style(muted, ink, false));
}

/// Sample coordinates and channel distance are the primary result. Add both
/// color codes together, then both swatches and finally the divider position.
pub fn status(c: Canvas, index: *const Index, cursor: ui.compare.Point, wipe: ?f64, mono: bool) void {
    const normal = style(muted, panel, false);
    c.clear(normal);
    const s = index.pair.sample(cursor.x, cursor.y);
    const size = index.pair.size();
    const coord = std.fmt.count("{d}, {d}", .{ size.w - 1, size.h - 1 });
    const delta_w = "Diff 255".len;
    var x: usize = @intFromBool(c.w >= 10);
    if (c.w >= x + coord + 2 + delta_w) {
        _ = c.print(x, 0, "{d}, {d}", .{ cursor.x, cursor.y }, style(paper, panel, true));
        x += coord + 2;
    } else if (c.w >= coord + (if (s.delta() != null) @as(usize, 4) else "No pair".len)) {
        _ = c.print(0, 0, "{d},{d}", .{ cursor.x, cursor.y }, style(paper, panel, true));
        x = coord;
    }
    const mark = if (s.changed(index.threshold)) style(accent, panel, true) else normal;
    if (s.delta()) |d| {
        if (x + delta_w <= c.w) {
            _ = c.print(x, 0, "Diff {d}", .{d}, mark);
        } else if (x + 4 <= c.w) {
            _ = c.print(x, 0, "D{d}", .{d}, mark);
        }
    } else {
        const missing = if (s.before != null) "A only" else if (s.after != null) "B only" else "No pair";
        if (x + missing.len <= c.w) _ = c.text(x, 0, missing, mark);
    }
    x += delta_w + 2;
    const code = "A #FFFFFF".len;
    if (x + code * 2 + 2 > c.w) return;
    const swatches = !mono and x + (code + 2) * 2 + 2 <= c.w;
    for ([_]?u32{ s.before, s.after }, [_]u8{ 'A', 'B' }) |value, id| {
        c.put(x, 0, id, style(if (id == 'A') crimson else mint, panel, true));
        x += 2;
        if (swatches) {
            if (value) |rgb| c.put(x, 0, ' ', style(rgb, rgb, false));
            x += 2;
        }
        if (value) |rgb| {
            _ = c.print(x, 0, "#{X:0>6}", .{rgb}, style(paper, panel, false));
        } else _ = c.text(x, 0, "missing", normal);
        x += 7 + 2;
    }
    if (wipe) |position| {
        if (x + "Wipe 100%".len < c.w)
            _ = c.print(c.w - 10, 0, "Wipe {d:.0}%", .{position * 100}, normal);
    }
}

/// A single scroll position spans the keyboard guide, current CI arguments
/// and unclipped A/B names. The command row owns both exit actions.
pub const Help = struct {
    scroll: ui.virtual.Viewport = .{},
    lines: usize = 0,
    rows: usize = 0,

    pub fn handle(self: *Help, ev: ui.input.Event) bool {
        return self.scroll.handle(ev, self.lines, self.rows);
    }

    pub fn draw(self: *Help, c: Canvas, threshold: u8, names: ?*const Names, no_footer: bool) void {
        const Line = struct {
            text: []const u8,
            fg: u32 = paper,
            bold: bool = false,
            tag: ?u8 = null,
            flush: bool = false,

            fn inset(line: @This(), width: usize) usize {
                return if (line.tag != null and width >= 4) 2 else 0;
            }
        };
        const w = @min(c.w, 40);
        const pad: usize = if (w >= 32) 2 else if (w >= 22) 1 else 0;
        const width = w - 2 * pad;
        const short_keys = width < 32;
        var buf: [32]u8 = undefined;
        const command = std.fmt.bufPrint(&buf, "--check{s}--threshold {d}", .{
            if (w < "--check --threshold 255".len) "\n" else " ", threshold,
        }) catch unreachable;
        const lines = [_]Line{
            .{ .text = "Compare images", .fg = accent, .bold = true },
            .{ .text = "W Wipe     D Changes" },
            .{ .text = "A Before   B After" },
            .{ .text = if (short_keys) ", .  Threshold T −1/+1" else ", .        Threshold (T) −1 / +1" },
            .{ .text = if (short_keys) "< >  Threshold −10/+10" else "< >        Threshold −10 / +10" },
            .{ .text = if (short_keys) "[ ]  Jump to change" else "[ ]        Jump to a change" },
            .{ .text = "Change if Diff > T", .fg = muted },
            .{ .text = "Unpaired pixels count", .fg = muted },
            .{ .text = command, .fg = mint, .bold = true, .flush = width < "--check --threshold 255".len },
            .{ .text = "Tab        Next mode" },
            .{ .text = "Space      Toggle A/B" },
            .{ .text = if (short_keys) "Arrows  Slide/inspect" else "Arrows     Slide or inspect" },
            .{ .text = if (short_keys) "Shift   Larger steps" else "Shift      Take larger steps" },
            .{ .text = if (short_keys) "+ -     Zoom at cursor" else "+ -        Zoom at cursor" },
            .{ .text = if (short_keys) "0       Fit to window" else "0          Fit to window" },
            .{ .text = if (short_keys) "Drag    Slide or pan" else "Drag       Slide or pan" },
            .{ .text = if (short_keys) "Wheel / 2 clicks  Zoom" else "Wheel or double click to zoom" },
            .{ .text = if (names) |pair| pair.labels[0] else "", .tag = 'A' },
            .{ .text = if (names) |pair| pair.labels[1] else "", .tag = 'B' },
        };
        var heights: [lines.len]usize = undefined;
        self.lines = 0;
        for (lines, &heights) |line, *rows| {
            rows.* = ui.widgets.paragraphHeight(line.text, if (line.flush) w else width - line.inset(width), std.math.maxInt(usize));
            self.lines += rows.*;
        }
        const h = @min(c.h, self.lines + 2);
        const box = c.view(.{ .x = (c.w - w) / 2, .y = (c.h - h) / 2, .w = w, .h = h });
        box.clear(style(paper, panel, false));
        const top: usize = @intFromBool(h == self.lines + 2);
        self.rows = h - 2 * top - @as(usize, @intFromBool(no_footer));
        self.scroll.fit(self.lines, self.rows);
        var skip = self.scroll.first;
        var y: usize = 0;
        for (lines, heights) |line, rows| {
            if (y == self.rows) break;
            if (skip >= rows) {
                skip -= rows;
                continue;
            }
            const offset = line.inset(width);
            if (offset > 0 and skip == 0) {
                const tag = line.tag.?;
                box.put(pad, y + top, tag, style(if (tag == 'A') crimson else mint, panel, true));
            }
            const text = ui.widgets.WrappedText{ .text = line.text };
            const room = box.view(.{
                .x = if (line.flush) 0 else pad + offset,
                .y = top + y,
                .w = if (line.flush) w else width - offset,
                .h = self.rows - y,
            });
            y += text.draw(room, skip, style(line.fg, panel, line.bold));
            skip = 0;
        }
        if (no_footer) _ = box.text(pad, h - 1, "Esc", style(accent, panel, true));
    }
};

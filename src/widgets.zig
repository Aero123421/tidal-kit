//! Immediate-mode widgets. Pass a clipped Canvas view for each widget.
//! All storage belongs to the caller. Frame and animation timing stay external.
const std = @import("std");
const core = @import("core.zig");
const design = @import("design.zig");
const motion = @import("edit_motion.zig");
const palette = @import("palette.zig");
const uni = @import("unicode.zig");
const search = @import("casefold.zig");
const flow = @import("text_flow.zig");
const input = @import("input.zig");
const Canvas = core.Canvas;
const Style = core.Style;
const Color = core.Color;
const Text = []const u8;

pub const Theme = struct {
    bg: Color = 0x0b0e18,
    fg: Color = 0xf2f1fc,
    muted: Color = 0x959fbc,
    edge: Color = 0x303a55,
    accent: Color = 0x69e1e5,
    selected: Color = 0x24223d,

    /// Shared by the review pane and the signed bar chart.
    pub const dusk = Theme{
        .bg = 0x101321,
        .fg = 0xe5e8f4,
        .muted = 0x9da8ca,
        .accent = 0xffc18f,
        .selected = 0x252c45,
        .edge = 0x343e59,
    };

    pub const highContrastDark = Theme{
        .bg = 0x000000,
        .fg = 0xffffff,
        .muted = 0xbcd6ed,
        .edge = 0x626e79,
        .accent = 0x7cfff6,
        .selected = 0x101528,
    };
    pub const highContrastLight = Theme{
        .bg = 0xffffff,
        .fg = 0x081420,
        .muted = 0x30184a,
        .edge = 0x72798a,
        .accent = 0x001756,
        .selected = 0xe5f0ff,
    };

    pub fn normal(self: Theme) Style {
        return design.style(self, .text, .{});
    }

    fn bright(self: Theme) Style {
        return design.style(self, .accent, .{});
    }

    /// Reverse remains visible when the renderer omits both colors.
    pub fn focusStyle(self: Theme) Style {
        return .{ .fg = self.accent, .bg = self.bg, .attrs = .{ .bold = true, .reverse = true } };
    }

    pub fn selectionStyle(self: Theme, focused: bool) Style {
        return .{ .fg = self.accent, .bg = self.selected, .attrs = .{ .bold = true, .reverse = focused, .underline = !focused } };
    }

    /// Derive a six-color palette for RGB and standard xterm indexed output.
    /// The background stays fixed. Text needs 4.5:1 (7:1 for high contrast)
    /// on both surfaces. A progress track needs 3:1 against its fill, and
    /// in high contrast, against its background. Compute once per theme.
    pub fn fromColors(bg: Color, fg: Color, accent: Color, contrast: enum { standard, high }) palette.Error!Theme {
        return palette.derive(bg, fg, accent, contrast == .high);
    }

    /// High-contrast palettes already use a distinct muted ink. Additional
    /// terminal dimming can make it unreadable on a light surface.
    pub fn disabledAttrs(self: Theme) core.Attrs {
        if (palette.score(self.muted, &.{ self.bg, self.selected }) >= 7)
            return .{ .italic = true };
        return .{ .dim = true };
    }
};

pub const Align = enum { left, center, right };

fn row(c: Canvas, y: usize, x: usize, w: usize) Canvas {
    return c.view(.{ .x = x, .y = y, .w = w, .h = 1 });
}

const prefix = uni.fitPrefix;

/// Source text and its horizontal position. A trailing synthetic ellipsis
/// occupies a cell when clipped but is not part of the returned text.
pub fn fitLabel(str: Text, width: usize, alignment: Align) struct { x: usize, cells: usize, text: Text, clipped: bool } {
    const span = prefix(str, width, true);
    const clipped = span.bytes < str.len;
    const slack = width - span.cells -| @as(usize, @intFromBool(clipped));
    const x = switch (alignment) {
        .left => 0,
        .center => slack / 2,
        .right => slack,
    };
    return .{ .x = x, .cells = span.cells, .text = str[0..span.bytes], .clipped = clipped };
}

/// One line of text on row 0. Other cells remain untouched.
pub fn label(c: Canvas, str: Text, alignment: Align, style: Style) void {
    if (c.w == 0 or c.h == 0) return;
    const run = fitLabel(str, c.w, alignment);
    _ = c.text(run.x, 0, run.text, style);
    if (run.clipped) c.put(run.x + run.cells, 0, '…', style);
}

// Draw substitutions separately. A combining mark after a tab or newline
// must remain an orphan, not become part of the replacement arrow.
fn excerptRun(c: Canvas, origin: usize, text: Text, style: Style) usize {
    var x = origin;
    var rest = text;
    while (std.mem.indexOfAny(u8, rest, "\r\n\t")) |at| {
        x += c.text(x, 0, rest[0..at], style);
        c.put(x, 0, if (rest[at] == '\t') '⇥' else '↵', style);
        x += 1;
        rest = rest[at..];
        const skip: usize = if (std.mem.startsWith(u8, rest, "\r\n")) 2 else 1;
        rest = rest[skip..];
    }
    return x + c.text(x, 0, rest, style);
}

/// Draw a single result on row zero, using the visible width. The returned
/// layout is relative to that row. Empty views use a zero-cell budget.
/// Invalid input leaves the canvas untouched. No padding or clearing.
pub fn excerpt(c: Canvas, text: Text, hit: search.Match, normal: Style, highlight: Style) !search.Excerpt {
    const part = try search.excerpt(text, hit, if (c.h == 0) 0 else c.w);
    if (part.leading) c.put(0, 0, '…', normal);
    var x = excerptRun(c, @intFromBool(part.leading), text[part.start..part.hit_start], normal);
    x = excerptRun(c, x, text[part.hit_start..part.hit_end], highlight);
    x = excerptRun(c, x, text[part.hit_end..part.end], normal);
    if (part.trailing) c.put(x, 0, '…', if (part.hit_start == part.hit_end) highlight else normal);
    return part;
}

/// Draw a literal slash-separated path on row 0. Keep whole trailing
/// directories after …/ when possible. Git prefixes belong to the caller.
pub fn pathLabel(c: Canvas, path: Text, directory: Style, name: Style) void {
    if (c.w == 0 or c.h == 0 or path.len == 0) return;
    // Even the densest visible suffix fits in this window. Never search
    // an entire multi-megabyte line for a separator or a glyph boundary.
    const window = (c.w +| 1) *| uni.max_glyph_bytes;
    var offset = path.len -| window;
    // Back up at most one UTF-8 scalar, even for malformed input.
    const earliest = offset -| 3;
    while (offset > earliest and path[offset] & 0xc0 == 0x80) offset -= 1;
    const tail = path[offset..];
    var slash = std.mem.lastIndexOfScalar(u8, tail, '/');
    // Keep any combining marks attached to the separator.
    const base = if (slash) |i| i + uni.next(tail[i..]).?.len else 0;
    const filename = tail[base..];
    const cells = uni.width(filename);
    if (cells > c.w) {
        // If even the last separator is out of reach, the start of this
        // component is unknown. Only its distinguishing end is reliable.
        return clippedName(c, filename, cells, base != 0 or path.len == tail.len, name);
    }

    var x: usize = 0;
    var start: usize = 0;
    if (tail.len < path.len or prefix(tail[0..base], c.w - cells, false).bytes < base) {
        start = base;
        var room = c.w - cells;
        while (slash) |i| {
            const part = uni.width(tail[i..start]);
            if (part >= room) break; // reserve the ellipsis
            room -= part;
            start = i;
            slash = std.mem.lastIndexOfScalar(u8, tail[0..i], '/');
        }
        if (start < base or filename.len == 0) {
            c.put(0, 0, '…', directory);
            x = 1;
        }
    }
    x += c.text(x, 0, tail[start..base], directory);
    _ = c.text(x, 0, filename, name);
}

fn clippedName(c: Canvas, filename: Text, cells: usize, known_start: bool, style: Style) void {
    const room = c.w - 1;
    // Keep roughly a third for the end, including a short extension
    // and up to two preceding characters (often a version or serial).
    var keep = if (known_start) (room + 1) / 3 else room;
    if (std.mem.lastIndexOfScalar(u8, filename, '.')) |dot| {
        const ext = uni.width(filename[dot..]);
        if (ext <= room / 2) keep = @max(keep, @min(ext + 2, (room + 1) / 2));
    }
    var end = filename;
    var remaining = cells;
    while (remaining > keep) {
        const g = uni.next(end).?;
        if (g.len == end.len and g.width == 2 and room >= 2) break;
        remaining -= g.width;
        end = end[g.len..];
    }
    const head = if (known_start) prefix(filename, room - remaining, false) else uni.Prefix{};
    _ = c.text(0, 0, filename[0..head.bytes], style);
    c.put(head.cells, 0, '…', style);
    _ = c.text(head.cells + 1, 0, end, style);
}

/// Clear the view, draw a titled rounded border and return the inside canvas.
pub fn panel(c: Canvas, title: Text, theme: Theme) Canvas {
    return panelStyled(c, title, theme.normal(), design.style(theme, .border, .{}), theme.bright());
}

/// Paint the standard one-cell frame with separately resolved styles.
pub fn panelStyled(c: Canvas, title: Text, surface: Style, border: Style, heading: Style) Canvas {
    c.clear(surface);
    const inside = c.view(c.bounds().inset(1, 1));
    if (c.w < 2 or c.h < 2) return inside;
    for ([_]usize{ 0, c.h - 1 }) |y| c.fill(.{ .x = 1, .y = y, .w = c.w - 2, .h = 1 }, '─', border);
    for ([_]usize{ 0, c.w - 1 }) |x| c.fill(.{ .x = x, .y = 1, .w = 1, .h = c.h - 2 }, '│', border);
    c.put(0, 0, '╭', border);
    c.put(c.w - 1, 0, '╮', border);
    c.put(0, c.h - 1, '╰', border);
    c.put(c.w - 1, c.h - 1, '╯', border);
    if (title.len > 0 and c.w >= 7) {
        const n = c.w - 6;
        const span = prefix(title, n, false);
        const used = if (span.bytes < title.len) n else span.cells;
        c.put(2, 0, ' ', border);
        label(row(c, 0, 3, used), title, .left, heading);
        c.put(3 + used, 0, ' ', border);
    }
    return inside;
}

/// Borrowed, read-only text. CR, LF and CRLF end a row. A final separator
/// adds no further row. A glyph wider than the viewport becomes an ellipsis.
pub const WrappedText = struct {
    text: Text,
    /// Word wrapping drops ASCII spaces at soft breaks. Glyph wrapping
    /// preserves every space, including indentation and trailing spaces.
    wrap: flow.Wrap = .word,

    /// Count wrapped rows up to max_rows without laying out the remainder.
    pub fn height(self: WrappedText, width: usize, max_rows: usize) usize {
        return self.layout(null, width, 0, max_rows, .{});
    }

    /// Skip first_visible_row wrapped rows and return the number displayed,
    /// including blank rows. Clear the canvas first if replacing old text.
    pub fn draw(self: WrappedText, c: Canvas, first_visible_row: usize, style: Style) usize {
        return self.layout(c, c.w, first_visible_row, c.h, style);
    }

    fn layout(self: WrappedText, out: ?Canvas, width: usize, first: usize, limit: usize, style: Style) usize {
        // Each row consumes at least one byte. Keep skip and count separate
        // so a large scroll offset cannot overflow the visible limit.
        if (width == 0 or first >= self.text.len) return 0;
        var tail = self.text;
        var skip = first;
        var count: usize = 0;
        while (tail.len != 0 and count < limit) {
            const line = flow.first(tail, width, self.wrap);
            if (skip > 0) {
                skip -= 1;
            } else {
                if (out) |c| _ = c.text(0, count, if (line.ellipsis) "…" else tail[0..line.end], style);
                count += 1;
                if (count == limit) break; // Avoid scanning a run of spaces after the last visible row.
            }
            tail = tail[line.consumed(tail)..];
        }
        return count;
    }
};

/// Draw word-wrapped text, breaking between glyphs when a word does not fit.
pub fn paragraph(c: Canvas, str: Text, style: Style) usize {
    return (WrappedText{ .text = str }).draw(c, 0, style);
}

/// Measure the rows paragraph would paint, stopping at the visible limit.
pub fn paragraphHeight(str: Text, width: usize, max_rows: usize) usize {
    return (WrappedText{ .text = str }).height(width, max_rows);
}

/// Fill a button, with its label centered both horizontally and vertically.
pub fn button(c: Canvas, str: Text, focused: bool, theme: Theme) void {
    buttonState(c, str, if (focused) .focused else .normal, theme);
}

pub const ButtonState = enum {
    normal,
    focused,
    pressed,
    disabled,

    fn interaction(self: ButtonState) design.State {
        return switch (self) {
            .normal => .{},
            .focused => .{ .focused = true },
            .pressed => .{ .pressed = true },
            .disabled => .{ .disabled = true },
        };
    }
};

/// An action needs identifiable text. Blank braille, Hangul fillers and
/// the replacement glyph for isolated marks or formatting cannot supply it.
pub fn captionGlyph(cp: u21) bool {
    return switch (cp) {
        0x115f, 0x1160, 0x2800, 0x3164, 0xffa0, 0xfffd => false,
        else => !uni.spaceSeparator(cp),
    };
}

/// If an ellipsis would replace the only readable glyph, keep that glyph.
/// A null result means the caption cannot identify an action at this width.
pub fn actionCaption(str: Text, width: usize) ?Text {
    var bytes: usize = 0;
    var room = width;
    while (room != 0) {
        const glyph = uni.next(str[bytes..]) orelse break;
        if (glyph.width > room) break;
        bytes += glyph.len;
        room -= glyph.width;
        if (captionGlyph(glyph.cp)) return if (room == 0) str[0..bytes] else str;
    }
    return null;
}

test "an action needs more than leading spaces at every display width" {
    const t = std.testing;
    try t.expect(actionCaption(" \u{a0}\u{3000}", 99) == null);
    try t.expect(actionCaption("\u{2800}\u{3164}\u{115f}\u{1160}\u{ffa0}", 99) == null);
    try t.expect(actionCaption("\u{200b}\u{301}\u{200d}", 99) == null);
    try t.expect(actionCaption("\u{200b}保存", 3) != null);
    try t.expect(actionCaption("　保存", 3) == null);
    try t.expectEqualStrings("　保", actionCaption("　保存", 4).?);
    try t.expectEqualStrings(" e\u{301}", actionCaption(" e\u{301}x", 2).?);
}

/// Pressed and disabled states remain distinct without color. Reserve
/// exactly the same area and label position while the button is held.
pub fn buttonState(c: Canvas, str: Text, state: ButtonState, theme: Theme) void {
    buttonStyled(c, str, design.style(theme, .control, state.interaction()));
}

/// Keep the standard action caption and position with a resolved style.
pub fn buttonStyled(c: Canvas, str: Text, style: Style) void {
    if (c.w == 0 or c.h == 0) return;
    c.clear(style);
    label(row(c, (c.h - 1) / 2, 0, c.w), actionCaption(str, c.w) orelse str, .center, style);
}

pub fn checkboxLabelStart(str: Text, width: usize) usize {
    if (width < 3 or (str.len != 0 and actionCaption(str, width -| 4) == null)) return 2;
    return 4;
}

/// Paint a single row. Reserve the mark before fitting the caption. In one
/// or two cells, show the value itself so checked and unchecked stay distinct.
pub fn checkbox(c: Canvas, str: Text, checked: bool, state: ButtonState, theme: Theme) void {
    checkboxStyled(c, str, checked, design.style(theme, .text, state.interaction()));
}

/// Preserve the compact value marker when only one cell fits.
pub fn checkboxStyled(c: Canvas, str: Text, checked: bool, mark: Style) void {
    if (c.w == 0 or c.h == 0) return;
    const line = row(c, 0, 0, c.w);
    line.clear(mark);
    const start = checkboxLabelStart(str, line.w);
    if (start == 2) {
        line.put(0, 0, if (checked) 'x' else '-', mark);
    } else _ = line.text(0, 0, if (checked) "[x]" else "[ ]", mark);
    const text = row(line, 0, start, line.w -| start);
    label(text, actionCaption(str, text.w) orelse str, .left, mark);
}

fn tabWidth(text: Text, limit: usize) usize {
    const span = prefix(text, limit, false);
    return if (span.bytes < text.len) limit else @min(limit, span.cells +| 2);
}

/// Show a tab strip on row 0. Slide the visible range to keep the active tab.
pub fn tabs(c: Canvas, names: []const Text, active: usize, theme: Theme) void {
    if (c.w == 0 or c.h == 0) return;
    row(c, 0, 0, c.w).clear(theme.normal());
    if (names.len == 0) return;
    const current = @min(active, names.len - 1);
    var first = current;
    var space = c.w - tabWidth(names[current], c.w);
    while (first != 0 and space > 1) {
        const w = tabWidth(names[first - 1], c.w);
        if (w >= space) break;
        space -= w + 1;
        first -= 1;
    }
    var x: usize = 0;
    for (names[first..], first..) |name, i| {
        if (x >= c.w) break;
        const w = tabWidth(name, c.w - x);
        const area = row(c, 0, x, w);
        if (i == current) {
            button(area, name, true, theme);
        } else label(area, name, .center, design.style(theme, .muted, .{}));
        x +|= w +| 1;
    }
}

fn unit(value: f32) f32 {
    if (!(value > 0)) return 0;
    return @min(value, 1);
}

/// A horizontal 1/8-cell progress bar on row 0. NaN is treated as zero.
pub fn progress(c: Canvas, value: f32, theme: Theme) void {
    if (c.w == 0 or c.h == 0) return;
    const n: usize = @intFromFloat(@round(unit(value) * @as(f32, @floatFromInt(c.w)) * 8));
    const filled = @min(n / 8, c.w);
    const style = design.style(theme, .progress, .{});
    c.fill(.{ .w = filled, .h = 1 }, '█', style);
    c.fill(.{ .x = filled, .w = c.w - filled, .h = 1 }, ' ', style);
    if (filled < c.w and n % 8 != 0) c.put(filled, 0, @intCast(0x2590 - n % 8), style);
}

/// Draw the newest normalized [0, 1] samples on row 0, oldest at left.
/// A nonpositive value or NaN leaves a gap.
pub fn sparkline(c: Canvas, values: []const f32, theme: Theme) void {
    if (c.w == 0 or c.h == 0) return;
    const tail = values[values.len -| c.w..];
    const style = Style{ .fg = theme.accent, .bg = theme.bg };
    for (tail, 0..) |v, x| {
        const block: u21 = @intFromFloat(@ceil(unit(v) * 8));
        c.put(x, 0, if (block == 0) ' ' else 0x2580 + block, style);
    }
    c.fill(.{ .x = tail.len, .w = c.w - tail.len, .h = 1 }, ' ', style);
}

/// Draw one frame at (0, 0). A frame every 70–100 ms works well.
pub fn spinner(c: Canvas, frame: usize, style: Style) void {
    const frames = [_]u21{ '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' };
    c.put(0, 0, frames[frame % frames.len], style);
}

pub const Selection = struct {
    index: usize = 0,
    first: usize = 0,

    /// Clamp the index and keep it in the visible range, even after resize.
    pub fn fit(self: *Selection, count: usize, rows: usize) void {
        self.index = @min(self.index, count -| 1);
        if (rows == 0) {
            self.first = self.index;
        } else {
            self.first = @min(self.first, self.index, count -| rows);
            self.first = @max(self.first, self.index -| (rows - 1));
        }
    }

    /// Move without wrapping. Drawing a list or table will adjust first.
    pub fn move(self: *Selection, delta: isize, count: usize) void {
        const last = count -| 1;
        self.index = @min(last, self.index);
        self.index = if (delta < 0) self.index -| @abs(delta) else @min(last, self.index +| @abs(delta));
    }
};

fn scaled(a: usize, b: usize, d: usize) usize {
    const Wide = std.meta.Int(.unsigned, @bitSizeOf(usize) * 2);
    return @intCast(@as(Wide, a) * b / d);
}

/// Shared metrics for painting and hit testing a vertical scrollbar.
/// All coordinates are relative to the top of the track.
pub const Scrollbar = struct {
    top: usize,
    thumb: usize,
    travel: usize,
    last: usize,

    pub fn init(total: usize, rows: usize, first: usize) ?Scrollbar {
        if (rows == 0 or total <= rows) return null;
        const thumb = @max(1, scaled(rows, rows, total));
        const last = total - rows;
        const travel = rows - thumb;
        return .{
            .top = scaled(@min(first, last), travel, last),
            .thumb = thumb,
            .travel = travel,
            .last = last,
        };
    }

    /// Map a dragged thumb top to the first visible item. Round up so
    /// drawing the result puts the thumb on the requested cell.
    pub fn firstAt(self: Scrollbar, top: usize) usize {
        if (self.travel == 0) return 0;
        return self.last - scaled(self.travel -| top, self.last, self.travel);
    }
};

/// Draw a proportional scrollbar in the last column when content overflows.
pub fn scrollbar(c: Canvas, total: usize, first: usize, theme: Theme) void {
    if (c.w == 0) return;
    const bar = Scrollbar.init(total, c.h, first) orelse return;
    c.fill(.{ .x = c.w - 1, .w = 1, .h = c.h }, '│', design.style(theme, .border, .{}));
    c.fill(.{ .x = c.w - 1, .y = bar.top, .w = 1, .h = bar.thumb }, '┃', .{ .fg = theme.accent, .bg = theme.bg });
}

/// One row per item. Only visible items are measured and painted.
pub fn list(c: Canvas, names: []const Text, selection: *Selection, theme: Theme) void {
    listFocused(c, names, selection, theme, true);
}

/// Widths shared by the painter, keyboard checks and layout recorder.
pub fn listLayout(columns: usize, overflow: bool) struct { row: usize, label: usize } {
    const w = columns - @as(usize, @intFromBool(overflow and columns >= 3));
    // At six cells fit only the marker. Spend the seventh on padding.
    // Growing the window must never take a cell away from a caption.
    return .{ .row = w, .label = if (w <= 5) w else @max(5, w - 2) };
}

pub fn listLabelWidth(columns: usize, overflow: bool) usize {
    return listLayout(columns, overflow).label;
}

/// Keep the selected item identifiable while keyboard focus moves elsewhere.
pub fn listFocused(c: Canvas, names: []const Text, selection: *Selection, theme: Theme, focused: bool) void {
    const selected = theme.selectionStyle(focused);
    listStyled(c, names, selection, theme, .{
        .surface = theme.normal(),
        .label = theme.normal(),
        .selected_surface = selected,
        .selected_label = selected,
        .marker = selected,
    });
}

pub const ListStyles = struct {
    surface: Style,
    label: Style,
    selected_surface: Style,
    selected_label: Style,
    marker: Style,
    /// Replacement for the selected caption when there is no marker cell.
    compact_label: ?Style = null,
};

/// Resolve row styles once, retaining the same scroll window, label
/// widths and activation targets. Theme supplies the scrollbar colors.
pub fn listStyled(c: Canvas, names: []const Text, selection: *Selection, theme: Theme, styles: ListStyles) void {
    selection.fit(names.len, c.h);
    c.clear(styles.surface);
    if (c.w == 0 or c.h == 0) return;
    const layout = listLayout(c.w, names.len > c.h);
    const w = layout.row;
    const scroll = w != c.w;
    const width = layout.label;
    const pad = w - width;
    const selected_label = if (pad == 0) styles.compact_label orelse styles.selected_label else styles.selected_label;
    for (0..@min(c.h, names.len)) |y| {
        const i = y + selection.first;
        const selected = i == selection.index;
        const style = if (selected) selected_label else styles.label;
        if (selected) {
            row(c, y, 0, w).clear(styles.selected_surface);
            if (pad > 0) c.put(0, y, '›', styles.marker);
        }
        label(row(c, y, pad, width), actionCaption(names[i], width) orelse names[i], .left, style);
    }
    if (scroll) scrollbar(c, names.len, selection.first, theme);
}

pub const Column = struct {
    title: Text,
    /// Fixed cells, or zero to share remaining space with other flexible columns.
    width: usize = 0,
    alignment: Align = .left,
};

/// Draw a header and a virtualized table. Cells are row-major; the last row
/// may be incomplete. A non-null selection enables scrolling and highlighting.
pub fn table(c: Canvas, columns: []const Column, cells: []const Text, selection: ?*Selection, theme: Theme) void {
    c.clear(theme.normal());
    const count = if (columns.len == 0 or cells.len == 0) 0 else 1 + (cells.len - 1) / columns.len;
    const h = c.h -| 1;
    if (selection) |state| state.fit(count, h);
    if (columns.len == 0 or c.w == 0 or c.h == 0) return;
    const first = if (selection) |state| state.first else 0;
    const scroll = selection != null and count > h and c.w > 1;
    const w = c.w - @as(usize, @intFromBool(scroll));
    const header = Style{ .fg = theme.muted, .bg = theme.bg, .attrs = .{ .bold = true } };
    const n = @min(count, h);
    if (selection) |state| if (n != 0) {
        row(c, state.index - first + 1, 0, w).clear(theme.selectionStyle(true));
    };
    // Keep the first column readable when even the gutters would not fit.
    const visible = columns[0..@min(columns.len, (w + 1) / 2)];
    var extra = w - (visible.len - 1);
    var flex: usize = 0;
    for (visible) |col| {
        if (col.width == 0) flex += 1 else extra -|= col.width;
    }
    var x: usize = 0;
    for (visible, 0..) |col, k| {
        if (x >= w) break;
        var width = col.width;
        if (width == 0) {
            width = @max(1, extra / flex + @as(usize, @intFromBool(extra % flex != 0)));
            extra -|= width;
            flex -= 1;
        }
        width = @min(w - x, width);
        if (width == 0) continue;
        label(row(c, 0, x, width), col.title, col.alignment, header);
        for (0..n) |y| {
            const index = first + y;
            const base = index * columns.len;
            if (k >= cells.len - base) break;
            const selected = selection != null and selection.?.index == index;
            label(row(c, y + 1, x, width), cells[base + k], col.alignment, if (selected) theme.selectionStyle(true) else theme.normal());
        }
        x +|= width +| 1;
    }
    if (scroll) scrollbar(c.view(.{ .y = 1, .w = c.w, .h = h }), count, first, theme);
}

/// Single-line editor backed by caller-owned storage. Keep the buffer alive
/// for the duration of the editor and treat all fields as read-only.
pub const Editor = struct {
    storage: []u8,
    len: usize = 0,
    cursor: usize = 0,
    anchor: ?usize = null,
    /// Wrapping edit counter. Compare across an input event to distinguish
    /// a replacement of the same byte length from cursor movement.
    revision: usize = 0,
    first: usize = 0,
    last_width: usize = 0,

    pub fn init(storage: []u8) Editor {
        return .{ .storage = storage };
    }

    pub fn text(self: *const Editor) Text {
        return self.storage[0..self.len];
    }

    /// Reset the visible value. This leaves the old bytes in storage.
    pub fn clear(self: *Editor) void {
        const revision = self.revision +% @as(usize, @intFromBool(self.len != 0));
        self.* = init(self.storage);
        self.revision = revision;
    }

    /// Half-open byte range, ordered even for a backwards selection.
    pub fn selection(self: *const Editor) @import("editor.zig").Range {
        const anchor = self.anchor orelse self.cursor;
        return .{ .start = @min(anchor, self.cursor), .end = @max(anchor, self.cursor) };
    }

    /// Borrow the selected UTF-8 until the next edit. The host owns copy policy.
    pub fn selected(self: *const Editor) Text {
        const range = self.selection();
        return self.text()[range.start..range.end];
    }

    /// Select a range of UTF-8 bytes in either direction, expanding to
    /// whole grapheme clusters. Equal offsets set a left-biased caret.
    pub fn selectBytes(self: *Editor, anchor: usize, cursor: usize) error{InvalidOffset}!void {
        const sel = try motion.selection(self.text(), anchor, cursor);
        self.anchor = if (sel.anchor == sel.cursor) null else sel.anchor;
        self.cursor = sel.cursor;
        self.first = @min(self.first, sel.cursor);
    }

    /// Move to a byte offset, snapping left to a full grapheme. Set extend to
    /// keep the original anchor while moving either end of a selection.
    pub fn moveTo(self: *Editor, offset: usize, extend: bool) void {
        self.seek(motion.snap(self.text(), offset, false), extend);
    }

    // Offsets from horizontal movement or an existing selection are
    // already grapheme boundaries. Rechecking can rescan a run of flags.
    fn seek(self: *Editor, at: usize, extend: bool) void {
        const anchor = self.anchor orelse self.cursor;
        self.anchor = if (extend and anchor != at) anchor else null;
        self.cursor = at;
        self.first = @min(self.first, at);
    }

    /// Use the painted origin, but resnap if a batched edit changed the string.
    pub fn placeCaret(editor: *Editor, first: usize, bounds: core.Rect, mouse: input.Mouse, extend: bool) void {
        const value = editor.text();
        var offset = uni.snap(value, first, false);
        if (mouse.x < bounds.x) {
            editor.moveTo(motion.boundary(value, offset, true, false), extend);
            return;
        }
        const x = @min(mouse.x - bounds.x, bounds.w);
        var column: usize = 0;
        while (uni.next(value[offset..])) |g| {
            if (column + g.width > x) {
                // Dragging past the edge can advance over a clipped wide glyph.
                if (x == bounds.w and column < x) offset += g.len;
                break;
            }
            offset += g.len;
            column += g.width;
        }
        editor.moveTo(if (x == bounds.w) motion.snap(value, offset, true) else offset, extend);
    }

    fn valid(retained: Text, bytes: Text) bool {
        const view = std.unicode.Utf8View.init(bytes) catch return false;
        var it = view.iterator();
        while (it.i < bytes.len) {
            const inserted = bytes[0..it.i];
            if (!uni.validEditScalar(it.nextCodepoint().?, retained, inserted)) return false;
        }
        return true;
    }

    /// Replace the entire value atomically, accepting slices of the current
    /// value. The cursor moves to the end and selection and scroll reset.
    pub fn set(self: *Editor, bytes: Text) bool {
        if (bytes.len > self.storage.len or !valid("", bytes)) return false;
        const dest = self.storage[0..bytes.len];
        if (@intFromPtr(bytes.ptr) < @intFromPtr(dest.ptr)) {
            std.mem.copyBackwards(u8, dest, bytes);
        } else std.mem.copyForwards(u8, dest, bytes);
        self.* = .{ .storage = self.storage, .len = bytes.len, .cursor = bytes.len, .revision = self.revision +% 1 };
        return true;
    }

    // An edit can join glyphs across the cursor. Snap to the right edge of
    // the resulting cluster. Appending plain ASCII needs no rescan.
    fn snap(self: *Editor) void {
        self.cursor = motion.snap(self.text(), self.cursor, true);
        self.first = uni.snap(self.text(), @min(self.first, self.cursor), false);
    }

    /// Atomic insertion replaces a selection. Empty input is a no-op.
    /// Rejects overflow, overlap with storage, malformed
    /// UTF-8, terminal controls and directional overrides. Buffer a bracketed
    /// paste separately before passing it to this method.
    pub fn insert(self: *Editor, bytes: Text) bool {
        if (bytes.len == 0) return true;
        const range = self.selection();
        const remaining = self.len - (range.end - range.start);
        if (bytes.len > self.storage.len - remaining) return false;
        if (@intFromPtr(bytes.ptr) < @intFromPtr(self.storage.ptr) + self.storage.len and
            @intFromPtr(self.storage.ptr) < @intFromPtr(bytes.ptr) + bytes.len) return false;
        if (!valid(self.text()[0..range.start], bytes)) return false;
        const after = range.start + bytes.len;
        const new_len = remaining + bytes.len;
        const tail = self.storage[range.end..self.len];
        if (after > range.end) {
            std.mem.copyBackwards(u8, self.storage[after..new_len], tail);
        } else if (after < range.end) {
            std.mem.copyForwards(u8, self.storage[after..new_len], tail);
        }
        @memcpy(self.storage[range.start..after], bytes);
        self.len = new_len;
        self.cursor = after;
        self.anchor = null;
        self.revision +%= 1;
        if (range.start != range.end or after != self.len or bytes[0] >= 0x80) self.snap();
        return true;
    }

    fn erase(self: *Editor, start: usize, end: usize) void {
        if (start == end) return;
        std.mem.copyForwards(u8, self.storage[start..], self.storage[end..self.len]);
        self.len -= end - start;
        self.cursor = start;
        self.anchor = null;
        self.revision +%= 1;
        // Removing a suffix cannot join glyphs across the edit.
        if (start == self.len) self.first = @min(self.first, start) else self.snap();
    }

    /// Return true for a handled key. Other shortcuts remain with the app.
    /// Use insert directly if the caller needs an explicit error on overflow.
    pub fn handle(self: *Editor, key: input.Key) bool {
        const by_word = key.mods.ctrl or key.mods.alt;
        if (by_word) switch (key.code) {
            .left, .right, .backspace, .delete => {},
            else => {
                if (key.isCtrl('u')) {
                    self.clear();
                } else if (key.isCtrl('a')) {
                    self.moveTo(0, false);
                } else if (key.isCtrl('e')) {
                    self.moveTo(self.len, false);
                } else return false;
                return true;
            },
        };
        const range = self.selection();
        const extend = key.mods.shift;
        switch (key.code) {
            .char => {
                var buf: [4]u8 = undefined;
                if (key.cp > 0x10ffff) return false;
                const n = std.unicode.utf8Encode(key.cp, &buf) catch return false;
                _ = self.insert(buf[0..n]);
            },
            .home => self.moveTo(0, extend),
            .end => self.moveTo(self.len, extend),
            .left, .right => {
                const left = key.code == .left;
                const target = if (!by_word and !extend and self.anchor != null)
                    (if (left) range.start else range.end)
                else
                    motion.boundary(self.text(), self.cursor, left, by_word);
                self.seek(target, extend);
            },
            .backspace, .delete => if (self.anchor != null) {
                self.erase(range.start, range.end);
            } else {
                const target = motion.boundary(self.text(), self.cursor, key.code == .backspace, by_word);
                self.erase(@min(self.cursor, target), @max(self.cursor, target));
            },
            else => return false,
        }
        return true;
    }
};

/// Paint a horizontally scrolling input field on row 0. The focused cursor
/// inverts the entire glyph under it, including both cells of wide glyphs.
pub fn field(c: Canvas, editor: *Editor, placeholder: Text, focused: bool, theme: Theme) void {
    if (c.w == 0 or c.h == 0) return;
    const style = Style{ .fg = theme.fg, .bg = theme.selected };
    var caret = Style{ .fg = theme.accent, .bg = theme.bg, .attrs = .{ .reverse = true } };
    row(c, 0, 0, c.w).clear(style);
    const str = editor.text();
    if (str.len == 0) {
        const x: usize = if (focused) @min(2, c.w) else 0;
        label(row(c, 0, x, c.w - x), placeholder, .left, .{ .fg = theme.muted, .bg = style.bg });
        if (focused and c.grid.window_focused) {
            c.put(0, 0, ' ', caret);
            c.setEditorCursor(0, 0);
        }
        return;
    }
    if (!focused) {
        label(c, str, .left, style);
        return;
    }
    if (editor.first > editor.cursor or c.w > editor.last_width) editor.first = 0;
    editor.last_width = c.w;
    const glyph = uni.next(str[editor.cursor..]);
    const needed: usize = if (glyph) |g| g.width else 1;
    var x = uni.width(str[editor.first..editor.cursor]);
    while (x > c.w -| needed) {
        const g = uni.next(str[editor.first..]).?;
        editor.first += g.len;
        x -= g.width;
    }
    // A deletion can leave the entire value scrolled off the left edge.
    // Reclaim spare cells without moving the caret offscreen. Give a
    // forward selection priority over unselected text past the caret.
    if (editor.first != 0 and x + needed < c.w) {
        const suffix = str[editor.cursor..];
        const tail = uni.fitPrefix(suffix, c.w - x, false);
        const limit = if (tail.bytes == suffix.len) c.w - @max(1, tail.cells) else x;
        const anchor = editor.anchor orelse editor.cursor;
        while (editor.first != 0) {
            const target = if (anchor < editor.first) c.w - needed else limit;
            if (x >= target) break;
            const before = motion.previousGlyph(str, editor.first);
            const width = uni.next(str[before..]).?.width;
            if (x + width > target) break;
            editor.first = before;
            x += width;
        }
    }
    _ = c.text(0, 0, str[editor.first..], style);
    if (editor.anchor != null) {
        const range = editor.selection();
        const start = @max(range.start, editor.first);
        if (start < range.end) {
            const left = uni.width(str[editor.first..start]);
            _ = c.text(left, 0, str[start..range.end], theme.selectionStyle(false));
            caret.attrs.underline = editor.cursor == range.start;
        }
    }
    if (!c.grid.window_focused) return;
    if (glyph != null and needed <= c.w) {
        _ = c.text(x, 0, str[editor.cursor..][0..glyph.?.len], caret);
    } else c.put(x, 0, ' ', caret);
    c.setEditorCursor(x, 0);
}

const expect = std.testing.expect;

test "widgets stay inside tiny and empty views" {
    var grid = try core.Grid.init(std.testing.allocator, 12, 8);
    defer grid.deinit();
    const root = grid.canvas();
    const names = [_]Text{ "あ", "x", "WIDE", "👩‍💻", "" };
    var selection = Selection{ .index = 50 };
    var storage: [48]u8 = undefined;
    var editor = Editor.init(&storage);
    try expect(editor.insert("世界🛰️！"));
    for (0..7) |h| for (0..11) |w| {
        root.clear(.{});
        const c = root.view(.{ .x = 1, .y = 1, .w = w, .h = h });
        _ = panel(c, "日本語題名", .{});
        button(c, "yes", true, .{});
        tabs(c, &names, 999, .{});
        list(c, &names, &selection, .{});
        table(c, &.{ .{ .title = "A" }, .{ .title = "B", .width = 2 } }, &names, &selection, .{});
        progress(c, std.math.nan(f32), .{});
        sparkline(c, &.{ std.math.inf(f32), -1, 0, 1, 0.5 }, .{});
        spinner(c, w, .{});
        scrollbar(c, std.math.maxInt(usize), std.math.maxInt(usize), .{});
        _ = paragraph(c, "abc  hello\r\n日本語\n\xff", .{});
        field(c, &editor, "", true, .{});
        for (0..root.h) |y| for (0..root.w) |x| {
            if (x == 0 or x > w or y == 0 or y > h) try expect(root.get(x, y).style.bg == 0);
        };
    };
}

fn checkPath(width: usize, path: Text, dirs: Text, file: Text) !void {
    var grid = try core.Grid.init(std.testing.allocator, width + 2, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const directory = Style{ .fg = 1 };
    const name = Style{ .fg = 2, .attrs = .{ .bold = true } };
    pathLabel(row(c, 0, 1, width), path, directory, name);
    const x = c.text(1, 1, dirs, directory);
    const n = c.text(1 + x, 1, file, name);
    try expect(x + n == uni.width(dirs) + uni.width(file) and x + n <= width);
    for (0..c.w) |i| try expect(c.get(i, 0).eql(c.get(i, 1)));
}

test "path label keeps distinguishing directory components, literal prefixes and exact fits" {
    try checkPath(12, "b/a/index.ts", "b/a/", "index.ts");
    try checkPath(20, "b/packages/0/nested/index.ts", "…/0/nested/", "index.ts");
    try checkPath(20, "b/packages/1/nested/index.ts", "…/1/nested/", "index.ts");
    try checkPath(18, "b/packages/1/nested/index.ts", "…/nested/", "index.ts");
    try checkPath(10, "b/packages/1/nested/index.ts", "…/", "index.ts");
    try checkPath(8, "b/packages/1/nested/index.ts", "", "index.ts");
    try checkPath(12, "src/\x1b\\t\xff", "src/", "�\\t�");
    try checkPath(12, "a/\u{301}x", "a/\u{301}", "x");
}

test "path label clips filenames between glyphs and retains the distinguishing end" {
    try checkPath(23, "reports/diff-report-1.20260114.json", "", "diff-report-1.2…14.json");
    try checkPath(9, "dir/👩🏽‍💻e\u{301}xylong猫.ts", "", "👩🏽‍💻e\u{301}xy….ts");
    try checkPath(10, "very/long/道/犬.ts", "…/道/", "犬.ts");
    try checkPath(3, "資料", "", "…料");
    try checkPath(1, "資料", "", "…");
    try checkPath(1, "src/", "…", "");
    try checkPath(0, "資料", "", "");
    try checkPath(5, "", "", "");
    try checkPath(10, "a" ** 8192 ++ "/index.ts", "…/", "index.ts");
    try checkPath(10, "a" ** 8192 ++ "1234.json", "", "…1234.json");
}

test "word wrapping, clipped alignment and fractional bars" {
    var grid = try core.Grid.init(std.testing.allocator, 6, 5);
    defer grid.deinit();
    const c = grid.canvas();
    try expect(paragraph(c, "A B CCCC\r\n\n猫", .{}) == 4);
    try expect(c.get(0, 1).cp == 'C' and c.get(0, 3).cp == '猫');
    label(row(c, 4, 0, 6), "日本語です", .right, .{});
    try expect(c.get(1, 4).cp == '日' and c.get(5, 4).cp == '…');
    progress(c, 0.25, .{});
    try expect(c.get(0, 0).cp == '█' and c.get(1, 0).cp == '▌' and c.get(2, 0).cp == ' ');
    sparkline(c, &.{ 0, 0.1, 1 }, .{});
    try expect(c.get(0, 0).cp == ' ' and c.get(1, 0).cp == '▁' and c.get(2, 0).cp == '█');
}

test "glyph wrapping keeps spaces, hard breaks and complete clusters" {
    const t = std.testing;
    const max = std.math.maxInt(usize);
    var grid = try core.Grid.init(t.allocator, 3, 6);
    defer grid.deinit();
    const c = grid.canvas();
    c.fill(c.bounds(), '#', .{});
    const block = WrappedText{ .text = "a   b\r\n\r👩‍💻e\u{301}\n海\r", .wrap = .glyph };
    try t.expectEqual(5, block.height(3, max));
    try t.expectEqual(5, block.draw(c, 0, .{}));
    try t.expectEqual(' ', c.get(2, 0).cp);
    try t.expectEqual(' ', c.get(0, 1).cp);
    try t.expectEqual('b', c.get(1, 1).cp);
    try t.expectEqual('#', c.get(0, 2).cp);
    try t.expect(c.get(0, 3).tail.wide and c.get(1, 3).cp == 0);
    try t.expectEqual(0x301, c.get(2, 3).tail.a);
    try t.expectEqual('海', c.get(0, 4).cp);
    try t.expectEqual('#', c.get(0, 5).cp);
    try t.expectEqual(0, block.draw(c, max, .{}));
    const single = WrappedText{ .text = "海\r\n", .wrap = .glyph };
    try t.expectEqual(1, single.draw(c.view(.{ .w = 1, .h = 3 }), 0, .{}));
    try t.expectEqual('…', c.get(0, 0).cp);
    try t.expectEqual(1, paragraphHeight(single.text, 1, max));
    try t.expectEqual(2, paragraph(c, "a   b", .{}));
    try t.expectEqual('b', c.get(0, 1).cp);
}

test "wrapped height limits and scrolled slices match complete paintings" {
    const t = std.testing;
    const max = std.math.maxInt(usize);
    var full = try core.Grid.init(t.allocator, 12, 96);
    defer full.deinit();
    var window = try core.Grid.init(t.allocator, 14, 9);
    defer window.deinit();
    var random = std.Random.DefaultPrng.init(0xd31ca);
    const r = random.random();
    const tokens = [_]Text{ "a", " ", "  ", "b", "海", "e\u{301}", "👩‍💻", "\r", "\n", "\r\n", "\xff" };
    var bytes: [96]u8 = undefined;
    for (0..300) |_| {
        var len: usize = 0;
        for (0..r.uintAtMost(usize, 40)) |_| {
            const token = tokens[r.uintLessThan(usize, tokens.len)];
            if (token.len > bytes.len - len) break;
            @memcpy(bytes[len..][0..token.len], token);
            len += token.len;
        }
        const width = r.uintAtMost(usize, full.w);
        const limit = r.uintAtMost(usize, 7);
        const style = Style{ .bg = 7, .attrs = .{ .underline = true } };
        inline for (.{ .word, .glyph, .prose }) |mode| {
            const block = WrappedText{ .text = bytes[0..len], .wrap = mode };
            const total = block.height(width, max);
            const first = r.uintAtMost(usize, total + 1);
            const all = full.canvas().view(.{ .w = width, .h = full.h });
            const part = window.canvas().view(.{ .x = 1, .y = 1, .w = width, .h = limit });
            all.clear(.{});
            window.canvas().clear(.{});
            try t.expectEqual(total, block.draw(all, 0, style));
            try t.expectEqual(@min(total, limit), block.height(width, limit));
            try t.expectEqual(@min(total -| first, limit), block.draw(part, first, style));
            for (0..limit) |y| for (0..width) |x| {
                try t.expect(part.get(x, y).eql(all.get(x, first + y)));
            };
            try t.expect(window.canvas().get(0, 1).eql(.{}) and window.canvas().get(width + 1, 1).eql(.{}));
        }
    }
}

test "virtualized rows, partial rows, shrinking and empty selection" {
    var grid = try core.Grid.init(std.testing.allocator, 12, 3);
    defer grid.deinit();
    const c = grid.canvas();
    const items = [_]Text{ "a", "1", "b", "2", "c", "3", "d" };
    var s = Selection{};
    s.move(std.math.maxInt(isize), items.len);
    list(c, &items, &s, .{});
    try expect(s.index == 6 and s.first == 4 and c.get(2, 2).cp == 'd');
    table(c, &.{ .{ .title = "label" }, .{ .title = "id", .width = 2, .alignment = .right } }, &items, &s, .{});
    try expect(s.index == 3 and s.first == 2 and c.get(10, 1).cp == '3' and c.get(0, 2).cp == 'd');
    s.move(std.math.minInt(isize), items.len);
    s.fit(0, 0);
    try expect(s.first == 0 and s.index == 0);
}

test "editor validates atomically, navigates glyphs and scrolls" {
    var storage: [32]u8 = undefined;
    var e = Editor.init(&storage);
    try expect(e.insert("A海e\u{301}"));
    try expect(!e.insert("\x1b[32m") and !e.insert("\xff") and !e.insert("\u{202e}") and !e.insert(" " ** 33));
    try expect(!e.insert(e.text()));
    try expect(e.handle(.{ .code = .backspace }));
    try std.testing.expectEqualStrings("A海", e.text());
    try expect(e.handle(.{ .code = .left }));
    try expect(e.handle(.{ .code = .char, .cp = '猫' }));
    try std.testing.expectEqualStrings("A猫海", e.text());
    var grid = try core.Grid.init(std.testing.allocator, 3, 1);
    defer grid.deinit();
    const c = grid.canvas();
    field(c, &e, "", true, .{});
    try expect(c.get(0, 0).cp == '海' and c.get(0, 0).style.fg == (Theme{}).accent and c.get(0, 0).style.attrs.reverse);
    try expect(e.handle(.{ .code = .delete }));
    try std.testing.expectEqualStrings("A猫", e.text());
    try expect(e.handle(.{ .code = .char, .cp = 'u', .mods = .{ .ctrl = true } }));
    try expect(!e.handle(.{ .code = .tab }) and e.text().len == 0);
}

test "keys traverse a long line of flags while public byte offsets still snap" {
    const flags = "🇨🇦" ** 2048;
    var storage: [flags.len]u8 = undefined;
    var e = Editor.init(&storage);
    try expect(e.set(flags));
    const mid = flags.len / 2;
    e.moveTo(mid + 5, false);
    try expect(e.cursor == mid);
    try e.selectBytes(mid + 4, mid + 4);
    try expect(e.cursor == mid);
    e.moveTo(std.math.maxInt(usize), false);
    var pos: usize = flags.len;
    while (pos > 0) : (pos -= 8) {
        try expect(e.handle(.{ .code = .left, .mods = .{ .shift = true } }));
        try expect(e.cursor == pos - 8 and e.anchor == flags.len);
    }
    while (pos < flags.len) : (pos += 8) {
        try expect(e.handle(.{ .code = .right, .mods = .{ .shift = true } }));
        try expect(e.cursor == pos + 8);
    }
    try expect(e.anchor == null);
}

test "editor cursor and scroll stay on glyph boundaries through mixed edits" {
    var grid = try core.Grid.init(std.testing.allocator, 16, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var storage: [80]u8 = undefined;
    var editor = Editor.init(&storage);
    var rng = std.Random.DefaultPrng.init(0x819bb0);
    const random = rng.random();
    const keys = [_]input.Code{ .home, .end, .left, .right, .delete, .backspace };
    const parts = [_]Text{ "a", "日", "👩", "🏽", "🇯", "🇵", "\u{301}", "\u{200d}", "💻", "1️⃣", "कि", "ಷ", "क्षि", "\u{d4e}", "a\u{301}" };
    for (0..1200) |_| {
        if (random.boolean()) {
            _ = editor.handle(.{ .code = keys[random.uintLessThan(usize, keys.len)], .mods = .{ .shift = random.boolean() } });
        } else {
            _ = editor.insert(parts[random.uintLessThan(usize, parts.len)]);
        }
        const w = 1 + random.uintLessThan(usize, c.w);
        field(row(c, 0, 0, w), &editor, "", true, .{});
        try expect(std.unicode.utf8ValidateSlice(editor.text()));
        try expect(editor.first <= editor.cursor and editor.cursor <= editor.len);
        if (editor.anchor) |anchor| try expect(anchor <= editor.len and uni.snap(editor.text(), anchor, false) == anchor);
        var i: usize = 0;
        while (i < editor.first) i += uni.next(editor.text()[i..]).?.len;
        try expect(i == editor.first);
        while (i < editor.cursor) i += uni.next(editor.text()[i..]).?.len;
        try expect(i == editor.cursor);
        try expect(uni.width(editor.text()[editor.first..editor.cursor]) < w);
    }
}

test "single-line field keeps voiced kana and joined emoji intact across edits and resize" {
    var storage: [128]u8 = undefined;
    var e = Editor.init(&storage);
    try expect(e.insert("A🇯🇵ｶﾞ🧑🏾‍🤝‍🧑🏻"));
    var grid = try core.Grid.init(std.testing.allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    try expect(e.handle(.{ .code = .left }));
    field(row(c, 0, 0, 2), &e, "", true, .{});
    try expect(c.get(0, 0).cp == '🧑' and c.get(1, 0).cp == 0);
    try expect(e.handle(.{ .code = .backspace }));
    try std.testing.expectEqualStrings("A🇯🇵🧑🏾‍🤝‍🧑🏻", e.text());
    field(c, &e, "", true, .{});
    try expect(c.get(3, 0).cp == '🧑' and c.get(3, 0).style.attrs.reverse);
    try expect(e.handle(.{ .code = .delete }));
    try std.testing.expectEqualStrings("A🇯🇵", e.text());
    try expect(e.insert("ﾊ") and e.insert("ﾟ"));
    try expect(e.handle(.{ .code = .left }) and e.cursor == "A🇯🇵".len);
}

test "contrast themes keep text at 7:1 and borders and progress at 3:1" {
    const ratio = @import("testing.zig").contrastRatio;
    for ([_]Theme{ Theme.highContrastDark, Theme.highContrastLight }) |t| {
        for ([_]@import("renderer.zig").Mode{ .rgb, .indexed }) |mode| {
            for ([_]Color{ t.fg, t.muted, t.accent }) |ink| {
                try expect(ratio(ink, t.bg, mode).? >= 7);
                try expect(ratio(ink, t.selected, mode).? >= 7);
            }
            try expect(ratio(t.edge, t.bg, mode).? >= 3);
            try expect(ratio(t.edge, t.accent, mode).? >= 3);
        }
    }
}

test "scrollbar inverse maps each thumb position back to its painted cell" {
    try expect(Scrollbar.init(8, 8, 0) == null and Scrollbar.init(8, 0, 0) == null);
    for (1..24) |rows| {
        for ([_]usize{ rows + 1, rows * 2, 200, std.math.maxInt(usize) }) |total| {
            const bar = Scrollbar.init(total, rows, total).?;
            try expect(bar.top + bar.thumb == rows);
            for (0..bar.travel + 1) |y| {
                const first = bar.firstAt(y);
                try expect(first <= total - rows);
                try expect(Scrollbar.init(total, rows, first).?.top == y);
            }
        }
    }
}

test "single-line selections move by glyph and replacement validates before erasing" {
    const t = std.testing;
    const initial = "a海e\u{301}👩‍💻z";
    var bytes: [initial.len]u8 = undefined;
    var e = Editor.init(&bytes);
    try expect(e.insert(initial));
    try expect(e.handle(.{ .code = .left }));
    const shift_left = input.Key{ .code = .left, .mods = .{ .shift = true } };
    try expect(e.handle(shift_left));
    try t.expectEqualStrings("👩‍💻", e.selected());
    try expect(e.handle(shift_left));
    try t.expectEqualStrings("e\u{301}👩‍💻", e.selected());
    const rev = e.revision;
    for ([_]Text{ "123456789012345", "\xff", "\n", e.selected() }) |bad| {
        try expect(!e.insert(bad) and e.revision == rev);
        try t.expectEqualStrings(initial, e.text());
        try t.expectEqualStrings("e\u{301}👩‍💻", e.selected());
    }
    try expect(e.insert("Q"));
    try t.expectEqualStrings("a海Qz", e.text());
    try expect(e.selected().len == 0 and e.revision != rev);
    try expect(e.handle(shift_left) and e.insert("hello"));
    try t.expectEqualStrings("a海helloz", e.text());
    try expect(e.handle(.{ .code = .home, .mods = .{ .shift = true } }));
    try t.expectEqualStrings("a海hello", e.selected());
    try expect(e.handle(.{ .code = .right }) and e.cursor == "a海hello".len and e.selected().len == 0);
    e.moveTo(2, false);
    try expect(e.cursor == 1);
    try expect(e.handle(.{ .code = .end, .mods = .{ .shift = true } }));
    try t.expectEqualStrings("海helloz", e.selected());
    try expect(e.handle(.{ .code = .left }) and e.cursor == 1 and e.selected().len == 0);
    try expect(e.handle(.{ .code = .right, .mods = .{ .shift = true } }));
    try expect(e.handle(.{ .code = .delete }));
    try t.expectEqualStrings("ahelloz", e.text());
    try expect(e.handle(.{ .code = .char, .cp = 'e', .mods = .{ .ctrl = true } }) and e.cursor == e.len);
    try expect(e.handle(shift_left));
    try expect(e.handle(.{ .code = .char, .cp = 'a', .mods = .{ .ctrl = true } }) and e.cursor == 0 and e.selected().len == 0);
    try expect(e.handle(.{ .code = .end, .mods = .{ .shift = true } }));
    try expect(e.handle(.{ .code = .backspace }) and e.len == 0);
}

test "single-line highlight clips to whole visible glyphs and preserves the caret" {
    var bytes: [64]u8 = undefined;
    var e = Editor.init(&bytes);
    try expect(e.insert("abc海水"));
    var grid = try core.Grid.init(std.testing.allocator, 10, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const narrow = row(c, 0, 1, 4);
    c.put(5, 0, '!', .{});
    e.moveTo(3, false);
    e.moveTo(e.len, true);
    field(narrow, &e, "", true, .{});
    try expect(narrow.get(0, 0).cp == '水' and narrow.get(1, 0).cp == 0);
    try expect(narrow.get(0, 0).style.attrs.underline and narrow.get(1, 0).style.attrs.underline);
    try expect(narrow.get(2, 0).style.attrs.reverse and c.get(5, 0).cp == '!');
    e.moveTo(e.len, false);
    e.moveTo(3, true);
    field(narrow, &e, "", true, .{});
    try expect(narrow.get(0, 0).style.attrs.reverse and narrow.get(0, 0).style.attrs.underline);
    try expect(narrow.get(3, 0).style.attrs.underline and c.get(5, 0).cp == '!');
    field(row(c, 0, 0, 1), &e, "", true, .{});
    try expect(c.get(0, 0).cp == ' ' and c.get(0, 0).style.attrs.reverse);
    field(c, &e, "", true, .{});
    try expect(c.get(0, 0).cp == 'a' and !c.get(2, 0).style.attrs.underline);
    try expect(c.get(3, 0).style.attrs.underline and c.get(6, 0).style.attrs.underline);
}

test "single-line scroll reveals the retained prefix and forward selection" {
    var g = try core.Grid.init(std.testing.allocator, 5, 1);
    defer g.deinit();
    var storage: [64]u8 = undefined;
    var e = Editor.init(&storage);
    const c = g.canvas();
    for ([_]Text{ "海空", "e\u{301} 🧑‍💻", "abc ", "🇯🇵🇨🇦" }) |kept| {
        try expect(e.set(kept) and e.insert("山川"));
        field(c, &e, "", true, .{});
        for (0..2) |_| {
            try expect(e.handle(.{ .code = .backspace }));
            field(c, &e, "", true, .{});
        }
        try std.testing.expectEqualStrings(kept, e.text());
        try expect(e.first == 0 and g.text_cursor.?.x == 4);
        try expect(c.get(0, 0).cp == uni.next(kept).?.cp);
    }
    const narrow = c.view(.{ .w = 4, .h = 1 });
    try expect(e.set("123456789海空XY"));
    field(narrow, &e, "", true, .{});
    try e.selectBytes(9, 12);
    field(narrow, &e, "", true, .{});
    try expect(narrow.get(0, 0).cp == '海' and narrow.get(0, 0).style.attrs.underline);
    try expect(narrow.get(2, 0).cp == '空' and g.text_cursor.?.x == 2);
}

test "field reclaims a long cluster after deleting the scrolled suffix" {
    const marks = "\u{301}" ** 512;
    const tail = "👩🏻‍❤‍💋‍👨🏾";
    const kept = "A" ++ marks ++ tail;
    const value = kept ++ ("z" ** 256);
    var storage: [value.len]u8 = undefined;
    var e = Editor.init(&storage);
    var g = try core.Grid.init(std.testing.allocator, 80, 1);
    defer g.deinit();
    const c = g.canvas();
    try expect(e.set(value));
    field(c, &e, "", true, .{});
    try expect(e.first > kept.len);
    try e.selectBytes(kept.len, value.len);
    try expect(e.handle(.{ .code = .backspace }));
    field(c, &e, "", true, .{});
    try std.testing.expectEqualStrings(kept, e.text());
    try std.testing.expectEqualStrings(("\u{301}" ** 77) ++ tail, e.text()[e.first..]);
    try expect(c.get(76, 0).cp == 0xfffd and c.get(77, 0).cp == '👩');
    try expect(g.text_cursor.?.x == 79);
    try expect(e.handle(.{ .code = .left }) and e.cursor == kept.len - tail.len);
    try expect(e.handle(.{ .code = .left }) and e.cursor == 0);
}

test "list labels retain all five cells when a marker appears" {
    for ([_]bool{ false, true }) |scroll| {
        var previous: usize = 0;
        for (0..core.Grid.max_axis + 1) |width| {
            const available = listLabelWidth(width, scroll);
            try std.testing.expect(available >= previous and available <= width);
            previous = available;
        }
        for (5..8) |width| {
            try std.testing.expectEqual(5, listLabelWidth(width + @intFromBool(scroll), scroll));
        }
    }
}

test "excerpt paints controls separately from orphan marks and highlights wide cells" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 11, 2);
    defer grid.deinit();
    const c = grid.canvas();
    c.put(8, 0, '#', .{});
    c.put(1, 1, '#', .{});
    const text = "a\r\n\u{301}\t海b";
    const hit = search.Match{ .start = 6, .end = 9 };
    const accent = Style{ .attrs = .{ .underline = true } };
    const area = c.view(.{ .x = 1, .w = 10, .h = 2 });
    const part = try excerpt(area, text, hit, .{}, accent);
    try t.expectEqual(try search.excerpt(text, hit, 10), part);
    try t.expectEqual(7, part.cells);
    for ([_]u21{ 'a', '↵', 0xfffd, '⇥', '海', 0, 'b', '#' }, 0..) |cp, i| {
        try t.expectEqual(cp, area.get(i, 0).cp);
        try t.expectEqual(i >= 4 and i < 6, area.get(i, 0).style.attrs.underline);
    }
    try t.expectEqual('#', area.get(0, 1).cp);
    const tiny = try excerpt(area.view(.{ .w = 1, .h = 1 }), text, hit, .{}, accent);
    try t.expectEqual(1, tiny.highlight_end);
    try t.expectEqual('…', area.get(0, 0).cp);
    try t.expect(area.get(0, 0).style.attrs.underline);
    const hidden = try excerpt(area.view(.{ .w = 10 }), text, hit, .{}, accent);
    try t.expect(hidden.cells == 0 and !hidden.full_hit);
}

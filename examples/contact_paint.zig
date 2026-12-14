//! Space for images comes first. All labels and actions are terminal cells
//! so keyboard use and selection survive switching to monochrome.
const std = @import("std");
const ui = @import("tidal");
const View = @import("contact_view.zig");
const Canvas = ui.Canvas;
const Text = []const u8;

const paper = 0xe8e6dd;
const card = 0xfbfaf6;
const ink = 0x1b2429;
const gray = 0x505952;
const orange = 0xb52e0d;
const dark = 0x162027;
const mint = 0x90ebcd;

fn style(fg: ui.Color, bg: ui.Color) ui.Style {
    return .{ .fg = fg, .bg = bg };
}

fn bold(fg: ui.Color, bg: ui.Color) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = true } };
}

fn line(c: Canvas, x: usize, y: usize, w: usize) Canvas {
    return c.view(.{ .x = x, .y = y, .w = w, .h = 1 });
}

pub fn page(c: Canvas, count: usize, index: usize, first: usize, preview: bool) ?ui.layout.Tiles {
    if (c.w < 20 or c.h < 6) return null;
    const pad: usize = @intFromBool(c.h >= 21);
    const inset: usize = if (c.w >= 80) 2 else 1;
    const area = ui.Rect{
        .x = inset,
        .y = 1 + pad,
        .w = c.w - 2 * inset,
        .h = c.h - 3 - 2 * pad,
    };
    var options = ui.layout.Tiles.Options{
        .min_width = 25,
        .min_height = 6,
        .gap_x = if (c.w >= 80) 2 else 1,
        .gap_y = 1,
        .max_columns = if (preview) 1 else @min(count, 4),
        .max_rows = if (preview) 1 else 2,
        .first = first,
        .reveal = index,
    };
    const tiles = ui.layout.Tiles.init(area, count, options);
    if (tiles.rows <= 1 or count > tiles.columns) return tiles;
    // A short argument list can use the whole height of the window.
    options.max_rows = 1;
    return ui.layout.Tiles.init(area, count, options);
}

pub fn tooSmall(c: Canvas) void {
    c.clear(style(ink, paper));
    _ = ui.widgets.paragraph(c, "Resize to 20×6. q quits.", bold(ink, paper));
}

fn heading(view: *View, c: Canvas) void {
    c.clear(style(ink, paper));
    var buf: [68]u8 = undefined;
    const counter = std.fmt.bufPrint(&buf, "{d}/{d}", .{ view.index + 1, view.list.values.len }) catch unreachable;
    const margin: usize = if (c.w >= 80) 2 else 1;
    const space = c.w - counter.len - margin;
    _ = c.text(space, 0, counter, bold(ink, paper));
    if (view.missed) |index| {
        const room = space - margin - 1;
        const message = if (room >= 18)
            std.fmt.bufPrint(&buf, "Mark skipped  #{d}", .{index + 1}) catch unreachable
        else if (room >= 10)
            std.fmt.bufPrint(&buf, "Skip #{d}", .{index + 1}) catch unreachable
        else
            std.fmt.bufPrint(&buf, "! #{d}", .{index + 1}) catch unreachable;
        _ = c.text(margin, 0, message, bold(orange, paper));
        return;
    }
    var mark_buf: [30]u8 = undefined;
    var limit = space;
    if (view.marks != 0 or c.w >= 37) {
        const marked = if (space >= 22)
            std.fmt.bufPrint(&mark_buf, "{d} marked", .{view.marks}) catch unreachable
        else
            std.fmt.bufPrint(&mark_buf, "+{d}", .{view.marks}) catch unreachable;
        limit -= marked.len + 2;
        _ = c.text(limit, 0, marked, if (view.marks > 0) bold(orange, paper) else style(gray, paper));
    }
    const room = limit - margin - 1;
    const title: Text = if (view.preview)
        (if (room >= 7) "Preview" else "P")
    else if (room >= 13) "Contact sheet" else if (room >= 4) "Grid" else "G";
    _ = c.text(margin, 0, title, bold(ink, paper));
}

fn problem(err: anyerror) Text {
    return switch (err) {
        error.UnsupportedPng => "Unsupported PNG",
        error.InvalidPng => "Invalid PNG",
        error.AnimatedPng => "Animated PNG",
        error.ImageTooLarge => "Image too large",
        error.FileNotFound => "File not found",
        error.AccessDenied => "Access denied",
        error.ExpectedRegularFile, error.IsDir => "Not a file",
        else => @errorName(err),
    };
}

fn picture(view: *View, c: Canvas, frame: ui.app.Frame, index: usize) void {
    const image = c.view(.{ .w = c.w, .h = c.h - 1 });
    const selected = view.index == index;
    const marked = view.marked[index];
    const caption = line(c, 0, c.h - 1, c.w);
    const bg: ui.Color = if (selected) orange else if (marked) dark else card;
    const fg: ui.Color = if (selected or marked) card else ink;
    var text = if (selected) bold(fg, bg) else style(fg, bg);
    text.attrs.reverse = frame.mode == .mono and selected;
    if (view.held) |held| {
        if (held == .card and held.card == index) text.attrs.underline = true;
    }
    caption.clear(text);
    caption.put(0, 0, if (selected) '▸' else ' ', text);
    var num_buf: [8]u8 = undefined;
    const id = std.fmt.bufPrint(&num_buf, "{d:0>2}", .{index + 1}) catch unreachable;
    var number = text;
    if (marked and !selected) number.fg = mint;
    if (!selected and !marked) number.fg = gray;
    _ = caption.text(1, 0, id, number);
    if (marked) caption.put(2 + id.len, 0, '+', number);
    const start = id.len + @as(usize, if (marked) 4 else 2);
    ui.widgets.label(line(caption, start, 0, caption.w -| start), std.fs.path.basename(view.list.labels[index]), .left, text);

    var message: Text = "Loading…";
    const result = view.find(index);
    if (result) |item| {
        if (item.bitmap) |bitmap| {
            frame.image(image, bitmap.image(), .{ .fit = .contain, .background = dark });
            view.painted[index - view.tiles.?.first] = true;
            return;
        }
        message = problem(item.failure orelse error.InvalidPng);
    }
    image.clear(style(ink, card));
    const note = line(image, 1, image.h / 2, image.w -| 2);
    ui.widgets.label(note, message, .center, if (result == null) style(gray, card) else bold(orange, card));
}

fn details(view: *View, c: Canvas) void {
    c.clear(style(ink, paper));
    var buf: [68]u8 = undefined;
    var meta: Text = "";
    if (view.find(view.index)) |item| {
        if (item.bitmap != null) {
            meta = if (c.w >= 52)
                std.fmt.bufPrint(&buf, "{d}×{d}  {d} KiB", .{ item.width, item.height, (item.size + 1023) / 1024 }) catch unreachable
            else
                std.fmt.bufPrint(&buf, "{d}×{d}", .{ item.width, item.height }) catch unreachable;
        }
    }
    const width = ui.width(meta);
    const margin: usize = if (c.w >= 80) 2 else 1;
    const split = if (width != 0 and width + 15 <= c.w) c.w - margin - width else c.w;
    if (split < c.w) _ = c.text(split, 0, meta, style(gray, paper));
    ui.widgets.pathLabel(line(c, margin, 0, split - 2 * margin), view.list.labels[view.index], style(gray, paper), bold(ink, paper));
}

fn footer(view: *View, c: Canvas) void {
    // Empty keys suppress unavailable actions while preserving command
    // indices. A click cannot start on an image that has not loaded yet.
    const mark = view.marked[view.index] or view.visible();
    const accept = view.missed != null or view.marks != 0 or view.visible();
    const items = [_]ui.hints.Item{
        .{ .key = if (view.preview) "←→" else "↑↓←→", .label = "Move", .compact = "", .priority = 3 },
        .{ .key = if (mark) "Space" else "", .label = if (view.marked[view.index]) "Unmark" else "Mark", .compact = "", .priority = 6 },
        .{ .key = "Tab", .label = if (view.preview) "Grid" else "Preview", .compact = "", .priority = 4 },
        .{ .key = if (accept) "Enter" else "", .label = if (view.missed != null) "Review" else "Print", .compact = "", .priority = 7 },
        .{ .key = "q", .label = "Quit", .compact = "", .priority = 5 },
        .{ .key = if (view.tiles.?.end - view.tiles.?.first < view.list.values.len and c.w >= 70) "PgUp/PgDn" else "", .priority = 1 },
    };
    view.hints = ui.hints.draw(c, &items, .{
        .gap = 3,
        .alignment = .center,
        .key = bold(mint, dark),
        .label = style(card, dark),
        .pressed = if (view.pressed()) |cmd| @intFromEnum(cmd) else null,
    }) catch unreachable;
}

pub fn draw(view: *View, c: Canvas, frame: ui.app.Frame) void {
    c.clear(style(ink, paper));
    heading(view, line(c, 0, 0, c.w));
    const tiles = view.tiles.?;
    for (tiles.first..tiles.end) |index| picture(view, c.view(tiles.rect(index).?), frame, index);
    details(view, line(c, 0, c.h - 2, c.w));
    view.hint_y = c.h - 1;
    footer(view, line(c, 0, view.hint_y, c.w));
}

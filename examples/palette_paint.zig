//! Keep controls readable even if the background and foreground seeds match.
//! Only the preview uses the proposed theme.
const std = @import("std");
const ui = @import("tidal");
const Model = @import("palette_model.zig");
const Value = @import("palette_value.zig");
const Wheel = @import("palette_wheel.zig");
const Canvas = ui.Canvas;
const Text = []const u8;
const Button = Model.Button;
const Mode = ui.renderer.Mode;
const Theme = ui.widgets.Theme;
const Color = ui.Color;

const paper = Wheel.paper;
const base: Color = 0x101114;
const panel: Color = 0x202227;
const select: Color = 0x383b42;
const bright: Color = 0xfaf6ee;
const gray: Color = 0xb3b3b8;
const red: Color = 0xff9381;
const focus: Color = 0xbce4a6;
const theme = Theme{ .bg = panel, .fg = bright, .muted = gray, .accent = focus, .selected = select, .edge = 0x56575e };

fn style(fg: Color, bg: Color, bold: bool) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = bold } };
}

fn view(c: Canvas, x: usize, y: usize, w: usize, h: usize) Canvas {
    return c.view(.{ .x = x, .y = y, .w = w, .h = h });
}

fn line(c: Canvas, y: usize) Canvas {
    return view(c, 0, y, c.w, 1);
}

fn absolute(c: Canvas) ui.Rect {
    return .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
}

fn label(c: Canvas, text: Text, s: ui.Style) void {
    ui.widgets.label(c, text, .center, s);
}

fn action(m: *Model, b: Button, c: Canvas) void {
    m.layout.buttons.set(b, absolute(c));
    if (m.pressed == b) c.restyle(.{ .add = .{ .underline = true } });
}

fn button(m: *Model, b: Button, c: Canvas, text: Text, s: ui.Style) void {
    c.clear(s);
    label(c, text, s);
    action(m, b, c);
}

fn title(m: *Model, c: Canvas, mode: Mode) void {
    c.clear(style(bright, base, false));
    if (c.w >= 51) _ = c.text(2, 0, "Palette", style(bright, base, true));
    const x: usize = if (c.w >= 51) 12 else 1;
    const s = m.seed();
    const width: usize = if (c.w >= 65) 23 else 11;
    const swatch = view(c, x, 0, width, 1);
    const fg = ui.color.ink(s.rgb, 0x000000, 0xffffff, mode);
    const on = style(fg, s.rgb, true);
    swatch.clear(on);
    if (width == 23) {
        _ = swatch.print(1, 0, "x  {s}", .{m.role.title()}, on);
    } else swatch.put(1, 0, 'x', on);
    _ = swatch.text(width - 8, 0, &Value.hex(s.rgb), on);
    action(m, .hex, swatch);
    if (c.w >= 86) _ = c.text(38, 0, "OKLCH   /   sRGB", style(gray, base, false));

    const box = view(c, c.w - 16, 0, 16, 1);
    var active = style(base, focus, true);
    active.attrs.reverse = mode == .mono;
    if (m.theme == null) {
        label(box, "Fix contrast", style(red, base, true));
    } else button(m, .export_theme, box, "Enter  Export", active);

    var buffer: [10]u8 = undefined;
    const name = @tagName(m.format);
    const selector = view(c, c.w - 27, 0, 10, 1);
    _ = selector.text(0, 0, "f  ", style(gray, base, false));
    _ = selector.text(3, 0, std.ascii.upperString(&buffer, name), style(bright, base, true));
    action(m, .format, selector);
}

fn footer(m: *Model, c: Canvas) void {
    c.clear(style(gray, base, false));
    if (m.recovering) {
        label(c, "Paste stopped. Ctrl+C to resume", style(red, base, true));
        return;
    }
    const items = [_]ui.hints.Item{
        .{ .key = "← →", .label = "Hue", .priority = 4 },
        .{ .key = "↑ ↓", .label = "Chroma", .priority = 4 },
        .{ .key = "− +", .label = "Lightness", .compact = "Light", .priority = 4 },
        .{ .key = "u", .label = "Undo", .priority = if (m.history.canUndo()) 5 else 1 },
        .{ .key = "U", .label = "Redo", .priority = if (m.history.canRedo()) 5 else 1 },
        .{ .key = "r", .label = "Reset", .priority = 2 },
        .{ .key = "?", .label = "Keys", .priority = 9 },
        .{ .key = "q", .label = "Quit", .priority = 8 },
    };
    const actions = [_]?Button{ null, null, null, .undo, .redo, .reset, .help, .quit };
    const strip = view(c, 1, 0, c.w - 2, 1);
    const hint = ui.hints.draw(strip, &items, .{
        .key = style(bright, base, true),
        .label = style(gray, base, false),
        .alignment = .center,
        .gap = 4,
    }) catch unreachable;
    for (hint.spans(), actions) |span, target| {
        if (span.w != 0) if (target) |b| action(m, b, view(strip, span.x, 0, span.w, 1));
    }
}

fn percent(n: f64) u32 {
    return @intFromFloat(@round(n * 100));
}

fn details(m: *Model, c: Canvas) void {
    const seed = m.seed();
    const hue: u32 = @intFromFloat(@round(seed.hue));
    var data: [64]u8 = undefined;
    const text = if (c.w >= 30)
        std.fmt.bufPrint(&data, "H {d}°    C {d}%    L {d}%", .{ hue % 360, percent(seed.radius), percent(seed.light) }) catch unreachable
    else
        std.fmt.bufPrint(&data, "{d}°  {d}%  L {d}%", .{ hue % 360, percent(seed.radius), percent(seed.light) }) catch unreachable;
    label(c, text, style(bright, paper, false));
}

fn rail(m: *Model, c: Canvas, mono: bool) void {
    const s = m.seed();
    const last: f64 = @floatFromInt(c.h * 2 - 1);
    const thumb = m.light.thumbCell() orelse return;
    for (0..c.h) |y| {
        const bar = view(c, 1, y, c.w - 2, 1);
        if (mono) {
            bar.fill(bar.bounds(), if (y % 2 == 0) '─' else '·', .{});
        } else {
            const i: f64 = @floatFromInt(2 * y);
            const a = s.change(1 - i / last, s.hue, s.radius);
            const b = s.change(1 - (i + 1) / last, s.hue, s.radius);
            bar.fill(bar.bounds(), '▀', style(a.rgb, b.rgb, false));
        }
        if (y != thumb) continue;
        c.put(0, y, '▸', style(bright, paper, true));
        c.put(c.w - 1, y, '◂', style(bright, paper, true));
    }
}

fn seeds(m: *Model, c: Canvas, mode: Mode) void {
    const horizontal = c.w >= 35;
    for (std.enums.values(Value.Role), 0..) |role, i| {
        const left = c.w * i / 3;
        const next = c.w * (i + 1) / 3;
        const tile = if (horizontal) view(c, left, 0, next - left, c.h) else line(c, i);
        const chosen = m.role == role;
        const rgb = m.settings.seeds[i].rgb;
        const digit: u21 = @intCast('1' + i);
        var on = style(ui.color.ink(rgb, 0, 0xffffff, mode), rgb, chosen);
        var key = style(if (chosen) bright else gray, panel, chosen);
        key.attrs.reverse = mode == .mono and chosen;
        const name = if (role == .background and tile.w < 14) "Base" else role.title();
        tile.put(0, 0, if (chosen) '▸' else ' ', key);
        tile.put(1, 0, digit, key);
        if (horizontal) {
            _ = tile.text(3, 0, name, key);
            const body = view(tile, 0, 1, tile.w, tile.h - 1);
            body.clear(on);
            label(line(body, body.h / 2), &Value.hex(rgb), on);
            if (chosen) line(body, body.h - 1).restyle(.{ .add = .{ .underline = true } });
        } else {
            _ = tile.text(3, 0, if (role == .background and tile.w < 23) "Base" else name, key);
            const sample = view(tile, tile.w - 9, 0, 9, 1);
            on.attrs.reverse = mode == .mono and chosen;
            sample.clear(on);
            label(sample, &Value.hex(rgb), on);
        }
        action(m, switch (role) {
            .background => .background,
            .text => .text,
            .accent => .accent,
        }, tile);
    }
}

fn proof(color: Color, mode: Mode, foreground: bool) Color {
    return switch (mode) {
        .rgb => color,
        .indexed => ui.renderer.indexedColor(color).color,
        .mono => if (foreground) bright else base,
    };
}

fn proofStyle(fg: Color, bg: Color, mode: Mode, selected: bool, bold: bool) ui.Style {
    var s = style(proof(fg, mode, true), proof(bg, mode, false), bold);
    s.attrs.reverse = mode == .mono and selected;
    return s;
}

fn proofValue(c: Canvas, x: usize, y: usize, color: Color, mode: Mode, s: ui.Style) void {
    if (mode == .indexed) {
        _ = c.print(x, y, "idx {d:>3}", .{ui.renderer.indexedColor(color).index}, s);
    } else _ = c.text(x, y, &Value.hex(color), s);
}

fn preview(c: Canvas, mode: Mode, t: Theme) void {
    const wide = c.w >= 35;
    const left = if (wide) c.w / 2 else c.w;
    const rows = [_]Text{ "Text", "Muted", "Accent" };
    const fields = [_]Text{ "Base", "Selected", "Edge" };
    const inks = [_]Color{ t.fg, t.muted, t.accent };
    const surfaces = [_]Color{ t.bg, t.selected, t.edge };
    const gap: usize = @min((c.h - 3) / 2, 1);
    const start = (c.h - 3 - 2 * gap) / 2;
    c.clear(proofStyle(t.fg, t.bg, mode, false, false));
    for (rows, inks, fields, surfaces, 0..) |name, ink, surface_name, surface, i| {
        const y = start + i * (1 + gap);
        const active = i == 2;
        const s = proofStyle(ink, if (active) t.selected else t.bg, mode, active, i != 1);
        const row = view(c, 0, y, left, 1);
        row.clear(s);
        _ = row.text(1, 0, name, s);
        proofValue(row, row.w - 8, 0, ink, mode, s);
        if (!wide) continue;

        const r = view(c, left, y, c.w - left, 1);
        const chip = proofStyle(ui.color.ink(surface, 0, 0xffffff, mode), surface, mode, i == 1, false);
        r.clear(chip);
        _ = r.text(1, 0, surface_name, chip);
        proofValue(r, r.w - 8, 0, surface, mode, chip);
    }
    if (c.h > 3 and wide) {
        // The edge is an actual sample of the generated separator color.
        c.fill(.{ .x = left, .w = 1, .h = c.h }, '│', proofStyle(t.edge, t.bg, mode, false, false));
    }
}

fn ratio(c: Canvas, x: usize, y: usize, value: f64, s: ui.Style) void {
    // Avoid rounding a value just below a threshold up to a passing score.
    _ = c.print(x, y, "{d:>5.2}", .{@floor(value * 100) / 100}, s);
}

fn meters(c: Canvas, t: Theme) void {
    const key = style(gray, panel, false);
    const strong = style(bright, panel, true);
    const x = c.w - 13;
    if (c.h == 1) {
        _ = c.text(0, 0, if (c.w >= 25) "Min contrast" else "Min", key);
        ratio(c, x, 0, Value.worst(t, .rgb), strong);
        c.put(x + 6, 0, '/', key);
        ratio(c, x + 8, 0, Value.worst(t, .indexed), strong);
        return;
    }
    _ = c.text(0, 0, if (x >= 10) "Contrast" else "Min", key);
    _ = c.text(x + 2, 0, "RGB", key);
    _ = c.text(x + 8, 0, "256", key);
    if (c.h < 4) {
        _ = c.text(0, 1, if (x >= 10) "Minimum" else "All", strong);
        ratio(c, x, 1, Value.worst(t, .rgb), strong);
        ratio(c, x + 8, 1, Value.worst(t, .indexed), strong);
        return;
    }
    const captions = [_]Text{ "Text", "Muted", "Accent" };
    for (captions, [_]Color{ t.fg, t.muted, t.accent }, 0..) |name, ink, i| {
        const y = if (c.h >= 6) 2 * i + c.h - 5 else i + 1;
        const a = Value.score(t, ink, .rgb);
        const b = Value.score(t, ink, .indexed);
        _ = c.text(0, y, if (x >= 7) name else name[0..1], strong);
        if (x >= 16) {
            const bar = view(c, 8, y, x - 10, 1);
            const n: usize = @intFromFloat(@round(@as(f64, @floatFromInt(bar.w)) * @min(a, b) / 21));
            bar.fill(bar.bounds(), '─', style(0x55565f, panel, false));
            bar.fill(.{ .w = n, .h = 1 }, '━', style(focus, panel, false));
        }
        ratio(c, x, y, a, strong);
        ratio(c, x + 8, y, b, strong);
    }
}

fn sidebar(m: *Model, c: Canvas, device: Mode) void {
    const horizontal = c.w >= 35;
    const chips: usize = if (horizontal and c.h >= 17) 4 else 3;
    const skip: usize = @intFromBool(c.h >= 10);
    const y = chips + skip;
    seeds(m, view(c, 0, 0, c.w, chips), device);
    const mode: Mode = if (device == .mono) .mono else if (m.preview == .rgb) device else m.preview;
    if (horizontal) _ = c.text(0, y, "Preview", style(bright, panel, true));
    const proof_name: Text = switch (mode) {
        .rgb => "v  RGB",
        .indexed => "v  256",
        .mono => "v Mono",
    };
    const target: Text = if (m.settings.high) "h  7:1" else "h  4.5:1";
    if (device != .mono) {
        const v = view(c, if (horizontal) c.w - 19 else 0, y, 7, 1);
        button(m, .preview, v, proof_name, style(bright, panel, true));
    } else _ = c.text(if (horizontal) c.w - 19 else 0, y, "Mono", style(gray, panel, false));
    button(m, .contrast, view(c, c.w - 8, y, 8, 1), target, style(if (m.theme == null) red else bright, panel, true));

    const area = view(c, 0, y + 1, c.w, c.h - y - 1);
    if (m.theme) |t| {
        const space: usize = if (area.h >= 9) 1 else 0;
        const height = if (area.h >= 10) @min(7, area.h - 5) else @as(usize, 3);
        preview(view(area, 0, 0, area.w, height), mode, t);
        const top = height + space;
        meters(view(area, 0, top, area.w, area.h - top), t);
    } else {
        const offset = (area.h -| 5) / 2;
        label(line(area, offset), "Contrast too low", style(red, panel, true));
        label(line(area, offset + 1), if (area.w >= 29) "Try a lighter or darker base" else "Change the base", style(gray, panel, false));
        const repair = view(area, (area.w - 16) / 2, offset + 3, 16, 1);
        button(m, .repair, repair, "g  Adjust base", style(base, focus, true));
    }
}

pub const help_lines = [_]Text{
    "1 2 3       Base, text or accent",
    "Tab         Next seed",
    "Shift+Tab   Previous seed",
    "← →         Hue in degrees",
    "↑ ↓         Chroma as % of rim",
    "Shift       Ten times the step",
    "− +         Lightness by 1%",
    "Page ↑ ↓    Lightness by 10%",
    "x           Enter a hex color",
    "v           RGB, 256, mono proof",
    "h           4.5 or 7:1 minimum",
    "g           Adjust a failing base",
    "u / U       Undo or redo",
    "r           Restore initial colors",
    "f           Next export format",
    "Enter       Export and leave",
    "q           Leave without output",
    "Esc         Cancel a drag or quit",
    "",
    "Scroll the wheel for lightness.",
    "Paste RGB or RRGGBB to edit.",
    "Ratios use the weaker of the",
    "base and selected backgrounds.",
};

fn help(m: *Model, c: Canvas) void {
    const w = @min(48, c.w - 2);
    const h = @min(help_lines.len + 4, c.h);
    const dialog = view(c, (c.w - w) / 2, (c.h - h) / 2, w, h);
    dialog.clear(style(gray, panel, false));
    _ = dialog.text(2, 0, "Palette   /   Keys", style(bright, panel, true));
    m.help_page = dialog.h - 4;
    m.help_offset = @min(m.help_offset, help_lines.len - m.help_page);
    for (help_lines[m.help_offset..][0..m.help_page], 0..) |text, i| {
        _ = dialog.text(2, 2 + i, text, style(gray, panel, false));
    }
    const row = line(dialog, h - 1);
    if (m.help_page < help_lines.len) _ = row.print(2, 0, "↑↓  {d}–{d} / {d}", .{
        m.help_offset + 1, m.help_offset + m.help_page, help_lines.len,
    }, style(gray, panel, false));
    button(m, .close, view(row, w - 13, 0, 12, 1), "Esc  Close", style(bright, select, true));
}

fn edit(m: *Model, c: Canvas, frame: ui.app.Frame) void {
    const w = @min(44, c.w - 2);
    const dialog = view(c, (c.w - w) / 2, (c.h - 9) / 2, w, 9);
    dialog.clear(style(bright, panel, false));
    _ = dialog.print(2, 1, "Edit {s}", .{m.role.title()}, style(bright, panel, true));
    const rejected = m.invalid or m.editor.rejected;
    const value: ?Color = if (rejected) null else Value.parse(m.editor.value()) catch null;
    if (value) |v| {
        const chip = view(dialog, w - 12, 1, 10, 1);
        const s = style(ui.color.ink(v, 0, 0xffffff, frame.mode), v, true);
        chip.clear(s);
        label(chip, &Value.hex(v), s);
    }
    const row = ui.form.Row{
        .label = "Hex",
        .message = if (m.recovering) "Paste stopped. Ctrl+C to resume" else if (m.editor.rejected) "Edit rejected. Replace the value." else if (rejected) "Use 3 or 6 hex digits" else "Example   #FF9364  or  #F96",
        .status = if (rejected) .invalid else if (value != null) .valid else .normal,
        .reserve_message = true,
    };
    const field = view(dialog, 2, 3, w - 4, 3);
    const result = row.draw(field, theme);
    m.editor.draw(field.view(result.input), "#RRGGBB", frame.focused, theme);
    button(m, .close, view(dialog, 2, 7, 13, 1), "Esc  Cancel", style(bright, select, true));
    button(m, .apply, view(dialog, w - 16, 7, 14, 1), "Enter  Apply", style(base, focus, true));
}

pub fn fitsSize(w: usize, h: usize) bool {
    return w >= 40 and h >= 11;
}

pub fn draw(m: *Model, c: Canvas, frame: ui.app.Frame) void {
    c.clear(style(bright, paper, false));
    if (!fitsSize(c.w, c.h) or m.dialog != .none) {
        m.sync(.{ .bounds = absolute(c) });
        if (!fitsSize(c.w, c.h)) {
            if (m.dialog == .hex) m.editor.cancelDrag();
            label(line(c, c.h / 2), if (c.w >= 27) "Palette needs 40 × 11" else "40 × 11", style(bright, paper, true));
            if (c.h >= 4) label(line(c, c.h / 2 + 1), if (m.dialog == .none) "q  Quit" else "Esc  Back", style(gray, paper, false));
        } else if (m.dialog == .help) help(m, c) else edit(m, c, frame);
        return;
    }
    const side = @min(c.w / 2, 60);
    const split = c.w - side;
    const extra: usize = @intFromBool(c.h >= 15);
    const rail_width: usize = if (split >= 36) 4 else 3;
    const wheel = view(c, 0, 1, split - rail_width - 1, c.h - 3);
    const track = view(c, split - rail_width - 1, 1 + extra, rail_width, c.h - 3 - 2 * extra);
    var drawing = frame;
    if (m.wire_only) drawing.mode = .mono;
    m.sync(.{
        .bounds = absolute(c),
        .wheel = Wheel.init(wheel, drawing),
        .rail = absolute(track),
    });
    if (m.layout.wheel) |w| {
        m.cache.draw(m.allocator, w, wheel, m.seed(), drawing) catch {
            // Keep the reduced transform for subsequent pointer events.
            m.cache.deinit(m.allocator);
            m.wire_only = true;
            drawing.mode = .mono;
            var layout = m.layout;
            layout.wheel = Wheel.init(wheel, drawing);
            m.sync(layout);
            if (layout.wheel) |wire| m.cache.draw(m.allocator, wire, wheel, m.seed(), drawing) catch unreachable;
        };
    }
    rail(m, track, frame.mode == .mono);
    details(m, view(c, 0, c.h - 2, split, 1));

    const body = view(c, split, 1, side, c.h - 2);
    body.clear(style(bright, panel, false));
    const pad: usize = if (side >= 39) 2 else 1;
    const inside = body.view(body.bounds().inset(pad, extra));
    const height = @min(23, inside.h);
    sidebar(m, view(inside, 0, (inside.h - height) / 2, inside.w, height), frame.mode);
    title(m, line(c, 0), frame.mode);
    footer(m, line(c, c.h - 1));
}

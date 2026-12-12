const std = @import("std");
const ui = @import("tidal");
const w = ui.widgets;
const g = ui.graphics;
const layout = ui.layout;
const Canvas = ui.Canvas;
const Str = []const u8;
const bg = 0x0b0e18;
const ink = 0xeef3ff;
const muted = 0x929fb9;
const edge = 0x283248;
const themes = [_][3]u32{ .{ 0x68e0df, 0xb192ff, 0xff886f }, .{ 0x94f8ce, 0x4b98fd, 0xa5eeff }, .{ 0xffb9cf, 0x9776ff, 0xff569b } };
const names = [_]Str{ "Sundown", "Glacier", "Orchid" };
const scenes = [_]Str{ "1  Horizon", "2  Orbit", "3  Type" };
fn style(color: u32) ui.Style {
    return .{ .fg = color, .bg = bg };
}
fn f(n: anytype) f32 {
    return @floatFromInt(n);
}
fn row(c: Canvas, y: usize) Canvas {
    return c.view(.{ .y = y, .w = c.w, .h = 1 });
}
fn card(c: Canvas, name: Str, color: u32, t: f32, i: usize) void {
    const box = w.panel(c, "", .{ .edge = edge });
    const v = box.view(box.bounds().inset(2, 0));
    if (v.h < 3 or v.w < 12) return;
    _ = v.text(0, 0, name, style(muted));
    var data: [160]f32 = undefined;
    for (&data, 0..) |*a, j| {
        const phi = f(j) * 0.21 + t * (0.95 + f(i) * 0.25) + f(i) * 3;
        a.* = 0.48 + 0.29 * @sin(phi) + 0.19 * @cos(phi * 2.8 + f(i));
    }
    const k: usize = @intFromFloat(data[data.len - 1] * 100);
    _ = v.print(v.w - 3, 0, "{d: >2}%", .{k}, style(color));
    w.sparkline(row(v, v.h - 1), &data, .{ .accent = color });
}
fn horizon(c: Canvas, t: f32, palette: [3]u32) void {
    const show = c.h >= 20 and c.w >= 64;
    const h = if (show) c.h - 7 else c.h;
    @import("ocean.zig").draw(c.view(.{ .w = c.w, .h = h }), t, palette);
    if (!show) return;
    const cards = layout.split(c.view(.{ .y = h + 1, .w = c.w, .h = 6 }), .horizontal, 2, &.{ .{ .flex = 1 }, .{ .flex = 1 }, .{ .flex = 1 } });
    for (cards, [_]Str{ "Swell", "Drift", "Radiance" }, 0..) |v, title, i| card(v, title, palette[i], t, i);
}
fn orbit(c: Canvas, t: f32, palette: [3]u32) void {
    const duo = layout.split(c, .horizontal, 2, &.{ .{ .flex = 2 }, .{ .flex = 1 } });
    const scene = if (c.w >= 78) duo[0] else c;
    const p = g.Pixels.braille(scene);
    const cx = f(p.width()) * 0.5;
    const cy = f(p.height()) * 0.5;
    const radius = @min(cx, cy) * 0.92;
    for (0..scene.h) |y| for (0..scene.w) |x| {
        if (x % 6 == 0 and y % 3 == 0) scene.put(x, y, '·', style(edge));
    };
    // Sample a trefoil in 3D and project a rotating bundle of parallel filaments.
    const angle = t * 0.56;
    const tilt = 0.65 + @sin(t * 0.46) * 0.62;
    for (0..22) |j| {
        const offset = f(j) / 22 * std.math.tau;
        const delta = 0.10 * @cos(offset);
        var prev: [2]i32 = undefined;
        for (0..361) |k| {
            const u = f(k) * std.math.tau / 360;
            const r = 0.58 + 0.24 * @cos(3 * u) + delta;
            const x = r * @cos(2 * u + angle);
            const y = r * @sin(2 * u + angle);
            const z = 0.32 * @sin(3 * u) + 0.10 * @sin(offset);
            const dy = y * @cos(tilt) - z * @sin(tilt);
            const depth = y * @sin(tilt) + z * @cos(tilt);
            const scale = radius / (1 - 0.25 * depth);
            const px: i32 = @intFromFloat(@round(cx + x * scale));
            const py: i32 = @intFromFloat(@round(cy + dy * scale));
            const shade = ui.mix(bg, g.ramp(&palette, 0.5 + 0.5 * @sin(u + t * 0.6)), 0.64 + 0.48 * depth);
            if (k > 0) p.line(prev[0], prev[1], px, py, shade);
            prev = .{ px, py };
        }
    }
    if (c.w < 78) return;
    const pane = w.panel(duo[1], "Projection", .{ .edge = edge, .accent = palette[0] });
    const v = pane.view(pane.bounds().inset(2, 1));
    _ = v.text(0, 0, "Trefoil knot", .{ .fg = ink, .bg = bg, .attrs = .{ .bold = true } });
    _ = v.text(0, 1, "22 strands  /  3D", style(muted));
    for ([_]Str{ "Rotation", "Inclination", "Phase" }, 0..) |label, i| {
        const y = 4 + i * 4;
        if (y + 1 >= v.h) break;
        const pct = if (i == 0) @mod(angle / std.math.tau, 1) else if (i == 1) tilt / 1.27 else g.pulse(t / 4);
        _ = v.text(0, y, label, style(muted));
        _ = v.print(v.w - 4, y, "{d: >3}%", .{@as(u32, @intFromFloat(pct * 100))}, style(palette[i]));
        w.progress(row(v, y + 1), pct, .{ .accent = palette[i] });
    }
    if (v.h >= 20) {
        _ = v.text(0, v.h - 3, "BRAILLE SURFACE", style(muted));
        _ = v.print(0, v.h - 1, "{d} × {d} dots", .{ p.width(), p.height() }, style(ink));
    }
}
const Demo = struct {
    mode: usize = 0,
    page: usize = 0,
    paused: bool = false,
    time: f32 = 0,
    last: f64 = 0,
    editor: w.Editor,
    paste: ui.interaction.Paste,
    bad: bool = false,
    tab_x: usize = 0,
    tab_y: usize = 0,
    pub fn animating(d: *Demo) bool {
        return !d.paused and d.page != 2;
    }
    pub fn event(d: *Demo, ev: ui.input.Event) ui.app.Action {
        switch (ev) {
            .key => |k| {
                if (k.code == .tab) d.page = (d.page + (if (k.mods.shift) @as(usize, 2) else 1)) % 3 else if (k.isCtrl('t')) d.mode = (d.mode + 1) % 3 else if (k.code == .escape) {
                    if (d.page == 0) return .quit;
                    d.page = 0;
                } else if (d.page == 2) {
                    d.bad = false;
                    _ = d.editor.handle(k);
                } else if (k.code == .left) d.page = (d.page + 2) % 3 else if (k.code == .right) d.page = (d.page + 1) % 3 else if (k.code == .char) switch (k.cp) {
                    'q' => return .quit,
                    '1'...'3' => d.page = k.cp - '1',
                    ' ' => d.paused = !d.paused,
                    't' => d.mode = (d.mode + 1) % 3,
                    else => return .ignore,
                };
            },
            .mouse => |m| {
                if (m.kind != .press or m.button != .left or m.y != d.tab_y or m.x < d.tab_x or m.x >= d.tab_x + 36) return .ignore;
                d.page = (m.x - d.tab_x) / 12;
            },
            .paste_begin, .paste_byte, .paste_end => switch (d.paste.feed(ev)) {
                .complete => |line| {
                    if (d.page == 2) d.bad = !d.editor.insert(line);
                },
                .rejected => d.bad = true,
                else => return .ignore,
            },
            else => return .ignore,
        }
        d.last = 0;
        return .redraw;
    }
    fn typeLab(d: *Demo, c: Canvas, colors: [3]u32) void {
        const box = layout.center(c, 82, 17);
        const inner = w.panel(box, "Text playground", .{ .accent = colors[0] });
        const v = inner.view(inner.bounds().inset(2, 1));
        _ = v.text(0, 0, "Edit the line below", style(ink));
        w.field(row(v, 2), &d.editor, "Type or paste a single line…", true, .{ .accent = colors[0] });
        const msg = d.editor.text();
        if (d.bad) {
            _ = v.text(0, 4, "Paste rejected. Use a short UTF-8 line.", style(colors[2]));
        } else _ = v.print(0, 4, "{d} columns   /   {d} of 512 bytes", .{ ui.width(msg), msg.len }, style(muted));
        for (colors, 0..) |color, i| {
            w.label(row(v, 7 + i * 2), msg, ([_]w.Align{ .left, .center, .right })[i], .{ .bg = bg, .fg = color, .attrs = .{ .bold = i == 0, .italic = i == 1, .underline = i == 2 } });
        }
    }
    pub fn draw(d: *Demo, screen: Canvas, frame: ui.app.Frame) void {
        if (d.last != 0 and d.animating() and frame.focused) d.time += @floatCast(@min(frame.seconds - d.last, 0.1));
        d.last = frame.seconds;
        const colors = themes[d.mode];
        screen.clear(style(ink));
        if (screen.w < 54 or screen.h < 17) {
            _ = screen.text(1, 1, "Tidal Kit  /  54 × 17 minimum", style(colors[0]));
            _ = screen.text(1, 3, "Ctrl+C  exit", style(muted));
            return;
        }
        const c = layout.center(screen, @min(screen.w - 6, 132), @min(screen.h - 2, 44));
        d.tab_x = c.ox + (c.w - 36) / 2;
        d.tab_y = c.oy;
        for (scenes, 0..) |name, i| {
            const tab = c.view(.{ .x = (c.w - 36) / 2 + i * 12, .w = 12, .h = 1 });
            w.button(tab, name, i == d.page, .{ .accent = colors[0] });
        }
        if (c.w >= 70) {
            _ = c.text(0, 0, "///", style(colors[0]));
            _ = c.text(4, 0, "tidal kit", .{ .fg = ink, .bg = bg, .attrs = .{ .bold = true } });
            _ = c.text(c.w - 12, 0, "●", style(colors[2]));
            _ = c.text(c.w - 10, 0, names[d.mode], style(muted));
        }
        const body = c.view(.{ .y = 2, .h = c.h - 5, .w = c.w });
        switch (d.page) {
            0 => horizon(body, d.time, colors),
            1 => orbit(body, d.time, colors),
            else => d.typeLab(body, colors),
        }
        const footer = row(c, c.h - 1);
        const tips: Str = if (d.page == 2) "tab  next    ^U  clear    esc  home    ^C  quit" else if (d.paused) "tab  next    space  play    t  color    q  quit" else "tab  next    space  pause   t  color    q  quit";
        w.label(footer, tips, .left, style(muted));
        if (c.w > 80) {
            _ = footer.print(c.w - 22, 0, "{d: >4} × {d: <4}", .{ screen.w, screen.h }, style(muted));
            _ = footer.text(c.w - 8, 0, if (d.page == 2) "●  EDIT" else if (!frame.focused or d.paused) "Ⅱ  HOLD" else "●  LIVE", style(colors[0]));
        }
    }
};
pub fn main() !void {
    var buf: [512]u8 = undefined;
    var paste: [512]u8 = undefined;
    var demo = Demo{ .editor = w.Editor.init(&buf), .paste = .{ .storage = &paste } };
    _ = demo.editor.insert("Tidal Kit");
    try ui.run(std.heap.page_allocator, &demo, .{ .fps = 40, .terminal = .{ .standalone = true, .mouse = true, .focus = true } });
}

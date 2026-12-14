//! Identical scene and input code in native terminals, Wasm and captures.
const std = @import("std");
const ui = @import("tidal");
const field = @import("fields.zig");
const orbit = @import("orbit.zig");
const ctl = ui.controls;
const C = ui.raster.Canvas;
const R = ui.raster.Rect;
const box = ctl.box;
const inset = ctl.inset;
const font = ui.typeface;
const str = []const u8;
const white = 0xf5f8ff;
const Button = enum { orbit, silk, alpine, prev, play, next, speed, adjust, hide, energy, exposure, reset };
const Group = ctl.Group(Button, 14);
const colors = [3]u32{ 0x71e9ee, 0xffb784, 0xc2a6ff };
const names = [3]str{ "Orbit", "Silk", "Alpine" };
const notes = [3]str{ "Woven light", "Solar currents", "Violet terrain" };
const bases = [3]u32{ 0x0c192b, 0x291318, 0x1b1434 };
const cards = [3]Button{ .orbit, .silk, .alpine };
fn f(n: usize) f32 {
    return @floatFromInt(n);
}
fn integer(n: f32) usize {
    return @intFromFloat(@round(n));
}
fn text(c: C, x: f32, cy: f32, msg: str, sz: f32, color: u32, alpha: u8, bold: bool, tracking: f32) f32 {
    return font.text(c, x, cy - sz / 2, msg, .{ .size = sz, .color = color, .alpha = alpha, .bold = bold, .tracking = tracking });
}
fn middle(c: C, x: f32, cy: f32, msg: str, sz: f32, color: u32, bold: bool) void {
    const width = font.width(msg, .{ .size = sz, .bold = bold });
    _ = text(c, x - width / 2, cy, msg, sz, color, 255, bold, 0);
}
fn logo(c: C, x: f32, y: f32, s: f32, ink: u32) !void {
    var buf: [90]ui.vector.Vertex = undefined;
    var p = ui.vector.Path.init(&buf);
    for (0..3) |i| {
        const h = y + (f(i) - 1) * s * 7.3;
        try p.moveTo(x, h + 2 * s);
        try p.cubicTo(x + 11 * s, h - 10 * s, x + 19 * s, h + 11 * s, x + 32 * s, h - 3 * s);
    }
    try p.stroke(c, .{ .width = s * 3.4, .color = ink });
}
fn triangle(c: C, x: f32, y: f32, scale: f32, ink: u32) !void {
    var buf: [60]ui.vector.Vertex = undefined;
    var p = ui.vector.Path.init(&buf);
    try p.moveTo(-6, -8);
    try p.quadraticTo(-6, -11, -3, -9);
    try p.lineTo(9, -1.8);
    try p.quadraticTo(12, 0, 9, 1.8);
    try p.lineTo(-3, 9);
    try p.quadraticTo(-6, 11, -6, 8);
    try p.close();
    try p.fill(c, .{ .color = ink, .transform = (ui.vector.Transform{}).scaled(scale, @abs(scale)).translated(x, y) });
}
fn art(surface: ui.raster.Surface, index: u8, t: f32, e: f32) void {
    if (index == 0) orbit.render(surface.bytes, surface.w, surface.h, t, e) else field.render(surface.bytes, surface.w, surface.h, index, t, e);
}
pub const Studio = struct {
    scene: u8 = 0,
    previous: u8 = 0,
    fade: f32 = 1,
    time: f32 = 0,
    last: ?f64 = null,
    speed: f32 = 1,
    energy: f32 = 0.6,
    brightness: f32 = 1,
    paused: bool = false,
    reduced: bool = false,
    panel: bool = false,
    hidden: bool = false,
    lift: ui.motion.Spring = .{ .frequency = 19 },
    controls: Group = .{},
    pointer_space: [4]usize = @splat(0),
    thumbs: [3][144 * 90 * 3]u8 = undefined,
    prepared: bool = false,
    panel_rect: R = box(0, 0, 0, 0),
    cell_size: ui.terminal.Size = .{ .w = 0, .h = 0 },
    fallback: [256 * 160 * 3]u8 = undefined,
    pub fn modeChanged(m: *Studio, _: ui.hybrid.Mode) void {
        m.controls = .{};
    }
    pub fn animating(m: *const Studio) bool {
        return !m.reduced and (!m.paused or m.fade < 1 or m.lift.moving());
    }
    pub fn select(m: *Studio, n: u8) void {
        if (n >= 3 or m.scene == n) return;
        m.previous = m.scene;
        m.scene = n;
        m.fade = if (m.reduced) 1 else 0;
    }
    fn setPanel(m: *Studio, on: bool) void {
        m.panel = on;
        m.lift.target = if (on) 1 else 0;
        if (m.reduced) m.lift.snap(m.lift.target);
        m.controls.focus = null;
    }
    fn change(m: *Studio, id: Button, value: ?f32) void {
        switch (id) {
            .orbit, .silk, .alpine => m.select(@intFromEnum(id)),
            .next => m.select((m.scene + 1) % 3),
            .prev => m.select((m.scene + 2) % 3),
            .play => if (m.reduced) {
                m.time = @mod(m.time + 1.0 / 15.0, 3600);
            } else {
                m.paused = !m.paused;
            },
            .adjust => m.setPanel(!m.panel),
            .hide => {
                m.hidden = !m.hidden;
                _ = m.controls.pointer(.cancel, 0, 0);
                m.setPanel(false);
            },
            .speed => m.speed = if (value) |v| @round((0.25 + 1.75 * v) * 20) / 20 else 1,
            .energy => m.energy = value orelse 0.6,
            .exposure => m.brightness = 0.25 + 0.75 * (value orelse 1),
            .reset => {
                m.speed = 1;
                m.energy = 0.6;
                m.brightness = 1;
            },
        }
    }
    fn tick(m: *Studio, frame: ui.app.Frame) void {
        m.reduced = frame.reduced_motion;
        const dt: f32 = @floatCast(std.math.clamp(frame.seconds - (m.last orelse frame.seconds), 0, 0.12));
        m.last = frame.seconds;
        if (m.reduced) {
            m.fade = 1;
            m.lift.snap(m.lift.target);
            return;
        }
        if (frame.focused and !m.paused) m.time = @mod(m.time + dt * m.speed, 3600);
        m.fade = @min(1, m.fade + dt * 2.6);
        _ = m.lift.advance(dt);
    }
    fn nudge(m: *Studio, dir: f32) void {
        const id = m.controls.focus orelse .speed;
        switch (id) {
            .energy => m.energy = std.math.clamp(m.energy + dir * 0.05, 0, 1),
            .exposure => m.brightness = std.math.clamp(m.brightness + dir * 0.05, 0.25, 1),
            else => m.speed = std.math.clamp(m.speed + dir * 0.1, 0.25, 2),
        }
    }
    pub fn event(m: *Studio, ev: ui.input.Event) ui.app.Action {
        switch (ev) {
            .key => |k| switch (k.code) {
                .escape => if (m.hidden) {
                    m.hidden = false;
                } else if (m.panel) {
                    m.setPanel(false);
                } else return .quit,
                .tab => m.controls.next(k.mods.shift),
                .enter => m.change(m.controls.focus orelse .play, null),
                .left, .right => {
                    if (m.controls.focus == .speed or m.controls.focus == .energy or m.controls.focus == .exposure) m.nudge(if (k.code == .left) -1 else 1) else m.change(if (k.code == .left) .prev else .next, null);
                },
                .up, .down => m.nudge(if (k.code == .up) 1 else -1),
                .char => switch (k.cp) {
                    '1'...'3' => m.select(@intCast(k.cp - '1')),
                    'q', 'Q' => return .quit,
                    'i', 'I', 'k', 'K' => m.energy = std.math.clamp(m.energy + @as(f32, if (k.cp == 'i' or k.cp == 'I') 0.05 else -0.05), 0, 1),
                    'b', 'B', 'n', 'N' => m.brightness = std.math.clamp(m.brightness + @as(f32, if (k.cp == 'b' or k.cp == 'B') 0.0375 else -0.0375), 0.25, 1),
                    'a', 'A' => {
                        m.hidden = false;
                        m.change(.adjust, null);
                    },
                    'h', 'H' => m.change(.hide, null),
                    'r', 'R' => m.change(.reset, null),
                    ' ' => m.change(.play, null),
                    else => return .ignore,
                },
                else => return .ignore,
            },
            .focus => {
                m.last = null;
                _ = m.controls.pointer(.cancel, 0, 0);
            },
            .mouse => |mouse| {
                if (mouse.kind == .press and mouse.button == .left) {
                    if (mouse.y + 3 >= m.cell_size.h and m.cell_size.w > 0) m.select(@intCast(@min(2, mouse.x * 3 / m.cell_size.w))) else m.change(.play, null);
                } else return .ignore;
            },
            else => return .ignore,
        }
        return .redraw;
    }
    pub fn interact(m: *Studio, phase: ctl.Phase, x: f32, y: f32) bool {
        if (phase == .down and m.hidden) {
            m.hidden = false;
            return true;
        }
        const old = m.controls.hover;
        if (phase == .down and m.panel and !ctl.inside(m.panel_rect, x, y) and m.controls.hit(x, y) == null) {
            m.setPanel(false);
            return true;
        }
        if (m.controls.pointer(phase, x, y)) |change_req| m.change(change_req.id, change_req.value);
        return phase != .move or old != m.controls.hover or m.controls.held != null;
    }
    pub fn pointer(m: *Studio, p: ui.hybrid.Pointer) ui.app.Action {
        const mouse = p.mouse;
        if (mouse.button != .left and !(mouse.button == .none and mouse.kind != .press)) return .ignore;
        // Only terminal reports distinguish hover from a captured move.
        // The browser calls interact directly with its own cancel phase.
        const cancel = mouse.kind == .move and mouse.button == .none and m.controls.held != null;
        if (cancel) _ = m.controls.pointer(.cancel, 0, 0);
        return if (m.interact(switch (mouse.kind) {
            .press => .down,
            .release => .up,
            .move => .move,
        }, p.x, p.y) or cancel) .redraw else .ignore;
    }
    fn target(m: *Studio, c: C, id: Button, r: R, round: f32) !bool {
        try m.controls.add(id, r, .button);
        const hot = m.controls.active(id);
        if (m.controls.focus == id) c.border(inset(r, -3), round + 3, 1.5, white, 210);
        if (hot) c.rect(r, round, white, if (m.controls.held == id) 36 else 20);
        return hot;
    }
    pub fn drawPixels(m: *Studio, c: C, frame: ui.hybrid.Frame) !void {
        m.tick(frame.clock);
        const surf = c.surface;
        const w = f(surf.w);
        const h = f(surf.h);
        const scratch = frame.scratch;
        art(surf, m.scene, m.time, m.energy);
        const full = box(0, 0, w, h);
        if (m.fade < 1) {
            const prior = try ui.raster.Surface.init(surf.w, surf.h, scratch);
            art(prior, m.previous, m.time, m.energy);
            try c.composite(prior.image(), full, 0, @intFromFloat((1 - ui.graphics.ease(.smooth, m.fade)) * 255));
        }
        if (m.brightness < 1) c.rect(full, 0, 0, @intFromFloat((1 - m.brightness) * 255));
        const space = [4]usize{ frame.cells.w, frame.cells.h, surf.w, surf.h };
        if (!std.meta.eql(m.pointer_space, space)) _ = m.controls.pointer(.cancel, 0, 0);
        m.pointer_space = space;
        m.controls.begin();
        defer m.controls.end();
        if (m.hidden or w < 260 or h < 184) return;
        const tall = w < h * 1.05;
        const s = @min(2.0, @min(if (tall) w / 440 else w / 980, h / 540));
        const edge = @min(46 * s, w * 0.05);
        const accent = colors[m.scene];
        const theme = ctl.Style{ .accent = accent, .base = bases[m.scene] };
        const top = 43 * s;
        const tiny = w < 390 * s;
        try logo(c, edge, top, s, accent);
        const a = text(c, edge + 46 * s, top, "Tidal", 22 * s, white, 255, true, -0.65 * s);
        if (!tiny) _ = text(c, edge + 52 * s + a, top, "Studio", 22 * s, white, 153, false, -0.7 * s);
        const size = 40 * s;
        const tidy = box(w - edge - size, top - size / 2, size, size);
        c.rect(tidy, 22 * s, white, 15);
        c.border(tidy, 22 * s, 1, white, 36);
        _ = try m.target(c, .hide, tidy, 22 * s);
        for ([_]f32{ -1, 1 }) |x| for ([_]f32{ -1, 1 }) |y| {
            const tx = tidy.x + 20 * s + 8 * s * x;
            const ty = top + 7 * s * y;
            c.line(tx, ty, tx - x * 5 * s, ty, 1.7 * s, white, 228);
            c.line(tx, ty, tx, ty - y * 5 * s, 1.7 * s, white, 228);
        };
        const adj = box(tidy.x - 122 * s, tidy.y, 110 * s, size);
        c.rect(adj, 22 * s, white, if (m.panel) 42 else 16);
        c.border(adj, 22 * s, 1, white, if (m.panel) 140 else 40);
        _ = try m.target(c, .adjust, adj, 22 * s);
        const tx = adj.x + 19 * s;
        for (0..2) |i| {
            const y = top + (f(i) - 0.5) * 8 * s;
            c.line(tx, y, tx + 16 * s, y, 1.6 * s, white, 238);
            c.circle(tx + (4 + 8 * f(i)) * s, y, 2.9 * s, white, 255);
        }
        _ = text(c, tx + 27 * s, top, "Adjust", 15 * s, white, 248, true, -0.15 * s);
        const ty = if (tall) h - 264 * s else h * 0.44;
        if (tall) c.glow(edge + 65 * s, ty, 240 * s, 0x070d19, 174);
        const title = names[m.scene];
        const n = ([3]str{ "01", "02", "03" })[m.scene];
        const shift = (1 - ui.graphics.ease(.cubic_out, m.fade)) * 16 * s;
        const opacity: u8 = @intFromFloat(255 * @min(1, m.fade * 2 + 0.16));
        const fs = if (tall) 60 * s else 84 * s;
        const x = edge + shift;
        const base = ty - fs * 0.75;
        c.rect(box(x, base - 1.1 * s, 27 * s, 2.2 * s), 1.1 * s, accent, opacity);
        _ = text(c, x + 40 * s, base, "STUDY", 11.5 * s, accent, opacity, true, 2.45 * s);
        _ = text(c, x + 101 * s, base, n, 11.5 * s, accent, opacity, true, 1.6 * s);
        _ = text(c, x - 3 * s, ty, title, fs, white, opacity, true, -fs * 0.029);
        _ = text(c, x, ty + 0.73 * fs, notes[m.scene], 17.6 * s, white, @intCast(@as(u16, opacity) * 7 / 10), false, 0.05 * s);
        try m.deck(c, s, edge, theme, tall, scratch);
        if (m.lift.position > 0.005) try m.settings(c, s, edge, theme, scratch);
    }
    fn deck(m: *Studio, c: C, s: f32, edge: f32, theme: ctl.Style, tall: bool, scratch: []u8) !void {
        const w = f(c.surface.w);
        const h = f(c.surface.h);
        const bh = if (tall) 161 * s else 95 * s;
        const r = box(edge, h - 32 * s - bh, w - 2 * edge, bh);
        const k = theme.accent;
        try theme.glass(c, r, 26 * s, integer(15 * s), 139, scratch);
        const cy = r.y + 47.5 * s;
        const tw = 75 * s;
        for (0..3) |i| {
            const surface = try ui.raster.Surface.init(144, 90, &m.thumbs[i]);
            if (!m.prepared) art(surface, @intCast(i), 0, 0.6);
            const thumbnail = box(r.x + 23 * s + f(i) * (tw + 14 * s), cy - 23.5 * s, tw, 47 * s);
            try c.composite(surface.image(), thumbnail, 11 * s, 255);
            const hot = try m.target(c, cards[i], thumbnail, 11 * s);
            c.border(thumbnail, 11 * s, 1, white, 57);
            if (i == m.scene) c.border(inset(thumbnail, -4 * s), 15 * s, 2 * s, k, 255) else if (!hot) c.rect(thumbnail, 11 * s, 0x030710, 68);
        }
        m.prepared = true;
        const mid = w / 2;
        const pm = if (tall) r.x + r.w - 58 * s else mid;
        const pr = box(pm - 26 * s, cy - 26 * s, 52 * s, 52 * s);
        const act = try m.target(c, .play, pr, 26 * s);
        c.circle(pm, cy, (if (act) @as(f32, 26) else 24) * s, white, 255);
        if (!m.paused and !m.reduced) {
            for ([_]f32{ -5.8, 1.8 }) |x| c.rect(box(pm + x * s, cy - 8 * s, 4 * s, 16 * s), 1.5 * s, 0x0e1421, 255);
        } else try triangle(c, pm, cy, 0.94 * s, 0x0e1421);
        if (!tall) for ([_]f32{ -1, 1 }) |dir| {
            const cx = pm + dir * 62 * s;
            const hot = try m.target(c, if (dir < 0) .prev else .next, box(cx - 19 * s, cy - 19 * s, 38 * s, 38 * s), 19 * s);
            try triangle(c, cx - 1.8 * s * dir, cy, 0.65 * s * dir, if (hot) k else white);
            c.line(cx + 6 * s * dir, cy - 5.4 * s, cx + 6 * s * dir, cy + 5.4 * s, 2.5 * s, white, 255);
        };
        const sy = if (tall) cy + 66 * s else cy;
        const sx = if (tall) r.x + 24 * s else r.x + r.w - 266 * s;
        const bw = if (tall) r.w - 48 * s else 237 * s;
        _ = text(c, sx, sy, "Speed", 14 * s, white, 200, false, 0);
        const track = box(sx + 60 * s, sy - 15 * s, bw - 119 * s, 30 * s);
        theme.slider(c, track, (m.speed - 0.25) / 1.75, m.controls.active(.speed));
        try m.controls.add(.speed, track, .slider);
        var buf: [24]u8 = undefined;
        const val = try std.fmt.bufPrint(&buf, "{d:.2}×", .{m.speed});
        middle(c, sx + bw - 18 * s, sy, val, 14 * s, white, true);
    }
    fn settings(m: *Studio, c: C, s: f32, edge: f32, theme: ctl.Style, scratch: []u8) !void {
        const w = f(c.surface.w);
        const h = f(c.surface.h);
        const k = m.lift.position;
        const x = w - edge - 282 * s + (w + edge) * (1 - k) * 0.45;
        const r = box(x, @min(h - 470 * s, 82 * s), 282 * s, 275 * s);
        m.panel_rect = r;
        try theme.glass(c, r, 24 * s, integer(s * 16), 188, scratch);
        _ = text(c, x + 24 * s, r.y + 34 * s, "Appearance", 18 * s, white, 255, true, -0.5 * s);
        const ids = [2]Button{ .energy, .exposure };
        const levels = [2]f32{ m.energy, (m.brightness - 0.25) / 0.75 };
        for (ids, 0..) |id, i| {
            const cy = r.y + (79 + f(i) * 65) * s;
            _ = text(c, x + 24 * s, cy, if (i == 0) "Intensity" else "Brightness", 14 * s, white, 193, false, 0);
            var buf: [16]u8 = undefined;
            const val = try std.fmt.bufPrint(&buf, "{d}%", .{integer(100 * levels[i])});
            middle(c, x + 239 * s, cy, val, 14 * s, theme.accent, true);
            const slider = box(x + 24 * s, cy + 10 * s, 234 * s, 30 * s);
            theme.slider(c, slider, levels[i], m.controls.active(id));
            if (m.panel) try m.controls.add(id, slider, .slider);
        }
        const reset = box(x + 21 * s, r.y + 212 * s, 240 * s, 40 * s);
        c.rect(reset, 14 * s, white, 23);
        if (m.panel) _ = try m.target(c, .reset, reset, 14 * s);
        middle(c, x + 141 * s, r.y + 232 * s, "Reset settings", 14 * s, white, true);
    }
    pub fn draw(m: *Studio, c: ui.Canvas, frame: ui.app.Frame) void {
        m.cell_size = .{ .w = c.w, .h = c.h };
        m.tick(frame);
        const accent = colors[m.scene];
        const bg = bases[m.scene];
        const ink = ui.Style{ .fg = white, .bg = bg };
        const hot = ui.Style{ .fg = accent, .bg = bg, .attrs = .{ .bold = true } };
        c.clear(ink);
        if (c.w < 36 or c.h < 13) {
            const message = "Tidal Studio   36 x 13   q quit";
            if (c.w >= message.len) {
                _ = c.text(0, 0, message, hot);
            } else {
                @import("size_notice.zig").draw(c, hot, &.{ "Tidal Studio   36 x 13 min", "36 x 13 minimum", "36 x 13 min", "36 x 13", "36x13" }, ink, &.{ "q quit", "q" });
            }
            return;
        }
        const w: usize = @min(c.w, 256);
        const h: usize = @min((c.h - 6) * 2, 160);
        const surface = ui.raster.Surface.init(w, h, m.fallback[0 .. w * h * 3]) catch unreachable;
        art(surface, m.scene, m.time, m.energy);
        if (m.brightness < 1) surface.canvas().rect(box(0, 0, f(w), f(h)), 0, 0, @intFromFloat((1 - m.brightness) * 255));
        const view = if (m.hidden) c else c.view(.{ .y = 2, .h = c.h - 6, .w = c.w });
        if (frame.mode == .mono) surface.image().drawMono(view, .stretch, bg) else surface.image().draw(view, .stretch, bg);
        if (m.hidden) return;
        _ = c.text(2, 0, "///  Tidal Studio", hot);
        _ = c.print(c.w - 14, 0, "{s} {d:.1}x", .{ if (m.reduced) "STEP" else if (m.paused) "HOLD" else "LIVE", m.speed }, ink);
        for (0..3) |i| {
            const x = i * c.w / 3;
            const style = if (m.scene == i) ui.Style{ .fg = bg, .bg = accent, .attrs = .{ .bold = true, .reverse = frame.mode == .mono } } else ink;
            _ = c.print(x + 1, c.h - 3, " {d} {s} ", .{ i + 1, names[i] }, style);
        }
        _ = c.text(2, c.h - 1, if (c.w >= 68) "Space play   1–3 scene   ↑↓ speed   A adjust   H hide   Q quit" else "Space play   A adjust   Q quit", ink);
        if (m.panel) {
            const v = ui.layout.center(c, 34, 9);
            v.clear(ink);
            _ = v.text(2, 1, "Appearance", hot);
            _ = v.print(2, 3, "I / K   Intensity    {d}%", .{integer(m.energy * 100)}, ink);
            _ = v.print(2, 4, "B / N   Brightness   {d}%", .{integer((m.brightness - 0.25) / 0.75 * 100)}, ink);
            _ = v.text(2, 6, "R reset      Esc close", hot);
        }
    }
};

test "compact cell mode keeps the minimum size and exit visible with the panel open" {
    var studio = Studio{};
    var screen = try ui.testing.init(std.testing.allocator, &studio, 26, 6, .{ .reduced_motion = true });
    defer screen.deinit();
    screen.feed("a");
    _ = screen.step(0);
    try screen.expectContains("Tidal Studio   36 x 13 min");
    try screen.expectContains("q quit");
    try screen.resize(16, 4);
    _ = screen.step(0);
    try screen.expectContains("36 x 13 minimum");
    try screen.expectContains("q quit");
    screen.feed("q");
    try std.testing.expect(screen.finished());
}

test "terminal hover cancels capture while browser moves still drag" {
    const t = std.testing;
    var m = Studio{};
    try m.controls.add(.play, box(0, 0, 10, 10), .button);
    try m.controls.add(.speed, box(10, 0, 100, 10), .slider);
    var p = ui.hybrid.Pointer{ .x = 10, .y = 5, .mouse = .{ .x = 0, .y = 0, .button = .left, .kind = .press } };
    _ = m.pointer(p);
    try t.expectEqual(0.25, m.speed);
    p.x = 110;
    p.mouse.kind = .move;
    p.mouse.button = .right;
    try t.expectEqual(.ignore, m.pointer(p));
    try t.expectEqual(0.25, m.speed);
    p.mouse.button = .none;
    try t.expectEqual(.redraw, m.pointer(p));
    try t.expect(m.controls.held == null and m.speed == 0.25);
    p.x = 5;
    p.mouse.kind = .press;
    p.mouse.button = .left;
    _ = m.pointer(p);
    p.mouse.kind = .release;
    p.mouse.button = .middle;
    try t.expectEqual(.ignore, m.pointer(p));
    try t.expect(!m.paused and m.controls.held == .play);
    p.mouse.button = .none;
    _ = m.pointer(p);
    try t.expect(m.paused and m.controls.held == null);

    _ = m.interact(.down, 10, 5);
    _ = m.interact(.move, 110, 5);
    try t.expectEqual(2, m.speed);
    _ = m.event(.{ .focus = false });
    _ = m.interact(.up, 10, 5);
    try t.expect(m.speed == 2 and m.controls.held == null);
}

test "pause, reduced motion, scene choice and pointer release" {
    var m = Studio{};
    const t = std.testing;
    _ = m.event(.{ .key = .{ .code = .char, .cp = ' ' } });
    try t.expect(m.paused and !m.animating());
    m.select(2);
    try t.expect(m.animating());
    var buffers = ui.hybrid.Buffers{};
    defer buffers.deinit(t.allocator);
    for ([_]ui.terminal.Size{ .{ .w = 500, .h = 310 }, .{ .w = 350, .h = 604 }, .{ .w = 18, .h = 2 } }) |sz| {
        _ = try buffers.resize(t.allocator, sz.w, sz.h);
        try m.drawPixels(buffers.surface().canvas(), .{ .clock = .{ .seconds = 2, .focused = true, .last = .{}, .reduced_motion = true }, .cells = sz, .scratch = buffers.scratch() });
        try t.expect(!m.animating());
        try t.expect(m.controls.held == null);
        if (sz.w > 260) {
            const track = m.controls.targets[m.controls.len - 1];
            try t.expect(track.id == .speed);
            _ = m.interact(.down, track.r.x + 2, track.r.y + 2);
            _ = m.interact(.up, track.r.x + track.r.w + 100, 0);
            try t.expectEqual(2, m.speed);
            const button = m.controls.targets[0];
            _ = m.interact(.down, button.r.x + 1, button.r.y + 1);
            try t.expect(m.controls.held == button.id);
        } else try t.expectEqual(0, m.controls.len);
    }
}

test {
    _ = orbit;
    _ = field;
}

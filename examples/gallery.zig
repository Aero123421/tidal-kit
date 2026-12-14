//! A terminal gallery driven by the public Tidal Kit API alone.
const std = @import("std");
const ui = @import("tidal");
const widget = ui.widgets;
const Canvas = ui.Canvas;
const Str = []const u8;
const Key = ui.input.Key;
const Event = ui.input.Event;
const Action = ui.app.Action;
const bg = 0x0b101c;
const panel = 0x111a2a;
const ink = 0xf0f3fd;
const muted = 0x97a5c2;
const faint = 0x5d6e8a;
const edge = 0x2a3751;
const mix = ui.mix;
const tau = std.math.tau;
const count = 1_000_000;

const Palette = struct {
    name: Str,
    accent: u32,
    second: u32,
    sun: u32,
    zenith: u32,
    horizon: u32,
};
const palettes = [_]Palette{
    .{ .name = "Apricot", .accent = 0xffad79, .second = 0xc692ff, .sun = 0xffeda8, .zenith = 0x161340, .horizon = 0xff665e },
    .{ .name = "Fjord", .accent = 0x65e2d5, .second = 0x6895f8, .sun = 0xfff3bf, .zenith = 0x0a2040, .horizon = 0x50cfa5 },
    .{ .name = "Orchid", .accent = 0xff8cdc, .second = 0x9984fc, .sun = 0xffceeb, .zenith = 0x170e3d, .horizon = 0xe655bd },
};
const pages = [_]Str{ "Pixels", "Motion", "Inputs", "Type", "Logs" };
const titles = [_]Str{ "Twilight lake", "Rosette study", "Beacon settings", "Rich text", "Virtual log" };
const speeds = [_]f32{ 0.25, 0.5, 1, 1.5, 2, 3 };
const rates = [_]Str{ "0.25×", "0.50×", "1.00×", "1.50×", "2.00×", "3.00×" };
const curves = [_]ui.graphics.Curve{ .linear, .smooth, .sine, .cubic_out, .back_out };
const curve_names = [_]Str{ "Linear", "Smooth", "Sine", "Cubic out", "Back out" };

fn f(n: anytype) f32 {
    return @floatFromInt(n);
}
fn ir(n: f32) i32 {
    return @intFromFloat(@round(n));
}
fn dim(c: Canvas, x: usize, y: usize, w: usize, h: usize) Canvas {
    return c.view(.{ .x = x, .y = y, .w = w, .h = h });
}
fn row(c: Canvas, y: usize) Canvas {
    return dim(c, 0, y, c.w, 1);
}
fn s(fg: u32) ui.Style {
    return .{ .fg = fg, .bg = bg };
}
fn bold(fg: u32) ui.Style {
    return .{ .fg = fg, .bg = bg, .attrs = .{ .bold = true } };
}
fn hash(x: usize, y: usize) f32 {
    var z: u32 = @truncate(x *% 7583 +% y *% 67489);
    z = (z ^ (z >> 16)) *% 0x7feb352d;
    z = (z ^ (z >> 15)) *% 0x846ca68b;
    return f(z & 0xffff) / 65535;
}
fn ridge(x: f32, seed: f32) f32 {
    return 0.52 * @sin(x * 14 + seed) + 0.26 * @sin(x * 30 + seed * 4) + 0.12 * @sin(x * 66 - seed * 3) + 0.065 * @sin(x * 157 + seed) + 0.025 * @sin(x * 355);
}

// One RGB sample per terminal half-cell. Geometry is fixed in normalized
// landscape coordinates, so resizing the terminal doesn't restart the loop.
fn landscape(c: Canvas, p: Palette, t: f32, mono: bool) void {
    var data: [144 * 88 * 3]u8 = undefined;
    const w = c.w;
    const h = c.h * 2;
    if (w == 0 or h == 0) return;
    std.debug.assert(w <= 144 and h <= 88);
    const aspect = f(w) / f(h);
    const cx: f32 = 0.62;
    const cy = 0.37 + 0.032 * @sin(t * 0.42);
    const radius: f32 = @min(0.174, aspect * 0.21);
    const water: f32 = 0.657;
    const sky_mid = mix(p.zenith, p.second, 0.55);
    const ambient = mix(p.zenith, 0x030815, 0.67);
    for (0..w) |x| {
        const u = (f(x) + 0.5) / f(w);
        const dx = (u - cx) * aspect;
        const far = 0.49 - 0.10 * ridge(u, 0.7) - 0.09 * @abs(u - cx);
        const mid = 0.55 - 0.096 * ridge(u, 2) - 0.18 * @abs(u - cx);
        const near = 0.68 - 0.37 * @abs(u - cx) - 0.038 * ridge(u, 3);
        const shore = 1.14 - 0.82 * @abs(u - 0.53) + 0.044 * ridge(u, 4);
        for (0..h) |y| {
            const v = (f(y) + 0.5) / f(h);
            const noise = hash(x, y);
            var color: u32 = undefined;
            if (v < water) {
                const dist = @sqrt(dx * dx + (v - cy) * (v - cy));
                const stops = [_]u32{ p.zenith, sky_mid, p.horizon, p.accent };
                color = ui.graphics.ramp(&stops, v / water);
                const glow = @max(0, 1 - dist / (radius * 2.8));
                color = mix(color, p.accent, glow * glow);
                if (dist < radius) {
                    color = mix(p.sun, p.accent, (v - cy) / radius * 0.5 + 0.18);
                } else if (v < 0.36 and noise > 0.956) {
                    color = mix(color, ink, 0.36 + 0.30 * @sin(t * 1.8 + noise * 1170));
                }
                if (v > far) color = mix(p.zenith, p.horizon, 0.46 - 0.19 * dx * dx);
                if (v > mid) color = mix(p.zenith, p.second, 0.16 + 0.13 * (water - v));
                if (v > near) color = mix(ambient, p.zenith, 0.23);
            } else {
                const d = (v - water) / (1 - water);
                const jitter = hash(137, y);
                const ripple = @sin(54 * u + v * 91 + t * 1.3 + jitter * 4);
                color = mix(sky_mid, ambient, 0.17 + 0.83 * d + 0.09 * ripple);
                const width = radius * (0.58 + jitter * 0.64) * (1 - d * 0.42);
                const light = @max(0, 1 - @abs(dx + 0.042 * ripple) / width);
                color = mix(color, p.horizon, light * 0.91);
                if (ripple > 0.03 and light > 0.07) color = mix(color, p.sun, light * (1 - d * 0.46));
                if (v > shore) color = ambient;
            }
            const index = (y * w + x) * 3;
            data[index] = @truncate(color >> 16);
            data[index + 1] = @truncate(color >> 8);
            data[index + 2] = @truncate(color);
        }
    }
    const im = ui.image.Image.init(w, h, data[0 .. w * h * 3]) catch unreachable;
    if (!mono) im.draw(c, .cover, bg) else {
        const shades = " .:-=+*#%@";
        for (0..c.h) |y| for (0..c.w) |x| {
            const col = im.pixel(x, 2 * y);
            const luma = (col >> 16) * 3 + ((col >> 8) & 255) * 6 + (col & 255);
            c.put(x, y, shades[luma * shades.len / 2560], s(ink));
        };
    }
}

fn sweep(curve: ui.graphics.Curve, t: f32) f32 {
    const tw = ui.motion.Tween{ .curve = curve, .duration = 2.4, .repeat = .ping_pong };
    return tw.value(t);
}

fn ribbons(c: Canvas, p: Palette, t: f32, shape: usize) void {
    const dots = ui.graphics.Pixels.braille(c);
    const cx = f(dots.width()) / 2;
    const cy = f(dots.height()) / 2;
    const r = @min(cx * 0.92, cy * 0.94);
    const a = t * 0.35 + sweep(curves[shape], t) * 0.66;
    const petals = 3 + f(shape);
    for (0..c.h) |y| for (0..c.w) |x| {
        if (x % 5 == 2 and y % 3 == 1) c.put(x, y, '·', s(edge));
    };
    // Close every loop with an integer number of petals. The near and far
    // edges ease differently, so the bundle alternates between ribbon and knot.
    for (0..18) |j| {
        const layer = f(j) / 17;
        const phase = layer * 0.88 + 0.30 * @sin(a * 1.8);
        var prev: [2]i32 = undefined;
        for (0..281) |k| {
            const angle = tau * f(k) / 280;
            const lobe = angle * petals + t * 0.92 + phase * 2.3;
            const radius = r * (0.43 + 0.21 * @sin(lobe) + layer * 0.19);
            const x = ir(cx + radius * @cos(angle + a + phase * 0.25) + 0.12 * r * @cos(lobe));
            const y = ir(cy + radius * @sin(angle + a + phase * 0.25) + 0.12 * r * @sin(lobe));
            const col = ui.graphics.ramp(&.{ p.second, p.accent, p.sun }, 0.5 + 0.5 * @sin(angle * 2 + a + phase));
            if (k != 0) dots.line(prev[0], prev[1], x, y, mix(bg, col, 0.23 + layer * 0.77));
            prev = .{ x, y };
        }
    }
}

const sample =
    \\# Observatory journal
    \\
    \\Our **first light** arrived at 05:42.
    \\The valley filled with *silver mist*.
    \\
    \\> 朝の光が湖に映る。
    \\
    \\## Field notes
    \\- [x] Calibrate the sensor
    \\- [x] Capture the horizon
    \\- [ ] Export the final sequence
    \\
    \\~~~zig
    \\const fps: u32 = 24;
    \\const total = fps * 60;
    \\~~~
    \\
    \\See [the atlas](atlas) for details.
;
const snippets = [_]Str{
    \\// RGB light levels
    \\const std = @import("std");
    \\
    \\pub fn glow(x: f32) f32 {
    \\    const phase = x * std.math.tau;
    \\    return 0.5 + 0.5 * @sin(phase);
    \\}
    \\
    \\test "first frame" {
    \\    try std.testing.expect(glow(0) > 0);
    \\}
    ,
    \\# Moonrise model
    \\from math import sin, tau
    \\
    \\def glow(x: float) -> float:
    \\    return 0.5 + 0.5 * sin(x * tau)
    \\
    \\for frame in range(24):
    \\    print("light", glow(frame / 24))
    ,
    \\// Gradient cycle
    \\export function glow(x: number) {
    \\  const phase = 2 * Math.PI * x;
    \\  return 0.5 + 0.5 * Math.sin(phase);
    \\}
    \\
    \\const frame = { phase: 0.25 };
    \\console.log("light", glow(frame.phase));
};
const files = [_]Str{ "glow.zig", "glow.py", "glow.ts" };

fn pane(c: Canvas, name: Str, p: Palette) Canvas {
    const v = widget.panel(c, name, .{ .bg = bg, .edge = edge, .accent = p.accent });
    return v.view(v.bounds().inset(2, if (v.h >= 14) 1 else 0));
}

fn paintLog(p: Palette, c: Canvas, i: usize) void {
    const classes = [_]Str{ "trace", "frame", "sync", "pixel", "cache" };
    const messages = [_]Str{ "Sensor sample", "Frame ready", "Clock aligned", "Atlas refreshed", "Tile reused" };
    const k = i % classes.len;
    const fg = ([_]u32{ muted, p.accent, p.second, p.sun, 0x81dcbf })[k];
    const b: u32 = if (i % 2 == 1) panel else bg;
    c.clear(.{ .bg = b });
    _ = c.print(1, 0, "{d:0>7}", .{i + 1}, .{ .fg = muted, .bg = b });
    _ = c.text(11, 0, classes[k], .{ .fg = fg, .bg = b, .attrs = .{ .bold = true } });
    _ = c.text(19, 0, messages[k], .{ .fg = ink, .bg = b });
    if (c.w >= 56) _ = c.print(c.w - 16, 0, "{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}", .{ i / 3600 % 24, i / 60 % 60, i % 60, i * 17 % 1000 }, .{ .fg = muted, .bg = b });
    if (c.w >= 78) _ = c.print(c.w - 33, 0, "tile-{d:0>4}", .{i * 107 % 9999}, .{ .fg = p.second, .bg = b });
    if (c.w >= 98) {
        const bar = dim(c, c.w - 54, 0, 16, 1);
        widget.progress(bar, hash(i, 12), .{ .accent = mix(fg, b, 0.38), .edge = edge });
    }
}

const Gallery = struct {
    editor: widget.Editor,
    paste: ui.interaction.Paste,
    mono: bool = false,
    scene: usize = 0,
    palette: usize = 0,
    speed: usize = 2,
    shape: usize = 1,
    syntax: usize = 0,
    selection: usize = 0,
    gain: usize = 72,
    editing: bool = false,
    rejected: bool = false,
    paused: bool = false,
    help: bool = false,
    compact: bool = false,
    small: bool = false,
    reduced: bool = false,
    tab_x: usize = 0,
    tab_y: usize = 0,
    tab_width: usize = 0,
    first: ui.virtual.Viewport = .{ .first = 528622 },
    log_rows: usize = 1,
    text_view: ui.virtual.Viewport = .{},
    text_rows: usize = 1,
    text_count: usize = 0,
    time: f32 = 0,
    last: ?f64 = null,
    pub fn animating(self: *Gallery) bool {
        return !self.small and !self.help and !self.paused and self.scene <= 1;
    }
    fn select(self: *Gallery, i: usize) void {
        self.scene = i;
        self.editing = false;
        self.rejected = false;
        self.last = null;
    }
    fn adjust(self: *Gallery, positive: bool) void {
        switch (self.scene) {
            0 => self.speed = if (positive) @min(self.speed + 1, speeds.len - 1) else self.speed -| 1,
            1 => self.shape = (self.shape + if (positive) @as(usize, 1) else 4) % 5,
            2 => switch (self.selection) {
                0 => self.editing = true,
                1 => self.gain = if (positive) @min(100, self.gain + 4) else self.gain -| 4,
                else => self.palette = (self.palette + if (positive) @as(usize, 1) else 2) % 3,
            },
            3 => {
                self.syntax = (self.syntax + if (positive) @as(usize, 1) else 2) % 3;
                self.text_view.home();
            },
            else => {},
        }
    }
    fn key(self: *Gallery, k: Key) Action {
        if (k.code == .tab) {
            self.select((self.scene + if (k.mods.shift) @as(usize, 4) else 1) % 5);
            return .redraw;
        }
        if (self.editing) {
            self.rejected = false;
            if (k.code == .escape or k.code == .enter) self.editing = false else _ = self.editor.handle(k);
            return .redraw;
        }
        switch (k.code) {
            .escape => return .quit,
            .f1 => self.help = true,
            .char => switch (k.cp) {
                '1'...'5' => self.select(k.cp - '1'),
                'q' => return .quit,
                '?' => self.help = true,
                't' => self.palette = (self.palette + 1) % palettes.len,
                ' ' => if (self.scene <= 1) {
                    self.paused = !self.paused;
                    self.last = null;
                },
                else => return .ignore,
            },
            .left, .right => self.adjust(k.code == .right),
            .up, .down => if (self.scene == 2) {
                self.selection = (self.selection + if (k.code == .up) @as(usize, 2) else 1) % 3;
            } else if (self.scene <= 1) {
                self.speed = if (k.code == .up) @min(self.speed + 1, speeds.len - 1) else self.speed -| 1;
            },
            .enter => if (self.scene == 2) {
                self.adjust(true);
            },
            else => return .ignore,
        }
        return .redraw;
    }
    pub fn event(self: *Gallery, e: Event) Action {
        if (self.help) {
            if (e == .key or (e == .mouse and e.mouse.kind == .press)) {
                self.help = false;
                self.last = null;
                return .redraw;
            }
            return .ignore;
        }
        if (self.scene == 4 and self.first.handle(e, count, self.log_rows)) return .redraw;
        if (self.scene == 3 and self.text_view.handle(e, self.text_count, self.text_rows)) return .redraw;
        switch (e) {
            .key => |k| return self.key(k),
            .mouse => |m| {
                if (m.kind != .press or m.button != .left or m.y != self.tab_y or m.x < self.tab_x or self.tab_width == 0) return .ignore;
                const i = (m.x - self.tab_x) / self.tab_width;
                if (i >= 5) return .ignore;
                self.select(i);
            },
            .paste_begin, .paste_byte, .paste_end => switch (self.paste.feed(e)) {
                .complete => |bytes| {
                    if (self.editing) self.rejected = !self.editor.insert(bytes);
                },
                .rejected => self.rejected = true,
                else => return .ignore,
            },
            else => return .ignore,
        }
        return .redraw;
    }

    fn art(self: *Gallery, c: Canvas, p: Palette) void {
        const rich = c.w >= 84 and c.h >= 13;
        const sections = ui.layout.split(c, .horizontal, 2, &.{ .{ .flex = 1 }, .{ .fixed = 26 } });
        const hero = if (rich) sections[0] else c;
        if (self.scene == 0) landscape(hero, p, self.time, self.mono) else ribbons(hero, p, self.time, self.shape);
        if (!rich) return;
        const v = pane(sections[1], if (self.scene == 0) "RGB24" else "Braille", p);
        if (self.scene == 0) {
            _ = v.text(0, 0, "Twilight lake", bold(ink));
            _ = v.print(0, 1, "{d} × {d} pixels", .{ hero.w, 2 * hero.h }, s(muted));
            _ = v.text(0, 3, "Palette", s(muted));
            widget.label(row(v, 3), p.name, .right, s(p.accent));
            const stops = [_]u32{ p.zenith, p.second, p.horizon, p.accent, p.sun };
            for (0..v.w) |i| v.put(i, 4, '█', s(ui.graphics.ramp(&stops, f(i) / f(v.w - 1))));
            _ = v.text(0, 6, "Speed", s(muted));
            widget.label(row(v, 6), rates[self.speed], .right, s(ink));
            widget.progress(row(v, 7), f(self.speed + 1) / f(rates.len), .{ .accent = p.accent, .edge = edge });
            if (v.h >= 14) {
                var values: [20]f32 = undefined;
                for (&values, 0..) |*a, i| a.* = 0.42 + 0.25 * @sin(f(i) * 0.4 + self.time * 1.5) + 0.23 * @cos(f(i) * 0.8 + self.time);
                _ = v.text(0, 9, "Ripples", s(muted));
                widget.sparkline(row(v, 10), &values, .{ .accent = p.second, .bg = bg });
            }
            if (v.h >= 19) {
                _ = v.text(0, v.h - 4, "Image.draw", bold(p.second));
                _ = v.text(0, v.h - 3, "Cover fit", s(muted));
                _ = v.text(0, v.h - 2, "2 pixels per cell", s(muted));
            }
        } else {
            _ = v.print(0, 0, "{d} petals", .{3 + self.shape}, bold(ink));
            _ = v.print(0, 1, "{d} × {d} dots", .{ hero.w * 2, hero.h * 4 }, s(muted));
            const step: usize = if (v.h >= 17) 3 else 2;
            const start = if (v.h < 13 and self.shape >= 4) @as(usize, 1) else 0;
            for (curves[start..], start..) |curve, i| {
                const y = 3 + step * (i - start);
                if (y + 1 >= v.h) break;
                _ = v.text(0, y, curve_names[i], s(if (i == self.shape) ink else muted));
                widget.progress(row(v, y + 1), sweep(curve, self.time), .{ .accent = if (i == self.shape) p.accent else p.second, .edge = edge });
            }
        }
    }
    fn inputs(self: *Gallery, c: Canvas, p: Palette) void {
        const roomy = c.w >= 72 and c.h >= 12;
        const areas = ui.layout.split(c, .horizontal, 2, &.{ .{ .flex = 6 }, .{ .flex = 4 } });
        const v = pane(if (roomy) areas[0] else c, "Adjust", p);
        const step: usize = if (v.h >= 13) 4 else if (v.h >= 8) 3 else 2;
        const base = (v.h -| (step * 2 + 2)) / 2;
        for ([_]Str{ "Name", "Intensity", "Palette" }, 0..) |label, i| {
            const y = base + i * step;
            const active = self.selection == i;
            if (active) v.put(0, y, '›', bold(p.accent));
            _ = v.text(2, y, label, if (active) bold(ink) else s(muted));
            const track = dim(v, 2, y + 1, v.w - 2, 1);
            switch (i) {
                0 => {
                    widget.field(track, &self.editor, "Enter a name", self.editing, .{ .bg = bg, .accent = p.accent, .selected = panel });
                    widget.label(row(v, y), if (self.rejected) "Paste rejected" else if (self.editing) "Editing" else "Enter", .right, s(if (self.rejected) p.horizon else p.accent));
                },
                1 => {
                    widget.progress(track, f(self.gain) / 100, .{ .accent = p.accent, .edge = edge });
                    _ = v.print(v.w - 4, y, "{d: >3}%", .{self.gain}, s(p.accent));
                },
                else => widget.tabs(track, &.{ "Apricot", "Fjord", "Orchid" }, self.palette, .{ .bg = bg, .accent = p.accent, .selected = panel }),
            }
        }
        if (roomy) {
            const out = pane(areas[1], "Preview", p);
            const lamp = ui.graphics.Pixels.braille(dim(out, 0, 0, out.w, out.h - 3));
            const x = @divTrunc(lamp.width(), 2);
            const y = @divTrunc(lamp.height(), 2);
            const max = @min(x, y) - 1;
            for (0..5) |i| lamp.circle(x, y, ir(f(max) * (1 - f(i) * 0.13)), mix(edge, p.accent, 0.08 + 0.12 * f(i)));
            lamp.disc(x, y, ir(f(max) * 0.42 * f(self.gain) / 100), p.sun);
            widget.label(row(out, out.h - 2), self.editor.text(), .center, bold(ink));
            widget.label(row(out, out.h - 1), p.name, .center, s(p.accent));
        }
    }
    fn types(self: *Gallery, c: Canvas, p: Palette) void {
        const wide = c.w >= 104 and c.h >= 13;
        const parts = ui.layout.split(c, .horizontal, 2, &.{ .{ .flex = 1 }, .{ .flex = 1 } });
        const rt = ui.richtext.Theme{ .bg = bg, .fg = ink, .accent = p.accent, .function = p.sun, .keyword = p.second, .code_bg = panel };
        const doc = pane(if (wide) parts[0] else c, "Markdown", p);
        var combined: [1600]u8 = undefined;
        const languages = [_]Str{ "zig", "python", "typescript" };
        const md = if (wide) sample else std.fmt.bufPrint(&combined, "~~~{s}\n{s}\n~~~\n\n{s}", .{ languages[self.syntax], snippets[self.syntax], sample }) catch unreachable;
        self.text_count = ui.richtext.markdownHeight(doc.w, md);
        self.text_rows = doc.h;
        self.text_view.fit(self.text_count, doc.h);
        _ = ui.richtext.markdownAt(doc, md, self.text_view.first, rt);
        if (wide) {
            const code = pane(parts[1], files[self.syntax], p);
            var lines = std.mem.splitScalar(u8, snippets[self.syntax], '\n');
            var i: usize = 0;
            while (lines.next()) |line| : (i += 1) {
                if (i >= code.h) break;
                _ = code.print(0, i, "{d: >2}", .{i + 1}, s(faint));
                _ = ui.richtext.codeLine(dim(code, 4, i, code.w - 4, 1), line, ui.richtext.language(files[self.syntax]), rt);
            }
            if (i + 3 < code.h) widget.tabs(row(code, code.h - 1), &.{ "Zig", "Python", "TypeScript" }, self.syntax, .{ .accent = p.accent, .bg = bg });
        }
    }
    fn logs(self: *Gallery, c: Canvas, p: Palette) void {
        const body = dim(c, 0, 2, c.w - 2, c.h - 4);
        self.log_rows = body.h;
        _ = c.text(1, 0, "ROW", s(faint));
        _ = c.text(11, 0, "KIND", s(faint));
        _ = c.text(19, 0, "SIMULATED EVENT", s(faint));
        if (body.w >= 56) _ = c.text(body.w - 16, 0, "TIMESTAMP", s(faint));
        if (body.w >= 78) _ = c.text(body.w - 33, 0, "SOURCE", s(faint));
        if (body.w >= 98) _ = c.text(body.w - 54, 0, "LOAD", s(faint));
        const shown = self.first.drawStyled(body, count, s(ink), p, paintLog);
        widget.scrollbar(dim(c, c.w - 1, 2, 1, body.h), count, self.first.first, .{ .accent = p.accent, .bg = bg, .edge = edge });
        _ = c.print(1, c.h - 1, "{d} – {d} / 1,000,000", .{ self.first.first + 1, self.first.first + shown }, bold(p.accent));
        if (c.w > 62) _ = c.print(c.w - 24, c.h - 1, "{d} rows generated", .{shown}, s(muted));
    }
    fn overlay(self: *Gallery, c: Canvas, p: Palette) void {
        _ = self;
        ui.layout.center(c, 62, 18).clear(s(ink));
        const sheet = ui.layout.center(c, 58, 16);
        const inner = widget.panel(sheet, "Keyboard guide", .{ .bg = panel, .edge = p.accent, .accent = p.accent });
        const help_keys = [_]Str{ "Tab / Shift+Tab", "1–5", "t", "Space", "← →", "↑ ↓", "Enter", "Home / End", "q / Ctrl+C" };
        const help_actions = [_]Str{ "Cycle scenes", "Open scene", "Change palette", "Pause motion", "Adjust scene", "Speed, focus or scroll", "Edit name on Inputs", "Jump in Type / Logs", "Exit gallery" };
        for (help_keys, help_actions, 0..) |key_name, action, i| {
            _ = inner.text(2, i + 1, key_name, .{ .bg = panel, .fg = p.accent });
            _ = inner.text(20, i + 1, action, .{ .bg = panel, .fg = ink });
        }
        widget.label(row(inner, inner.h - 2), "Any key to return", .center, .{ .fg = muted, .bg = panel });
    }
    fn preview(self: *Gallery, screen: Canvas) void {
        // Keep the same scratch bounds as the full landscape. A very short
        // terminal can still be hundreds of columns wide.
        const c = ui.layout.center(screen, 144, 44);
        if (c.w == 0 or c.h == 0) return;
        const p = palettes[self.palette];
        // Ctrl+C works even while q is text input or dismisses help.
        const exit: Str = switch (c.w) {
            1 => if (self.editing or self.help) "↔" else "q",
            2...5 => "^C",
            6...10 => "Ctrl+C",
            else => "Ctrl+C quit",
        };
        widget.label(row(c, c.h - 1), exit, .center, bold(p.accent));
        if (c.h < 2) return;
        const size: Str = if (c.w >= 17) "Resize to 52 × 16" else if (c.w >= 15) "Resize to 52×16" else if (c.w >= 5) "52×16" else "↔";
        widget.label(row(c, c.h - 2), size, .center, s(muted));
        if (c.h < 3 or c.w < 7) return;
        widget.label(row(c, 0), "Gallery", .left, bold(ink));
        if (c.w >= 15) {
            const title = if (self.help) "Help" else if (self.editing) "Editing" else pages[self.scene];
            widget.label(row(c, 0), title, .right, s(p.accent));
        }
        if (c.h < 4 or c.w < 16) return;
        const body = dim(c, 0, 1, c.w, c.h - 3);
        if (self.help) return widget.label(body, "Any key to close", .center, s(ink));
        if (self.scene < 2 and body.h == 1) return widget.label(body, titles[self.scene], .center, s(ink));
        switch (self.scene) {
            0 => landscape(body, p, self.time, self.mono),
            1 => ribbons(body, p, self.time, self.shape),
            2 => {
                widget.field(row(body, 0), &self.editor, "Enter a name", self.editing, .{ .bg = bg, .accent = p.accent, .selected = panel });
                if (self.rejected) return widget.label(row(body, 1), "Paste rejected", .left, bold(p.accent));
                _ = body.print(0, 1, "Intensity {d}%", .{self.gain}, s(ink));
                widget.label(row(body, 2), p.name, .left, s(p.accent));
            },
            3 => if (body.h >= 4) self.types(body, p) else widget.label(body, files[self.syntax], .left, bold(p.accent)),
            else => {
                self.log_rows = body.h;
                _ = self.first.drawStyled(body, count, s(ink), p, paintLog);
            },
        }
    }

    pub fn draw(self: *Gallery, screen: Canvas, frame: ui.app.Frame) void {
        screen.clear(s(ink));
        self.small = screen.w < 52 or screen.h < 16;
        self.reduced = frame.reduced_motion;
        if (self.small) {
            self.tab_width = 0;
            self.last = null;
            return self.preview(screen);
        }
        if (self.last) |last| {
            if (self.animating() and frame.focused and !self.reduced) {
                const elapsed: f32 = @floatCast(@min(0.125, frame.seconds - last));
                self.time += elapsed * speeds[self.speed];
            }
        }
        self.last = frame.seconds;
        const p = palettes[self.palette];
        const c = ui.layout.center(screen, @min(screen.w - 4, 144), @min(screen.h - 2, 44));
        self.compact = c.h < 20;
        self.tab_width = if (c.w >= 65) 12 else 9;
        const nav_w = self.tab_width * 5;
        self.tab_x = c.ox + (c.w - nav_w) / 2;
        self.tab_y = c.oy;
        if (c.w >= 90) {
            _ = c.text(0, 0, "≋", bold(p.accent));
            _ = c.text(2, 0, "TIDAL / LAB", bold(ink));
            _ = c.text(c.w - 11, 0, "●", s(p.accent));
            _ = c.text(c.w - 9, 0, p.name, s(muted));
        }
        for (pages, 0..) |name, i| {
            const tab = dim(c, self.tab_x - c.ox + i * self.tab_width, 0, self.tab_width, 1);
            const active = i == self.scene;
            const fill = if (active) ui.Style{ .fg = p.accent, .bg = bg, .attrs = .{ .reverse = true, .bold = true } } else s(muted);
            tab.clear(fill);
            var label: [22]u8 = undefined;
            const desc = std.fmt.bufPrint(&label, "{d} {s}", .{ i + 1, name }) catch unreachable;
            widget.label(tab, if (self.tab_width == 9) name else desc, .center, fill);
        }
        const title = titles[self.scene];
        const caption = ([_]Str{ "Half-block rendering", "Easing & curves", "Live preview", "Markdown + syntax", "1,000,000 rows" })[self.scene];
        const title_y: usize = if (self.compact) 2 else 3;
        _ = c.print(0, title_y, "0{d}", .{self.scene + 1}, bold(p.accent));
        _ = c.text(4, title_y, title, bold(ink));
        if (c.w > 75) _ = c.text(25, title_y, caption, s(muted));
        if (self.scene <= 1) {
            if (self.paused or self.reduced or !frame.focused) {
                widget.label(row(c, title_y), if (self.reduced) "STILL" else "PAUSED", .right, s(muted));
            } else {
                _ = c.print(c.w - 16, title_y, "{s: >6}   LIVE", .{rates[self.speed]}, s(p.accent));
                widget.spinner(dim(c, c.w - 2, title_y, 1, 1), @intFromFloat(self.time * 10), s(p.accent));
            }
        } else widget.label(row(c, title_y), if (self.scene == 4) "LAZY" else if (self.scene == 3) files[self.syntax] else if (self.editing) "EDIT" else "READY", .right, s(p.accent));
        const pad: usize = if (self.compact) 2 else 3;
        const y = title_y + 2;
        const body = dim(c, 0, y, c.w, c.h - y - pad);
        switch (self.scene) {
            0, 1 => self.art(body, p),
            2 => self.inputs(body, p),
            3 => self.types(body, p),
            else => self.logs(body, p),
        }
        if (!self.compact) c.fill(.{ .y = c.h - 2, .w = c.w, .h = 1 }, '─', s(edge));
        const hint: Str = if (self.editing) "Enter / Esc  finish    ^U  clear" else ([_]Str{
            "← →  speed    Space  pause",
            "← →  petals   ↑ ↓  speed",
            "↑ ↓  field    Enter  edit    ← →  adjust",
            "← →  language    ↑ ↓  scroll",
            "↑ ↓  scroll   PgUp / PgDn   Home / End",
        })[self.scene];
        _ = c.text(0, c.h - 1, hint, s(muted));
        if (!self.editing) widget.label(row(c, c.h - 1), if (c.w >= 88) "Tab  next    t  palette    ?  help    q  quit" else "? help", .right, s(p.accent));
        if (self.help) self.overlay(screen, p);
    }
};
const usage =
    \\Usage: gallery
    \\
    \\Explore five interactive views. Resize to at least 52 columns and 16 rows.
    \\1 Lake    2 Rosette    3 Settings    4 Rich text    5 Virtual log
    \\Tab changes view, t switches colors, ? opens help and Ctrl+C exits.
    \\
;

pub fn main() !u8 {
    var args = try std.process.argsWithAllocator(std.heap.page_allocator);
    defer args.deinit();
    _ = args.skip();
    if (args.next()) |arg| {
        const help = std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h");
        if (help and args.next() == null) {
            try std.io.getStdOut().writeAll(usage);
            return 0;
        }
        try std.io.getStdErr().writeAll(usage);
        return 2;
    }
    var data: [240]u8 = undefined;
    var paste: [240]u8 = undefined;
    const hints = ui.app.Capabilities.detect();
    var lab = Gallery{ .editor = widget.Editor.init(&data), .paste = .{ .storage = &paste }, .mono = hints.mode == .mono };
    _ = lab.editor.insert("Moonrise");
    try ui.run(std.heap.page_allocator, &lab, .{ .fps = 24, .terminal = .{ .standalone = true, .focus = true, .mouse = true } });
    return 0;
}

test "all scenes, reduced motion, tiny screens, navigation and help" {
    var data: [240]u8 = undefined;
    var clip: [240]u8 = undefined;
    var lab = Gallery{ .editor = widget.Editor.init(&data), .paste = .{ .storage = &clip } };
    var frame = ui.app.Frame{ .seconds = 1, .focused = true, .last = .{} };
    for ([_][2]usize{ .{ 10, 2 }, .{ 16, 4 }, .{ 40, 10 }, .{ 52, 16 }, .{ 66, 19 }, .{ 80, 24 }, .{ 96, 36 }, .{ 124, 42 }, .{ 200, 70 } }) |size| {
        var grid = try ui.Grid.init(std.testing.allocator, size[0], size[1]);
        defer grid.deinit();
        for (0..5) |i| {
            _ = lab.event(.{ .key = .{ .code = .char, .cp = @intCast('1' + i) } });
            try std.testing.expect(lab.scene == i);
            for (0..3) |j| {
                lab.mono = j == 1;
                frame.reduced_motion = j == 2;
                frame.seconds += 0.04;
                lab.draw(grid.canvas(), frame);
                _ = lab.event(.{ .key = .{ .code = .char, .cp = '?' } });
                lab.draw(grid.canvas(), frame);
                _ = lab.event(.{ .key = .{ .code = .escape } });
                _ = lab.event(.{ .key = .{ .code = .char, .cp = 't' } });
            }
        }
    }
    _ = lab.event(.{ .key = .{ .code = .end } });
    try std.testing.expect(lab.first.first + lab.log_rows == count);
    _ = lab.event(.{ .mouse = .{ .x = lab.tab_x + lab.tab_width * 2, .y = lab.tab_y, .kind = .press, .button = .left } });
    try std.testing.expect(lab.scene == 2);
    _ = lab.event(.{ .key = .{ .code = .enter } });
    _ = lab.event(.paste_begin);
    for ("海") |b| _ = lab.event(.{ .paste_byte = b });
    _ = lab.event(.paste_end);
    try std.testing.expectEqualStrings("海", lab.editor.text());
}

test "gallery previews reserve exit and resize rows through editing and reflow" {
    const t = std.testing;
    var data: [32]u8 = undefined;
    var clip: [32]u8 = undefined;
    var lab = Gallery{ .editor = widget.Editor.init(&data), .paste = .{ .storage = &clip }, .mono = true };
    var screen = try ui.testing.init(t.allocator, &lab, 52, 16, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    const old_tab = lab.tab_x + lab.tab_width;
    for ([_][2]usize{ .{ 210, 10 }, .{ 40, 10 }, .{ 26, 6 }, .{ 16, 4 } }) |size| {
        try screen.resize(size[0], size[1]);
        _ = screen.step(0);
        try screen.expectContains(if (size[0] >= 17) "Resize to 52 × 16" else "Resize to 52×16");
        try screen.expectContains("Ctrl+C quit");
        screen.click(old_tab, lab.tab_y);
        try t.expect(lab.scene == 0 and !lab.animating());
    }
    try screen.expectContains("Twilight lake");
    screen.feed("3\rq");
    _ = screen.step(0);
    try screen.expectContains("Editing");
    try screen.expectContains("Ctrl+C quit");
    try t.expectEqualStrings("q", lab.editor.text());
    try screen.resize(4, 2);
    _ = screen.step(0);
    try screen.expectContains("^C");
    _ = screen.press(.escape);
    try screen.resize(1, 1);
    _ = screen.step(0);
    try screen.expectContains("q");
    try screen.resize(52, 16);
    _ = screen.step(0);
    try screen.expectContains("Beacon settings");
    try t.expect(lab.tab_width > 0);
}

test "pause, help, palette, editing shortcuts and timeline" {
    var data: [12]u8 = undefined;
    var clip: [12]u8 = undefined;
    var lab = Gallery{ .editor = widget.Editor.init(&data), .paste = .{ .storage = &clip } };
    var grid = try ui.Grid.init(std.testing.allocator, 100, 24);
    defer grid.deinit();
    var frame = ui.app.Frame{ .seconds = 0, .focused = true, .last = .{} };
    lab.draw(grid.canvas(), frame);
    frame.seconds = 0.1;
    lab.draw(grid.canvas(), frame);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), lab.time, 0.001);
    _ = lab.key(.{ .code = .char, .cp = ' ' });
    try std.testing.expect(!lab.animating());
    frame.seconds = 60;
    lab.draw(grid.canvas(), frame);
    _ = lab.key(.{ .code = .char, .cp = ' ' });
    frame.seconds = 120;
    lab.draw(grid.canvas(), frame);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), lab.time, 0.001);
    _ = lab.key(.{ .code = .f1 });
    try std.testing.expect(!lab.animating());
    _ = lab.event(.{ .key = .{ .code = .char, .cp = 't' } });
    try std.testing.expect(lab.animating() and lab.palette == 0);
    _ = lab.key(.{ .code = .tab });
    _ = lab.key(.{ .code = .left });
    _ = lab.key(.{ .code = .left });
    try std.testing.expect(lab.shape == curves.len - 1);
    lab.draw(grid.canvas(), frame);
    _ = lab.key(.{ .code = .tab });
    try std.testing.expect(!lab.animating());
    _ = lab.key(.{ .code = .enter });
    for ("qt?31") |ch| _ = lab.key(.{ .code = .char, .cp = ch });
    _ = lab.event(.paste_begin);
    for ("overlong paste") |b| _ = lab.event(.{ .paste_byte = b });
    _ = lab.event(.paste_end);
    try std.testing.expect(lab.editing and lab.rejected and lab.palette == 0);
    try std.testing.expectEqualStrings("qt?31", lab.editor.text());
    _ = lab.key(.{ .code = .escape });
    _ = lab.key(.{ .code = .down });
    _ = lab.key(.{ .code = .left });
    _ = lab.key(.{ .code = .down });
    _ = lab.key(.{ .code = .right });
    try std.testing.expect(lab.gain == 68 and lab.palette == 1);
    _ = lab.key(.{ .code = .tab });
    lab.draw(grid.canvas(), frame);
    _ = lab.event(.{ .key = .{ .code = .page_down } });
    try std.testing.expect(lab.text_view.first > 0);
    _ = lab.key(.{ .code = .right });
    try std.testing.expect(lab.syntax == 1 and lab.text_view.first == 0);
    _ = lab.key(.{ .code = .tab, .mods = .{ .shift = true } });
    try std.testing.expect(lab.scene == 2 and lab.key(.{ .code = .char, .cp = 'q' }) == .quit);
}

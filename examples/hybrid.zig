//! Paper Tide. One simulation, two terminal views. See docs/HYBRID.md.
const std = @import("std");
const ui = @import("tidal");
const ctl = ui.controls;
const box = ctl.box;
const sea = [_]u32{ 0x4f6591, 0x345a80, 0x235573, 0x13475d, 0x10384d, 0x0c2b41, 0x081d34 };
const mint = 0x8fead4;
const Id = enum { play, wind };
const Group = ctl.Group(Id, 2);
fn f(x: usize) f32 {
    return @floatFromInt(x);
}
fn i(x: f32) i32 {
    return @intFromFloat(@round(x));
}

const Tide = struct {
    wind: f32 = 0.6,
    time: f32 = 0,
    last: ?f64 = null,
    paused: bool = false,
    reduced: bool = false,
    can_switch: bool = false,
    group: Group = .{},
    pointer_space: [4]usize = @splat(0),
    pub fn modeChanged(m: *Tide, _: ui.hybrid.Mode) void {
        m.group = .{};
    }

    pub fn animating(m: *Tide) bool {
        return !m.paused;
    }
    fn tick(m: *Tide, frame: ui.app.Frame) void {
        m.reduced = frame.reduced_motion;
        if (m.reduced or m.paused or !frame.focused) {
            m.last = null;
            return;
        }
        const dt: f32 = @floatCast(std.math.clamp(frame.seconds - (m.last orelse frame.seconds), 0, 0.15));
        m.time = @mod(m.time + dt * (0.25 + m.wind * 1.5), std.math.tau);
        m.last = frame.seconds;
    }
    fn wave(m: *const Tide, x: f32, layer: usize) f32 {
        const k = f(layer);
        return 0.42 + 0.068 * k + (0.014 + 0.046 * m.wind) *
            (@sin(8 * x + k - m.time) + 0.48 * @sin(13 * x - 1.6 * k + 2 * m.time));
    }
    fn play(m: *Tide) void {
        if (m.reduced) m.time = @mod(m.time + 0.24, std.math.tau) else m.paused = !m.paused;
        m.last = null;
    }
    fn label(m: *const Tide) []const u8 {
        return if (m.reduced) "Step" else if (m.paused) "Play" else "Pause";
    }
    pub fn event(m: *Tide, e: ui.input.Event) ui.app.Action {
        switch (e) {
            .key => |k| switch (k.code) {
                .escape => return .quit,
                .left => m.wind = @max(0, m.wind - 0.05),
                .right => m.wind = @min(1, m.wind + 0.05),
                .tab => m.group.next(k.mods.shift),
                .enter => if (m.group.focus == .wind) {
                    m.wind = 0.6;
                } else m.play(),
                .char => switch (k.cp) {
                    'q', 'Q' => return .quit,
                    ' ' => m.play(),
                    else => return .ignore,
                },
                else => return .ignore,
            },
            .mouse => |v| return m.interact(v, null),
            .focus => |focused| if (!focused) {
                _ = m.group.pointer(.cancel, 0, 0);
            },
            else => return .ignore,
        }
        return .redraw;
    }
    pub fn pointer(m: *Tide, p: ui.hybrid.Pointer) ui.app.Action {
        return m.interact(p.mouse, p);
    }
    fn interact(m: *Tide, mouse: ui.input.Mouse, pixel: ?ui.hybrid.Pointer) ui.app.Action {
        if (mouse.button != .left and !(mouse.button == .none and mouse.kind != .press)) return .ignore;
        // A hover can be the first evidence of a missed release. Clear
        // capture before hit testing so it cannot seek the held slider.
        if (mouse.kind == .move and mouse.button == .none and m.group.held != null)
            _ = m.group.pointer(.cancel, 0, 0);
        const phase: ctl.Phase = switch (mouse.kind) {
            .press => .down,
            .move => .move,
            .release => .up,
        };
        const update = if (pixel) |p| m.group.pointer(phase, p.x, p.y) else m.group.pointerCell(phase, mouse.x, mouse.y);
        if (update) |change| switch (change.id) {
            .wind => m.wind = change.value.?,
            .play => m.play(),
        };
        return .redraw;
    }

    fn begin(m: *Tide, cells: ui.terminal.Size, w: usize, h: usize) void {
        // Both the terminal grid and the raster affect pointer mapping.
        const space = [4]usize{ cells.w, cells.h, w, h };
        if (!std.meta.eql(m.pointer_space, space)) _ = m.group.pointer(.cancel, 0, 0);
        m.pointer_space = space;
        m.group.begin();
    }
    fn drawSea(m: *const Tide, c: ui.Canvas) void {
        const pix = ui.graphics.Pixels.braille(c);
        const w = f(c.w * 2);
        const h = f(c.h * 4);
        pix.disc(i(w * 0.74), i(h * 0.22), i(@min(w, h) * 0.095), 0xffdcab);
        for (0..sea.len) |k| {
            var prev = i(h * m.wave(0, k));
            for (1..c.w * 2) |x| {
                const y = i(h * m.wave(f(x) / w, k));
                pix.line(@intCast(x - 1), prev, @intCast(x), y, ui.mix(sea[k], mint, 0.55));
                prev = y;
            }
        }
        const bx = i(w * 0.4);
        const by = i(h * m.wave(0.4, 2));
        // Short previews have less sky above the waterline.
        const sail = @min(9, bx, @max(1, by - 2));
        for (0..@as(usize, @intCast(sail))) |n| {
            const y: i32 = @intCast(n);
            pix.line(bx - y, by - sail - 2 + y, bx, by - sail - 2 + y, 0xfff2de);
        }
        pix.line(bx - sail, by - 1, bx + sail - 1, by - 1, 0xffac88);
    }
    fn preview(m: *const Tide, c: ui.Canvas, ink: ui.Style) void {
        if (c.w == 0 or c.h == 0) return;
        const footer = c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 });
        _ = ui.hints.draw(footer, &.{
            .{ .key = "Space", .label = m.label(), .compact = "", .priority = 2 },
            .{ .key = "←→", .label = "wind", .compact = "", .priority = 3 },
            .{ .key = if (m.can_switch) "M" else "", .label = "pixels" },
            .{ .key = "q", .label = "quit", .compact = if (c.w < 6) "" else null, .priority = 4 },
        }, .{ .alignment = .center, .key = ink, .label = ink }) catch unreachable;
        if (c.h < 2) return;
        const size: []const u8 = if (c.w >= 17) "Resize to 38 × 10" else if (c.w >= 15) "Resize to 38×10" else if (c.w >= 5) "38×10" else "↔";
        ui.widgets.label(c.view(.{ .y = c.h - 2, .w = c.w, .h = 1 }), size, .center, ink);
        if (c.h < 3 or c.w < 10) return;
        _ = c.text(0, 0, "Paper Tide", ink);
        if (c.h == 4 and c.w >= 15) {
            const status = c.view(.{ .y = 1, .w = c.w, .h = 1 });
            _ = status.print(0, 0, "Wind {d}%", .{i(m.wind * 100)}, ink);
            ui.widgets.label(status, m.label(), .right, ink);
        } else if (c.w >= 15) {
            var buf: [16]u8 = undefined;
            const wind = std.fmt.bufPrint(&buf, "{d}%", .{i(m.wind * 100)}) catch unreachable;
            ui.widgets.label(c, wind, .right, ink);
        }
        if (c.h >= 5) m.drawSea(c.view(.{ .y = 1, .w = c.w, .h = c.h - 3 }));
    }
    pub fn draw(m: *Tide, c: ui.Canvas, frame: ui.app.Frame) void {
        m.tick(frame);
        m.begin(.{ .w = c.w, .h = c.h }, 0, 0);
        defer m.group.end();
        const ink = ui.Style{ .fg = mint, .bg = 0x081529 };
        c.clear(ink);
        if (c.w < 38 or c.h < 10) return m.preview(c, ink);
        _ = c.text(1, 0, "Paper Tide", ink);
        m.drawSea(c.view(.{ .y = 1, .w = c.w, .h = c.h - 4 }));
        const row = c.h - 3;
        m.group.add(.play, box(1, f(row), 7, 1), .button) catch unreachable;
        m.group.add(.wind, box(16, f(row), f(c.w - 23), 1), .slider) catch unreachable;
        _ = c.text(1, row, m.label(), .{ .bg = ink.bg, .fg = mint, .attrs = .{ .reverse = m.group.active(.play) } });
        _ = c.text(10, row, "Wind", .{ .bg = ink.bg, .attrs = .{ .underline = m.group.active(.wind) } });
        const track = c.view(.{ .x = 16, .y = row, .w = c.w - 23, .h = 1 });
        if (frame.mode == .mono) {
            // At zero, an unfilled progress bar would hide the entire target.
            track.fill(track.bounds(), '─', ink);
            track.put(@intFromFloat(@round(m.wind * f(track.w - 1))), 0, '◆', ink);
        } else ui.widgets.progress(track, m.wind, .{ .accent = mint });
        _ = c.print(c.w - 5, row, "{d}%", .{i(m.wind * 100)}, ink);
        _ = c.text(1, row + 2, if (m.can_switch) "Space   ← → wind   M pixels   Q quit" else "Space   ← → wind   Q quit", ink);
    }

    pub fn drawPixels(m: *Tide, c: ui.raster.Canvas, frame: ui.hybrid.Frame) !void {
        m.tick(frame.clock);
        m.begin(frame.cells, c.surface.w, c.surface.h);
        defer m.group.end();
        const w = f(c.surface.w);
        const h = f(c.surface.h);
        c.gradient(box(0, 0, w, h), 0, 0x222644, 0xf89877, 255);
        const r = @min(w, h) * 0.11;
        c.glow(0.74 * w, 0.24 * h, 3.4 * r, 0xff975a, 150);
        c.circle(0.74 * w, 0.24 * h, r, 0xffdfb3, 255);
        var storage: [96]ui.vector.Vertex = undefined;
        var p = ui.vector.Path.init(&storage);
        for (sea, 0..) |color, k| {
            p.reset();
            try p.moveTo(0, h);
            for (0..81) |n| {
                const x = f(n) / 80;
                try p.lineTo(w * x, h * m.wave(x, k));
            }
            try p.lineTo(w, h);
            try p.fill(c, .{ .color = color });
        }
        // Draw the sail in local coordinates. The transform follows the waterline.
        const s = r / 42;
        const tilt = 0.1 * @sin(m.time) * m.wind;
        const pose = (ui.vector.Transform{}).scaled(s, s).rotated(tilt).translated(w * 0.4, h * m.wave(0.4, 2));
        p.reset();
        try p.moveTo(-34, -14);
        try p.lineTo(3, -68);
        try p.quadraticTo(-3, -42, 3, -14);
        try p.close();
        try p.moveTo(8, -55);
        try p.lineTo(32, -14);
        try p.lineTo(8, -14);
        try p.fill(c, .{ .transform = pose, .color = 0xfff1d8 });
        p.reset();
        try p.moveTo(-40, -9);
        try p.lineTo(40, -9);
        try p.lineTo(26, 3);
        try p.lineTo(-29, 3);
        try p.fill(c, .{ .transform = pose, .color = 0xff9374 });

        if (w < 288 or h < 198) return;
        _ = ui.typeface.text(c, 22, 22, "Paper Tide", .{ .bold = true, .size = @min(32, w * 0.065), .tracking = -0.6 });
        const bar = box(@max(12, (w - 410) / 2), h - 85, @min(w - 24, 410), 50);
        const theme = ctl.Style{ .accent = mint };
        try theme.glass(c, bar, 25, 9, 102, frame.scratch);
        const button = box(bar.x + 8, bar.y + 8, 70, 34);
        const slider = box(bar.x + 165, bar.y + 10, bar.w - 187, 30);
        try m.group.add(.play, button, .button);
        try m.group.add(.wind, slider, .slider);
        c.rect(button, 17, if (m.group.active(.play)) 0xffffff else mint, 255);
        const face = ui.typeface.Style{ .size = 14, .color = 0x102239, .bold = true };
        _ = ui.typeface.text(c, button.x + 35 - ui.typeface.width(m.label(), face) / 2, button.y + 10, m.label(), face);
        var buf: [20]u8 = undefined;
        const wind = try std.fmt.bufPrint(&buf, "Wind {d}%", .{i(100 * m.wind)});
        _ = ui.typeface.text(c, bar.x + 89, bar.y + 18, wind, .{ .size = 13 });
        theme.slider(c, slider, m.wind, m.group.active(.wind));
        const hint = "Space    ←  →   wind    M   cells    Q   quit";
        const style = ui.typeface.Style{ .size = 12, .color = 0xbcd2dc };
        _ = ui.typeface.text(c, (w - ui.typeface.width(hint, style)) / 2, h - 24, hint, style);
    }
};

test "wind reaches both cell endpoints and keeps its last value through reflow" {
    var m = Tide{};
    var screen = try ui.testing.init(std.testing.allocator, &m, 38, 10, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.click(16, 7);
    try std.testing.expectEqual(0, m.wind);
    _ = screen.step(0);
    try screen.expectContains("◆──────────────");
    screen.click(30, 7);
    try std.testing.expectEqual(1, m.wind);
    _ = screen.step(0);
    try screen.expectContains("──────────────◆");
    _ = screen.dispatch(.{ .mouse = .{ .x = 23, .y = 7, .kind = .press, .button = .left } });
    try std.testing.expectEqual(0.5, m.wind);
    try screen.resize(83, 10);
    _ = screen.step(0);
    _ = screen.dispatch(.{ .mouse = .{ .x = 23, .y = 7, .kind = .release, .button = .left } });
    try std.testing.expectEqual(0.5, m.wind);
}

test "paper tide keeps keyboard feedback while the pointer controls are hidden" {
    const t = std.testing;
    var m = Tide{ .can_switch = true };
    var screen = try ui.testing.init(t.allocator, &m, 40, 10, .{ .mode = .mono, .reduced_motion = true });
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.dispatch(.{ .mouse = .{ .x = 24, .y = 7, .kind = .press, .button = .left } });
    try t.expect(m.group.held == .wind and m.wind == 0.5);
    try screen.resize(26, 6);
    _ = screen.step(0);
    try screen.expectContains("Paper Tide");
    try screen.expectContains("Resize to 38 × 10");
    try screen.expectContains("q quit");
    try t.expect(m.group.len == 0 and m.group.held == null);
    _ = screen.dispatch(.{ .mouse = .{ .x = 16, .y = 7, .kind = .release, .button = .left } });
    try screen.resize(16, 4);
    _ = screen.press(.right);
    _ = screen.step(0);
    try screen.expectContains("Wind 55%");
    try screen.expectContains("Step");
    try screen.expectContains("Resize to 38×10");
    try screen.expectContains("q quit");
    try screen.resize(4, 2);
    _ = screen.step(0);
    try screen.expectContains("q");
    try screen.resize(1, 1);
    _ = screen.step(0);
    try screen.expectContains("q");
    try screen.resize(40, 10);
    _ = screen.step(0);
    try screen.expectContains("55%");
    try t.expect(m.group.len == 2);
}

test "buttonless motion restores hover without seeking or clicking" {
    const t = std.testing;
    var m = Tide{};
    var screen = try ui.testing.init(t.allocator, &m, 38, 10, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x1b[<0;24;8M\x1b[<35;2;8M\x1b[<32;31;8M");
    try t.expect(m.group.held == null and m.wind == 0.5);
    screen.feed("\x1b[<0;2;8M\x1b[<35;2;8M\x1b[<3;2;8m");
    try t.expect(!m.paused and m.group.hover == .play);
    screen.feed("\x1b[<0;2;8M\x1b[<2;2;8m");
    try t.expect(!m.paused and m.group.held == .play);
    screen.feed("\x1b[<3;2;8m");
    try t.expect(m.paused);
    screen.feed("\x1b[<0;2;8M");
    try screen.resize(50, 10);
    _ = screen.step(0);
    screen.feed("\x1b[<0;2;8m");
    try t.expect(m.paused and m.group.held == null);
}

const usage =
    \\Usage: hybrid [--cells | --kitty]
    \\
    \\Sail a paper boat. Choose cells or force graphics on a Kitty-compatible
    \\terminal. The default uses graphics on supported local terminals.
    \\Left/Right adjust wind. Space pauses or steps in reduced motion.
    \\With graphics enabled, m switches views. Press q to quit.
    \\
;

pub fn main() !u8 {
    const alloc = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(alloc);
    defer args.deinit();
    _ = args.next();
    var pixels = ui.presenter.autoKitty();
    if (args.next()) |arg| {
        const cells = std.mem.eql(u8, arg, "--cells");
        const kitty = std.mem.eql(u8, arg, "--kitty");
        const help = std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h");
        if (args.next() != null or (!cells and !kitty and !help)) {
            try std.io.getStdErr().writeAll(usage);
            return 2;
        }
        if (help) {
            try std.io.getStdOut().writeAll(usage);
            return 0;
        }
        pixels = kitty;
    }
    var m = Tide{ .can_switch = pixels };
    try ui.hybrid.run(alloc, &m, .{
        .mode = if (pixels) .kitty else .cells,
        .toggle_key = 'm',
        .app = .{ .fps = 24, .terminal = .{ .standalone = true, .quit_during_output = true, .mouse = true, .focus = true } },
        .max_pixel_fps = 15,
        .limit = .{ .w = 768, .h = 480 },
    });
    return 0;
}

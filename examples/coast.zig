//! A half-block scene you can inspect in a terminal. Try `zig build coast`.
//! Press I or click to sample a cell, arrows to move, Space to pause, Q to quit.
const std = @import("std");
const ui = @import("tidal");
const art = @import("coast_art.zig");
const allocator = std.heap.page_allocator;
const options = ui.app.Options{
    .fps = 10,
    .terminal = .{ .standalone = true, .mouse = true, .focus = true, .quit_during_output = true },
};

const Point = struct { x: usize, y: usize };
const Coast = struct {
    scene: ui.Grid,
    cursor: ?Point = null,
    reflection: Point = .{ .x = 0, .y = 0 },
    paused: bool = false,
    lettering: bool = true,
    reduced: bool = false,
    frame: usize = 0,
    previous: ?f64 = null,

    pub fn animating(self: *const Coast) bool {
        return !self.paused and self.cursor == null;
    }

    pub fn event(self: *Coast, ev: ui.input.Event) ui.app.Action {
        switch (ev) {
            .mouse => |m| {
                if (m.kind != .press or m.button != .left) return .ignore;
                self.cursor = .{ .x = m.x, .y = m.y };
            },
            .key => |key| switch (key.code) {
                .escape => if (self.cursor != null) {
                    self.cursor = null;
                } else return .quit,
                .down, .up, .left, .right => {
                    const pt = self.cursor orelse self.reflection;
                    self.cursor = switch (key.code) {
                        .left => .{ .x = pt.x -| 1, .y = pt.y },
                        .right => .{ .x = pt.x +| 1, .y = pt.y },
                        .up => .{ .x = pt.x, .y = pt.y -| 1 },
                        .down => .{ .x = pt.x, .y = pt.y +| 1 },
                        else => unreachable,
                    };
                },
                .char => switch (key.cp) {
                    'q', 'Q' => return .quit,
                    'i', 'I' => self.cursor = if (self.cursor == null) self.reflection else null,
                    't', 'T' => self.lettering = !self.lettering,
                    ' ' => if (self.reduced or self.cursor != null) {
                        self.frame = (self.frame + 1) % art.frames;
                    } else {
                        self.paused = !self.paused;
                    },
                    else => return .ignore,
                },
                else => return .ignore,
            },
            .focus => {},
            else => return .ignore,
        }
        self.previous = null;
        return .redraw;
    }

    pub fn draw(self: *Coast, c: ui.Canvas, clock: ui.app.Frame) void {
        self.reduced = clock.reduced_motion;
        if (self.animating() and clock.focused and !self.reduced) {
            if (self.previous) |last| {
                if (clock.seconds > last) self.frame = (self.frame + 1) % art.frames;
            }
            self.previous = clock.seconds;
        } else self.previous = null;

        // Fit the canvas to the terminal, sampling its two half-rows independently.
        if (c.w == 0 or c.h == 0) return;
        const w = @max(1, @min(c.w, c.h * art.columns / art.rows));
        const h = @max(1, @min(c.h, c.w * art.rows / art.columns));
        const x0 = (c.w - w) / 2;
        const y0 = (c.h - h) / 2;
        self.reflection = .{ .x = x0 + w / 2, .y = y0 + h * 7 / 9 };
        c.clear(.{ .bg = 0x0a162d });
        const area = c.view(.{ .x = x0, .y = y0, .w = w, .h = h });
        const source = self.scene.canvas();
        art.draw(ui.graphics.Pixels.half(source), self.frame, self.lettering and w >= art.columns);
        for (0..h) |y| {
            for (0..w) |x| {
                const sx = (2 * x + 1) * art.columns / (2 * w);
                area.put(x, y, '▀', .{
                    .fg = sample(source, sx, 2 * y, h),
                    .bg = sample(source, sx, 2 * y + 1, h),
                });
            }
        }
        if (self.lettering and w < art.columns) art.smallTitle(ui.graphics.Pixels.half(area));
        if (clock.mode == .mono) {
            for (0..h) |y| for (0..w) |x| {
                const pair = area.get(x, y).style;
                area.put(x, y, shade(pair), pair);
            };
        }
        const help: []const u8 = if (self.reduced) "I inspect   Space step   T title   Q quit" else if (self.paused) "I inspect   Space play   T title   Q quit" else "I inspect   Space pause   T title   Q quit";
        if (self.cursor == null and c.w >= help.len and c.h > y0 + h)
            _ = c.text((c.w - help.len) / 2, c.h - 1, help, .{ .fg = 0xb0e5d9, .bg = 0x0a162d });

        if (self.cursor) |*pt| {
            pt.x = std.math.clamp(pt.x, x0, x0 + w - 1);
            pt.y = std.math.clamp(pt.y, y0, y0 + h - 1);
            const selected = c.get(pt.x, pt.y);
            const bar = if (pt.y < c.h / 2) c.h - 1 else 0;
            const style = ui.Style{ .fg = 0xfff3ce, .bg = 0x0a162d };
            c.fill(.{ .y = bar, .w = c.w, .h = 1 }, ' ', style);
            c.put(pt.x, pt.y, '+', .{ .fg = 0x101b38, .bg = 0xfff3ce, .attrs = .{ .bold = true } });
            c.put(1, bar, selected.cp, selected.style);
            const keys: []const u8 = if (c.w >= 88) "   Arrows move   Space step   I close   Q quit" else "  Space step  I close  Q quit";
            _ = c.print(3, bar, "top #{x:0>6}  bottom #{x:0>6}   ({d},{d}) {s}", .{ selected.style.fg, selected.style.bg, pt.x, pt.y, keys }, style);
        }
    }

    fn sample(source: ui.Canvas, x: usize, y: usize, h: usize) u32 {
        const sy = (2 * y + 1) * art.rows / (2 * h);
        const pair = source.get(x, sy / 2).style;
        return if (sy % 2 == 0) pair.fg else pair.bg;
    }

    fn shade(pair: ui.Style) u21 {
        const ramp = " .:=-+*#%@";
        const color = ui.mix(pair.fg, pair.bg, 0.5);
        const light = 3 * (color >> 16) + 6 * ((color >> 8) & 255) + (color & 255);
        return ramp[light / 256];
    }
};

pub fn main() !void {
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.next();
    const arg = args.next();
    if (args.next() != null) return error.TooManyArguments;
    var model = Coast{ .scene = try ui.Grid.init(allocator, art.columns, art.rows) };
    defer model.scene.deinit();
    if (arg) |flag| {
        if (std.mem.eql(u8, flag, "--stats")) {
            var screen = try ui.testing.init(allocator, &model, art.columns, art.rows, options);
            defer screen.deinit();
            const first = screen.step(0) orelse return error.MissingFrame;
            var updates: [art.frames - 1]usize = undefined;
            for (&updates) |*count| {
                const diff = screen.step(100) orelse return error.MissingFrame;
                count.* = diff.glyphs;
            }
            std.mem.sort(usize, &updates, {}, std.sort.asc(usize));
            return std.io.getStdOut().writer().print(
                "{d}x{d} RGB, {d} frames\nFirst paint: {d} glyphs\nNext {d} frames: {d} median, {d} min, {d} max\n",
                .{ art.columns, art.rows, art.frames, first.glyphs, updates.len, updates[updates.len / 2], updates[0], updates[updates.len - 1] },
            );
        }
        const still = std.mem.eql(u8, flag, "--still-svg");
        if (still or std.mem.eql(u8, flag, "--svg")) {
            const stdout = std.io.getStdOut();
            if (stdout.isTty()) return error.RedirectSvgToFile;
            var screen = try ui.testing.init(allocator, &model, art.columns, art.rows, options);
            defer screen.deinit();
            var out = std.io.bufferedWriter(stdout.writer());
            try @import("coast_svg.zig").record(&screen, out.writer(), still);
            return out.flush();
        }
        if (std.mem.eql(u8, flag, "--help")) return std.io.getStdOut().writeAll(
            \\coast [--stats | --svg > coast.svg | --still-svg > coast-still.svg]
            \\Space pause or step, T toggle lettering, I or click inspect, arrows move, Q quit
            \\
        );
        return error.UnknownOption;
    }
    try ui.run(allocator, &model, options);
}

test "inspect the reflection, step one frame, move, click, resize and resume" {
    const t = std.testing;
    var model = Coast{ .scene = try ui.Grid.init(t.allocator, art.columns, art.rows) };
    defer model.scene.deinit();
    var screen = try ui.testing.init(t.allocator, &model, art.columns, art.rows, options);
    defer screen.deinit();
    const first = screen.step(0).?;
    try t.expectEqual(art.columns * art.rows, first.glyphs);
    const sample_cell = screen.renderer.canvas().get(80, 28);
    try t.expectEqual('▀', sample_cell.cp);
    try t.expect(sample_cell.style.fg != sample_cell.style.bg);
    screen.feed("i");
    _ = screen.step(0);
    try screen.expectContains("top #ffce6d  bottom #416a92   (80,28)");
    try t.expectEqual(sample_cell, screen.renderer.canvas().get(1, 0));
    try t.expect(screen.step(1000) == null);
    screen.feed(" ");
    _ = screen.step(0);
    try t.expectEqual(1, model.frame);
    _ = screen.press(.right);
    _ = screen.step(0);
    try screen.expectContains("(81,28)");
    screen.click(155, 6);
    _ = screen.step(0);
    try screen.expectContains("(155,6)");
    try screen.resize(80, 24);
    _ = screen.step(0);
    try screen.expectContains("(79,6)");
    try screen.resize(1, 1);
    _ = screen.step(0);
    try t.expectEqual(Point{ .x = 0, .y = 0 }, model.cursor.?);
    _ = screen.press(.escape);
    try screen.resize(art.columns, art.rows);
    _ = screen.step(0);
    const next = screen.step(100).?;
    try t.expect(next.glyphs > 0 and next.glyphs < first.glyphs);
    screen.feed(" ");
    _ = screen.step(0);
    try t.expect(screen.step(1000) == null);
    screen.feed("q");
    try t.expect(screen.finished());
}

test "compact lettering, reduced motion, manual stepping and monochrome" {
    const t = std.testing;
    var model = Coast{ .scene = try ui.Grid.init(t.allocator, art.columns, art.rows) };
    defer model.scene.deinit();
    var screen = try ui.testing.init(t.allocator, &model, 80, 24, .{ .mode = .mono, .reduced_motion = true });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("Space step");
    try t.expect(screen.step(2000) == null);
    const first = screen.renderer.canvas().get(4, 5);
    try t.expect(first.cp < 128);
    try t.expectEqual(0xfff3ce, first.style.bg);
    screen.feed("T");
    _ = screen.step(0);
    try t.expect(first.style.bg != screen.renderer.canvas().get(4, 5).style.bg);
    screen.feed(" ");
    _ = screen.step(100);
    try t.expectEqual(1, model.frame);
    try t.expect(screen.step(2000) == null);
}

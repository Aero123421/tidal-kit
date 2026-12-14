const std = @import("std");
const ui = @import("tidal");
const w = ui.widgets;
const g = ui.graphics;
const layout = ui.layout;
const Canvas = ui.Canvas;
const Str = []const u8;
const ocean = @import("ocean.zig");
const chrome = @import("review/chrome.zig");
const bg = chrome.theme.bg;
const ink = 0xeef3ff;
const muted = 0x929fb9;
const TypeLab = @import("type_lab.zig");
const orbit = @import("orbit_lab.zig");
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
// Draw the selected strand over a 24-second window centered on the marker.
fn trace(c: Canvas, x: usize, width: usize, t: f32, colors: [3]u32) void {
    const p = g.Pixels.braille(c);
    const mid = @divExact(p.width(), 2);
    for (0..c.w) |col| {
        if (col % 4 == 0) c.put(col, c.h / 2, '·', chrome.ink(0x5a6481, chrome.rail));
    }
    var previous: i32 = 0;
    for (0..@as(usize, @intCast(p.width()))) |i| {
        const px: i32 = @intCast(i);
        const dt = 12 * f(px - mid) / f(mid);
        const py: i32 = @intFromFloat((0.5 - ocean.sample(x, width, t + dt) / 18) * f(p.height()));
        if (i != 0) p.line(px - 1, previous, px, py, if (px <= mid) colors[0] else colors[1]);
        previous = py;
    }
    const marker = c.w / 2;
    for (0..c.h) |y| {
        const cell = c.get(marker, y);
        c.put(marker, y, if (cell.cp >= 0x2800) cell.cp else '│', chrome.bold(ink, chrome.key));
    }
}

fn horizon(c: Canvas, t: f32, colors: [3]u32, x: usize) ui.Rect {
    const h: usize = if (c.h >= 21) 5 else if (c.h >= 15) 3 else 1;
    const gap: usize = @intFromBool(c.h >= 17);
    const scene = c.view(.{ .w = c.w, .h = c.h - h - gap });
    ocean.draw(scene, t, colors, x);
    const rail = c.view(.{ .y = c.h - h, .w = c.w, .h = h });
    rail.clear(chrome.ink(ink, chrome.rail));
    const level = ocean.sample(x, c.w, t);
    const y = h / 2;
    const narrow = c.w < 50;
    const left: usize = if (narrow) 1 else 3;
    if (!narrow) _ = rail.text(1, y -| 1, "◆", chrome.bold(colors[0], chrome.rail));
    if (h == 1 and narrow) {
        _ = rail.print(1, 0, "Wave {d:0>3}", .{x + 1}, chrome.bold(ink, chrome.rail));
    } else {
        _ = rail.text(left, y -| 1, "Wave probe", chrome.bold(ink, chrome.rail));
    }
    if (h == 1) {
        if (!narrow) _ = rail.print(15, 0, "x {d:0>3}", .{x + 1}, chrome.ink(muted, chrome.rail));
        _ = rail.print(if (narrow) 11 else 22, 0, "{d:1.1} dots", .{level}, chrome.ink(colors[0], chrome.rail));
        _ = rail.print(rail.w - 13, 0, "{d:1.2} s", .{t}, chrome.ink(ink, chrome.rail));
    } else {
        const start: usize = if (narrow) 13 else 17;
        const end = if (narrow) rail.w - 10 else rail.w - 14;
        const gap_x: usize = if (narrow) 1 else 2;
        _ = rail.print(left, y, "Column {d:0>3}", .{x + 1}, chrome.ink(muted, chrome.rail));
        _ = rail.print(left, y + 1, "{d:1.1} dots", .{level}, chrome.ink(colors[0], chrome.rail));
        trace(rail.view(.{ .x = start, .w = end - gap_x - start, .h = h }), x, c.w, t, colors);
        _ = rail.text(end, y - 1, "Time", chrome.bold(ink, chrome.rail));
        _ = rail.print(end, y, "{d:1.2} s", .{t}, chrome.ink(colors[0], chrome.rail));
        _ = rail.text(end, y + 1, if (narrow) "±12 s" else "±12 s view", chrome.ink(muted, chrome.rail));
    }
    return .{ .x = scene.ox, .y = scene.oy, .w = scene.w, .h = scene.h };
}

pub const Demo = struct {
    scene: ui.Rect = .{},
    body_rect: ui.Rect = .{},
    angle: orbit.Axis = .{},
    grab: ?ui.input.Mouse = null,
    probe: usize = 0,
    reduced: bool = false,
    mode: usize = 0,
    page: usize = 0,
    paused: bool = false,
    time: f32 = 0,
    last: f64 = 0,
    editor: w.Editor,
    lab: TypeLab = .{},
    paste: ui.interaction.Paste,
    bad: bool = false,
    tab_x: usize = 0,
    tab_y: usize = 0,
    fn step(d: *Demo, delta: f32) void {
        d.paused = true;
        d.time += delta;
    }
    pub fn animating(d: *Demo) bool {
        return !d.paused and d.page != 2;
    }
    fn pointer(d: *Demo, m: ui.input.Mouse) bool {
        if (m.button != .left and m.button != .none) return false;
        if (m.kind == .release or (m.kind == .move and m.button == .none)) {
            d.grab = null;
            return false;
        }
        if (m.button != .left) return false;
        const r = if (d.page == 0) d.scene else d.body_rect;
        if (m.kind == .press) {
            d.grab = null;
            if (m.y == d.tab_y and m.x >= d.tab_x and m.x < d.tab_x + 36) {
                d.page = (m.x - d.tab_x) / 12;
                return true;
            }
            if (d.page == 2) {
                if (!d.lab.select(&d.editor, m.x, m.y)) return false;
                d.bad = false;
                return true;
            }
            if (m.x < r.x or m.x >= r.x + r.w or m.y < r.y or m.y >= r.y + r.h) return false;
            d.grab = m;
            if (d.page == 1) return false;
        }
        const prev = d.grab orelse return false;
        // Capture only a drag that began in the drawing. Motion reports can
        // continue past the pane until release or buttonless hover.
        var next = m;
        next.x = std.math.clamp(m.x, r.x, r.x + r.w - 1);
        next.y = std.math.clamp(m.y, r.y, r.y + r.h - 1);
        d.grab = next;
        if (d.page == 0) {
            d.probe = next.x - r.x;
        } else {
            if (next.x == prev.x and next.y == prev.y) return false;
            d.angle.rotate(std.math.tau * (f(next.x) - f(prev.x)) / f(r.w), std.math.pi * (f(prev.y) - f(next.y)) / f(r.h));
            d.paused = true;
        }
        return true;
    }

    pub fn event(d: *Demo, ev: ui.input.Event) ui.app.Action {
        if (ev != .mouse) d.grab = null;
        switch (ev) {
            .key => |k| {
                if (k.code == .tab) {
                    d.page = (d.page + (if (k.mods.shift) @as(usize, 2) else 1)) % 3;
                } else if (k.isCtrl('t')) {
                    d.mode = (d.mode + 1) % 3;
                } else if (k.code == .escape) {
                    if (d.page == 0) return .quit;
                    d.page = 0;
                } else if (d.page == 2) {
                    d.bad = false;
                    if (k.isCtrl('n')) {
                        d.lab.scalar +%= 1;
                    } else {
                        d.lab.changed();
                        if (k.code == .char and !k.mods.ctrl and !k.mods.alt) {
                            if (k.cp > 0x10ffff) return .ignore;
                            var buf: [4]u8 = undefined;
                            const n = std.unicode.utf8Encode(k.cp, &buf) catch return .ignore;
                            d.bad = !d.editor.insert(buf[0..n]);
                        } else _ = d.editor.handle(k);
                    }
                } else if (k.code == .left) {
                    d.page = (d.page + 2) % 3;
                } else if (k.code == .right) {
                    d.page = (d.page + 1) % 3;
                } else if (k.code == .char and d.page == 1 and d.angle.key(k.cp)) {
                    d.paused = true;
                } else if (k.code == .char) switch (k.cp) {
                    'q', 'Q' => return .quit,
                    '1'...'3' => d.page = k.cp - '1',
                    ' ' => if (d.reduced) d.step(0.25) else {
                        d.paused = !d.paused;
                    },
                    '[', ']' => d.step(if (k.cp == '[') -0.25 else 0.25),
                    'a', 'A', 'd', 'D' => {
                        if (d.page != 0 or d.scene.w == 0) return .ignore;
                        d.probe = if (k.cp == 'a' or k.cp == 'A') d.probe -| 1 else @min(d.probe + 1, d.scene.w - 1);
                    },
                    't', 'T' => d.mode = (d.mode + 1) % 3,
                    else => return .ignore,
                };
            },
            .mouse => |m| if (!d.pointer(m)) return .ignore,
            .paste_begin, .paste_byte, .paste_end => switch (d.paste.feed(ev)) {
                .complete => |line| {
                    if (d.page == 2) {
                        d.lab.changed();
                        d.bad = !d.editor.insert(line);
                    }
                },
                .rejected => if (d.page == 2) {
                    d.bad = true;
                },
                else => return .ignore,
            },
            else => return .ignore,
        }
        d.last = 0;
        return .redraw;
    }
    pub fn draw(d: *Demo, screen: Canvas, frame: ui.app.Frame) void {
        d.reduced = frame.reduced_motion;
        if (d.last != 0 and d.animating() and frame.focused and !d.reduced) d.time += @floatCast(@min(frame.seconds - d.last, 0.1));
        d.last = frame.seconds;
        const colors = themes[d.mode];
        screen.clear(style(ink));
        if (screen.w < 36 or screen.h < 12) {
            d.scene = .{};
            d.body_rect = .{};
            d.grab = null;
            d.lab.changed();
            d.tab_y = screen.h;
            if (screen.w >= 26 and screen.h >= 4) {
                _ = screen.text(1, 1, "Tidal Kit  /  36 × 12 min", style(colors[0]));
                _ = screen.text(1, 3, "Ctrl+C  exit", style(muted));
            } else {
                @import("size_notice.zig").draw(screen, style(colors[0]), &.{ "36 × 12 minimum", "36 × 12 min", "36 × 12", "36×12" }, style(muted), &.{ "Ctrl+C  exit", "Ctrl+C", "^C" });
            }
            return;
        }
        // Give up outer margins before taking space from the drawing.
        const w_frame = @min(screen.w, std.math.clamp(screen.w - 4, 50, 132));
        const h_frame = @min(screen.h, std.math.clamp(screen.h - 2, 15, 44));
        const c = layout.center(screen, w_frame, h_frame);
        d.tab_x = c.ox + (c.w - 36) / 2;
        d.tab_y = c.oy;
        for (scenes, 0..) |name, i| {
            const tab = c.view(.{ .x = (c.w - 36) / 2 + i * 12, .w = 12, .h = 1 });
            w.button(tab, name, i == d.page, .{ .accent = colors[0], .bg = bg, .selected = chrome.rail, .fg = muted });
        }
        if (c.w >= 70) {
            chrome.mark(c, bg);
            _ = c.text(7, 0, "Tidal Kit", chrome.bold(ink, bg));
            for (colors, 0..) |color, i| c.put(c.w - 15 + 2 * i, 0, '■', style(color));
            _ = c.text(c.w - 8, 0, names[d.mode], style(ink));
        }
        const body = layout.center(c, c.w, @min(c.h - 2, @max(11, c.h - 4)));
        const area = ui.Rect{ .x = body.ox, .y = body.oy, .w = body.w, .h = body.h };
        if (!std.meta.eql(d.body_rect, area)) d.grab = null;
        d.body_rect = area;
        switch (d.page) {
            0 => {
                if (d.scene.w == 0) d.probe = body.w / 3;
                d.probe = @min(d.probe, body.w - 1);
                d.scene = horizon(body, d.time, colors, d.probe);
            },
            1 => orbit.draw(body, d.time, colors, d.angle),
            else => d.lab.draw(body, &d.editor, colors, d.bad, frame.mode == .mono),
        }
        const footer = row(c, c.h - 1);
        const space: Str = if (d.reduced) "step" else if (d.paused) "play" else "pause";
        const hints: []const chrome.Hint = if (c.w < 50 and d.page == 2) &.{
            .{ "^U", "clear" }, .{ "Esc", "home" }, .{ "^C", "quit" },
        } else if (c.w < 50) &.{
            .{ "Space", space }, if (d.page == 0) .{ "A/D", "probe" } else .{ "WASD", "turn" }, .{ "Q", "quit" },
        } else if (d.page == 2) &.{
            .{ "Tab", "next" }, .{ "^U", "clear" }, .{ "Esc", "home" }, .{ "^C", "quit" }, .{ "^T", "color" },
        } else if (d.page == 0) &.{
            .{ "Space", space }, .{ "A/D", "probe" }, .{ "[]", "step" }, .{ "T", "color" }, .{ "Q", "quit" }, .{ "Tab", "next" },
        } else &.{
            .{ "Space", space }, .{ "WASD", "rotate" }, .{ "R", "reset" }, .{ "Q", "quit" }, .{ "[]", "step" }, .{ "T", "color" }, .{ "Tab", "next" },
        };
        footer.clear(chrome.ink(ink, chrome.rail));
        const keys = if (c.w >= 70) chrome.part(footer, 0, c.w - 10) else footer;
        chrome.hints(keys, hints, frame.mode == .mono);
        if (c.w >= 70) {
            _ = footer.text(c.w - 9, 0, if (d.page == 2) "●  EDIT" else if (!frame.focused or d.paused or d.reduced) "Ⅱ  HOLD" else "●  LIVE", chrome.bold(colors[0], chrome.rail));
        }
    }
};

/// The terminal and offline preview start with the same editable line.
/// The caller owns both buffers for the lifetime of the demo.
pub fn sample(buf: *[512]u8, paste: *[512]u8) Demo {
    var demo = Demo{ .editor = w.Editor.init(buf), .paste = .{ .storage = paste } };
    const before = "cafe\u{301}  ";
    _ = demo.editor.insert(before ++ "海辺  Tide");
    demo.editor.moveTo(before.len, false);
    return demo;
}

pub fn main() !void {
    var buf: [512]u8 = undefined;
    var paste: [512]u8 = undefined;
    var demo = sample(&buf, &paste);
    const allocator = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    var option = args.next();
    var page: usize = 0;
    if (option) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return std.io.getStdOut().writeAll(
            "usage: demo [--scene horizon|orbit|type] [--svg [columns rows]]\n" ++
                "Start the selected scene or export its frame at 2.00 s (default 100 × 30).\n",
        );
        if (std.mem.eql(u8, arg, "--scene")) {
            const name = args.next() orelse return error.ExpectedScene;
            page = if (std.mem.eql(u8, name, "horizon")) 0 else if (std.mem.eql(u8, name, "orbit")) 1 else if (std.mem.eql(u8, name, "type")) 2 else return error.UnknownScene;
            option = args.next();
        }
    }
    if (option) |arg| {
        const out = std.io.getStdOut();
        if (!std.mem.eql(u8, arg, "--svg")) return error.InvalidOption;
        const cols = args.next();
        const rows = args.next();
        if ((cols == null) != (rows == null) or args.next() != null) return error.ExpectedColumnsAndRows;
        const width = try std.fmt.parseUnsigned(usize, cols orelse "100", 10);
        const height = try std.fmt.parseUnsigned(usize, rows orelse "30", 10);
        var screen = try ui.testing.init(allocator, &demo, width, height, .{});
        defer screen.deinit();
        screen.feed("]" ** 8);
        screen.feed(([_]Str{ "1", "2", "3" })[page]);
        _ = screen.step(0);
        var output = std.io.bufferedWriter(out.writer());
        try screen.writeSvg(output.writer());
        return output.flush();
    }
    demo.page = page;
    try ui.run(allocator, &demo, .{ .fps = 40, .terminal = .{ .standalone = true, .mouse = true, .focus = true } });
}

test "Horizon steps to the export frame and samples a movable column while paused" {
    var buf: [512]u8 = undefined;
    var paste: [512]u8 = undefined;
    var demo = Demo{ .editor = w.Editor.init(&buf), .paste = .{ .storage = &paste } };
    var screen = try ui.testing.init(std.testing.allocator, &demo, 100, 30, .{ .fps = 40 });
    defer screen.deinit();
    screen.feed("]" ** 8);
    _ = screen.step(0);
    try screen.expectContains("Column 033");
    try screen.expectContains("2.00 s");
    try screen.expectContains("HOLD");
    try std.testing.expect(screen.step(5000) == null);
    screen.feed("d[");
    _ = screen.step(0);
    try screen.expectContains("Column 034");
    try screen.expectContains("1.75 s");
    screen.click(demo.scene.x + demo.scene.w - 1, demo.scene.y + 1);
    screen.feed("d");
    _ = screen.step(0);
    try screen.expectContains("Column 096");
    try screen.resize(54, 17);
    _ = screen.step(0);
    try screen.expectContains("Wave probe");
    try screen.expectContains("x 050");
    try screen.expectContains("Q quit");
    screen.feed("a ");
    _ = screen.step(0);
    try screen.expectContains("x 049");
    try std.testing.expect(screen.step(50) != null and demo.time > 1.75);
}

test "reduced motion holds the scene through resize and steps only on request" {
    var buf: [512]u8 = undefined;
    var paste: [512]u8 = undefined;
    var demo = Demo{ .editor = w.Editor.init(&buf), .paste = .{ .storage = &paste } };
    var screen = try ui.testing.init(std.testing.allocator, &demo, 80, 24, .{ .fps = 40, .reduced_motion = true });
    defer screen.deinit();
    _ = screen.step(100);
    try screen.expectContains("Space step");
    try std.testing.expect(screen.step(2000) == null);
    try screen.resize(82, 25);
    _ = screen.step(500);
    try std.testing.expectEqual(0, demo.time);
    screen.feed("[");
    _ = screen.step(100);
    try screen.expectContains("-0.25 s");
    screen.feed(" ");
    _ = screen.step(100);
    try std.testing.expectEqual(0, demo.time);
    screen.click(demo.tab_x + 24, demo.tab_y);
    screen.feed("a[d] ");
    _ = screen.step(100);
    try screen.expectContains("Glyph inspector");
    try std.testing.expectEqualStrings("a[d] ", demo.editor.text());
    try std.testing.expect(screen.step(1000) == null);
}

test "Type distinguishes terminal widths, source scalars and UTF-8 bytes" {
    const expect = std.testing;
    var buf: [512]u8 = undefined;
    var paste: [512]u8 = undefined;
    var demo = Demo{ .page = 2, .editor = w.Editor.init(&buf), .paste = .{ .storage = &paste } };
    var screen = try ui.testing.init(expect.allocator, &demo, 100, 30, .{});
    defer screen.deinit();
    screen.paste("e\u{301}海Z");
    _ = screen.step(0);
    try screen.expectContains("4 columns");
    try screen.expectContains("1 cell   1 byte");
    const r = demo.lab.strip;
    // The first glyph contains two scalars. The second fills two columns.
    screen.click(r.x + demo.lab.unit * 3 - 1, r.y + 2);
    _ = screen.step(0);
    try expect.expectEqual("e\u{301}".len, demo.editor.cursor);
    try screen.expectContains("U+6D77");
    try screen.expectContains("2 cells   3 bytes");
    for ([_]Str{ "E6", "B5", "B7" }) |hex| try screen.expectContains(hex);
    screen.click(r.x, r.y);
    _ = screen.step(0);
    try screen.expectContains("U+0065");
    try screen.expectContains("1/2");
    screen.feed("\x0e");
    _ = screen.step(0);
    try screen.expectContains("U+0301");
    try screen.expectContains("2/2");
    screen.click(demo.lab.field.x + 2, demo.lab.field.y);
    _ = screen.step(0);
    try screen.expectContains("U+6D77");
    try expect.expectEqual(0, demo.lab.scalar);
    screen.feed("\x15");
    _ = screen.step(0);
    try screen.expectContains("Type or paste");
    try expect.expectEqual(0, demo.lab.strip.w);
    try expect.expect(screen.step(1000) == null);
}

test "Type keeps long lines, emoji, rejected input and cursor hits in bounds through resize" {
    var buf: [512]u8 = undefined;
    var paste: [512]u8 = undefined;
    var demo = Demo{ .page = 2, .editor = w.Editor.init(&buf), .paste = .{ .storage = &paste } };
    var screen = try ui.testing.init(std.testing.allocator, &demo, 54, 17, .{ .mode = .mono });
    defer screen.deinit();
    screen.paste("海" ** 166 ++ "👩‍💻");
    _ = screen.step(0);
    try screen.expectContains("U+1F469");
    try screen.expectContains("2 cells   11 bytes");
    for (17..49) |h| {
        try screen.resize(54 + (h * 31) % 120, h);
        _ = screen.step(1);
        const r = demo.lab.strip;
        try std.testing.expect(r.w >= demo.lab.unit * 2);
        screen.click(r.x + r.w - 1, r.y + r.h - 1);
        _ = screen.step(1);
        try std.testing.expectEqual(498, demo.editor.cursor);
        try screen.expectContains("U+1F469");
    }
    screen.feed("\x0e\x0e");
    _ = screen.step(1);
    try screen.expectContains("U+1F4BB");
    screen.paste("full");
    _ = screen.step(1);
    try screen.expectContains("byte limit");
    try std.testing.expectEqual(509, demo.editor.len);
    try screen.resize(1, 1);
    _ = screen.step(0);
    try std.testing.expectEqual(0, demo.lab.strip.h);
    try screen.resize(54, 17);
    _ = screen.step(0);
    try screen.expectContains("U+1F469");
}

test "all three scenes remain interactive across compact pane breakpoints" {
    var buf: [512]u8 = undefined;
    var demo = Demo{ .editor = w.Editor.init(&buf), .paste = .{ .storage = &.{} } };
    try std.testing.expect(demo.editor.insert("e\u{301} 海 👩‍💻"));
    var screen = try ui.testing.init(std.testing.allocator, &demo, 35, 11, .{ .reduced_motion = true });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("36 × 12");
    try screen.resize(16, 4);
    _ = screen.step(0);
    try screen.expectContains("36 × 12 minimum");
    try screen.expectContains("Ctrl+C  exit");
    for ([_]usize{ 36, 40, 47, 48, 49, 50, 53, 54 }) |width| {
        for ([_]usize{ 12, 13, 14, 15, 16, 17, 21, 24 }) |height| {
            try screen.resize(width, height);
            _ = screen.step(0);
            try screen.expectContains("Wave");
            try screen.expectContains("dots");
            try screen.expectContains("Q quit");
            screen.click(demo.scene.x + demo.scene.w - 1, demo.scene.y);
            try std.testing.expectEqual(demo.scene.w - 1, demo.probe);
            screen.click(demo.tab_x + 12, demo.tab_y);
            _ = screen.step(0);
            try screen.expectContains("Trefoil knot");
            try screen.expectContains("Turn");
            screen.click(demo.tab_x + 35, demo.tab_y);
            _ = screen.step(0);
            try screen.expectContains("Glyph inspector");
            try screen.expectContains("U+1F469");
            try screen.expectContains("^N next");
            screen.feed("\x0e\x0e");
            _ = screen.step(0);
            try screen.expectContains("U+1F4BB");
            screen.feed("\x0e\t");
        }
    }
}

test "capture scene drags, stop on release or resize, and rotate without changing time" {
    var buf: [32]u8 = undefined;
    var demo = Demo{ .editor = w.Editor.init(&buf), .paste = .{ .storage = &.{} } };
    var screen = try ui.testing.init(std.testing.allocator, &demo, 100, 30, .{ .fps = 40 });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x1b[<0;23;12M\x1b[<32;200;90M\x1b[<0;200;90m\x1b[<32;3;12M");
    _ = screen.step(0);
    try screen.expectContains("Column 096");
    // A right release leaves a left drag alone. Hover ends it even if
    // the left release never arrived. An anonymous release also ends it.
    screen.feed("\x1b[<0;23;12M\x1b[<2;35;12m\x1b[<32;47;12M");
    try std.testing.expect(demo.grab != null and demo.grab.?.x == 46);
    const probe = demo.probe;
    screen.feed("\x1b[<35;50;12M\x1b[<32;80;12M");
    try std.testing.expect(demo.grab == null and demo.probe == probe);
    screen.feed("\x1b[<0;23;12M\x1b[<3;23;12m");
    try std.testing.expect(demo.grab == null);
    try std.testing.expect(!demo.paused);
    screen.feed("2");
    _ = screen.step(0);
    try screen.expectContains("WASD rotate");
    // A quarter of the scene width and a quarter of its height.
    screen.feed("\x1b[<0;23;12M\x1b[<32;47;6M\x1b[<0;47;6m");
    _ = screen.step(0);
    try screen.expectContains("104°");
    try screen.expectContains("58°");
    try screen.expectContains("HOLD");
    try std.testing.expect(screen.step(2000) == null);
    screen.feed("rdw");
    _ = screen.step(0);
    try screen.expectContains("24°");
    try screen.expectContains("23°");
    try std.testing.expectEqual(0, demo.time);
    screen.feed("\x1b[<0;23;12M\x1b[O\x1b[I\x1b[<32;1;1M");
    _ = screen.step(0);
    try screen.expectContains("24°");
    screen.feed("\x1b[<0;23;12M");
    try screen.resize(36, 12);
    _ = screen.step(0);
    screen.feed("\x1b[<32;5;5M");
    _ = screen.step(0);
    try screen.expectContains("24°");
    try screen.expectContains("23°");
    screen.feed("r ");
    _ = screen.step(1);
    try screen.expectContains("14°");
    try std.testing.expect(demo.animating());
}

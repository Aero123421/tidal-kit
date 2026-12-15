//! All input paths use the same image viewport and keyboard actions.
const std = @import("std");
const ui = @import("tidal");
const Viewer = @This();
const Viewport = ui.image.Viewport;
const Mode = ui.compare.Mode;
const Point = ui.compare.Point;
const Canvas = ui.Canvas;
const readout = @import("inspect_readout.zig");
const Names = @import("inspect_names.zig");
const style = readout.style;
const ink = readout.ink;
const paper = readout.paper;
const muted = readout.muted;
const panel = readout.panel;
const accent = readout.accent;
const mint = readout.mint;
const crimson = readout.crimson;

const Shortcut = enum(u8) { changes = 'd', wipe = 'w', swap = ' ', help = '?', quit = 'q', close = 27 };
const Footer = ui.hints.Controller(Shortcut);
const theme = ui.widgets.Theme{
    .bg = ink,
    .fg = 0xfff9df,
    .edge = 0x50797d,
    .muted = 0xb5ccce,
    .accent = mint,
    .selected = 0x20414c,
};

allocator: std.mem.Allocator,
thresholds: ui.compare.Thresholds,
index: ui.compare.Index,
names: ?*const Names = null,
map_legend: bool = false,
view: Viewport,
mode: Mode,
position: f64 = 0.5,
cursor: Point,
marked: bool = false,
hover: bool = false,
canvas: ui.Rect = .{},
drag: ?Anchor = null,
gesture: ui.Gesture = .{},
focused: bool = true,
clock: std.time.Timer,
help: bool = false,
guide: readout.Help = .{},
tabs: [4]ui.Rect = @splat(.{}),
footer: Footer = .{},
pixels: std.ArrayListUnmanaged(u8) = .empty,

pub fn init(a: std.mem.Allocator, pair: ui.compare.Pair, mode: Mode, threshold: u8) !Viewer {
    const size = pair.size();
    var thresholds = try ui.compare.Thresholds.init(a, pair);
    errdefer thresholds.deinit();
    var result = Viewer{
        .allocator = a,
        .clock = try std.time.Timer.start(),
        .thresholds = thresholds,
        .index = thresholds.index(threshold),
        .view = try Viewport.init(size, .{ .w = 1, .h = 1 }),
        .mode = mode,
        .cursor = undefined,
    };
    result.fit();
    return result;
}

pub fn deinit(self: *Viewer) void {
    self.pixels.deinit(self.allocator);
    self.thresholds.deinit();
}

fn f(n: usize) f64 {
    return @floatFromInt(n);
}

fn inside(rect: ui.Rect, x: usize, y: usize) bool {
    return x >= rect.x and y >= rect.y and x - rect.x < rect.w and y - rect.y < rect.h;
}

const Anchor = struct {
    at: Viewport.Position,
    view: Viewport,
    position: f64,
    cursor: Point,
    marked: bool,
};

fn rollback(self: *Viewer) void {
    const start = self.drag orelse return;
    self.view = start.view;
    self.position = start.position;
    self.cursor = start.cursor;
    self.marked = start.marked;
    self.drag = null;
}

fn mouse(self: *Viewer, m: ui.input.Mouse, now_ms: u64) ui.app.Action {
    const effect = self.gesture.handle(.{ .mouse = m }, now_ms);
    if (effect == .cancelled) {
        self.rollback();
        return .redraw;
    }
    if (m.kind == .press and m.button == .left and effect == .ignored) {
        for (self.tabs, modes) |rect, mode| {
            if (inside(rect, m.x, m.y)) {
                self.mode = mode;
                return .redraw;
            }
        }
    }
    const pane = ui.image.PaneMap.init(self.canvas, self.view.target) catch return .ignore;
    const local = pane.pointer(m, if (self.drag != null) .clamp else .inside) orelse return .ignore;
    if (effect == .ignored) {
        if (self.gesture.held) return .ignore;
        if (self.hover and m.kind == .move and m.button == .none) {
            const p = self.view.pixelAt(local) orelse return .ignore;
            if (self.marked and std.meta.eql(self.cursor, p)) return .ignore;
            self.cursor = p;
            self.marked = true;
            return .redraw;
        }
        if (m.kind != .press or (m.button != .wheel_up and m.button != .wheel_down)) return .ignore;
        self.view.zoomAt(self.view.zoom * (if (m.button == .wheel_up) @as(f64, 2) else 0.5), local);
    } else {
        if (effect == .pressed) self.drag = .{
            .at = local,
            .view = self.view,
            .position = self.position,
            .cursor = self.cursor,
            .marked = self.marked,
        };
        const start = self.drag orelse return .ignore;
        if (effect == .released or effect == .clicked) self.drag = null;
        if (effect == .clicked and self.gesture.clicks == 2) {
            // The next pair of clicks should be able to undo this zoom.
            _ = self.gesture.cancel();
            if (self.view.zoom > 1) {
                self.view.reset();
            } else self.view.zoomAt(2, local);
        } else if (self.mode != .wipe and (effect == .dragged or effect == .released)) {
            // Recompute from the press. Reversing direction after running
            // into an image boundary cannot introduce cumulative pan drift.
            self.view = start.view;
            self.view.drag(.{ .x = local.x - start.at.x, .y = local.y - start.at.y });
        }
        if (self.mode == .wipe) self.position = local.x / f(self.view.target.w);
        self.marked = true;
    }
    if (self.view.pixelAt(local)) |p| self.cursor = p;
    return .redraw;
}

pub fn event(self: *Viewer, ev: ui.input.Event) ui.app.Action {
    const now = if (ev == .mouse) self.clock.read() / std.time.ns_per_ms else 0;
    return self.eventAt(ev, now);
}

fn eventAt(self: *Viewer, ev: ui.input.Event, now_ms: u64) ui.app.Action {
    const previous_mode = self.mode;
    const previous_help = self.help;
    defer if (self.help != previous_help or self.mode != previous_mode) self.footer.invalidate();
    if (ev == .focus) self.focused = ev.focus;
    const controls = self.footer.handle(ev);
    if (!self.focused and ev != .focus) return .ignore;
    if (controls.activated) |action| {
        const key = if (action == .close) ui.input.Key{ .code = .escape } else ui.input.Key{ .code = .char, .cp = @intFromEnum(action) };
        return self.dispatch(.{ .key = key }, now_ms);
    }
    if (controls.consumed) {
        if (self.gesture.cancel() == .cancelled) self.rollback();
        return .redraw;
    }
    const action = self.dispatch(ev, now_ms);
    return if (controls.redraw and action == .ignore) .redraw else action;
}

fn dispatch(self: *Viewer, ev: ui.input.Event, now_ms: u64) ui.app.Action {
    if (ev != .mouse and self.gesture.handle(ev, now_ms) == .cancelled) {
        self.rollback();
        if (ev != .key or ev.key.code == .escape) return .redraw;
        const action = self.keyEvent(ev.key);
        return if (action == .ignore) .redraw else action;
    }
    if (self.help) {
        if (self.guide.handle(ev)) return .redraw;
        if (ev == .mouse and ev.mouse.kind == .press) {
            self.help = false;
            return .redraw;
        }
        if (ev != .key) return .ignore;
        if (ev.key.code == .char and (ev.key.cp == 'q' or ev.key.cp == 'Q')) return .quit;
        self.help = false;
        return .redraw;
    }
    if (ev == .mouse) return self.mouse(ev.mouse, now_ms);
    if (ev != .key) return .ignore;
    return self.keyEvent(ev.key);
}

fn dividerX(self: *const Viewer) f64 {
    return @round(self.position * f(self.view.target.w));
}

fn keyEvent(self: *Viewer, key: ui.input.Key) ui.app.Action {
    if (key.mods.ctrl or key.mods.alt) return .ignore;
    switch (key.code) {
        .escape => return .quit,
        .left, .right, .up, .down => {
            if (self.mode == .wipe and (key.code == .left or key.code == .right)) {
                const step = if (key.mods.shift) 0.1 else 1.0 / f(@max(self.canvas.w, 1));
                self.position = std.math.clamp(self.position + if (key.code == .left) -step else step, 0, 1);
                // Hit-test the same pixel boundary we paint. Floating-point
                // drift after Right then Left must not select its neighbour.
                const x = @min(self.dividerX(), f(self.view.target.w) - 0.5);
                if (self.view.pixelAt(.{ .x = x, .y = self.project().y })) |pixel| self.cursor.x = pixel.x;
            } else {
                const amount: usize = if (key.mods.shift) 10 else 1;
                switch (key.code) {
                    .left => self.cursor.x -|= amount,
                    .right => self.cursor.x = @min(self.view.source.w - 1, self.cursor.x + amount),
                    .up => self.cursor.y -|= amount,
                    .down => self.cursor.y = @min(self.view.source.h - 1, self.cursor.y + amount),
                    else => unreachable,
                }
                const p = self.project();
                if (self.view.pixelAt(p) == null) self.center();
                self.marked = true;
            }
        },
        .home => self.fit(),
        .tab => {
            const next = (@as(usize, @intFromEnum(self.mode)) + (if (key.mods.shift) @as(usize, 3) else 1)) % 4;
            self.mode = modes[next];
        },
        .char => switch (key.cp) {
            ',', '.', '<', '>' => {
                // Keep the sampled point and viewport fixed. Jumping to a
                // different change is a separate, explicit action.
                const current = self.index.threshold;
                const amount: u8 = if (key.cp == '<' or key.cp == '>' or key.mods.shift) 10 else 1;
                const next = if (key.cp == ',' or key.cp == '<') current -| amount else current +| amount;
                if (current == next) return .ignore;
                self.index = self.thresholds.index(next);
            },
            'q', 'Q' => return .quit,
            'w', 'W' => self.mode = .wipe,
            'd', 'D' => self.mode = .difference,
            'a', 'A' => self.mode = .before,
            'b', 'B' => self.mode = .after,
            ' ' => self.mode = if (self.mode == .after) .before else .after,
            '0' => self.fit(),
            '?', 'h', 'H' => {
                self.guide.scroll.home();
                self.help = true;
            },
            '+', '=', '-' => self.view.zoomAt(self.view.zoom * (if (key.cp == '-') @as(f64, 0.5) else 2), self.project()),
            '[', ']' => {
                const previous = if (self.marked) self.cursor else null;
                self.cursor = self.index.next(previous, key.cp == '[') orelse return .ignore;
                self.marked = true;
                self.mode = .difference;
                self.view.zoomAt(@max(self.view.zoom, 4), self.project());
                self.center();
            },
            else => return .ignore,
        },
        else => return .ignore,
    }
    return .redraw;
}

fn project(self: *const Viewer) Viewport.Position {
    return self.view.project(.{ .x = f(self.cursor.x) + 0.5, .y = f(self.cursor.y) + 0.5 });
}

fn center(self: *Viewer) void {
    self.view.moveTo(.{ .x = f(self.cursor.x) + 0.5, .y = f(self.cursor.y) + 0.5 });
}

fn fit(self: *Viewer) void {
    self.view.reset();
    self.position = 0.5;
    self.cursor = .{ .x = self.view.source.w / 2, .y = self.view.source.h / 2 };
    self.marked = false;
    // Start with a useful readout on the divider, when the center column
    // contains a change. Preserve the user's chosen row after the first move.
    var largest = self.index.threshold;
    for (0..self.view.source.h) |y| {
        const sample = self.index.pair.sample(self.cursor.x, y);
        if (!sample.changed(largest)) continue;
        self.cursor.y = y;
        largest = sample.delta() orelse break;
    }
}

const modes = [_]Mode{ .wipe, .difference, .before, .after };
const labels = [_][]const u8{ "Wipe", "Changes", "A Before", "B After" };
const short = [_][]const u8{ "W", "D", "A", "B" };

fn toolbar(self: *Viewer, c: Canvas, compact: bool) void {
    const names = if (c.w >= (if (compact) @as(usize, 68) else 40)) labels else short;
    c.clear(style(muted, panel, false));
    // Four single-letter modes leave room for "16,777,216 T 255" at
    // 24 columns, even when the title and toolbar share a row.
    const tight = compact and c.w < 28;
    const pad: usize = @intFromBool(!tight and c.w >= 12);
    var x: usize = 0;
    for (names, modes, 0..) |name, mode, i| {
        if (tight and c.w >= 7 and i > 0) x += 1;
        const n = name.len + pad * 2;
        if (x + n > c.w) break;
        const selected = mode == self.mode;
        var st = if (selected) style(ink, accent, true) else style(muted, panel, false);
        st.attrs.underline = selected;
        self.tabs[i] = .{ .x = c.ox + x, .y = c.oy, .w = n, .h = 1 };
        c.fill(.{ .x = x, .w = n, .h = 1 }, ' ', st);
        _ = c.text(x + pad, 0, name, st);
        if (!selected and (mode == .before or mode == .after))
            c.put(x + pad, 0, name[0], style(if (mode == .before) crimson else mint, panel, true));
        x += n;
    }
    const room = c.view(.{ .x = x, .w = c.w - x, .h = 1 });
    const available = if (compact) readout.totals(room, &self.index, panel) else room.w;
    var buf: [64]u8 = undefined;
    const size = std.fmt.bufPrint(&buf, "{d}x{d}   {d:.0}x", .{ self.view.source.w, self.view.source.h, self.view.zoom }) catch unreachable;
    if (size.len + 2 <= available) {
        _ = room.text(available - size.len - 1, 0, size, style(muted, panel, false));
    } else {
        const zoom = std.fmt.bufPrint(&buf, "{d:.0}x", .{self.view.zoom}) catch unreachable;
        if (zoom.len + 2 <= available) _ = room.text(available - zoom.len - 1, 0, zoom, style(paper, panel, true));
    }
}

// Keep the divider controls in the same row as Help and Quit. An arrow
// pair is a legend, not a button. Only unambiguous commands have an ID.
fn legend(self: *Viewer, row: Canvas) void {
    const opts = ui.hints.BarOptions{
        .theme = theme,
        .padding = 1,
        .gap = if (row.w < 84) 1 else 2,
    };
    if (self.help) {
        var help = opts;
        const scroll = self.guide.lines > self.guide.rows and row.w >= 24;
        const actions = [_]Footer.Action{
            .{ .key = "↑↓", .label = if (row.w >= 34) "Scroll" else "" },
            .{ .id = .close, .key = "Esc", .label = "Close", .compact = "", .priority = 2 },
            .{ .id = .quit, .key = "q", .label = "Quit", .compact = "", .priority = 1 },
        };
        help.trailing = @intFromBool(scroll);
        _ = self.footer.draw(row, actions[@intFromBool(!scroll)..], help) catch unreachable;
        return;
    }
    const wipe = self.mode == .wipe;
    // Width includes the key, its space and the label. Keep both toggles
    // in the same columns, even when the caption changes under a pointer.
    const lead: u32 = if (row.w < 39) 9 else 12;
    // Use one less space between the last four commands at 96 columns.
    // The first two reservations keep the three clickable actions still.
    const dense = row.w >= 96 and row.w < 101;
    const widths = if (dense) [_]u32{ lead + 1, 10 } else [_]u32{ lead, 9 };
    const tools = [_]Footer.Action{
        if (wipe) .{ .key = "← →", .label = "Slide" } else .{ .key = "↑↓←→", .label = if (lead == 9) "Move" else "Inspect" },
        if (wipe) .{ .id = .changes, .key = "d", .label = "Changes" } else .{ .id = .wipe, .key = "w", .label = "Wipe" },
        .{ .id = .swap, .key = "Space", .label = "A/B" },
        .{ .key = "[ ]", .label = "Jump", .disabled = self.index.stats.changed == 0 },
        .{ .key = "− +", .label = "Zoom" },
        .{ .key = ", .", .label = "Threshold", .compact = "T" },
    };
    // Reserve the same amount of space in both modes. At smaller sizes
    // move whole commands to Help before sacrificing readable spacing.
    const n: usize = switch (row.w) {
        0...23 => 0,
        24...35 => 1,
        36...55 => 2,
        56...66 => 3,
        67...77 => 4,
        78...95 => 5,
        else => tools.len,
    };
    var actions: [tools.len + 2]Footer.Action = undefined;
    @memcpy(actions[0..n], tools[0..n]);
    actions[n] = .{ .id = .help, .key = "?", .label = if (row.w < 44) "" else "Help", .compact = "", .priority = 1 };
    actions[n + 1] = .{ .id = .quit, .key = "q", .label = "Quit", .compact = if (row.w < 6) "" else null, .priority = 2 };
    var options = opts;
    if (dense) options.gap = 1;
    options.trailing = n;
    options.reserve = widths[0..@min(n, widths.len)];
    if (n != 0) options.primary = 0;
    _ = self.footer.draw(row, actions[0 .. n + 2], options) catch unreachable;
}

fn preview(self: *Viewer, c: Canvas, frame: ui.app.Frame) !void {
    const target = frame.measureImage(c) orelse return;
    const w = target.raster_w;
    const h = target.raster_h;
    if (self.view.target.w != w or self.view.target.h != h) {
        _ = self.gesture.cancel();
        self.rollback();
    }
    try self.view.resize(.{ .w = w, .h = h });
    const n = w * h * 3;
    try self.pixels.ensureTotalCapacityPrecise(self.allocator, n);
    self.pixels.items.len = n;
    const surface = try ui.raster.Surface.init(w, h, self.pixels.items);
    const divider: usize = @intFromFloat(self.dividerX());
    try ui.compare.paint(&self.index, self.view, surface, .{ .mode = self.mode, .divider = divider });
    const layer = surface.canvas();
    if (self.mode == .wipe) {
        const x: f32 = @floatFromInt(divider);
        const bottom: f32 = @floatFromInt(h);
        const mid: f32 = @floatCast(std.math.clamp(self.project().y, 16, @max(16, f(h) - 16)));
        layer.line(x, 0, x, bottom, 5, ink, 205);
        layer.line(x, 0, x, bottom, 2, paper, 255);
        if (target.kind != .cells and h >= 90 and w >= 200) {
            layer.circle(x, mid, 15, ink, 231);
            layer.circle(x, mid, 13, paper, 255);
            for ([_]f32{ -1, 1 }) |d| {
                layer.line(x + d * 4, mid - 4, x + d * 8, mid, 2, ink, 255);
                layer.line(x + d * 4, mid + 4, x + d * 8, mid, 2, ink, 255);
            }
        }
    } else if (self.marked) {
        const p = self.project();
        const x: f32 = @floatCast(p.x);
        const y: f32 = @floatCast(p.y);
        for ([_]f32{ -1, 1 }) |d| {
            for ([_]u32{ ink, paper }, [_]f32{ 5, 2 }) |color, t| {
                layer.line(x + d * 4, y, x + d * 12, y, t, color, 255);
                layer.line(x, y + d * 4, x, y + d * 12, t, color, 255);
            }
        }
    }
    frame.image(c, surface.image(), .{ .fit = .stretch });
    if (self.map_legend and self.mode != .difference)
        @import("inspect_map.zig").legend(c, self.view);
}

pub fn draw(self: *Viewer, c: Canvas, frame: ui.app.Frame) void {
    self.tabs = @splat(.{});
    c.clear(style(paper, ink, false));
    self.focused = frame.focused;
    if (c.w == 0 or c.h == 0) {
        self.canvas = .{};
        self.footer.invalidate();
        _ = self.gesture.sync(.{});
        self.rollback();
        return;
    }
    const top: usize = if (c.h >= 8) 2 else 1;
    const status_rows = @as(usize, @intFromBool(c.h >= 7));
    const footer_rows = @as(usize, @intFromBool(c.h >= 3));
    const bottom = status_rows + footer_rows;
    const next = ui.Rect{ .x = c.ox, .y = c.oy + top, .w = c.w, .h = c.h - top - bottom };
    if (self.gesture.sync(if (self.help or !frame.focused) .{} else next) == .cancelled) self.rollback();
    self.canvas = next;
    if (top == 2 or c.h == 1) readout.title(c, &self.index, self.names);
    if (c.h > 1) self.toolbar(c.view(.{ .y = top - 1, .w = c.w, .h = 1 }), top == 1);
    if (next.h > 0) {
        const picture = c.view(.{ .y = top, .w = c.w, .h = next.h });
        self.preview(picture, frame) catch {
            _ = self.gesture.sync(.{});
            self.rollback();
            self.canvas = .{};
            _ = picture.text(0, 0, "Preview unavailable", style(crimson, ink, true));
        };
    }
    if (status_rows > 0) readout.status(
        c.view(.{ .y = c.h - bottom, .w = c.w, .h = 1 }),
        &self.index,
        self.cursor,
        if (self.mode == .wipe) self.position else null,
        frame.mode == .mono,
    );
    if (self.help) self.guide.draw(c.view(.{ .w = c.w, .h = c.h - footer_rows }), self.index.threshold, self.names, footer_rows == 0);
    if (footer_rows != 0) self.legend(c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 }));
    if (footer_rows == 0 or !frame.focused) self.footer.invalidate();
}

const testing = std.testing;
test "reversing the wipe returns to the same source pixel" {
    const bytes = [_]u8{0} ** (128 * 54 * 3);
    const image = try ui.image.Image.init(128, 54, &bytes);
    var view = try init(testing.allocator, .{ .before = image, .after = image }, .wipe, 0);
    defer view.deinit();
    var screen = try ui.testing.init(testing.allocator, &view, 96, 24, .{});
    defer screen.deinit();
    for ([_]usize{ 96, 57, 80, 103 }) |width| {
        try screen.resize(width, 24);
        _ = screen.step(0);
        _ = screen.press(.home);
        const start = view.cursor;
        for (0..7) |_| _ = screen.press(.right);
        try testing.expect(view.cursor.x > start.x);
        for (0..7) |_| _ = screen.press(.left);
        try testing.expectEqual(start, view.cursor);
    }
}

test "screen, pointer, jump, zoom, tabs, help and resize" {
    const a = [_]u8{0} ** (40 * 40 * 3);
    var b = a;
    b[0] = 240;
    var view = try init(testing.allocator, .{ .before = try ui.image.Image.init(40, 40, &a), .after = try ui.image.Image.init(40, 40, &b) }, .wipe, 0);
    defer view.deinit();
    var screen = try ui.testing.init(testing.allocator, &view, 80, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("1 px changed");
    _ = screen.press(.right);
    try testing.expect(view.position > 0.5);
    screen.click(12, 1);
    try testing.expectEqual(Mode.difference, view.mode);
    screen.feed("]");
    try testing.expectEqual(4, view.view.zoom);
    try testing.expectEqual(Point{ .x = 0, .y = 0 }, view.cursor);
    screen.feed("0w");
    _ = screen.step(17);
    screen.click(59, 10);
    try testing.expect(view.position > 0.7);
    screen.feed("?");
    _ = screen.step(17);
    try screen.expectContains("Compare images");
    _ = screen.press(.escape);
    try testing.expect(!screen.finished() and !view.help);
    for ([_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 10, 32, 40, 60, 80, 128 }) |w| {
        try screen.resize(w, @min(12, w));
        _ = screen.step(17);
        try testing.expect(!screen.finished());
        if (w >= 6) try screen.expectContains("q Quit");
        if (w >= 75) try screen.expectContains("− + Zoom");
        if (w >= 24) try screen.expectContains("← → Slide");
    }
    screen.feed("D");
    try testing.expectEqual(Mode.difference, view.mode);
    screen.feed("ABWH");
    try testing.expectEqual(Mode.wipe, view.mode);
    try screen.resize(23, 7);
    _ = screen.step(0);
    try screen.expectContains("Esc Close");
    try screen.expectContains("W Wipe");
    _ = screen.press(.end);
    _ = screen.step(0);
    try screen.expectContains("Wheel");
    try screen.expectContains("q Quit");
    try screen.resize(96, 24);
    _ = screen.step(0);
    try screen.expectContains("Compare images");
    screen.feed("Q");
    try testing.expect(screen.finished());
}

fn timed(mouse_kind: ui.input.MouseKind, x: usize, y: usize) ui.input.Event {
    return .{ .mouse = .{ .kind = mouse_kind, .button = .left, .x = x, .y = y } };
}

test "double click zooms at the sample without delaying the first click or panning on jitter" {
    const pixels = [_]u8{0} ** (60 * 30 * 3);
    const image = try ui.image.Image.init(60, 30, &pixels);
    var viewer = try init(testing.allocator, .{ .before = image, .after = image }, .before, 0);
    defer viewer.deinit();
    var screen = try ui.testing.init(testing.allocator, &viewer, 80, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const press = timed(.press, 45, 12);
    const release = timed(.release, 45, 12);
    _ = viewer.eventAt(press, 0);
    _ = viewer.eventAt(release, 20);
    try testing.expect(viewer.marked and viewer.view.zoom == 1);
    const point = viewer.cursor;
    _ = viewer.eventAt(press, 420);
    _ = viewer.eventAt(release, 450);
    try testing.expectEqual(2, viewer.view.zoom);
    try testing.expectEqualDeep(point, viewer.cursor);
    const near = viewer.view.center;
    // A release in a different cell is a full drag even if no move arrived.
    _ = viewer.eventAt(press, 490);
    _ = viewer.eventAt(timed(.release, 40, 12), 505);
    try testing.expect(viewer.view.center.x > near.x);
    const shifted = viewer.view.center;
    _ = viewer.eventAt(press, 510);
    _ = viewer.eventAt(timed(.move, 15, 8), 525);
    _ = viewer.eventAt(.{ .key = .{ .code = .escape } }, 550);
    try testing.expectEqualDeep(shifted, viewer.view.center);
    _ = viewer.eventAt(release, 555);
    _ = viewer.eventAt(press, 570);
    _ = viewer.eventAt(release, 600);
    try testing.expectEqual(2, viewer.view.zoom);
    _ = viewer.eventAt(press, 750);
    _ = viewer.eventAt(release, 800);
    try testing.expectEqual(1, viewer.view.zoom);
}

test "a stale release cannot move a divider after hover, scale loss, blur, resize or a popup" {
    const bytes = [_]u8{0} ** (40 * 40 * 3);
    const image = try ui.image.Image.init(40, 40, &bytes);
    var viewer = try init(testing.allocator, .{ .before = image, .after = image }, .wipe, 0);
    defer viewer.deinit();
    var grid = try ui.Grid.init(testing.allocator, 96, 24);
    defer grid.deinit();
    const c = grid.canvas();
    const frame = ui.app.Frame{ .seconds = 0, .focused = true, .last = .{} };
    for (0..6) |case| {
        viewer.draw(c, frame);
        _ = viewer.eventAt(timed(.press, 30, 12), 1200);
        _ = viewer.eventAt(timed(.move, 80, 12), 1250);
        try testing.expect(viewer.position > 0.8 and viewer.gesture.dragging);
        switch (case) {
            0 => {
                var hover = timed(.move, 81, 12);
                hover.mouse.button = .none;
                _ = viewer.eventAt(hover, 1290);
            },
            1 => {
                var pixel = timed(.move, 80, 12);
                pixel.mouse.pixel = .{ .x = 800, .y = 252, .cell_w = 10, .cell_h = 21 };
                _ = viewer.eventAt(pixel, 1290);
            },
            2 => {
                _ = viewer.eventAt(.{ .focus = false }, 1290);
                _ = viewer.eventAt(.{ .key = .{ .code = .right } }, 1300);
                _ = viewer.eventAt(.{ .focus = true }, 1350);
            },
            3 => viewer.draw(c.view(.{ .w = 40, .h = 11 }), frame),
            4 => viewer.draw(c.view(.{}), frame),
            5 => {
                _ = viewer.eventAt(.{ .key = .{ .code = .char, .cp = '?' } }, 1290);
                viewer.draw(c, frame);
                try testing.expect(viewer.help);
                _ = viewer.eventAt(.{ .key = .{ .code = .escape } }, 1350);
            },
            else => unreachable,
        }
        _ = viewer.eventAt(timed(.release, 0, 0), 1500);
        try testing.expect(!viewer.gesture.held and viewer.drag == null);
        try testing.expectEqual(0.5, viewer.position);
    }
}

test "the legend keeps the picture height and its actions survive narrow widths" {
    const image = try ui.image.Image.init(1, 1, &.{ 0, 0, 0 });
    var view = try init(testing.allocator, .{ .before = image, .after = image }, .wipe, 0);
    defer view.deinit();
    var screen = try ui.testing.init(testing.allocator, &view, 96, 12, .{});
    defer screen.deinit();
    for ([_]Mode{ .wipe, .difference }) |mode| {
        view.mode = mode;
        for (1..131) |w| {
            try screen.resize(w, 12);
            _ = screen.step(0);
            try testing.expectEqual(8, view.canvas.h);
            const c = screen.renderer.grid.canvas();
            const line = c.view(.{ .y = 11, .w = w, .h = 1 });
            if (w >= 6) try screen.expectContains("q Quit");
            if (w >= 12) {
                try testing.expectEqual(@as(u21, 'q'), line.get(w - 7, 0).cp);
                try testing.expectEqual(@as(u21, ' '), line.get(w - 1, 0).cp);
                try screen.expectContains("?");
            }
            if (w >= 24) {
                const guide = line.get(1, 0);
                try testing.expectEqual(@as(u21, if (mode == .wipe) '←' else '↑'), guide.cp);
                try testing.expect(guide.style.attrs.bold and guide.style.fg == mint);
            }
            if (w >= 36) try screen.expectContains(if (mode == .wipe) "d Changes" else "w Wipe");
            if (w >= 56) try screen.expectContains("Space A/B");
            if (w >= 67) try screen.expectContains("[ ] Jump");
            if (w >= 78) try screen.expectContains("− + Zoom");
            // Keep the switch directly under the pointer in either mode.
            if (w >= 36) {
                const x: usize = if (w < 39) 13 else if (w < 84) 16 else 17;
                try testing.expectEqual(@as(u21, if (mode == .wipe) 'd' else 'w'), line.get(x, 0).cp);
            }
        }
    }
}

test "the legend handles whole labels and cancels presses across mode, focus, popup and resize" {
    const image = try ui.image.Image.init(1, 1, &.{ 0, 0, 0 });
    var view = try init(testing.allocator, .{ .before = image, .after = image }, .wipe, 0);
    defer view.deinit();
    var screen = try ui.testing.init(testing.allocator, &view, 96, 12, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.click(2, 11); // Informational arrows have no single action.
    try testing.expectEqual(Mode.wipe, view.mode);
    _ = screen.dispatch(.{ .mouse = .{ .kind = .move, .button = .none, .x = 19, .y = 11 } });
    _ = screen.step(0);
    try testing.expectEqual(Shortcut.changes, view.footer.hovered().?);
    _ = screen.dispatch(timed(.press, 19, 11));
    _ = screen.step(0);
    try testing.expectEqual(Shortcut.changes, view.footer.pressed().?);
    try testing.expectEqual(Mode.wipe, view.mode);
    _ = screen.dispatch(timed(.release, 17, 11));
    _ = screen.step(0);
    try testing.expectEqual(Mode.difference, view.mode);
    try screen.expectContains("↑↓←→ Inspect");
    screen.click(25, 11); // Space held for the longer Changes caption.
    try testing.expectEqual(Mode.difference, view.mode);
    screen.click(17, 11);
    _ = screen.step(0);
    try testing.expectEqual(Mode.wipe, view.mode);
    screen.click(17, 11);
    _ = screen.step(0);
    try testing.expectEqual(Mode.difference, view.mode);

    for (0..4) |i| {
        _ = screen.dispatch(timed(.press, 91, 11));
        try testing.expectEqual(Shortcut.quit, view.footer.pressed().?);
        switch (i) {
            0 => screen.feed("w"),
            1 => {
                _ = screen.dispatch(.{ .focus = false });
                _ = screen.dispatch(.{ .focus = true });
            },
            2 => screen.feed("?"),
            3 => {
                try screen.resize(26, 12);
                try screen.resize(96, 12);
            },
            else => unreachable,
        }
        _ = screen.step(0);
        _ = screen.dispatch(timed(.release, 91, 11));
        try testing.expect(!screen.finished());
        if (i == 2) {
            try testing.expect(view.help);
            screen.click(81, 11);
            try testing.expect(!view.help);
        }
        _ = screen.step(0);
    }
    screen.click(83, 11);
    _ = screen.step(0);
    try testing.expect(view.help);
    screen.click(92, 11);
    try testing.expect(screen.finished());
}

test "threshold adjustment leaves the sample, mode and zoom still until an explicit jump" {
    const black = [_]u8{0} ** (64 * 3 * 3);
    var rgb = black;
    rgb[2] = 7;
    rgb[(64 + 32) * 3 + 2] = 3;
    const a = try ui.image.Image.init(64, 3, &black);
    const b = try ui.image.Image.init(64, 3, &rgb);
    var view = try init(testing.allocator, .{ .before = a, .after = b }, .difference, 2);
    defer view.deinit();
    var screen = try ui.testing.init(testing.allocator, &view, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("+++");
    view.view.drag(.{ .x = 9, .y = 0 });
    const anchor = view.view;
    const start = Point{ .x = 32, .y = 1 };
    for ([_]u8{ '.', ',' }, [_]u8{ 3, 2 }) |key, threshold| {
        screen.feed(&.{key});
        _ = screen.step(0);
        try testing.expectEqual(threshold, view.index.threshold);
        try testing.expectEqualDeep(view.index.pair.measure(threshold), view.index.stats);
        try testing.expectEqual(start, view.cursor);
        try testing.expectEqualDeep(anchor, view.view);
        try testing.expectEqual(.difference, view.mode);
        try screen.expectContains("Diff 3");
        try screen.expectContains(if (threshold == 3) "1 px changed" else "2 px changed");
    }
    screen.feed(".?");
    _ = screen.step(0);
    try screen.expectContains("--check --threshold 3");
    _ = screen.press(.escape);
    screen.feed(" ");
    try testing.expectEqual(.after, view.mode);
    screen.feed("]");
    try testing.expectEqual(.difference, view.mode);
    try testing.expectEqual(Point{ .x = 0, .y = 0 }, view.cursor);
    screen.feed("[");
    try testing.expectEqual(Point{ .x = 0, .y = 0 }, view.cursor);
    screen.feed(",[");
    try testing.expectEqual(start, view.cursor);
    screen.feed(">>>>>>>>>>>>>>>>>>>>>>>>>>>>>>]");
    try testing.expectEqual(255, view.index.threshold);
    try testing.expectEqual(0, view.index.stats.changed);
    try testing.expectEqual(start, view.cursor);
    screen.feed("<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<,");
    try testing.expectEqual(0, view.index.threshold);
    _ = screen.dispatch(.{ .key = .{ .code = .char, .cp = '.', .mods = .{ .shift = true } } });
    _ = screen.dispatch(.{ .key = .{ .code = .char, .cp = '.', .mods = .{ .ctrl = true } } });
    _ = screen.dispatch(.{ .key = .{ .code = .char, .cp = '<', .mods = .{ .alt = true } } });
    _ = screen.dispatch(.{ .focus = false });
    screen.feed(".,>>");
    try testing.expectEqual(10, view.index.threshold);
    _ = screen.dispatch(.{ .focus = true });
    screen.feed("<");
    try testing.expectEqual(0, view.index.threshold);
}

test "sample, count and threshold remain legible across toolbar and readout breakpoints" {
    const a = try ui.image.Image.init(1, 1, &.{ 0, 0, 0 });
    const b = try ui.image.Image.init(1, 1, &.{ 0, 0, 3 });
    var view = try init(testing.allocator, .{ .before = a, .after = b }, .wipe, 2);
    defer view.deinit();
    for ([_]ui.renderer.Mode{ .rgb, .mono }) |mode| {
        var screen = try ui.testing.init(testing.allocator, &view, 96, 8, .{ .mode = mode });
        defer screen.deinit();
        for ([_]usize{ 7, 8 }) |h| {
            for (24..111) |width| {
                try screen.resize(width, h);
                for ([_][]const u8{ "", ".", "," }, [_]usize{ 1, 0, 1 }) |key, count| {
                    screen.feed(key);
                    _ = screen.step(0);
                    try testing.expectEqual(count, view.index.stats.changed);
                    const output = try screen.text(testing.allocator);
                    defer testing.allocator.free(output);
                    const title = output[0..std.mem.indexOfScalar(u8, output, '\n').?];
                    const label = if (count == 0) "T 3" else "T 2";
                    const full = if (count == 0) "Threshold 3" else "Threshold 2";
                    if (std.mem.indexOf(u8, title, label) == null and std.mem.indexOf(u8, title, full) == null) return error.MissingThreshold;
                    try testing.expect(std.mem.indexOfScalar(u8, title, if (count == 0) '0' else '1') != null);
                    try testing.expect(std.mem.indexOf(u8, output, "0, 0") != null);
                    try testing.expect(std.mem.indexOf(u8, output, "Diff 3") != null);
                    if (width >= 45) {
                        try testing.expect(std.mem.indexOf(u8, output, "#000000") != null);
                        try testing.expect(std.mem.indexOf(u8, output, "#000003") != null);
                    }
                }
            }
        }
    }
}

test "short help presents threshold keys first and one stable exit row" {
    const bytes = [_]u8{0} ** (3 * 2 * 3);
    const a = try ui.image.Image.init(3, 2, &bytes);
    const b = try ui.image.Image.init(2, 3, &bytes);
    var view = try init(testing.allocator, .{ .before = a, .after = b }, .before, 255);
    defer view.deinit();
    var screen = try ui.testing.init(testing.allocator, &view, 24, 7, .{});
    defer screen.deinit();
    _ = screen.step(0);
    for ([_]Point{ .{ .x = 2, .y = 1 }, .{ .x = 0, .y = 2 }, .{ .x = 2, .y = 2 } }, [_][]const u8{ "A only", "B only", "No pair" }) |point, label| {
        view.cursor = point;
        screen.feed("a");
        _ = screen.step(0);
        try screen.expectContains(label);
        try screen.expectContains("4");
    }
    screen.feed("]");
    try testing.expect(view.index.pair.sample(view.cursor.x, view.cursor.y).changed(255));
    const cursor = view.cursor;
    var total: ?usize = null;
    for ([_]u8{ 0, 99, 100, 255 }) |threshold| {
        view.index = view.thresholds.index(threshold);
        screen.feed("?");
        _ = screen.step(0);
        if (total) |n| try testing.expectEqual(n, view.guide.lines);
        total = view.guide.lines;
        const first = try screen.text(testing.allocator);
        defer testing.allocator.free(first);
        try testing.expectEqual(1, std.mem.count(u8, first, "Esc"));
        try testing.expectEqual(1, std.mem.count(u8, first, "q Quit"));
        try screen.expectContains("↑↓");
        try screen.expectContains(", .  Threshold T −1/+1");
        try screen.expectContains("< >  Threshold −10/+10");
        try screen.expectContains("[ ]  Jump to change");
        _ = screen.press(.page_down);
        _ = screen.step(0);
        var buf: [32]u8 = undefined;
        try screen.expectContains(try std.fmt.bufPrint(&buf, "--check --threshold {d}", .{threshold}));
        _ = screen.press(.end);
        _ = screen.step(0);
        try screen.expectContains("Wheel");
        _ = screen.press(.escape);
        try testing.expectEqual(cursor, view.cursor);
    }
    screen.feed("?");
    for (1..7) |h| {
        for (1..41) |w| {
            try screen.resize(w, h);
            _ = screen.step(0);
            if (w >= 12) try screen.expectContains("Esc");
        }
    }
}

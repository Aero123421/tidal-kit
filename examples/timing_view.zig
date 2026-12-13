//! Model for timings. Only the brush uses indices local to the current
//! window. Commands, labels, ranks and exported summaries use source indices.
const std = @import("std");
const ui = @import("tidal");
const Data = @import("timing_data.zig");
const paint = @import("timing_paint.zig");
const View = @This();
const Range = ui.trace.Range;
const Action = ui.app.Action;
const Mouse = ui.input.Mouse;

allocator: std.mem.Allocator,
data: Data,
name: []const u8,
window: Range,
slowest: Data.Slowest,
scale: Data.Scale,
brush: ui.trace.Brush = .{},
help: bool = false,
help_offset: usize = 0,
help_page: usize = 0,
closing_help: bool = false,
accepted: bool = false,
ready: bool = false,
visible: bool = false,
rank_area: ui.Rect = .{},
scale_area: ui.Rect = .{},
cache: ?Data.Summary = null,
pixels: std.ArrayListUnmanaged(u8) = .empty,

pub fn init(a: std.mem.Allocator, d: Data, scale: Data.Scale, initial: ?Range, name: []const u8) View {
    var self = View{
        .allocator = a,
        .data = d,
        .name = name,
        .window = d.full(),
        .slowest = Data.Slowest.scan(d, d.full()),
        .scale = scale,
    };
    _ = self.brush.sync(ui.trace.Plot.init(.{}, d.values.len, null));
    self.brush.set(initial);
    return self;
}

pub fn deinit(self: *View) void {
    self.pixels.deinit(self.allocator);
    self.* = undefined;
}

fn length(r: Range) usize {
    return r.end - r.first;
}

pub fn selection(self: *const View) Range {
    const r = self.brush.range() orelse return self.window;
    return .{ .first = self.window.first + r.first, .end = self.window.first + r.end };
}

pub fn summary(self: *View) Data.Summary {
    const r = self.selection();
    if (self.cache) |old| {
        if (old.first == r.first + 1 and old.last == r.end) return old;
    }
    // Exact rank selection scans the source. Do this once at release.
    if (self.brush.dragging()) return self.data.summarize(r, false);
    self.cache = self.data.summarize(r, true);
    return self.cache.?;
}

fn setWindow(self: *View, next: Range) void {
    if (std.meta.eql(self.window, next)) return;
    const old = self.selection();
    const selected = self.brush.range() != null;
    const reverse = selected and self.brush.cursor().? == old.first - self.window.first;
    self.window = next;
    self.slowest = Data.Slowest.scan(self.data, next);
    _ = self.brush.sync(ui.trace.Plot.init(self.brush.plot.area, length(next), null));
    // A wheel zoom can move a selection off screen. Retain the intersection.
    const start = @max(old.first, next.first);
    const end = @min(old.end, next.end);
    self.brush.setDirectional(if (selected and start < end)
        .{ .first = start - next.first, .end = end - next.first }
    else
        null, reverse);
    self.ready = false;
}

fn zoom(self: *View, frame: usize, inward: bool) void {
    const old = length(self.window);
    const n = if (inward) @min(old, @max(2, (old + 1) / 2)) else @min(self.data.values.len, old * 2);
    if (n == old) return;
    // Pin the sample at its previous screen fraction where possible.
    const before: usize = if (old == 1) n / 2 else @intCast(@as(u64, frame - self.window.first) * (n - 1) / (old - 1));
    const first = @min(frame -| before, self.data.values.len - n);
    self.setWindow(.{ .first = first, .end = first + n });
}

fn choose(self: *View, frame: usize) void {
    const i = frame - self.window.first;
    self.brush.set(.{ .first = i, .end = i + 1 });
}

fn breach(self: *View, next: bool) void {
    const n = length(self.window);
    const at = self.brush.cursor() orelse if (next) n - 1 else 0;
    for (1..n + 1) |i| {
        const frame = self.window.first + (if (next) at + i else at + n - i) % n;
        if (self.data.values[frame] > self.data.budget) {
            self.choose(frame);
            return;
        }
    }
}

fn inside(area: ui.Rect, m: Mouse) bool {
    return m.x >= area.x and m.x - area.x < area.w and m.y >= area.y and m.y - area.y < area.h;
}

fn toggleScale(self: *View) void {
    self.scale = if (self.scale == .linear) .log else .linear;
}

fn toggleHelp(self: *View) Action {
    _ = self.brush.cancel();
    self.closing_help = self.help;
    self.help = !self.help;
    self.help_offset = 0;
    self.ready = false;
    return .redraw;
}

fn helpEvent(self: *View, ev: ui.input.Event) Action {
    const last = paint.shortcuts.len -| self.help_page;
    const offset = self.help_offset;
    if (ev == .key) {
        switch (ev.key.code) {
            .escape, .enter => return self.toggleHelp(),
            .home => self.help_offset = 0,
            .end => self.help_offset = last,
            .up => self.help_offset -|= 1,
            .down => self.help_offset += 1,
            .page_up => self.help_offset -|= self.help_page,
            .page_down => self.help_offset += self.help_page,
            else => return .ignore,
        }
    } else if (ev == .mouse and ev.mouse.kind == .press) {
        switch (ev.mouse.button) {
            .wheel_up => self.help_offset -|= 2,
            .wheel_down => self.help_offset += 2,
            else => return .ignore,
        }
    } else return .ignore;
    self.help_offset = @min(self.help_offset, last);
    return if (offset != self.help_offset) .redraw else .ignore;
}

pub fn event(self: *View, ev: ui.input.Event) Action {
    if (ev == .key) {
        const k = ev.key;
        if (k.mods.alt or k.mods.ctrl) return .ignore;
        if (k.code == .char and (k.cp == 'q' or k.cp == 'Q')) return .quit;
        if (k.code == .char and k.cp == '?') return self.toggleHelp();
        if (self.help) return self.helpEvent(ev);
        if (!self.visible) return if (k.code == .escape) .quit else .ignore;
        if (self.closing_help) return .ignore;
    }
    if (self.help) return self.helpEvent(ev);
    if (ev == .mouse and !self.ready) return .ignore;
    if (ev == .mouse and ev.mouse.kind == .press and !self.brush.dragging()) {
        const m = ev.mouse;
        if (m.button == .left and !m.mods.ctrl and !m.mods.alt) {
            if (inside(self.rank_area, m)) {
                self.choose(self.slowest.indices[m.y - self.rank_area.y]);
                return .redraw;
            }
            if (inside(self.scale_area, m)) {
                self.toggleScale();
                return .redraw;
            }
        }
        if (m.button == .wheel_up or m.button == .wheel_down) {
            const hit = self.brush.plot.at(m.x, m.y) orelse return .ignore;
            self.zoom(self.window.first + (hit.first + hit.end - 1) / 2, m.button == .wheel_up);
            return .redraw;
        }
    }

    if (self.brush.handle(ev) != .ignored) return .redraw;
    if (ev != .key or self.brush.dragging()) return .ignore;
    switch (ev.key.code) {
        .escape => {
            if (self.brush.range() != null) {
                self.brush.set(null);
            } else if (length(self.window) != self.data.values.len) {
                self.setWindow(self.data.full());
            } else return .quit;
        },
        .enter => {
            self.accepted = true;
            return .quit;
        },
        .char => switch (ev.key.cp) {
            'a' => self.brush.set(null),
            '0' => self.setWindow(self.data.full()),
            'l' => self.toggleScale(),
            'z', '+', '=' => {
                const r = self.selection();
                if (ev.key.cp == 'z' and length(r) > 1 and length(r) < length(self.window)) {
                    self.setWindow(r);
                } else self.zoom((r.first + r.end - 1) / 2, true);
            },
            '-' => {
                const r = self.selection();
                self.zoom((r.first + r.end - 1) / 2, false);
            },
            '[', ']' => self.breach(ev.key.cp == ']'),
            '1'...'9' => {
                const i = ev.key.cp - '1';
                if (i >= self.slowest.len) return .ignore;
                self.choose(self.slowest.indices[i]);
            },
            else => return .ignore,
        },
        else => return .ignore,
    }
    return .redraw;
}

pub fn draw(self: *View, c: ui.Canvas, frame: ui.app.Frame) void {
    self.rank_area = .{};
    self.scale_area = .{};
    self.visible = c.w >= 24 and c.h >= 6;
    self.closing_help = false;
    self.ready = self.visible and !self.help;
    if (!self.visible or self.help) {
        _ = self.brush.sync(ui.trace.Plot.init(.{}, length(self.window), null));
        paint.notice(self, c);
        return;
    }
    paint.frameView(self, c, frame);
}

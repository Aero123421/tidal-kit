//! Route input against the geometry of the last painted chart. Sampling
//! the cursor never changes the data window. A drag commits at release.
const std = @import("std");
const ui = @import("tidal");
const Axes = @import("plot_axes.zig");
const paint = @import("plot_paint.zig");
const Model = @This();
const Mouse = ui.input.Mouse;
const Action = ui.app.Action;
const Range = Axes.Range;

pub const Command = enum { fit, x, y, undo, redo, keys, export_rows, quit };
pub const Target = union(enum) { command: Command, solo: usize };
pub const Layout = struct {
    graph: ?ui.image.PaneMap = null,
    axes: Axes = undefined,
    legend: [4]ui.Rect = @splat(.{}),
    buttons: std.EnumArray(Command, ui.Rect) = .initFill(.{}),

    fn contains(r: ui.Rect, m: Mouse) bool {
        return m.x >= r.x and m.x - r.x < r.w and m.y >= r.y and m.y - r.y < r.h;
    }

    fn hit(self: *const Layout, m: Mouse) ?Target {
        for (self.legend, 0..) |r, i| if (contains(r, m)) return .{ .solo = i };
        var items = self.buttons;
        var it = items.iterator();
        while (it.next()) |item| if (contains(item.value.*, m)) return .{ .command = item.key };
        return null;
    }
};

allocator: std.mem.Allocator,
src: Axes.Source,
state: Axes.State,
cursor: usize,
accepted: ?Range = null,
history: ui.History(Axes.State, 48) = .{},
clock: std.time.Timer,
layout: Layout = .{},
gesture: ui.Gesture = .{},
before: usize = 0,
anchor: usize = 0,
pressed: ?Target = null,
focused: bool = true,
help: bool = false,
offset: usize = 0,
last_offset: usize = 0,
needs_paint: bool = true,
positive_x_required: bool = false,
axes: ?Axes = null,
paths: paint.Paths = .{},
pixels: std.ArrayListUnmanaged(u8) = .empty,

pub fn init(a: std.mem.Allocator, src: Axes.Source, x: ui.Scale.Kind, y: ui.Scale.Kind) !Model {
    if (x == .log and src.xs[0] <= 0) return error.LogXRequiresPositiveValues;
    const initial = Axes.State{ .rows = src.full(), .x = x, .y = y };
    const axes = Axes.fit(src, initial);
    return .{
        .allocator = a,
        .src = src,
        .state = initial,
        .axes = axes,
        .cursor = axes.pick(src, initial, if (src.spectrum) axes.x.project(502).? else 0.5),
        .clock = try std.time.Timer.start(),
    };
}

pub fn deinit(self: *Model) void {
    self.paths.deinit(self.allocator);
    self.pixels.deinit(self.allocator);
    self.* = undefined;
}

pub fn drag(self: *const Model) ?Range {
    if (!self.gesture.dragging) return null;
    return self.selection();
}

fn selection(self: *const Model) Range {
    const r = Axes.span(self.src, self.anchor, self.cursor, self.state.x);
    return .{
        .first = @max(r.first, self.state.rows.first),
        .end = @min(r.end, self.state.rows.end),
    };
}

fn invalidate(self: *Model) void {
    self.needs_paint = true;
    self.pressed = null;
    self.layout = .{};
    _ = self.gesture.sync(.{});
}

fn change(self: *Model, next: Axes.State, record: bool) void {
    if (record and !self.history.commit(self.state, next)) return;
    self.state = next;
    self.cursor = std.math.clamp(self.cursor, next.rows.first, next.rows.end - 1);
    self.axes = null;
    self.invalidate();
}

fn window(self: *Model, rows: Range) void {
    var next = self.state;
    next.rows = rows;
    self.change(next, true);
}

fn zoom(self: *Model, inward: bool) void {
    self.window(Axes.zoom(self.src, self.state, self.cursor, inward));
}

fn solo(self: *Model, i: ?usize) void {
    var next = self.state;
    next.solo = if (next.solo == i) null else i;
    self.change(next, true);
}

fn run(self: *Model, cmd: Command) Action {
    var next = self.state;
    switch (cmd) {
        .quit => return .quit,
        .keys => {
            self.help = !self.help;
            self.offset = 0;
            self.invalidate();
        },
        .x => {
            if (self.src.xs[0] <= 0) {
                self.positive_x_required = true;
            } else {
                next.x = if (next.x == .log) .linear else .log;
                self.change(next, true);
            }
        },
        .y => {
            next.y = if (next.y == .log) .linear else .log;
            self.change(next, true);
        },
        .fit => self.window(self.src.full()),
        .undo => if (self.history.undo(self.state)) |old| self.change(old, false),
        .redo => if (self.history.redo(self.state)) |future| self.change(future, false),
        .export_rows => {
            if (self.needs_paint or self.layout.graph == null) return .ignore;
            self.accepted = self.state.rows;
            return .quit;
        },
    }
    return .redraw;
}

fn key(self: *Model, k: ui.input.Key) Action {
    if (k.mods.ctrl or k.mods.alt) return .ignore;
    if (k.code == .char and (k.cp == 'q' or k.cp == 'Q')) return .quit;
    if (k.code == .char and k.cp == '?') return self.run(.keys);
    if (self.help) {
        switch (k.code) {
            .escape => return self.run(.keys),
            .up, .page_up => self.offset -|= if (k.code == .up) 1 else 5,
            .down, .page_down => self.offset = @min(self.offset + if (k.code == .down) @as(usize, 1) else 5, self.last_offset),
            .home => self.offset = 0,
            .end => self.offset = self.last_offset,
            else => return .ignore,
        }
        return .redraw;
    }
    if (self.layout.graph == null and !self.needs_paint) return if (k.code == .escape) .quit else .ignore;
    const rows = self.state.rows;
    const step: usize = if (k.mods.shift) 10 else 1;
    switch (k.code) {
        .escape => return if (self.state.len() < self.src.xs.len) self.run(.fit) else .quit,
        .enter => return self.run(.export_rows),
        .left => self.cursor = @max(self.cursor -| step, rows.first),
        .right => self.cursor = @min(self.cursor + step, rows.end - 1),
        .home => self.cursor = rows.first,
        .end => self.cursor = rows.end - 1,
        .page_up, .page_down => {
            const len = self.state.len();
            const half = @max(1, len / 2);
            const first = if (k.code == .page_up) rows.first -| half else @min(rows.first + half, self.src.xs.len - len);
            self.cursor = first + (self.cursor - rows.first);
            self.window(.{ .first = first, .end = first + len });
        },
        .char => switch (k.cp) {
            '0' => return self.run(.fit),
            'x' => return self.run(.x),
            'y' => return self.run(.y),
            'u' => return self.run(.undo),
            'r' => return self.run(.redo),
            '1'...'4' => if (k.cp - '1' < self.src.count) {
                self.solo(k.cp - '1');
            } else return .ignore,
            'a' => self.solo(null),
            '=', '+' => self.zoom(true),
            '-' => self.zoom(false),
            'e' => {
                if (self.needs_paint or self.layout.graph == null) return .ignore;
                self.accepted = .{ .first = self.cursor, .end = self.cursor + 1 };
                return .quit;
            },
            else => return .ignore,
        },
        else => return .ignore,
    }
    return .redraw;
}

fn pointer(self: *Model, m: Mouse, now: u64) Action {
    if (self.help and m.kind == .press) {
        if (m.button == .wheel_down) return self.key(.{ .code = .down });
        if (m.button == .wheel_up) return self.key(.{ .code = .up });
    }
    const map = self.layout.graph orelse return .ignore;
    if (self.pressed) |held| {
        const hit = self.layout.hit(m);
        if (m.button != .left or m.kind != .move or !std.meta.eql(@as(?Target, held), hit)) self.pressed = null;
        if (m.kind == .release and (m.button == .left or m.button == .none) and
            std.meta.eql(@as(?Target, held), hit))
        {
            switch (held) {
                .command => |cmd| return self.run(cmd),
                .solo => |i| self.solo(i),
            }
        }
        return .redraw;
    }
    const was_held = self.gesture.held;
    const effect = self.gesture.handle(.{ .mouse = m }, now);
    if (effect == .cancelled and was_held) {
        self.cursor = self.before;
        return .redraw;
    }
    if (m.kind == .press and m.button == .left and !was_held) {
        self.pressed = self.layout.hit(m);
        if (self.pressed != null) return .redraw;
    }
    const local = map.pointer(m, if (was_held) .clamp else .inside) orelse return .ignore;
    const i = self.layout.axes.pick(self.src, self.state, local.x);
    const old = self.cursor;
    switch (effect) {
        .pressed => {
            self.before = old;
            self.anchor = i;
            self.cursor = i;
        },
        .dragged => self.cursor = i,
        .released => {
            self.cursor = i;
            if (self.anchor != i) self.window(self.selection());
        },
        .clicked => {
            self.cursor = i;
            if (self.gesture.clicks == 2) self.zoom(true);
        },
        .ignored, .cancelled => {
            if (was_held) return .ignore;
            if (m.kind == .press and (m.button == .wheel_down or m.button == .wheel_up)) {
                self.cursor = i;
                self.zoom(m.button == .wheel_up);
            } else if (m.kind == .move and m.button == .none and old != i) {
                self.cursor = i;
            } else return .ignore;
        },
    }
    return .redraw;
}

fn cancel(self: *Model) bool {
    const held = self.gesture.held;
    if (held) self.cursor = self.before;
    _ = self.gesture.cancel();
    const changed = held or self.pressed != null;
    self.pressed = null;
    return changed;
}

pub fn publish(self: *Model, next: Layout) void {
    if (!std.meta.eql(self.layout.graph, next.graph)) _ = self.cancel();
    self.layout = next;
    _ = self.gesture.sync(if (next.graph) |map| map.area else .{});
}

pub fn event(self: *Model, ev: ui.input.Event) Action {
    if (ev == .focus) self.focused = ev.focus;
    if (!self.focused) return if (self.cancel()) .redraw else .ignore;
    if (ev == .mouse) {
        const warning = self.positive_x_required;
        self.positive_x_required = false;
        const action = self.pointer(ev.mouse, self.clock.read() / std.time.ns_per_ms);
        if (action == .ignore) self.positive_x_required = warning;
        return action;
    }
    if (ev != .key and ev != .paste_begin) return .ignore;
    const aborted = self.cancel();
    if (aborted or ev == .paste_begin) return if (aborted) .redraw else .ignore;
    self.positive_x_required = false;
    return self.key(ev.key);
}

pub fn draw(self: *Model, c: ui.Canvas, frame: ui.app.Frame) void {
    self.focused = frame.focused;
    if (!self.focused) _ = self.cancel();
    self.needs_paint = false;
    if (self.axes == null) self.axes = Axes.fit(self.src, self.state);
    paint.draw(self, c, frame);
}

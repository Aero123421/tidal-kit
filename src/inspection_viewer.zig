//! Read-only inspection of one frozen cell frame. Capture on demand,
//! route events to this viewer until .quit, then deinit and redraw the app.
//! A viewer owns the cells, which can include sensitive visible text.
//! No event, painter, canvas, screen, or model is retained.
const std = @import("std");
const core = @import("core.zig");
const inspection = @import("inspection.zig");
const input = @import("input.zig");
const design = @import("design.zig");
const paint = @import("inspection_paint.zig");
const Action = @import("app.zig").Action;
const Self = @This();
pub const Command = enum { next, previous, parent, details, close };
pub const Footer = @import("hints.zig").Controller(Command);

frame: core.Layer,
bounds: core.Rect,
metadata: inspection.Sink,
system: design.System = .{},
/// Current absolute cell, normalized to the start of a wide glyph.
x: usize,
y: usize,
selected: ?usize = null,
details: bool = false,

desired_x: usize,
origin_x: usize,
origin_y: usize,
viewport: core.Rect = .{},
properties: core.Rect = .{},
detail_top: usize = 0,
detail_limit: usize = 0,
footer: Footer = .{},
focused: bool = true,
show_exit: bool = false,

/// Copy an existing cell frame and the optional records produced by that
/// draw. The source may be reused immediately. A pending pixel placement
/// cannot be copied. Use the cell fallback when inspecting a hybrid app.
pub fn capture(a: std.mem.Allocator, source: core.Canvas, records: ?*const inspection.Sink) !Self {
    if (source.w == 0 or source.h == 0) return error.EmptyFrame;
    var frame = try core.Layer.capture(a, source);
    errdefer frame.deinit();
    const items = if (records) |s| s.records() else &.{};
    const storage = try a.dupe(inspection.Record, items);
    var metadata = inspection.Sink.init(storage);
    if (records) |s| {
        metadata.stats = s.stats;
        metadata.uncertain_hits = s.uncertain_hits;
    }
    var self = Self{
        .frame = frame,
        .metadata = metadata,
        .bounds = .{ .x = source.ox, .y = source.oy, .w = source.w, .h = source.h },
        .origin_x = source.ox,
        .origin_y = source.oy,
        .x = source.ox,
        .y = source.oy,
        .desired_x = source.ox,
    };
    for (items, 0..) |r, i| {
        if (r.focused and !r.hidden and !r.blocked) {
            self.select(i);
            return self;
        }
    }
    self.selectAt(source.ox, source.oy);
    return self;
}

pub fn deinit(self: *Self) void {
    self.frame.allocator.free(self.metadata.storage);
    self.frame.deinit();
    self.* = undefined;
}

pub fn cell(self: *const Self) core.Cell {
    return self.at(self.x, self.y);
}

fn at(self: *const Self, x: usize, y: usize) core.Cell {
    return self.frame.cells[(y - self.bounds.y) * self.bounds.w + x - self.bounds.x];
}

pub fn selection(self: *const Self) ?*const inspection.Record {
    const i = self.selected orelse return null;
    return &self.metadata.records()[i];
}

fn contains(r: core.Rect, x: usize, y: usize) bool {
    return x >= r.x and x - r.x < r.w and y >= r.y and y - r.y < r.h;
}

/// Choose a specific record, including a clipped or collapsed child.
/// Content outside the capture has no source cell to point at.
pub fn select(self: *Self, index: usize) void {
    if (index >= self.metadata.records().len) return;
    const r = self.metadata.records()[index];
    const area = self.bounds.intersect(r.content);
    if (!r.offscreen and area.w > 0 and area.h > 0) {
        const x = r.outer.x +| r.sample_x;
        const y = r.outer.y +| r.sample_y;
        if (r.selection != null and contains(area, x, y))
            self.selectAt(x, y)
        else
            self.selectAt(area.x, area.y);
    }
    self.selected = index;
    self.detail_top = 0;
}

/// Select the last visible painted record at a cell. This can differ from
/// metadata.hit(x, y), which returns the actual pointer target.
pub fn selectAt(self: *Self, x: usize, y: usize) void {
    self.desired_x = std.math.clamp(x, self.bounds.x, self.bounds.x + self.bounds.w - 1);
    self.y = std.math.clamp(y, self.bounds.y, self.bounds.y + self.bounds.h - 1);
    self.x = self.desired_x;
    if (self.x > self.bounds.x and self.cell().cp == 0) self.x -= 1;
    self.selected = null;
    self.detail_top = 0;
    var i = self.metadata.records().len;
    while (i > 0) {
        i -= 1;
        const r = self.metadata.records()[i];
        if (!r.blocked and !r.offscreen and contains(r.outer, self.x, self.y)) {
            self.selected = i;
            break;
        }
    }
}

pub fn cycleClipped(self: *Self, forward: bool) void {
    const records = self.metadata.records();
    if (records.len == 0) return;
    var i = self.selected orelse if (forward) records.len - 1 else @as(usize, 0);
    for (0..records.len) |_| {
        i = if (forward) (i + 1) % records.len else (if (i == 0) records.len else i) - 1;
        if (records[i].clipped) {
            self.select(i);
            return;
        }
    }
}

fn command(self: *Self, cmd: Command) Action {
    self.footer.invalidate();
    switch (cmd) {
        .close => if (self.details) {
            self.details = false;
        } else return .quit,
        .details => self.details = !self.details,
        .next, .previous => self.cycleClipped(cmd == .next),
        .parent => if (self.selection()) |r| {
            if (r.parent) |parent| {
                self.selected = parent;
                self.detail_top = 0;
            }
        },
    }
    return .redraw;
}

fn scrollDetail(self: *Self, down: bool, delta: usize) void {
    self.detail_top = if (down) @min(self.detail_limit, self.detail_top +| delta) else self.detail_top -| delta;
}

fn key(self: *Self, k: input.Key) Action {
    if (k.mods.ctrl or k.mods.alt) return .ignore;
    switch (k.code) {
        .escape => return self.command(.close),
        .tab => return self.command(.details),
        .char => return switch (k.cp) {
            ']' => self.command(.next),
            '[' => self.command(.previous),
            'p' => self.command(.parent),
            else => .ignore,
        },
        else => {},
    }
    if (self.details) {
        switch (k.code) {
            .up, .down => self.scrollDetail(k.code == .down, 1),
            .page_up, .page_down => self.scrollDetail(k.code == .page_down, @max(1, self.properties.h -| 1)),
            .home => self.detail_top = 0,
            .end => self.detail_top = self.detail_limit,
            else => return .ignore,
        }
        return .redraw;
    }
    const step = @max(1, self.viewport.h -| 1);
    switch (k.code) {
        .left => self.selectAt(self.x -| 1, self.y),
        .right => self.selectAt(self.x + if (self.cell().tail.wide) @as(usize, 2) else 1, self.y),
        .up => self.selectAt(self.desired_x, self.y -| 1),
        .down => self.selectAt(self.desired_x, self.y + 1),
        .page_up => self.selectAt(self.desired_x, self.y -| step),
        .page_down => self.selectAt(self.desired_x, self.y + step),
        .home => self.selectAt(self.bounds.x, self.y),
        .end => self.selectAt(self.bounds.x + self.bounds.w - 1, self.y),
        else => return .ignore,
    }
    return .redraw;
}

fn wheel(self: *Self, horizontal: bool, forward: bool) void {
    const origin = if (horizontal) &self.origin_x else &self.origin_y;
    const first = if (horizontal) self.bounds.x else self.bounds.y;
    const count = if (horizontal) self.bounds.w else self.bounds.h;
    const size = if (horizontal) self.viewport.w else self.viewport.h;
    if (size == 0) return;
    const delta = @min(3, size);
    const old = origin.*;
    origin.* = if (forward) @min(first + count - size, old + delta) else @max(first, old -| delta);
    if (horizontal) {
        self.selectAt(self.desired_x + origin.* -| old, self.y);
    } else {
        self.selectAt(self.desired_x, self.y + origin.* -| old);
    }
}

fn mouse(self: *Self, m: input.Mouse) Action {
    if (m.kind != .press) return .ignore;
    if (contains(self.properties, m.x, m.y)) {
        switch (m.button) {
            .wheel_up, .wheel_down => self.scrollDetail(m.button == .wheel_down, 3),
            .left => self.details = true,
            else => return .ignore,
        }
    } else if (contains(self.viewport, m.x, m.y)) {
        self.details = false;
        switch (m.button) {
            .left => self.selectAt(self.origin_x + m.x - self.viewport.x, self.origin_y + m.y - self.viewport.y),
            .wheel_up, .wheel_down => self.wheel(false, m.button == .wheel_down),
            .wheel_left, .wheel_right => self.wheel(true, m.button == .wheel_right),
            else => return .ignore,
        }
    } else return .ignore;
    return .redraw;
}

/// .quit closes the viewer. Do not forward any viewer events to the app,
/// including ignored events or the key that closes the viewer.
pub fn event(self: *Self, ev: input.Event) Action {
    const hints = self.footer.handle(ev);
    const exit_was_visible = self.show_exit;
    if (ev == .key or ev == .focus or (ev == .mouse and ev.mouse.kind == .press)) self.show_exit = false;
    if (ev == .focus) {
        self.focused = ev.focus;
        return .redraw;
    }
    if (!self.focused) return .ignore;
    if (hints.activated) |cmd| return self.command(cmd);
    if (hints.consumed) return .redraw;
    const result = switch (ev) {
        .key => |k| self.key(k),
        .mouse => |m| self.mouse(m),
        else => .ignore,
    };
    // An app key in a frozen frame can look like a broken command.
    // Keep the explanation until the next deliberate interaction.
    if (ev == .key and result == .ignore) self.show_exit = true;
    if (result == .ignore and self.show_exit != exit_was_visible) return .redraw;
    return if (result == .ignore and hints.redraw) .redraw else result;
}

/// Paint the visible portion at its original scale. Call after resizing
/// and before the next mouse event. Does not allocate or call application code.
pub fn draw(self: *Self, c: core.Canvas) void {
    paint.draw(self, c);
}

test {
    _ = @import("inspection_viewer_test.zig");
}

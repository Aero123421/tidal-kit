//! Paths and mark bits belong to the caller's data set. Keep only one
//! screenful of decoded thumbnails, independent of the number of paths.
const std = @import("std");
const ui = @import("tidal");
const Loader = @import("contact_load.zig");
const paint = @import("contact_paint.zig");
const View = @This();
const Tiles = ui.layout.Tiles;
const Action = ui.app.Action;
const Allocator = std.mem.Allocator;
const page_capacity = 8;

pub const Command = enum { move, mark, preview, accept, quit, page };
const Hit = union(enum) { card: usize, hint: Command };

allocator: Allocator,
list: *const ui.records.List,
worker: ?*Loader,
clock: std.time.Timer,
cache: [page_capacity]?Loader.Result = @splat(null),
loading: ?usize = null,
marked: [ui.records.max_records]bool = @splat(false),
marks: usize = 0,
index: usize,
first: usize = 0,
preview: bool,
accepted: bool = false,
focused: bool = true,
tiles: ?Tiles = null,
shown: ?usize = null,
painted: [page_capacity]bool = @splat(false),
missed: ?usize = null,
hints: ui.hints.Layout = .{ .count = 0 },
hint_y: usize = 0,
gesture: ui.Gesture = .{},
held: ?Hit = null,

pub fn init(a: Allocator, list: *const ui.records.List, worker: ?*Loader, start: usize, preview: bool) !View {
    if (start >= list.values.len or list.values.len > ui.records.max_records) return error.InvalidStart;
    return .{
        .allocator = a,
        .list = list,
        .worker = worker,
        .clock = try std.time.Timer.start(),
        .index = start,
        .preview = preview,
    };
}

pub fn deinit(self: *View) void {
    for (&self.cache) |*slot| if (slot.*) |*result| result.deinit(self.allocator);
}

pub fn find(self: *const View, index: usize) ?*const Loader.Result {
    for (&self.cache) |*slot| if (slot.*) |*result| {
        if (result.index == index) return result;
    };
    return null;
}

fn remember(self: *View, result: Loader.Result) void {
    for (&self.cache) |*slot| if (slot.* == null) {
        slot.* = result;
        return;
    };
    // Prefer to keep the visible set. A late reply for the old page must
    // not replace any of the eight images that are currently on screen.
    for (&self.cache) |*slot| {
        if (self.tiles) |page| if (page.rect(slot.*.?.index) != null) continue;
        slot.*.?.deinit(self.allocator);
        slot.* = result;
        return;
    }
    var unused = result;
    unused.deinit(self.allocator);
}

fn request(self: *View, index: usize) void {
    if (self.loading != null or self.find(index) != null) return;
    if (self.worker) |worker| {
        self.loading = index;
        worker.submit(index);
    } else {
        // Headless snapshots use the same decoder synchronously.
        self.remember(Loader.load(self.allocator, self.list.values[index], index));
    }
}

// A selection change within the page can reuse the active read. Only
// retire a job once the new layout proves the thumbnail is off-screen.
fn retainVisible(self: *View, page: ?Tiles) void {
    const index = self.loading orelse return;
    if (page) |p| if (p.rect(index) != null) return;
    self.worker.?.submit(null);
    self.loading = null;
}

fn requestPage(self: *View, page: Tiles) void {
    self.request(self.index);
    for (page.first..page.end) |i| self.request(i);
}

pub fn onWake(self: *View) Action {
    const worker = self.worker orelse return .ignore;
    const result = worker.take() orelse return .ignore;
    self.loading = null;
    self.remember(result);
    // Fill the page between frames, still one decode at a time. Navigation
    // retires shown until draw establishes the new page. Only draw may
    // publish a loaded thumbnail for marking or printing.
    if (self.shown == self.index) {
        if (self.tiles) |page| self.requestPage(page);
    }
    return .redraw;
}

fn retire(self: *View) void {
    self.held = null;
    _ = self.gesture.cancel();
    self.shown = null;
}

fn select(self: *View, index: usize) Action {
    if (self.index == index) return .ignore;
    self.retire();
    self.index = index;
    return .redraw;
}

fn step(self: *View, code: ui.input.Code) Action {
    const page = self.tiles orelse return .ignore;
    const direction = if (page.columns == 1) switch (code) {
        .left => ui.input.Code.up,
        .right => ui.input.Code.down,
        else => code,
    } else code;
    return self.select(page.step(self.index, direction) orelse return .ignore);
}

pub fn visible(self: *const View) bool {
    const page = self.tiles orelse return false;
    return page.rect(self.index) != null and self.painted[self.index - page.first];
}

fn command(self: *View, cmd: Command) Action {
    if (cmd == .quit) return .quit;
    switch (cmd) {
        .preview => {
            // Escape may follow Tab in the very same input packet.
            if (!self.preview and self.tiles == null) return .ignore;
            self.retire();
            self.preview = !self.preview;
            self.tiles = null;
        },
        .mark => {
            // Right and Space can arrive together. A thumbnail from the
            // last painted grid is safe even before its focus ring moves.
            if (self.tiles == null) return .ignore;
            if (!self.visible() and !(self.shown == self.index and self.marked[self.index])) {
                if (self.shown == self.index) {
                    if (self.find(self.index)) |item| if (item.bitmap == null) return .ignore;
                }
                if (self.missed == null) self.missed = self.index;
                return .redraw;
            }
            if (self.missed == self.index) self.missed = null;
            const mark = !self.marked[self.index];
            self.marked[self.index] = mark;
            if (mark) self.marks += 1 else self.marks -= 1;
        },
        .accept => {
            if (self.shown != self.index) return .ignore;
            // A skipped Space must never silently print a different path.
            // Return to the card for review without applying a delayed mark.
            if (self.missed) |index| {
                self.missed = null;
                self.retire();
                self.index = index;
                return .redraw;
            }
            if (self.marks == 0 and !self.visible()) return .ignore;
            self.accepted = true;
            return .quit;
        },
        else => return .ignore,
    }
    return .redraw;
}

fn hit(self: *const View, m: ui.input.Mouse) ?Hit {
    const page = self.tiles orelse return null;
    if (page.rect(self.index) == null or m.mods.ctrl or m.mods.shift or m.mods.alt) return null;
    // The second click can be in the same burst as the first. The grid
    // stays valid until we leave this page, even before drawing focus.
    if (page.hit(m.x, m.y)) |index| return .{ .card = index };
    if (self.shown == self.index and m.y == self.hint_y) {
        const cmd: Command = @enumFromInt(self.hints.hit(m.x) orelse return null);
        if (cmd != .move and cmd != .page) return .{ .hint = cmd };
    }
    return null;
}

pub fn event(self: *View, ev: ui.input.Event) Action {
    return self.eventAt(ev, if (ev == .mouse) self.clock.read() / std.time.ns_per_ms else 0);
}

pub fn eventAt(self: *View, ev: ui.input.Event, now_ms: u64) Action {
    if (ev == .focus) self.focused = ev.focus;
    if (!self.focused) {
        const active = self.held != null;
        self.held = null;
        _ = self.gesture.cancel();
        return if (active) .redraw else .ignore;
    }
    const motion = self.gesture.handle(ev, now_ms);
    const released = self.held;
    if (motion == .cancelled or motion == .clicked or motion == .released or motion == .dragged)
        self.held = null;
    const cleanup: Action = if (released != null and self.held == null) .redraw else .ignore;
    if (ev == .mouse) {
        const m = ev.mouse;
        if (m.kind == .press and (m.button == .wheel_up or m.button == .wheel_down)) {
            const active = self.gesture.held;
            _ = self.gesture.cancel();
            self.held = null;
            if (active or m.mods.ctrl or m.mods.shift or m.mods.alt) return if (released != null) .redraw else .ignore;
            const action = self.step(if (m.button == .wheel_up) .up else .down);
            return if (released != null) .redraw else action;
        }
        if (motion == .pressed) {
            self.held = self.hit(m);
            return if (self.held != null) .redraw else .ignore;
        }
        if (motion == .clicked and released != null and std.meta.eql(self.hit(m), released)) {
            const action = switch (released.?) {
                .card => |i| if (self.gesture.clicks == 2 and i == self.index)
                    self.command(.preview)
                else blk: {
                    // Keep the first click's timing when selecting a card.
                    // A page change or resize invalidates it during draw.
                    if (self.index != i) {
                        self.index = i;
                        self.shown = null;
                    }
                    break :blk Action.redraw;
                },
                .hint => |cmd| self.command(cmd),
            };
            return if (action == .ignore) .redraw else action;
        }
        return cleanup;
    }
    if (ev != .key) return cleanup;
    const key = ev.key;
    if (key.mods.ctrl or key.mods.alt or key.mods.shift) return cleanup;
    const result: Action = switch (key.code) {
        .escape => if (self.preview) self.command(.preview) else .quit,
        .tab => self.command(.preview),
        .enter => self.command(.accept),
        .char => switch (key.cp) {
            ' ' => self.command(.mark),
            'q' => .quit,
            else => .ignore,
        },
        else => self.step(key.code),
    };
    return if (result == .ignore) cleanup else result;
}

pub fn pressed(self: *const View) ?Command {
    const item = self.held orelse return null;
    return if (item == .hint) item.hint else null;
}

pub fn draw(self: *View, c: ui.Canvas, frame: ui.app.Frame) void {
    if (self.gesture.sync(.{ .w = c.w, .h = c.h }) == .cancelled) self.held = null;
    const page = paint.page(c, self.list.values.len, self.index, self.first, self.preview) orelse {
        self.retire();
        self.tiles = null;
        self.retainVisible(null);
        paint.tooSmall(c);
        return;
    };
    if (self.tiles) |old| if (!std.meta.eql(old, page)) self.retire();
    self.tiles = page;
    self.retainVisible(page);
    if (!self.preview) self.first = page.first;
    self.requestPage(page);
    self.shown = self.index;
    self.painted = @splat(false);
    paint.draw(self, c, frame);
}

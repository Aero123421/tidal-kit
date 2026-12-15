//! Shared scheduling and input policy for the terminal and manual clock.
const std = @import("std");
const app = @import("app.zig");
const input = @import("input.zig");
const terminal = @import("terminal.zig");
const boundary = @import("input_boundary.zig");
const Waker = @import("waker.zig");
const render = @import("renderer.zig");
const Frame = app.Frame;
const Action = app.Action;
const Options = app.Options;

/// Give redraws, ticks and worker notifications a turn between bursts.
/// The time budget includes host callbacks, but excludes idle input waits.
pub const InputBatch = struct {
    const limit = 1024;
    const budget = 8 * std.time.ns_per_ms;
    count: usize = 0,
    deadline: u64 = 0,
    held: ?input.Event = null,

    pub fn reset(self: *InputBatch) void {
        self.count = 0;
    }

    pub fn exhausted(self: *const InputBatch, now: u64) bool {
        return self.count >= limit or (self.count != 0 and now >= self.deadline);
    }

    pub fn next(self: *InputBatch, tty: *terminal.Terminal, painted: terminal.Size, wait: i32, waker: ?*const Waker, clock: *std.time.Timer, loop: *const Loop) !?input.Event {
        const event = (try self.read(tty, painted, wait, waker)) orelse return null;
        self.received(clock);
        // Win32 focus records can interrupt a partial VT packet. POSIX
        // focus reports are ordered bytes and may precede an already
        // decoded paste in the output-backpressure queue.
        if (@import("builtin").os.tag == .windows and event == .focus and event.focus != loop.frame.focused)
            boundary.retire(tty, true, loop.foreground != null);
        boundary.routing(tty, event, .terminal);
        return event;
    }

    fn received(self: *InputBatch, clock: anytype) void {
        if (self.count == 0) self.deadline = clock.read() +| budget;
        self.count += 1;
    }

    // A resize can happen while waiting for input, even without SIGWINCH.
    // Hold one event across the layout refresh. A click cannot start in
    // the old geometry and a paste must retain its original owner.
    fn read(self: *InputBatch, tty: *terminal.Terminal, painted: terminal.Size, wait: i32, waker: ?*const Waker) !?input.Event {
        boundary.finishResize(tty);
        if (self.held) |event| {
            self.held = null;
            return if (boundary.resumeHeld(tty, event)) event else null;
        }
        const generation = tty.input_generation;
        const event = (try tty.nextWithWaker(wait, waker)) orelse return null;
        // A native callback can also yield between events in the same
        // batch. Check fresh reads, not every byte of already buffered input.
        if (self.count == 0 or generation != tty.input_generation) {
            const size = try tty.size();
            if (@max(1, size.w) != @max(1, painted.w) or @max(1, size.h) != @max(1, painted.h)) {
                if (boundary.hold(tty, event)) self.held = event;
                return null;
            }
        }
        return event;
    }
};

test "input budgets start at delivery and yield on either elapsed callback time or count" {
    const t = std.testing;
    var batch = InputBatch{};
    var clock = struct {
        now: u64 = 5 * std.time.ns_per_s,
        fn read(c: *const @This()) u64 {
            return c.now;
        }
    }{};
    try t.expect(!batch.exhausted(clock.now));
    batch.received(&clock);
    clock.now += 7 * std.time.ns_per_ms;
    try t.expect(!batch.exhausted(clock.now));
    batch.received(&clock);
    clock.now += std.time.ns_per_ms;
    try t.expect(batch.exhausted(clock.now));
    batch.reset();
    clock.now += std.time.ns_per_s;
    for (0..InputBatch.limit) |_| {
        try t.expect(!batch.exhausted(clock.now));
        batch.received(&clock);
    }
    try t.expect(batch.exhausted(clock.now));
}

/// Structural callbacks must not capture an unrelated declaration from
/// an existing application just because it has the same name.
pub fn hasWakeHandler(comptime Model: type) bool {
    if (!@hasDecl(Model, "onWake")) return false;
    const Handler = @TypeOf(Model.onWake);
    return Handler == fn (*Model) Action or Handler == fn (*const Model) Action;
}

// Input is checked as it arrives. One terminal read may contain a loss of
// focus, a command, and a return to focus before there is another frame.
const Foreground = struct {
    pressed: u3 = 0,
    pasting: bool = false,

    fn accept(self: *Foreground, ev: input.Event) bool {
        switch (ev) {
            .paste_begin => self.pasting = true,
            .paste_byte => return self.pasting,
            .paste_end => {
                const valid = self.pasting;
                self.pasting = false;
                return valid;
            },
            .mouse => |m| {
                const mask: u3 = switch (m.button) {
                    .left => 1,
                    .middle => 2,
                    .right => 4,
                    // Legacy reports may release an unspecified button.
                    .none => blk: {
                        if (m.kind == .release) break :blk 7;
                        if (m.kind == .move) self.pressed = 0;
                        return true;
                    },
                    else => return true,
                };
                if (m.kind == .press) {
                    self.pressed |= mask;
                } else {
                    const owned = self.pressed & mask != 0;
                    if (m.kind == .release) self.pressed &= ~mask;
                    return owned;
                }
            },
            .focus, .key => {},
        }
        return true;
    }
};

pub const Loop = struct {
    pacer: Pacer,
    frame: Frame,
    quit_on_ctrl_c: bool,
    foreground: ?Foreground = null,
    redraw: bool = true,
    finished: bool = false,
    last_tick: ?u64 = null,
    requested_fps: u16 = 0,
    requested_due: ?u64 = null,

    pub fn init(options: Options, mode: render.Mode, reduced: bool) Loop {
        return .{
            .pacer = Pacer.init(options),
            .quit_on_ctrl_c = options.quit_on_ctrl_c,
            .foreground = if (options.focused_input) .{} else null,
            .frame = .{ .seconds = 0, .focused = true, .last = .{}, .mode = options.mode orelse mode, .reduced_motion = options.reduced_motion orelse reduced },
        };
    }

    fn accept(self: *Loop, action: Action) void {
        switch (action) {
            .ignore => {},
            .redraw => self.redraw = true,
            .quit => self.finished = true,
        }
    }

    /// Geometry and window focus changes retire stale controls. Skip the
    /// explicit frame cap, preserving the backend's interactive budget.
    pub fn refresh(self: *Loop) void {
        self.redraw = true;
        self.pacer.input_due = self.pacer.backend_due;
    }

    /// Pull hosts can ask for a redraw after update returned (e.g. on
    /// receipt of TICK). Check its deadline without running another tick.
    pub fn redrawDue(self: *const Loop, now: u64) bool {
        return self.redraw and now >= self.pacer.input_due;
    }

    /// Handle framework shortcuts and focus before yielding to the model.
    pub fn receive(self: *Loop, backend: anytype, ev: input.Event) enum { deliver, skip, quit } {
        if (self.finished) return .quit;
        switch (ev) {
            .key => |k| if (self.quit_on_ctrl_c and k.isCtrl('c')) {
                self.finished = true;
                return .quit;
            },
            .focus => |v| {
                if (!v) self.last_tick = null;
                if (v != self.frame.focused) self.refresh() else self.redraw = true;
                self.frame.focused = v;
                if (v) backend.invalidate();
                if (!v and self.foreground != null) self.foreground = .{};
                return .deliver;
            },
            else => {},
        }
        if (self.foreground) |*fg| {
            if (!self.frame.focused or !fg.accept(ev)) return .skip;
        }
        return .deliver;
    }

    pub fn dispatch(self: *Loop, model: anytype, backend: anytype, ev: input.Event) Action {
        switch (self.receive(backend, ev)) {
            .deliver => {},
            .skip => return .ignore,
            .quit => return .quit,
        }
        const action = backend.event(model, ev);
        self.accept(action);
        return action;
    }

    /// Explicit work notifications are independent of focus and tick cadence.
    pub fn wake(self: *Loop, model: anytype) Action {
        if (self.finished) return .quit;
        const action = if (comptime hasWakeHandler(@TypeOf(model.*))) model.onWake() else Action.ignore;
        self.accept(action);
        return action;
    }

    fn motion(self: *const Loop, model: anytype) bool {
        return !self.frame.reduced_motion and self.pacer.period != 0 and self.frame.focused and
            (if (@hasDecl(@TypeOf(model.*), "animating")) model.animating() else true);
    }

    /// The pointer to the request slot is borrowed by draw only. Do not
    /// expose it to tick or retain it on the next frame.
    pub fn drawingFrame(self: *Loop) Frame {
        self.requested_fps = 0;
        var frame = self.frame;
        frame.requested_fps = &self.requested_fps;
        return frame;
    }

    fn deadline(self: *const Loop, model: anytype) u64 {
        const regular = self.pacer.deadline(self.redraw, self.motion(model));
        if (self.redraw or !self.frame.focused or self.frame.reduced_motion) return regular;
        return @min(regular, self.requested_due orelse return regular);
    }

    fn tickDue(self: *const Loop, model: anytype) ?u64 {
        if (!@hasDecl(@TypeOf(model.*), "tickIntervalMs") or !self.frame.focused) return null;
        const ms: u32 = model.tickIntervalMs() orelse return null;
        const last = self.last_tick orelse return 0;
        return last +| @as(u64, @max(1, ms)) * std.time.ns_per_ms;
    }

    /// One opportunity to update per turn, even after a long stall. Ticks
    /// never depend on the animation preference or bypass output pacing.
    pub fn update(self: *Loop, model: anytype, now: u64) bool {
        if (self.finished) return false;
        self.frame.seconds = @as(f64, @floatFromInt(now)) / std.time.ns_per_s;
        if (@hasDecl(@TypeOf(model.*), "tickIntervalMs")) {
            if (self.tickDue(model)) |due| {
                if (now >= due) {
                    self.last_tick = now;
                    self.accept(model.onTick(self.frame));
                    if (!self.finished and self.tickDue(model) == null) self.last_tick = null;
                }
            } else self.last_tick = null;
        }
        return !self.finished and now >= self.deadline(model);
    }

    pub fn painted(self: *Loop, now: u64, stats: render.Stats, suggested: u64) void {
        self.frame.last = stats;
        self.redraw = false;
        self.pacer.painted(now, suggested);
        self.requested_due = if (self.requested_fps != 0)
            now +| @max(Pacer.interval(self.requested_fps), self.pacer.minimum, suggested)
        else
            null;
        self.requested_fps = 0;
    }

    pub fn delay(self: *const Loop, model: anytype, now: u64) i32 {
        const wait = Pacer.waitUntil(now, self.deadline(model));
        const due = self.tickDue(model) orelse return wait;
        return @min(wait, terminal.pollDelay(0, due -| now));
    }
};

/// Give views the effective window state even in models which route only
/// key events. Keep standalone and subsequently reused grids independent.
pub fn paint(model: anytype, r: *render.Renderer, frame: Frame) void {
    const previous = r.grid.window_focused;
    r.grid.window_focused = frame.focused;
    defer r.grid.window_focused = previous;
    model.draw(r.canvas(), frame);
}

pub const CellBackend = struct {
    r: *render.Renderer,
    pub fn resize(self: CellBackend, w: usize, h: usize) !bool {
        if (w == self.r.grid.w and h == self.r.grid.h) return false;
        try self.r.resize(w, h);
        return true;
    }
    pub fn draw(self: CellBackend, model: anytype, frame: Frame, tty: *terminal.Terminal) !render.Stats {
        paint(model, self.r, frame);
        boundary.painted(tty, &self.r.grid);
        return terminal.present(tty, self.r);
    }
    pub fn invalidate(self: CellBackend) void {
        self.r.invalidate();
    }
    pub fn event(_: CellBackend, model: anytype, ev: input.Event) Action {
        return model.event(ev);
    }
};

const Pacer = struct {
    period: u64,
    minimum: u64,
    input_due: u64 = 0,
    backend_due: u64 = 0,
    motion_due: u64 = 0,

    fn interval(fps: u16) u64 {
        if (fps == 0) return 0;
        const hz: u64 = @min(240, fps);
        return (std.time.ns_per_s + hz - 1) / hz;
    }

    fn init(options: Options) Pacer {
        return .{ .period = interval(options.fps), .minimum = interval(options.max_redraw_fps) };
    }

    fn painted(p: *Pacer, start: u64, suggested: u64) void {
        // A large frame may consume a long stretch of a soft bandwidth
        // budget. Let typing wake the next draw within 100 ms unless the
        // caller requests an even lower explicit frame rate.
        p.backend_due = start +| @min(suggested, 100 * std.time.ns_per_ms);
        p.input_due = @max(start +| p.minimum, p.backend_due);
        p.motion_due = start +| @max(p.minimum, p.period, suggested);
    }

    fn deadline(p: Pacer, dirty: bool, motion: bool) u64 {
        if (dirty) return p.input_due;
        return if (motion) p.motion_due else std.math.maxInt(u64);
    }

    fn delay(p: Pacer, now: u64, dirty: bool, motion: bool) i32 {
        return waitUntil(now, p.deadline(dirty, motion));
    }

    fn waitUntil(now: u64, due: u64) i32 {
        const remaining = @min(due -| now, 200 * std.time.ns_per_ms);
        return terminal.pollDelay(0, remaining);
    }
};

pub fn suggestedInterval(backend: anytype) u64 {
    const Backend = switch (@typeInfo(@TypeOf(backend))) {
        .pointer => |ptr| ptr.child,
        else => @TypeOf(backend),
    };
    return if (@hasDecl(Backend, "nextFrameNs")) backend.nextFrameNs() else 0;
}

test "input coalescing schedules the trailing redraw even when motion is off" {
    const t = std.testing;
    const ms = std.time.ns_per_ms;
    var p = Pacer.init(.{ .fps = 10, .max_redraw_fps = 20 });
    try t.expectEqual(0, p.deadline(true, false));
    p.painted(8 * ms, 0);
    try t.expectEqual(200, p.delay(9 * ms, false, false));
    try t.expectEqual(49, p.delay(9 * ms, true, false));
    try t.expectEqual(49, p.delay(9 * ms, true, true));
    try t.expectEqual(99, p.delay(9 * ms, false, true));
    try t.expectEqual(0, p.delay(58 * ms, true, false));
    try t.expectEqual(0, p.delay(400 * ms, false, true));
    var unbounded = Pacer.init(.{ .fps = 24 });
    unbounded.painted(8 * ms, 0);
    try t.expectEqual(0, unbounded.delay(9 * ms, true, true));
    try t.expectEqual(0, suggestedInterval(struct {}{}));
}

test "backend pacing hints limit automatic motion and keep interactive events responsive" {
    const t = std.testing;
    const ms = std.time.ns_per_ms;
    var backend = struct {
        ns: u64,
        pub fn nextFrameNs(self: *@This()) u64 {
            return self.ns;
        }
    }{ .ns = 1500 * ms };
    var p = Pacer.init(.{ .fps = 60, .max_redraw_fps = 30 });
    p.painted(0, suggestedInterval(&backend));
    try t.expectEqual(1500 * ms, p.deadline(false, true));
    try t.expectEqual(200, p.delay(0, false, true));
    try t.expectEqual(100, p.delay(0, true, true));
    try t.expectEqual(0, p.delay(200 * ms, true, false));
    p = Pacer.init(.{ .fps = 60, .max_redraw_fps = 4 });
    p.painted(0, std.math.maxInt(u64));
    try t.expectEqual(250 * ms, p.deadline(true, true));
    try t.expectEqual(200, p.delay(0, false, true));
    p.painted(1, 0);
    try t.expectEqual(250 * ms + 1, p.deadline(false, true));

    for ([_]u16{ 0, 4 }) |cap| {
        var loop = Loop.init(.{ .max_redraw_fps = cap }, .rgb, false);
        loop.painted(ms, .{}, 1500 * ms);
        loop.refresh();
        try t.expect(!loop.redrawDue(100 * ms));
        try t.expect(loop.redrawDue(101 * ms));
    }
}

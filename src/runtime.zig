//! Shared scheduling and input policy for the terminal and manual clock.
const std = @import("std");
const app = @import("app.zig");
const input = @import("input.zig");
const terminal = @import("terminal.zig");
const render = @import("renderer.zig");
const Frame = app.Frame;
const Action = app.Action;
const Options = app.Options;

pub const max_input_batch = 1024;

/// Structural callbacks must not capture an unrelated declaration from
/// an existing application just because it has the same name.
pub fn hasWakeHandler(comptime Model: type) bool {
    if (!@hasDecl(Model, "onWake")) return false;
    const Handler = @TypeOf(Model.onWake);
    return Handler == fn (*Model) Action or Handler == fn (*const Model) Action;
}

pub const Loop = struct {
    pacer: Pacer,
    frame: Frame,
    quit_on_ctrl_c: bool,
    redraw: bool = true,
    finished: bool = false,
    last_tick: ?u64 = null,

    pub fn init(options: Options, mode: render.Mode, reduced: bool) Loop {
        return .{
            .pacer = Pacer.init(options),
            .quit_on_ctrl_c = options.quit_on_ctrl_c,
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

    /// Handle framework shortcuts and focus before yielding to the model.
    pub fn receive(self: *Loop, backend: anytype, ev: input.Event) bool {
        if (self.finished) return false;
        switch (ev) {
            .key => |k| if (self.quit_on_ctrl_c and k.isCtrl('c')) {
                self.finished = true;
                return false;
            },
            .focus => |v| {
                if (!v) self.last_tick = null;
                self.frame.focused = v;
                self.redraw = true;
                if (v) backend.invalidate();
            },
            else => {},
        }
        return true;
    }

    pub fn dispatch(self: *Loop, model: anytype, backend: anytype, ev: input.Event) Action {
        if (!self.receive(backend, ev)) return .quit;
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
        return !self.finished and now >= self.pacer.deadline(self.redraw, self.motion(model));
    }

    pub fn painted(self: *Loop, now: u64, stats: render.Stats, suggested: u64) void {
        self.frame.last = stats;
        self.redraw = false;
        self.pacer.painted(now, suggested);
    }

    pub fn delay(self: *const Loop, model: anytype, now: u64) i32 {
        const wait = self.pacer.delay(now, self.redraw, self.motion(model));
        const due = self.tickDue(model) orelse return wait;
        return @min(wait, terminal.pollDelay(0, due -| now));
    }
};

pub const CellBackend = struct {
    r: *render.Renderer,
    pub fn resize(self: CellBackend, w: usize, h: usize) !bool {
        if (w == self.r.grid.w and h == self.r.grid.h) return false;
        try self.r.resize(w, h);
        return true;
    }
    pub fn draw(self: CellBackend, model: anytype, frame: Frame, tty: *terminal.Terminal) !render.Stats {
        model.draw(self.r.canvas(), frame);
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
        p.input_due = start +| @max(p.minimum, @min(suggested, 100 * std.time.ns_per_ms));
        p.motion_due = start +| @max(p.minimum, p.period, suggested);
    }

    fn deadline(p: Pacer, dirty: bool, motion: bool) u64 {
        if (dirty) return p.input_due;
        return if (motion) p.motion_due else std.math.maxInt(u64);
    }

    fn delay(p: Pacer, now: u64, dirty: bool, motion: bool) i32 {
        const remaining = @min(p.deadline(dirty, motion) -| now, 200 * std.time.ns_per_ms);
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
}

//! Manual clock for native programs. The C header owns callbacks and parser
//! storage. A test surface never acquires a terminal or a global draw ticket.
const std = @import("std");
const app = @import("app.zig");
const runtime = @import("runtime.zig");
const Context = @import("ffi.zig").Context;
const eventFromWords = @import("abi_input.zig").eventFromWords;
const failed = std.math.maxInt(u32);

// Same step numbers as a native session. IDLE means the caller has no
// callback to run for this operation, not a request to invoke update.
const done = 0;
const event = 1;
const tick = 2;
const draw = 3;
const idle = 5;

pub const Driver = struct {
    loop: runtime.Loop,
    now: u64 = 0,
    tick_ms: u32,
    inline_output: bool,
    tick_pending: bool = false,
    drawing: bool = false,

    pub fn init(options: app.Options, tick_ms: u32) Driver {
        return .{
            .loop = runtime.Loop.init(options, .rgb, false),
            .tick_ms = tick_ms,
            .inline_output = options.terminal.inline_rows != 0,
        };
    }

    pub fn tickIntervalMs(self: *const Driver) ?u32 {
        return if (self.tick_ms == 0) null else self.tick_ms;
    }

    pub fn onTick(self: *Driver, _: app.Frame) app.Action {
        self.tick_pending = true;
        return .ignore;
    }
};

pub fn dispatch(surface: ?*Context, words: ?*const [6]u32) callconv(.c) u32 {
    const ctx = surface orelse return failed;
    const driver = ctx.test_driver orelse return failed;
    if (driver.drawing) return failed;
    const ev = eventFromWords(words) orelse return failed;
    if (driver.loop.finished) return done;
    if (driver.inline_output and ev == .mouse) return idle;
    // Direct focus changes can interrupt a mouse report or bracketed
    // paste. The decoder sees these epochs on its next begin_read.
    if (ev == .focus and ev.focus != driver.loop.frame.focused)
        ctx.lifetime.changed(true, driver.loop.foreground != null);
    const backend = runtime.CellBackend{ .r = &ctx.renderer };
    return switch (driver.loop.receive(backend, ev)) {
        .deliver => event,
        .skip => idle,
        .quit => done,
    };
}

pub fn advance(surface: ?*Context, elapsed_ms: u32, reduced_motion: u32) callconv(.c) u32 {
    const ctx = surface orelse return failed;
    const driver = ctx.test_driver orelse return failed;
    if (driver.drawing or reduced_motion > 1) return failed;
    if (driver.loop.finished) return done;
    if (driver.loop.frame.reduced_motion != (reduced_motion == 1)) {
        driver.loop.frame.reduced_motion = reduced_motion == 1;
        driver.loop.redraw = true;
    }
    driver.now +|= @as(u64, elapsed_ms) * std.time.ns_per_ms;
    if (driver.loop.update(driver, driver.now)) driver.loop.redraw = true;
    if (driver.tick_pending) {
        driver.tick_pending = false;
        return tick;
    }
    return idle;
}

pub fn beginDraw(surface: ?*Context, redraw: u32) callconv(.c) u32 {
    const ctx = surface orelse return failed;
    const driver = ctx.test_driver orelse return failed;
    if (driver.drawing or redraw > 1) return failed;
    if (driver.loop.finished) return done;
    if (redraw != 0) driver.loop.redraw = true;
    if (!driver.loop.redrawDue(driver.now)) return idle;
    driver.drawing = true;
    ctx.requested_fps = 0;
    ctx.frame_info = .{
        .seconds = driver.loop.frame.seconds,
        .focused = @intFromBool(driver.loop.frame.focused),
        .reduced_motion = @intFromBool(driver.loop.frame.reduced_motion),
    };
    return draw;
}

pub fn endDraw(surface: ?*Context, commit: u32) callconv(.c) u32 {
    const ctx = surface orelse return failed;
    const driver = ctx.test_driver orelse return failed;
    if (!driver.drawing or commit > 1) return failed;
    driver.drawing = false;
    ctx.output.clearRetainingCapacity();
    if (commit == 0) {
        driver.loop.redraw = true;
        return 0;
    }
    const stats = (if (driver.inline_output)
        ctx.renderer.presentInline(ctx.output.writer())
    else
        ctx.renderer.present(ctx.output.writer())) catch {
        ctx.output.clearRetainingCapacity();
        ctx.renderer.invalidate();
        driver.loop.redraw = true;
        return failed;
    };
    driver.loop.requested_fps = ctx.requested_fps;
    driver.loop.painted(driver.now, stats, 0);
    return @intCast(ctx.output.items.len);
}

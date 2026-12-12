//! Optional cross-platform event loop. The model owns all state.
const std = @import("std");
const builtin = @import("builtin");
const input = @import("input.zig");
const terminal = @import("terminal.zig");
const render = @import("renderer.zig");
pub const Action = enum { ignore, redraw, quit };
pub const Options = struct {
    terminal: terminal.Options = .{ .focus = true },
    /// Override NO_COLOR and terminal environment hints.
    mode: ?render.Mode = null,
    /// Zero for event-driven rendering only. Capped at 240.
    fps: u16 = 0,
    /// Coalesce redraws, including input-triggered ones. Zero keeps input
    /// redraws immediate. Event dispatch and quit keys never wait for a frame.
    max_redraw_fps: u16 = 0,
    /// Set false for applications that need to receive Ctrl+C as a key.
    quit_on_ctrl_c: bool = true,
    /// When true, draw only on input or resize. By default honor the environment.
    reduced_motion: ?bool = null,
};
pub const Frame = struct {
    seconds: f64,
    focused: bool,
    last: render.Stats,
    reduced_motion: bool = false,
    mode: render.Mode = .rgb,
};

/// Inspect environment hints without writing probes to the user's terminal.
/// These are defaults. The host can override both through Options.
pub const Capabilities = struct {
    mode: render.Mode,
    reduced_motion: bool,
    ssh: bool,
    multiplexer: bool,

    pub fn detect() Capabilities {
        var term: [128]u8 = undefined;
        var color: [32]u8 = undefined;
        var motion: [16]u8 = undefined;
        return .{
            .mode = chooseMode(
                std.process.hasNonEmptyEnvVarConstant("NO_COLOR"),
                env("COLORTERM", &color),
                env("TERM", &term),
                std.process.hasNonEmptyEnvVarConstant("WT_SESSION"),
            ),
            .reduced_motion = truthy(env("TIDAL_REDUCED_MOTION", &motion)) or
                truthy(env("REDUCE_MOTION", &motion)),
            .ssh = std.process.hasNonEmptyEnvVarConstant("SSH_CONNECTION") or std.process.hasNonEmptyEnvVarConstant("SSH_TTY"),
            .multiplexer = std.process.hasNonEmptyEnvVarConstant("TMUX") or std.process.hasNonEmptyEnvVarConstant("STY"),
        };
    }

    // Read only bounded ASCII hints. Windows stores its environment as UTF-16.
    fn env(comptime name: []const u8, buf: []u8) []const u8 {
        if (builtin.os.tag == .windows) {
            const key = comptime std.unicode.utf8ToUtf16LeStringLiteral(name);
            const value = std.process.getenvW(key) orelse return "";
            if (value.len > buf.len) return "";
            for (value, 0..) |c, i| buf[i] = if (c > 127) return "" else @intCast(c);
            return buf[0..value.len];
        }
        const value = std.posix.getenv(name) orelse return "";
        return if (value.len > buf.len) "" else value;
    }

    fn chooseMode(no_color: bool, colorterm: []const u8, term: []const u8, wt: bool) render.Mode {
        if (no_color) return .mono;
        if (std.ascii.eqlIgnoreCase(colorterm, "truecolor") or
            std.ascii.eqlIgnoreCase(colorterm, "24bit") or
            std.mem.endsWith(u8, term, "-direct") or wt) return .rgb;
        if (std.ascii.eqlIgnoreCase(term, "dumb")) return .mono;
        return if (std.mem.endsWith(u8, term, "-256color")) .indexed else .rgb;
    }

    fn truthy(s: []const u8) bool {
        inline for (.{ "1", "true", "yes", "on" }) |v| if (std.ascii.eqlIgnoreCase(s, v)) return true;
        return false;
    }
};

/// model must be a pointer with event(Event) Action and draw(Canvas, Frame) void.
/// Optional animating() bool dynamically suspends continuous drawing.
pub fn run(allocator: std.mem.Allocator, model: anytype, options: Options) !void {
    const hints = Capabilities.detect();

    var tty = try terminal.Terminal.init(options.terminal);
    defer tty.deinit();

    var r = try render.Renderer.init(allocator, 1, 1);
    defer r.deinit();
    r.setMode(options.mode orelse hints.mode);
    var backend = CellBackend{ .r = &r };
    try drive(&tty, model, options, hints, &backend);
    try tty.restore();
}

const CellBackend = struct {
    r: *render.Renderer,
    pub fn resize(self: CellBackend, w: usize, h: usize) !bool {
        if (w == self.r.grid.w and h == self.r.grid.h) return false;
        try self.r.resize(w, h);
        return true;
    }
    pub fn draw(self: CellBackend, model: anytype, frame: Frame, tty: *terminal.Terminal) !render.Stats {
        model.draw(self.r.canvas(), frame);
        return self.r.present(terminal.frameWriter(tty));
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

fn suggestedInterval(backend: anytype) u64 {
    const Backend = switch (@typeInfo(@TypeOf(backend))) {
        .pointer => |ptr| ptr.child,
        else => @TypeOf(backend),
    };
    return if (@hasDecl(Backend, "nextFrameNs")) backend.nextFrameNs() else 0;
}

/// Common host loop for terminal backends. The caller owns tty and backend.
/// A backend may define nextFrameNs() u64 to suggest a minimum start-to-start
/// interval after each draw. Return zero to follow the configured frame rates.
pub fn drive(tty: *terminal.Terminal, model: anytype, options: Options, hints: Capabilities, backend: anytype) !void {
    const reduced_motion = options.reduced_motion orelse hints.reduced_motion;
    var clock = try std.time.Timer.start();
    var pacer = Pacer.init(options);
    var last: render.Stats = .{};
    var focused = true;
    var redraw = true;
    main: while (true) {
        if (terminal.stopRequested(tty)) break;
        const size = try tty.size();
        const w = @max(1, size.w);
        const h = @max(1, size.h);
        if (try backend.resize(w, h)) redraw = true;
        const motion = !reduced_motion and options.fps > 0 and focused and (if (@hasDecl(@TypeOf(model.*), "animating")) model.animating() else true);
        const now = clock.read();
        if (now >= pacer.deadline(redraw, motion)) {
            last = backend.draw(model, .{ .seconds = @as(f64, @floatFromInt(now)) / 1e9, .focused = focused, .last = last, .reduced_motion = reduced_motion, .mode = options.mode orelse hints.mode }, tty) catch |err| {
                if (terminal.stopRequested(tty)) break;
                return err;
            };
            redraw = false;
            pacer.painted(now, suggestedInterval(backend));
        }
        const delay = pacer.delay(clock.read(), redraw, motion);
        // Bound each input batch so large pasted strings cannot starve animation.
        for (0..1024) |i| {
            const ev = (tty.next(if (i == 0) delay else 0) catch |err| switch (err) {
                error.EndOfStream => break :main,
                else => {
                    const reason: anyerror = err;
                    if (reason == error.PasteInterrupted or reason == error.PasteResumed) {
                        if (@hasDecl(@TypeOf(model.*), "pasteRecovery")) {
                            model.pasteRecovery(reason == error.PasteInterrupted);
                            redraw = true;
                            break;
                        }
                        break :main;
                    }
                    return err;
                },
            }) orelse break;
            switch (ev) {
                .key => |k| if (options.quit_on_ctrl_c and k.isCtrl('c')) break :main,
                .focus => |v| {
                    focused = v;
                    redraw = true;
                    if (v) backend.invalidate();
                },
                else => {},
            }
            switch (backend.event(model, ev)) {
                .quit => break :main,
                .redraw => redraw = true,
                .ignore => {},
            }
        }
    }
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

test "explicit color preferences take priority over terminal hints" {
    try std.testing.expect(Capabilities.chooseMode(true, "truecolor", "xterm-256color", true) == .mono);
    try std.testing.expect(Capabilities.chooseMode(false, "TRuECOLOR", "xterm-256color", false) == .rgb);
    try std.testing.expect(Capabilities.chooseMode(false, "", "xterm-256color", false) == .indexed);
    try std.testing.expect(Capabilities.chooseMode(false, "", "dumb", false) == .mono);
    try std.testing.expect(Capabilities.chooseMode(false, "", "xterm-256color", true) == .rgb);
    try std.testing.expect(Capabilities.truthy("ON") and !Capabilities.truthy("false") and !Capabilities.truthy("0"));
}

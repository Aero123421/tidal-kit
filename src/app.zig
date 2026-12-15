//! Optional cross-platform event loop. The model owns all state.
const std = @import("std");
const runtime = @import("runtime.zig");
const terminal = @import("terminal.zig");
const render = @import("renderer.zig");
const pictures_api = @import("image.zig");
pub const Action = enum { ignore, redraw, quit };
pub const Options = struct {
    terminal: terminal.Options = .{ .focus = true },
    /// Run model.onWake() on the UI thread for coalesced worker signals,
    /// even while unfocused. The app borrows this waker until run returns.
    waker: ?*@import("waker.zig") = null,
    /// Override NO_COLOR and terminal environment hints.
    mode: ?render.Mode = null,
    /// Zero for event-driven rendering only. Capped at 240.
    fps: u16 = 0,
    /// Coalesce redraws, including input-triggered ones. Zero keeps input
    /// redraws immediate. Resize and focus transitions bypass this limit.
    /// Event dispatch and quit keys never wait for a frame.
    max_redraw_fps: u16 = 0,
    /// Set false for applications that need to receive Ctrl+C as a key.
    quit_on_ctrl_c: bool = true,
    /// Ask for focus reports and deliver keys, mouse and paste only while
    /// the terminal is focused. Blur cancels an in-flight gesture. Forward
    /// the focus event to controls so they can discard their own previews.
    /// Worker wakes and the built-in Ctrl+C exit stay available. With no
    /// focus reports the initial, focused state is retained.
    focused_input: bool = false,
    /// When true, draw only on input or resize. By default honor the environment.
    reduced_motion: ?bool = null,

    pub fn terminalOptions(self: Options) terminal.Options {
        var options = self.terminal;
        if (self.focused_input) options.focus = true;
        return options;
    }
};
pub const Frame = struct {
    seconds: f64,
    focused: bool,
    last: render.Stats,
    reduced_motion: bool = false,
    mode: render.Mode = .rgb,
    /// Borrowed for the current draw callback only. Use image() to paint.
    pictures: ?*@import("image_queue.zig").Queue = null,
    /// Borrowed during draw only. Use requestFrame().
    requested_fps: ?*u16 = null,

    /// Request a single continuation from this draw. Call again while a
    /// transition is active. Normal input and resize can paint sooner.
    pub fn requestFrame(frame: Frame, fps: u16) bool {
        const pending = frame.requested_fps orelse return false;
        if (fps == 0 or fps > 240 or frame.reduced_motion or !frame.focused) return false;
        pending.* = @max(pending.*, fps);
        return true;
    }

    /// Current display extent and recommended raster size, including cell
    /// fallback. Returns null only for an empty view. No I/O or allocation.
    pub fn measureImage(frame: Frame, c: @import("core.zig").Canvas) ?pictures_api.Metrics {
        return @import("image_queue.zig").measure(frame.pictures, c, frame.mode == .mono);
    }

    /// Device pixels for an embedded picture, or null on a cell-only host.
    /// Unreported terminal metrics use an 8 by 16 cell. A picture may still
    /// fall back to cells if covered or over budget.
    pub fn pixelSize(frame: Frame, c: @import("core.zig").Canvas) ?@import("image_queue.zig").Size {
        const m = frame.measureImage(c) orelse return null;
        return if (m.kind == .cells) null else .{ .w = m.w, .h = m.h };
    }

    /// Get an integer pixel size per terminal cell, or null when the text
    /// will be used as-is. Measure the same view you pass to overlay().
    pub fn overlaySize(frame: Frame, c: @import("core.zig").Canvas) ?pictures_api.OverlaySize {
        const metrics = frame.measureImage(c) orelse return null;
        return metrics.overlaySize(c.w, c.h);
    }

    /// Paint text first. This optional RGB image replaces it only when
    /// the cells remain unchanged through presentation. Snapshots, mono
    /// output and overlapping dialogs keep the original readable cells.
    /// A true result means queued. The source can be reused immediately.
    pub fn overlay(frame: Frame, c: @import("core.zig").Canvas, im: pictures_api.Image, background: u32) bool {
        const q = frame.pictures orelse return false;
        const target = frame.overlaySize(c) orelse return false;
        if (target.w != im.w or target.h != im.h or background > 0xffffff) return false;
        return q.overCells(c, im, background);
    }

    /// Draw an RGB image into a view, respecting the current color mode.
    /// panes.run may upgrade the picture while keeping adjacent text native.
    /// The source may be reused immediately after this call.
    pub fn image(frame: Frame, c: @import("core.zig").Canvas, im: pictures_api.Image, options: pictures_api.Options) void {
        var opts = options;
        opts.monochrome = opts.monochrome or frame.mode == .mono;
        if (frame.pictures) |q| q.draw(c, im, opts) else im.drawTo(c, opts);
    }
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
                environment.has("NO_COLOR"),
                env("COLORTERM", &color),
                env("TERM", &term),
                environment.has("WT_SESSION"),
            ),
            .reduced_motion = truthy(env("TIDAL_REDUCED_MOTION", &motion)) or
                truthy(env("REDUCE_MOTION", &motion)),
            .ssh = environment.remote(),
            .multiplexer = environment.multiplexer(),
        };
    }

    const environment = @import("environment.zig");
    const env = environment.get;

    fn chooseMode(no_color: bool, colorterm: []const u8, term: []const u8, wt: bool) render.Mode {
        if (no_color or std.ascii.eqlIgnoreCase(term, "dumb")) return .mono;
        if (std.ascii.eqlIgnoreCase(colorterm, "truecolor") or
            std.ascii.eqlIgnoreCase(colorterm, "24bit") or
            std.ascii.endsWithIgnoreCase(term, "-direct") or wt) return .rgb;
        return if (std.ascii.endsWithIgnoreCase(term, "-256color")) .indexed else .rgb;
    }

    fn truthy(s: []const u8) bool {
        inline for (.{ "1", "true", "yes", "on" }) |v| if (std.ascii.eqlIgnoreCase(s, v)) return true;
        return false;
    }
};

/// model must be a pointer with event(Event) Action and draw(Canvas, Frame) void.
/// Optional animating() bool dynamically suspends continuous drawing.
/// For periodic data, define both tickIntervalMs() ?u32 and onTick(Frame) Action.
/// Return null to pause. The first tick runs before drawing, then at most
/// once per interval while focused, even with reduced motion or fps = 0.
/// Keep callbacks short. Send slow worker results to a bounded Mailbox.
pub fn run(allocator: std.mem.Allocator, model: anytype, options: Options) !void {
    try validateWaker(@TypeOf(model.*), options);
    const hints = Capabilities.detect();

    var tty: terminal.Terminal = undefined;
    try terminal.initManagedInto(&tty, options.terminalOptions(), options.quit_on_ctrl_c, null);
    defer tty.deinit();
    if (terminal.stopRequested(&tty)) return tty.restore();

    var r = try render.Renderer.init(allocator, 1, 1);
    defer r.deinit();
    r.setMode(options.mode orelse hints.mode);
    var backend = runtime.CellBackend{ .r = &r };
    try drive(&tty, model, options, hints, &backend);
    try tty.restore();
}

pub fn validateWaker(comptime Model: type, options: Options) !void {
    if (options.waker != null and !runtime.hasWakeHandler(Model)) return error.MissingWakeHandler;
}

// A transient out-of-range size from the host must not end an editor
// session. Keep the real model visible and interactive in the top left.
fn drawingSize(size: terminal.Size) terminal.Size {
    const Grid = @import("core.zig").Grid;
    const w = @max(1, size.w);
    const h = @max(1, size.h);
    if (w > Grid.max_axis or h > Grid.max_axis or w > Grid.max_cells / h)
        return .{ .w = @min(240, w), .h = @min(80, h) };
    return .{ .w = w, .h = h };
}

/// Common host loop for terminal backends. The caller owns tty and backend.
/// A backend may define nextFrameNs() u64 to suggest a minimum start-to-start
/// interval after each draw. Return zero to follow the configured frame rates.
pub fn drive(tty: *terminal.Terminal, model: anytype, options: Options, hints: Capabilities, backend: anytype) !void {
    try validateWaker(@TypeOf(model.*), options);
    terminal.outputCancellation(tty, options.quit_on_ctrl_c, null);
    defer terminal.outputCancellation(tty, false, null);
    var clock = try std.time.Timer.start();
    var loop = runtime.Loop.init(options, hints.mode, hints.reduced_motion);
    var previous: ?terminal.Size = null;
    var painted: terminal.Size = .{ .w = 0, .h = 0 };
    var events = runtime.InputBatch{};
    main: while (true) {
        if (terminal.stopRequested(tty)) break;
        const area = try terminal.viewport(tty);
        const size = drawingSize(area.size);
        // Physical resizes can map to the same bounded canvas.
        const changed = if (previous) |last| !std.meta.eql(last, area.size) else false;
        if (changed or area.invalidate) @import("input_boundary.zig").resized(tty);
        // A smaller logical canvas cannot overwrite old content outside it.
        // Inline full paints already erase only their own portion of the screen.
        if (tty.options.inline_rows == 0 and (previous == null or changed or area.invalidate) and
            (size.w < area.size.w or size.h < area.size.h))
        {
            terminal.frameWriter(tty).writeAll("\x1b[0m\x1b[2J\x1b[H") catch |err| {
                if (terminal.stopRequested(tty)) break;
                return err;
            };
        }
        previous = area.size;
        const resized = try backend.resize(size.w, size.h);
        if (area.invalidate or (changed and !resized)) backend.invalidate();
        if (resized or area.invalidate or changed) loop.refresh();
        if (options.waker) |waker| {
            if (try waker.take() and loop.wake(model) == .quit) break;
        }
        const now = clock.read();
        // A frame cap can defer ordinary redraws, but a held input event
        // must see the new layout before another control handles it.
        if (loop.update(model, now) or (events.held != null and !loop.finished)) {
            const stats = backend.draw(model, loop.drawingFrame(), tty) catch |err| {
                if (terminal.stopRequested(tty)) break;
                return err;
            };
            loop.painted(now, stats, runtime.suggestedInterval(backend));
            painted = area.size;
        }
        if (loop.finished) break;
        const delay = loop.delay(model, clock.read());
        events.reset();
        while (true) {
            const wait = if (events.count == 0) delay else 0;
            const ev = (events.next(tty, painted, wait, options.waker, &clock, &loop) catch |err| switch (err) {
                error.EndOfStream => break :main,
                else => {
                    const reason: anyerror = err;
                    if (reason == error.PasteInterrupted or reason == error.PasteResumed) {
                        if (@hasDecl(@TypeOf(model.*), "pasteRecovery")) {
                            model.pasteRecovery(reason == error.PasteInterrupted);
                            loop.redraw = true;
                            break;
                        }
                        break :main;
                    }
                    return err;
                },
            }) orelse break;
            if (loop.dispatch(model, backend, ev) == .quit) break :main;
            if (events.exhausted(clock.read())) break;
        }
    }
}

test "explicit color preferences take priority over terminal hints" {
    try std.testing.expect(Capabilities.chooseMode(true, "truecolor", "xterm-256color", true) == .mono);
    try std.testing.expect(Capabilities.chooseMode(false, "TRuECOLOR", "xterm-256color", false) == .rgb);
    try std.testing.expect(Capabilities.chooseMode(false, "", "xterm-256color", false) == .indexed);
    try std.testing.expect(Capabilities.chooseMode(false, "", "dumb", false) == .mono);
    try std.testing.expect(Capabilities.chooseMode(false, "truecolor", "DUMB", true) == .mono);
    try std.testing.expect(Capabilities.chooseMode(false, "24BIT", "tmux-256color", false) == .rgb);
    try std.testing.expect(Capabilities.chooseMode(false, "", "Screen-256Color", false) == .indexed);
    try std.testing.expect(Capabilities.chooseMode(false, "", "xterm-256color", true) == .rgb);
    try std.testing.expect(Capabilities.truthy("ON") and !Capabilities.truthy("false") and !Capabilities.truthy("0"));
}

test "only excessive terminal reports use a bounded interactive viewport" {
    const Size = terminal.Size;
    const expect = std.testing.expectEqual;
    try expect(Size{ .w = 1, .h = 1 }, drawingSize(.{ .w = 0, .h = 0 }));
    try expect(Size{ .w = 8192, .h = 128 }, drawingSize(.{ .w = 8192, .h = 128 }));
    try expect(Size{ .w = 240, .h = 80 }, drawingSize(.{ .w = 8192, .h = 129 }));
    try expect(Size{ .w = 240, .h = 3 }, drawingSize(.{ .w = 65535, .h = 3 }));
    try expect(Size{ .w = 10, .h = 80 }, drawingSize(.{ .w = 10, .h = 8193 }));
}

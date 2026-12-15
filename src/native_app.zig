//! Pull interface to the same scheduler as app.run. A host handles events
//! between calls. No foreign callbacks or retained pointers into host memory.
const std = @import("std");
const terminal = @import("terminal.zig");
const runtime = @import("runtime.zig");
const app = @import("app.zig");
const input = @import("input.zig");
const Waker = @import("waker.zig");
const Renderer = @import("renderer.zig").Renderer;
const panes = @import("panes.zig");
const Queue = @import("image_queue.zig").Queue;

pub const Step = union(enum) { done, event: input.Event, tick, wake, draw: terminal.Size };

pub const Session = struct {
    tty: terminal.Terminal,
    clock: std.time.Timer,
    loop: runtime.Loop,
    tick_ms: u32,
    tick_pending: bool = false,
    frame_start: u64 = 0,
    // A host can pass a surface already painted to a different terminal.
    repaint: bool = true,
    // Keep only the last native surface's routing counters alive.
    input_surface: ?*@import("ffi.zig").SurfaceLifetime = null,
    size: terminal.Size = .{ .w = 0, .h = 0 },
    phase: enum { update, ticks, paint, presenting, poll } = .update,
    events: runtime.InputBatch = .{},
    // Native extensions allocate this only for hosts that opt into graphics.
    pictures: ?*panes.Output = null,
    /// Extra precision for the most recent foreign event. The regular
    /// six-word ABI always uses cell coordinates.
    mouse_pixel: ?input.Mouse.Pixel = null,

    pub fn init(mouse: bool, tick_ms: u32) !Session {
        return initOptions(.{ .focus = true, .mouse = mouse }, tick_ms);
    }

    pub fn initOptions(options: terminal.Options, tick_ms: u32) !Session {
        return initManaged(.{ .terminal = options }, tick_ms, null);
    }

    pub fn initManaged(options: app.Options, tick_ms: u32, cancel: ?*Waker) !Session {
        var session: Session = undefined;
        try session.initManagedInto(options, tick_ms, cancel);
        return session;
    }

    /// The native caller already owns a slot for the whole session.
    pub fn initManagedInto(self: *Session, options: app.Options, tick_ms: u32, cancel: ?*Waker) !void {
        self.* = .{
            .tty = undefined,
            .clock = try std.time.Timer.start(),
            .loop = runtime.Loop.init(options, .rgb, app.Capabilities.detect().reduced_motion),
            .tick_ms = tick_ms,
        };
        try terminal.initManagedInto(&self.tty, options.terminalOptions(), options.quit_on_ctrl_c, cancel);
    }

    pub fn tickIntervalMs(self: *const Session) ?u32 {
        return if (self.tick_ms == 0) null else self.tick_ms;
    }

    pub fn onTick(self: *Session, _: app.Frame) app.Action {
        self.tick_pending = true;
        return .ignore;
    }

    pub fn invalidate(self: *Session) void {
        self.repaint = true;
    }

    pub fn next(self: *Session, redraw: bool) !Step {
        return self.nextWithWaker(redraw, null);
    }

    pub fn nextWithWaker(self: *Session, redraw: bool, waker: ?*Waker) !Step {
        return (try self.poll(redraw, waker, null)).?;
    }

    /// Like nextWithWaker, but let an embedding host service its own event loop
    /// or check for cancellation. Incomplete input stays in the terminal parser.
    pub fn poll(self: *Session, redraw: bool, waker: ?*Waker, timeout_ms: ?u32) !?Step {
        if (terminal.stopRequested(&self.tty)) return .done;
        if (redraw) self.loop.redraw = true;
        const deadline = if (timeout_ms) |ms| self.clock.read() +| @as(u64, ms) * std.time.ns_per_ms else null;
        var polled = false;
        while (true) switch (self.phase) {
            .update => {
                const area = try terminal.viewport(&self.tty);
                // A suspended job can be cancelled before resuming.
                if (terminal.stopRequested(&self.tty)) return .done;
                const w = @max(1, area.size.w);
                const h = @max(1, area.size.h);
                if (area.invalidate or w != self.size.w or h != self.size.h) {
                    if (self.size.w != 0) @import("input_boundary.zig").resized(&self.tty);
                    self.invalidate();
                    self.loop.refresh();
                }
                self.size = .{ .w = w, .h = h };
                self.events.reset();
                self.phase = .ticks;
                if (waker) |signal| if (try signal.take()) return .wake;
            },
            .ticks => {
                self.phase = .paint;
                if (self.loop.update(self, self.clock.read())) self.loop.redraw = true;
                if (self.tick_pending) {
                    self.tick_pending = false;
                    return .tick;
                }
            },
            .paint => {
                // As in app.run, held input must see the new layout.
                const now = self.clock.read();
                if (self.loop.redrawDue(now) or self.events.held != null) {
                    self.phase = .presenting;
                    self.frame_start = now;
                    return .{ .draw = self.size };
                }
                self.phase = .poll;
            },
            .presenting => return error.MissingFrame,
            .poll => {
                const now = self.clock.read();
                if (self.events.exhausted(now)) {
                    self.phase = .update;
                    continue;
                }
                var wait = if (self.events.count == 0) self.loop.delay(self, now) else 0;
                if (deadline) |end| {
                    // Try input at least once even for timeout 0. After a wait
                    // check resize, wake, tick and draw before reporting idle.
                    if (polled and now >= end) {
                        self.phase = .update;
                        return null;
                    }
                    wait = @min(wait, terminal.pollDelay(now, end));
                    polled = true;
                }
                const event = (self.events.next(&self.tty, self.size, wait, waker, &self.clock, &self.loop) catch |err| switch (err) {
                    error.EndOfStream => return .done,
                    else => return err,
                }) orelse {
                    self.phase = .update;
                    continue;
                };
                if (terminal.stopRequested(&self.tty)) return .done;
                switch (self.loop.receive(self, event)) {
                    .quit => return .done,
                    .skip => continue,
                    .deliver => return .{ .event = event },
                }
            },
        };
    }

    pub fn drawing(self: *const Session, r: *const Renderer) bool {
        return self.phase == .presenting and self.size.w == r.grid.w and self.size.h == r.grid.h;
    }

    pub fn present(self: *Session, r: *Renderer) !void {
        return self.presentWithImages(r, null);
    }

    pub fn presentWithImages(self: *Session, r: *Renderer, queue: ?*Queue) !void {
        if (!self.drawing(r)) return error.InvalidFrame;
        if (self.repaint) r.invalidate();
        const stats = if (self.pictures) |out|
            try out.present(r, queue, terminal.frameWriter(&self.tty))
        else
            try terminal.present(&self.tty, r);
        self.repaint = false;
        self.loop.painted(self.frame_start, stats, 0);
        self.phase = .poll;
    }
};

/// Return an index plus one, or fill many with zero-based indices and return
/// their count. Both modes use zero for cancellation.
pub fn choose(session: *Session, allocator: std.mem.Allocator, packed_labels: []const u8, mode: @import("renderer.zig").Mode, cancel: ?*Waker, many: ?[]u32) !u32 {
    if (terminal.stopRequested(&session.tty)) return 0;
    const Picker = @import("picker.zig").Picker;
    const MultiPicker = @import("multi_picker.zig");
    const count = std.mem.count(u8, packed_labels, "\x00");
    if (count == 0 or count > 16384 or packed_labels[packed_labels.len - 1] != 0 or
        !std.unicode.utf8ValidateSlice(packed_labels)) return error.InvalidLabels;
    if (many) |out| if (out.len < count) return error.InsufficientStorage;

    const labels = try allocator.alloc([]const u8, count);
    defer allocator.free(labels);
    var it = std.mem.splitScalar(u8, packed_labels, 0);
    for (labels) |*label| label.* = it.next().?;
    const indices = try allocator.alloc(usize, count);
    defer allocator.free(indices);
    var scratch: Picker.LineBuffer = undefined;
    var picker = try Picker.initLinePrompt(labels, indices, &scratch);
    const bits = try allocator.alloc(u8, if (many != null) MultiPicker.bytesFor(count) else 0);
    defer allocator.free(bits);
    var multi: ?MultiPicker = if (many != null) try MultiPicker.fromPicker(picker, bits) else null;
    if (multi) |*m| {
        m.tab_hint = true;
        m.review_enabled = true;
    }
    var r = try Renderer.init(allocator, 1, 1);
    defer r.deinit();
    r.setMode(mode);

    terminal.outputCancellation(&session.tty, session.loop.quit_on_ctrl_c, cancel);
    defer terminal.outputCancellation(&session.tty, session.loop.quit_on_ctrl_c, null);
    var redraw = false;
    while (true) {
        const step = try session.nextWithWaker(redraw, cancel);
        redraw = false;
        switch (step) {
            .done, .wake => return 0,
            .tick => {},
            .event => |e| if (multi) |*m| switch (m.handle(e)) {
                .confirmed => {
                    var it_checked = m.checked();
                    for (many.?[0..m.total]) |*index| index.* = @intCast(it_checked.next().?);
                    return @intCast(m.total);
                },
                .cancelled => return 0,
                .changed, .rejected => redraw = true,
                .ignored => {},
            } else switch (picker.handle(e)) {
                .chosen => |index| return @intCast(index + 1),
                .cancelled => return 0,
                .changed, .rejected => redraw = true,
                .ignored => {},
            },
            .draw => |size| {
                try r.resize(size.w, size.h);
                r.grid.window_focused = session.loop.frame.focused;
                if (multi) |*m| m.draw(r.canvas(), .{}) else picker.drawPrompt(r.canvas(), .{});
                try session.present(&r);
            },
        }
    }
}

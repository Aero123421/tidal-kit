//! Drive an app with events, terminal bytes and a manual clock. No TTY,
//! environment reads, sleeping, or global state. The model stays caller-owned.
const std = @import("std");
const app = @import("app.zig");
const input = @import("input.zig");
const input_boundary = @import("input_boundary.zig");
const Grid = @import("core.zig").Grid;
const render = @import("renderer.zig");
const runtime = @import("runtime.zig");
const snapshot = @import("snapshot.zig");

/// Ratio of relative luminance from 1 (identical) to 21 (black on
/// white). Indexed mode uses the renderer's standard xterm mapping.
/// Monochrome leaves both colors to the terminal, so returns null.
pub const contrastRatio = @import("color.zig").contrastRatio;

test "contrast uses emitted colors, respects palette collisions and defers to monochrome" {
    const t = std.testing;
    try t.expectEqual(21, contrastRatio(0xffffff, 0, .rgb).?);
    try t.expectEqual(1, contrastRatio(0x111111, 0x121212, .indexed).?);
    try t.expect(contrastRatio(0x111111, 0x121212, .rgb).? > 1);
    try t.expect(contrastRatio(0, 0xffffff, .mono) == null);
}

/// Defaults to RGB and motion enabled regardless of the host environment.
pub fn init(allocator: std.mem.Allocator, model: anytype, width: usize, height: usize, options: app.Options) !Screen(@TypeOf(model)) {
    try app.validateWaker(@TypeOf(model.*), options);
    const loop = runtime.Loop.init(options, .rgb, false);
    const rows = options.terminal.inline_rows;
    if (rows > Grid.max_axis or height > Grid.max_axis) return error.InvalidSize;
    if (rows != 0 and options.terminal.mouse) return error.InlineMouseUnsupported;
    var renderer = try render.Renderer.init(allocator, width, if (rows == 0) height else @min(rows, height));
    renderer.setMode(loop.frame.mode);
    return .{
        .model = model,
        .renderer = renderer,
        .loop = loop,
        .inline_rows = rows,
        .physical_height = height,
        .boundary = .{ .inline_input = rows != 0 },
    };
}

pub fn Screen(comptime ModelPtr: type) type {
    return struct {
        const Self = @This();
        model: ModelPtr,
        renderer: render.Renderer,
        loop: runtime.Loop,
        parser: input.Parser = .{},
        boundary: input_boundary.Boundary = .{},
        inline_rows: u16,
        physical_height: usize,
        now: u64 = 0,

        pub fn deinit(self: *Self) void {
            self.renderer.deinit();
            self.* = undefined;
        }

        pub fn finished(self: *const Self) bool {
            return self.loop.finished;
        }

        /// Deliver one worker signal. This harness never polls a real waker.
        pub fn wake(self: *Self) app.Action {
            return self.loop.wake(self.model);
        }

        pub fn dispatch(self: *Self, ev: input.Event) app.Action {
            // Inline prompts have no reliable window-relative origin.
            if (self.inline_rows != 0 and ev == .mouse)
                return if (self.finished()) .quit else .ignore;
            input_boundary.routing(self, ev, .host);
            if (ev == .focus and ev.focus != self.loop.frame.focused)
                input_boundary.retire(self, true, self.loop.foreground != null);
            return self.loop.dispatch(self.model, runtime.CellBackend{ .r = &self.renderer }, ev);
        }

        pub fn press(self: *Self, code: input.Code) app.Action {
            return self.dispatch(.{ .key = .{ .code = code } });
        }

        /// Feed a fragment of the terminal byte stream. UTF-8, escape and
        /// paste sequences can span calls. No clock or drawing is advanced.
        pub fn feed(self: *Self, bytes: []const u8) void {
            self.boundary.beginRead();
            for (bytes) |b| {
                if (self.finished()) return;
                self.boundary.byte(b);
                if (self.parser.feed(b)) |ev| {
                    if (self.boundary.deliver(ev) and self.dispatch(ev) == .quit) return;
                }
                while (self.parser.drain()) |ev| {
                    if (self.boundary.deliver(ev) and self.dispatch(ev) == .quit) return;
                }
            }
        }

        /// Expire an incomplete sequence (for example a standalone Escape).
        /// Step and resize never expire input. Paste has no idle deadline.
        pub fn timeout(self: *Self) void {
            if (self.finished()) return;
            if (self.parser.timeout()) |ev| _ = self.dispatch(ev);
        }

        /// Send a left press followed by a release at zero-based coordinates.
        pub fn click(self: *Self, x: usize, y: usize) void {
            for ([_]input.MouseKind{ .press, .release }) |kind| {
                if (self.dispatch(.{ .mouse = .{ .x = x, .y = y, .kind = kind, .button = .left } }) == .quit) return;
            }
        }

        /// Click the center of a view.UI control or hints.Controller action.
        /// Draw first and after any requested redraw, including a resize.
        pub fn clickId(self: *Self, view: anytype, id: anytype) error{ ScreenFinished, FramePending, ControlUnavailable }!void {
            if (self.finished()) return error.ScreenFinished;
            if (self.loop.redraw) return error.FramePending;
            const rect = view.bounds(id) orelse return error.ControlUnavailable;
            self.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
        }

        /// Deliver bracketed paste as bytes, never as keyboard shortcuts.
        pub fn paste(self: *Self, bytes: []const u8) void {
            if (self.dispatch(.paste_begin) == .quit) return;
            for (bytes) |b| if (self.dispatch(.{ .paste_byte = b }) == .quit) return;
            _ = self.dispatch(.paste_end);
        }

        pub fn resize(self: *Self, width: usize, height: usize) !void {
            if (height > Grid.max_axis) return error.InvalidSize;
            const backend = runtime.CellBackend{ .r = &self.renderer };
            const h = if (self.inline_rows == 0) height else @min(height, self.inline_rows);
            const changed = try backend.resize(width, h);
            if (changed or (self.inline_rows != 0 and self.physical_height != height)) {
                // Even a change below the reserved rows can move the prompt.
                if (!changed) backend.invalidate();
                input_boundary.resized(self);
                self.loop.refresh();
            }
            self.physical_height = height;
        }

        /// Run one turn. null means no draw. A draw with bytes == 0 means
        /// the renderer found no changes. Large jumps skip missed ticks.
        pub fn step(self: *Self, elapsed_ms: u32) ?render.Stats {
            return self.stepTo(elapsed_ms, std.io.null_writer) catch unreachable;
        }

        /// Like step, but write the actual terminal diff. A failed write
        /// requests a full repaint on the next turn. Time and events stay
        /// consumed. Terminal setup and teardown are outside the harness.
        pub fn stepTo(self: *Self, elapsed_ms: u32, writer: anytype) !?render.Stats {
            self.now +|= @as(u64, elapsed_ms) * std.time.ns_per_ms;
            if (!self.loop.update(self.model, self.now)) return null;
            runtime.paint(self.model, &self.renderer, self.loop.drawingFrame());
            input_boundary.painted(self, &self.renderer.grid);
            input_boundary.finishResize(self);
            errdefer self.loop.redraw = true;
            const stats = if (self.inline_rows != 0)
                try self.renderer.presentInline(writer)
            else
                try self.renderer.present(writer);
            self.loop.painted(self.now, stats, 0);
            return stats;
        }

        /// Absolute text input anchor from the last draw, if any.
        pub fn textCursor(self: *const Self) ?Grid.TextCursor {
            return self.renderer.grid.text_cursor;
        }

        /// Export in the active renderer mode without consuming the next
        /// terminal diff. Monochrome assumes white on black.
        pub fn writeSvg(self: *const Self, writer: anytype) !void {
            try snapshot.writeSvgMode(&self.renderer.grid, writer, self.renderer.mode);
        }

        /// Plain text of the current grid. Free with the supplied allocator.
        pub fn text(self: *const Self, allocator: std.mem.Allocator) ![]u8 {
            const grid = &self.renderer.grid;
            const bytes = try allocator.alloc(u8, snapshot.length(grid));
            var out = std.io.fixedBufferStream(bytes);
            snapshot.write(grid, out.writer()) catch unreachable;
            return bytes;
        }

        pub fn expectText(self: *const Self, expected: []const u8) !void {
            const allocator = self.renderer.grid.allocator;
            const bytes = try self.text(allocator);
            defer allocator.free(bytes);
            try std.testing.expectEqualStrings(expected, bytes);
        }

        pub fn expectContains(self: *const Self, needle: []const u8) !void {
            const allocator = self.renderer.grid.allocator;
            const bytes = try self.text(allocator);
            defer allocator.free(bytes);
            if (std.mem.indexOf(u8, bytes, needle) == null) {
                std.debug.print("Missing '{s}' in screen:\n{s}\n", .{ needle, bytes });
                return error.TestExpectedEqual;
            }
        }
    };
}

const Probe = struct {
    count: u32 = 0,
    period: ?u32 = 50,
    action: app.Action = .redraw,
    keys: usize = 0,
    pasted: usize = 0,
    last: app.Frame = undefined,
    pub fn tickIntervalMs(self: *Probe) ?u32 {
        return self.period;
    }
    pub fn onTick(self: *Probe, _: app.Frame) app.Action {
        self.count += 1;
        return self.action;
    }
    pub fn event(self: *Probe, ev: input.Event) app.Action {
        switch (ev) {
            .key => self.keys += 1,
            .paste_byte => self.pasted += 1,
            else => return .ignore,
        }
        return .redraw;
    }
    pub fn draw(self: *Probe, c: @import("core.zig").Canvas, frame: app.Frame) void {
        self.last = frame;
        c.clear(.{});
        _ = c.print(0, 0, "海{d}", .{self.count}, .{});
    }
};

test "manual clock: data ticks outlive reduced motion, coalesce, pause, and quit" {
    const t = std.testing;
    var model = Probe{};
    var s = try init(t.allocator, &model, 5, 1, .{ .fps = 60, .reduced_motion = true, .max_redraw_fps = 10 });
    defer s.deinit();
    const first = s.step(0).?;
    try s.expectText("海1  ");
    try t.expect(first.bytes > 0 and model.last.reduced_motion);
    try t.expectEqual(50, s.loop.delay(&model, 0));
    try t.expect(s.step(49) == null and model.count == 1);
    try t.expect(s.step(1) == null and model.count == 2);
    try t.expect(s.step(50).?.bytes > 0 and model.count == 3);
    try t.expectEqual(first, model.last.last);
    try t.expect(s.step(5000) != null and model.count == 4);
    model.period = null;
    try t.expect(s.step(1000) == null and model.count == 4);
    model.period = 0;
    model.action = .ignore;
    try t.expect(s.step(0) == null and model.count == 5);
    try t.expect(s.step(0) == null and model.count == 5);
    model.action = .quit;
    try t.expect(s.step(1) == null and s.finished());
    try t.expect(s.press(.enter) == .quit and s.step(1000) == null and model.keys == 0);
}

test "manual clock: paste, focus, diff, resize failure and Ctrl+C follow the host" {
    const t = std.testing;
    var model = Probe{};
    var s = try init(t.allocator, &model, 8, 2, .{ .mode = .mono });
    defer s.deinit();
    _ = s.step(0);
    s.paste("海\x03");
    try t.expect(model.keys == 0 and model.pasted == 4);
    try t.expect(s.step(0).?.bytes == 0 and model.last.mode == .mono);
    _ = s.dispatch(.{ .focus = false });
    try t.expect(s.step(1000).?.bytes == 0 and model.count == 1 and !model.last.focused);
    try t.expect(s.step(1000) == null);
    _ = s.dispatch(.{ .focus = true });
    try t.expect(s.step(0).?.glyphs > 5 and model.count == 2);
    try t.expectError(error.InvalidSize, s.resize(0, 1));
    try s.expectContains("海2");
    try s.resize(3, 1);
    try t.expect(s.step(0).?.bytes != 0);
    try s.expectText("海2");
    const ctrl_c = input.Event{ .key = .{ .code = .char, .cp = 'c', .mods = .{ .ctrl = true } } };
    try t.expect(s.dispatch(ctrl_c) == .quit and model.keys == 0);
    var other = try init(t.allocator, &model, 4, 1, .{ .quit_on_ctrl_c = false });
    defer other.deinit();
    try t.expect(other.dispatch(ctrl_c) == .redraw and model.keys == 1);
}

test "feed replays split UTF-8 and drains false paste terminators" {
    const t = std.testing;
    const Model = struct {
        events: [32]input.Event = undefined,
        count: usize = 0,
        pub fn event(self: *@This(), ev: input.Event) app.Action {
            self.events[self.count] = ev;
            self.count += 1;
            return .redraw;
        }
        pub fn draw(_: *@This(), c: @import("core.zig").Canvas, _: app.Frame) void {
            c.setTextCursor(5, 1);
        }
    };
    var model: Model = .{};
    var s = try init(t.allocator, &model, 8, 2, .{});
    defer s.deinit();
    const wire = "海\x1b[A\x1b[200~\x1b[20X\x03\x1b[201~\x1b";
    for (wire) |b| s.feed(&.{b});
    try t.expectEqual(@as(usize, 10), model.count);
    try t.expectEqual(@as(u21, '海'), model.events[0].key.cp);
    try t.expectEqual(input.Code.up, model.events[1].key.code);
    try t.expect(model.events[2] == .paste_begin and model.events[9] == .paste_end);
    for ("\x1b[20X\x03", 3..) |b, i| try t.expectEqual(b, model.events[i].paste_byte);
    _ = s.step(10_000);
    try t.expectEqual(Grid.TextCursor{ .x = 5, .y = 1 }, s.textCursor().?);
    try t.expectEqual(@as(usize, 10), model.count);
    s.timeout();
    try t.expectEqual(input.Code.escape, model.events[10].key.code);
    s.click(1, 0);
    try t.expectEqual(input.MouseKind.press, model.events[11].mouse.kind);
    try t.expectEqual(input.MouseKind.release, model.events[12].mouse.kind);
    s.feed("\xe3x\x03tail");
    try t.expectEqual(@as(u21, 0xfffd), model.events[13].key.cp);
    try t.expectEqual(@as(u21, 'x'), model.events[14].key.cp);
    try t.expect(s.finished() and model.count == 15);
}

test "inline screens ignore window mouse reports, even after a physical resize" {
    const t = std.testing;
    const Model = struct {
        count: u32 = 0,
        pub fn event(self: *@This(), _: input.Event) app.Action {
            self.count += 1;
            return .redraw;
        }
        pub fn draw(_: *@This(), _: @import("core.zig").Canvas, _: app.Frame) void {}
    };
    var model = Model{};
    var screen = try init(t.allocator, &model, 12, 20, .{ .terminal = .{ .inline_rows = 2 } });
    defer screen.deinit();
    for ([_]usize{ 20, 18, 1, 2 }, 1..) |h, i| {
        screen.feed("\x1b[<0;2;1");
        try screen.resize(12, h);
        _ = screen.step(0);
        screen.click(1, 0);
        screen.feed("M");
        try t.expect(screen.step(0) == null);
        screen.feed("\x1b[<0;2;1m\r");
        try t.expectEqual(i, model.count);
    }
}

test "failed capture retries a complete paint, inline presentation handles resize and idle" {
    const t = std.testing;
    var model = Probe{ .period = null };
    var s = try init(t.allocator, &model, 9, 20, .{ .terminal = .{ .inline_rows = 2 } });
    defer s.deinit();
    var buffer: [1]u8 = undefined;
    var short = std.io.fixedBufferStream(&buffer);
    try t.expectError(error.NoSpaceLeft, s.stepTo(0, short.writer()));
    var bytes = std.ArrayList(u8).init(t.allocator);
    defer bytes.deinit();
    const first = (try s.stepTo(0, bytes.writer())).?;
    try t.expectEqual(first.bytes, bytes.items.len);
    try t.expect(std.mem.startsWith(u8, bytes.items, "\r\x1b[0m\x1b[J"));
    try t.expectEqual(@as(usize, 2), s.renderer.grid.h);
    try t.expect(s.textCursor() == null);
    const initial = try t.allocator.dupe(u8, bytes.items);
    defer t.allocator.free(initial);
    bytes.clearRetainingCapacity();
    try t.expect(try s.stepTo(20, bytes.writer()) == null);
    s.feed("\x1b[200~");
    s.timeout();
    s.feed("\x03\x1b[201~");
    try t.expectEqual(@as(usize, 1), model.pasted);
    try t.expectEqual(@as(usize, 0), (try s.stepTo(0, bytes.writer())).?.bytes);
    try t.expectEqual(@as(usize, 0), bytes.items.len);
    try s.resize(9, 8);
    _ = try s.stepTo(0, bytes.writer());
    try t.expectEqualStrings(initial, bytes.items);
    bytes.clearRetainingCapacity();
    try s.writeSvg(bytes.writer());
    try t.expect(std.mem.indexOf(u8, bytes.items, "海") != null);
    try t.expect(s.step(0) == null);
    try s.resize(9, 1);
    try s.expectText(" " ** 9);
    _ = s.step(0);
    try s.expectContains("海");
    try t.expectError(error.InlineMouseUnsupported, init(t.allocator, &model, 5, 5, .{ .terminal = .{ .inline_rows = 2, .mouse = true } }));
}

test "manual wake while unfocused neither advances time nor reads the OS waker" {
    const Model = struct {
        wakes: usize = 0,
        ticks: usize = 0,

        pub fn onWake(self: *@This()) app.Action {
            self.wakes += 1;
            return if (self.wakes == 2) .quit else .redraw;
        }

        pub fn tickIntervalMs(_: *@This()) ?u32 {
            return 10;
        }

        pub fn onTick(self: *@This(), _: app.Frame) app.Action {
            self.ticks += 1;
            return .ignore;
        }

        pub fn event(_: *@This(), _: input.Event) app.Action {
            return .ignore;
        }

        pub fn draw(self: *@This(), c: @import("core.zig").Canvas, _: app.Frame) void {
            c.clear(.{});
            _ = c.print(0, 0, "{d} updates", .{self.wakes}, .{});
        }
    };
    const t = std.testing;
    var waker = try @import("waker.zig").init();
    defer waker.deinit();
    var model = Model{};
    var screen = try init(t.allocator, &model, 16, 2, .{ .waker = &waker, .reduced_motion = true });
    defer screen.deinit();
    screen.feed("\x1b[O");
    try waker.notify();
    _ = screen.step(0);
    try screen.expectContains("0 updates");
    try t.expect(screen.step(5000) == null);
    try t.expect(screen.wake() == .redraw);
    _ = screen.step(0);
    try screen.expectContains("1 updates");
    try t.expect(try waker.take());
    try t.expectEqual(@as(usize, 0), model.ticks);
    try t.expect(screen.wake() == .quit);
    try t.expect(screen.wake() == .quit);
    try t.expect(screen.finished());
    try t.expectEqual(@as(usize, 2), model.wakes);
    var other = Probe{};
    try t.expectError(error.MissingWakeHandler, init(t.allocator, &other, 5, 1, .{ .waker = &waker }));
}

test "an existing method of the same name is not registered as a wake handler" {
    const Other = struct {
        pub fn onWake(_: *@This(), _: u8) void {}
    };
    var other = Other{};
    var screen = try init(std.testing.allocator, &other, 3, 1, .{});
    defer screen.deinit();
    try std.testing.expectEqual(app.Action.ignore, screen.wake());
}

test "clickId follows resize and modal routing without dispatching to unavailable controls" {
    const t = std.testing;
    const V = @import("view.zig").UI(enum { open, cancel, disabled });
    const Form = struct {
        view: V = .{},
        modal: bool = false,
        events: usize = 0,
        pub fn event(self: *@This(), ev: input.Event) app.Action {
            self.events += 1;
            const r = self.view.handle(self, ev);
            if (r.activated == .open) self.modal = true;
            if (r.activated == .cancel) self.modal = false;
            return r.action;
        }
        pub fn draw(self: *@This(), c: @import("core.zig").Canvas, _: app.Frame) void {
            self.view.drawModal(self, c, V.row(.{ .stack_below = 20 }, &.{
                V.button(.disabled, "Off").disabled(true),
                V.button(.open, "Open"),
            }), if (self.modal) .{
                .title = "Dialog",
                .width = 10,
                .height = 3,
                .body = V.button(.cancel, "Cancel"),
            } else null);
        }
    };
    var model = Form{};
    var screen = try init(t.allocator, &model, 30, 6, .{});
    defer screen.deinit();
    try t.expectError(error.FramePending, screen.clickId(&model.view, .open));
    _ = screen.step(0);
    try t.expectError(error.ControlUnavailable, screen.clickId(&model.view, .disabled));
    try t.expectError(error.ControlUnavailable, screen.clickId(&model.view, .cancel));
    try t.expect(model.events == 0);
    try screen.clickId(&model.view, .open);
    try t.expect(model.modal and model.events == 2);
    _ = screen.step(0);
    try t.expectError(error.ControlUnavailable, screen.clickId(&model.view, .open));
    try screen.clickId(&model.view, .cancel);
    try t.expect(!model.modal and model.events == 4);
    _ = screen.step(0);
    try screen.resize(16, 4);
    try t.expectError(error.FramePending, screen.clickId(&model.view, .open));
    _ = screen.step(0);
    try screen.clickId(&model.view, .open);
    try t.expect(model.modal and model.events == 6);
}

test "SVG captures the effective mode without consuming a pending diff" {
    const t = std.testing;
    var model = Probe{};
    var screen = try init(t.allocator, &model, 5, 1, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    const grid = &screen.renderer.grid;
    grid.canvas().put(3, 0, 'X', .{ .fg = 0x123456, .bg = 0xabcdef });
    const cell = grid.cells[3];
    const dirty = grid.dirty[0];
    const rows = grid.rows;
    var buf: [1024]u8 = undefined;
    var short = std.io.fixedBufferStream(buf[0..1]);
    try t.expectError(error.NoSpaceLeft, screen.writeSvg(short.writer()));
    var stream = std.io.fixedBufferStream(&buf);
    try screen.writeSvg(stream.writer());
    const svg = stream.getWritten();
    try t.expect(std.mem.indexOf(u8, svg, ">X</text>") != null);
    try t.expect(std.mem.indexOf(u8, svg, "#123456") == null);
    try t.expect(std.mem.indexOf(u8, svg, "#abcdef") == null);
    try t.expectEqualDeep(cell, grid.cells[3]);
    try t.expectEqual(dirty, grid.dirty[0]);
    try t.expectEqual(rows, grid.rows);
    try t.expect((try screen.renderer.present(std.io.null_writer)).bytes > 0);
}

const FrameProbe = struct {
    hz: u16 = 60,
    draws: u16 = 0,
    requested: bool = false,
    pub fn draw(m: *FrameProbe, _: @import("core.zig").Canvas, frame: app.Frame) void {
        m.draws += 1;
        std.debug.assert(!frame.requestFrame(0) and !frame.requestFrame(241));
        m.requested = frame.requestFrame(m.hz);
        if (m.requested) _ = frame.requestFrame(1);
    }
    pub fn event(_: *FrameProbe, _: input.Event) app.Action {
        return .redraw;
    }
    pub fn animating(_: *const FrameProbe) bool {
        return false;
    }
};

test "frame continuation is one-shot, fastest wins and an earlier input replaces it" {
    const t = std.testing;
    var m = FrameProbe{};
    var s = try init(t.allocator, &m, 5, 1, .{ .fps = 240 });
    defer s.deinit();
    try t.expect(s.step(0) != null and m.requested);
    try t.expectEqual(16_666_667, s.loop.requested_due.?);
    try t.expect(s.step(16) == null);
    m.hz = 0;
    try t.expect(s.step(1) != null and !m.requested);
    try t.expect(s.step(1000) == null);
    m.hz = 50;
    _ = s.press(.right);
    try t.expect(s.step(0) != null);
    try t.expect(s.step(5) == null);
    m.hz = 0;
    _ = s.press(.escape);
    try t.expect(s.step(0) != null);
    try t.expect(s.step(15) == null);
    try t.expectEqual(4, m.draws);
}

test "redraw limit yields to actual focus and layout changes, then restarts" {
    const t = std.testing;
    var m = FrameProbe{ .hz = 0 };
    var s = try init(t.allocator, &m, 5, 4, .{ .max_redraw_fps = 1, .terminal = .{ .inline_rows = 2 } });
    defer s.deinit();
    try t.expect(s.step(0) != null);
    _ = s.press(.right);
    try s.resize(5, 4);
    try t.expect(s.step(50) == null);
    try s.resize(5, 3);
    try t.expect(s.step(0) != null);
    try s.resize(6, 3);
    try t.expect(s.step(0) != null);
    _ = s.dispatch(.{ .focus = false });
    try t.expect(s.step(0) != null);
    _ = s.dispatch(.{ .focus = true });
    try t.expect(s.step(0) != null);
    _ = s.dispatch(.{ .focus = true });
    try t.expect(s.step(999) == null);
    try t.expect(s.step(1) != null);
    try t.expect(s.step(1000) == null);
}

test "frame continuation respects the redraw limit, blur and reduced motion" {
    const t = std.testing;
    var m = FrameProbe{ .hz = 240 };
    var s = try init(t.allocator, &m, 5, 1, .{ .max_redraw_fps = 10 });
    defer s.deinit();
    _ = s.step(0);
    try t.expect(s.step(99) == null);
    try t.expect(s.step(1) != null and m.requested);
    _ = s.dispatch(.{ .focus = false });
    try t.expect(s.step(100) != null and !m.requested);
    try t.expect(s.step(500) == null);
    _ = s.dispatch(.{ .focus = true });
    try t.expect(s.step(0) != null and m.requested);
    var r = try init(t.allocator, &m, 5, 1, .{ .reduced_motion = true });
    defer r.deinit();
    try t.expect(r.step(0) != null and !m.requested);
    try t.expect(r.step(1000) == null);
    _ = r.press(.enter);
    try t.expect(r.step(0) != null and !m.requested);
}

test "manual clock wakes a tween only until it settles" {
    const Transition = @import("motion.zig").Transition;
    const Model = struct {
        offset: Transition,
        pub fn draw(m: *@This(), c: @import("core.zig").Canvas, frame: app.Frame) void {
            const state = m.offset.sample(frame.seconds, frame.reduced_motion) catch unreachable;
            c.clear(.{});
            c.put(@intFromFloat(@round(state.value)), 0, 'o', .{});
            if (state.active) _ = frame.requestFrame(20);
        }
    };
    const t = std.testing;
    var m = Model{ .offset = try Transition.init(0) };
    try m.offset.retarget(0, 4, 0.1, .ease_in_out);
    var s = try init(t.allocator, &m, 5, 1, .{});
    defer s.deinit();
    _ = s.step(0);
    try s.expectText("o    ");
    _ = s.step(50);
    try s.expectText("  o  ");
    _ = s.step(50);
    try s.expectText("    o");
    try t.expect(s.step(5000) == null);
}

test "focused input checks every event, including paste and pointer tails" {
    const t = std.testing;
    const Trace = struct {
        changes: usize = 0,
        count: usize = 0,
        wakes: usize = 0,
        bytes: usize = 0,

        pub fn event(self: *@This(), ev: input.Event) app.Action {
            if (ev == .focus) {
                self.changes += 1;
            } else {
                self.count += 1;
                if (ev == .paste_byte) self.bytes += 1;
            }
            return .ignore;
        }
        pub fn draw(_: *@This(), _: @import("core.zig").Canvas, _: app.Frame) void {}
        pub fn onWake(self: *@This()) app.Action {
            self.wakes += 1;
            return .redraw;
        }
    };
    var m = Trace{};
    const options = app.Options{
        .terminal = .{ .mouse = true },
        .focused_input = true,
        .quit_on_ctrl_c = false,
    };
    try t.expect(options.terminalOptions().mouse and options.terminalOptions().focus);
    var s = try init(t.allocator, &m, 30, 6, options);
    defer s.deinit();
    _ = s.step(0);
    // A terminal can send both focus reports before the next draw.
    s.feed("\x1b[O\t\r\x03\x1b[<0;1;1M\x1b[200~x\x1b[201~\x1b[I\x1b[<0;1;1mX");
    try t.expect(m.count == 1 and m.changes == 2 and m.bytes == 0 and !s.finished());

    // In manually interleaved input even the tail of a gesture started
    // before blur is stale. A worker can still deliver results.
    _ = s.dispatch(.paste_begin);
    _ = s.dispatch(.{ .paste_byte = 'A' });
    _ = s.dispatch(.{ .focus = false });
    try t.expect(s.wake() == .redraw and m.wakes == 1);
    _ = s.dispatch(.{ .focus = true });
    _ = s.dispatch(.{ .paste_byte = 'B' });
    _ = s.dispatch(.paste_end);
    try t.expect(m.count == 3 and m.bytes == 1);
    // A focus sequence inside an actual VT paste is ordinary payload.
    s.feed("\x1b[200~\x1b[O\x1b[201~\x03");
    try t.expect(m.count == 9 and m.bytes == 4 and m.changes == 4);

    for ([_]input.MouseButton{ .left, .middle, .right }) |button| {
        const mouse = struct {
            fn send(screen: anytype, b: input.MouseButton, kind: input.MouseKind) void {
                _ = screen.dispatch(.{ .mouse = .{ .x = 0, .y = 0, .button = b, .kind = kind } });
            }
        }.send;
        m.count = 0;
        mouse(&s, button, .press);
        _ = s.dispatch(.{ .focus = false });
        _ = s.dispatch(.{ .focus = true });
        mouse(&s, button, .move);
        mouse(&s, button, .release);
        mouse(&s, .none, .release);
        try t.expectEqual(1, m.count);
        mouse(&s, button, .press);
        mouse(&s, .none, .move);
        mouse(&s, button, .release);
        try t.expectEqual(3, m.count);
        mouse(&s, button, .press);
        try s.resize(32, 7);
        mouse(&s, button, .move);
        mouse(&s, .none, .release);
        mouse(&s, button, .release);
        mouse(&s, .wheel_down, .press);
        try t.expectEqual(7, m.count);
    }
}

test "focused input keeps built-in interruption and raw hosts retain their original stream" {
    const t = std.testing;
    for ([_]bool{ false, true }) |guarded| {
        var m = Probe{};
        var s = try init(t.allocator, &m, 30, 6, .{ .focused_input = guarded });
        defer s.deinit();
        s.feed("\x1b[OX\x1b[200~A\x1b[201~\x03");
        try t.expect(s.finished() and m.keys == @intFromBool(!guarded) and m.pasted == m.keys);
    }
}

test "a report cannot start on one screen and press a different target" {
    const t = std.testing;
    const Trace = struct {
        mouse: usize = 0,
        keys: usize = 0,
        paste: usize = 0,
        target: u64 = 1,
        owner: u64 = 1,

        pub fn event(self: *@This(), ev: input.Event) app.Action {
            switch (ev) {
                .mouse => self.mouse += 1,
                .key => self.keys += 1,
                .paste_byte => self.paste += 1,
                else => {},
            }
            return .redraw;
        }
        pub fn draw(self: *@This(), c: @import("core.zig").Canvas, _: app.Frame) void {
            c.grid.input_targets = .{ .pointer = self.target, .owner = self.owner };
        }
    };
    var trace: Trace = .{};
    var s = try init(t.allocator, &trace, 80, 24, .{});
    defer s.deinit();
    _ = s.step(0);
    const down = "\x1b[<0;2;1M";
    const drag = "\x1b[<32;3;1M";
    const up = "\x1b[<0;3;1m";
    for (1..down.len) |i| {
        trace.mouse = 0;
        s.feed(down[0..i]);
        try s.resize(40, 5);
        _ = s.step(0);
        s.feed(down[i..]);
        s.feed(drag ++ up);
        try t.expectEqual(0, trace.mouse);
        s.feed(down ++ up);
        try t.expectEqual(2, trace.mouse);
        try s.resize(80, 24);
        _ = s.step(0);
    }

    s.feed(down[0..1]);
    _ = s.dispatch(.{ .focus = false });
    _ = s.dispatch(.{ .focus = true });
    s.feed(down[1..]);
    s.feed(up);
    try t.expectEqual(2, trace.mouse);

    // Moving a target at constant size retires a split report too.
    s.feed(down[0..5]);
    trace.target += 1;
    _ = s.step(0);
    s.feed(down[5..]);
    s.feed(up);
    try t.expectEqual(2, trace.mouse);
    s.feed(down ++ up[0..5]);
    try s.resize(24, 6);
    s.feed(up[5..]);
    try t.expectEqual(4, trace.mouse); // Finish a valid earlier drag.

    // A split paste belongs to the same editor across a pure resize.
    s.feed("\x1b[20");
    try s.resize(40, 7);
    _ = s.step(0);
    s.feed("0~abc\x1b[201~");
    try t.expectEqual(3, trace.paste);
    s.feed("\x1b[20");
    trace.owner += 1;
    _ = s.step(0);
    s.feed("0~def\x1b[201~\r");
    try t.expectEqual(3, trace.paste);
    try t.expectEqual(0, trace.keys);
    s.feed("\r");
    try t.expectEqual(1, trace.keys);
}

test "split clicks discard only adjacent plain submits, including a later unmarked release" {
    const t = std.testing;
    const Trace = struct {
        keys: usize = 0,
        pointer: usize = 0,
        pub fn event(self: *@This(), ev: input.Event) app.Action {
            switch (ev) {
                .key => self.keys += 1,
                .mouse => self.pointer += 1,
                else => {},
            }
            return .redraw;
        }
        pub fn draw(_: *@This(), _: @import("core.zig").Canvas, _: app.Frame) void {}
    };
    const down = "\x1b[<0;3;2M";
    const drag = "\x1b[<32;3;2M";
    const release = "\x1b[<0;3;2m";
    for ([_]bool{ false, true }) |focused| {
        var model: Trace = .{};
        var s = try init(t.allocator, &model, 80, 24, .{ .focused_input = focused });
        defer s.deinit();
        _ = s.step(0);
        for (1..down.len) |split| {
            model = .{};
            s.feed(down[0..split]);
            try s.resize(40, 6);
            _ = s.step(0);
            const tail = down ++ "\r\n";
            s.feed(tail[split..]);
            s.feed(drag ++ "\r");
            s.feed("\x1b[<3;3;2m\r\n");
            try t.expectEqual(0, model.keys);
            try t.expectEqual(0, model.pointer);
            s.feed("\r");
            try t.expectEqual(1, model.keys);

            s.feed(down[0..split]);
            try s.resize(80, 24);
            _ = s.step(0);
            const with_text = down ++ "\x1b[13;5u" ++ release ++ "x\r";
            s.feed(with_text[split..]);
            try t.expectEqual(4, model.keys);
            s.feed(down ++ release ++ "\r");
            try t.expectEqual(5, model.keys);
            try t.expectEqual(2, model.pointer);
        }
    }
}

test "focus transitions retire stale paste openers and adjacent submits at every byte boundary" {
    const t = std.testing;
    const paste = "\x1b[200~apple\x1b[201~";
    for ([_]bool{ true, false }) |guarded| {
        for ([_]bool{ true, false }) |started_focused| {
            for (1..paste.len) |split| {
                var model = Probe{};
                var s = try init(t.allocator, &model, 5, 1, .{ .focused_input = guarded });
                defer s.deinit();
                _ = s.step(0);
                if (!started_focused) _ = s.dispatch(.{ .focus = false });
                s.feed(paste[0..split]);
                const received = model.pasted;
                if (started_focused) _ = s.dispatch(.{ .focus = false });
                _ = s.dispatch(.{ .focus = true });
                _ = s.step(0);
                s.feed((paste ++ "\r\n")[split..]);
                try t.expectEqual(if (guarded) received else 5, model.pasted);
                try t.expectEqual(@as(usize, if (guarded) 0 else 2), model.keys);
                s.feed("\r");
                try t.expectEqual(@as(usize, if (guarded) 1 else 3), model.keys);
                const before = model.pasted;
                s.feed(paste ++ "\r");
                try t.expectEqual(before + 5, model.pasted);
                try t.expectEqual(@as(usize, if (guarded) 2 else 4), model.keys);
            }
        }
    }
}

//! Pick an initial terminal presentation path, with optional live switching. Both paths use the
//! same event loop, model, VT parser, clock, focus and cleanup guarantees.
const std = @import("std");
const app = @import("app.zig");
const terminal = @import("terminal.zig");
const raster = @import("raster.zig");
const presenter = @import("presenter.zig");
const render = @import("renderer.zig");
const input = @import("input.zig");
const Size = terminal.Size;

pub const Mode = enum { auto, cells, kitty };
pub const Options = struct {
    mode: Mode = .auto,
    app: app.Options = .{ .terminal = .{ .mouse = true, .focus = true } },
    /// Max raster dimensions, 1..4096 on each axis. Fits the tty's aspect ratio.
    limit: Size = .{ .w = 960, .h = 640 },
    /// Can be lower than app.fps for bandwidth-constrained terminals.
    max_pixel_fps: u16 = 20,
    /// Send only changed tiles at native pixel resolution. Enlarged images
    /// use one placement to avoid interpolation seams between tiles.
    tiled: bool = true,
    /// Reuse the render scratch buffer for lossless Kitty tile compression.
    compress: bool = false,
    /// Soft output budget for animations. Zero disables adaptive scheduling.
    bytes_per_second: u32 = 0,
    /// Opt in to a case-insensitive ASCII key to switch views while running.
    /// Only active when the initial presentation mode is Kitty.
    toggle_key: ?u8 = null,
};
pub const Pointer = struct { x: f32, y: f32, mouse: input.Mouse };
pub const Frame = struct {
    clock: app.Frame,
    cells: Size,
    /// Discarded at the next resize. Contents are undefined on entry.
    scratch: []u8,
};

/// A reusable pair of RGB24 buffers. No steady-state allocation. Growth
/// succeeds before freeing old storage. Access through surface() and scratch().
pub const Buffers = struct {
    bytes: []u8 = &.{},
    w: usize = 0,
    h: usize = 0,
    pub fn deinit(self: *Buffers, a: std.mem.Allocator) void {
        if (self.bytes.len > 0) a.free(self.bytes);
        self.* = .{};
    }
    pub fn resize(self: *Buffers, a: std.mem.Allocator, w: usize, h: usize) !bool {
        if (w == 0 or h == 0 or w > 4096 or h > 4096 or w * h > 8 * 1024 * 1024) return error.InvalidSize;
        if (w == self.w and h == self.h) return false;
        if (self.bytes.len < w * h * 6) {
            const data = try a.alloc(u8, w * h * 6);
            self.deinit(a);
            self.bytes = data;
        }
        self.w = w;
        self.h = h;
        @memset(self.bytes[0 .. w * h * 3], 0);
        return true;
    }
    pub fn surface(self: Buffers) raster.Surface {
        return raster.Surface.init(self.w, self.h, self.bytes[0 .. self.w * self.h * 3]) catch unreachable;
    }
    pub fn scratch(self: Buffers) []u8 {
        const n = self.w * self.h * 3;
        return self.bytes[n .. 2 * n];
    }
};

fn valid(limit: Size) bool {
    return limit.w > 0 and limit.h > 0 and limit.w <= 4096 and limit.h <= 4096 and limit.w * limit.h <= 8 * 1024 * 1024;
}
fn fit(px: Size, cap: Size) Size {
    if (px.w <= cap.w and px.h <= cap.h) return px;
    if (cap.w * px.h <= cap.h * px.w) return .{ .w = cap.w, .h = @max(1, (px.h * cap.w + px.w / 2) / px.w) };
    return .{ .w = @max(1, (px.w * cap.h + px.h / 2) / px.h), .h = cap.h };
}
fn f(v: usize) f32 {
    return @floatFromInt(v);
}
const PixelBackend = struct {
    a: std.mem.Allocator,
    limit: Size,
    tiles: bool,
    compress: bool,
    budget: u32,
    delay: u64 = 0,
    toggle_key: ?u8,
    cells: ?render.Renderer = null,
    switching: bool = false,
    grid: Size = .{ .w = 0, .h = 0 },
    buffers: Buffers = .{},
    p: presenter.Presenter = .{},
    pub fn nextFrameNs(self: *PixelBackend) u64 {
        return self.delay;
    }
    pub fn resize(self: *PixelBackend, w: usize, h: usize) !bool {
        if (w > 8192 or h > 8192 or w * h > 1048576) return error.InvalidSize;
        if (self.cells) |*r| {
            if (w == r.grid.w and h == r.grid.h) return false;
            try r.resize(w, h);
            self.grid = .{ .w = w, .h = h };
            return true;
        }
        const actual = presenter.pixelSize(w, h);
        const px = fit(actual orelse Size{ .w = w * 9, .h = h * 18 }, self.limit);
        // When the terminal enlarges a raster, Kitty filters each placement
        // independently. Tile edges then sample the transparent border. A
        // DPI change can require retiling even if both grid and raster sizes
        // stay the same (the raster has reached its resolution cap).
        const tiled = self.tiles and actual != null and std.meta.eql(actual.?, px);
        const changed = try self.buffers.resize(self.a, px.w, px.h);
        const retile = self.p.tiled != tiled;
        self.p.tiled = tiled;
        defer self.grid = .{ .w = w, .h = h };
        return changed or retile or self.grid.w != w or self.grid.h != h;
    }
    pub fn invalidate(self: *PixelBackend) void {
        if (self.cells) |*r| r.invalidate() else self.p.invalidate();
    }
    pub fn event(self: *PixelBackend, model: anytype, ev: input.Event) app.Action {
        if (self.toggle_key) |ch| {
            if (ev == .key and ev.key.code == .char and !ev.key.mods.ctrl and !ev.key.mods.alt and
                ev.key.cp < 128 and std.ascii.toLower(@intCast(ev.key.cp)) == std.ascii.toLower(ch))
            {
                self.switching = !self.switching;
                return .redraw;
            }
        }
        if (ev == .mouse and self.switching) return .ignore;
        if (self.cells != null) return model.event(ev);
        if (@hasDecl(@TypeOf(model.*), "pointer") and ev == .mouse) {
            const m = ev.mouse;
            return model.pointer(.{ .mouse = m, .x = (f(m.x) + 0.5) * f(self.buffers.w) / f(self.grid.w), .y = (f(m.y) + 0.5) * f(self.buffers.h) / f(self.grid.h) });
        }
        return model.event(ev);
    }
    pub fn draw(self: *PixelBackend, model: anytype, frame: app.Frame, tty: *terminal.Terminal) !render.Stats {
        self.delay = 0;
        if (self.switching) {
            self.switching = false;
            if (self.cells) |*r| {
                r.deinit();
                self.cells = null;
                _ = try self.resize(self.grid.w, self.grid.h);
                try terminal.frameWriter(tty).writeAll("\x1b[0m\x1b[2J\x1b[H");
                self.p.invalidate();
            } else {
                try self.p.close(terminal.frameWriter(tty));
                self.cells = try render.Renderer.init(self.a, self.grid.w, self.grid.h);
                self.cells.?.setMode(frame.mode);
            }
            if (@hasDecl(@TypeOf(model.*), "modeChanged"))
                model.modeChanged(if (self.cells == null) Mode.kitty else Mode.cells);
        }
        if (self.cells) |*r| {
            @import("runtime.zig").paint(model, r, frame);
            @import("input_boundary.zig").painted(tty, &r.grid);
            return r.present(terminal.frameWriter(tty));
        }
        const surface = self.buffers.surface();
        try model.drawPixels(surface.canvas(), Frame{ .clock = frame, .cells = self.grid, .scratch = self.buffers.scratch() });
        var out = std.io.BufferedWriter(32768, @TypeOf(terminal.frameWriter(tty))){ .unbuffered_writer = terminal.frameWriter(tty) };
        errdefer self.p.interrupted();
        if (self.compress)
            try self.p.presentCompressed(out.writer(), surface.image(), self.grid.w, self.grid.h, self.buffers.scratch())
        else
            try self.p.present(out.writer(), surface.image(), self.grid.w, self.grid.h);
        try out.flush();
        self.delay = pacing(self.p.last.bytes, self.budget);
        return .{ .bytes = self.p.last.bytes };
    }
};
/// Uses model.draw() in cell mode, model.drawPixels(canvas,frame) !void in
/// pixel mode. Optional model.pointer(Pointer) receives mapped mouse events.
pub fn run(a: std.mem.Allocator, model: anytype, options: Options) !void {
    if (options.mode == .cells or (options.mode == .auto and (options.app.terminal.inline_rows != 0 or !presenter.autoKitty() or options.app.mode == .mono))) return app.run(a, model, options.app);
    if (options.app.terminal.inline_rows != 0) return error.InlinePixelsUnsupported;
    if (options.toggle_key) |ch| if (ch < 32 or ch >= 127) return error.InvalidToggleKey;
    if (!valid(options.limit)) return error.InvalidSize;
    const hints = app.Capabilities.detect();
    var opt = options.app;
    opt.fps = @min(opt.fps, options.max_pixel_fps);
    if (options.max_pixel_fps != 0)
        opt.max_redraw_fps = if (opt.max_redraw_fps == 0) options.max_pixel_fps else @min(options.max_pixel_fps, opt.max_redraw_fps);
    var tty: terminal.Terminal = undefined;
    try terminal.initManagedInto(&tty, opt.terminalOptions(), opt.quit_on_ctrl_c, null);
    defer tty.deinit();
    if (terminal.stopRequested(&tty)) return tty.restore();
    var backend = PixelBackend{ .a = a, .limit = options.limit, .tiles = options.tiled, .compress = options.compress, .budget = options.bytes_per_second, .toggle_key = options.toggle_key };
    defer if (backend.cells) |*r| r.deinit();
    defer backend.buffers.deinit(a);
    const outcome = app.drive(&tty, model, opt, hints, &backend);
    terminal.beginCleanup(&tty);
    const closed = backend.p.close(terminal.frameWriter(&tty));
    try outcome;
    closed catch |err| if (err != error.WouldBlock) return err;
    try tty.restore();
}
test "aspect-preserving fit, capacity reuse and transactional failure" {
    const t = std.testing;
    try t.expectEqual(Size{ .w = 960, .h = 540 }, fit(.{ .w = 1920, .h = 1080 }, .{ .w = 960, .h = 640 }));
    try t.expectEqual(Size{ .w = 1, .h = 640 }, fit(.{ .w = 1, .h = 60000 }, .{ .w = 960, .h = 640 }));
    var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = 1 });
    var b = Buffers{};
    defer b.deinit(fa.allocator());
    try t.expect(try b.resize(fa.allocator(), 120, 48));
    try t.expect(try b.resize(fa.allocator(), 64, 32));
    try t.expectError(error.OutOfMemory, b.resize(fa.allocator(), 1280, 720));
    try t.expectError(error.InvalidSize, b.resize(fa.allocator(), 0, 0));
    try t.expectEqual(64 * 32 * 3, b.scratch().len);
    try t.expectEqual(64, b.surface().w);
    try t.expectEqual(0, b.surface().image().pixel(20, 20));
}

fn pacing(bytes: usize, budget: u32) u64 {
    if (budget == 0 or bytes == 0) return 0;
    const n: u64 = @min(bytes, @as(usize, budget));
    return n * std.time.ns_per_s / budget;
}
test "soft output budget ignores idle frames and caps the wait" {
    try std.testing.expectEqual(@as(u64, 0), pacing(0, 20000));
    try std.testing.expectEqual(@as(u64, 0), pacing(4096, 0));
    try std.testing.expectEqual(@as(u64, 50 * std.time.ns_per_ms), pacing(50000, 1000000));
    try std.testing.expectEqual(@as(u64, std.time.ns_per_s), pacing(50000, 1));
}

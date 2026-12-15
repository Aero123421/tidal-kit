//! Mix ordinary terminal widgets and RGB pictures in one draw callback.
//! Use frame.image() with both ui.run() and panes.run(). Only the latter
//! can publish high-resolution placements. Headless screens stay in cells.
const std = @import("std");
const app = @import("app.zig");
const runtime = @import("runtime.zig");
const terminal = @import("terminal.zig");
const render = @import("renderer.zig");
const presenter = @import("presenter.zig");
const images = @import("image_queue.zig");
const input = @import("input.zig");

pub const Protocol = enum(u32) { cells, auto, kitty, sixel };
pub const Options = struct {
    protocol: Protocol = .auto,
    /// Exact width and height of one character in pixels, 1..256. Supply
    /// only for SIXEL and update on font changes. Null uses the host size.
    sixel_cell: ?terminal.Size = null,
    app: app.Options = .{},
};

pub fn validCell(cell: terminal.Size) bool {
    return cell.w > 0 and cell.w <= 256 and cell.h > 0 and cell.h <= 256;
}

/// The host size can include window borders. A manual measurement takes
/// precedence and must describe just the area occupied by the grid.
pub fn extent(r: *const render.Renderer, manual: ?terminal.Size) ?images.Size {
    if (manual) |cell| {
        if (!validCell(cell)) return null;
        const w = r.grid.w * cell.w;
        const h = r.grid.h * cell.h;
        return if (w <= 65535 and h <= 65535) .{ .w = w, .h = h } else null;
    }
    const s = presenter.pixelSize(r.grid.w, r.grid.h) orelse return null;
    return .{ .w = s.w, .h = s.h };
}

/// Inline output cannot use absolute positions. A controlling TTY can differ
/// from stdout, which is the only endpoint tested by the automatic policy.
pub fn enabled(protocol: Protocol, options: terminal.Options, mode: render.Mode) !bool {
    if (protocol == .cells) return false;
    if (options.inline_rows != 0 or options.controlling_tty or !options.alt_screen) {
        if (protocol == .kitty or protocol == .sixel) return error.UnsupportedImageSession;
        return false;
    }
    if (mode == .mono) return false;
    return protocol != .auto or presenter.autoKitty();
}

pub fn begin(q: *images.Queue, r: *render.Renderer) void {
    q.begin(&r.grid, extent(r, null));
}

const sync_begin = "\x1b[?2026h";
const sync_end = "\x1b[?2026l";

// Start synchronization lazily, so a completely unchanged frame emits no bytes.
// The cell diff and all modified placements commit as one terminal update.
fn Sync(comptime Writer: type) type {
    return struct {
        inner: Writer,
        bytes: usize = 0,

        pub fn writeAll(self: *@This(), data: []const u8) !void {
            if (data.len == 0) return;
            if (self.bytes == 0) {
                try self.inner.writeAll(sync_begin);
                self.bytes += sync_begin.len;
            }
            try self.inner.writeAll(data);
            self.bytes += data.len;
        }

        fn end(self: *@This()) !void {
            if (self.bytes == 0) return;
            try self.inner.writeAll(sync_end);
            self.bytes += sync_end.len;
        }
    };
}

/// Each slot owns a disjoint range of image IDs. No terminal-wide deletes.
/// One Output belongs to exactly one session, including across surface swaps.
pub const Output = struct {
    slots: [images.capacity]presenter.Presenter = @splat(.{}),
    sixel: @import("sixel_panes.zig") = .{},
    repair: bool = false,

    fn fail(self: *Output, r: *render.Renderer) void {
        self.repair = true;
        r.invalidate();
        // This wrapper owns the synchronized update. Only retire placements
        // whose commands could have reached the terminal. Unused presenters
        // must not emit their own sync end while a repair is in progress.
        for (&self.slots) |*p| if (p.active != null) p.interrupted();
    }

    fn recover(self: *Output, writer: anytype) !void {
        if (self.repair) {
            try writer.writeAll("\x1b\\" ++ sync_end);
            self.repair = false;
        }
    }

    pub fn close(self: *Output, writer: anytype) !void {
        defer self.sixel.deinit();
        try self.recover(writer);
        for (&self.slots) |*p| try p.close(writer);
    }

    pub fn present(self: *Output, r: *render.Renderer, batch: ?*images.Queue, writer: anytype) !render.Stats {
        if (batch) |q| if (q.exact) {
            errdefer self.fail(r);
            try self.recover(writer);
            for (&self.slots) |*p| if (p.active != null) {
                r.invalidate();
                try p.close(writer);
            };
            var sync = Sync(@TypeOf(writer)){ .inner = writer };
            var stats = try self.sixel.present(r, q, &sync);
            try sync.end();
            stats.bytes = sync.bytes;
            return stats;
        };
        self.sixel.retire(r);
        var placements: [images.capacity]?images.Placement = @splat(null);
        if (batch) |q| {
            for (&placements, 0..) |*slot, i| slot.* = q.takeVisible(&r.grid, i, r.mode != .mono);
            q.finish(&r.grid);
        }
        errdefer self.fail(r);
        try self.recover(writer);
        // A pure cell frame needs no Kitty synchronization, especially on
        // sessions which explicitly select monochrome.
        for (&self.slots, placements) |*p, place| {
            if (place != null or p.active != null) break;
        } else return r.present(writer);
        var sync = Sync(@TypeOf(writer)){ .inner = writer };
        for (&self.slots, placements) |*p, place| {
            if (place == null) try p.close(&sync) else if (r.full) p.invalidate();
        }
        var stats = try r.present(&sync);
        var moved = false;
        for (&self.slots, placements, 0..) |*p, place, i| {
            const layer = place orelse continue;
            const area = layer.area;
            p.synchronized = false;
            p.first_id = 0x54494400 + @as(u32, @intCast(i * presenter.max_tiles));
            p.origin_x = area.x;
            p.origin_y = area.y;
            // Only tile when every pixel edge has an exact terminal position.
            const q = batch.?;
            p.tiled = q.measured and q.screen.w % r.grid.w == 0 and q.screen.h % r.grid.h == 0 and
                layer.source.w == q.screen.w / r.grid.w * area.w and
                layer.source.h == q.screen.h / r.grid.h * area.h;
            try p.presentVisible(&sync, layer.source, area.w, area.h, layer.visible);
            moved = moved or p.last.sent > 0 or p.last.placed > 0;
        }
        // Image commands position the terminal cursor. Restore the insertion
        // point for input methods even if no text changed in this frame.
        if (moved) {
            if (r.grid.text_cursor) |cursor| {
                var buf: [32]u8 = undefined;
                try sync.writeAll(try std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ cursor.y + 1, cursor.x + 1 }));
                stats.moves += 1;
            }
        }
        try sync.end();
        stats.bytes = sync.bytes;
        return stats;
    }
};

const Backend = struct {
    cells: runtime.CellBackend,
    queue: images.Queue,
    output: Output = .{},
    exact: bool = false,
    manual: ?terminal.Size = null,

    pub fn resize(self: *Backend, w: usize, h: usize) !bool {
        return self.cells.resize(w, h);
    }

    pub fn invalidate(self: *Backend) void {
        self.cells.invalidate();
    }

    pub fn event(_: *Backend, model: anytype, ev: input.Event) app.Action {
        return model.event(ev);
    }

    pub fn draw(self: *Backend, model: anytype, frame: app.Frame, tty: *terminal.Terminal) !render.Stats {
        const r = self.cells.r;
        self.queue.begin(&r.grid, extent(r, self.manual));
        self.queue.exact = self.exact;
        var current = frame;
        current.pictures = &self.queue;
        runtime.paint(model, r, current);
        @import("input_boundary.zig").painted(tty, &r.grid);
        return self.output.present(r, &self.queue, terminal.frameWriter(tty));
    }
};

/// The same model and input contract as ui.run(). Use .cells to force a
/// portable rendering. Request .kitty or .sixel only on a known-compatible
/// terminal. SIXEL needs a measured, integral cell size from the host.
pub fn run(allocator: std.mem.Allocator, model: anytype, options: Options) !void {
    if (options.sixel_cell) |cell| {
        if (options.protocol != .sixel or !validCell(cell)) return error.InvalidSixelCell;
    }
    const hints = app.Capabilities.detect();
    const opt = options.app;
    const mode = opt.mode orelse hints.mode;
    if (!try enabled(options.protocol, opt.terminal, mode)) return app.run(allocator, model, opt);
    try app.validateWaker(@TypeOf(model.*), opt);
    var tty: terminal.Terminal = undefined;
    try terminal.initManagedInto(&tty, opt.terminalOptions(), opt.quit_on_ctrl_c, null);
    defer tty.deinit();
    if (terminal.stopRequested(&tty)) return tty.restore();
    var r = try render.Renderer.init(allocator, 1, 1);
    defer r.deinit();
    r.setMode(mode);
    var backend = Backend{
        .cells = .{ .r = &r },
        .queue = .{ .allocator = allocator },
        .exact = options.protocol == .sixel,
        .manual = options.sixel_cell,
    };
    defer backend.queue.deinit();
    const outcome = app.drive(&tty, model, opt, hints, &backend);
    terminal.beginCleanup(&tty);
    const closed = backend.output.close(terminal.frameWriter(&tty));
    try outcome;
    closed catch |err| if (err != error.WouldBlock) return err;
    try tty.restore();
}

const t = std.testing;
const core = @import("core.zig");
const image = @import("image.zig");

test "a pane, an editable text cursor and two dirty tiles share one terminal update" {
    var r = try render.Renderer.init(t.allocator, 36, 12);
    defer r.deinit();
    var q = images.Queue{ .allocator = t.allocator };
    defer q.deinit();
    var output: Output = .{};
    var wire = std.ArrayList(u8).init(t.allocator);
    defer wire.deinit();
    const c = r.canvas();
    const area = c.view(.{ .x = 2, .y = 1, .w = 30, .h = 8 });
    var pixels = [_]u8{0} ** (30 * 8 * 3);
    const im = try image.Image.init(30, 8, &pixels);
    const size_px = images.Size{ .w = 36, .h = 12 };
    c.setTextCursor(4, 10);
    for (0..3) |step| {
        wire.clearRetainingCapacity();
        if (step == 2) {
            pixels[0] = 0x77;
            pixels[pixels.len - 1] = 0x55;
        }
        q.begin(&r.grid, size_px);
        q.draw(area, im, .{ .fit = .stretch });
        _ = c.text(2, 10, "検索", .{});
        const stats = try output.present(&r, &q, wire.writer());
        try t.expectEqual(stats.bytes, wire.items.len);
        if (step == 1) {
            try t.expectEqual(0, stats.bytes);
        } else {
            try t.expect(std.mem.startsWith(u8, wire.items, sync_begin));
            try t.expect(std.mem.endsWith(u8, wire.items, "\x1b[11;5H" ++ sync_end));
            try t.expectEqual(@as(usize, if (step == 0) 6 else 2), std.mem.count(u8, wire.items, "_Ga=T"));
            try t.expectEqual(1, std.mem.count(u8, wire.items, sync_begin));
            try t.expectEqual(1, std.mem.count(u8, wire.items, sync_end));
            try t.expect(std.mem.indexOf(u8, wire.items, "\x1b[2;3H\x1b_Ga=T") != null);
        }
    }

    wire.clearRetainingCapacity();
    q.begin(&r.grid, size_px);
    q.draw(area, im, .{ .fit = .stretch });
    _ = area.text(8, 3, "Confirm?", .{});
    _ = try output.present(&r, &q, wire.writer());
    // The eight-cell label intersects two of the six tiles. Both are
    // cropped in-place. No RGB upload, no retired image IDs.
    try t.expectEqual(2, std.mem.count(u8, wire.items, "_Ga=d,d=i,"));
    try t.expectEqual(0, std.mem.count(u8, wire.items, "_Ga=d,d=I,"));
    try t.expectEqual(4, std.mem.count(u8, wire.items, "_Ga=p,"));
    try t.expect(std.mem.endsWith(u8, wire.items, "\x1b[11;5H" ++ sync_end));
    try t.expect(std.mem.indexOf(u8, wire.items, "Confirm?") != null);
    try t.expectEqual(0, std.mem.count(u8, wire.items, "_Ga=T"));
    wire.clearRetainingCapacity();
    q.begin(&r.grid, size_px);
    q.draw(area, im, .{ .fit = .stretch });
    _ = area.text(8, 3, "Confirm?", .{});
    _ = try output.present(&r, &q, wire.writer());
    try t.expectEqual(0, wire.items.len);
    q.begin(&r.grid, size_px);
    q.draw(area, im, .{ .fit = .stretch });
    _ = try output.present(&r, &q, wire.writer());
    try t.expectEqual(2, std.mem.count(u8, wire.items, "_Ga=p,"));
    try t.expectEqual(0, std.mem.count(u8, wire.items, "_Ga=T"));
    wire.clearRetainingCapacity();
    try output.close(wire.writer());
    try t.expectEqual(6, std.mem.count(u8, wire.items, "_Ga=d,d=I,"));
    wire.clearRetainingCapacity();
    try output.close(wire.writer());
    try t.expectEqual(0, wire.items.len);
}

test "failed graphic writes recover before the next synchronized update" {
    var r = try render.Renderer.init(t.allocator, 3, 2);
    defer r.deinit();
    var q = images.Queue{ .allocator = t.allocator };
    defer q.deinit();
    var output: Output = .{};
    const im = try image.Image.init(24, 32, &([_]u8{42} ** (24 * 32 * 3)));
    var short: [200]u8 = undefined;
    var stream = std.io.fixedBufferStream(&short);
    q.begin(&r.grid, null);
    q.draw(r.canvas(), im, .{});
    try t.expectError(error.NoSpaceLeft, output.present(&r, &q, stream.writer()));
    try t.expect(std.mem.indexOf(u8, stream.getWritten(), "_Ga=T") != null);
    var wire = std.ArrayList(u8).init(t.allocator);
    defer wire.deinit();
    q.begin(&r.grid, null);
    q.draw(r.canvas(), im, .{});
    _ = try output.present(&r, &q, wire.writer());
    try t.expect(std.mem.startsWith(u8, wire.items, "\x1b\\" ++ sync_end ++ sync_begin));
    try t.expectEqual(2, std.mem.count(u8, wire.items, sync_end));
    try t.expectEqual(1, std.mem.count(u8, wire.items, "_Ga=T"));
    try t.expectEqual(1, std.mem.count(u8, wire.items, "_Ga=d"));
    try output.close(wire.writer());
    try t.expectEqual(2, std.mem.count(u8, wire.items, "_Ga=d"));
}

test "headless and inline apps stay portable" {
    try t.expect(!try enabled(.auto, .{ .inline_rows = 1 }, .rgb));
    try t.expect(!try enabled(.auto, .{ .controlling_tty = true }, .rgb));
    try t.expectError(error.UnsupportedImageSession, enabled(.kitty, .{ .alt_screen = false }, .rgb));
    try t.expect(!try enabled(.kitty, .{}, .mono));
    var g = try core.Grid.init(t.allocator, 2, 1);
    defer g.deinit();
    const frame = app.Frame{ .mode = .mono, .seconds = 0, .last = .{}, .focused = true };
    frame.image(g.canvas(), try image.Image.init(2, 1, &.{ 0, 0, 0, 255, 255, 255 }), .{ .fit = .stretch });
    try t.expectEqual(' ', g.cells[0].cp);
    try t.expectEqual('@', g.cells[1].cp);
}

test "SIXEL reserves pixels only for compatible terminals and manual cells" {
    try t.expect(!try enabled(.sixel, .{}, .mono));
    try t.expect(try enabled(.sixel, .{}, .indexed));
    try t.expectError(error.UnsupportedImageSession, enabled(.sixel, .{ .inline_rows = 2 }, .rgb));
    try t.expectError(error.UnsupportedImageSession, enabled(.sixel, .{ .controlling_tty = true }, .rgb));
    var r = try render.Renderer.init(t.allocator, 256, 2);
    defer r.deinit();
    try t.expect(extent(&r, .{ .w = 0, .h = 1 }) == null);
    try t.expect(extent(&r, .{ .w = 1, .h = 257 }) == null);
    try t.expect(extent(&r, .{ .w = 256, .h = 12 }) == null);
    try t.expectEqual(images.Size{ .w = 65280, .h = 512 }, extent(&r, .{ .w = 255, .h = 256 }).?);
}

test "SIXEL repaints retired and covered panes but skips label changes" {
    var r = try render.Renderer.init(t.allocator, 16, 6);
    defer r.deinit();
    var q = images.Queue{ .allocator = t.allocator };
    defer q.deinit();
    var output: Output = .{};
    var wire = std.ArrayList(u8).init(t.allocator);
    defer wire.deinit();
    defer output.close(std.io.null_writer) catch unreachable;
    const c = r.canvas();
    const pane = c.view(.{ .x = 2, .y = 1, .w = 6, .h = 4 });
    c.setTextCursor(1, 5);
    var data = [_]u8{ 255, 10, 5 };
    const im = try image.Image.init(1, 1, &data);
    const Step = enum { start, idle, label, image_edit, invalidate, overlay, edit_overlay, remove_overlay, cells, restore, empty };
    const dcs = "\x1b[2;3H\x1bP7;1;0q\"1;1;36;48";
    for (std.enums.values(Step)) |step| {
        wire.clearRetainingCapacity();
        q.begin(&r.grid, extent(&r, .{ .w = 6, .h = 12 }));
        q.exact = step != .cells;
        if (step == .image_edit) data[0] = 0;
        if (step == .invalidate) r.invalidate();
        if (step != .empty and step != .cells) q.draw(pane, im, .{ .fit = .stretch });
        if (step == .overlay) _ = pane.text(1, 1, "YES?", .{});
        if (step == .edit_overlay) _ = pane.text(1, 1, "SAVE", .{});
        if (step == .label) _ = c.text(0, 5, "page two", .{});
        const stats = try output.present(&r, &q, wire.writer());
        try t.expectEqual(stats.bytes, wire.items.len);
        try t.expectEqual(0, std.mem.count(u8, wire.items, "\x1b_G"));
        switch (step) {
            .idle => try t.expectEqual(0, stats.bytes),
            .overlay => {
                try t.expectEqual(4, std.mem.count(u8, wire.items, "\x1bP"));
                try t.expect(r.repainted);
                try t.expect(std.mem.indexOf(u8, wire.items, "YES?") != null);
            },
            .label, .edit_overlay, .cells, .empty => {
                try t.expectEqual(0, std.mem.count(u8, wire.items, "\x1bP"));
                try t.expect(stats.bytes > 0);
                try t.expectEqual(step == .cells or step == .empty, r.repainted);
            },
            else => {
                try t.expectEqual(1, std.mem.count(u8, wire.items, dcs));
                try t.expect(std.mem.endsWith(u8, wire.items, "\x1b\\\x1b[6;2H" ++ sync_end));
            },
        }
    }
}

test "changing the overlay matte preserves cached SIXEL pixels" {
    var r = try render.Renderer.init(t.allocator, 4, 2);
    defer r.deinit();
    var q = images.Queue{ .allocator = t.allocator };
    defer q.deinit();
    var output: Output = .{};
    defer output.close(std.io.null_writer) catch unreachable;
    var wire = std.ArrayList(u8).init(t.allocator);
    defer wire.deinit();
    const pane = r.canvas().view(.{ .w = 4, .h = 1 });
    const im = try image.Image.init(24, 12, &([_]u8{123} ** (24 * 12 * 3)));
    for ([_]u32{ 0, 0xffffff }) |bg| {
        wire.clearRetainingCapacity();
        q.begin(&r.grid, extent(&r, .{ .w = 6, .h = 12 }));
        q.exact = true;
        _ = pane.text(0, 0, "SAVE", .{});
        try t.expect(q.overCells(pane, im, bg));
        _ = try output.present(&r, &q, wire.writer());
        if (bg == 0) {
            try t.expectEqual(1, std.mem.count(u8, wire.items, "\x1bP"));
        } else try t.expectEqual(0, wire.items.len);
    }
}

test "a truncated SIXEL packet closes before a full retry" {
    var r = try render.Renderer.init(t.allocator, 8, 4);
    defer r.deinit();
    var q = images.Queue{ .allocator = t.allocator };
    defer q.deinit();
    var output: Output = .{};
    defer output.close(std.io.null_writer) catch unreachable;
    const pane = r.canvas().view(.{ .w = 8, .h = 3 });
    const im = try image.Image.init(1, 1, &.{ 52, 221, 160 });
    const size = extent(&r, .{ .w = 8, .h = 16 });
    var bytes: [1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&bytes);
    q.begin(&r.grid, size);
    q.exact = true;
    q.draw(pane, im, .{});
    _ = try output.present(&r, &q, stream.writer());
    const cut = std.mem.indexOf(u8, stream.getWritten(), "\x1bP").? + 20;
    r.invalidate();
    var short = std.io.fixedBufferStream(bytes[0..cut]);
    q.begin(&r.grid, size);
    q.exact = true;
    q.draw(pane, im, .{});
    try t.expectError(error.NoSpaceLeft, output.present(&r, &q, short.writer()));
    try t.expect(r.full);
    stream.reset();
    q.begin(&r.grid, size);
    q.exact = true;
    q.draw(pane, im, .{});
    _ = try output.present(&r, &q, stream.writer());
    try t.expect(std.mem.startsWith(u8, stream.getWritten(), "\x1b\\" ++ sync_end ++ sync_begin));
    try t.expectEqual(1, std.mem.count(u8, stream.getWritten(), "\x1bP"));
}

test "SIXEL workspace exhaustion falls back to cells and can retry" {
    var r = try render.Renderer.init(t.allocator, 8, 4);
    defer r.deinit();
    var q = images.Queue{ .allocator = t.allocator };
    defer q.deinit();
    var limited = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var output: Output = .{};
    defer output.close(std.io.null_writer) catch unreachable;
    output.sixel.encoder = @import("sixel.zig").Encoder.init(limited.allocator());
    const pane = r.canvas().view(.{ .w = 8, .h = 3 });
    const im = try image.Image.init(1, 1, &.{ 52, 221, 160 });
    var wire = std.ArrayList(u8).init(t.allocator);
    defer wire.deinit();
    for (0..2) |i| {
        wire.clearRetainingCapacity();
        q.begin(&r.grid, extent(&r, .{ .w = 8, .h = 16 }));
        q.exact = true;
        q.draw(pane, im, .{ .mode = .half, .fit = .stretch });
        _ = try output.present(&r, &q, wire.writer());
        try t.expectEqual(i, std.mem.count(u8, wire.items, "\x1bP"));
        if (i == 0) {
            try t.expect(std.mem.indexOf(u8, wire.items, "▀") != null);
            limited.fail_index = std.math.maxInt(usize);
        }
    }
}

//! C / WebAssembly drawing ABI v1. Terminal sessions are opt-in on native targets.
//! Contexts are single-owner. Foreign callers must pass live handles, readable
//! input buffers and the original pointer/length pair to tidal_free. The frame
//! returned by tidal_output is borrowed until render, resize or destruction.
//! WebAssembly callers must reacquire memory views after any allocation.
const std = @import("std");
const builtin = @import("builtin");
const core = @import("core.zig");
const ansi = @import("ansi.zig");
const image = @import("image.zig");
const images = @import("image_queue.zig");
const widgets = @import("widgets.zig");
const Pixels = @import("graphics.zig").Pixels;
const Renderer = @import("renderer.zig").Renderer;
const draw_abi = @import("abi_draw.zig");

const allocator = if (builtin.target.cpu.arch.isWasm()) std.heap.wasm_allocator else if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const max_text = 1 << 20;
const failed = std.math.maxInt(u32);
const test_screen = @import("test_screen_ffi.zig");
const wasm = builtin.target.cpu.arch.isWasm();
const FrameInfo = extern struct { seconds: f64, focused: u32, reduced_motion: u32 };

/// A widget or native router can outlive its surface. Keep its generation in
/// the existing handle allocation, never the renderer's grid, output or
/// images. Separate owners may release their handles in either order.
pub const SurfaceLifetime = struct {
    references: std.atomic.Value(usize) = .init(1),
    epoch: std.atomic.Value(usize) = .init(0),
    pointer_epoch: std.atomic.Value(usize) = .init(0),
    owner_epoch: std.atomic.Value(usize) = .init(0),

    pub fn changed(life: *SurfaceLifetime, pointer: bool, owner: bool) void {
        if (pointer) _ = life.pointer_epoch.fetchAdd(1, .release);
        if (owner) _ = life.owner_epoch.fetchAdd(1, .release);
    }

    fn targets(life: *const SurfaceLifetime) input_boundary.Targets {
        // A resize invalidates geometry even when the focus router and
        // all registered regions stay the same. It need not change owner.
        return .{
            .pointer = life.pointer_epoch.load(.acquire) +% life.generation(),
            .owner = life.owner_epoch.load(.acquire),
        };
    }

    fn observe(life: *const SurfaceLifetime, session: *Session) void {
        input_boundary.observe(&session.tty, life.targets());
    }

    pub fn retain(life: *SurfaceLifetime) void {
        _ = life.references.fetchAdd(1, .monotonic);
    }

    pub fn release(life: *SurfaceLifetime) void {
        if (life.references.fetchSub(1, .acq_rel) == 1) {
            const ctx: *Context = @alignCast(@fieldParentPtr("lifetime", life));
            allocator.destroy(ctx);
        }
    }

    fn invalidate(life: *SurfaceLifetime) void {
        _ = life.epoch.fetchAdd(1, .release);
    }

    pub fn generation(life: *const SurfaceLifetime) usize {
        return life.epoch.load(.acquire);
    }
};

/// An owned widget starts detached for keyboard-only use. After a draw,
/// retain only the lifetime token. Never follow a pointer to a freed grid.
pub const SurfaceRef = struct {
    life: ?*SurfaceLifetime = null,
    generation: usize = 0,

    pub fn current(self: SurfaceRef) bool {
        const life = self.life orelse return true;
        return life.generation() == self.generation;
    }

    pub fn matches(self: SurfaceRef, ctx: ?*Context) bool {
        const life = self.life orelse return ctx == null;
        return ctx != null and life == &ctx.?.lifetime and self.current();
    }

    pub fn bind(self: *SurfaceRef, ctx: ?*Context) void {
        const life = if (ctx) |c| &c.lifetime else null;
        if (self.life != life) {
            if (life) |next| next.retain();
            if (self.life) |old| old.release();
            self.life = life;
        }
        self.generation = if (life) |token| token.generation() else 0;
    }
};

pub const Context = struct {
    renderer: Renderer,
    output: std.ArrayList(u8),
    // Zero denotes an independent in-memory render. A nonzero
    // generation matches at most one surface in the active native session.
    terminal_frame: u64 = 0,
    frame_ticket: usize = 0,
    frame_info: FrameInfo = .{ .seconds = 0, .focused = 0, .reduced_motion = 0 },
    requested_fps: u16 = 0,
    test_driver: if (wasm) void else ?*test_screen.Driver = if (wasm) {} else null,
    pictures: ?*images.Queue = null,
    lifetime: SurfaceLifetime = .{},

    fn prepare(ctx: *Context, extent: ?images.Size) ?*images.Queue {
        if (ctx.pictures == null) {
            const q = allocator.create(images.Queue) catch return null;
            q.* = .{ .allocator = allocator };
            ctx.pictures = q;
        }
        const queue = ctx.pictures.?;
        queue.begin(&ctx.renderer.grid, extent);
        return queue;
    }

    fn currentPictures(ctx: *const Context) ?*images.Queue {
        const q = ctx.pictures orelse return null;
        if (!q.active) return null;
        if (comptime !builtin.target.cpu.arch.isWasm()) {
            if (q.ticket != draw_ticket.load(.monotonic)) return null;
        }
        return q;
    }

    fn resolve(ctx: *Context) void {
        if (ctx.pictures) |q| q.finish(&ctx.renderer.grid);
    }

    fn preview(ctx: *const Context) !?core.Grid {
        const q = ctx.pictures orelse return null;
        return q.preview(&ctx.renderer.grid);
    }
};

fn dimensions(w: u32, h: u32) bool {
    return w != 0 and h != 0 and w <= 8192 and h <= 8192 and w * h <= 1 << 20;
}

fn rgb(value: u32) u32 {
    return value & 0xffffff;
}

/// Return the byte count even for a size query or a short destination.
/// No partial copy, trailing NUL or allocation at the language boundary.
pub fn copyText(bytes: []const u8, out: ?[*]u8, capacity: u32) u32 {
    if (capacity >= bytes.len) if (out) |ptr| {
        @memcpy(ptr[0..bytes.len], bytes);
    };
    return @intCast(bytes.len);
}

pub fn style(fg: u32, bg: u32, attrs: u32) core.Style {
    return .{ .fg = rgb(fg), .bg = rgb(bg), .attrs = @bitCast(@as(u8, @intCast(attrs & 63))) };
}

fn region(ctx: *Context, x: u32, y: u32, w: u32, h: u32) core.Canvas {
    const c = ctx.renderer.canvas();
    const left = @min(x, c.w);
    const top = @min(y, c.h);
    return c.view(.{ .x = left, .y = top, .w = @min(w, c.w - left), .h = @min(h, c.h - top) });
}

fn point(n: u32) i32 {
    return @intCast(@min(n, std.math.maxInt(i32)));
}

export fn tidal_version() u32 {
    return 1;
}

export fn tidal_alloc(len: u32) ?[*]u8 {
    if (len == 0) return null;
    const bytes = allocator.alloc(u8, len) catch return null;
    return bytes.ptr;
}

export fn tidal_free(data: ?[*]u8, len: u32) void {
    if (data) |ptr| allocator.free(ptr[0..len]);
}

export fn tidal_create(w: u32, h: u32) ?*Context {
    if (!dimensions(w, h)) return null;
    const ctx = allocator.create(Context) catch return null;
    ctx.* = .{
        .renderer = Renderer.init(allocator, w, h) catch {
            allocator.destroy(ctx);
            return null;
        },
        .output = std.ArrayList(u8).init(allocator),
    };
    return ctx;
}

export fn tidal_destroy(handle: ?*Context) void {
    const ctx = handle orelse return;
    ctx.lifetime.invalidate();
    if (!wasm) {
        ctx.lifetime.changed(true, true);
        if (ctx.test_driver) |driver| allocator.destroy(driver);
    }
    if (ctx.pictures) |q| {
        q.deinit();
        allocator.destroy(q);
    }
    ctx.output.deinit();
    ctx.renderer.deinit();
    ctx.lifetime.release();
}

export fn tidal_resize(handle: ?*Context, w: u32, h: u32) u32 {
    const ctx = handle orelse return 0;
    if (!dimensions(w, h)) return 0;
    if (!wasm and ctx.test_driver != null and ctx.test_driver.?.drawing) return 0;
    const changed = w != ctx.renderer.grid.w or h != ctx.renderer.grid.h;
    ctx.renderer.resize(w, h) catch return 0;
    if (changed) {
        ctx.lifetime.invalidate();
        if (!wasm) {
            if (ctx.test_driver) |driver| driver.loop.refresh();
        }
        if (ctx.pictures) |q| q.discard();
        ctx.resolve();
    }
    ctx.output.clearRetainingCapacity();
    return 1;
}

export fn tidal_clear(handle: ?*Context, bg: u32) void {
    const ctx = handle orelse return;
    if (ctx.pictures) |q| q.discard();
    ctx.renderer.canvas().clear(.{ .bg = rgb(bg) });
}

test "native routing tokens outlive their renderer without a separate allocation" {
    if (builtin.target.cpu.arch.isWasm()) return;
    const t = std.testing;
    const ctx = tidal_create(20, 2).?;
    const life = &ctx.lifetime;
    life.retain();
    defer life.release();
    life.retain();
    const before = life.generation();
    const same = tidal_resize(ctx, 20, 2);
    const invalid = tidal_resize(ctx, 0, 2);
    const unchanged = life.generation();
    const resized = tidal_resize(ctx, 8, 4);
    const after = life.generation();
    life.release();
    tidal_destroy(ctx);
    try t.expect(same == 1 and invalid == 0 and resized == 1);
    try t.expect(unchanged == before and after != before and life.generation() != after);
    try t.expectEqual(1, life.references.load(.monotonic));
}

export fn tidal_fill(handle: ?*Context, x: u32, y: u32, w: u32, h: u32, cp: u32, fg: u32, bg: u32, attrs: u32) void {
    const ctx = handle orelse return;
    const c = region(ctx, x, y, w, h);
    c.fill(c.bounds(), if (cp <= 0x10ffff) @intCast(cp) else 0xfffd, style(fg, bg, attrs));
}

export fn tidal_text(handle: ?*Context, x: u32, y: u32, max_cells: u32, ptr: ?[*]const u8, len: u32, fg: u32, bg: u32, attrs: u32) u32 {
    const ctx = handle orelse return 0;
    if (len == 0 or len > max_text) return 0;
    const bytes = ptr orelse return 0;
    const c = region(ctx, x, y, max_cells, 1);
    return @intCast(c.text(0, 0, bytes[0..len], style(fg, bg, attrs)));
}

export fn tidal_width(ptr: ?[*]const u8, len: u32) u32 {
    if (len == 0 or len > max_text) return 0;
    const bytes = ptr orelse return 0;
    return @intCast(core.width(bytes[0..len]));
}

export fn tidal_grapheme_ends(ptr: ?[*]const u8, len: u32, ends: ?[*]align(1) u32, capacity: u32) u32 {
    if (len > max_text or (ends == null and capacity != 0)) return failed;
    if (len == 0) return 0;
    const bytes = (ptr orelse return failed)[0..len];
    if (capacity != 0) {
        const a = @intFromPtr(bytes.ptr);
        const b = @intFromPtr(ends.?);
        if (if (a <= b) b - a < len else a - b < @min(capacity, len) * @sizeOf(u32)) return failed;
    }
    var count: u32 = 0;
    var i: u32 = 0;
    while (@import("grapheme.zig").next(bytes[i..])) |size| {
        i += @intCast(size);
        if (count < capacity) ends.?[count] = i;
        count += 1;
    }
    return count;
}

export fn tidal_fitted_width(ptr: ?[*]const u8, len: u32, limit: u32) u32 {
    if (len == 0 or len > max_text) return 0;
    const bytes = ptr orelse return 0;
    return @intCast(@import("unicode.zig").fitPrefix(bytes[0..len], limit, false).cells);
}

const TextFit = extern struct { bytes: u32, cells: u32 };

export fn tidal_fit_text(ptr: ?[*]const u8, len: u32, limit: u32, reserve_ellipsis: u32, out: ?*TextFit) u32 {
    const result = out orelse return 0;
    if (len > max_text or reserve_ellipsis > 1) return 0;
    const bytes = if (len == 0) "" else (ptr orelse return 0)[0..len];
    const fit = @import("grapheme.zig").fit(bytes, limit, reserve_ellipsis != 0);
    result.* = .{ .bytes = @intCast(fit.bytes), .cells = @intCast(fit.cells) };
    return 1;
}

const ExcerptResult = extern struct {
    start: u32,
    end: u32,
    hit_start: u32,
    hit_end: u32,
    highlight_start: u32,
    highlight_end: u32,
    cells: u32,
    leading: u32,
    trailing: u32,
    full_hit: u32,
};

export fn tidal_excerpt(ptr: ?[*]const u8, len: u32, start: u32, end: u32, limit: u32, out: ?*ExcerptResult) u32 {
    const result = out orelse return 0;
    if (len > max_text) return 0;
    const bytes = (ptr orelse return 0)[0..len];
    const part = @import("casefold.zig").excerpt(bytes, .{ .start = start, .end = end }, limit) catch return 0;
    storeExcerpt(result, part);
    return 1;
}

export fn tidal_draw_excerpt(ctx: ?*Context, area: ?*const draw_abi.Rect, ptr: ?[*]const u8, len: u32, start: u32, end: u32, normal: ?*const draw_abi.Style, highlight: ?*const draw_abi.Style, out: ?*ExcerptResult) u32 {
    const result = out orelse return 0;
    if (len > max_text) return 0;
    const bytes = (ptr orelse return 0)[0..len];
    const c = draw_abi.canvas(ctx, area) orelse return 0;
    const base = (normal orelse return 0).read() orelse return 0;
    const accent = (highlight orelse return 0).read() orelse return 0;
    const part = widgets.excerpt(c, bytes, .{ .start = start, .end = end }, base, accent) catch return 0;
    storeExcerpt(result, part);
    return 1;
}

fn storeExcerpt(result: *ExcerptResult, part: @import("casefold.zig").Excerpt) void {
    result.* = .{
        .start = @intCast(part.start),
        .end = @intCast(part.end),
        .hit_start = @intCast(part.hit_start),
        .hit_end = @intCast(part.hit_end),
        .highlight_start = @intCast(part.highlight_start),
        .highlight_end = @intCast(part.highlight_end),
        .cells = @intCast(part.cells),
        .leading = @intFromBool(part.leading),
        .trailing = @intFromBool(part.trailing),
        .full_hit = @intFromBool(part.full_hit),
    };
}

fn ansiBytes(ptr: ?[*]const u8, len: u32, tab_stop: u32) ?[]const u8 {
    if (len > max_text or tab_stop > 255) return null;
    if (len == 0) return "";
    return (ptr orelse return null)[0..len];
}

export fn tidal_ansi_line(handle: ?*Context, x: u32, y: u32, max_cells: u32, ptr: ?[*]const u8, len: u32, fg: u32, bg: u32, attrs: u32, scroll: u32, tab_stop: u32, colors: u32) u32 {
    const ctx = handle orelse return failed;
    const bytes = ansiBytes(ptr, len, tab_stop) orelse return failed;
    if (colors > 2) return failed;
    return @intCast(ansi.drawLine(region(ctx, x, y, max_cells, 1), bytes, .{
        .style = style(fg, bg, attrs),
        .scroll = scroll,
        .tab_stop = @intCast(tab_stop),
        .colors = @enumFromInt(colors),
    }));
}

export fn tidal_ansi_width(ptr: ?[*]const u8, len: u32, tab_stop: u32) u32 {
    const bytes = ansiBytes(ptr, len, tab_stop) orelse return failed;
    return @intCast(ansi.width(bytes, @intCast(tab_stop)));
}

// This handle is independent of a screen. Copy only the first line. The
// caller may immediately reuse the input buffer, including Wasm scratch.
fn copyAnsiLine(bytes: []const u8, tab_stop: u8) !*ansi.IndexedLine {
    const line = try allocator.create(ansi.IndexedLine);
    errdefer allocator.destroy(line);
    const text = try allocator.dupe(u8, bytes[0 .. std.mem.indexOfScalar(u8, bytes, '\n') orelse bytes.len]);
    errdefer allocator.free(text);
    line.* = try ansi.IndexedLine.init(allocator, text, tab_stop);
    return line;
}

export fn tidal_ansi_index_create(ptr: ?[*]const u8, len: u32, tab_stop: u32) ?*ansi.IndexedLine {
    const bytes = ansiBytes(ptr, len, tab_stop) orelse return null;
    return copyAnsiLine(bytes, @intCast(tab_stop)) catch null;
}

export fn tidal_ansi_index_destroy(handle: ?*ansi.IndexedLine) void {
    const line = handle orelse return;
    const bytes = line.bytes;
    line.deinit(allocator);
    allocator.free(bytes);
    allocator.destroy(line);
}

export fn tidal_ansi_index_width(handle: ?*const ansi.IndexedLine) u32 {
    const line = handle orelse return failed;
    return @intCast(line.columns);
}

export fn tidal_ansi_index_find(handle: ?*const ansi.IndexedLine, ptr: ?[*]const u8, len: u32, out: ?*[2]u32) u32 {
    return tidal_ansi_index_find_ex(handle, ptr, len, 2, out);
}

export fn tidal_ansi_index_find_ex(handle: ?*const ansi.IndexedLine, ptr: ?[*]const u8, len: u32, options: u32, out: ?*[2]u32) u32 {
    const line = handle orelse return failed;
    const result = out orelse return failed;
    // Match tidal_textarea_find. This search has no cursor to wrap around.
    if (options > 3) return failed;
    if (len == 0) return 0;
    if (len > ansi.Query.capacity) return failed;
    const text = (ptr orelse return failed)[0..len];
    const hit = (line.findWithOptions(text, .{
        .backward = options & 1 != 0,
        .case_sensitive = options & 2 == 0,
    }) catch return failed) orelse return 0;
    result.* = .{ @intCast(hit.start), @intCast(hit.end) };
    return 1;
}

export fn tidal_ansi_index_draw(ctx: ?*Context, handle: ?*const ansi.IndexedLine, x: u32, y: u32, max_cells: u32, fg: u32, bg: u32, attrs: u32, scroll: u32, colors: u32, ellipsis: u32, highlight: ?*const [5]u32) u32 {
    const surface = ctx orelse return failed;
    const line = handle orelse return failed;
    if (colors > 2 or ellipsis > 1) return failed;
    const mark: ?ansi.Highlight = if (highlight) |h| blk: {
        if (h[0] > h[1] or h[1] > line.columns) return failed;
        break :blk .{ .start = h[0], .end = h[1], .style = style(h[2], h[3], h[4]) };
    } else null;
    return @intCast(line.draw(region(surface, x, y, max_cells, 1), .{
        .style = style(fg, bg, attrs),
        .scroll = scroll,
        .tab_stop = line.tab_stop,
        .colors = @enumFromInt(colors),
        .ellipsis = ellipsis != 0,
        .highlight = mark,
    }));
}

export fn tidal_cell_at(handle: ?*Context, x: u32, y: u32, out: ?*[14]u32) u32 {
    const ctx = handle orelse return 0;
    const dst = out orelse return 0;
    const c = ctx.renderer.canvas();
    if (x >= c.w or y >= c.h) return 0;
    const cell = c.get(x, y);
    // Never expose an internal image marker or force a pane into cell mode.
    if (cell.style.attrs._pad != 0) return 0;
    dst.* = @splat(0);
    dst[0] = std.mem.nativeToLittle(u32, cell.cp);
    var n: usize = 1;
    for ([_]u21{ cell.tail.a, cell.tail.b, cell.tail.c }) |token| {
        if (token == 0) break;
        for (@import("unicode.zig").expand(token)) |cp| {
            if (cp == 0) continue;
            dst[n] = std.mem.nativeToLittle(u32, cp);
            n += 1;
        }
    }
    dst[10] = std.mem.nativeToLittle(u32, if (cell.cp == 0) 0 else if (cell.tail.wide) 2 else 1);
    dst[11] = std.mem.nativeToLittle(u32, rgb(cell.style.fg));
    dst[12] = std.mem.nativeToLittle(u32, rgb(cell.style.bg));
    dst[13] = std.mem.nativeToLittle(u32, @as(u8, @bitCast(cell.style.attrs)));
    return 1;
}

export fn tidal_text_cursor(handle: ?*Context, out: ?*[2]u32) u32 {
    const ctx = handle orelse return 0;
    const point_at = ctx.renderer.grid.text_cursor orelse return 0;
    const dst = out orelse return 0;
    dst.* = .{ std.mem.nativeToLittle(u32, point_at.x), std.mem.nativeToLittle(u32, point_at.y) };
    return 1;
}

export fn tidal_set_text_cursor(handle: ?*Context, x: u32, y: u32, visible: u32) u32 {
    const ctx = handle orelse return 0;
    const c = ctx.renderer.canvas();
    if (visible > 1 or (visible == 1 and (x >= c.w or y >= c.h))) return 0;
    if (visible == 1) c.setTextCursor(x, y) else c.clearTextCursor();
    return 1;
}

export fn tidal_panel(handle: ?*Context, x: u32, y: u32, w: u32, h: u32, fg: u32, bg: u32) void {
    const ctx = handle orelse return;
    _ = widgets.panel(region(ctx, x, y, w, h), "", .{ .fg = rgb(fg), .edge = rgb(fg), .bg = rgb(bg) });
}

export fn tidal_line(handle: ?*Context, x0: u32, y0: u32, x1: u32, y1: u32, fg: u32) void {
    const ctx = handle orelse return;
    Pixels.braille(ctx.renderer.canvas()).line(point(x0), point(y0), point(x1), point(y1), rgb(fg));
}

export fn tidal_layer_capture(ctx: ?*Context, area: ?*const draw_abi.Rect, out: ?*draw_abi.Rect) ?*core.Layer {
    const c = draw_abi.canvas(ctx, area) orelse return null;
    const layer = allocator.create(core.Layer) catch return null;
    layer.* = core.Layer.capture(allocator, c) catch {
        allocator.destroy(layer);
        return null;
    };
    if (out) |bounds| bounds.* = draw_abi.Rect.from(c);
    return layer;
}

export fn tidal_layer_destroy(ptr: ?*core.Layer) void {
    const layer = ptr orelse return;
    layer.deinit();
    allocator.destroy(layer);
}

export fn tidal_layer_draw(ptr: ?*const core.Layer, ctx: ?*Context, area: ?*const draw_abi.Rect, source_x: u32, source_y: u32, skip_spaces: u32) u32 {
    if (skip_spaces > 1) return 0;
    const c = draw_abi.canvas(ctx, area) orelse return 0;
    const layer = ptr orelse return 0;
    layer.draw(c, .{ .source_x = source_x, .source_y = source_y, .skip_spaces = skip_spaces == 1 });
    return 1;
}

export fn tidal_progress(handle: ?*Context, x: u32, y: u32, w: u32, permille: u32, fg: u32, bg: u32) void {
    const ctx = handle orelse return;
    const value: f32 = @floatFromInt(@min(permille, 1000));
    widgets.progress(region(ctx, x, y, w, 1), value / 1000, .{ .accent = rgb(fg), .edge = rgb(bg) });
}

const ImageMetrics = extern struct { width: u32, height: u32, raster_width: u32, raster_height: u32, kind: u32 };

export fn tidal_measure_image(handle: ?*Context, x: u32, y: u32, w: u32, h: u32, out: ?*ImageMetrics) u32 {
    const ctx = handle orelse return 0;
    const dest = out orelse return 0;
    const m = images.measure(ctx.currentPictures(), region(ctx, x, y, w, h), ctx.renderer.mode == .mono) orelse return 0;
    dest.* = .{
        .width = @intCast(m.w),
        .height = @intCast(m.h),
        .raster_width = @intCast(m.raster_w),
        .raster_height = @intCast(m.raster_h),
        .kind = @intFromEnum(m.kind),
    };
    return 1;
}

const OverlayMetrics = extern struct { width: u32, height: u32, cell_w: u32, cell_h: u32 };

fn overlaySize(ctx: *Context, c: core.Canvas) ?image.OverlaySize {
    const metrics = images.measure(ctx.currentPictures(), c, ctx.renderer.mode == .mono) orelse return null;
    return metrics.overlaySize(c.w, c.h);
}

export fn tidal_overlay_size(handle: ?*Context, area: ?*const draw_abi.Rect, out: ?*OverlayMetrics) u32 {
    const ctx = handle orelse return 0;
    const c = draw_abi.canvas(ctx, area) orelse return 0;
    const dest = out orelse return 0;
    const m = overlaySize(ctx, c) orelse return 0;
    dest.* = .{ .width = @intCast(m.w), .height = @intCast(m.h), .cell_w = @intCast(m.cell_w), .cell_h = @intCast(m.cell_h) };
    return 1;
}

export fn tidal_overlay_rgb(handle: ?*Context, area: ?*const draw_abi.Rect, ptr: ?[*]const u8, len: u32, src_w: u32, src_h: u32, background: u32) u32 {
    const ctx = handle orelse return 0;
    const q = ctx.currentPictures() orelse return 0;
    const c = draw_abi.canvas(ctx, area) orelse return 0;
    const size = overlaySize(ctx, c) orelse return 0;
    if (src_w != size.w or src_h != size.h or background > 0xffffff) return 0;
    const im = image.Image.init(src_w, src_h, (ptr orelse return 0)[0..len]) catch return 0;
    return @intFromBool(q.overCells(c, im, background));
}

export fn tidal_draw_rgb(handle: ?*Context, x: u32, y: u32, w: u32, h: u32, ptr: ?[*]const u8, len: u32, src_w: u32, src_h: u32, fit: u32, mode: u32, background: u32) u32 {
    const ctx = handle orelse return 0;
    const bytes = ptr orelse return 0;
    if (fit > @intFromEnum(image.Fit.cover) or mode > @intFromEnum(image.Mode.mono)) return 0;
    const im = image.Image.init(src_w, src_h, bytes[0..len]) catch return 0;
    const c = region(ctx, x, y, w, h);
    const opts = image.Options{
        .fit = @enumFromInt(fit),
        .mode = @enumFromInt(mode),
        .background = background,
        .monochrome = ctx.renderer.mode == .mono,
    };
    if (ctx.currentPictures()) |q| q.draw(c, im, opts) else im.drawTo(c, opts);
    return 1;
}

export fn tidal_invalidate(handle: ?*Context) void {
    const ctx = handle orelse return;
    ctx.renderer.invalidate();
    // An inline resize can move the prompt without changing its cell count.
    if (!wasm) {
        if (ctx.test_driver) |driver| {
            if (driver.inline_output and driver.loop.pacer.minimum != 0) driver.loop.refresh();
        }
    }
}

export fn tidal_render(handle: ?*Context) u32 {
    return renderFrame(handle, false);
}

export fn tidal_render_inline(handle: ?*Context) u32 {
    return renderFrame(handle, true);
}

export fn tidal_render_live(handle: ?*Context, action: u32, plain: u32, text: ?[*]const u8, len: u32) u32 {
    const ctx = handle orelse return failed;
    if (plain > 1 or len > max_text or (len != 0 and (text == null or action != 1))) return failed;
    const op: @import("renderer.zig").LiveAction = switch (action) {
        0 => .update,
        1 => .{ .log = if (text) |ptr| ptr[0..len] else "" },
        2 => .finish,
        3 => .clear,
        else => return failed,
    };
    switch (op) {
        .update => if (plain == 0) ctx.resolve(),
        .log => if (plain == 0 and ctx.renderer.live_active) ctx.resolve(),
        .finish => ctx.resolve(),
        .clear => {},
    }
    ctx.output.clearRetainingCapacity();
    if (plain == 0 and ctx.terminal_frame != 0) {
        ctx.terminal_frame = 0;
        ctx.renderer.invalidate();
    }
    ctx.renderer.presentLive(ctx.output.writer(), op, if (plain != 0) .plain else .tty) catch {
        ctx.output.clearRetainingCapacity();
        return failed;
    };
    return @intCast(ctx.output.items.len);
}

test "live CLI validates the whole request before committing status output" {
    const t = std.testing;
    const ctx = tidal_create(5, 2).?;
    defer tidal_destroy(ctx);
    try t.expectEqual(failed, tidal_render_live(null, 0, 0, null, 0));
    _ = tidal_text(ctx, 0, 0, 5, "one", 3, 0xffffff, 0, 0);
    const n = tidal_render_live(ctx, 0, 0, null, 0);
    try t.expect(0 < n and n != failed);
    const borrowed = tidal_output(ctx);
    try t.expectEqual(failed, tidal_render_live(ctx, 4, 0, null, 0));
    try t.expectEqual(failed, tidal_render_live(ctx, 3, 2, null, 0));
    try t.expectEqual(failed, tidal_render_live(ctx, 3, 0, "a", 1));
    try t.expectEqual(failed, tidal_render_live(ctx, 1, 1, "a", max_text + 1));
    try t.expectEqual(failed, tidal_render_live(ctx, 1, 0, null, 1));
    try t.expectEqual(borrowed, tidal_output(ctx));
    try t.expectEqual(0, tidal_render_live(ctx, 0, 0, null, 0));
    try t.expectEqual(5, tidal_render_live(ctx, 2, 1, null, 0));
    try t.expectEqualStrings("one\n\n", tidal_output(ctx).?[0..5]);
    try t.expectEqual(0, tidal_render_live(ctx, 0, 0, null, 0));
    try t.expectEqual(1, tidal_resize(ctx, 4, 3));
    try t.expectEqual(8, tidal_render_live(ctx, 3, 0, null, 0));
    try t.expectEqual(0, tidal_render_live(ctx, 3, 0, null, 0));
    try t.expectEqual(1, tidal_render_live(ctx, 1, 1, null, 0));
    try t.expectEqualStrings("\n", tidal_output(ctx).?[0..1]);
}

fn renderFrame(handle: ?*Context, comptime relative: bool) u32 {
    const ctx = handle orelse return failed;
    ctx.resolve();
    ctx.output.clearRetainingCapacity();
    if (ctx.terminal_frame != 0) {
        ctx.terminal_frame = 0;
        ctx.renderer.invalidate();
    }
    const present = if (relative) Renderer.presentInline else Renderer.present;
    _ = present(&ctx.renderer, ctx.output.writer()) catch {
        ctx.output.clearRetainingCapacity();
        ctx.renderer.invalidate();
        return failed;
    };
    return @intCast(ctx.output.items.len);
}

export fn tidal_output(handle: ?*Context) ?[*]const u8 {
    const ctx = handle orelse return null;
    return if (ctx.output.items.len == 0) null else ctx.output.items.ptr;
}

test "ABI limits, nulls and resize preserve a usable handle" {
    try std.testing.expect(tidal_version() == 1 and tidal_alloc(0) == null);
    try std.testing.expect(tidal_create(0, 1) == null and tidal_create(8193, 1) == null);
    try std.testing.expect(tidal_create(1024, 1025) == null and tidal_create(failed, failed) == null);
    try std.testing.expect(tidal_output(null) == null and tidal_render(null) == failed);
    tidal_destroy(null);
    tidal_free(null, 0);
    const ctx = tidal_create(10, 4) orelse return error.OutOfMemory;
    defer tidal_destroy(ctx);
    try std.testing.expect(tidal_width(null, 1) == 0 and tidal_width("x", max_text + 1) == 0);
    try std.testing.expect(tidal_resize(ctx, 0, 0) == 0);
    try std.testing.expect(tidal_text(ctx, 9, 0, 2, "A", 1, 0, 0, 0) == 1);
    try std.testing.expect(tidal_resize(ctx, 8, 2) == 1);
    try std.testing.expect(tidal_text(ctx, 9, 0, 2, "A", 1, 0, 0, 0) == 0);
    tidal_fill(ctx, failed, failed, failed, failed, failed, failed, failed, failed);
    tidal_line(ctx, failed, failed, 0, 0, failed);
}

test "ABI clipped text, retained frame storage, diff, invalidation" {
    const ctx = tidal_create(14, 5) orelse return error.OutOfMemory;
    defer tidal_destroy(ctx);
    const bytes = tidal_alloc(4) orelse return error.OutOfMemory;
    defer tidal_free(bytes, 4);
    @memcpy(bytes[0..4], "A海");
    try std.testing.expect(tidal_width(bytes, 4) == 3);
    tidal_clear(ctx, 0);
    tidal_panel(ctx, 0, 0, 14, 5, 0xffffff, 0x111111);
    tidal_line(ctx, 0, 8, 12, 8, 0x0099ff);
    tidal_progress(ctx, 1, 3, 10, 500, 0x0099ff, 0x111111);
    try std.testing.expect(tidal_text(ctx, 1, 1, 2, bytes, 4, 0xffffff, 0, 1) == 1);
    try std.testing.expect(tidal_text(ctx, 1, 1, 3, bytes, 4, 0xffffff, 0, 1) == 3);
    const n = tidal_render(ctx);
    try std.testing.expect(n != 0 and n != failed);
    const frame = tidal_output(ctx).?[0..n];
    try std.testing.expect(std.mem.indexOf(u8, frame, "A海") != null and std.mem.endsWith(u8, frame, "\x1b[0m"));
    const capacity = ctx.output.capacity;
    try std.testing.expect(tidal_render(ctx) == 0 and tidal_output(ctx) == null);
    tidal_invalidate(ctx);
    try std.testing.expect(tidal_render(ctx) == n and ctx.output.capacity == capacity);
}

test "RGB draws clip before fitting, honor monochrome, and reject invalid inputs atomically" {
    const ctx = tidal_create(4, 2) orelse return error.OutOfMemory;
    defer tidal_destroy(ctx);
    const pixels = [_]u8{ 0, 0, 0, 255, 255, 255, 0, 0, 0, 255, 255, 255 };
    const draw = tidal_draw_rgb;
    const c = ctx.renderer.canvas();
    tidal_fill(ctx, 0, 0, 4, 2, '.', 0xffffff, 0, 0);
    try std.testing.expect(draw(ctx, 2, 1, failed, failed, &pixels, 12, 2, 2, 1, 1, 0) == 1);
    try std.testing.expectEqual('.', c.get(1, 1).cp);
    try std.testing.expectEqual('.', c.get(2, 0).cp);
    try std.testing.expectEqual('▀', c.get(2, 1).cp);
    try std.testing.expectEqual(0, c.get(2, 1).style.fg);
    try std.testing.expectEqual(0xffffff, c.get(3, 1).style.bg);
    try std.testing.expect(tidal_render(ctx) > 0);
    try std.testing.expect(draw(ctx, 4, 0, 1, 1, &pixels, 12, 2, 2, 0, 0, 0) == 1);
    try std.testing.expect(draw(ctx, 0, 0, 1, 1, null, 12, 2, 2, 0, 0, 0) == 0);
    try std.testing.expect(draw(ctx, 0, 0, 1, 1, &pixels, 11, 2, 2, 0, 0, 0) == 0);
    try std.testing.expect(draw(ctx, 0, 0, 1, 1, &pixels, 12, failed, failed, 0, 0, 0) == 0);
    try std.testing.expect(draw(ctx, 0, 0, 1, 1, &pixels, 12, 2, 2, 3, 0, 0) == 0);
    try std.testing.expect(draw(ctx, 0, 0, 1, 1, &pixels, 12, 2, 2, 0, failed, 0) == 0);
    try std.testing.expectEqual(0, tidal_render(ctx));
    try std.testing.expect(draw(ctx, 0, 0, 1, 1, &pixels, 12, 2, 2, 1, 0, 0) == 1);
    try std.testing.expectEqual('▐', c.get(0, 0).cp);
    try std.testing.expect(tidal_set_mode(ctx, 2) == 1);
    for (0..3) |mode| {
        try std.testing.expect(draw(ctx, 0, 0, 2, 1, &pixels, 12, 2, 2, 1, @intCast(mode), 0) == 1);
        try std.testing.expectEqual(' ', c.get(0, 0).cp);
        try std.testing.expectEqual('@', c.get(1, 0).cp);
    }
}

const input = @import("input.zig");
const input_boundary = @import("input_boundary.zig");
const Parser = struct {
    parser: input.Parser = .{ .buf = @splat(0) },
    boundary: input_boundary.Boundary = .{ .guard_submit = false },

    fn step(self: *Parser, action: u32) ?input.Event {
        var next = action;
        while (true) {
            const event = (switch (next) {
                0...255 => blk: {
                    const b: u8 = @intCast(next);
                    self.boundary.byte(b);
                    break :blk self.parser.feed(b);
                },
                256 => self.parser.drain(),
                257 => self.parser.timeout(),
                258, 260 => {
                    input_boundary.retire(self, true, next == 260);
                    return null;
                },
                259 => {
                    self.boundary.inline_input = true;
                    return null;
                },
                else => return null,
            }) orelse return null;
            if (self.boundary.deliver(event)) return event;
            // Drain replayed paste bytes here too. A caller that sees no
            // event is allowed to start the next byte immediately.
            next = 256;
        }
    }
};

/// Match the native input loop without borrowing the grid across calls.
/// One decoder belongs to one surface for its entire input stream.
fn beginParserRead(storage: ?*anyopaque, handle: ?*const Context) callconv(.c) u32 {
    const p: *align(1) Parser = @ptrCast(storage orelse return 0);
    const ctx = handle orelse return 0;
    var decoder = p.*;
    decoder.boundary.beginRead();
    decoder.boundary.guard_submit = true;
    input_boundary.observe(&decoder, ctx.lifetime.targets());
    p.* = decoder;
    return 1;
}

/// A callback in this read may have moved focus (e.g. Tab), then the
/// remaining bytes began a new escape sequence. Bind that prefix to the
/// final owner, before any later wake or draw can replace the target.
fn endParserRead(storage: ?*anyopaque, handle: ?*const Context) callconv(.c) u32 {
    const p: *align(1) Parser = @ptrCast(storage orelse return 0);
    const ctx = handle orelse return 0;
    if (p.parser.state == .esc or p.parser.state == .csi or p.parser.state == .paste)
        p.boundary.last = ctx.lifetime.targets();
    p.boundary.guard_submit = false;
    p.boundary.skip_enter = false;
    return 1;
}

/// Key codes, character and modifiers are host values, like the C enums.
/// Labels are length-delimited with no terminator. An invalid key or
/// insufficient buffer cannot result in a partial UTF-8 write.
export fn tidal_key_caption(code: u32, cp: u32, mods: u32, out: ?[*]u8, capacity: u32) u32 {
    const legend = @import("hints.zig");
    const key = @import("abi_input.zig").keyFromCodes(code, cp, mods) orelse return 0;
    var buffer: legend.KeyBuffer = undefined;
    const text = legend.keyCaption(&buffer, key) catch return 0;
    if (out) |dest| {
        if (capacity >= text.len) @memcpy(dest[0..text.len], text);
    }
    return @intCast(text.len);
}

export fn tidal_caption_valid(ptr: ?[*]const u8, len: u32) u32 {
    if (len == 0 or len > max_text) return 0;
    const text = ptr orelse return 0;
    return @intFromBool(@import("hints.zig").validCaption(text[0..len]));
}

/// Opaque byte storage. No pointers or heap allocations are held by a parser.
export fn tidal_parser_size() u32 {
    return @sizeOf(Parser);
}

export fn tidal_parser_reset(storage: ?*anyopaque) u32 {
    const p: *align(1) Parser = @ptrCast(storage orelse return 0);
    p.* = .{};
    return 1;
}

fn eventMods(m: input.Mods) u32 {
    return @as(u32, @intFromBool(m.ctrl)) | (@as(u32, @intFromBool(m.alt)) << 1) | (@as(u32, @intFromBool(m.shift)) << 2);
}

fn eventWords(e: input.Event) [6]u32 {
    return switch (e) {
        .key => |k| .{ 1, @intFromEnum(k.code), k.cp, eventMods(k.mods), 0, 0 },
        .mouse => |m| .{ 2, @intFromEnum(m.button), @intFromEnum(m.kind), eventMods(m.mods), @intCast(m.x), @intCast(m.y) },
        .focus => |focused| .{ 3, 0, @intFromBool(focused), 0, 0, 0 },
        .paste_begin => .{ 4, 0, 0, 0, 0, 0 },
        .paste_byte => |b| .{ 5, 0, b, 0, 0, 0 },
        .paste_end => .{ 6, 0, 0, 0, 0, 0 },
    };
}

/// Inputs 0..255 feed a byte, 256 drains pending events, 257 expires a
/// partial sequence, 258 retires a partial pointer report after layout
/// changes, 259 selects inline input until reset, 260 retires pointer
/// and paste on a guarded focus transition. Drain to zero before feeding
/// another byte. The output words use little-endian byte order.
export fn tidal_parser_step(storage: ?*anyopaque, byte_or_action: u32, out: ?[*]align(1) u32) u32 {
    const p: *align(1) Parser = @ptrCast(storage orelse return 0);
    const dst = out orelse return 0;
    var parser = p.*;
    const result = parser.step(byte_or_action);
    p.* = parser;
    const event = result orelse return 0;
    for (eventWords(event), 0..) |word, i| dst[i] = std.mem.nativeToLittle(u32, word);
    return 1;
}

test "ABI parser accepts byte-aligned storage and writes little-endian events" {
    const n = tidal_parser_size() + 1;
    const raw = tidal_alloc(n) orelse return error.OutOfMemory;
    defer tidal_free(raw, n);
    const p: *anyopaque = &raw[1];
    var bytes: [25]u8 align(4) = @splat(0);
    const out: [*]align(1) u32 = @ptrCast(&bytes[1]);
    try std.testing.expect(tidal_parser_reset(null) == 0 and tidal_parser_reset(p) == 1);
    try std.testing.expect(tidal_parser_step(null, 27, out) == 0);
    try std.testing.expect(tidal_parser_step(p, 27, null) == 0);
    try std.testing.expect(tidal_parser_step(p, 260, out) == 0);
    try std.testing.expect(tidal_parser_step(p, 27, out) == 0);
    try std.testing.expect(tidal_parser_step(p, 257, out) == 1);
    try std.testing.expectEqualSlices(u8, &.{ 1, 0, 0, 0, 3, 0, 0, 0 }, bytes[1..9]);
    for ("海", 0..) |b, i| try std.testing.expect(tidal_parser_step(p, b, out) == @intFromBool(i == 2));
    try std.testing.expectEqualSlices(u8, &.{ 0x77, 0x6d, 0, 0 }, bytes[9..13]);
    for ("\x1b[<30;45;71") |b| try std.testing.expect(tidal_parser_step(p, b, out) == 0);
    try std.testing.expect(tidal_parser_step(p, 'm', out) == 1);
    for ([_]u32{ 2, 2, 1, 7, 44, 70 }, 0..) |word, i| try std.testing.expectEqual(word, std.mem.littleToNative(u32, out[i]));
    try std.testing.expect(bytes[0] == 0);
}

test "ABI parser focus, paste replay, and reset" {
    var raw: [tidal_parser_size()]u8 = undefined;
    var out: [6]u32 = undefined;
    try std.testing.expect(tidal_parser_reset(&raw) == 1);
    for ("\x1b[") |b| try std.testing.expect(tidal_parser_step(&raw, b, &out) == 0);
    try std.testing.expect(tidal_parser_step(&raw, 'I', &out) == 1);
    try std.testing.expect(std.mem.littleToNative(u32, out[0]) == 3 and std.mem.littleToNative(u32, out[2]) == 1);
    for ("\x1b[200") |b| try std.testing.expect(tidal_parser_step(&raw, b, &out) == 0);
    try std.testing.expect(tidal_parser_step(&raw, '~', &out) == 1 and std.mem.littleToNative(u32, out[0]) == 4);
    for ("\x1b[") |b| try std.testing.expect(tidal_parser_step(&raw, b, &out) == 0);
    for ("\x1b[\x03", 0..) |b, i| {
        try std.testing.expect(tidal_parser_step(&raw, if (i == 0) 3 else 256, &out) == 1);
        try std.testing.expect(std.mem.littleToNative(u32, out[0]) == 5 and std.mem.littleToNative(u32, out[2]) == b);
    }
    try std.testing.expect(tidal_parser_step(&raw, 256, &out) == 0);
    for ("\x1b[201") |b| try std.testing.expect(tidal_parser_step(&raw, b, &out) == 0);
    try std.testing.expect(tidal_parser_step(&raw, '~', &out) == 1 and std.mem.littleToNative(u32, out[0]) == 6);
    try std.testing.expect(tidal_parser_step(&raw, 27, &out) == 0);
    try std.testing.expect(tidal_parser_reset(&raw) == 1);
    try std.testing.expect(tidal_parser_step(&raw, 257, &out) == 0);
}
test "ABI parser retirement drops only the interrupted gesture" {
    const t = std.testing;
    const Wire = struct {
        storage: [tidal_parser_size()]u8 = undefined,
        event: [6]u32 = @splat(0),
        fn send(w: *@This(), bytes: []const u8) usize {
            var count: usize = 0;
            for (bytes) |b| {
                count += tidal_parser_step(&w.storage, b, &w.event);
                while (tidal_parser_step(&w.storage, 256, &w.event) != 0) count += 1;
            }
            return count;
        }
        fn retire(w: *@This()) !void {
            const before = w.event;
            try t.expectEqual(0, tidal_parser_step(&w.storage, 258, &w.event));
            try t.expectEqual(before, w.event);
        }
    };
    var w: Wire = .{};
    try t.expectEqual(1, tidal_parser_reset(&w.storage));
    const press = "\x1b[<0;3;4M";
    const drag = "\x1b[<32;2;4M";
    const release = "\x1b[<0;2;4m";
    const wheel = "\x1b[<65;2;4M";
    for (1..press.len) |i| {
        try t.expectEqual(0, w.send(press[0..i]));
        try w.retire();
        try w.retire();
        try t.expectEqual(0, w.send(press[i..]));
        try t.expectEqual(0, w.send(drag));
        try t.expectEqual(1, w.send(wheel));
        try t.expectEqual(0, w.send(release));
        try t.expectEqual(2, w.send(press ++ release));
    }
    // Without begin_read there is no way to tell whether a subsequent
    // Enter belongs to this read. Leave that decision to the raw caller.
    try t.expectEqual(0, w.send(press[0..6]));
    try w.retire();
    try t.expectEqual(2, w.send(press[6..] ++ release ++ "\r\n"));
    try t.expectEqual(0, tidal_parser_step(&w.storage, 259, &w.event));
    try t.expectEqual(1, w.send(press ++ drag ++ release ++ wheel ++ "\r"));
    try t.expectEqual(1, tidal_parser_reset(&w.storage));
    try t.expectEqual(1, w.send(press ++ drag[0..6]));
    try w.retire();
    try t.expectEqual(0, w.send(drag[6..]));
    try t.expectEqual(0, w.send(release[0..5]));
    try w.retire();
    try t.expectEqual(1, w.send(release[5..]));
    try t.expectEqual(2, std.mem.littleToNative(u32, w.event[0]));
    try t.expectEqual(@intFromEnum(input.MouseKind.release), std.mem.littleToNative(u32, w.event[2]));

    try t.expectEqual(0, w.send("\x1b["));
    try w.retire();
    try t.expectEqual(1, w.send("A"));
    try t.expectEqual(1, std.mem.littleToNative(u32, w.event[0]));
    try t.expectEqual(@intFromEnum(input.Code.up), std.mem.littleToNative(u32, w.event[1]));
    try t.expectEqual(0, w.send("\x1b[20"));
    try w.retire();
    try t.expectEqual(1 + press.len, w.send("0~" ++ press ++ "\x1b[201"));
    try w.retire();
    try t.expectEqual(1, w.send("~"));
    try t.expectEqual(6, std.mem.littleToNative(u32, w.event[0]));

    // A standalone decoder can retire a partial opener. Without read
    // markers it has no basis for rejecting a subsequent Enter.
    try t.expectEqual(0, w.send("\x1b[200"));
    const previous = w.event;
    try t.expectEqual(0, tidal_parser_step(&w.storage, 260, &w.event));
    try t.expectEqual(previous, w.event);
    try t.expectEqual(2, w.send("~stale\x1b[201~\r\n"));
    try t.expectEqual(1, std.mem.littleToNative(u32, w.event[0]));

    // Once the caller has received a begin, it can discard the tail
    // through the matching end. The next read belongs to the new owner.
    const ctx = tidal_create(8, 2) orelse return error.OutOfMemory;
    defer tidal_destroy(ctx);
    try t.expectEqual(1, beginParserRead(&w.storage, ctx));
    try t.expectEqual(2, w.send("\x1b[200~x"));
    try t.expectEqual(1, endParserRead(&w.storage, ctx));
    try t.expectEqual(0, tidal_parser_step(&w.storage, 260, &w.event));
    try t.expectEqual(1, beginParserRead(&w.storage, ctx));
    try t.expectEqual(2, w.send("y\x1b[201~\r\n"));
    try t.expectEqual(6, std.mem.littleToNative(u32, w.event[0]));
    try t.expectEqual(1, endParserRead(&w.storage, ctx));
    try t.expectEqual(1, beginParserRead(&w.storage, ctx));
    try t.expectEqual(1, w.send("\r"));
    try t.expectEqual(1, endParserRead(&w.storage, ctx));
}

// Validated packed draw calls. All records use little-endian words, so an
// unaligned JavaScript ArrayBuffer and native clients can share the same ABI.
export fn tidal_set_mode(handle: ?*Context, mode: u32) u32 {
    const ctx = handle orelse return 0;
    if (mode > 2) return 0;
    ctx.renderer.setMode(@enumFromInt(mode));
    return 1;
}
const BatchRecord = struct {
    op: u32,
    x: u32,
    y: u32,
    w: u32,
    h: u32,
    value: u32,
    fg: u32,
    bg: u32,
    attrs: u32,
    fn read(data: []const u8) @This() {
        var record: @This() = undefined;
        inline for (std.meta.fields(@This()), 0..) |field, i| @field(record, field.name) = std.mem.readInt(u32, data[i * 4 ..][0..4], .little);
        return record;
    }
};
export fn tidal_batch(handle: ?*Context, ptr: ?[*]const u8, count: u32, strings: ?[*]const u8, length: u32) u32 {
    const ctx = handle orelse return 0;
    if (count == 0) return 1;
    if (count > 16384 or length > max_text or (length != 0 and strings == null)) return 0;
    const records = ptr orelse return 0;
    const bytes = records[0 .. count * 36];
    // Preflight the whole list before drawing. Bound the total work, even for
    // repeated references to the same rectangle or text.
    var budget: usize = 16 * 1024 * 1024;
    for (0..count) |i| {
        const r = BatchRecord.read(bytes[36 * i ..]);
        const cost: usize = switch (r.op) {
            1 => region(ctx, r.x, r.y, r.w, r.h).w * region(ctx, r.x, r.y, r.w, r.h).h,
            2 => if (r.value <= length and r.h <= length - r.value) r.h else return 0,
            3 => @max(ctx.renderer.grid.w * 2, ctx.renderer.grid.h * 4),
            4 => region(ctx, r.x, r.y, r.w, 1).w,
            else => return 0,
        };
        if (cost > budget) return 0;
        budget -= cost;
    }
    for (0..count) |i| {
        const r = BatchRecord.read(bytes[36 * i ..]);
        switch (r.op) {
            1 => tidal_fill(ctx, r.x, r.y, r.w, r.h, r.value, r.fg, r.bg, r.attrs),
            2 => if (r.h != 0) {
                _ = tidal_text(ctx, r.x, r.y, r.w, strings.? + r.value, r.h, r.fg, r.bg, r.attrs);
            },
            3 => tidal_line(ctx, r.x, r.y, r.w, r.h, r.fg),
            4 => tidal_progress(ctx, r.x, r.y, r.w, r.value, r.fg, r.bg),
            else => unreachable,
        }
    }
    return 1;
}
test "batch validates all records before mutating and uses explicit byte lengths" {
    const ctx = tidal_create(20, 2) orelse return error.OutOfMemory;
    defer tidal_destroy(ctx);
    var raw: [72]u8 = @splat(0);
    raw[0] = 1;
    raw[12] = 5;
    raw[16] = 1;
    raw[20] = '*';
    raw[36] = 2;
    raw[40] = 1;
    raw[48] = 5;
    raw[52] = 4;
    try std.testing.expectEqual(0, tidal_batch(ctx, &raw, 2, "猫", 3));
    try std.testing.expect(ctx.renderer.canvas().get(0, 0).cp == ' ');
    raw[52] = 3;
    try std.testing.expectEqual(1, tidal_batch(ctx, &raw, 2, "猫", 3));
    try std.testing.expect(ctx.renderer.canvas().get(0, 0).cp == '*' and ctx.renderer.canvas().get(1, 0).cp == '猫');
    try std.testing.expect(tidal_set_mode(ctx, 3) == 0 and tidal_set_mode(ctx, 2) == 1);
    try std.testing.expect(tidal_batch(ctx, &raw, 20000, null, 0) == 0);
}

const snapshot = @import("snapshot.zig");

/// Query with null and 0, then copy into caller storage. Never modifies
/// borrowed output or diff state. No partial writes on insufficient space.
export fn tidal_snapshot(handle: ?*Context, dest: ?[*]u8, capacity: u32) u32 {
    const ctx = handle orelse return failed;
    var preview = ctx.preview() catch return failed;
    defer if (preview) |*g| g.deinit();
    const grid = if (preview) |*g| g else &ctx.renderer.grid;
    const ptr = dest orelse return @intCast(snapshot.length(grid));
    return @intCast(snapshot.copy(grid, ptr[0..capacity]));
}

export fn tidal_snapshot_svg(handle: ?*Context, vector_dots: u32, dest: ?[*]u8, capacity: u32) u32 {
    const ctx = handle orelse return failed;
    if (vector_dots > 1) return failed;
    var preview = ctx.preview() catch return failed;
    defer if (preview) |*g| g.deinit();
    const grid = if (preview) |*g| g else &ctx.renderer.grid;
    const options = snapshot.SvgOptions{ .mode = ctx.renderer.mode, .vector_dots = vector_dots == 1 };
    const buf = if (dest) |ptr| ptr[0..capacity] else null;
    return @import("abi_snapshot.zig").svg(grid, options, buf) catch failed;
}

test "ABI snapshots are independent of ANSI output and reject short buffers atomically" {
    const ctx = tidal_create(3, 1).?;
    defer tidal_destroy(ctx);
    _ = tidal_text(ctx, 0, 0, 3, "海!", 4, 0xffffff, 0, 0);
    try std.testing.expectEqual(4, tidal_snapshot(ctx, null, 0));
    var buf = [_]u8{0} ** 4;
    try std.testing.expectEqual(4, tidal_snapshot(ctx, &buf, 3));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, &buf);
    try std.testing.expect(tidal_render(ctx) > 0);
    const borrowed = tidal_output(ctx);
    try std.testing.expectEqual(4, tidal_snapshot(ctx, &buf, 4));
    try std.testing.expectEqualStrings("海!", &buf);
    try std.testing.expect(borrowed == tidal_output(ctx));
    try std.testing.expectEqual(0, tidal_render(ctx));
    try std.testing.expectEqual(failed, tidal_snapshot(null, null, 0));
}

test "SVG copies are atomic and preserve ANSI and the active color mode" {
    const t = std.testing;
    const ctx = tidal_create(6, 1).?;
    defer tidal_destroy(ctx);
    _ = tidal_text(ctx, 0, 0, 6, "<&海⠁", "<&海⠁".len, 0x123456, 0x456789, 0);
    try t.expect(tidal_render(ctx) > 0);
    const borrowed = tidal_output(ctx);
    var buf: [2048]u8 = @splat(0xcc);
    try t.expectEqual(failed, tidal_snapshot_svg(null, 0, null, 0));
    try t.expectEqual(failed, tidal_snapshot_svg(ctx, 2, &buf, buf.len));
    const n = tidal_snapshot_svg(ctx, 1, null, 0);
    try t.expect(n > 0 and n < buf.len);
    try t.expectEqual(n, tidal_snapshot_svg(ctx, 1, &buf, n - 1));
    try t.expect(std.mem.allEqual(u8, &buf, 0xcc));
    try t.expectEqual(n, tidal_snapshot_svg(ctx, 1, &buf, n));
    try t.expectEqual(0xcc, buf[n]);
    for ([_][]const u8{ "&lt;&amp;", "海", "<circle ", "#123456", "#456789" }) |piece|
        try t.expect(std.mem.indexOf(u8, buf[0..n], piece) != null);
    try t.expect(borrowed == tidal_output(ctx));
    try t.expectEqual(0, tidal_render(ctx));
    try t.expectEqual(1, tidal_set_mode(ctx, 2));
    const m = tidal_snapshot_svg(ctx, 0, &buf, buf.len);
    try t.expect(std.mem.indexOf(u8, buf[0..m], "#123456") == null);
    try t.expect(std.mem.indexOf(u8, buf[0..m], "⠁") != null);
    try t.expect(tidal_render(ctx) > 0);
}

test "overlay ABI preserves text when pixels are unavailable, invalid or obscured" {
    const t = std.testing;
    const ctx = tidal_create(4, 1).?;
    defer tidal_destroy(ctx);
    const area = draw_abi.Rect{ .x = 1, .y = 0, .w = 4, .h = 1 };
    _ = tidal_text(ctx, 1, 0, 3, "Esc", 3, 0xffffff, 0, 0);
    const grid = &ctx.renderer.grid;
    const before = grid.cells[0..4].*;
    var metrics: OverlayMetrics = undefined;
    @memset(std.mem.asBytes(&metrics), 0xaa);
    try t.expectEqual(0, tidal_overlay_size(ctx, &area, &metrics));
    try t.expect(std.mem.allEqual(u8, std.mem.asBytes(&metrics), 0xaa));

    const q = ctx.prepare(.{ .w = 40, .h = 20 }).?;
    q.ticket = draw_ticket.load(.monotonic);
    try t.expectEqual(1, tidal_overlay_size(ctx, &area, &metrics));
    try t.expectEqual(OverlayMetrics{ .width = 30, .height = 20, .cell_w = 10, .cell_h = 20 }, metrics);
    const data = [_]u8{77} ** (30 * 20 * 3);
    try t.expectEqual(0, tidal_overlay_rgb(ctx, &area, null, data.len, 30, 20, 0));
    try t.expectEqual(0, tidal_overlay_rgb(ctx, &area, &data, data.len - 1, 30, 20, 0));
    try t.expectEqual(0, tidal_overlay_rgb(ctx, &area, &data, data.len, 20, 30, 0));
    try t.expectEqual(0, tidal_overlay_rgb(ctx, &area, &data, data.len, 30, 20, 0x1000000));
    try t.expectEqual(0, q.used);
    try t.expectEqual(1, tidal_overlay_rgb(ctx, &area, &data, data.len, 30, 20, 0));
    try t.expectEqualSlices(core.Cell, &before, grid.cells);
    _ = tidal_text(ctx, 3, 0, 1, "!", 1, 0xffffff, 0, 0);
    try t.expect(q.takeVisible(grid, 0, true) == null);
    var text: [4]u8 = undefined;
    try t.expectEqual(4, tidal_snapshot(ctx, &text, text.len));
    try t.expectEqualStrings(" Es!", &text);
}

test "text and SVG previews keep overlays intact and queued graphics available to the presenter" {
    const t = std.testing;
    const ctx = tidal_create(5, 1).?;
    defer tidal_destroy(ctx);
    const q = ctx.prepare(.{ .w = 50, .h = 20 }).?;
    const grid = &ctx.renderer.grid;
    var plain: [128]u8 = undefined;
    var svg: [2048]u8 = undefined;
    try t.expectEqual(5, tidal_snapshot(ctx, null, 0));
    try t.expect(q.active);
    const red = image.Image{ .w = 1, .h = 1, .bytes = &.{ 255, 0, 0 } };
    q.draw(grid.canvas().view(.{ .w = 2, .h = 1 }), red, .{ .fit = .stretch });
    q.draw(grid.canvas().view(.{ .x = 2, .w = 3, .h = 1 }), red, .{ .fit = .stretch });
    _ = tidal_text(ctx, 3, 0, 2, "海", "海".len, 0x123456, 0, 0);
    grid.markClean();
    const tag = grid.cells[0];
    const len = tidal_snapshot(ctx, &plain, plain.len);
    try t.expect(std.mem.endsWith(u8, plain[0..len], "海"));
    const n = tidal_snapshot_svg(ctx, 1, &svg, svg.len);
    try t.expect(std.mem.indexOf(u8, svg[0..n], "#ff0000") != null);
    try t.expect(std.mem.indexOf(u8, svg[0..n], "海") != null);
    try t.expect(q.active and q.used == 2);
    try t.expect(tag.eql(grid.cells[0]));
    try t.expectEqual(core.Dirty{}, grid.rows);
    const placement = q.take(grid, 0, true).?;
    try t.expectEqual(2, placement.area.w);
    try t.expect(q.take(grid, 1, true) == null);
}

// Internal bridge for the matching Node package. The core has no host imports.
// Process each slot once, then release the batch before committing the ANSI diff.
comptime {
    if (builtin.target.cpu.arch.isWasm()) {
        @export(&setEditorCursor, .{ .name = "_tidal_set_editor_cursor" });
        @export(&imageInput, .{ .name = "_tidal_images_input" });
        @export(&beginImages, .{ .name = "_tidal_images_begin" });
        @export(&beginExactImages, .{ .name = "_tidal_images_begin_exact" });
        @export(&imagesRepainted, .{ .name = "_tidal_images_repainted" });
        @export(&takeImage, .{ .name = "_tidal_images_at" });
        @export(&takeVisibleImage, .{ .name = "_tidal_images_visible" });
        @export(&endImages, .{ .name = "_tidal_images_end" });
        @export(&hostSize, .{ .name = "_tidal_host_size" });
        @export(&hostReset, .{ .name = "_tidal_host_reset" });
        @export(&hostResize, .{ .name = "_tidal_host_resize" });
        @export(&hostStep, .{ .name = "_tidal_host_step" });
        @export(&hostPoll, .{ .name = "_tidal_host_poll" });
    }
}

fn setEditorCursor(handle: ?*Context, x: u32, y: u32, visible: u32) callconv(.c) u32 {
    if (visible != 1) return tidal_set_text_cursor(handle, x, y, visible);
    const ctx = handle orelse return 0;
    const c = ctx.renderer.canvas();
    if (x >= c.w or y >= c.h or c.get(x, y).cp == 0) return 0;
    c.setEditorCursor(x, y);
    return 1;
}

// Optional Node input channel. Keep the ABI 1 six-word parser unchanged.
// JavaScript owns a hostSize() byte block and 64 separate output bytes.
// No storage or clock is borrowed between calls.
const HostInput = @import("host_input.zig").Host;

fn hostSize() callconv(.c) u32 {
    return @sizeOf(HostInput);
}

fn hostReset(ptr: ?*align(1) HostInput, mode: u32) callconv(.c) u32 {
    const host = ptr orelse return 0;
    host.* = .{ .origin = switch (mode) {
        0 => null,
        1 => 0,
        2 => 1,
        else => return 0,
    } };
    return 1;
}

fn hostResize(ptr: ?*align(1) HostInput, cols: u32, rows: u32) callconv(.c) u32 {
    const storage = ptr orelse return 0;
    if (cols > 65535 or rows > 65535) return 0;
    var host = storage.*;
    host.resize(@intCast(cols), @intCast(rows));
    storage.* = host;
    return 1;
}

fn hostStep(ptr: ?*align(1) HostInput, action: u32, out: ?*align(1) [10]u32) callconv(.c) u32 {
    const storage = ptr orelse return 0;
    const words = out orelse return 0;
    var host = storage.*;
    const result = host.step(action);
    storage.* = host;
    var data: [10]u32 = @splat(0);
    switch (result orelse return 0) {
        .changed => data[0] = 7,
        .event => |e| {
            data[0..6].* = eventWords(e);
            if (e == .mouse) {
                if (e.mouse.pixel) |px| data[6..10].* = .{ px.x, px.y, px.cell_w, px.cell_h };
            }
        },
    }
    for (data, 0..) |word, i| words[i] = std.mem.nativeToLittle(u32, word);
    return 1;
}

fn hostPoll(ptr: ?*align(1) HostInput, now_ms: f64, out: ?*[64]u8) callconv(.c) u32 {
    const storage = ptr orelse return 0;
    const dst = out orelse return 0;
    if (!(now_ms >= 0 and now_ms < 1.8e13)) return 0;
    var host = storage.*;
    const update = host.poll(@intFromFloat(now_ms * std.time.ns_per_ms));
    storage.* = host;
    const words = [_]u32{ update.cell.w, update.cell.h, update.delay_ms, @intFromBool(update.touched), @intCast(update.used) };
    for (words, 0..) |word, i| std.mem.writeInt(u32, dst[i * 4 ..][0..4], word, .little);
    @memcpy(dst[20..][0..update.used], update.bytes[0..update.used]);
    return 1;
}

fn imageInput(handle: ?*Context, n: u32, reuse: u32) callconv(.c) ?[*]u8 {
    const ctx = handle orelse return null;
    const q = ctx.currentPictures() orelse return null;
    return (q.reserveSource(n, reuse != 0) orelse return null).ptr;
}

fn beginImages(handle: ?*Context, w: u32, h: u32) callconv(.c) u32 {
    const ctx = handle orelse return 0;
    if ((w == 0) != (h == 0) or w > 65535 or h > 65535) return 0;
    _ = ctx.prepare(if (w == 0) null else .{ .w = w, .h = h }) orelse return 0;
    return 1;
}

fn beginExactImages(handle: ?*Context, w: u32, h: u32) callconv(.c) u32 {
    const ctx = handle orelse return 0;
    if (w == 0 or h == 0 or w > 65535 or h > 65535) return 0;
    const q = ctx.prepare(.{ .w = w, .h = h }) orelse return 0;
    q.exact = true;
    return 1;
}

fn imagesRepainted(handle: ?*const Context) callconv(.c) u32 {
    return @intFromBool((handle orelse return 0).renderer.repainted);
}

fn takeImage(handle: ?*Context, index: u32, out: ?*[6]u32) callconv(.c) ?[*]const u8 {
    const ctx = handle orelse return null;
    const q = ctx.pictures orelse return null;
    const dst = out orelse return null;
    const item = q.take(&ctx.renderer.grid, index, ctx.renderer.mode != .mono) orelse return null;
    return writeImageInfo(item, dst);
}

fn writeImageInfo(item: images.Placement, dst: *[6]u32) [*]const u8 {
    const area = item.area;
    for ([_]usize{ area.x, area.y, area.w, area.h, item.source.w, item.source.h }, 0..) |word, i|
        dst[i] = std.mem.nativeToLittle(u32, @intCast(word));
    return item.source.bytes.ptr;
}

const image_info_words = 7 + 4 * @import("image_visibility.zig").limit;
fn takeVisibleImage(handle: ?*Context, index: u32, out: ?*[image_info_words]u32) callconv(.c) ?[*]const u8 {
    const ctx = handle orelse return null;
    const q = ctx.pictures orelse return null;
    const dst = out orelse return null;
    const item = q.takeVisible(&ctx.renderer.grid, index, ctx.renderer.mode != .mono) orelse return null;
    dst[6] = std.mem.nativeToLittle(u32, @intCast(item.visible.len));
    for (item.visible, 0..) |r, j| {
        for ([_]usize{ r.x, r.y, r.w, r.h }, 0..) |word, i|
            dst[7 + j * 4 + i] = std.mem.nativeToLittle(u32, @intCast(word));
    }
    return writeImageInfo(item, dst[0..6]);
}

fn endImages(handle: ?*Context) callconv(.c) void {
    if (handle) |ctx| ctx.resolve();
}

// Optional native ABI extension. Keep the portable Wasm renderer free of I/O.
const Session = @import("native_app.zig").Session;
const panes = @import("panes.zig");
const terminal = @import("terminal.zig");
const Waker = @import("waker.zig");
var active_session = std.atomic.Value(bool).init(false);
// Only the single owner of active_session accesses this counter. Avoid
// retaining a context address across calls: it could be freed and reused.
var terminal_frame: u64 = 0;
// The session is the sole writer. A different thread can measure or paint
// its own off-screen surface left over from an abandoned frame. Compare
// only the generation, without sharing any session or surface pointers.
var draw_ticket = std.atomic.Value(usize).init(0);

fn advanceDraw() void {
    const next = draw_ticket.load(.monotonic) +% 1;
    draw_ticket.store(@max(next, 1), .monotonic);
}

comptime {
    _ = @import("split_ffi.zig");
    _ = @import("trace_ffi.zig");
    _ = @import("scale_ffi.zig");
    _ = @import("interaction_ffi.zig");
    _ = @import("motion_ffi.zig");
    _ = @import("grid_ffi.zig");
    _ = @import("diff_ffi.zig");
    _ = @import("textarea_ffi.zig");
    _ = @import("picker_ffi.zig");
    _ = @import("document_ffi.zig");
    _ = @import("style_ffi.zig");
    _ = @import("workspace_ffi.zig");
    _ = @import("hints_ffi.zig");
    _ = @import("form_ffi.zig");
    _ = @import("popup_ffi.zig");
    _ = @import("tiles_ffi.zig");
    _ = @import("arrange_ffi.zig");
    _ = @import("search_ffi.zig");
    if (!builtin.target.cpu.arch.isWasm()) {
        _ = @import("native_widgets.zig");
        _ = @import("native_field.zig");
        _ = @import("native_focus.zig");
        @export(&beginParserRead, .{ .name = "tidal_parser_begin_read" });
        @export(&endParserRead, .{ .name = "tidal_parser_end_read" });
        _ = @import("native_review.zig");
        @export(&pickApp, .{ .name = "tidal_pick" });
        @export(&pickAppOptions, .{ .name = "tidal_pick_ex" });
        @export(&pickWithWaker, .{ .name = "tidal_pick_with_waker" });
        @export(&pickMany, .{ .name = "tidal_pick_many" });
        @export(&createTestScreen, .{ .name = "tidal_test_create" });
        @export(&test_screen.dispatch, .{ .name = "tidal_test_dispatch" });
        @export(&test_screen.advance, .{ .name = "tidal_test_advance" });
        @export(&test_screen.beginDraw, .{ .name = "tidal_test_begin_draw" });
        @export(&test_screen.endDraw, .{ .name = "tidal_test_end_draw" });
        @export(&openApp, .{ .name = "tidal_app_open" });
        @export(&terminalMode, .{ .name = "tidal_terminal_mode" });
        @export(&liveSize, .{ .name = "tidal_live_size" });
        @export(&openAppOptions, .{ .name = "tidal_app_open_ex" });
        @export(&openAppInto, .{ .name = "tidal_app_open_into" });
        @export(&nextStep, .{ .name = "tidal_app_next" });
        @export(&nextWithWaker, .{ .name = "tidal_app_next_with_waker" });
        @export(&pollStep, .{ .name = "tidal_app_poll" });
        @export(&mousePixels, .{ .name = "tidal_app_mouse_pixels" });
        @export(&createWaker, .{ .name = "tidal_waker_create" });
        @export(&notifyWaker, .{ .name = "tidal_waker_notify" });
        @export(&destroyWaker, .{ .name = "tidal_waker_destroy" });
        @export(&appImages, .{ .name = "tidal_app_images" });
        @export(&prepareAppFrame, .{ .name = "tidal_app_prepare_frame" });
        @export(&prepareSixelFrame, .{ .name = "tidal_app_prepare_sixel_frame" });
        @export(&appFrameInfo, .{ .name = "tidal_frame_info" });
        @export(&requestFrame, .{ .name = "tidal_request_frame" });
        @export(&presentApp, .{ .name = "tidal_app_present" });
        @export(&requestStop, .{ .name = "tidal_app_request_stop" });
        @export(&watchSignals, .{ .name = "tidal_app_watch_signals" });
        @export(&closeApp, .{ .name = "tidal_app_close" });
    }
}

fn liveSize(stream: u32, out: ?*align(1) [2]u32) callconv(.c) u32 {
    const dst = out orelse return 0;
    const file = switch (stream) {
        1 => std.io.getStdOut(),
        2 => std.io.getStdErr(),
        else => return 0,
    };
    const size = terminal.liveSize(file) orelse return 0;
    dst.* = .{ @intCast(size.w), @intCast(size.h) };
    return 1;
}

test "output-only size rejects other descriptors and keeps a missing result untouched" {
    if (builtin.target.cpu.arch.isWasm()) return;
    var wh = [2]u32{ 77, 31 };
    try std.testing.expectEqual(0, liveSize(0, &wh));
    try std.testing.expectEqual(0, liveSize(3, &wh));
    try std.testing.expectEqual(0, liveSize(2, null));
    try std.testing.expectEqual([2]u32{ 77, 31 }, wh);
}

fn terminalMode() callconv(.c) u32 {
    return @intFromEnum(@import("app.zig").Capabilities.detect().mode);
}

fn openApp(mouse: u32, tick_ms: u32) callconv(.c) ?*Session {
    return openAppOptions(mouse, tick_ms, 0, 0);
}

fn openAppOptions(mouse: u32, tick_ms: u32, flags: u32, inline_rows: u32) callconv(.c) ?*Session {
    return openSession(mouse, tick_ms, flags, inline_rows, null);
}

const focused_input_flag: u32 = 0x80;
const max_redraw_fps_mask: u32 = 0xff0000;

// Keep terminal and in-memory programs on one option contract.
fn appOptions(mouse: u32, flags: u32, inline_rows: u32) ?@import("app.zig").Options {
    if (mouse > 1 or inline_rows > 8192 or (inline_rows != 0 and mouse != 0)) return null;
    const max_redraw_fps = (flags & max_redraw_fps_mask) >> 16;
    if (max_redraw_fps > 240 or flags & ~(max_redraw_fps_mask | 0xf71 | focused_input_flag) != 0) return null;
    if (flags & 0xf00 != 0 and mouse == 0) return null;
    const pixels: @import("terminal.zig").MousePixels = switch (flags & 0xe00) {
        0 => .off,
        0x200 => .auto,
        0x400 => .zero_based,
        0x800 => .one_based,
        else => return null,
    };
    return .{
        .quit_on_ctrl_c = flags & 0x10 == 0,
        .max_redraw_fps = @intCast(max_redraw_fps),
        .focused_input = flags & focused_input_flag != 0,
        .terminal = .{
            .focus = true,
            .mouse = mouse == 1,
            .hover = flags & 0x100 != 0,
            .mouse_pixels = pixels,
            .controlling_tty = flags & 1 != 0,
            .standalone = flags & 0x20 != 0,
            .interrupt_paste = flags & 0x40 != 0,
            .inline_rows = @intCast(inline_rows),
        },
    };
}

fn createTestScreen(w: u32, h: u32, mouse: u32, tick_ms: u32, flags: u32, inline_rows: u32) callconv(.c) ?*Context {
    const options = appOptions(mouse, flags, inline_rows) orelse return null;
    if (h > 8192) return null;
    const ctx = tidal_create(w, if (inline_rows == 0) h else @min(h, inline_rows)) orelse return null;
    const driver = allocator.create(test_screen.Driver) catch {
        tidal_destroy(ctx);
        return null;
    };
    driver.* = test_screen.Driver.init(options, tick_ms);
    ctx.test_driver = driver;
    return ctx;
}

fn openSession(mouse: u32, tick_ms: u32, flags: u32, inline_rows: u32, cancel: ?*Waker) ?*Session {
    const options = appOptions(mouse, flags, inline_rows) orelse return null;
    if (active_session.swap(true, .acquire)) return null;
    const session = allocator.create(Session) catch {
        active_session.store(false, .release);
        return null;
    };
    session.initManagedInto(options, tick_ms, cancel) catch {
        allocator.destroy(session);
        active_session.store(false, .release);
        return null;
    };
    return session;
}

// A runtime may deliver a pending exception as the foreign call returns,
// before the caller can store a return value. Publish both handles directly
// to slots that the caller has already arranged to clean up.
fn openAppInto(mouse: u32, tick_ms: u32, flags: u32, inline_rows: u32, out: ?*?*Session, wake_out: ?*?*Waker) callconv(.c) u32 {
    const slot = out orelse return 0;
    if (slot.* != null) return 0;
    var wake: ?*Waker = null;
    if (wake_out) |dest| {
        if (@intFromPtr(slot) == @intFromPtr(dest) or dest.* != null) return 0;
        wake = createWaker() orelse return 0;
    }
    const app = openAppOptions(mouse, tick_ms, flags, inline_rows) orelse {
        if (wake) |w| destroyWaker(w);
        return 0;
    };
    if (wake_out) |dest| dest.* = wake;
    slot.* = app;
    return 1;
}

fn createWaker() callconv(.c) ?*Waker {
    const w = allocator.create(Waker) catch return null;
    w.* = Waker.init() catch {
        allocator.destroy(w);
        return null;
    };
    return w;
}

fn notifyWaker(handle: ?*Waker) callconv(.c) u32 {
    const w = handle orelse return 0;
    w.notify() catch return 0;
    return 1;
}

fn destroyWaker(handle: ?*Waker) callconv(.c) void {
    const w = handle orelse return;
    w.deinit();
    allocator.destroy(w);
}

fn nextStep(handle: ?*Session, redraw: u32, out: ?*[6]u32) callconv(.c) u32 {
    return nextWithWaker(handle, redraw, out, null);
}

fn nextWithWaker(handle: ?*Session, redraw: u32, out: ?*[6]u32, waker: ?*Waker) callconv(.c) u32 {
    return sessionStep(handle, redraw, out, waker, null);
}

fn pollStep(handle: ?*Session, redraw: u32, out: ?*[6]u32, waker: ?*Waker, timeout_ms: u32) callconv(.c) u32 {
    return sessionStep(handle, redraw, out, waker, timeout_ms);
}

// Both pull sessions and one-call pickers use zero for a normal exit.
// Discard paste bytes after an explicit recovery gesture.
fn sessionFailure(session: *Session, err: anyerror) u32 {
    if (err == error.PasteInterrupted or terminal.stopRequested(&session.tty)) return 0;
    return failed;
}

fn sessionStep(handle: ?*Session, redraw: u32, out: ?*[6]u32, waker: ?*Waker, timeout_ms: ?u32) u32 {
    const session = handle orelse return failed;
    session.mouse_pixel = null;
    const dst = out orelse return failed;
    if (redraw > 1) return failed;
    // A host can change keyboard focus between polls without painting.
    if (session.input_surface) |life| life.observe(session);
    const step = (session.poll(redraw == 1, waker, timeout_ms) catch |err|
        return sessionFailure(session, err)) orelse return 5;
    const words: [6]u32 = switch (step) {
        .done => return 0,
        .event => |e| blk: {
            if (e == .mouse) session.mouse_pixel = e.mouse.pixel;
            break :blk eventWords(e);
        },
        .tick => return 2,
        .wake => return 4,
        .draw => |size| .{ @intCast(size.w), @intCast(size.h), 0, 0, 0, 0 },
    };
    for (words, 0..) |word, i| dst[i] = std.mem.nativeToLittle(u32, word);
    if (step == .event) return 1;
    advanceDraw();
    return 3;
}

fn mousePixels(handle: ?*Session, out: ?*[4]u32) callconv(.c) u32 {
    const session = handle orelse return 0;
    const pixel = session.mouse_pixel orelse return 0;
    const dst = out orelse return 0;
    for ([_]u32{ pixel.x, pixel.y, pixel.cell_w, pixel.cell_h }, 0..) |word, i|
        dst[i] = std.mem.nativeToLittle(u32, word);
    return 1;
}

fn appImages(handle: ?*Session, surface: ?*Context, protocol: u32) callconv(.c) u32 {
    return appImagesAt(handle, surface, protocol, null);
}

fn appImagesAt(handle: ?*Session, surface: ?*Context, protocol: u32, manual: ?terminal.Size) u32 {
    const session = handle orelse return 0;
    const ctx = surface orelse return 0;
    if (ctx.test_driver != null or protocol > @intFromEnum(panes.Protocol.sixel) or !session.drawing(&ctx.renderer)) return 0;
    ctx.resolve();
    // Hosts select a color mode inside the draw callback, after this call.
    // Test the current mode in draw_rgb and present, never the previous one.
    const enabled = panes.enabled(@enumFromInt(protocol), session.tty.options, .rgb) catch return 0;
    if (!enabled) return 1;
    // Low memory degrades to ordinary cells. Never retain a foreign pointer
    // or a cross-reference between a terminal session and a drawing surface.
    if (session.pictures == null) {
        const out = allocator.create(panes.Output) catch return 1;
        out.* = .{};
        session.pictures = out;
    }
    const q = ctx.prepare(panes.extent(&ctx.renderer, manual)) orelse return 1;
    q.exact = protocol == @intFromEnum(panes.Protocol.sixel);
    q.ticket = draw_ticket.load(.monotonic);
    return 1;
}

fn frameActive(ctx: *const Context) bool {
    if (ctx.test_driver) |driver| return driver.drawing;
    return ctx.frame_ticket != 0 and ctx.frame_ticket == draw_ticket.load(.monotonic);
}

fn prepareAppFrame(handle: ?*Session, surface: ?*Context, protocol: u32) callconv(.c) u32 {
    return prepareFrameAt(handle, surface, protocol, null);
}

fn prepareSixelFrame(handle: ?*Session, surface: ?*Context, cell_width: u32, cell_height: u32) callconv(.c) u32 {
    const cell = terminal.Size{ .w = cell_width, .h = cell_height };
    if (!panes.validCell(cell)) return 0;
    return prepareFrameAt(handle, surface, @intFromEnum(panes.Protocol.sixel), cell);
}

fn prepareFrameAt(handle: ?*Session, surface: ?*Context, protocol: u32, manual: ?terminal.Size) u32 {
    if (appImagesAt(handle, surface, protocol, manual) != 1) return 0;
    const session = handle.?;
    const ctx = surface.?;
    if (!frameActive(ctx)) ctx.requested_fps = 0;
    ctx.frame_ticket = draw_ticket.load(.monotonic);
    ctx.frame_info = .{
        .seconds = @as(f64, @floatFromInt(session.frame_start)) / std.time.ns_per_s,
        .focused = @intFromBool(session.loop.frame.focused),
        .reduced_motion = @intFromBool(session.loop.frame.reduced_motion),
    };
    return 1;
}

fn appFrameInfo(surface: ?*const Context, out: ?*FrameInfo) callconv(.c) u32 {
    const ctx = surface orelse return 0;
    if (!frameActive(ctx)) return 0;
    (out orelse return 0).* = ctx.frame_info;
    return 1;
}

fn requestFrame(surface: ?*Context, fps: u32) callconv(.c) u32 {
    const ctx = surface orelse return failed;
    if (fps == 0 or fps > 240 or !frameActive(ctx)) return failed;
    if (ctx.frame_info.focused == 0 or ctx.frame_info.reduced_motion != 0) return 0;
    ctx.requested_fps = @max(ctx.requested_fps, @as(u16, @intCast(fps)));
    return 1;
}

fn observeSurface(session: *Session, ctx: *Context) void {
    if (session.input_surface != &ctx.lifetime) {
        if (session.input_surface) |old| {
            input_boundary.retire(&session.tty, true, true);
            old.release();
        }
        ctx.lifetime.retain();
        session.input_surface = &ctx.lifetime;
    }
    ctx.lifetime.observe(session);
}

fn presentApp(handle: ?*Session, surface: ?*Context) callconv(.c) u32 {
    const session = handle orelse return 0;
    const ctx = surface orelse return 0;
    if (ctx.test_driver != null) return 0;
    if (ctx.terminal_frame == 0 or ctx.terminal_frame != terminal_frame) session.invalidate();
    if (ctx.pictures) |q| {
        if (q.ticket != draw_ticket.load(.monotonic) or session.pictures == null) ctx.resolve();
    }
    session.loop.requested_fps = if (frameActive(ctx)) ctx.requested_fps else 0;
    observeSurface(session, ctx);
    session.presentWithImages(&ctx.renderer, ctx.pictures) catch |err| {
        session.invalidate();
        ctx.renderer.invalidate();
        // Shutdown may have interrupted a blocked write. The next poll
        // reports DONE and close still owns terminal and image cleanup.
        if (@as(anyerror, err) == error.TerminalStopped and terminal.stopRequested(&session.tty)) return 1;
        return 0;
    };
    terminal_frame +%= 1;
    if (terminal_frame == 0) terminal_frame = 1;
    ctx.terminal_frame = terminal_frame;
    // Invalidate even a second surface prepared during the same DRAW.
    advanceDraw();
    return 1;
}

fn requestStop(handle: ?*Session) callconv(.c) void {
    terminal.requestStop(&(handle orelse return).tty);
}

fn watchSignals(handle: ?*Session, fd: i32, stop_mask: u32) callconv(.c) u32 {
    return @intFromBool(terminal.watchSignals(&(handle orelse return 0).tty, fd, stop_mask));
}

fn closeApp(handle: ?*Session) callconv(.c) u32 {
    const session = handle orelse return 0;
    defer active_session.store(false, .release);
    advanceDraw();
    defer allocator.destroy(session);
    defer if (session.input_surface) |life| life.release();
    var ok: u32 = 1;
    if (session.pictures) |out| {
        // A suspended job has already handed the terminal to its shell.
        if (builtin.os.tag == .windows or !session.tty.suspended) {
            terminal.beginCleanup(&session.tty);
            out.close(terminal.frameWriter(&session.tty)) catch |err| {
                if (!session.tty.options.standalone or @as(anyerror, err) != error.WouldBlock) ok = 0;
            };
        } else out.sixel.deinit();
        allocator.destroy(out);
    }
    session.tty.restore() catch return 0;
    return ok;
}

fn pickApp(bytes: ?[*]const u8, len: u32, mode: u32) callconv(.c) u32 {
    return pickAppOptions(bytes, len, mode, 0, 0);
}

fn pickAppOptions(bytes: ?[*]const u8, len: u32, mode: u32, flags: u32, inline_rows: u32) callconv(.c) u32 {
    return pickWithWaker(bytes, len, mode, flags, inline_rows, null);
}

fn pickWithWaker(bytes: ?[*]const u8, len: u32, mode: u32, flags: u32, inline_rows: u32, cancel: ?*Waker) callconv(.c) u32 {
    return prompt(bytes, len, mode, flags, inline_rows, cancel, null);
}

fn pickMany(bytes: ?[*]const u8, len: u32, mode: u32, flags: u32, inline_rows: u32, cancel: ?*Waker, out: ?[*]u32, capacity: u32) callconv(.c) u32 {
    const dest = out orelse return failed;
    if (len == 0 or len > max_text) return failed;
    const labels = (bytes orelse return failed)[0..len];
    const count = std.mem.count(u8, labels, "\x00");
    if (count == 0 or count > 16384 or capacity < count) return failed;
    // Publish only once the terminal is restored. Cancellation, allocation
    // errors and even a failed close leave the host's buffer untouched.
    const result = allocator.alloc(u32, count) catch return failed;
    defer allocator.free(result);
    const n = prompt(bytes, len, mode, flags, inline_rows, cancel, result);
    if (n != failed) @memcpy(dest[0..n], result[0..n]);
    return n;
}

fn prompt(bytes: ?[*]const u8, len: u32, mode: u32, flags: u32, inline_rows: u32, cancel: ?*Waker, result_indices: ?[]u32) u32 {
    if (len == 0 or len > max_text or mode > 2 or flags & (0x10 | max_redraw_fps_mask) != 0) return failed;
    const labels = (bytes orelse return failed)[0..len];
    // A convenience prompt owns every action. There is no raw callback
    // that could legitimately need background keystrokes.
    const session = openSession(@intFromBool(inline_rows == 0), 0, flags | focused_input_flag, inline_rows, cancel) orelse return failed;
    const result = @import("native_app.zig").choose(session, allocator, labels, @enumFromInt(mode), cancel, result_indices) catch |err|
        sessionFailure(session, err);
    if (closeApp(session) != 1) return failed;
    return result;
}

test "manual ABI frames do not own the terminal or share a clock" {
    if (wasm) return;
    const t = std.testing;
    const ticket = draw_ticket.load(.monotonic);
    const active = active_session.load(.acquire);
    const a = createTestScreen(8, 3, 0, 0, 0, 2).?;
    defer tidal_destroy(a);
    const b = createTestScreen(8, 3, 1, 100, focused_input_flag, 0).?;
    defer tidal_destroy(b);
    try t.expectEqual(@as(usize, 2), a.renderer.grid.h);
    try t.expectEqual(@as(usize, 3), b.renderer.grid.h);

    try t.expectEqual(5, test_screen.advance(a, 250, 0));
    try t.expectEqual(2, test_screen.advance(b, 100, 1));
    try t.expectEqual(3, test_screen.beginDraw(a, 0));
    try t.expectEqual(3, test_screen.beginDraw(b, 0));
    var frame: FrameInfo = undefined;
    try t.expectEqual(1, appFrameInfo(a, &frame));
    try t.expectEqual(0.25, frame.seconds);
    try t.expectEqual(1, requestFrame(a, 20));
    try t.expectEqual(1, appFrameInfo(b, &frame));
    try t.expectEqual(0.1, frame.seconds);
    try t.expectEqual(0, requestFrame(b, 60));

    // Closing or cancelling the other frame must not revoke this one.
    try t.expectEqual(0, test_screen.endDraw(b, 0));
    try t.expectEqual(0, appFrameInfo(b, &frame));
    try t.expectEqual(1, appFrameInfo(a, &frame));
    try t.expectEqual(3, test_screen.beginDraw(b, 0));
    const bytes = test_screen.endDraw(a, 1);
    try t.expect(bytes != failed and bytes != 0);
    try t.expect(std.mem.startsWith(u8, tidal_output(a).?[0..bytes], "\r"));
    try t.expect(test_screen.endDraw(b, 1) != failed);
    try t.expectEqual(5, test_screen.advance(a, 49, 0));
    try t.expectEqual(5, test_screen.beginDraw(a, 0));
    try t.expectEqual(5, test_screen.advance(a, 1, 0));
    try t.expectEqual(3, test_screen.beginDraw(a, 0));
    try t.expectEqual(0, test_screen.endDraw(a, 1));
    try t.expectEqual(ticket, draw_ticket.load(.monotonic));
    try t.expectEqual(active, active_session.load(.acquire));
}

test "manual ABI keeps a deferred redraw across idle turns without requiring another request" {
    if (wasm) return;
    const t = std.testing;
    for ([_]u32{ 0, 1, 60, 240 }) |fps|
        try t.expectEqual(fps, appOptions(1, (fps << 16) | 0x100 | focused_input_flag, 0).?.max_redraw_fps);
    for (241..256) |fps|
        try t.expect(createTestScreen(8, 2, 0, 0, @as(u32, @intCast(fps)) << 16, 0) == null);
    try t.expect(appOptions(0, 1 << 15, 0) == null);
    try t.expect(appOptions(0, 1 << 24, 0) == null);

    const ctx = createTestScreen(8, 2, 0, 0, 60 << 16, 0).?;
    defer tidal_destroy(ctx);
    try t.expectEqual(3, test_screen.beginDraw(ctx, 0));
    try t.expect(test_screen.endDraw(ctx, 1) != failed);
    try t.expectEqual(5, test_screen.beginDraw(ctx, 1));
    try t.expectEqual(5, test_screen.advance(ctx, 16, 0));
    try t.expectEqual(5, test_screen.beginDraw(ctx, 0));
    try t.expectEqual(5, test_screen.advance(ctx, 1, 0));
    try t.expectEqual(3, test_screen.beginDraw(ctx, 0));
    try t.expectEqual(1, requestFrame(ctx, 240));
    try t.expect(test_screen.endDraw(ctx, 1) != failed);
    try t.expectEqual(5, test_screen.advance(ctx, 16, 0));
    try t.expectEqual(5, test_screen.beginDraw(ctx, 0));
    try t.expectEqual(5, test_screen.advance(ctx, 1000, 0));
    try t.expectEqual(3, test_screen.beginDraw(ctx, 0));
    try t.expect(test_screen.endDraw(ctx, 1) != failed);
    try t.expectEqual(5, test_screen.beginDraw(ctx, 1));
    try t.expectEqual(5, test_screen.advance(ctx, 16, 0));
    try t.expectEqual(5, test_screen.beginDraw(ctx, 0));
    try t.expectEqual(1, tidal_resize(ctx, 7, 2));
    try t.expectEqual(3, test_screen.beginDraw(ctx, 0));
    try t.expect(test_screen.endDraw(ctx, 1) != failed);
    try t.expectEqual(5, test_screen.advance(ctx, 1000, 0));
    try t.expectEqual(5, test_screen.beginDraw(ctx, 0));
}

test "manual ABI rejects invalid calls without consuming a frame" {
    if (wasm) return;
    const t = std.testing;
    try t.expect(createTestScreen(0, 2, 0, 0, 0, 0) == null);
    try t.expect(createTestScreen(2, 8193, 0, 0, 0, 1) == null);
    try t.expect(createTestScreen(2, 2, 1, 0, 0, 1) == null);
    try t.expect(createTestScreen(2, 2, 0, 0, 0x100, 0) == null);
    try t.expect(createTestScreen(2, 2, 1, 0, 0x600, 0) == null);
    const ctx = createTestScreen(8, 2, 1, 0, 0, 0).?;
    defer tidal_destroy(ctx);
    const plain = tidal_create(8, 2).?;
    defer tidal_destroy(plain);
    const none = [_]u32{0} ** 6;
    for ([_]?*Context{ null, plain }) |other| {
        try t.expectEqual(failed, test_screen.dispatch(other, &none));
        try t.expectEqual(failed, test_screen.advance(other, 0, 0));
        try t.expectEqual(failed, test_screen.beginDraw(other, 1));
        try t.expectEqual(failed, test_screen.endDraw(other, 1));
    }
    try t.expectEqual(failed, test_screen.endDraw(ctx, 1));
    try t.expectEqual(failed, test_screen.advance(ctx, 999, 2));
    try t.expectEqual(failed, test_screen.dispatch(ctx, null));
    try t.expectEqual(failed, test_screen.dispatch(ctx, &none));
    try t.expectEqual(failed, test_screen.beginDraw(ctx, 2));
    try t.expectEqual(3, test_screen.beginDraw(ctx, 0));
    var ctrl_c = eventWords(.{ .key = .{ .code = .char, .cp = 'c', .mods = .{ .ctrl = true } } });
    for (&ctrl_c) |*v| v.* = std.mem.nativeToLittle(u32, v.*);
    try t.expectEqual(failed, test_screen.dispatch(ctx, &ctrl_c));
    try t.expectEqual(failed, test_screen.advance(ctx, 1000, 0));
    try t.expectEqual(failed, test_screen.beginDraw(ctx, 0));
    try t.expectEqual(0, tidal_resize(ctx, 4, 2));
    try t.expectEqual(failed, test_screen.endDraw(ctx, 2));
    var f: FrameInfo = undefined;
    try t.expectEqual(1, appFrameInfo(ctx, &f));
    try t.expectEqual(0.0, f.seconds);
    try t.expectEqual(@as(usize, 8), ctx.renderer.grid.w);
    try t.expect(test_screen.endDraw(ctx, 1) != failed);
    try t.expectEqual(0, test_screen.dispatch(ctx, &ctrl_c));
    try t.expectEqual(0, test_screen.advance(ctx, 50, 0));
    try t.expectEqual(0, test_screen.beginDraw(ctx, 1));
}

test "extended ABI rejects unsupported settings without taking terminal ownership" {
    const t = std.testing;
    try t.expect(openAppOptions(1, 0, 0, 4) == null);
    try t.expect(openAppOptions(0, 0, 2, 0) == null);
    try t.expect(openAppOptions(0, 0, 0, 8193) == null);
    var session: ?*Session = null;
    var waker: ?*Waker = null;
    try t.expectEqual(0, openAppInto(0, 0, 0, 0, null, &waker));
    try t.expectEqual(0, openAppInto(0, 0, 0, 0, &session, @ptrCast(&session)));
    try t.expectEqual(0, openAppInto(1, 0, 0, 4, &session, &waker));
    try t.expect(session == null and waker == null);
    try t.expectEqual(failed, pickAppOptions("a\x00", 2, 2, 3, 0));
    var result = [_]u32{777};
    try t.expectEqual(failed, pickMany("a\x00b\x00", 4, 2, 0, 0, null, &result, 1));
    try t.expectEqual(failed, pickMany("a\x00", 2, 2, 0, 0, null, null, 1));
    try t.expectEqual(777, result[0]);
    try t.expect(!active_session.load(.acquire));
}

test "private editor cursor bridge validates leading cells and tracks occlusion" {
    const t = std.testing;
    const ctx = tidal_create(4, 1).?;
    defer tidal_destroy(ctx);
    var pos: [2]u32 = undefined;
    try t.expectEqual(2, tidal_text(ctx, 1, 0, 2, "海", "海".len, 1, 2, 0));
    try t.expectEqual(1, setEditorCursor(ctx, 1, 0, 1));
    try t.expectEqual(0, setEditorCursor(ctx, 2, 0, 1));
    try t.expectEqual(0, setEditorCursor(ctx, 4, 0, 1));
    try t.expectEqual(0, setEditorCursor(ctx, 0, 0, 2));
    try t.expectEqual(1, tidal_text_cursor(ctx, &pos));
    try t.expectEqual(1, tidal_text(ctx, 2, 0, 1, "x", 1, 1, 2, 0));
    try t.expectEqual(0, tidal_text_cursor(ctx, &pos));
    try t.expectEqual(1, setEditorCursor(ctx, 0, 0, 1));
    try t.expectEqual(1, setEditorCursor(ctx, 0, 0, 0));
    try t.expectEqual(0, tidal_text_cursor(ctx, &pos));
}

test "cell inspection expands all ten scalars and leaves output, cursor and image staging alone" {
    const t = std.testing;
    const ctx = tidal_create(10, 2).?;
    defer tidal_destroy(ctx);
    var cell = [_]u32{99} ** 14;
    var cursor = [_]u32{88} ** 2;
    try t.expectEqual(0, tidal_cell_at(ctx, 10, 0, &cell));
    try t.expectEqual(0, tidal_cell_at(null, 0, 0, &cell));
    try t.expectEqual(0, tidal_cell_at(ctx, 0, 0, null));
    try t.expectEqual([_]u32{99} ** 14, cell);
    try t.expectEqual(0, tidal_text_cursor(ctx, &cursor));
    try t.expectEqual([_]u32{88} ** 2, cursor);
    const msg = "👩🏻‍❤️‍💋‍👨🏾";
    try t.expectEqual(2, tidal_text(ctx, 3, 1, 2, msg, msg.len, 0x1188ab, 0x223344, 17));
    try t.expectEqual(1, tidal_set_text_cursor(ctx, 3, 1, 1));
    try t.expectEqual(0, tidal_set_text_cursor(ctx, 0, 2, 1));
    try t.expectEqual(0, tidal_set_text_cursor(ctx, 2, 0, 2));
    const n = tidal_render(ctx);
    try t.expect(n != 0 and n != failed);
    const borrowed = tidal_output(ctx).?;
    try t.expectEqual(1, tidal_text_cursor(ctx, &cursor));
    try t.expectEqual(std.mem.nativeToLittle(u32, 3), cursor[0]);
    try t.expectEqual(std.mem.nativeToLittle(u32, 1), cursor[1]);
    try t.expectEqual(1, tidal_cell_at(ctx, 3, 1, &cell));
    var it = std.unicode.Utf8View.initComptime(msg).iterator();
    for (cell[0..10]) |cp| try t.expectEqual(it.nextCodepoint().?, std.mem.littleToNative(u32, cp));
    for ([_]u32{ 2, 0x1188ab, 0x223344, 17 }, cell[10..]) |want, got| try t.expectEqual(want, std.mem.littleToNative(u32, got));
    try t.expectEqual(1, tidal_cell_at(ctx, 4, 1, &cell));
    for (cell[0..11]) |cp| try t.expectEqual(0, cp);
    try t.expect(borrowed == tidal_output(ctx).?);
    try t.expectEqual(0, tidal_render(ctx));
    try t.expectEqual(1, tidal_set_text_cursor(ctx, 2, 0, 1));
    try t.expect(tidal_render(ctx) > 0);
    try t.expectEqual(1, tidal_set_text_cursor(ctx, 100, 100, 0));
    try t.expectEqual(0, tidal_text_cursor(ctx, &cursor));
    const q = ctx.prepare(null).?;
    const c = ctx.renderer.canvas().view(.{ .w = 1, .h = 1 });
    q.draw(c, .{ .bytes = &.{ 255, 0, 0 }, .w = 1, .h = 1 }, .{});
    const saved = cell;
    try t.expectEqual(0, tidal_cell_at(ctx, 0, 0, &cell));
    try t.expectEqual(saved, cell);
    try t.expect(q.active and q.used == 1);
    try t.expectEqual(1, tidal_cell_at(ctx, 1, 0, &cell));
    try t.expect(q.active and q.used == 1);
}

test "indexed ANSI search flags select overlapping matches without exposing stale writes" {
    const t = std.testing;
    const bytes = "aba\x1b[31mba ABA";
    const line = tidal_ansi_index_create(bytes, bytes.len, 4).?;
    defer tidal_ansi_index_destroy(line);
    var hit: [2]u32 = .{ 99, 99 };
    for ([_]u32{ 0, 2, 0, 6 }, 0..) |start, flags| {
        try t.expectEqual(1, tidal_ansi_index_find_ex(line, "aba", 3, @intCast(flags), &hit));
        try t.expectEqualDeep([2]u32{ start, start + 3 }, hit);
    }
    try t.expectEqual(1, tidal_ansi_index_find_ex(line, "ABA", 3, 0, &hit));
    try t.expectEqualDeep([2]u32{ 6, 9 }, hit);
    try t.expectEqual(1, tidal_ansi_index_find_ex(line, "ABA", 3, 2, &hit));
    try t.expectEqualDeep([2]u32{ 0, 3 }, hit);
    try t.expectEqual(0, tidal_ansi_index_find_ex(line, "AbA", 3, 0, &hit));
    try t.expectEqual(0, tidal_ansi_index_find_ex(line, null, 0, 1, &hit));
    try t.expectEqual(failed, tidal_ansi_index_find_ex(line, null, 0, 4, &hit));
    try t.expectEqual(failed, tidal_ansi_index_find_ex(line, "aba", 3, 0x80000001, &hit));
    try t.expectEqual(failed, tidal_ansi_index_find_ex(line, "\xe2", 1, 3, &hit));
    try t.expectEqual(failed, tidal_ansi_index_find_ex(null, "aba", 3, 3, &hit));
    try t.expectEqualDeep([2]u32{ 0, 3 }, hit);
}

test "indexed ANSI owns only the first row and returns visible columns without changing the screen" {
    const t = std.testing;
    var bytes = "海\t\x1b]hidden\x07E\x1b[32mrr\x00or🌊\nignored".*;
    const line = tidal_ansi_index_create(&bytes, bytes.len, 4).?;
    defer tidal_ansi_index_destroy(line);
    @memset(&bytes, 'X');
    try t.expectEqual(11, tidal_ansi_index_width(line));
    var hit: [2]u32 = .{ 999, 999 };
    try t.expectEqual(1, tidal_ansi_index_find(line, "ERROR", 5, &hit));
    try t.expectEqualDeep([2]u32{ 4, 9 }, hit);
    for ([_][]const u8{ "hidden", "ignored", "" }) |q|
        try t.expectEqual(0, tidal_ansi_index_find(line, q.ptr, @intCast(q.len), &hit));
    try t.expectEqual(0, tidal_ansi_index_find(line, null, 0, &hit));
    try t.expectEqual(failed, tidal_ansi_index_find(line, "\xff", 1, &hit));
    try t.expectEqual(failed, tidal_ansi_index_find(line, "x", 513, &hit));
    try t.expectEqual(failed, tidal_ansi_index_find(line, "E", 1, null));
    try t.expectEqual(failed, tidal_ansi_index_find(line, null, 1, &hit));
    try t.expectEqualDeep([2]u32{ 4, 9 }, hit);
    const mark = hit ++ [3]u32{ 0x123456, 0x654321, 1 };
    for ([_]u32{ 5, 8 }) |w| {
        const ctx = tidal_create(w, 1).?;
        defer tidal_destroy(ctx);
        try t.expectEqual(w - 1, tidal_ansi_index_draw(ctx, line, 1, 0, 8, 1, 2, 0, 4, 0, 1, &mark));
        const c = ctx.renderer.canvas();
        try t.expectEqual(' ', c.get(0, 0).cp);
        try t.expectEqual('E', c.get(1, 0).cp);
        try t.expectEqual(0x123456, c.get(2, 0).style.fg);
        try t.expectEqual(0x654321, c.get(2, 0).style.bg);
        try t.expect(c.get(2, 0).style.attrs.bold);
        if (w == 5) try t.expectEqual('…', c.get(4, 0).cp) else try t.expectEqual(0x1f30a, c.get(6, 0).cp);
    }
}

test "indexed ANSI rejects bad arguments before writing, including empty and maximum sized input" {
    const t = std.testing;
    const ctx = tidal_create(4, 1).?;
    defer tidal_destroy(ctx);
    try t.expect(tidal_ansi_index_create(null, 1, 4) == null);
    try t.expect(tidal_ansi_index_create("x", max_text + 1, 4) == null);
    try t.expect(tidal_ansi_index_create("x", 1, 256) == null);
    tidal_ansi_index_destroy(null);
    try t.expectEqual(failed, tidal_ansi_index_width(null));
    const blank = tidal_ansi_index_create(null, 0, 0).?;
    defer tidal_ansi_index_destroy(blank);
    try t.expectEqual(0, tidal_ansi_index_width(blank));
    const msg = try t.allocator.alloc(u8, max_text);
    defer t.allocator.free(msg);
    @memset(msg, 'a');
    const line = tidal_ansi_index_create(msg.ptr, max_text, 255).?;
    defer tidal_ansi_index_destroy(line);
    try t.expectEqual(max_text, tidal_ansi_index_width(line));
    try t.expectEqual(failed, tidal_ansi_index_draw(ctx, line, 0, 0, 4, 1, 2, 0, 0, 3, 0, null));
    try t.expectEqual(failed, tidal_ansi_index_draw(ctx, line, 0, 0, 4, 1, 2, 0, 0, 0, 2, null));
    try t.expectEqual(failed, tidal_ansi_index_draw(ctx, line, 0, 0, 4, 1, 2, 0, 0, 0, 0, &.{ 1, 0, 3, 4, 0 }));
    try t.expectEqual(failed, tidal_ansi_index_draw(ctx, line, 0, 0, 4, 1, 2, 0, 0, 0, 0, &.{ 0, max_text + 1, 3, 4, 0 }));
    try t.expectEqual(0, tidal_ansi_index_draw(ctx, line, 0, 0, 4, 1, 2, 0, failed, 0, 0, null));
    try t.expectEqual(' ', ctx.renderer.canvas().get(0, 0).cp);
    try t.expectEqual(2, tidal_ansi_index_draw(ctx, line, 0, 0, 4, 1, 2, 0, max_text - 2, 2, 0, null));
}

test "ANSI C and Wasm entry points validate bounds before writing" {
    const t = std.testing;
    const ctx = tidal_create(10, 2).?;
    defer tidal_destroy(ctx);
    const msg = "\x1b[2J\x1b[1;38;2;0;255;0mA\t海\x1b[mB\nC";
    try t.expectEqual(7, tidal_ansi_width(msg, msg.len, 4));
    try t.expectEqual(failed, tidal_ansi_width(null, 1, 4));
    try t.expectEqual(failed, tidal_ansi_width(msg, 1048577, 4));
    try t.expectEqual(failed, tidal_ansi_width(null, 0, 256));
    try t.expectEqual(0, tidal_ansi_width(null, 0, 0));
    try t.expectEqual(failed, tidal_ansi_line(ctx, 2, 1, 8, msg, msg.len, 1, 2, 0, 0, 4, 3));
    try t.expectEqual(failed, tidal_ansi_line(ctx, 2, 1, 8, msg, msg.len, 1, 2, 0, 0, 256, 0));
    try t.expectEqual(failed, tidal_ansi_line(ctx, 2, 1, 8, null, 1, 1, 2, 0, 0, 4, 0));
    try t.expectEqual(' ', ctx.renderer.canvas().get(2, 1).cp);
    try t.expectEqual(3, tidal_ansi_line(ctx, 2, 1, 8, msg, msg.len, 1, 2, 0, 4, 4, 0));
    const wide = ctx.renderer.canvas().get(2, 1);
    try t.expect(wide.cp == '海' and wide.tail.wide and wide.style.fg == 0xff00 and wide.style.attrs.bold);
    try t.expectEqual(1, ctx.renderer.canvas().get(4, 1).style.fg);
}

test "the private Wasm bridge preserves parser byte alignment, bounds and little endian pointer data" {
    const t = std.testing;
    const Fixture = struct {
        fn packet(host: *align(1) HostInput, bytes: []const u8, out: *align(1) [10]u32) !void {
            for (bytes, 0..) |b, i| try t.expectEqual(@as(u32, @intFromBool(i == bytes.len - 1)), hostStep(host, b, out));
        }
    };
    var slab: [1 + hostSize() + 64 + 1]u8 align(8) = @splat(0xf1);
    const host: *align(1) HostInput = @ptrCast(&slab[1]);
    const wire: *[64]u8 = slab[1 + hostSize() ..][0..64];
    const out: *align(1) [10]u32 = @ptrCast(wire);
    try t.expect(hostReset(null, 0) == 0 and hostReset(host, 3) == 0);
    try t.expect(hostReset(host, 1) == 1);
    try t.expect(hostResize(host, 65536, 72) == 0);
    try t.expect(hostResize(host, 96, 24) == 1);
    for ([_]f64{ -1, std.math.nan(f64), std.math.inf(f64), 2e13 }) |v|
        try t.expect(hostPoll(host, v, wire) == 0);
    try t.expect(hostPoll(host, 0.2, wire) == 1);
    try t.expectEqualStrings("\x1b[16t", wire[20..25]);
    try t.expectEqual(1000, std.mem.readInt(u32, wire[8..12], .little));
    try Fixture.packet(host, "\x1b[6;21;10t", out);
    try t.expectEqual(7, std.mem.littleToNative(u32, out[0]));
    try t.expect(hostPoll(host, 1, wire) == 1);
    try t.expectEqual(10, std.mem.readInt(u32, wire[0..4], .little));
    try t.expectEqual(21, std.mem.readInt(u32, wire[4..8], .little));
    try Fixture.packet(host, "\x1b[?1016;2$y", out);
    try t.expect(hostPoll(host, 2, wire) == 1);
    try t.expectEqual(1, std.mem.readInt(u32, wire[12..16], .little));
    try Fixture.packet(host, "\x1b[?1016;1$y", out);
    try Fixture.packet(host, "\x1b[<0;14;44M", out);
    for ([_]u32{ 2, 0, 0, 0, 1, 2, 14, 44, 10, 21 }, 0..) |word, i|
        try t.expectEqual(word, std.mem.littleToNative(u32, out[i]));
    try Fixture.packet(host, "x", out);
    for (out[6..]) |value| try t.expectEqual(0, value);
    try t.expect(slab[0] == 0xf1 and slab[slab.len - 1] == 0xf1);
}

test "whole glyph fit predicts Canvas.text at every right edge" {
    const t = std.testing;
    var g = try core.Grid.init(t.allocator, 48, 1);
    defer g.deinit();
    const text = "A海e\u{301}👩‍💻ｶﾞ🇯🇵月🌊a️";
    for (0..g.w + 1) |w| {
        const fit = @import("unicode.zig").fitPrefix(text, w, false);
        const c = g.canvas().view(.{ .w = w, .h = 1 });
        try t.expectEqual(c.text(0, 0, text, .{}), fit.cells);
        try t.expectEqual(fit.cells, tidal_fitted_width(text.ptr, text.len, @intCast(w)));
        try t.expectEqual(fit.cells, core.width(text[0..fit.bytes]));
        const clipped = @import("unicode.zig").fitPrefix(text, w, true);
        try t.expect(clipped.cells <= w and (clipped.bytes == text.len or w == 0 or clipped.cells < w));
    }
    try t.expectEqual(0, tidal_fitted_width(null, 1, 3));
    try t.expectEqual(0, tidal_fitted_width("x", max_text + 1, 1));
}

test "excerpt drawing clips before measuring and rejects invalid styles without writing" {
    const t = std.testing;
    const ctx = tidal_create(5, 2) orelse return error.OutOfMemory;
    defer tidal_destroy(ctx);
    const c = ctx.renderer.canvas();
    c.put(3, 1, '#', .{});
    const area = draw_abi.Rect{ .x = 3, .y = 1, .w = 20, .h = 2 };
    const base = draw_abi.Style{ .fg = 0x123456, .bg = 0, .attrs = 0 };
    const accent = draw_abi.Style{ .fg = 0xffba44, .bg = 0, .attrs = 1 };
    var bad = accent;
    bad.attrs = 64;
    var out = std.mem.zeroes(ExcerptResult);
    out.cells = 99;
    const sentinel = out;
    try t.expectEqual(0, tidal_draw_excerpt(ctx, &area, "a海", 4, 1, 4, &base, &bad, &out));
    try t.expectEqual(0, tidal_draw_excerpt(ctx, &area, "a海", 4, 1, 4, null, &accent, &out));
    try t.expectEqual(0, tidal_draw_excerpt(ctx, &area, "a海", 4, 2, 4, &base, &accent, &out));
    try t.expectEqual(0, tidal_draw_excerpt(ctx, &area, "a海", 4, 1, 4, &base, &accent, null));
    try t.expectEqualDeep(sentinel, out);
    try t.expectEqual('#', c.get(3, 1).cp);
    try t.expectEqual(1, tidal_draw_excerpt(ctx, &area, "a海", 4, 1, 4, &base, &accent, &out));
    var expected: ExcerptResult = undefined;
    try t.expectEqual(1, tidal_excerpt("a海", 4, 1, 4, 2, &expected));
    try t.expectEqualDeep(expected, out);
    try t.expectEqual('海', c.get(3, 1).cp);
    try t.expectEqual(accent.fg, c.get(4, 1).style.fg);
}

test "excerpt validates the full source and byte boundaries before writing" {
    const t = std.testing;
    var out = std.mem.zeroes(ExcerptResult);
    out.cells = 77;
    const sentinel = out;
    try t.expectEqual(0, tidal_excerpt("a", 1, 0, 1, 1, null));
    try t.expectEqual(0, tidal_excerpt(null, 1, 0, 1, 1, &out));
    try t.expectEqual(0, tidal_excerpt("a", max_text + 1, 0, 1, 1, &out));
    try t.expectEqual(0, tidal_excerpt("a", 1, 0, 1, 8193, &out));
    try t.expectEqual(0, tidal_excerpt("a\xff", 2, 0, 1, 1, &out));
    for ([_][2]u32{ .{ 0, 0 }, .{ 3, 0 }, .{ 0, 4 }, .{ 1, 3 }, .{ 0, 2 } }) |pair| {
        try t.expectEqual(0, tidal_excerpt("海", 3, pair[0], pair[1], 0, &out));
    }
    try t.expectEqualDeep(sentinel, out);
    try t.expectEqual(1, tidal_excerpt("海", 3, 0, 3, 8192, &out));
    try t.expectEqual(3, out.hit_end);
    try t.expectEqual(2, out.highlight_end);
    try t.expectEqual(1, out.full_hit);
}

test "grapheme fit ABI preserves invalid outputs and measures malformed bytes" {
    const t = std.testing;
    const sentinel = TextFit{ .bytes = 32, .cells = 17 };
    var out = sentinel;
    try t.expectEqual(0, tidal_fit_text(null, 1, 1, 0, &out));
    try t.expectEqual(0, tidal_fit_text("x", max_text + 1, 0, 0, &out));
    try t.expectEqual(0, tidal_fit_text("x", 1, 1, 0, null));
    try t.expectEqual(0, tidal_fit_text(null, 0, 0, 2, &out));
    try t.expectEqualDeep(sentinel, out);
    try t.expectEqual(1, tidal_fit_text(null, 0, 0, 1, &out));
    try t.expectEqualDeep(TextFit{ .bytes = 0, .cells = 0 }, out);
    const text = "\xff\xf0\x9f海X";
    try t.expectEqual(1, tidal_fit_text(text, text.len, 2, 0, &out));
    try t.expectEqualDeep(TextFit{ .bytes = 2, .cells = 2 }, out);
    try t.expectEqual(1, tidal_fit_text(text, text.len, 5, 1, &out));
    try t.expectEqualDeep(TextFit{ .bytes = 3, .cells = 3 }, out);
    try t.expectEqual(1, tidal_fit_text(text, text.len, std.math.maxInt(u32), 1, &out));
    try t.expectEqualDeep(TextFit{ .bytes = 7, .cells = 6 }, out);
}

test "grapheme end offsets count all clusters even if output is short" {
    const t = std.testing;
    const value = "e\u{301}क्षि\r\n\xff\xff";
    var ends = [_]u32{999} ** 5;
    try t.expectEqual(5, tidal_grapheme_ends(value, value.len, null, 0));
    try t.expectEqual(5, tidal_grapheme_ends(value, value.len, &ends, 2));
    try t.expectEqualSlices(u32, &.{ 3, 15, 999, 999, 999 }, &ends);
    try t.expectEqual(5, tidal_grapheme_ends(value, value.len, &ends, ends.len));
    try t.expectEqualSlices(u32, &.{ 3, 15, 17, 18, 19 }, &ends);
    try t.expectEqual(0, tidal_grapheme_ends(null, 0, null, 0));
    try t.expectEqual(failed, tidal_grapheme_ends(null, 1, &ends, 2));
    try t.expectEqual(failed, tidal_grapheme_ends(value, value.len, null, 1));
    try t.expectEqual(failed, tidal_grapheme_ends(value, max_text + 1, &ends, 5));
    var raw = [_]u8{'a'} ** 32;
    try t.expectEqual(failed, tidal_grapheme_ends(&raw, 8, @ptrCast(&raw[7]), 1));
    try t.expectEqual(failed, tidal_grapheme_ends(raw[3..].ptr, 8, @ptrCast(&raw), 2));
    try t.expectEqual(8, tidal_grapheme_ends(&raw, 8, @ptrCast(&raw[8]), 2));
}

test "session observes routing after surface destruction and releases each token once" {
    if (builtin.os.tag == .windows or builtin.target.cpu.arch.isWasm()) return error.SkipZigTest;
    const t = std.testing;
    const session = try allocator.create(Session);
    session.* = .{
        .tty = .{ .active = false, .options = .{}, .saved = undefined, .clock = try std.time.Timer.start() },
        .loop = @import("runtime.zig").Loop.init(.{}, .rgb, false),
        .clock = try std.time.Timer.start(),
        .tick_ms = 0,
    };
    defer t.expectEqual(1, closeApp(session)) catch unreachable;
    const first = tidal_create(3, 1).?;
    observeSurface(session, first);
    observeSurface(session, first);
    try t.expectEqual(2, first.lifetime.references.load(.acquire));
    for ("\x1b[200") |b| _ = session.tty.parser.feed(b);
    tidal_destroy(first);
    session.input_surface.?.observe(session);
    try t.expect(session.tty.boundary.paste);
    const second = tidal_create(3, 1).?;
    defer tidal_destroy(second);
    observeSurface(session, second);
    try t.expectEqual(2, second.lifetime.references.load(.acquire));
}

test "surface generations outlive renderer storage and follow a new target" {
    const t = std.testing;
    const a = tidal_create(30, 8) orelse return error.OutOfMemory;
    const b = tidal_create(30, 8) orelse return error.OutOfMemory;
    var first = SurfaceRef{};
    var second = SurfaceRef{};
    defer first.bind(null);
    defer second.bind(null);
    try t.expect(first.current() and first.matches(null));
    first.bind(a);
    second.bind(a);
    try t.expect(first.matches(a) and !first.matches(b));
    try t.expect(tidal_resize(a, 30, 8) == 1 and tidal_resize(a, 0, 8) == 0);
    try t.expect(first.current() and second.current());
    try t.expect(tidal_resize(a, 30, 7) == 1 and tidal_resize(a, 30, 8) == 1);
    try t.expect(!first.current() and !second.current());
    first.bind(a);
    try t.expect(first.current() and !second.current());
    first.bind(b);
    second.bind(a);
    tidal_destroy(a);
    try t.expect(first.matches(b) and !second.current());
    second.bind(b);
    first.bind(null);
    tidal_destroy(b);
    try t.expect(first.current() and !second.current());
}

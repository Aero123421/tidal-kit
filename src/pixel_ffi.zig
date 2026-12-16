//! Optional Tidal Pixels C / Wasm ABI. No terminal ownership or direct I/O.
//! Storage, drawing state and transfer buffers are private to each context.
const std = @import("std");
const builtin = @import("builtin");
const gfx = @import("raster.zig");
const gradient = @import("gradient_ffi.zig");
const Signal = @import("trace.zig").Raster;
const Image = @import("image.zig").Image;
const ImageView = @import("viewport_ffi.zig").View;
const font = @import("typeface.zig");
const abi = @import("abi_draw.zig");
const bar_abi = @import("abi_hints.zig");
const hints = @import("hints.zig");
const hint_pixels = @import("hint_pixels.zig");
const alloc = if (builtin.target.cpu.arch.isWasm()) std.heap.wasm_allocator else if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const max_pixels = 8 * 1024 * 1024;
const max_string = 4096;
const max_coord = 1048576;
const max_clips = 32;

const PngDecoder = @import("png.zig").Decoder;
const Context = struct {
    surface: gfx.Surface,
    view: gfx.Canvas,
    stack: [max_clips]gfx.Canvas = undefined,
    depth: usize = 0,
    blur: []u8 = &.{},
    input: []u8 = &.{},
    output: []u8 = &.{},
    ready: usize = 0,
    atlas: ?font.PackedAtlas = null,

    decoder: ?*PngDecoder = null,

    fn dropDecoder(ctx: *Context) void {
        const d = ctx.decoder orelse return;
        d.deinit();
        alloc.destroy(d);
        ctx.decoder = null;
    }

    fn releaseSurface(ctx: *Context) void {
        ctx.dropDecoder();
        alloc.free(ctx.surface.bytes);
        alloc.free(ctx.blur);
        alloc.free(ctx.input);
        alloc.free(ctx.output);
    }

    fn replaceSurface(ctx: *Context, pixels: gfx.Surface, keep_input: bool) void {
        const reuse: []u8 = if (keep_input) ctx.input else &.{};
        if (keep_input) ctx.input = &.{};
        ctx.releaseSurface();
        ctx.* = .{ .surface = pixels, .view = pixels.canvas(), .input = reuse, .atlas = ctx.atlas };
    }

    fn clearAtlas(ctx: *Context) void {
        if (ctx.atlas) |a| alloc.free(a.bytes);
        ctx.atlas = null;
    }

    fn fallback(ctx: *const Context) ?font.Fallback {
        return if (ctx.atlas) |*a| a.fallback() else null;
    }

    // PNG and Kitty operations share a reusable buffer independent of input.
    fn reserveOutput(ctx: *Context, space: usize) !void {
        if (ctx.output.len >= space) return;
        const buf = try alloc.alloc(u8, space);
        alloc.free(ctx.output);
        ctx.output = buf;
    }

    fn encode(ctx: *Context, id: u32, cols: u32, rows: u32, remove: bool) u32 {
        ctx.ready = 0;
        if (id == 0 or (!remove and !sizeOK(cols, rows))) return 0;
        const n = ctx.surface.bytes.len;
        const space = if (remove) 80 else 192 + 4 * (n / 3) + 24 * ((n + 3071) / 3072);
        ctx.reserveOutput(space) catch return 0;
        var stream = std.io.fixedBufferStream(ctx.output);
        if (remove) {
            Image.removeKitty(stream.writer(), id) catch return 0;
        } else {
            ctx.surface.image().kitty(stream.writer(), id, @intCast(cols), @intCast(rows)) catch return 0;
        }
        ctx.ready = stream.pos;
        return @intCast(stream.pos);
    }
};

fn sizeOK(w: u32, h: u32) bool {
    return w != 0 and h != 0 and w <= 8192 and h <= 8192 and w * h <= max_pixels;
}
fn surface(w: u32, h: u32) ?gfx.Surface {
    if (!sizeOK(w, h)) return null;
    const data = alloc.alloc(u8, w * h * 3) catch return null;
    @memset(data, 0);
    return gfx.Surface.init(w, h, data) catch {
        alloc.free(data);
        return null;
    };
}
fn position(n: f32) bool {
    return @abs(n) <= max_coord;
}
fn extent(n: f32) bool {
    return n >= 0 and n <= max_coord;
}
fn box(x: f32, y: f32, w: f32, h: f32) ?gfx.Rect {
    if (!position(x) or !position(y) or !extent(w) or !extent(h)) return null;
    return .{ .x = x, .y = y, .w = w, .h = h };
}
fn ink(rgb: u32, alpha: u32) bool {
    return rgb <= 0xffffff and alpha <= 255;
}

export fn tidal_pixels_version() u32 {
    return 1;
}
export fn tidal_pixels_create(w: u32, h: u32) ?*Context {
    const pixels = surface(w, h) orelse return null;
    const ctx = alloc.create(Context) catch {
        alloc.free(pixels.bytes);
        return null;
    };
    ctx.* = .{ .surface = pixels, .view = pixels.canvas() };
    return ctx;
}
export fn tidal_pixels_resize(handle: ?*Context, w: u32, h: u32) u32 {
    const ctx = handle orelse return 0;
    if (ctx.depth != 0) return 0;
    if (w == ctx.surface.w and h == ctx.surface.h) return 1;
    const pixels = surface(w, h) orelse return 0;
    ctx.replaceSurface(pixels, false);
    return 1;
}
export fn tidal_pixels_destroy(handle: ?*Context) void {
    const ctx = handle orelse return;
    ctx.releaseSurface();
    ctx.clearAtlas();
    alloc.destroy(ctx);
}
export fn tidal_pixels_width(handle: ?*Context) u32 {
    return @intCast((handle orelse return 0).surface.w);
}
export fn tidal_pixels_height(handle: ?*Context) u32 {
    return @intCast((handle orelse return 0).surface.h);
}
export fn tidal_pixels_data(handle: ?*Context) ?[*]u8 {
    return (handle orelse return null).surface.bytes.ptr;
}
export fn tidal_pixels_color_at(handle: ?*const Context, x: u32, y: u32) u32 {
    const invalid = std.math.maxInt(u32);
    const ctx = handle orelse return invalid;
    if (x >= ctx.surface.w or y >= ctx.surface.h) return invalid;
    return ctx.surface.image().pixel(x, y);
}
export fn tidal_pixels_hint_bar(handle: ?*Context, area: ?*const abi.Rect, cell_w: u32, cell_h: u32, raw: ?[*]const bar_abi.Hint, count: u32, style: ?*const bar_abi.BarOptions, theme: ?*const abi.Theme, slots: ?[*]bar_abi.Placement, out: ?*bar_abi.BarLayout, clip: ?*abi.Rect) u32 {
    const invalid = std.math.maxInt(u32);
    const ctx = handle orelse return invalid;
    const rect = area orelse return invalid;
    if (count > hints.max_items) return invalid;
    var scratch: [hints.max_items]hints.Item = undefined;
    const items = scratch[0..count];
    const options = bar_abi.decode(items, raw, style, theme) orelse return invalid;
    const result = hint_pixels.bar(ctx.view, rect.area(), items, options, .{
        .cell_w = cell_w,
        .cell_h = cell_h,
        .fallback = ctx.fallback(),
    }) catch |err| return switch (err) {
        error.MissingGlyph, error.TextTooLarge => invalid - 1,
        else => invalid,
    };
    const b = result.clip;
    if (clip) |dest| dest.* = abi.Rect.fromRect(.{ .x = b.x0, .y = b.y0, .w = b.x1 - b.x0, .h = b.y1 - b.y0 });
    return bar_abi.write(&result.cells, slots, out);
}

export fn tidal_pixels_input(handle: ?*Context, n: u32) ?[*]u8 {
    const ctx = handle orelse return null;
    if (n == 0 or n > 3 * max_pixels or ctx.decoder != null) return null;
    if (ctx.input.len < n) {
        const bytes = alloc.alloc(u8, @max(n, 256)) catch return null;
        @memset(bytes, 0);
        alloc.free(ctx.input);
        ctx.input = bytes;
    }
    return ctx.input.ptr;
}
export fn tidal_pixels_push_clip(handle: ?*Context, x: f32, y: f32, w: f32, h: f32) u32 {
    const ctx = handle orelse return 0;
    if (ctx.depth == max_clips) return 0;
    const r = box(x, y, w, h) orelse return 0;
    ctx.stack[ctx.depth] = ctx.view;
    ctx.depth += 1;
    ctx.view = ctx.view.clip(r);
    return 1;
}
export fn tidal_pixels_pop_clip(handle: ?*Context) u32 {
    const ctx = handle orelse return 0;
    if (ctx.depth == 0) return 0;
    ctx.depth -= 1;
    ctx.view = ctx.stack[ctx.depth];
    return 1;
}
export fn tidal_pixels_clear(handle: ?*Context, rgb: u32) u32 {
    const ctx = handle orelse return 0;
    if (rgb > 0xffffff) return 0;
    ctx.view.clear(rgb);
    return 1;
}
export fn tidal_pixels_pixel(handle: ?*Context, x: i32, y: i32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(rgb, alpha)) return 0;
    ctx.view.pixel(x, y, rgb, @intCast(alpha));
    return 1;
}
export fn tidal_pixels_rect(handle: ?*Context, x: f32, y: f32, w: f32, h: f32, radius: f32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(rgb, alpha) or !extent(radius)) return 0;
    ctx.view.rect(box(x, y, w, h) orelse return 0, radius, rgb, @intCast(alpha));
    return 1;
}
export fn tidal_pixels_border(handle: ?*Context, x: f32, y: f32, w: f32, h: f32, radius: f32, thickness: f32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(rgb, alpha) or !extent(radius) or !extent(thickness)) return 0;
    ctx.view.border(box(x, y, w, h) orelse return 0, radius, thickness, rgb, @intCast(alpha));
    return 1;
}
export fn tidal_pixels_gradient(handle: ?*Context, x: f32, y: f32, w: f32, h: f32, radius: f32, top: u32, bottom: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(top, alpha) or bottom > 0xffffff or !extent(radius)) return 0;
    ctx.view.gradient(box(x, y, w, h) orelse return 0, radius, top, bottom, @intCast(alpha));
    return 1;
}
export fn tidal_pixels_shadow(handle: ?*Context, x: f32, y: f32, w: f32, h: f32, radius: f32, blur: f32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(rgb, alpha) or !extent(radius) or !extent(blur) or blur > 256) return 0;
    ctx.view.shadow(box(x, y, w, h) orelse return 0, radius, blur, rgb, @intCast(alpha));
    return 1;
}
export fn tidal_pixels_glass(handle: ?*Context, x: f32, y: f32, w: f32, h: f32, radius: f32, blur: u32, tint: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(tint, alpha) or !extent(radius) or blur > 256) return 0;
    const r = box(x, y, w, h) orelse return 0;
    const needed = ctx.view.glassBytes(r, blur);
    if (needed > ctx.blur.len) {
        // Grow geometrically for animated rectangles. Tiny controls do not
        // allocate a second full-size screen.
        const capacity = @min(ctx.surface.bytes.len, @max(needed, ctx.blur.len * 2));
        const scratch = alloc.alloc(u8, capacity) catch return 0;
        alloc.free(ctx.blur);
        ctx.blur = scratch;
    }
    ctx.view.glass(r, radius, blur, tint, @intCast(alpha), ctx.blur) catch return 0;
    return 1;
}
export fn tidal_pixels_circle(handle: ?*Context, cx: f32, cy: f32, radius: f32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(rgb, alpha) or !position(cx) or !position(cy) or !extent(radius)) return 0;
    ctx.view.circle(cx, cy, radius, rgb, @intCast(alpha));
    return 1;
}
export fn tidal_pixels_glow(handle: ?*Context, cx: f32, cy: f32, radius: f32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(rgb, alpha) or !position(cx) or !position(cy) or !extent(radius)) return 0;
    ctx.view.glow(cx, cy, radius, rgb, @intCast(alpha));
    return 1;
}
export fn tidal_pixels_line(handle: ?*Context, x0: f32, y0: f32, x1: f32, y1: f32, thickness: f32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!ink(rgb, alpha) or !position(x0) or !position(x1) or !position(y0) or !position(y1) or !extent(thickness)) return 0;
    ctx.view.line(x0, y0, x1, y1, thickness, rgb, @intCast(alpha));
    return 1;
}
const Plot = extern struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
    columns: u32,
    count: u32,
    min: f32,
    max: f32,

    fn decode(raw: ?*align(1) const Plot) ?Signal {
        const p = (raw orelse return null).*;
        if (p.count > 1 << 20) return null;
        return Signal.init(.{ .x = p.x, .y = p.y, .w = p.w, .h = p.h }, p.count, .{ .min = p.min, .max = p.max }, p.columns) catch null;
    }
};

export fn tidal_pixels_trace(handle: ?*Context, raw: ?*align(1) const Plot, samples: ?[*]align(1) const f32, thickness: f32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    const plot = Plot.decode(raw) orelse return 0;
    if (!ink(rgb, alpha)) return 0;
    const values: []const f32 = if (plot.count == 0) &.{} else values: {
        const ptr = samples orelse return 0;
        if (!std.mem.isAligned(@intFromPtr(ptr), @alignOf(f32))) return 0;
        break :values @alignCast(ptr[0..plot.count]);
    };
    plot.draw(ctx.view, values, .{ .color = rgb, .alpha = @intCast(alpha), .thickness = thickness }) catch return 0;
    return 1;
}

export fn tidal_pixels_trace_point(raw: ?*align(1) const Plot, index: u32, value: f32, out: ?*align(1) [2]f32) u32 {
    const plot = Plot.decode(raw) orelse return 0;
    const p = plot.point(index, value) orelse return 0;
    (out orelse return 0).* = .{ p.x, p.y };
    return 1;
}

export fn tidal_pixels_draw_view(handle: ?*Context, source: ?*const Context, raw_view: ?*align(1) const ImageView, x: i32, y: i32, sampling: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    const src = source orelse return 0;
    if (src == ctx or alpha > 255) return 0;
    const view = ImageView.decode(raw_view) orelse return 0;
    const mode = std.meta.intToEnum(gfx.Sampling, sampling) catch return 0;
    ctx.view.drawView(src.surface.image(), view, x, y, mode, @intCast(alpha)) catch return 0;
    return 1;
}

export fn tidal_pixels_composite(handle: ?*Context, data: ?[*]const u8, len: u32, src_w: u32, src_h: u32, x: f32, y: f32, w: f32, h: f32, radius: f32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    const ptr = data orelse return 0;
    if (!sizeOK(src_w, src_h) or len != 3 * src_w * src_h or !extent(radius) or alpha > 255) return 0;
    const src = Image.init(src_w, src_h, ptr[0..len]) catch return 0;
    ctx.view.composite(src, box(x, y, w, h) orelse return 0, radius, @intCast(alpha)) catch return 0;
    return 1;
}

/// A tightly packed alpha-only bitmap supplied by a host text shaper or icon set.
export fn tidal_pixels_mask(handle: ?*Context, data: ?[*]const u8, len: u32, w: u32, h: u32, x: i32, y: i32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    const bytes = data orelse return 0;
    if (!sizeOK(w, h) or len != w * h or !ink(rgb, alpha) or x < -max_coord or x > max_coord or y < -max_coord or y > max_coord) return 0;
    if (alpha == 0) return 1;
    const bounds = ctx.view.bounds;
    const x0 = @max(0, @as(i32, @intCast(bounds.x0)) - x);
    const y0 = @max(0, @as(i32, @intCast(bounds.y0)) - y);
    const x1 = @min(w, @max(0, @as(i32, @intCast(bounds.x1)) - x));
    const y1 = @min(h, @max(0, @as(i32, @intCast(bounds.y1)) - y));
    if (x0 >= x1 or y0 >= y1) return 1;
    for (y0..y1) |row| {
        for (x0..x1) |col| {
            const a = (@as(u32, bytes[row * w + col]) * alpha + 127) / 255;
            if (a > 0) ctx.view.pixel(x + @as(i32, @intCast(col)), y + @as(i32, @intCast(row)), rgb, @intCast(a));
        }
    }
    return 1;
}

fn string(value: ?[*]const u8, len: u32) ?[]const u8 {
    if (len == 0) return "";
    if (len > max_string) return null;
    const slice = (value orelse return null)[0..len];
    if (!std.unicode.utf8ValidateSlice(slice)) return null;
    return slice;
}
fn typeStyle(size: f32, bold: u32, tracking: f32) ?font.Style {
    if (!(size >= 1 and size <= 256 and @abs(tracking) <= 64 and bold <= 1)) return null;
    return .{ .size = size, .bold = bold == 1, .tracking = tracking };
}
export fn tidal_pixels_measure(value: ?[*]const u8, len: u32, size: f32, bold: u32, tracking: f32) f32 {
    const style = typeStyle(size, bold, tracking) orelse return -1;
    return @max(0, font.width(string(value, len) orelse return -1, style));
}
export fn tidal_pixels_set_atlas(handle: ?*Context, data: ?[*]const u8, len: u32) u32 {
    const ctx = handle orelse return 0;
    if (data == null and len == 0) {
        ctx.clearAtlas();
        return 1;
    }
    if (len == 0 or len > font.PackedAtlas.max_bytes) return 0;
    const atlas = font.PackedAtlas.init((data orelse return 0)[0..len]) catch return 0;
    const copy = alloc.dupe(u8, atlas.bytes) catch return 0;
    ctx.clearAtlas();
    ctx.atlas = .{ .bytes = copy };
    return 1;
}
export fn tidal_pixels_metrics(handle: ?*const Context, value: ?[*]const u8, len: u32, size: f32, bold: u32, tracking: f32, out: ?*align(1) font.Metrics) u32 {
    const dst = out orelse return 0;
    var style = typeStyle(size, bold, tracking) orelse return 0;
    if (handle) |ctx| style.fallback = ctx.fallback();
    var measured = font.metrics(string(value, len) orelse return 0, style);
    measured.advance = @max(0, measured.advance);
    dst.* = measured;
    return 1;
}
export fn tidal_pixels_text(handle: ?*Context, x: f32, y: f32, value: ?[*]const u8, len: u32, size: f32, bold: u32, tracking: f32, rgb: u32, alpha: u32) f32 {
    const ctx = handle orelse return -1;
    if (!ink(rgb, alpha) or !position(x) or !position(y)) return -1;
    var style = typeStyle(size, bold, tracking) orelse return -1;
    style.color = rgb;
    style.alpha = @intCast(alpha);
    style.fallback = ctx.fallback();
    return @max(0, font.text(ctx.view, x, y, string(value, len) orelse return -1, style));
}
export fn tidal_pixels_encode_png(handle: ?*Context) u32 {
    const ctx = handle orelse return 0;
    const png = @import("png_encode.zig");
    ctx.ready = 0;
    const image = ctx.surface.image();
    ctx.reserveOutput(png.encodedSize(image.w, image.h) catch return 0) catch return 0;
    const result = png.encodeBuffer(ctx.output, image) catch return 0;
    ctx.ready = result.len;
    return @intCast(result.len);
}
export fn tidal_pixels_kitty(handle: ?*Context, id: u32, cols: u32, rows: u32) u32 {
    return (handle orelse return 0).encode(id, cols, rows, false);
}
export fn tidal_pixels_remove_kitty(handle: ?*Context, id: u32) u32 {
    return (handle orelse return 0).encode(id, 0, 0, true);
}
export fn tidal_pixels_output(handle: ?*Context) ?[*]const u8 {
    const ctx = handle orelse return null;
    return if (ctx.ready != 0) ctx.output.ptr else null;
}

const expect = std.testing.expect;
test "pixel ABI dimensions, lifetime and transactional resize" {
    try expect(tidal_pixels_version() == 1);
    try expect(tidal_pixels_create(0, 2) == null and tidal_pixels_create(8193, 1) == null);
    try expect(tidal_pixels_create(4096, 2049) == null and tidal_pixels_create(0xffffffff, 0xffffffff) == null);
    try expect(tidal_pixels_data(null) == null and tidal_pixels_output(null) == null);
    tidal_pixels_destroy(null);
    const ctx = tidal_pixels_create(8, 6) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    const data = tidal_pixels_data(ctx).?;
    try expect(std.mem.allEqual(u8, data[0..144], 0));
    try expect(tidal_pixels_clear(ctx, 0x1746db) == 1);
    try expect(tidal_pixels_resize(ctx, 8, 6) == 1 and tidal_pixels_data(ctx).? == data);
    try expect(tidal_pixels_resize(ctx, 31, 0) == 0 and tidal_pixels_data(ctx).? == data);
    try expect(tidal_pixels_width(ctx) == 8 and tidal_pixels_height(ctx) == 6);
    try std.testing.expectEqualSlices(u8, &.{ 0x17, 0x46, 0xdb }, data[0..3]);
    try expect(tidal_pixels_input(ctx, 3 * max_pixels + 1) == null);
    try expect(tidal_pixels_input(ctx, 100) != null);
    try expect(tidal_pixels_resize(ctx, 6, 4) == 1);
    try expect(std.mem.allEqual(u8, tidal_pixels_data(ctx).?[0..72], 0));
}
test "pixel ABI nested clipping and invalid drawing inputs" {
    const ctx = tidal_pixels_create(10, 8) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    try expect(tidal_pixels_push_clip(ctx, 0, 0, std.math.inf(f32), 8) == 0);
    try expect(tidal_pixels_pop_clip(ctx) == 0);
    try expect(tidal_pixels_push_clip(ctx, 2, 1, 6, 4) == 1);
    for (1..max_clips) |_| try expect(tidal_pixels_push_clip(ctx, 1, 2, 5, 2) == 1);
    try expect(tidal_pixels_push_clip(ctx, 0, 0, 8, 8) == 0);
    try expect(tidal_pixels_resize(ctx, 40, 40) == 0);
    try expect(tidal_pixels_clear(ctx, 0xfedcba) == 1);
    for (0..max_clips) |_| try expect(tidal_pixels_pop_clip(ctx) == 1);
    try expect(tidal_pixels_rect(ctx, 0, 0, -3, 2, 1, 0, 255) == 0);
    try expect(tidal_pixels_gradient(ctx, 0, 0, 2, 3, 1, 0, 0, 256) == 0);
    try expect(tidal_pixels_glass(ctx, 0, 0, 3, 4, 1, 257, 0, 0) == 0);
    try expect(tidal_pixels_line(ctx, 0, 0, std.math.nan(f32), 4, 2, 1, 255) == 0);
    try expect(tidal_pixels_border(ctx, 0, 0, 2, 3, 0, 1, 0x1000000, 255) == 0);
    try expect(tidal_pixels_composite(ctx, "rgb", 3, 1, 2, 0, 0, 2, 3, 0, 255) == 0);
    for (0..8) |y| for (0..10) |x| {
        const expected: u32 = if (x >= 2 and x < 6 and y >= 2 and y < 4) 0xfedcba else 0;
        try expect(ctx.surface.image().pixel(x, y) == expected);
    };
}
test "pixel ABI hint bar rejects bad input and requests cell fallback atomically" {
    const ctx = tidal_pixels_create(120, 24) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    try expect(tidal_pixels_clear(ctx, 0x555555) == 1);
    try expect(tidal_pixels_push_clip(ctx, 3, 1, 100, 20) == 1);
    const area = abi.Rect{ .x = 0, .y = 0, .w = 120, .h = 24 };
    const invalid = std.math.maxInt(u32);
    const Case = struct {
        x: u32 = 0,
        cw: u32 = 10,
        ch: u32 = 24,
        label: []const u8 = "Save",
        status: u32 = invalid,
    };
    var item = std.mem.zeroes(bar_abi.Hint);
    item.key = "S";
    item.key_len = 1;
    var slots: [1]bar_abi.Placement = undefined;
    var layout: bar_abi.BarLayout = undefined;
    var clip: abi.Rect = undefined;
    inline for (.{ &slots, &layout, &clip }) |dest| @memset(std.mem.asBytes(dest), 0xaa);
    for ([_]Case{
        .{ .x = invalid },
        .{ .cw = 0 },
        .{ .ch = 8193 },
        .{ .label = "\xff" },
        .{ .label = "保存", .status = invalid - 1 },
    }) |case| {
        var rect = area;
        rect.x = case.x;
        item.label = case.label.ptr;
        item.label_len = @intCast(case.label.len);
        try std.testing.expectEqual(case.status, tidal_pixels_hint_bar(ctx, &rect, case.cw, case.ch, &.{item}, 1, null, null, &slots, &layout, &clip));
        inline for (.{ &slots, &layout, &clip }) |dest| try expect(std.mem.allEqual(u8, std.mem.asBytes(dest), 0xaa));
        try expect(std.mem.allEqual(u8, ctx.surface.bytes, 0x55));
    }
    item.label = "Save";
    item.label_len = 4;
    try expect(tidal_pixels_hint_bar(ctx, &area, 10, 24, &.{item}, 1, null, null, &slots, &layout, &clip) == 1);
    try std.testing.expectEqual(abi.Rect{ .x = 3, .y = 1, .w = 100, .h = 20 }, clip);
    try expect(slots[0].key.w == 1 and layout.frame.h == 1);
    try expect(tidal_pixels_pop_clip(ctx) == 1);
}

test "pixel ABI font text, compositing, scratch lifetime and Kitty output" {
    const ctx = tidal_pixels_create(80, 32) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    const layer = tidal_pixels_input(ctx, 3).?;
    layer[0..3].* = .{ 0x12, 0x23, 0x34 };
    try expect(tidal_pixels_composite(ctx, layer, 3, 1, 1, 0, 0, 80, 32, 0, 255) == 1);
    try expect(ctx.surface.image().pixel(50, 20) == 0x122334);
    try expect(tidal_pixels_glass(ctx, 3, 4, 10, 5, 0, 2, 0, 0) == 1);
    try expect(ctx.blur.len < ctx.surface.bytes.len);
    try expect(tidal_pixels_glass(ctx, 0, 0, 80, 32, 0, 5, 0, 0) == 1);
    try expect(ctx.surface.image().pixel(0, 0) == 0x122334);
    try expect(tidal_pixels_measure(null, 0, 12, 0, 0) == 0);
    try expect(tidal_pixels_measure("a", 1, 257, 0, 0) < 0);
    try expect(tidal_pixels_measure("\xff", 1, 12, 0, 0) < 0);
    try expect(tidal_pixels_text(ctx, 0, 0, "", 4097, 12, 0, 0, 0, 255) < 0);
    const advance = tidal_pixels_text(ctx, 0, 0, "Sea", 3, 18, 1, 0, 0xffffff, 230);
    try expect(advance > 0 and advance == tidal_pixels_measure("Sea", 3, 18, 1, 0));
    const n = tidal_pixels_kitty(ctx, 0xffffffff, 80, 32);
    try expect(n > ctx.surface.bytes.len);
    const bytes = tidal_pixels_output(ctx).?[0..n];
    try expect(std.mem.startsWith(u8, bytes, "\x1b_Ga=T"));
    try expect(std.mem.indexOf(u8, bytes, "m=1;") != null);
    try expect(std.mem.indexOf(u8, bytes, "m=0;") != null);
    try expect(tidal_pixels_remove_kitty(ctx, 1) > 0);
    try expect(tidal_pixels_kitty(ctx, 0, 1, 1) == 0 and tidal_pixels_output(ctx) == null);
}

test "pixel ABI alpha mask applies source offset and coverage" {
    const ctx = tidal_pixels_create(2, 2) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    const data = [_]u8{ 0, 1, 2, 3, 255, 128 };
    try expect(tidal_pixels_mask(ctx, &data, 6, 3, 2, -1, -1, 0xffffff, 255) == 1);
    try expect(ctx.surface.image().pixel(0, 0) == 0xffffff);
    try expect(ctx.surface.image().pixel(1, 0) == 0x808080);
    try expect(tidal_pixels_mask(ctx, &data, 3, 3, 2, 0, 0, 0xffffff, 255) == 0);
}

const PngStatus = enum(u32) {
    ok = 0,
    invalid_options = 1,
    invalid_png = 2,
    unsupported = 3,
    too_large = 4,
    animated = 5,
    no_memory = 6,
    pending = 7,
};

/// Atomic replacement. The PNG may reside in the handle's input buffer.
export fn tidal_pixels_load_png(handle: ?*Context, data: ?[*]const u8, n: u32, max_width: u32, max_height: u32, background: u32) u32 {
    return @intFromBool(tidal_pixels_load_png_status(handle, data, n, max_width, max_height, background, 0) == .ok);
}

/// Extended PNG operation returns a status code, with zero indicating success.
/// 1 enables tall sources. 2 requires original dimensions and zero bounds.
/// No flag can raise the output or area limits.
export fn tidal_pixels_load_png_status(handle: ?*Context, data: ?[*]const u8, n: u32, max_width: u32, max_height: u32, background: u32, flags: u32) PngStatus {
    const png = @import("png.zig");
    const ctx = handle orelse return .invalid_options;
    if (ctx.depth != 0 or flags > 2) return .invalid_options;
    if (flags == 2 and (max_width != 0 or max_height != 0)) return .invalid_options;
    if (n > 16 * 1024 * 1024) return .too_large;
    const bytes = (data orelse return .invalid_options)[0..n];
    const bitmap = (if (flags == 2) png.decodeExact(alloc, bytes, background) else png.decodeDetailed(alloc, bytes, .{
        .max_width = max_width,
        .max_height = max_height,
        .background = background,
        .allow_tall = flags == 1,
    })) catch |err| return pngStatus(err);
    return installBitmap(ctx, bitmap);
}

fn pngStatus(err: anyerror) PngStatus {
    return switch (err) {
        error.InvalidOptions => .invalid_options,
        error.InvalidPng => .invalid_png,
        error.UnsupportedPng => .unsupported,
        error.ImageTooLarge => .too_large,
        error.AnimatedPng => .animated,
        error.OutOfMemory => .no_memory,
        else => unreachable,
    };
}

fn installBitmap(ctx: *Context, bitmap: @import("png.zig").Bitmap) PngStatus {
    const pixels = gfx.Surface.init(bitmap.width, bitmap.height, bitmap.rgb) catch {
        alloc.free(bitmap.rgb);
        return .invalid_options;
    };
    ctx.replaceSurface(pixels, true);
    return .ok;
}

// Private Wasm worker bridge. Decode directly from the context's pinned
// input buffer. Neither a partial frame nor a decoder pointer crosses the
// boundary. The public synchronous ABI still returns only statuses 0..6.
fn startPng(handle: ?*Context, n: u32, max_width: u32, max_height: u32, background: u32, flags: u32) callconv(.c) PngStatus {
    const ctx = handle orelse return .invalid_options;
    if (ctx.depth != 0 or ctx.decoder != null or flags > 1 or n > ctx.input.len) return .invalid_options;
    const d = alloc.create(PngDecoder) catch return .no_memory;
    d.init(alloc, ctx.input[0..n], .{
        .max_width = max_width,
        .max_height = max_height,
        .background = background,
        .allow_tall = flags == 1,
    }, false) catch |err| {
        alloc.destroy(d);
        return pngStatus(err);
    };
    ctx.decoder = d;
    return .pending;
}

fn stepPng(handle: ?*Context, cancel: u32) callconv(.c) PngStatus {
    const ctx = handle orelse return .invalid_options;
    const d = ctx.decoder orelse return .invalid_options;
    if (cancel != 0 or ctx.depth != 0) {
        ctx.dropDecoder();
        return if (cancel != 0) .ok else .invalid_options;
    }
    // Budget by source bytes, not height. Test the shared cancellation flag
    // in the worker between batches, without requiring Wasm threads/imports.
    const batch = @max(1, (128 * 1024) / (d.rowBytes() + 1));
    const done = d.step(batch) catch |err| {
        ctx.dropDecoder();
        return pngStatus(err);
    };
    if (!done) return .pending;
    const bitmap = d.finish().?;
    ctx.dropDecoder();
    return installBitmap(ctx, bitmap);
}

comptime {
    if (builtin.target.cpu.arch.isWasm()) {
        @export(&startPng, .{ .name = "_tidal_pixels_png_start" });
        @export(&stepPng, .{ .name = "_tidal_pixels_png_step" });
    }
}

test "worker can drop an incomplete PNG without mutating the visible surface" {
    const ctx = tidal_pixels_create(1, 1) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    @memset(ctx.surface.bytes, 17);
    const source = try alloc.alloc(u8, 320 * 240 * 3);
    defer alloc.free(source);
    @memset(source, 49);
    const encode = @import("png_encode.zig");
    const capacity: u32 = @intCast(try encode.encodedSize(320, 240));
    const input = tidal_pixels_input(ctx, capacity) orelse return error.OutOfMemory;
    const n: u32 = @intCast((try encode.encodeBuffer(input[0..capacity], try Image.init(320, 240, source))).len);
    try expect(startPng(ctx, n, 160, 120, 0, 0) == .pending);
    try expect(stepPng(ctx, 0) == .pending);
    try expect(tidal_pixels_input(ctx, n + 1) == null);
    try expect(stepPng(ctx, 1) == .ok);
    try expect(ctx.surface.w == 1 and ctx.surface.bytes[0] == 17);
    try expect(startPng(ctx, n, 160, 120, 0, 0) == .pending);
    try expect(stepPng(ctx, 0) == .pending);
    try expect(stepPng(ctx, 0) == .ok);
    try expect(ctx.surface.w == 160 and ctx.surface.bytes[0] == 49);
    try expect(stepPng(ctx, 0) == .invalid_options);
    try expect(startPng(ctx, n, 160, 120, 0, 0) == .pending);
    // Destroy also releases outstanding work.
}

test "PNG status operation and legacy ABI preserve the surface on failure" {
    const ctx = tidal_pixels_create(2, 3) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    try expect(tidal_pixels_clear(ctx, 0x123456) == 1);
    const ptr = tidal_pixels_data(ctx);
    try expect(tidal_pixels_load_png(ctx, "x", 1, 1, 1, 0) == 0);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 1, 1, 0, 0) == .invalid_png);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 1, 1, 0, 2) == .invalid_options);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 0, 0, 0, 2) == .invalid_png);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 0, 0, 0, 3) == .invalid_options);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 1, 8193, 0, 1) == .invalid_options);
    try expect(tidal_pixels_push_clip(ctx, 0, 0, 1, 1) == 1);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 1, 1, 0, 1) == .invalid_options);
    try expect(tidal_pixels_pop_clip(ctx) == 1);
    try expect(tidal_pixels_data(ctx) == ptr and ctx.surface.image().pixel(1, 2) == 0x123456);
}

const vector = @import("vector.zig");

const PathCommand = extern struct {
    kind: u32,
    x1: f32 = 0,
    y1: f32 = 0,
    x2: f32 = 0,
    y2: f32 = 0,
    x3: f32 = 0,
    y3: f32 = 0,

    fn append(cmd: *align(1) const PathCommand, path: *vector.Path) !void {
        switch (cmd.kind) {
            0 => try path.moveTo(cmd.x1, cmd.y1),
            1 => try path.lineTo(cmd.x1, cmd.y1),
            2 => try path.quadraticTo(cmd.x1, cmd.y1, cmd.x2, cmd.y2),
            3 => try path.cubicTo(cmd.x1, cmd.y1, cmd.x2, cmd.y2, cmd.x3, cmd.y3),
            4 => try path.close(),
            5 => try path.arc(cmd.x1, cmd.y1, cmd.x2, cmd.y2, cmd.x3, cmd.y3),
            else => return error.InvalidCommand,
        }
    }
};

const Matrix = extern struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    tx: f32 = 0,
    ty: f32 = 0,
};

fn transform(value: ?*align(1) const Matrix) ?vector.Transform {
    const m = value orelse return .{};
    for ([_]f32{ m.a, m.b, m.c, m.d, m.tx, m.ty }) |v| {
        if (!position(v)) return null;
    }
    return .{ .a = m.a, .b = m.b, .c = m.c, .d = m.d, .tx = m.tx, .ty = m.ty };
}

export fn tidal_pixels_transform_inverse(raw: ?*align(1) const Matrix, out: ?*align(1) Matrix) u32 {
    const m = transform(raw) orelse return 0;
    const inv = m.inverse() catch return 0;
    const result = Matrix{ .a = inv.a, .b = inv.b, .c = inv.c, .d = inv.d, .tx = inv.tx, .ty = inv.ty };
    if (transform(&result) == null) return 0;
    (out orelse return 0).* = result;
    return 1;
}

fn apply(raw: ?*align(1) const Matrix, x: f32, y: f32, displacement: bool, out: ?*align(1) [2]f32) u32 {
    const m = transform(raw) orelse return 0;
    if (!position(x) or !position(y)) return 0;
    const p = vector.Point{ .x = x, .y = y };
    const result = if (displacement) m.applyVector(p) else m.apply(p);
    if (!position(result.x) or !position(result.y)) return 0;
    (out orelse return 0).* = .{ result.x, result.y };
    return 1;
}

export fn tidal_pixels_transform_point(raw: ?*align(1) const Matrix, x: f32, y: f32, out: ?*align(1) [2]f32) u32 {
    return apply(raw, x, y, false, out);
}

export fn tidal_pixels_transform_vector(raw: ?*align(1) const Matrix, dx: f32, dy: f32, out: ?*align(1) [2]f32) u32 {
    return apply(raw, dx, dy, true, out);
}

const PathBounds = extern struct {
    min_x: f64,
    min_y: f64,
    max_x: f64,
    max_y: f64,
};

const PathNearest = extern struct {
    x: f32,
    y: f32,
    distance: f64,
    t: f64,
    segment: u32,
    reserved: u32 = 0,
};

export fn tidal_pixels_path_bounds(source: ?*const vector.Path, matrix: ?*align(1) const Matrix, width: f32, out: ?*align(1) PathBounds) i32 {
    const path = source orelse return -1;
    const dst = out orelse return -1;
    const m = transform(matrix) orelse return -1;
    const b = ((if (width == 0) path.bounds(m) else path.strokeBounds(.{
        .width = width,
        .transform = m,
    })) catch return -1) orelse return 0;
    dst.* = .{ .min_x = b.min_x, .min_y = b.min_y, .max_x = b.max_x, .max_y = b.max_y };
    return 1;
}

export fn tidal_pixels_path_nearest(source: ?*const vector.Path, matrix: ?*align(1) const Matrix, x: f32, y: f32, out: ?*align(1) PathNearest) i32 {
    const path = source orelse return -1;
    const dst = out orelse return -1;
    const m = transform(matrix) orelse return -1;
    const hit = (path.nearest(x, y, m) catch return -1) orelse return 0;
    dst.* = .{ .x = hit.point.x, .y = hit.point.y, .distance = hit.distance, .t = hit.t, .segment = @intCast(hit.segment) };
    return 1;
}

fn fillRule(rule: u32) ?vector.Rule {
    return switch (rule) {
        0 => .even_odd,
        1 => .non_zero,
        else => null,
    };
}

// Allocate the path header and just the flattened vertices in a single
// block. Native page allocators round even small independent blocks up.
const path_align = @max(@alignOf(vector.Path), @alignOf(vector.Vertex));
const vertices_at = std.mem.alignForward(usize, @sizeOf(vector.Path), @alignOf(vector.Vertex));

fn pathBytes(count: usize) usize {
    return vertices_at + count * @sizeOf(vector.Vertex);
}

export fn tidal_pixels_path_create(commands: ?[*]align(1) const PathCommand, count: u32, tolerance: f32) ?*vector.Path {
    if (count == 0 or count > vector.max_vertices or !(tolerance >= 0.001 and tolerance <= 4096)) return null;
    var buffer: [vector.max_vertices]vector.Vertex = undefined;
    var path = vector.Path.init(&buffer);
    path.tolerance = tolerance;
    for ((commands orelse return null)[0..count]) |*cmd| cmd.append(&path) catch return null;

    const memory = alloc.alignedAlloc(u8, path_align, pathBytes(path.len)) catch return null;
    const owned: *vector.Path = @ptrCast(memory.ptr);
    const vertices = std.mem.bytesAsSlice(vector.Vertex, memory[vertices_at..]);
    @memcpy(vertices, buffer[0..path.len]);
    owned.* = .{ .storage = vertices, .len = path.len, .tolerance = tolerance };
    return owned;
}

export fn tidal_pixels_path_destroy(handle: ?*vector.Path) void {
    const path = handle orelse return;
    const ptr: [*]align(path_align) u8 = @alignCast(@ptrCast(path));
    alloc.free(ptr[0..pathBytes(path.len)]);
}

export fn tidal_pixels_fill_path(handle: ?*Context, source: ?*const vector.Path, matrix: ?*align(1) const Matrix, rule: u32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    const path = source orelse return 0;
    if (!ink(rgb, alpha)) return 0;
    path.fill(ctx.view, .{
        .color = rgb,
        .alpha = @intCast(alpha),
        .rule = fillRule(rule) orelse return 0,
        .transform = transform(matrix) orelse return 0,
    }) catch return 0;
    return 1;
}

export fn tidal_pixels_stroke_path(handle: ?*Context, source: ?*const vector.Path, matrix: ?*align(1) const Matrix, width: f32, rgb: u32, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    const path = source orelse return 0;
    if (!ink(rgb, alpha)) return 0;
    path.stroke(ctx.view, .{
        .color = rgb,
        .alpha = @intCast(alpha),
        .width = width,
        .transform = transform(matrix) orelse return 0,
    }) catch return 0;
    return 1;
}

export fn tidal_pixels_paint_rect(handle: ?*Context, x: f32, y: f32, w: f32, h: f32, radius: f32, raw: ?*align(1) const gradient.Paint, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    if (!extent(radius) or alpha > 255) return 0;
    const paint = gradient.decode(raw) orelse return 0;
    ctx.view.paintRect(box(x, y, w, h) orelse return 0, radius, &paint, @intCast(alpha));
    return 1;
}

export fn tidal_pixels_fill_gradient(handle: ?*Context, source: ?*const vector.Path, matrix: ?*align(1) const Matrix, rule: u32, raw: ?*align(1) const gradient.Paint, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    const path = source orelse return 0;
    if (alpha > 255) return 0;
    const paint = gradient.decode(raw) orelse return 0;
    path.fill(ctx.view, .{
        .gradient = &paint,
        .alpha = @intCast(alpha),
        .rule = fillRule(rule) orelse return 0,
        .transform = transform(matrix) orelse return 0,
    }) catch return 0;
    return 1;
}

export fn tidal_pixels_stroke_gradient(handle: ?*Context, source: ?*const vector.Path, matrix: ?*align(1) const Matrix, width: f32, raw: ?*align(1) const gradient.Paint, alpha: u32) u32 {
    const ctx = handle orelse return 0;
    const path = source orelse return 0;
    if (alpha > 255) return 0;
    const paint = gradient.decode(raw) orelse return 0;
    path.stroke(ctx.view, .{
        .gradient = &paint,
        .alpha = @intCast(alpha),
        .width = width,
        .transform = transform(matrix) orelse return 0,
    }) catch return 0;
    return 1;
}

export fn tidal_pixels_path_contains(source: ?*const vector.Path, matrix: ?*align(1) const Matrix, rule: u32, x: f32, y: f32) i32 {
    const path = source orelse return -1;
    return @intFromBool(path.contains(x, y, .{
        .rule = fillRule(rule) orelse return -1,
        .transform = transform(matrix) orelse return -1,
    }) catch return -1);
}

export fn tidal_pixels_path_contains_stroke(source: ?*const vector.Path, matrix: ?*align(1) const Matrix, width: f32, x: f32, y: f32) i32 {
    const path = source orelse return -1;
    return @intFromBool(path.containsStroke(x, y, .{
        .width = width,
        .transform = transform(matrix) orelse return -1,
    }) catch return -1);
}

test "compiled paths own exactly their vertices and survive input staging reuse and surface destruction" {
    const commands = [_]PathCommand{
        .{ .kind = 0, .x1 = 2, .y1 = 2 },
        .{ .kind = 1, .x1 = 8, .y1 = 2 },
        .{ .kind = 2, .x1 = 10, .y1 = 4, .x2 = 8, .y2 = 8 },
        .{ .kind = 3, .x1 = 5, .y1 = 9, .x2 = 3, .y2 = 9, .x3 = 2, .y3 = 8 },
        .{ .kind = 4 },
    };
    const path = blk: {
        const staging = tidal_pixels_create(1, 1).?;
        defer tidal_pixels_destroy(staging);
        // Wasm and packed command data need not be float-aligned.
        const bytes = tidal_pixels_input(staging, 1 + @sizeOf(@TypeOf(commands))).? + 1;
        @memcpy(bytes[0..@sizeOf(@TypeOf(commands))], std.mem.asBytes(&commands));
        const result = tidal_pixels_path_create(@ptrCast(bytes), commands.len, 0.125).?;
        @memset(bytes[0..@sizeOf(@TypeOf(commands))], 0);
        break :blk result;
    };
    defer tidal_pixels_path_destroy(path);
    try expect(path.len > 4 and path.len == path.storage.len);
    const matrix = Matrix{ .tx = 5, .ty = 3 };
    try expect(tidal_pixels_path_contains(path, &matrix, 0, 10, 8) == 1);
    try expect(tidal_pixels_path_contains(path, &matrix, 1, 5, 5) == 0);
    try expect(tidal_pixels_path_contains_stroke(path, &matrix, 1, 10, 5) == 1);
    try expect(tidal_pixels_path_contains_stroke(path, null, 1, 10, 5) == 0);
    const ctx = tidal_pixels_create(20, 20).?;
    defer tidal_pixels_destroy(ctx);
    try expect(tidal_pixels_fill_path(ctx, path, &matrix, 0, 0x284297, 255) == 1);
    try expect(tidal_pixels_stroke_path(ctx, path, &matrix, 1, 0xffffff, 255) == 1);
    try expect(ctx.surface.image().pixel(10, 8) == 0x284297);
}

test "path ABI rejects invalid commands, bounds and styles before drawing" {
    const nan = std.math.nan(f32);
    const good = [_]PathCommand{ .{ .kind = 0, .x1 = 2, .y1 = 1 }, .{ .kind = 1, .x1 = 4, .y1 = 3 } };
    for ([_]f32{ nan, -1, 0, 0.0001, 4097 }) |tol| try expect(tidal_pixels_path_create(&good, good.len, tol) == null);
    try expect(tidal_pixels_path_create(null, 1, 0.2) == null);
    try expect(tidal_pixels_path_create(&good, 0, 0.2) == null);
    try expect(tidal_pixels_path_create(&good, 1025, 0.2) == null);
    try expect(tidal_pixels_path_create(&.{.{ .kind = 8 }}, 1, 0.2) == null);
    try expect(tidal_pixels_path_create(&.{.{ .kind = 0, .x1 = nan }}, 1, 0.2) == null);
    try expect(tidal_pixels_path_create(&.{.{ .kind = 1 }}, 1, 0.2) == null);
    tidal_pixels_path_destroy(null);
    const path = tidal_pixels_path_create(&good, good.len, 0.2).?;
    defer tidal_pixels_path_destroy(path);
    const ctx = tidal_pixels_create(8, 8).?;
    defer tidal_pixels_destroy(ctx);
    try expect(tidal_pixels_fill_path(ctx, path, null, 2, 1, 1) == 0);
    try expect(tidal_pixels_fill_path(ctx, path, null, 1, 0x11223344, 1) == 0);
    try expect(tidal_pixels_stroke_path(ctx, path, null, 1, 1, 256) == 0);
    try expect(tidal_pixels_path_contains(null, null, 0, 0, 0) == -1);
    try expect(tidal_pixels_path_contains(path, null, 2, 0, 0) == -1);
    try expect(tidal_pixels_path_contains_stroke(path, null, 0, 0, 0) == -1);
    for ([_]Matrix{ .{ .a = nan }, .{ .tx = max_coord }, .{ .b = max_coord + 1 } }) |matrix| {
        try expect(tidal_pixels_fill_path(ctx, path, &matrix, 0, 1, 0) == 0);
        try expect(tidal_pixels_stroke_path(ctx, path, &matrix, 1, 1, 0) == 0);
        try expect(tidal_pixels_path_contains(path, &matrix, 0, 3, 2) == -1);
        try expect(tidal_pixels_path_contains_stroke(path, &matrix, 1, 3, 2) == -1);
    }
    for (ctx.surface.bytes) |byte| try expect(byte == 0);
}

test "view ABI rejects invalid surfaces and geometry before drawing" {
    const source = tidal_pixels_create(2, 2) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(source);
    const dest = tidal_pixels_create(4, 4) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(dest);
    try expect(tidal_pixels_clear(dest, 0x555555) == 1);
    var v = ImageView{ .source_w = 2, .source_h = 2, .width = 4, .height = 4, .center_x = 1, .center_y = 1, .zoom = 1 };
    try expect(tidal_pixels_draw_view(null, source, &v, 0, 0, 0, 255) == 0);
    try expect(tidal_pixels_draw_view(dest, null, &v, 0, 0, 0, 255) == 0);
    try expect(tidal_pixels_draw_view(dest, source, null, 0, 0, 0, 255) == 0);
    try expect(tidal_pixels_draw_view(source, source, &v, 0, 0, 0, 255) == 0);
    try expect(tidal_pixels_draw_view(dest, source, &v, 0, 0, 3, 255) == 0);
    try expect(tidal_pixels_draw_view(dest, source, &v, 0, 0, 1, 256) == 0);
    try expect(tidal_pixels_draw_view(dest, source, &v, 1048577, 0, 2, 255) == 0);
    try expect(tidal_pixels_draw_view(dest, source, &v, 0, 0, 0, 0) == 1);
    try expect(tidal_pixels_draw_view(dest, source, &v, 1048576, -1048576, 0, 255) == 1);
    v.zoom = std.math.nan(f64);
    try expect(tidal_pixels_draw_view(dest, source, &v, 0, 0, 1, 255) == 0);
    v.zoom = 1;
    try expect(tidal_pixels_resize(source, 3, 2) == 1);
    try expect(tidal_pixels_draw_view(dest, source, &v, 0, 0, 0, 255) == 0);
    try expect(std.mem.allEqual(u8, dest.surface.bytes, 0x55));
}

test "trace ABI clips strokes, rejects invalid buffers and leaves misses untouched" {
    const ctx = tidal_pixels_create(13, 5) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    const data = tidal_pixels_data(ctx).?[0 .. 13 * 5 * 3];
    var p = Plot{ .x = 1, .y = 1, .w = 11, .h = 3, .columns = 0, .count = 3, .min = 0, .max = 1 };
    const v = [_]f32{ 1, 0.5, 0 };
    var out = [_]f32{ 50, 77 };
    try expect(tidal_pixels_trace_point(&p, 3, 0, &out) == 0);
    try expect(tidal_pixels_trace_point(&p, 1, 2, &out) == 0);
    try expect(tidal_pixels_trace_point(&p, 1, std.math.nan(f32), &out) == 0);
    try expect(tidal_pixels_trace_point(&p, 1, 0.5, null) == 0);
    try expect(out[0] == 50 and out[1] == 77);
    try expect(tidal_pixels_trace(null, &p, &v, 1, 0xffffff, 255) == 0);
    try expect(tidal_pixels_trace(ctx, null, &v, 1, 0xffffff, 255) == 0);
    try expect(tidal_pixels_trace(ctx, &p, null, 1, 0xffffff, 255) == 0);
    var misaligned: [13]u8 align(4) = @splat(0);
    try expect(tidal_pixels_trace(ctx, &p, @ptrCast(&misaligned[1]), 1, 0xffffff, 255) == 0);
    try expect(tidal_pixels_trace(ctx, &p, &v, 1, 0xffffff, 256) == 0);
    try expect(tidal_pixels_trace(ctx, &p, &v, 17, 0xffffff, 255) == 0);
    p.count = (1 << 20) + 1;
    try expect(tidal_pixels_trace(ctx, &p, &v, 1, 0xffffff, 255) == 0);
    p.count = 0;
    try expect(tidal_pixels_trace(ctx, &p, null, 1, 0xffffff, 255) == 1);
    try expect(std.mem.allEqual(u8, data, 0));
    p.count = 3;
    try expect(tidal_pixels_push_clip(ctx, 6, 2, 1, 1) == 1);
    try expect(tidal_pixels_trace(ctx, &p, &v, 2, 0xaaffcc, 255) == 1);
    try expect(tidal_pixels_trace_point(&p, 1, v[1], &out) == 1);
    try expect(out[0] == 6.5 and out[1] == 2.5);
    for (0..5) |y| {
        for (0..13) |x| {
            const actual = tidal_pixels_color_at(ctx, @intCast(x), @intCast(y));
            try expect(actual == if (x == 6 and y == 2) @as(u32, 0xaaffcc) else 0);
        }
    }
}

test "vector helpers check transform results, allow in-place inversion and leave failed outputs alone" {
    const t = std.testing;
    var map = Matrix{ .a = 2, .d = -4, .tx = 8, .ty = 12 };
    var p: [2]f32 = undefined;
    try t.expectEqual(1, tidal_pixels_transform_point(&map, 3, 5, &p));
    try t.expectEqual([2]f32{ 14, -8 }, p);
    try t.expectEqual(1, tidal_pixels_transform_inverse(&map, &map));
    try t.expectEqual(1, tidal_pixels_transform_point(&map, p[0], p[1], &p));
    try t.expectEqual([2]f32{ 3, 5 }, p);
    try t.expectEqual(1, tidal_pixels_transform_vector(&map, 6, -20, &p));
    try t.expectEqual([2]f32{ 3, 5 }, p);
    const sentinel = map;
    try t.expectEqual(0, tidal_pixels_transform_inverse(&.{ .a = 0 }, &map));
    try t.expectEqual(0, tidal_pixels_transform_inverse(&.{ .d = 1e-7 }, &map));
    try t.expectEqual(0, tidal_pixels_transform_inverse(&.{ .tx = std.math.nan(f32) }, &map));
    try t.expectEqual(0, tidal_pixels_transform_inverse(null, null));
    try t.expectEqualDeep(sentinel, map);
    try t.expectEqual(0, tidal_pixels_transform_point(null, 3, 5, null));
    try t.expectEqual(0, tidal_pixels_transform_point(&.{ .a = max_coord }, 2, 4, &p));
    try t.expectEqual(0, tidal_pixels_transform_vector(&.{ .d = max_coord }, 2, 4, &p));
    try t.expectEqual(0, tidal_pixels_transform_vector(null, 1, std.math.inf(f32), &p));
    try t.expectEqual([2]f32{ 3, 5 }, p);
    try t.expectEqual(1, tidal_pixels_transform_inverse(null, &map));
    try t.expectEqualDeep(Matrix{}, map);
}

test "vector queries return no result on isolated moves and reject invalid queries atomically" {
    const t = std.testing;
    try t.expectEqual(32, @sizeOf(PathBounds));
    try t.expectEqual(32, @sizeOf(PathNearest));
    try t.expectEqual(8, @offsetOf(PathNearest, "distance"));
    try t.expectEqual(24, @offsetOf(PathNearest, "segment"));
    const commands = [_]PathCommand{
        .{ .kind = 0, .x1 = 2, .y1 = 1 },
        .{ .kind = 1, .x1 = 4, .y1 = 1 },
        .{ .kind = 1, .x1 = 4, .y1 = 3 },
        .{ .kind = 4 },
    };
    const move = tidal_pixels_path_create(&commands, 1, 0.2).?;
    defer tidal_pixels_path_destroy(move);
    const path = tidal_pixels_path_create(&commands, commands.len, 0.2).?;
    defer tidal_pixels_path_destroy(path);
    const old = PathBounds{ .min_x = 1, .min_y = 2, .max_x = 3, .max_y = 4 };
    var b = old;
    const prev = PathNearest{ .x = 1, .y = 2, .distance = 3, .t = 4, .segment = 5, .reserved = 6 };
    var hit = prev;
    try t.expectEqual(0, tidal_pixels_path_bounds(move, null, 0, &b));
    try t.expectEqual(0, tidal_pixels_path_nearest(move, null, 2, 1, &hit));
    try t.expectEqual(-1, tidal_pixels_path_bounds(null, null, 0, &b));
    try t.expectEqual(-1, tidal_pixels_path_nearest(null, null, 2, 1, &hit));
    try t.expectEqual(-1, tidal_pixels_path_bounds(path, null, 0, null));
    try t.expectEqual(-1, tidal_pixels_path_nearest(path, null, 1, 1, null));
    try t.expectEqual(-1, tidal_pixels_path_nearest(path, null, std.math.nan(f32), 2, &hit));
    try t.expectEqual(-1, tidal_pixels_path_nearest(path, &.{ .tx = max_coord }, 2, 1, &hit));
    for ([_]f32{ -1, 16385, std.math.nan(f32) }) |w| try t.expectEqual(-1, tidal_pixels_path_bounds(path, null, w, &b));
    try t.expectEqualDeep(prev, hit);
    try t.expectEqualDeep(old, b);
    try t.expectEqual(1, tidal_pixels_path_bounds(path, null, 2, &b));
    try t.expectEqualDeep(PathBounds{ .min_x = 1, .min_y = 0, .max_x = 5, .max_y = 4 }, b);
    try t.expectEqual(1, tidal_pixels_path_nearest(path, null, 3, 2, &hit));
    try t.expectEqualDeep(PathNearest{ .x = 3, .y = 2, .distance = 0, .t = 0.5, .segment = 2 }, hit);
}

test "invalid gradient, transform or dimensions cannot leave a partial paint" {
    const t = std.testing;
    const ctx = tidal_pixels_create(8, 7).?;
    defer tidal_pixels_destroy(ctx);
    const commands = [_]PathCommand{
        .{ .kind = 0, .x1 = 0, .y1 = 0 },
        .{ .kind = 1, .x1 = 0, .y1 = 6 },
        .{ .kind = 1, .x1 = 8, .y1 = 6 },
        .{ .kind = 4 },
    };
    const path = tidal_pixels_path_create(&commands, commands.len, 0.5).?;
    defer tidal_pixels_path_destroy(path);
    var g: gradient.Paint = .{ .kind = 0, .spread = 0, .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 7, .count = 2, .stops = undefined };
    g.stops[0] = .{ .offset = 0, .rgb = 0xb2cef8, .alpha = 255 };
    g.stops[1] = .{ .offset = 1, .rgb = 0xfa3622, .alpha = 128 };
    try t.expectEqual(1, tidal_pixels_paint_rect(ctx, 0, 0, 8, 7, 2, &g, 255));
    var expected: [8 * 7 * 3]u8 = undefined;
    @memcpy(&expected, ctx.surface.bytes);
    try t.expectEqual(0, tidal_pixels_paint_rect(ctx, 0, 0, 5, 5, -1, &g, 255));
    try t.expectEqual(0, tidal_pixels_fill_gradient(ctx, path, null, 2, &g, 255));
    try t.expectEqual(0, tidal_pixels_fill_gradient(ctx, path, null, 1, null, 255));
    try t.expectEqual(0, tidal_pixels_stroke_gradient(ctx, path, null, 1, &g, 256));
    try t.expectEqual(0, tidal_pixels_stroke_gradient(ctx, path, null, 0, &g, 255));
    try t.expectEqual(0, tidal_pixels_stroke_gradient(ctx, path, &.{ .ty = std.math.inf(f32) }, 1, &g, 255));
    g.stops[1].offset = -1;
    try t.expectEqual(0, tidal_pixels_paint_rect(ctx, 0, 0, 5, 5, 1, &g, 255));
    try t.expectEqual(0, tidal_pixels_fill_gradient(ctx, path, null, 1, &g, 255));
    try t.expectEqual(0, tidal_pixels_stroke_gradient(ctx, path, null, 1, &g, 255));
    try t.expectEqualSlices(u8, &expected, ctx.surface.bytes);
    g.stops[1].offset = 1;
    try t.expectEqual(1, tidal_pixels_fill_gradient(ctx, path, null, 1, &g, 255));
    try t.expectEqual(1, tidal_pixels_stroke_gradient(ctx, path, null, 1, &g, 255));
    try t.expect(!std.mem.eql(u8, &expected, ctx.surface.bytes));
}

test "a context owns a copy of each validated atlas across resizes and PNG replacement" {
    const t = std.testing;
    const data = "TKA1\x00\x00\x01\x00" ++
        "\x77\x6d\x00\x00\x1c\x00\x00\x00\x03\x00\x02\x00\xff\xff\x02\x00\x10\x02\x10\x00" ++
        "\xff\x80\x00\x00\x40\xff";
    const ctx = tidal_pixels_create(4, 4) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    try expect(tidal_pixels_set_atlas(null, data, data.len) == 0);
    const staged = (tidal_pixels_input(ctx, data.len) orelse return error.OutOfMemory)[0..data.len];
    @memcpy(staged, data);
    try expect(tidal_pixels_set_atlas(ctx, staged.ptr, staged.len) == 1);
    @memset(staged, 0);

    const marker = font.Metrics{ .advance = 42, .fallback = 500 };
    var m = marker;
    try expect(tidal_pixels_metrics(ctx, "海", 3, 16, 0, 0, null) == 0);
    try expect(tidal_pixels_metrics(ctx, "海", 2, 16, 0, 0, &m) == 0);
    try expect(tidal_pixels_metrics(ctx, null, 1, 16, 0, 0, &m) == 0);
    try expect(tidal_pixels_metrics(ctx, "", 4097, 16, 0, 0, &m) == 0);
    try expect(tidal_pixels_metrics(ctx, "", 0, 16, 2, 0, &m) == 0);
    try expect(tidal_pixels_metrics(ctx, "", 0, 16, 0, std.math.nan(f32), &m) == 0);
    try t.expectEqual(marker, m);
    try expect(tidal_pixels_metrics(null, "海", 3, 16, 0, 0, &m) == 1);
    try t.expectEqual(tidal_pixels_measure("海", 3, 16, 0, 0), m.advance);
    try expect(m.fallback == 0 and m.missing == 1);

    try expect(tidal_pixels_set_atlas(ctx, null, data.len) == 0);
    try expect(tidal_pixels_set_atlas(ctx, data, 0) == 0);
    try expect(tidal_pixels_set_atlas(ctx, data, data.len - 1) == 0);
    try expect(tidal_pixels_set_atlas(ctx, data, font.PackedAtlas.max_bytes + 1) == 0);
    try expect(tidal_pixels_resize(ctx, 12, 6) == 1);
    try expect(tidal_pixels_text(ctx, 2, 1, "海", 3, 16, 0, 0, 0xffffff, 255) == 8.25);
    try t.expectEqual(0xffffff, tidal_pixels_color_at(ctx, 1, 3));
    try t.expectEqual(0x808080, tidal_pixels_color_at(ctx, 2, 3));

    var png: [512]u8 = undefined;
    var stream = std.io.fixedBufferStream(&png);
    try @import("png_encode.zig").encode(stream.writer(), ctx.surface.image());
    try expect(tidal_pixels_load_png_status(ctx, &png, @intCast(stream.pos), 0, 0, 0, 2) == .ok);
    try expect(tidal_pixels_metrics(ctx, "海", 3, 16, 1, 0, &m) == 1);
    try t.expectEqual(font.Metrics{ .advance = 8.25, .baseline = 16 * 0.864, .left = -1, .top = 2, .right = 2, .bottom = 4, .fallback = 1 }, m);

    try expect(tidal_pixels_set_atlas(ctx, data, data.len) == 1);
    try expect(tidal_pixels_set_atlas(ctx, null, 0) == 1);
    try expect(tidal_pixels_set_atlas(ctx, null, 0) == 1);
    try expect(tidal_pixels_metrics(ctx, "海", 3, 16, 0, 0, &m) == 1);
    try expect(m.fallback == 0 and m.missing == 1);
    try expect(tidal_pixels_metrics(ctx, "ii", 2, 16, 0, -32, &m) == 1);
    try t.expectEqual(0, m.advance);
    try expect(tidal_pixels_set_atlas(ctx, data, data.len) == 1);
}

test "PNG and Kitty share a reusable output buffer independent of clips and staging" {
    const t = std.testing;
    try expect(tidal_pixels_encode_png(null) == 0);
    const ctx = tidal_pixels_create(96, 32) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    try expect(tidal_pixels_clear(ctx, 0x112233) == 1);
    try expect(tidal_pixels_push_clip(ctx, 12, 3, 60, 30) == 1);
    try expect(tidal_pixels_clear(ctx, 0x605040) == 1);
    const input = tidal_pixels_input(ctx, 3).?;
    @memcpy(input[0..3], "abc");
    const len = tidal_pixels_encode_png(ctx);
    try expect(len > 0 and len < 96 * 32);
    const bytes = tidal_pixels_output(ctx).?[0..len];
    try t.expectEqualStrings("abc", input[0..3]);
    var decoded = try @import("png.zig").decodeExact(t.allocator, bytes, 0);
    defer decoded.deinit(t.allocator);
    try t.expectEqualSlices(u8, ctx.surface.bytes, decoded.rgb);
    try expect(ctx.depth == 1 and tidal_pixels_pop_clip(ctx) == 1);
    try expect(tidal_pixels_remove_kitty(ctx, 2) > 0);
    try expect(tidal_pixels_output(ctx).?[0] == 0x1b);
    try t.expectEqual(len, tidal_pixels_encode_png(ctx));
    try expect(tidal_pixels_output(ctx).?[0] == 0x89);
    try expect(tidal_pixels_resize(ctx, 32, 32) == 1);
    try expect(tidal_pixels_output(ctx) == null);
}

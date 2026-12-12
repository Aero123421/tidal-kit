//! Optional Tidal Pixels C / Wasm ABI. No terminal ownership or direct I/O.
//! Storage, drawing state and transfer buffers are private to each context.
const std = @import("std");
const builtin = @import("builtin");
const gfx = @import("raster.zig");
const Image = @import("image.zig").Image;
const font = @import("typeface.zig");
const alloc = if (builtin.target.cpu.arch.isWasm()) std.heap.wasm_allocator else if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const max_pixels = 8 * 1024 * 1024;
const max_string = 4096;
const max_coord = 1048576;
const max_clips = 32;

const Context = struct {
    surface: gfx.Surface,
    view: gfx.Canvas,
    stack: [max_clips]gfx.Canvas = undefined,
    depth: usize = 0,
    blur: []u8 = &.{},
    input: []u8 = &.{},
    output: []u8 = &.{},
    ready: usize = 0,

    fn release(ctx: *Context) void {
        alloc.free(ctx.surface.bytes);
        alloc.free(ctx.blur);
        alloc.free(ctx.input);
        alloc.free(ctx.output);
    }

    // Kitty operations use a separate reusable output buffer.
    fn encode(ctx: *Context, id: u32, cols: u32, rows: u32, remove: bool) u32 {
        ctx.ready = 0;
        if (id == 0 or (!remove and !sizeOK(cols, rows))) return 0;
        const n = ctx.surface.bytes.len;
        const space = if (remove) 80 else 192 + 4 * (n / 3) + 24 * ((n + 3071) / 3072);
        if (ctx.output.len < space) {
            const buf = alloc.alloc(u8, space) catch return 0;
            alloc.free(ctx.output);
            ctx.output = buf;
        }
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
    ctx.release();
    ctx.* = .{ .surface = pixels, .view = pixels.canvas() };
    return 1;
}
export fn tidal_pixels_destroy(handle: ?*Context) void {
    const ctx = handle orelse return;
    ctx.release();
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
export fn tidal_pixels_input(handle: ?*Context, n: u32) ?[*]u8 {
    const ctx = handle orelse return null;
    if (n == 0 or n > 3 * max_pixels) return null;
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
export fn tidal_pixels_text(handle: ?*Context, x: f32, y: f32, value: ?[*]const u8, len: u32, size: f32, bold: u32, tracking: f32, rgb: u32, alpha: u32) f32 {
    const ctx = handle orelse return -1;
    if (!ink(rgb, alpha) or !position(x) or !position(y)) return -1;
    var style = typeStyle(size, bold, tracking) orelse return -1;
    style.color = rgb;
    style.alpha = @intCast(alpha);
    return @max(0, font.text(ctx.view, x, y, string(value, len) orelse return -1, style));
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
};

/// Atomic replacement. The PNG may reside in the handle's input buffer.
export fn tidal_pixels_load_png(handle: ?*Context, data: ?[*]const u8, n: u32, max_width: u32, max_height: u32, background: u32) u32 {
    return @intFromBool(tidal_pixels_load_png_status(handle, data, n, max_width, max_height, background, 0) == .ok);
}

/// Extended PNG operation returns a status code, with zero indicating success.
/// Flag 1 enables tall sources. No flag can raise the output or area limits.
export fn tidal_pixels_load_png_status(handle: ?*Context, data: ?[*]const u8, n: u32, max_width: u32, max_height: u32, background: u32, flags: u32) PngStatus {
    const ctx = handle orelse return .invalid_options;
    if (ctx.depth != 0 or flags > 1) return .invalid_options;
    if (n > 16 * 1024 * 1024) return .too_large;
    const bitmap = @import("png.zig").decodeDetailed(alloc, (data orelse return .invalid_options)[0..n], .{
        .max_width = max_width,
        .max_height = max_height,
        .background = background,
        .allow_tall = flags == 1,
    }) catch |err| return switch (err) {
        error.InvalidOptions => .invalid_options,
        error.InvalidPng => .invalid_png,
        error.UnsupportedPng => .unsupported,
        error.ImageTooLarge => .too_large,
        error.AnimatedPng => .animated,
        error.OutOfMemory => .no_memory,
    };
    const pixels = gfx.Surface.init(bitmap.width, bitmap.height, bitmap.rgb) catch {
        alloc.free(bitmap.rgb);
        return .invalid_options;
    };
    const reuse = ctx.input;
    ctx.input = &.{};
    ctx.release();
    ctx.* = .{ .surface = pixels, .view = pixels.canvas(), .input = reuse };
    return .ok;
}

test "PNG status operation and legacy ABI preserve the surface on failure" {
    const ctx = tidal_pixels_create(2, 3) orelse return error.OutOfMemory;
    defer tidal_pixels_destroy(ctx);
    try expect(tidal_pixels_clear(ctx, 0x123456) == 1);
    const ptr = tidal_pixels_data(ctx);
    try expect(tidal_pixels_load_png(ctx, "x", 1, 1, 1, 0) == 0);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 1, 1, 0, 0) == .invalid_png);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 1, 1, 0, 2) == .invalid_options);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 1, 8193, 0, 1) == .invalid_options);
    try expect(tidal_pixels_push_clip(ctx, 0, 0, 1, 1) == 1);
    try expect(tidal_pixels_load_png_status(ctx, "x", 1, 1, 1, 0, 1) == .invalid_options);
    try expect(tidal_pixels_pop_clip(ctx) == 1);
    try expect(tidal_pixels_data(ctx) == ptr and ctx.surface.image().pixel(1, 2) == 0x123456);
}

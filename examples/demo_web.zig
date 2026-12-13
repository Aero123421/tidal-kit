//! Bridge for TidalDemo.html. All scene drawing, input parsing and SVG
//! generation come from the terminal app. Private to the bundled page.
const std = @import("std");
const ui = @import("tidal");
const demo = @import("demo.zig");

var storage: [512]u8 = undefined;
var clipboard: [512]u8 = undefined;
var incoming: [4096]u8 = undefined;
var model: demo.Demo = undefined;
var screen: ui.testing.Screen(*demo.Demo) = undefined;
var ready = false;
var cells: [100 * 30][7]u32 = undefined;
var document: [512 * 1024]u8 = undefined;

fn fits(cols: usize, rows: usize) bool {
    return cols >= 36 and cols <= 100 and rows >= 12 and rows <= 30;
}

export fn start(cols: usize, rows: usize, reduced: u32) void {
    if (!fits(cols, rows)) return;
    if (ready) screen.deinit();
    model = demo.sample(&storage, &clipboard);
    model.time = 2; // Match the first frame to the README.
    screen = ui.testing.init(std.heap.wasm_allocator, &model, cols, rows, .{ .fps = 40, .reduced_motion = reduced != 0 }) catch unreachable;
    ready = true;
}

export fn size(cols: usize, rows: usize) void {
    if (!ready or !fits(cols, rows)) return;
    screen.resize(cols, rows) catch unreachable;
}

export fn input() [*]u8 {
    return &incoming;
}

// The browser submits one complete key, SGR mouse event or paste at a time.
export fn send(n: usize, paste: u32) u32 {
    if (!ready or screen.finished() or n > incoming.len) return 0;
    const bytes = incoming[0..n];
    if (paste != 0) {
        if (model.page != 2) return 0;
        screen.paste(bytes);
        return @intFromBool(!model.bad);
    }
    screen.feed(bytes);
    screen.timeout();
    return 1;
}

export fn motion(reduced: u32) void {
    if (!ready) return;
    screen.loop.frame.reduced_motion = reduced != 0;
    screen.loop.redraw = true;
    model.paused = true;
    model.last = 0;
}

export fn tick(ms: u32) usize {
    if (!ready) return 0;
    const stats = screen.step(ms) orelse return 0;
    if (stats.bytes == 0) return 0;
    // Keep the browser independent of Zig struct padding and tail layout.
    for (screen.renderer.grid.cells, 0..) |c, i| {
        const flags: u32 = @as(u8, @bitCast(c.style.attrs));
        const wide: u32 = @intFromBool(c.tail.wide);
        cells[i] = .{ c.cp, c.tail.a, c.tail.b, c.tail.c, c.style.fg, c.style.bg, flags | (wide << 8) };
    }
    return @intFromPtr(&cells);
}

export fn state() u32 {
    if (!ready) return 0;
    const running: u32 = @intFromBool(model.animating() and !model.reduced);
    const stopped: u32 = @intFromBool(screen.finished());
    return model.page | (running << 2) | (stopped << 3) | (model.mode << 4);
}

export fn svg() usize {
    if (!ready) return 0;
    var out = std.io.fixedBufferStream(&document);
    screen.writeSvg(out.writer()) catch return 0;
    return out.pos;
}

export fn svgptr() [*]u8 {
    return &document;
}

//! Encode a TestScreen as a first frame and sparse patches of changed half-blocks.
//! Only the pixel colors come from the app. The SVG supplies the playback clock.
const std = @import("std");
const art = @import("coast_art.zig");
const ui = @import("tidal");
const width = art.columns;
const height = art.rows * 2;
const frame_ms = 100;

pub fn record(screen: anytype, writer: anytype, still: bool) !void {
    try writer.writeAll(
        \\<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="504" viewBox="0 0 160 72" shape-rendering="crispEdges" role="img" aria-labelledby="title desc">
        \\<title id="title">Tidal Kit</title>
        \\<desc id="desc">A sailboat off the lighthouse at sunset. The terminal draws two colors per cell with the upper half block.</desc>
        \\
    );
    if (!still) try writer.writeAll(
        \\<style>
        \\@media (prefers-reduced-motion:no-preference) {
        \\  @keyframes paint {from,to {visibility:visible}}
        \\  .patch {animation-name:paint}
        \\}
        \\</style>
        \\
    );
    try writer.writeAll(
        \\<g transform="translate(0 .5)" fill="none">
        \\
    );
    var last: [height][width]u32 = undefined;
    const count: usize = if (still) 1 else art.frames;
    for (0..count) |n| {
        _ = screen.step(if (n == 0) 0 else frame_ms) orelse return error.MissingFrame;
        const cells = screen.renderer.canvas();
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var paths = std.AutoArrayHashMap(u32, std.ArrayList(u8)).init(a);
        for (0..height) |y| {
            var x: usize = 0;
            while (x < width) {
                const color = try sample(cells, x, y);
                if (n != 0 and color == last[y][x]) {
                    x += 1;
                    continue;
                }
                const start = x;
                while (x < width and try sample(cells, x, y) == color and (n == 0 or last[y][x] != color)) : (x += 1)
                    last[y][x] = color;
                const path = try paths.getOrPut(color);
                if (!path.found_existing) path.value_ptr.* = std.ArrayList(u8).init(a);
                try path.value_ptr.writer().print("M{d} {d}h{d}", .{ start, y, x - start });
            }
        }
        if (n != 0) try writer.print("<g class=\"patch\" visibility=\"hidden\" style=\"animation-delay:{d}ms;animation-duration:{d}ms\">\n", .{ n * frame_ms, (art.frames - n) * frame_ms });
        for (paths.keys(), paths.values()) |color, path|
            try writer.print("<path stroke=\"#{x:0>6}\" d=\"{s}\"/>\n", .{ color, path.items });
        if (n != 0) try writer.writeAll("</g>\n");
    }
    try writer.writeAll("</g>\n</svg>\n");
}

fn sample(c: ui.Canvas, x: usize, y: usize) !u32 {
    const cell = c.get(x, y / 2);
    if (cell.cp != '▀') return error.NotHalfBlock;
    return if (y % 2 == 0) cell.style.fg else cell.style.bg;
}

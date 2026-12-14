//! zig build bench-layers -Doptimize=ReleaseSafe
//! Repaint one unchanged preview while another part of a TUI is active.
//! No terminal or image decoder is involved. Clear before each timed draw.
const std = @import("std");
const ui = @import("tidal");

const columns = 150;
const rows = 47;
const side = 2048;
const iterations = 21;
const replays = 51;
const area = ui.Rect{ .w = columns, .h = rows };

fn report(writer: anytype, name: []const u8, samples: []u64) !void {
    std.mem.sort(u64, samples, {}, std.sort.asc(u64));
    try writer.print("{s:>20}  n={d:>4}  median={d:>9} ns  p90={d:>9} ns\n", .{
        name, samples.len, samples[samples.len / 2], samples[samples.len * 9 / 10],
    });
}

pub fn main() !void {
    const a = std.heap.page_allocator;
    const rgb = try a.alloc(u8, 3 * side * side);
    defer a.free(rgb);
    const src = try ui.raster.Surface.init(side, side, rgb);
    src.canvas().clear(0);
    src.canvas().gradient(.{ .x = 0, .y = 0, .w = side, .h = side }, 0, 0x111122, 0xccaa88, 255);
    const image = src.image();

    var renderer = try ui.Renderer.init(a, columns, rows + 1);
    defer renderer.deinit();
    const screen = renderer.canvas();
    const pane = screen.view(area);
    const buf = try a.alloc(u8, columns * (rows + 1) * 128);
    defer a.free(buf);
    var sink = std.io.fixedBufferStream(buf);

    screen.clear(.{});
    image.drawTo(pane, .{});
    var layer = try ui.Layer.capture(a, pane);
    defer layer.deinit();
    const first = try renderer.present(sink.writer());
    const reference = try a.dupe(u8, sink.getWritten());
    defer a.free(reference);
    screen.clear(.{});
    layer.draw(pane, .{});
    renderer.invalidate();
    sink.reset();
    _ = try renderer.present(sink.writer());
    if (first.bytes == 0 or !std.mem.eql(u8, reference, sink.getWritten())) return error.ReplayMismatch;

    var direct: [iterations]u64 = undefined;
    var capture: [iterations]u64 = undefined;
    var replay: [iterations * replays]u64 = undefined;
    var timer = try std.time.Timer.start();
    for (0..iterations) |i| {
        screen.clear(.{});
        sink.reset();
        timer.reset();
        image.drawTo(pane, .{});
        if ((try renderer.present(sink.writer())).bytes != 0) return error.UnstableImage;
        direct[i] = timer.read();

        timer.reset();
        var copied = try ui.Layer.capture(a, pane);
        capture[i] = timer.read();
        std.mem.doNotOptimizeAway(copied.cells.ptr);
        copied.deinit();

        for (0..replays) |j| {
            screen.clear(.{});
            sink.reset();
            timer.reset();
            layer.draw(pane, .{});
            if ((try renderer.present(sink.writer())).bytes != 0) return error.UnstableLayer;
            replay[i * replays + j] = timer.read();
        }
    }
    const out = std.io.getStdOut().writer();
    try out.print("RGB {d}x{d}, pane {d}x{d}, layer {d} bytes, identical first frame {d} bytes, idle 0 bytes\n", .{
        side, side, columns, rows, layer.cells.len * @sizeOf(ui.Cell), first.bytes,
    });
    try report(out, "sample + diff", &direct);
    try report(out, "capture only", &capture);
    try report(out, "replay + diff", &replay);
}

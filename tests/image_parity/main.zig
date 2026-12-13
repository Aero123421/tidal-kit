const std = @import("std");
const t = @import("tidal");

fn pathScene(out: anytype) !void {
    var rgb: [48 * 32 * 3]u8 = undefined;
    const surface = try t.raster.Surface.init(48, 32, &rgb);
    const p = surface.canvas();
    var storage: [128]t.vector.Vertex = undefined;
    var path = t.vector.Path.init(&storage);
    path.tolerance = 0.125;
    try path.moveTo(3, 3);
    try path.lineTo(17, 3);
    try path.quadraticTo(23, 4, 19, 13);
    try path.cubicTo(17, 18, 2, 19, 3, 3);
    try path.close();
    try path.moveTo(7, 7);
    try path.lineTo(11, 7);
    try path.lineTo(11, 10);
    try path.lineTo(7, 10);
    try path.close();

    const m = (t.vector.Transform{}).scaled(1.5, 1.25).translated(4, 2);
    const fill = t.vector.Fill{ .transform = m, .color = 0x64ced3, .alpha = 178 };
    const stroke = t.vector.Stroke{ .transform = m, .width = 1.75, .color = 0xffdf97, .alpha = 211 };
    p.clear(0x172330);
    try path.fill(p, fill);
    try path.stroke(p, stroke);
    try out.writeByte(@intCast(surface.w));
    try out.writeByte(@intCast(surface.h));
    try out.writeByte(@intFromBool(try path.contains(17, 12, fill)));
    try out.writeByte(@intFromBool(try path.contains(17, 12, .{ .transform = m, .rule = .non_zero })));
    try out.writeByte(@intFromBool(try path.containsStroke(9, 6, stroke)));
    try out.writeAll(&rgb);
}

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    try pathScene(out);
    var rgb = [_]u8{0} ** (13 * 7 * 3);
    const surface = try t.raster.Surface.init(13, 7, &rgb);
    const p = surface.canvas();
    p.gradient(.{ .x = 0, .y = 0, .w = 13, .h = 7 }, 0, 0x123456, 0x341142, 255);
    const clip = p.clip(.{ .x = 2, .y = 1, .w = 9, .h = 5 });
    clip.rect(.{ .x = 0, .y = 2, .w = 8, .h = 5 }, 2, 0x20cf95, 170);
    clip.line(1, 6, 10, 0, 1.5, 0xffcc66, 204);
    p.circle(10, 4, 2, 0x759bff, 180);
    p.pixel(12, 0, 0xff0099, 255);
    try out.writeAll(&rgb);

    for ([_]t.image.Fit{ .contain, .stretch, .cover }) |fit| {
        for ([_]t.image.Mode{ .quadrants, .half, .mono, .quadrants }, 0..) |mode, i| {
            var r = try t.Renderer.init(std.heap.page_allocator, 10, 5);
            defer r.deinit();
            if (i == 3) r.setMode(.mono);
            const area = r.canvas().view(.{ .x = 2, .y = 1, .w = 12, .h = 7 });
            const opts = t.image.Options{ .fit = fit, .mode = mode, .background = 0x345678, .monochrome = r.mode == .mono };
            surface.image().drawTo(area, opts);
            try t.snapshot.write(&r.grid, out);
            try out.writeByte(0);
            _ = try r.present(out);
            try out.writeByte(0);
            const raw = try t.image.Image.init(13, 7, &rgb);
            raw.drawTo(area, opts);
            if ((try r.present(out)).bytes != 0) return error.UnexpectedRedraw;
        }
    }
}

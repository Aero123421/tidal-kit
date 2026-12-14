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
    const b = (try path.strokeBounds(.{ .transform = m, .width = 1.5 })).?;
    try std.testing.expect(b.min_y == 5 and b.contains(19, 5));
    const snap = (try path.nearest(19, 2.75, m)).?;
    try std.testing.expect(snap.point.x == 19 and snap.point.y == 5.75 and snap.distance == 3 and snap.t == 0.5 and snap.segment == 0);
    const flip = (t.vector.Transform{}).scaled(2, -4).translated(8, 12);
    const d = flip.applyVector(.{ .x = 3, .y = 5 });
    const q = (try flip.inverse()).apply(.{ .x = 14, .y = -8 });
    try std.testing.expect(d.x == 6 and d.y == -20 and q.x == 3 and q.y == 5);
    try out.writeAll(&rgb);

    var bytes: [50 * 26 * 3]u8 = undefined;
    const dest = (try t.raster.Surface.init(50, 26, &bytes)).canvas();
    dest.clear(0x03172f);
    var view = try t.image.Viewport.init(.{ .w = 48, .h = 32 }, .{ .w = 20, .h = 20 });
    if (view.pixelAt(.{ .x = 2, .y = 1 }) != null) return error.HitMargin;
    const center = view.pixelAt(.{ .x = 10, .y = 10 }) orelse return error.MissingPixel;
    if (center.x != 24 or center.y != 16) return error.WrongPixel;
    try dest.drawView(surface.image(), view, 1, 2, .auto, 255);
    view.zoomAt(4, .{ .x = 10, .y = 10 });
    view.drag(.{ .x = 2.5, .y = -1.25 });
    try view.resize(.{ .w = 22, .h = 18 });
    const moved = view.pixelAt(.{ .x = 11, .y = 9 }) orelse return error.MissingPixel;
    if (moved.x != 22 or moved.y != 16) return error.WrongPixel;
    try dest.drawView(surface.image(), view, 24, 1, .nearest, 221);
    const clip = dest.clip(.{ .x = 42, .y = 15, .w = 7, .h = 9 });
    try clip.drawView(surface.image(), view, 39, 13, .linear, 197);
    try out.writeAll(&bytes);

    const stops = [_]t.Gradient.Stop{
        .{ .offset = 0, .color = 0x123456 },
        .{ .offset = 0.5, .color = 0xd34e73, .alpha = 192 },
        .{ .offset = 0.5, .color = 0x34dda0, .alpha = 240 },
        .{ .offset = 1, .color = 0xff0022, .alpha = 0 },
    };
    const from = t.Gradient.Point{ .x = 20, .y = 14 };
    const to = t.Gradient.Point{ .x = 28, .y = 14 };
    const linear = try t.Gradient.init(.linear, .repeat, from, to, &stops);
    const radial = try t.Gradient.init(.radial, .reflect, from, to, &stops);
    const sweep = try t.Gradient.init(.sweep, .pad, from, to, &stops);
    const points = [_][2]f32{ .{ 20, 14 }, .{ 24, 14 }, .{ 14, 14 }, .{ 20, 4 }, .{ 30, 14 } };
    for ([_]*const t.Gradient{ &linear, &radial, &sweep }) |paint| {
        for (points) |xy| {
            const value = paint.sample(xy[0], xy[1]);
            try out.writeInt(u24, @intCast(value.color), .big);
            try out.writeByte(value.alpha);
        }
    }
    p.clear(0x0e1624);
    const layer = p.clip(.{ .x = 10, .y = 3, .w = 29, .h = 19 });
    layer.paintRect(.{ .x = 2, .y = 4, .w = 34, .h = 23 }, 7, &linear, 205);
    try path.fill(layer, .{ .transform = m, .rule = .non_zero, .gradient = &radial, .alpha = 183 });
    try path.stroke(layer, .{ .transform = m, .width = 2.25, .gradient = &sweep, .alpha = 229 });
    path.reset();
    try path.arc(39, 23, 6, 6, 0, -std.math.pi / 2.0);
    try path.lineTo(39, 23);
    try path.close();
    try path.arc(35, 27, 10, 3, 0.25, 4.25);
    try path.close();
    try path.fill(p, .{ .gradient = &sweep, .alpha = 199 });
    try path.stroke(p, .{ .width = 1.25, .color = 0xffda86, .alpha = 231 });
    try out.writeAll(&rgb);
    var png: [t.png.encodedSize(48, 32) catch unreachable]u8 = undefined;
    try out.writeAll(try t.png.encodeBuffer(&png, surface.image()));
}

fn traceScene(out: anytype) !void {
    const nan = std.math.nan(f32);
    const sparse = [_]f32{ 0, 7, nan, 4, std.math.inf(f32), -2, 9 };
    var dense = [_]f32{1} ** 97;
    dense[6] = 7;
    dense[81] = 6;
    dense[96] = 0;
    @memset(dense[32..58], nan);
    var rgb: [36 * 27 * 3]u8 = undefined;
    const p = (try t.raster.Surface.init(36, 27, &rgb)).canvas();
    p.clear(0x07101f);
    const extent = t.trace.Extent{ .min = 0, .max = 7 };
    const top = try t.trace.Raster.init(.{ .x = 2, .y = 1, .w = 32, .h = 11 }, sparse.len, extent, 4);
    try std.testing.expectError(error.InvalidStroke, top.draw(p, &sparse, .{ .thickness = 17 }));
    try top.draw(p, &sparse, .{});
    const bottom = try t.trace.Raster.init(.{ .x = 2, .y = 15, .w = 28, .h = 11 }, dense.len, extent, 4);
    const clip = p.clip(.{ .x = 2, .y = 15, .w = 25, .h = 11 });
    try bottom.draw(clip, &dense, .{ .thickness = 2.25, .color = 0xe68047, .alpha = 183 });
    for ([_]t.trace.Raster{ top, bottom }, [_][]const f32{ &sparse, &dense }) |lane, values| {
        for (values, 0..) |v, i| {
            if (lane.point(i, v)) |pt| {
                try out.writeByte(@intFromFloat(4 * pt.x));
                try out.writeByte(@intFromFloat(4 * pt.y));
            } else try out.writeAll(&.{ 255, 255 });
        }
    }
    try out.writeAll(&rgb);
}

fn atlasScene(out: anytype) !void {
    var data: [34]u8 = undefined;
    try std.io.getStdIn().reader().readNoEof(&data);
    const atlas = try t.typeface.PackedAtlas.init(&data);
    var rgb: [48 * 54 * 3]u8 = undefined;
    const surface = try t.raster.Surface.init(48, 54, &rgb);
    const canvas = surface.canvas();
    canvas.clear(0);
    const label = "海g月";
    for ([_]f32{ 16, 15, 16 }, 0..) |size, row| {
        const style = t.typeface.Style{
            .size = size,
            .bold = true,
            .tracking = 0.375,
            .fallback = if (row == 2) null else atlas.fallback(),
        };
        const m = t.typeface.metrics(label, style);
        const advance = t.typeface.text(canvas, 2, @floatFromInt(row * 18), label, style);
        try std.testing.expectEqual(m.advance, advance);
        for ([_]f32{ m.advance, m.baseline, m.left, m.top, m.right, m.bottom }) |value|
            try out.writeInt(u32, @bitCast(value), .little);
        try out.writeInt(u32, @intCast(m.fallback), .little);
        try out.writeInt(u32, @intCast(m.missing), .little);
    }
    try out.writeAll(&rgb);
}

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    try pathScene(out);
    try traceScene(out);
    try atlasScene(out);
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

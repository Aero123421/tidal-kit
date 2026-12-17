//! Browser adapter for the same generated terrain and comparison as Inspect.
//! The worker transfers these three buffers once. Dragging the split never
//! requires recomputing the terrain or copying the two 1280 x 544 frames.
const ui = @import("tidal");
const map = @import("inspect_map.zig");
const stride = map.width * 3;
const Frame = [map.height * stride]u8;
var frames: [3]Frame = undefined;

export fn width() usize {
    return map.width;
}

export fn height() usize {
    return map.height;
}

export fn frame(index: usize) [*]const u8 {
    return &frames[index];
}

export fn render() usize {
    const a = ui.raster.Surface.init(map.width, map.height, &frames[0]) catch unreachable;
    const b = ui.raster.Surface.init(map.width, map.height, &frames[1]) catch unreachable;
    map.draw(a, b, true);
    const pair = ui.compare.Pair{ .before = a.image(), .after = b.image() };
    for (0..map.height) |y| {
        pair.differenceRow(y, 0, .{}, frames[2][y * stride ..][0..stride]) catch unreachable;
    }
    return pair.measure(0).changed;
}

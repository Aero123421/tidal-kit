const std = @import("std");
const Scale = @import("tidal").Scale;

fn row(values: []const f64) !void {
    const out = std.io.getStdOut().writer();
    for (values, 0..) |v, i| {
        if (i > 0) try out.writeByte(',');
        const n: i32 = if (std.math.isNan(v)) -1 else @intFromFloat(@round(v));
        try out.print("{d}", .{n});
    }
    try out.writeByte(0);
}

pub fn main() !void {
    const x = Scale.init(.linear, 1750000000, 1750000100, 0, 600).?;
    const y = Scale.init(.log, 1, 10000, 80, 0).?;
    try row(&.{ x.project(1750000001).?, x.project(1750000010).?, x.invert(60).? });
    const gap = std.math.nan(f64);
    var data = [_]f64{ 0, 1, 10, 100, 1000, 10000, 10001, gap };
    for (&data) |*v| v.* = y.project(v.*) orelse gap;
    try row(&data);
    for (&data) |*v| v.* = y.invert(v.*) orelse gap;
    try row(&data);
    var ticks: [7]f64 = undefined;
    try row(Scale.init(.log, 100, 1, 0, 100).?.ticks(&ticks));
    const time = Scale.init(.linear, 1, 5, 8, 0).?;
    const series = @import("tidal").Series.init(&.{ 0, 1, 1, 1, 1, 1, 1, 1, 2, 3, 4, 5, 5, 6 }).?;
    const ys = [_]f64{ 2, 100, 1000, 10, 100, 0, 1, 10, 1, 1e5, 100, gap, 1, 3 };
    var picks: [3]f64 = undefined;
    for (&picks, [_]f64{ 7, 4, 0 }) |*pick, at| pick.* = @floatFromInt(series.nearest(time, at).?);
    try row(&picks);
    var it = series.points(&ys, time, y).?;
    var values: [56]f64 = undefined;
    var n: usize = 0;
    while (it.next()) |pt| : (n += 4) {
        values[n..][0..4].* = .{ @floatFromInt(pt.index), pt.x, pt.y, if (pt.move) 1 else 0 };
    }
    try row(values[0..n]);
}

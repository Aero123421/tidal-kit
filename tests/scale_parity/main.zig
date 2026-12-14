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
}

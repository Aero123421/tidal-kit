//! A recorded Projects session. Run zig build tour to regenerate docs/tour.svg.
//! Each frame is opaque. Without motion the first frame remains visible.
const std = @import("std");
const ui = @import("tidal");
const projects = @import("projects.zig");

const header =
    \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 840 400" width="840" height="400" role="img" aria-labelledby="title desc">
    \\<title id="title">Review a project</title>
    \\<desc id="desc">Type invoice to filter six projects. Press Enter to review Invoice export, then Enter to mark it complete. The action changes to Reopen.</desc>
    \\<style>
    \\@media (prefers-reduced-motion:no-preference) {
    \\  .filter {animation:reveal 1.4s step-end forwards}
    \\  .review {animation:reveal 3s step-end forwards}
    \\  .complete {animation:reveal 4.9s step-end forwards}
    \\  @keyframes reveal {from{opacity:0} to{opacity:1}}
    \\}
    \\</style>
    \\
;

const Shot = struct { class: []const u8, keys: []const u8, expected: []const u8 };
const shots = [_]Shot{
    .{ .class = "start", .keys = "", .expected = "1/6" },
    .{ .class = "filter", .keys = "invoice", .expected = "In progress  50%" },
    .{ .class = "review", .keys = "\r", .expected = "Mark complete?" },
    .{ .class = "complete", .keys = "\r", .expected = "Complete  100%" },
};

pub fn main() !void {
    var storage: projects.Storage = undefined;
    var model = try projects.init(&storage);
    var screen = try ui.testing.init(std.heap.page_allocator, &model, 84, 20, .{});
    defer screen.deinit();
    var out = std.io.bufferedWriter(std.io.getStdOut().writer());
    const writer = out.writer();
    try writer.writeAll(header);
    for (shots, 0..) |shot, i| {
        screen.feed(shot.keys);
        _ = screen.step(0) orelse return error.MissingFrame;
        try screen.expectContains(shot.expected);
        try writer.print("<g class=\"{s}\" opacity=\"{d}\">\n", .{ shot.class, @intFromBool(i == 0) });
        try screen.writeSvg(writer);
        try writer.writeAll("</g>\n");
    }
    try writer.writeAll("</svg>\n");
    try out.flush();
}

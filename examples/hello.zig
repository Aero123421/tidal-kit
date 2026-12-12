const std = @import("std");
const ui = @import("tidal");
const Hello = struct {
    pub fn event(_: *Hello, ev: ui.input.Event) ui.app.Action {
        return if (ev == .key and ev.key.code == .escape) .quit else .ignore;
    }
    pub fn draw(_: *Hello, c: ui.Canvas, frame: ui.app.Frame) void {
        const box = ui.widgets.panel(c, "Tidal Kit", .{});
        const v = box.view(box.bounds().inset(2, 1));
        _ = v.text(0, 0, "こんにちは、世界！   Esc to close", .{ .fg = 0x88fadb, .bg = 0x0b0e18 });
        if (v.h > 2) ui.widgets.progress(v.view(.{ .y = 2, .w = v.w, .h = 1 }), (ui.motion.Tween{ .duration = 1.5, .repeat = .ping_pong }).value(frame.seconds), .{});
    }
};
pub fn main() !void {
    var hello = Hello{};
    try ui.run(std.heap.page_allocator, &hello, .{ .fps = 30, .terminal = .{ .standalone = true, .focus = true } });
}

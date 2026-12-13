const std = @import("std");
const ui = @import("tidal");
const Counter = struct {
    count: u32 = 0,
    pub fn event(self: *Counter, ev: ui.input.Event) ui.app.Action {
        switch (ev) {
            .key => |k| if (k.code == .escape) return .quit else if (k.code != .enter) return .ignore,
            .mouse => |m| if (m.kind != .press or m.button != .left) return .ignore,
            else => return .ignore,
        }
        self.count +|= 1;
        return .redraw;
    }
    pub fn draw(self: *Counter, c: ui.Canvas, _: ui.app.Frame) void {
        c.clear(.{ .bg = 0x0b0e18 });
        const v = ui.widgets.panel(ui.layout.center(c, 42, 7), "Tidal Kit", .{});
        _ = v.print(2, 1, "カウント   {d}", .{self.count}, .{ .fg = 0x69e1e5, .bg = 0x0b0e18 });
        _ = v.text(2, 3, "Enter / click  +1       Esc  quit", .{ .bg = 0x0b0e18 });
    }
};
pub fn main() !void {
    var model = Counter{};
    try ui.run(std.heap.page_allocator, &model, .{ .terminal = .{ .standalone = true, .mouse = true } });
}

test "the interactive model also works without a terminal" {
    var model = Counter{};
    var screen = try ui.testing.init(std.testing.allocator, &model, 50, 9, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("カウント   0");
    _ = screen.press(.enter);
    try std.testing.expect(screen.step(0).?.bytes > 0);
    try screen.expectContains("カウント   1");
    try std.testing.expect(screen.step(1000) == null);
    try std.testing.expect(screen.press(.escape) == .quit);
}

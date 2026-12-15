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
        var v = c;
        if (c.w >= 42 and c.h >= 7) {
            const panel = ui.widgets.panel(ui.layout.center(c, 42, 7), "Tidal Kit", .{});
            v = panel.view(panel.bounds().inset(2, 1));
        }
        const label = "カウント   ";
        const fits = ui.unicode.width(label) + std.fmt.count("{d}", .{self.count}) <= v.w;
        _ = v.print(0, 0, "{s}{d}", .{ if (fits) label else "", self.count }, .{ .fg = 0x69e1e5, .bg = 0x0b0e18 });
        if (v.h > 1) {
            const hint = switch (v.w) {
                0...11 => "Esc",
                12...32 => "Enter +1 Esc",
                else => "Enter / click  +1       Esc  quit",
            };
            _ = v.text(0, @min(v.h - 1, 2), hint, .{ .bg = 0x0b0e18 });
        }
    }
};
pub fn main() !void {
    const usage = "usage: {s} [--snapshot]\n" ++
        "Press Enter or click to count. Esc quits.\n" ++
        "--snapshot  Print a plain preview without opening a terminal.\n";
    const a = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(a);
    defer args.deinit();
    const command = ui.terminal.commandName(args.next(), "counter");
    var model = Counter{};
    const arg = args.next() orelse return ui.run(a, &model, .{ .terminal = .{ .standalone = true, .mouse = true } });
    const out = std.io.getStdOut();
    if (args.next() == null) {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return ui.terminal.printUtf8(out, usage, .{command});
        if (std.mem.eql(u8, arg, "--snapshot")) {
            var screen = try ui.testing.init(a, &model, 42, 7, .{});
            defer screen.deinit();
            _ = screen.step(0);
            const text = try screen.text(a);
            defer a.free(text);
            return ui.terminal.writeUtf8(out, text);
        }
    }
    try ui.terminal.printUtf8(std.io.getStdErr(), usage, .{command});
    std.process.exit(1);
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
    try screen.resize(12, 2);
    _ = screen.step(0);
    try screen.expectContains("カウント   1\nEnter +1 Esc");
    try screen.resize(1, 1);
    _ = screen.step(0);
    try screen.expectContains("1");
    try std.testing.expect(screen.press(.escape) == .quit);
}

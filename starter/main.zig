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
        const theme = ui.widgets.Theme{};
        c.clear(theme.normal());
        var v = c;
        if (c.w >= 42 and c.h >= 7) {
            const panel = ui.widgets.panel(ui.layout.center(c, 42, 7), "Tidal Kit", theme);
            v = panel.view(panel.bounds().inset(2, 1));
        }

        const label = "カウント   ";
        const digits = std.fmt.count("{d}", .{self.count});
        const accent = ui.design.style(theme, .accent, .{});
        if (digits > v.w) {
            _ = v.text(0, 0, "…", accent);
        } else {
            const fits = ui.unicode.width(label) + digits <= v.w;
            _ = v.print(0, 0, "{s}{d}", .{ if (fits) label else "", self.count }, accent);
        }
        if (v.h > 1) {
            const hints = [_][]const u8{ "Enter / click  +1       Esc  quit", "Enter +1 Esc", "Enter Esc", "Esc" };
            for (hints) |hint| {
                if (ui.unicode.width(hint) > v.w) continue;
                _ = v.text(0, @min(v.h - 1, 2), hint, theme.normal());
                break;
            }
        }
    }
};
pub fn main() !void {
    const usage = "usage: {s} [--snapshot [COLS ROWS]]\n" ++
        "Press Enter or click to count. Esc quits.\n" ++
        "--snapshot  Print a plain preview without opening a terminal.\n";
    const a = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(a);
    defer args.deinit();
    const command = ui.terminal.commandName(args.next(), "counter");
    var model = Counter{};
    const arg = args.next() orelse return ui.run(a, &model, .{ .terminal = .{ .standalone = true, .mouse = true } });
    const out = std.io.getStdOut();
    if ((std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) and args.next() == null)
        return ui.terminal.printUtf8(out, usage, .{command});
    if (std.mem.eql(u8, arg, "--snapshot")) {
        const size: ?ui.terminal.Size = if (args.next()) |cols| ui.snapshot.parseSize(cols, args.next()) else .{ .w = 42, .h = 7 };
        if (size != null and args.next() == null) {
            var screen = try ui.testing.init(a, &model, size.?.w, size.?.h, .{});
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

test "a narrow screen never shows only part of a number or key" {
    var model = Counter{ .count = 9 };
    var screen = try ui.testing.init(std.testing.allocator, &model, 1, 1, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectText("9");
    _ = screen.press(.enter);
    _ = screen.step(0);
    try screen.expectText("…");
    try screen.resize(2, 2);
    _ = screen.step(0);
    try screen.expectText("10\n  ");
    try screen.resize(9, 2);
    _ = screen.step(0);
    try screen.expectText("10       \nEnter Esc");
}

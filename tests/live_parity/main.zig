const std = @import("std");
const t = @import("tidal");

fn emit(ui: *t.Renderer, action: t.LiveAction, mode: t.LiveOutput) !void {
    const out = std.io.getStdOut().writer();
    try ui.presentLive(out, action, mode);
    try out.writeByte(0);
}

pub fn main() !void {
    var ui = try t.Renderer.init(std.heap.page_allocator, 12, 3);
    defer ui.deinit();
    const style = t.Style{ .fg = 0x77ffcc, .bg = 0x101520 };
    const log = t.LiveAction{ .log = "✓\x1b[2J\n名" };
    _ = ui.canvas().text(0, 0, "海 e\u{301}", style);
    try emit(&ui, .update, .tty);
    try emit(&ui, .update, .tty);
    try emit(&ui, log, .tty);

    _ = ui.canvas().text(1, 2, "15%", style);
    try emit(&ui, .update, .plain);
    try emit(&ui, .clear, .plain);
    try emit(&ui, log, .plain);
    try emit(&ui, .finish, .plain);
    try emit(&ui, .update, .tty);

    try ui.resize(8, 1);
    _ = ui.canvas().text(0, 0, "完了", style);
    try emit(&ui, .update, .tty);
    try emit(&ui, .clear, .tty);
    try emit(&ui, .clear, .tty);
    try emit(&ui, .finish, .tty);
    try emit(&ui, .clear, .tty);
}

const std = @import("std");
const t = @import("tidal");

fn svg(ui: *t.Renderer, vector_dots: bool) !void {
    const out = std.io.getStdOut().writer();
    try t.snapshot.writeSvgWithOptions(&ui.grid, out, .{ .mode = ui.mode, .vector_dots = vector_dots });
    try out.writeByte(0);
}

pub fn main() !void {
    var ui = try t.Renderer.init(std.heap.page_allocator, 10, 2);
    defer ui.deinit();
    const out = std.io.getStdOut().writer();
    var style = t.Style{ .fg = 0x69e1e5, .bg = 0x111827 };
    style.attrs = .{ .bold = true, .italic = true, .underline = true };
    _ = ui.canvas().text(1, 0, "<&>e\u{301}海👩‍💻", style);
    _ = try ui.present(std.io.null_writer);
    style.attrs = .{};
    _ = ui.canvas().text(1, 1, "██▌⢁", style);
    try svg(&ui, false);
    try svg(&ui, true);
    _ = try ui.present(out);
    try out.writeByte(0);
    ui.setMode(.indexed);
    try svg(&ui, true);
    ui.setMode(.mono);
    try svg(&ui, true);
    _ = try ui.present(out);
    try out.writeByte(0);
}

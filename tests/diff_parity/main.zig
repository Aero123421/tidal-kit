const std = @import("std");
const ui = @import("tidal");

pub fn main() !void {
    const data = "--- a/x\n+++ b/海.zig\n@@ -42 +51,2 @@\n-old\n+新しい\n+more\n--- a/other\n+++ /dev/null\n@@ -90 +0,0 @@\n-last\n";
    const alloc = std.heap.page_allocator;
    var screen = try ui.Renderer.init(alloc, 85, 6);
    defer screen.deinit();
    const pane = screen.canvas().view(.{ .x = 3, .y = 1, .w = 82, .h = 5 });
    var patch = try ui.diff.Patch.parse(alloc, data, .{});
    defer patch.deinit();
    var view = try patch.splitView();
    view.draw(pane, ui.diff.Theme.dusk);
    if (!view.find("LAST", false) or view.selectAt(43, 3) or view.selectAt(10, 4))
        return error.UnexpectedSelection;
    const out = std.io.getStdOut().writer();
    for (0..5) |step| {
        const hit = switch (step) {
            0 => view.selectAt(10, 3),
            1 => view.selectAt(65, 3),
            2, 3 => view.handle(.{ .key = .{ .code = .char, .cp = 't' } }),
            else => view.find("LAST", false),
        };
        if (!hit) return error.MissingSelection;
        view.draw(pane, ui.diff.Theme.dusk);
        const i = view.selectedRow().?;
        if (view.pairedRow() != (if (step < 4) @as(?usize, 3 - i) else null)) return error.BadPeer;
        const row = patch.rows[i];
        try out.print("{d}|{d}|{s}|{d}|{d}|{s}|{s}\x00", .{
            i, row.hunk, @tagName(row.kind), row.old, row.new, patch.hunks[row.hunk].path, row.text,
        });
        try ui.snapshot.write(&screen.grid, out);
        try out.writeByte(0);
        _ = try screen.present(out);
        try out.writeByte(0);
    }
}

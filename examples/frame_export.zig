//! Render one deterministic cell frame without opening a terminal.
const std = @import("std");
const ui = @import("tidal");

pub fn write(a: std.mem.Allocator, model: anytype, w: usize, h: usize, mode: ?ui.renderer.Mode, out: std.fs.File, format: enum { snapshot, svg }) !void {
    var screen = try ui.testing.init(a, model, w, h, .{ .mode = mode });
    defer screen.deinit();
    _ = screen.step(0);
    switch (format) {
        .svg => {
            var buffered = std.io.bufferedWriter(out.writer());
            try ui.snapshot.writeSvgWithOptions(&screen.renderer.grid, buffered.writer(), .{
                .mode = screen.renderer.mode,
                .vector_dots = true,
            });
            return buffered.flush();
        },
        .snapshot => {
            const text = try screen.text(a);
            defer a.free(text);
            return ui.terminal.writeUtf8(out, text);
        },
    }
}

const std = @import("std");
const ui = @import("tidal");

const Model = struct {
    json: bool = false,
    confirmed: bool = false,

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
        switch (ev) {
            .key => |key| switch (key.code) {
                .right => self.json = true,
                .enter => self.confirmed = true,
                else => return .ignore,
            },
            .mouse => |m| {
                if (m.kind != .press or m.button != .left or m.x != 1 or m.y != 0) return .ignore;
                self.json = false;
            },
            else => return .ignore,
        }
        return .redraw;
    }

    pub fn draw(self: Model, canvas: ui.Canvas, _: ui.app.Frame) void {
        canvas.clear(.{});
        _ = canvas.text(0, 0, if (self.json) " CSV   *JSON" else "*CSV    JSON", .{});
        const x = if (self.confirmed) canvas.text(0, 1, "Use ", .{}) else 0;
        _ = canvas.text(x, 1, if (self.json) "東京.json" else "東京.csv", .{});
    }
};

fn record(screen: *ui.testing.Screen(*Model), out: anytype) !void {
    _ = screen.step(0);
    try ui.snapshot.write(&screen.renderer.grid, out);
    try out.writeByte(0);
}

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    for ([_]u16{ 0, 2 }) |rows| {
        var model = Model{};
        var screen = try ui.testing.init(std.heap.page_allocator, &model, 16, 4, .{
            .focused_input = true,
            .terminal = .{ .inline_rows = rows, .mouse = rows == 0 },
        });
        defer screen.deinit();
        try record(&screen, out);

        screen.feed("\x1b[");
        screen.feed("C");
        screen.feed("\x1b[O\r\x1b[I");
        screen.feed("\x1b[200~\r\x1b[201~");
        try record(&screen, out);

        screen.feed("\x1b[<0;2;1");
        try screen.resize(14, 3);
        try record(&screen, out);

        screen.feed("M\r\n");
        screen.feed("\x1b[<0;2;1m\r\n");
        try record(&screen, out);

        screen.feed("\x1b[<0;2;1M\x1b[<0;2;1m");
        try record(&screen, out);
        screen.feed("\r");
        try record(&screen, out);

        screen.feed("\x03\x1b[C");
        _ = screen.step(0);
        if (!screen.finished() or !model.confirmed) return error.UnexpectedExit;
        try out.writeAll(if (model.json) "JSON\x00" else "CSV\x00");
    }
}

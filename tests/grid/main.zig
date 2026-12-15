const std = @import("std");
const t = @import("tidal");

const Labels = struct {
    visits: [12]t.DataGrid.Cell = undefined,
    n: usize = 0,

    fn label(self: *Labels, row: ?usize, col: usize) []const u8 {
        const headers = [_][]const u8{ "ID", "Name", "Type", "N" };
        const data = [_][]const u8{ "7", "海e\u{301}", "π", "42" };
        const i = row orelse return headers[col];
        self.visits[self.n] = .{ .row = i, .column = col };
        self.n += 1;
        return data[col];
    }
};

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    var ui = try t.Renderer.init(std.heap.page_allocator, 24, 5);
    defer ui.deinit();
    var grid = try t.DataGrid.init(0xffffffff, &.{ 3, 6, 5, 4 }, 1);
    const enter = t.input.Event{ .key = .{ .code = .enter } };
    for ([_]usize{ 24, 11, 3 }, [_]usize{ 5, 5, 2 }) |w, h| {
        try ui.resize(w, h);
        const area = ui.canvas().view(.{ .x = 2, .y = 1, .w = 80, .h = 12 });
        var labels = Labels{};
        _ = grid.draw(area, .{ .focused = w != 11, .theme = .dusk, .alignments = &.{ .left, .left, .center, .right } }, &labels, Labels.label);
        for (labels.visits[0..labels.n]) |cell| try out.print("{d}:{d} ", .{ cell.row, cell.column });
        try out.writeByte(0);
        const cursor = grid.cursorBounds().?;
        try out.print("{d},{d},{d},{d}\x00", .{ cursor.x, cursor.y, cursor.w, cursor.h });
        try t.snapshot.write(&ui.grid, out);
        try out.writeByte(0);
        _ = try ui.present(out);
        try out.writeByte(0);
        if (w == 24) {
            const sort = grid.handle(.{ .mouse = .{ .kind = .press, .button = .left, .x = 19, .y = 1 } }).sort;
            try std.testing.expect(sort.column == 3 and !sort.descending and grid.setSort(sort));
            _ = grid.handle(.{ .mouse = .{ .kind = .press, .button = .left, .x = 2, .y = 2 } });
            try std.testing.expect(grid.handle(enter) == .ignored);
            try std.testing.expect(grid.select(.{}, false));
            _ = grid.handle(.{ .key = .{ .code = .end, .mods = .{ .ctrl = true, .shift = true } } });
        }
    }
    try std.testing.expectEqual(t.DataGrid.Cell{ .row = 0xfffffffe, .column = 3 }, grid.handle(enter).activate);
}

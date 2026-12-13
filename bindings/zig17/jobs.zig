const std = @import("std");
const t = @import("tidal");
const c = t.c;

const Jobs = struct {
    list: t.VirtualList = .init(100_000),
    choice: ?usize = null,

    pub fn update(self: *Jobs, input: t.App.Input) !t.App.Action {
        const e = switch (input) {
            .tick => return .keep,
            .event => |event| event,
        };
        if (e.kind == c.TIDAL_KEY and e.mods == 0) switch (e.code) {
            c.TIDAL_KEY_ESCAPE => return .quit,
            c.TIDAL_KEY_ENTER => {
                self.choice = self.list.selected();
                return .quit;
            },
            else => {},
        };
        return if (self.list.update(e)) .redraw else .keep;
    }

    pub fn draw(self: *Jobs, canvas: t.Canvas) !void {
        canvas.clear(0);
        const top: u32 = @intFromBool(canvas.h > 1);
        if (top != 0) {
            var buf: [96]u8 = undefined;
            const title = try std.fmt.bufPrint(&buf, "Jobs   {d} / {d}   Enter print   Esc cancel", .{ self.list.selected().? + 1, self.list.len });
            _ = try canvas.text(0, 0, title, .{ .attrs = c.TIDAL_BOLD });
        }
        try self.list.draw(canvas, .{ .x = 0, .y = top, .w = canvas.w, .h = canvas.h - top }, {}, paint);
    }

    fn paint(_: void, row: t.VirtualList.Row, index: usize, selected: bool) !void {
        var buf: [64]u8 = undefined;
        const label = try std.fmt.bufPrint(&buf, "{s} #{d}   {s}", .{ if (selected) ">" else " ", index + 1, if (index % 3 == 0) "running" else "queued" });
        _ = try row.text(label, .{ .fg = if (selected) 0x80ffff else 0xbbccdd });
    }
};

pub fn main(init: std.process.Init) !void {
    var model = Jobs{};
    try t.App.run(.{ .standalone = true, .controlling_tty = true, .mouse = true }, &model);
    if (model.choice) |index| {
        var buf: [32]u8 = undefined;
        const id = try std.fmt.bufPrint(&buf, "#{d}\n", .{index + 1});
        try std.Io.File.stdout().writeStreamingAll(init.io, id);
    }
}

test "page movement, click before redraw, resizing and selection" {
    var model = Jobs{};
    var screen = try t.TestScreen(Jobs).init(&model, 40, 5);
    defer screen.deinit();
    try std.testing.expect(try screen.step());
    try screen.feed("\x1b[6~");
    try std.testing.expectEqual(4, model.list.selected().?);
    try screen.feed("\x1b[<0;1;3M");
    try std.testing.expectEqual(1, model.list.selected().?);
    try screen.feed("\x1b[F");
    try screen.resize(20, 3);
    try std.testing.expect(try screen.step());
    var buf: [128]u8 = undefined;
    try std.testing.expect(std.mem.find(u8, try screen.snapshot(&buf), "> #100000") != null);
    try screen.feed("\x1b[200~\r\x1b[201~");
    try std.testing.expect(!screen.finished);
    try screen.feed("\r");
    try std.testing.expectEqual(99_999, model.choice.?);
}

test "huge collections, clipping, empty ranges and callback failures" {
    const Recorder = struct {
        count: usize = 0,
        fail: bool = false,

        fn paint(self: *@This(), row: t.VirtualList.Row, _: usize, selected: bool) !void {
            self.count += 1;
            if (self.fail) return error.RowFailed;
            _ = try row.text(if (selected) "海!" else "123", .{});
        }
    };
    const canvas = try t.Canvas.init(5, 3);
    defer canvas.deinit();
    const area = c.tidal_rect{ .x = 1, .y = 1, .w = 2, .h = 100 };
    const click = t.Event{ .kind = c.TIDAL_MOUSE, .code = c.TIDAL_MOUSE_LEFT, .cp = c.TIDAL_MOUSE_PRESS, .x = 1, .y = 1 };
    const max = std.math.maxInt(usize);
    var list = t.VirtualList.init(max);
    var recorder = Recorder{};
    try std.testing.expect(list.select(max));
    try list.draw(canvas, area, &recorder, Recorder.paint);
    try std.testing.expectEqual(2, recorder.count);
    try std.testing.expectEqual(max - 2, list.visible().start);
    try std.testing.expectEqual(max, list.visible().end);
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("     \n 12  \n 海  ", try canvas.snapshot(&buf));
    try std.testing.expect(list.update(click));
    try std.testing.expectEqual(max - 2, list.selected().?);
    list.setLen(3);
    try std.testing.expectEqual(2, list.selected().?);
    try std.testing.expect(!list.update(click));
    try list.draw(canvas, area, &recorder, Recorder.paint);
    recorder.fail = true;
    try std.testing.expectError(error.RowFailed, list.draw(canvas, area, &recorder, Recorder.paint));
    try std.testing.expect(!list.update(click));
    list.setLen(0);
    try list.draw(canvas, area, &recorder, Recorder.paint);
    try std.testing.expect(list.selected() == null);
    list.setLen(10);
    try list.draw(canvas, .{ .x = std.math.maxInt(u32), .y = 1, .w = 10, .h = 3 }, &recorder, Recorder.paint);
    try std.testing.expectEqual(0, list.visible().end);
}

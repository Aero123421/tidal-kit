const std = @import("std");
const t = @import("tidal");

const Counter = struct {
    count: u32 = 0,

    pub fn update(self: *Counter, input: t.App.Input) !t.App.Action {
        const e = switch (input) {
            .event => |event| event,
            .tick => return .keep,
        };
        switch (e.plainChar() orelse return .keep) {
            'q' => return .quit,
            '+' => {
                self.count +|= 1;
                return .redraw;
            },
            else => return .keep,
        }
    }

    pub fn draw(self: Counter, canvas: t.Canvas) !void {
        canvas.clear(0);
        var buf: [40]u8 = undefined;
        const title = try std.fmt.bufPrint(&buf, "Count {d}", .{self.count});
        _ = try canvas.text(0, 0, title, .{ .fg = 0x80ffff, .attrs = t.c.TIDAL_BOLD });
        _ = try canvas.text(0, 1, "+ add  q quit", .{});
    }
};

pub fn main() !void {
    var counter: Counter = .{};
    try t.App.run(.{ .standalone = true }, &counter);
}

test "counter canvas" {
    const canvas = try t.Canvas.init(13, 2);
    defer canvas.deinit();
    const counter: Counter = .{ .count = 42 };
    try counter.draw(canvas);
    var buf: [27]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, canvas.snapshot(buf[0..26]));
    try std.testing.expectEqualStrings("Count 42     \n+ add  q quit", try canvas.snapshot(&buf));
    try std.testing.expect((try canvas.render()).len > 0);
    try std.testing.expectEqual(0, (try canvas.render()).len);
    try std.testing.expect(std.mem.startsWith(u8, try canvas.renderInline(), "\r\x1b[0m\x1b[J"));
    try std.testing.expectEqual(0, (try canvas.renderInline()).len);
    try std.testing.expect(std.mem.startsWith(u8, try canvas.render(), "\x1b[1;1H"));
    canvas.invalidate();
    try std.testing.expect((try canvas.render()).len > 0);
}

test "offscreen defaults and explicit terminal color modes" {
    const options: t.App.Options = .{};
    try std.testing.expect(!options.standalone and options.mode == .auto);
    const canvas = try t.Canvas.init(12, 2);
    defer canvas.deinit();
    try (Counter{}).draw(canvas);
    try std.testing.expect(std.mem.indexOf(u8, try canvas.render(), "38;2;") != null);
    try canvas.setMode(.indexed);
    try std.testing.expect(std.mem.indexOf(u8, try canvas.render(), "38;5;") != null);
    try canvas.setMode(.mono);
    const mono = try canvas.render();
    try std.testing.expect(mono.len > 0 and std.mem.indexOf(u8, mono, "38;") == null);
    try canvas.setMode(.rgb);
    try std.testing.expect(std.mem.indexOf(u8, try canvas.render(), "38;2;") != null);
}

test "keyboard updates and paste boundaries" {
    var model: Counter = .{};
    var event: t.Event = .{ .kind = t.c.TIDAL_KEY, .cp = '+' };
    try std.testing.expectEqual(t.App.Action.redraw, try model.update(.{ .event = event }));
    try std.testing.expectEqual(1, model.count);
    event.cp = 'q';
    event.kind = t.c.TIDAL_PASTE_BYTE;
    try std.testing.expectEqual(t.App.Action.keep, try model.update(.{ .event = event }));
    event.kind = t.c.TIDAL_KEY;
    try std.testing.expectEqual(t.App.Action.quit, try model.update(.{ .event = event }));
}

test "resize, invalid dimensions and UTF-8" {
    var canvas = try t.Canvas.init(10, 10);
    defer canvas.deinit();
    try canvas.resize(4, 1);
    try std.testing.expectError(error.ResizeFailed, canvas.resize(0, 1));
    try std.testing.expectEqual(4, canvas.w);
    try std.testing.expectEqual(3, try canvas.text(0, 0, "海!", .{}));
    var buf: [5]u8 = undefined;
    try std.testing.expectEqualStrings("海! ", try canvas.snapshot(&buf));
}

test "headless shortcuts, focused redraw and Ctrl+C" {
    var model: Counter = .{};
    var screen = try t.TestScreen(Counter).init(&model, 13, 2);
    defer screen.deinit();
    try std.testing.expect(try screen.step());
    try screen.dispatch(.tick);
    try std.testing.expect(!try screen.step());
    try screen.feed("\x1b[200~+q\x1b[201~+");
    try std.testing.expect(try screen.step());
    try std.testing.expectEqual(1, model.count);
    try screen.feed("\x1b[I");
    try std.testing.expect(try screen.step());
    try screen.feed("\x03+");
    try std.testing.expect(screen.finished);
    try std.testing.expectEqual(1, model.count);
    try std.testing.expect(!try screen.step());
}

test "an app can own Ctrl+C and still receive literal paste bytes" {
    const Model = struct {
        keys: usize = 0,
        bytes: usize = 0,

        pub fn update(self: *@This(), input: t.App.Input) !t.App.Action {
            const e = input.event;
            if (e.kind == t.c.TIDAL_KEY and e.mods == t.c.TIDAL_CTRL and e.cp == 'c') self.keys += 1;
            if (e.kind == t.c.TIDAL_PASTE_BYTE and e.cp == 3) self.bytes += 1;
            return if (e.plainChar() == 'q') .quit else .keep;
        }
    };
    var model: Model = .{};
    var screen = try t.TestScreen(Model).init(&model, 1, 1);
    defer screen.deinit();
    screen.quit_on_ctrl_c = false;
    try screen.feed("\x1b[200~\x03\x1b[201~\x03");
    try std.testing.expect(!screen.finished);
    try std.testing.expectEqual(1, model.keys);
    try std.testing.expectEqual(1, model.bytes);
    try screen.feed("q");
    try std.testing.expect(screen.finished);
}

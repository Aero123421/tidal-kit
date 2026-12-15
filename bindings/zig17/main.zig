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
        var title = try std.fmt.bufPrint(&buf, "Count {d}", .{self.count});
        if (title.len > canvas.w) title = try std.fmt.bufPrint(&buf, "{d}", .{self.count});
        _ = try canvas.text(0, 0, title, .{ .fg = 0x80ffff, .attrs = t.c.TIDAL_BOLD });
        if (canvas.h > 1) {
            const hint = if (canvas.w >= 13) "+ add  q quit" else if (canvas.w >= 6) "q quit" else "q";
            _ = try canvas.text(0, 1, hint, .{});
        }
    }
};

pub fn main(init: std.process.Init) !void {
    const usage = "usage: counter [--snapshot]\n" ++
        "Press + to count. Press q to quit.\n" ++
        "--snapshot  Print a plain preview without opening a terminal.\n";
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.skip();
    var counter: Counter = .{};
    const arg = args.next() orelse return t.App.run(.{ .standalone = true }, &counter);
    const out = std.Io.File.stdout();
    if (args.next() == null) {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h"))
            return out.writeStreamingAll(init.io, usage);
        if (std.mem.eql(u8, arg, "--snapshot")) {
            const canvas = try t.Canvas.init(13, 2);
            defer canvas.deinit();
            try counter.draw(canvas);
            var buf: [64]u8 = undefined;
            return out.writeStreamingAll(init.io, try canvas.snapshot(&buf));
        }
    }
    std.process.fatal("{s}", .{usage});
}

test "counter on a single row" {
    const canvas = try t.Canvas.init(2, 1);
    defer canvas.deinit();
    try (Counter{ .count = 42 }).draw(canvas);
    var buf: [2]u8 = undefined;
    try std.testing.expectEqualStrings("42", try canvas.snapshot(&buf));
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

test "an indexed ANSI line finds visible text and highlights source columns after scrolling" {
    const Line = t.IndexedAnsiLine;
    if (!Line.available) {
        try std.testing.expectError(error.IndexedAnsiUnavailable, Line.init("log", 4));
        return;
    }
    var bytes = "A\x00\t\x1b]0;hidden\x07東\x1b[38;2;1;2;3;48;2;4;5;6m京\x1b[0mLog\nignored".*;
    const line = try Line.init(&bytes, 4);
    defer line.deinit();
    @memset(&bytes, 0);
    try std.testing.expectEqual(11, try line.width());
    for ([_][]const u8{ "", "hidden", "ignored" }) |query|
        try std.testing.expect(try line.find(query) == null);
    try std.testing.expectError(error.InvalidQuery, line.find("\xff"));
    const query_limit: [513]u8 = @splat('x');
    try std.testing.expect(try line.find(query_limit[0..512]) == null);
    try std.testing.expectError(error.InvalidQuery, line.find(&query_limit));
    const hit = (try line.find("東京l")) orelse return error.MissingMatch;
    try std.testing.expectEqual(Line.Match{ .start = 4, .end = 9 }, hit);

    const canvas = try t.Canvas.init(8, 1);
    defer canvas.deinit();
    const mark = t.Canvas.Style{ .bg = 0x345678, .attrs = t.c.TIDAL_BOLD };
    try std.testing.expectEqual(6, try line.draw(canvas, 1, 0, 6, .{
        .scroll = 4,
        .highlight = .{ .match = hit, .style = mark },
        .ellipsis = true,
    }));
    var buf: [24]u8 = undefined;
    try std.testing.expectEqualStrings(" 東京L… ", try canvas.snapshot(&buf));
    for ([_]u32{ 1, 3, 5 }) |x| {
        var cell: [14]u32 = undefined;
        try std.testing.expectEqual(1, t.c.tidal_cell_at(canvas.ctx, x, 0, &cell));
        try std.testing.expectEqual(mark.bg, std.mem.littleToNative(u32, cell[12]));
        try std.testing.expectEqual(mark.attrs, std.mem.littleToNative(u32, cell[13]));
    }
    _ = try canvas.render();
    for ([_]Line.Match{ .{ .start = 4, .end = 3 }, .{ .start = 0, .end = 12 } }) |bad| {
        try std.testing.expectError(error.InvalidHighlight, line.draw(canvas, 0, 0, 8, .{
            .highlight = .{ .match = bad, .style = mark },
        }));
        try std.testing.expectEqual(0, (try canvas.render()).len);
    }

    // Repaint 京 with different SGR policies using the same index.
    inline for (.{ .all, .foreground, .plain }) |colors| {
        _ = try line.draw(canvas, 0, 0, 2, .{ .scroll = 6, .colors = colors, .style = mark });
        var cell: [14]u32 = undefined;
        try std.testing.expectEqual(1, t.c.tidal_cell_at(canvas.ctx, 0, 0, &cell));
        const fg = if (colors == .plain) mark.fg else 0x010203;
        const bg = if (colors == .all) 0x040506 else mark.bg;
        try std.testing.expectEqual(fg, std.mem.littleToNative(u32, cell[11]));
        try std.testing.expectEqual(bg, std.mem.littleToNative(u32, cell[12]));
    }
}

test "indexed ANSI search selects visible overlapping matches by case and direction" {
    const Line = t.IndexedAnsiLine;
    if (!Line.available) return error.SkipZigTest;
    const line = try Line.init("aba\x1b[31mba ABA", 4);
    defer line.deinit();
    const first = Line.Match{ .start = 0, .end = 3 };
    const last = Line.Match{ .start = 6, .end = 9 };
    try std.testing.expectEqual(first, (try line.find("aba")).?);
    try std.testing.expectEqual(first, (try line.findWithOptions("ABA", .{})).?);
    if (!@hasDecl(t.c, "tidal_ansi_index_find_ex")) {
        try std.testing.expectError(error.SearchOptionsUnavailable, line.findWithOptions("aba", .{ .backward = true }));
        try std.testing.expectError(error.SearchOptionsUnavailable, line.findWithOptions("ABA", .{ .case_sensitive = true }));
        return;
    }
    const exact_last = Line.FindOptions{ .case_sensitive = true, .backward = true };
    try std.testing.expectEqual(Line.Match{ .start = 2, .end = 5 }, (try line.findWithOptions("aba", exact_last)).?);
    try std.testing.expectEqual(last, (try line.findWithOptions("aba", .{ .backward = true })).?);
    try std.testing.expectEqual(last, (try line.findWithOptions("ABA", .{ .case_sensitive = true })).?);
    try std.testing.expect(try line.findWithOptions("Aba", exact_last) == null);
    try std.testing.expect(try line.findWithOptions("", exact_last) == null);
    try std.testing.expectError(error.InvalidQuery, line.findWithOptions("\xff", exact_last));
}

test "pan to the end of a 1 MiB indexed ANSI line" {
    if (!t.IndexedAnsiLine.available) return error.SkipZigTest;
    const limit = 1 << 20;
    const bytes = try std.testing.allocator.alloc(u8, limit + 1);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 'x');
    bytes[0] = '\n';
    try std.testing.expectError(error.TextTooLong, t.IndexedAnsiLine.init(bytes, 4));
    bytes[0] = 'x';
    bytes[limit - 1] = 'Z';
    const line = try t.IndexedAnsiLine.init(bytes[0..limit], 4);
    defer line.deinit();
    try std.testing.expectEqual(limit, try line.width());
    const canvas = try t.Canvas.init(1, 1);
    defer canvas.deinit();
    var buf: [3]u8 = undefined;
    try std.testing.expectEqual(1, try line.draw(canvas, 0, 0, 1, .{ .scroll = limit - 2, .ellipsis = true }));
    try std.testing.expectEqualStrings("…", try canvas.snapshot(&buf));
    try std.testing.expectEqual(1, try line.draw(canvas, 0, 0, 1, .{ .scroll = limit - 1, .ellipsis = true }));
    try std.testing.expectEqualStrings("Z", try canvas.snapshot(&buf));
}

test "SVG exports preserve pending output and leave short buffers untouched" {
    const canvas = try t.Canvas.init(6, 1);
    defer canvas.deinit();
    _ = try canvas.text(0, 0, "<海⠿", .{});
    const options: t.SvgOptions = .{ .vector_dots = true };
    const n = try canvas.snapshotSvgSize(options);
    const buf = try std.testing.allocator.alloc(u8, n);
    defer std.testing.allocator.free(buf);
    @memset(buf, 0xaa);
    try std.testing.expectError(error.BufferTooSmall, canvas.snapshotSvg(buf[0 .. n - 1], options));
    for (buf) |byte| try std.testing.expectEqual(0xaa, byte);
    const svg = try canvas.snapshotSvg(buf, options);
    try std.testing.expectEqual(n, svg.len);
    try std.testing.expect(std.mem.find(u8, svg, "&lt;") != null);
    try std.testing.expect(std.mem.find(u8, svg, "海") != null);
    try std.testing.expect(std.mem.find(u8, svg, "<circle") != null);
    try std.testing.expect((try canvas.render()).len > 0);
    _ = try canvas.snapshotSvg(buf, options);
    try std.testing.expectEqual(0, (try canvas.render()).len);
}

test "a usable output stream has space for at least one cell" {
    for ([_]t.LiveStream{ .stdout, .stderr }) |stream| {
        if (t.liveSize(stream)) |size| {
            try std.testing.expect(size.width > 0 and size.height > 0);
        }
    }
}

test "plain progress leaves terminal frames pending and preserves blank lines" {
    const canvas = try t.Canvas.init(10, 2);
    defer canvas.deinit();
    _ = try canvas.text(0, 0, "Build 海", .{});
    try std.testing.expectEqualStrings("", try canvas.renderLive(.update, .plain));
    try std.testing.expectEqualStrings("Build 海\n\n", try canvas.renderLive(.finish, .plain));
    try std.testing.expect((try canvas.renderLive(.update, .tty)).len > 0);
    try std.testing.expectEqualStrings("", try canvas.renderLive(.clear, .plain));
    try std.testing.expectEqualStrings("ok\n", try canvas.renderLive(.{ .log = "ok" }, .plain));
    try std.testing.expectEqualStrings("", try canvas.renderLive(.update, .tty));
    const logged = try canvas.renderLive(.{ .log = "Step 1" }, .tty);
    try std.testing.expect(std.mem.indexOf(u8, logged, "Step 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, logged, "Build") != null);
    try std.testing.expect((try canvas.renderLive(.clear, .tty)).len > 0);
    try std.testing.expectEqualStrings("", try canvas.renderLive(.clear, .tty));
    try std.testing.expect((try canvas.renderLive(.finish, .tty)).len > 0);
}

test "live log accepts only one line and bounds the input" {
    const canvas = try t.Canvas.init(1, 1);
    defer canvas.deinit();
    const line = try canvas.renderLive(.{ .log = "a\r\n\x1b[2J" }, .plain);
    try std.testing.expectEqual(1, std.mem.count(u8, line, "\n"));
    try std.testing.expect(std.mem.indexOf(u8, line, "\x1b") == null);
    const large = try std.testing.allocator.alloc(u8, (1 << 20) + 1);
    defer std.testing.allocator.free(large);
    try std.testing.expectError(error.TextTooLong, canvas.renderLive(.{ .log = large }, .plain));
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
    const svg = try std.testing.allocator.alloc(u8, try screen.snapshotSvgSize(.{}));
    defer std.testing.allocator.free(svg);
    try std.testing.expect(std.mem.find(u8, try screen.snapshotSvg(svg, .{}), "Count") != null);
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

test "inline screens cap the canvas but repaint on physical height changes" {
    const Screen = t.TestScreen(Counter);
    var model = Counter{};
    const options = t.App.Options{ .inline_rows = 2, .mode = .mono };
    try std.testing.expectError(error.InvalidOptions, Screen.initWithOptions(&model, 6, 8, .{ .inline_rows = 2, .mouse = true }));
    try std.testing.expectError(error.InvalidOptions, Screen.initWithOptions(&model, 6, 8, .{ .inline_rows = 8193 }));
    try std.testing.expectError(error.CreateFailed, Screen.initWithOptions(&model, 6, 8193, options));

    var screen = try Screen.initWithOptions(&model, 6, 24, options);
    defer screen.deinit();
    var buf: [13]u8 = undefined;
    for ([_]u32{ 24, 20, 1, 2, 8192 }) |h| {
        try screen.resize(6, h);
        try std.testing.expect(try screen.step());
        try std.testing.expectEqualStrings(if (h == 1) "0     " else "0     \nq quit", try screen.snapshot(&buf));
        try std.testing.expectEqual(0, (try screen.canvas.renderInline()).len);
        try std.testing.expectError(error.ResizeFailed, screen.resize(6, 8193));
        try screen.resize(6, h);
        try std.testing.expect(!try screen.step());
    }
    // Even with an unchanged grid, moving the prompt invalidates the diff.
    try screen.resize(6, 24);
    try std.testing.expect((try screen.canvas.renderInline()).len > 0);
}

test "inline screens ignore window mouse events and preserve split text and paste" {
    const Model = struct {
        events: usize = 0,
        pasted: usize = 0,
        key: u32 = 0,

        pub fn update(self: *@This(), input: t.App.Input) !t.App.Action {
            const e = input.event;
            self.events += 1;
            if (e.kind == t.c.TIDAL_PASTE_BYTE) self.pasted += 1;
            if (e.kind == t.c.TIDAL_KEY) self.key = e.cp;
            return .keep;
        }
    };
    var model = Model{};
    const Screen = t.TestScreen(Model);
    var screen = try Screen.initWithOptions(&model, 6, 8, .{ .inline_rows = 2, .quit_on_ctrl_c = false });
    defer screen.deinit();
    const click = t.App.Input{ .event = .{ .kind = t.c.TIDAL_MOUSE, .code = t.c.TIDAL_MOUSE_LEFT, .cp = t.c.TIDAL_MOUSE_PRESS } };
    const press = "\x1b[<0;1;1M";
    try screen.dispatch(click);
    try screen.feed(press[0..6]);
    try screen.resize(6, 7);
    try screen.feed(press[6..] ++ "\x1b[<0;1;1m");
    try std.testing.expectEqual(0, model.events);
    try screen.feed("\x1b[200~" ++ press[0..6]);
    try screen.resize(6, 1);
    try screen.feed(press[6..] ++ "\x1b[201~\xe6");
    try screen.resize(6, 8);
    try screen.feed("\xb5\xb7");
    try std.testing.expectEqual(press.len, model.pasted);
    try std.testing.expectEqual('海', model.key);
    try screen.feed("\x03");
    try std.testing.expectEqual('c', model.key);

    var full = try Screen.initWithOptions(&model, 6, 8, .{});
    defer full.deinit();
    const before = model.events;
    try full.dispatch(click);
    try full.feed(press);
    try std.testing.expectEqual(before + 2, model.events);
}

test "a retired click blocks adjacent Enter only on a full screen" {
    const c = t.c;
    if (!@hasDecl(c, "TIDAL_INLINE_INPUT")) return error.SkipZigTest;
    const Model = struct {
        submissions: usize = 0,
        modified: usize = 0,

        pub fn update(self: *@This(), input: t.App.Input) !t.App.Action {
            const e = input.event;
            if (e.kind != c.TIDAL_KEY or e.code != c.TIDAL_KEY_ENTER) return error.UnexpectedInput;
            if (e.mods == c.TIDAL_CTRL) self.modified += 1 else self.submissions += 1;
            return .keep;
        }
    };
    for ([_]u32{ 0, 2 }) |rows| {
        var model = Model{};
        var screen = try t.TestScreen(Model).initWithOptions(&model, 8, 4, .{ .inline_rows = rows, .mouse = rows == 0 });
        defer screen.deinit();
        const adjacent: usize = if (rows == 0) 0 else 2;
        try screen.feed("\x1b[<0;4;1");
        try screen.resize(4, 3);
        try screen.feed("M\r\n");
        try std.testing.expectEqual(adjacent, model.submissions);
        try screen.feed("\r"); // An intentional Enter in another read.
        try std.testing.expectEqual(adjacent + 1, model.submissions);
        try screen.feed("\x1b[<0;4;1m\r\n\x1b[13;5u\r");
        try std.testing.expectEqual(1, model.modified);
        try std.testing.expectEqual(2 * adjacent + 2, model.submissions);
    }
}

test "focus changes discard incomplete paste openers and adjacent Enter only with focused input" {
    const c = t.c;
    const Model = struct {
        events: usize = 0,
        submits: usize = 0,
        focus: usize = 0,

        pub fn update(self: *@This(), input: t.App.Input) !t.App.Action {
            const e = input.event;
            if (e.kind == c.TIDAL_FOCUS) {
                self.focus += 1;
            } else if (e.kind == c.TIDAL_KEY and e.code == c.TIDAL_KEY_ENTER) {
                self.submits += 1;
            } else self.events += 1;
            return .keep;
        }
    };
    const blur = t.App.Input{ .event = .{ .kind = c.TIDAL_FOCUS } };
    const focus = t.App.Input{ .event = .{ .kind = c.TIDAL_FOCUS, .cp = 1 } };
    for ([_]bool{ false, true }) |guard| {
        if (guard and !@hasDecl(c, "TIDAL_RETIRE_FOCUS")) continue;
        for ([_]bool{ false, true }) |split| {
            var model = Model{};
            var screen = try t.TestScreen(Model).initWithOptions(&model, 8, 2, .{ .focused_input = guard });
            defer screen.deinit();
            if (split) try screen.feed("\x1b[200");
            try screen.dispatch(blur);
            if (!split) try screen.feed("\x1b[200~abc");
            try screen.dispatch(focus);
            try screen.feed(if (split) "~abc\x1b[201~\r\n" else "def\x1b[201~\r\n");
            try std.testing.expectEqual(2, model.focus);
            const raw_events: usize = if (split) 5 else 8; // Begin, bytes, end.
            try std.testing.expectEqual(if (guard) 0 else raw_events, model.events);
            try std.testing.expectEqual(@as(usize, if (guard) 0 else 2), model.submits);
            const before = model.submits;
            try screen.feed("\r");
            try std.testing.expectEqual(before + 1, model.submits);
        }
    }
}

test "focused input keeps shortcuts and requires a fresh mouse press or paste after blur" {
    const c = t.c;
    const Model = struct {
        received: usize = 0,

        pub fn update(self: *@This(), input: t.App.Input) !t.App.Action {
            if (input.event.kind != c.TIDAL_FOCUS) self.received += 1;
            return .keep;
        }
    };
    if (!@hasDecl(c, "TIDAL_FOCUSED_INPUT"))
        try std.testing.expectError(error.FocusedInputUnavailable, t.App.open(.{ .focused_input = true }));
    var model = Model{};
    var screen = try t.TestScreen(Model).initWithOptions(&model, 8, 2, .{ .focused_input = true });
    defer screen.deinit();
    try screen.feed("\x1b[<0;1;1M\x1b[Oa\x1b[I\x1b[<32;2;1M\x1b[<0;2;1m");
    try std.testing.expectEqual(1, model.received);
    try screen.feed("\x1b[<0;2;1M\x1b[<0;2;1m\x1b[200");
    try screen.dispatch(.{ .event = .{ .kind = c.TIDAL_FOCUS, .cp = 1 } });
    try screen.feed("~x\x1b[201~");
    try std.testing.expectEqual(6, model.received);
    screen.quit_on_ctrl_c = false;
    try screen.feed("\x1b[O\x03");
    try std.testing.expect(!screen.finished);
    try std.testing.expectEqual(6, model.received);
    screen.quit_on_ctrl_c = true;
    try screen.feed("\x03");
    try std.testing.expect(screen.finished);
}

test "resize and focus changes retire partial mouse reports without resetting keyboard or paste input" {
    const Model = struct {
        button: u32 = 0,
        clicks: usize = 0,
        releases: usize = 0,
        pasted: usize = 0,
        key: u32 = 0,

        pub fn draw(self: *@This(), canvas: t.Canvas) !void {
            self.button = canvas.w - 1;
            _ = try canvas.text(self.button, 0, "X", .{});
        }

        pub fn update(self: *@This(), input: t.App.Input) !t.App.Action {
            const e = input.event;
            if (e.kind == t.c.TIDAL_MOUSE and e.code == t.c.TIDAL_MOUSE_LEFT) {
                if (e.cp == t.c.TIDAL_MOUSE_PRESS and e.x == self.button) self.clicks += 1;
                if (e.cp == t.c.TIDAL_MOUSE_RELEASE) self.releases += 1;
            }
            if (e.kind == t.c.TIDAL_PASTE_BYTE) self.pasted += 1;
            if (e.plainChar()) |cp| self.key = cp;
            return .keep;
        }
    };
    var model = Model{};
    var screen = try t.TestScreen(Model).init(&model, 8, 1);
    defer screen.deinit();
    const check = std.testing.expect;
    try check(try screen.step());
    const press = "\x1b[<0;4;1M";
    const release = "\x1b[<0;4;1m";
    const retire = @hasDecl(t.c, "TIDAL_RETIRE_POINTER");
    if (retire) try screen.feed(press[0..6]);
    try screen.resize(4, 1);
    try check(try screen.step());
    if (retire) {
        try screen.feed(press[6..] ++ release);
        try screen.feed(press[0..6]);
        try screen.dispatch(.{ .event = .{ .kind = t.c.TIDAL_FOCUS, .cp = 0 } });
        try screen.dispatch(.{ .event = .{ .kind = t.c.TIDAL_FOCUS, .cp = 1 } });
        try screen.feed(press[6..] ++ release);
        try check(model.clicks == 0 and model.releases == 0);
    }
    try screen.feed(press[0..6]);
    try screen.resize(4, 1);
    try screen.dispatch(.{ .event = .{ .kind = t.c.TIDAL_FOCUS, .cp = 1 } });
    try std.testing.expectError(error.ResizeFailed, screen.resize(0, 1));
    try screen.feed(press[6..] ++ release[0..6]);
    try screen.resize(8, 1);
    try screen.feed(release[6..]);
    try check(model.clicks == 1 and model.releases == 1);
    try screen.feed("\x1b[200~" ++ press[0..6]);
    try screen.resize(4, 1);
    try screen.feed(press[6..] ++ "\x1b[201~\xe6");
    try screen.resize(8, 1);
    try screen.feed("\xb5\xb7");
    try check(model.pasted == press.len and model.key == '海' and model.clicks == 1);
}

test "split input belongs to the original focus target across reads" {
    const c = t.c;
    const Model = struct {
        focus: *c.tidal_focus,
        replace: bool,
        paste_events: usize = 0,
        paste_target: u32 = 0,
        mouse_events: usize = 0,
        confirmations: usize = 0,

        pub fn draw(self: *@This(), canvas: t.Canvas) !void {
            const region = c.tidal_focus_region{
                .id = if (self.replace and canvas.w != 80) 2 else 1,
                .area = .{ .w = canvas.w, .h = canvas.h },
                .flags = c.TIDAL_FOCUS_CAPTURE,
            };
            if (c.tidal_focus_sync(self.focus, canvas.ctx, &region, 1, 0) != 1) return error.SyncFailed;
        }

        pub fn update(self: *@This(), input: t.App.Input) !t.App.Action {
            if (input == .tick) {
                if (self.replace) c.tidal_focus_invalidate(self.focus);
                return .redraw;
            }
            const e = input.event;
            var result: c.tidal_focus_result = undefined;
            if (c.tidal_focus_event(self.focus, &e.words(), &result) != 1) return error.RouteFailed;
            if (e.kind == c.TIDAL_MOUSE) self.mouse_events += 1;
            if (e.kind == c.TIDAL_PASTE_BYTE) self.paste_target = result.target;
            if (e.kind == c.TIDAL_PASTE_BEGIN or e.kind == c.TIDAL_PASTE_BYTE or e.kind == c.TIDAL_PASTE_END)
                self.paste_events += 1;
            if (c.tidal_focus_confirmed(self.focus) != 0) self.confirmations += 1;
            return .keep;
        }
    };
    const check = std.testing.expect;
    for ([_]bool{ false, true }) |replace| {
        if (replace and !(@hasDecl(c, "tidal_parser_begin_read") and @hasDecl(c, "tidal_parser_end_read"))) continue;
        var model = Model{ .focus = c.tidal_focus_create(2) orelse return error.FocusCreateFailed, .replace = replace };
        defer c.tidal_focus_destroy(model.focus);
        var screen = try t.TestScreen(Model).init(&model, 80, 24);
        defer screen.deinit();
        try check(try screen.step());
        try screen.feed("\x1b[200");
        try screen.resize(40, 5);
        try check(try screen.step());
        try check(c.tidal_focus_current(model.focus) == @as(u32, if (replace) 2 else 1));
        try screen.feed("~OLD\x1b[201~\r");
        try check(model.paste_events == @as(usize, if (replace) 0 else 5));
        try check(model.confirmations == @intFromBool(!replace));
        model.confirmations = 0;
        try screen.feed("\r"); // A later read can submit normally.
        try check(model.confirmations == 1);

        model.confirmations = 0;
        try screen.feed("\x1b[<0;1;1");
        try screen.dispatch(.tick);
        try check(try screen.step());
        try screen.feed("M\x1b[<0;1;1m");
        try check(model.mouse_events == @as(usize, if (replace) 0 else 2));
        try check(model.confirmations == @intFromBool(!replace));

        // Tab changed focus before the paste began in this same read.
        if (!replace) {
            const regions = [_]c.tidal_focus_region{
                .{ .id = 1, .area = .{ .w = 20, .h = 5 } },
                .{ .id = 2, .area = .{ .x = 20, .w = 20, .h = 5 } },
            };
            try check(c.tidal_focus_sync(model.focus, screen.canvas.ctx, &regions, 2, 0) == 1);
            model.paste_events = 0;
            try screen.feed("\t\x1b[200");
            try check(c.tidal_focus_current(model.focus) == 2);
            try screen.feed("~ok\x1b[201~\r");
            try check(model.paste_events == 4 and model.paste_target == 2);
            try check(c.tidal_focus_confirmed(model.focus) == 2);
        }
    }
}

const std = @import("std");
const t = std.testing;
const core = @import("core.zig");
const design = @import("design.zig");
const hints = @import("hints.zig");
const Wrapped = @import("widgets.zig").WrappedText;
const Pos = hints.GuidePosition;
const Label = hints.Item;
const keys = [_]Label{
    .{ .key = "Ctrl+S", .label = "Review", .compact = "", .priority = 9 },
    .{ .key = "Tab", .label = "Next control" },
    .{ .key = "Shift+Tab", .label = "Previous control" },
    .{ .key = "Ctrl+U", .label = "編集中の名前を消去" },
    .{ .key = "Space", .label = "Toggle the daily digest checkbox" },
};

fn same(a: Pos, b: Pos) bool {
    return std.meta.eql(a, b);
}

test "a bare shortcut in the footer keeps its full label in help" {
    const Action = hints.Action(enum { cancel, review });
    const entries = [_]Action{
        .{ .id = .review, .key = "Ctrl+S", .label = "Review changes", .compact = "", .disabled = true },
        .{ .key = "↑↓", .label = "上下に移動" },
        .{ .id = .cancel, .key = "Esc", .label = "Cancel", .priority = 9 },
    };
    const system = design.System{ .theme = design.preset(.paper), .styles = .{
        .title = .{ .add = .{ .underline = true } },
        .body = .{ .bg = 0xaaaaaa },
    } };
    var grid = try core.Grid.init(t.allocator, 29, 6);
    defer grid.deinit();
    grid.canvas().fill(grid.canvas().bounds(), '.', .{});
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 25, .h = 4 });
    const layout = try hints.guide(c, &entries, .{ .system = &system });
    try t.expectEqualDeep(layout, try hints.measureGuide(25, 4, entries[0..], .{}));
    try t.expectEqual(3, layout.end);
    try t.expectEqual(3, layout.rows);
    try t.expectEqual(8, layout.label_x);
    try t.expectEqual('R', c.get(8, 0).cp);
    try t.expectEqual('s', c.get(21, 0).cp);
    try t.expectEqual('上', c.get(8, 1).cp);
    try t.expectEqual('E', c.get(0, 2).cp);
    try t.expect(c.get(0, 2).style.attrs.underline);
    try t.expect(c.get(0, 0).style.eql(system.style(.title, .{ .disabled = true })));
    try t.expect(c.get(8, 0).style.eql(system.style(.body, .{ .disabled = true })));
    try t.expect(c.get(8, 1).style.eql(system.style(.body, .{})));
    try t.expectEqual(' ', c.get(0, 3).cp);
    try t.expectEqual('.', grid.canvas().get(1, 1).cp);
    try t.expectEqual('.', grid.canvas().get(27, 4).cp);
}

test "move by one action, hold partial actions for the next page and follow a key on resize" {
    const top = try hints.measureGuide(24, 4, &keys, .{});
    try t.expectEqual(11, top.label_x);
    try t.expectEqual(3, top.end);
    try t.expectEqual(4, top.rows);
    try t.expectEqual(Pos{ .item = 1 }, top.next);
    try t.expectEqual(Pos{ .item = 3 }, top.page_down);
    const moved = try hints.measureGuide(24, 4, &keys, .{ .first = top.next });
    try t.expectEqual(3, moved.end);
    try t.expectEqual(3, moved.rows);
    const again = try hints.measureGuide(31, 3, &keys, .{ .first = moved.first });
    try t.expectEqual(moved.first, again.first);
    const full = try hints.measureGuide(80, 8, &keys, .{ .first = moved.first });
    try t.expectEqual(Pos{}, full.first);
    try t.expectEqual(keys.len, full.rows);
    try t.expectEqual(keys.len, full.total_rows);
    try t.expectEqual(Pos{}, full.next);
    try t.expectEqual(Pos{}, full.last);
}

test "all scroll and page positions visit every row without cutting a glyph or losing a tall action" {
    const entries = keys ++ [_]Label{
        .{ .key = "👩‍💻", .label = "e\u{301}dit\r\n\n引き続き、編集します。" },
        .{ .key = "?", .label = "" },
        .{ .key = "", .label = "" },
        .{ .key = "Ctrl+K Ctrl+F", .label = "one two three\nfour five\nsix\nseven\neight" },
    };
    var target = try core.Grid.init(t.allocator, 44, 16);
    defer target.deinit();
    var full = try core.Grid.init(t.allocator, 44, 500);
    defer full.deinit();

    for (1..45) |w| {
        const reference = full.canvas().view(.{ .w = w, .h = 500 });
        const all = try hints.guide(reference, entries, .{});
        try t.expectEqual(entries.len, all.end);
        try t.expectEqual(all.total_rows, all.rows);
        try t.expectEqual(all.rows, (try hints.measureGuide(w, 0, &entries, .{})).total_rows);
        var offsets: [entries.len]usize = undefined;
        var rows: usize = 0;
        for (entries, 0..) |it, i| {
            offsets[i] = rows;
            const key = (Wrapped{ .text = it.key, .wrap = .glyph }).height(w, 500);
            const stacked = @import("unicode.zig").width(it.key) + 2 > all.label_x;
            const label = (Wrapped{ .text = it.label, .wrap = .prose }).height(if (stacked) w else w - all.label_x, 500);
            rows += @max(1, if (stacked) key + label else @max(key, label));
        }
        try t.expectEqual(rows, all.total_rows);
        for (1..17) |h| {
            const pane = target.canvas().view(.{ .w = w, .h = h });
            const limit = try hints.measureGuide(w, h, &entries, .{ .first = .{ .item = std.math.maxInt(usize), .line = std.math.maxInt(usize) } });
            try t.expectEqual(limit.last, limit.first);
            for ([_]bool{ true, false }) |paged| {
                var pos = Pos{};
                var visited: usize = 0;
                for (0..all.rows + 1) |_| {
                    const layout = try hints.guide(pane, &entries, .{ .first = pos });
                    try t.expectEqual(pos, layout.first);
                    try t.expectEqualDeep(layout, try hints.measureGuide(w, h, &entries, .{ .first = pos }));
                    const start = offsets[pos.item] + pos.line;
                    try t.expect(start <= visited and layout.rows > 0 and layout.rows <= h);
                    for (0..layout.rows) |y| {
                        for (0..w) |x| try t.expect(pane.get(x, y).eql(reference.get(x, start + y)));
                    }
                    visited = start + layout.rows;
                    const next = if (paged) layout.page_down else layout.next;
                    if (same(next, pos)) {
                        try t.expectEqual(limit.last, pos);
                        break;
                    }
                    if (!paged) {
                        const step = try hints.measureGuide(w, h, &entries, .{ .first = next });
                        try t.expectEqual(pos, step.previous);
                    }
                    pos = next;
                } else return error.Stalled;
                try t.expectEqual(all.rows, visited);
                for (0..all.rows + 1) |_| {
                    const layout = try hints.measureGuide(w, h, &entries, .{ .first = pos });
                    const start = offsets[pos.item] + pos.line;
                    try t.expect(start + layout.rows >= visited);
                    visited = start;
                    const prev = if (paged) layout.page_up else layout.previous;
                    if (same(prev, pos)) break;
                    pos = prev;
                } else return error.Stalled;
                try t.expectEqual(0, visited);
            }
        }
    }
}

test "zero dimensions, maximum mask and invalid options keep predictable boundaries" {
    const entries = [_]Label{.{ .key = "x", .label = "one" }} ** 64;
    const empty = try hints.measureGuide(0, 6, &entries, .{ .disabled = std.math.maxInt(u64) });
    try t.expectEqual(0, empty.end);
    try t.expectEqual(64, empty.count);
    try t.expectEqual(0, empty.total_rows);
    try t.expectEqual(0, (try hints.measureGuide(18, 4, keys[0..0], .{})).count);
    var grid = try core.Grid.init(t.allocator, 11, 5);
    defer grid.deinit();
    const c = grid.canvas();
    c.fill(c.bounds(), 'X', .{});
    try t.expectError(error.InvalidOptions, hints.guide(c, &entries, .{ .gap = 8193 }));
    try t.expectError(error.InvalidOptions, hints.guide(c, &keys, .{ .min_label = 8193 }));
    try t.expectError(error.InvalidOptions, hints.guide(c, &keys, .{ .disabled = 32 }));
    try t.expectError(error.TooManyHints, hints.guide(c, &(entries ++ keys), .{}));
    try t.expectError(error.InvalidWidth, hints.measureGuide(8193, 1, &entries, .{}));
    try t.expectError(error.InvalidHeight, hints.measureGuide(10, 8193, &entries, .{}));
    try t.expectEqual('X', c.get(0, 0).cp);
}

test "a wider guide never hides a two-cell label in a one-cell column" {
    const items = [_]Label{.{ .key = "x", .label = "日本" }};
    const opts = hints.GuideOptions{ .gap = 1, .min_label = 1 };
    var grid = try core.Grid.init(t.allocator, 4, 3);
    defer grid.deinit();
    for (2..5) |width| {
        const c = grid.canvas().view(.{ .w = width, .h = 3 });
        const g = try hints.guide(c, &items, opts);
        const y: usize = @intFromBool(width < 4);
        try t.expectEqual(if (width < 4) @as(usize, 0) else 2, g.label_x);
        try t.expectEqual('日', c.get(g.label_x, y).cp);
        try t.expectEqual('本', c.get(g.label_x, y + 1).cp);
    }
    const narrow = [_]Label{.{ .key = "x", .label = "e\u{301}" }};
    try t.expectEqual(2, (try hints.measureGuide(3, 1, &narrow, opts)).label_x);
}

test "unpainted navigation accumulates and a temporarily hidden guide keeps its anchor" {
    var opts = hints.GuideOptions{};
    const body = core.Rect{ .x = 3, .y = 2, .w = 24, .h = 4 };
    const down = @import("input.zig").Event{ .key = .{ .code = .down } };
    try t.expect(try hints.scrollGuide(&opts, body, &keys, down));
    try t.expect(try hints.scrollGuide(&opts, body, &keys, down));
    try t.expectEqual(Pos{ .item = 2 }, opts.first);
    try t.expect(!try hints.scrollGuide(&opts, .{ .w = 24 }, &keys, down));
    try t.expect(!try hints.scrollGuide(&opts, body, &keys, .{ .key = .{ .code = .home, .mods = .{ .ctrl = true } } }));
    var wheel = @import("input.zig").Event{ .mouse = .{ .x = 3, .y = 6, .kind = .press, .button = .wheel_up } };
    try t.expect(!try hints.scrollGuide(&opts, body, &keys, wheel));
    try t.expectEqual(Pos{ .item = 2 }, opts.first);
    wheel.mouse.y = 5;
    try t.expect(try hints.scrollGuide(&opts, body, &keys, wheel));
    try t.expectEqual(Pos{ .item = 1 }, opts.first);
    try t.expect(try hints.scrollGuide(&opts, body, &keys, .{ .key = .{ .code = .end } }));
    try t.expectEqual((try hints.measureGuide(24, 4, &keys, .{})).last, opts.first);
    try t.expect(try hints.scrollGuide(&opts, body, &keys, .{ .key = .{ .code = .home } }));
    try t.expectEqual(Pos{}, opts.first);
}

test "one long key chord stacks without pushing short shortcuts out of two columns" {
    const entries = [_]Label{
        .{ .key = "F1", .label = "Help" },
        .{ .key = "Ctrl+K Ctrl+S", .label = "Keyboard shortcuts" },
        .{ .key = "Tab", .label = "Next" },
    };
    var grid = try core.Grid.init(t.allocator, 24, 4);
    defer grid.deinit();
    const c = grid.canvas();
    const page = try hints.guide(c, &entries, .{});
    try t.expectEqual(5, page.label_x);
    try t.expectEqual(4, page.total_rows);
    try t.expectEqual('H', c.get(5, 0).cp);
    try t.expectEqual('S', c.get(12, 1).cp);
    try t.expectEqual('K', c.get(0, 2).cp);
    try t.expectEqual('N', c.get(5, 3).cp);
}

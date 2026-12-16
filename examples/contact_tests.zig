const std = @import("std");
const t = std.testing;
const ui = @import("tidal");
const View = @import("contact_view.zig");
const Loader = @import("contact_load.zig");
const frame = ui.app.Frame{ .seconds = 0, .focused = true, .last = .{} };
const paths = "a.png\x00b.png\x00c.png\x00d.png\x00e.png\x00f.png\x00g.png\x00h.png";

fn setup(list: *ui.records.List) !View {
    var view = try View.init(t.allocator, list, null, 0, false);
    errdefer view.deinit();
    for (&view.cache, 0..) |*item, i| {
        item.* = .{
            .index = i,
            .width = 1,
            .height = 1,
            .size = 100,
            .bitmap = .{ .width = 1, .height = 1, .rgb = try t.allocator.dupe(u8, &.{ 4, 90, 180 }) },
        };
    }
    return view;
}

fn mouse(kind: ui.input.MouseKind, x: usize, y: usize) ui.input.Event {
    return .{ .mouse = .{ .kind = kind, .button = .left, .x = x, .y = y } };
}

fn key(code: ui.input.Code) ui.input.Event {
    return .{ .key = .{ .code = code, .cp = if (code == .char) ' ' else 0 } };
}

test "only confirm a visible image or an explicit mark" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var v = try setup(&list);
    defer v.deinit();
    var grid = try ui.Grid.init(t.allocator, 96, 24);
    defer grid.deinit();
    const c = grid.canvas();
    const mark = key(.char);
    const enter = key(.enter);
    try t.expect(v.event(enter) == .ignore);
    v.draw(c, frame);
    try t.expect(v.event(key(.right)) == .redraw and v.index == 1);
    try t.expect(v.event(mark) == .redraw and v.marks == 1 and v.marked[1]);
    try t.expect(v.event(enter) == .ignore);
    v.draw(c, frame);
    try t.expect(v.missed == null and v.marked[1]);
    try t.expect(v.event(key(.end)) == .redraw and v.index == 7);
    v.draw(c.view(.{ .w = 19, .h = 5 }), frame);
    try t.expect(v.tiles == null and v.event(enter) == .ignore);
    v.draw(c, frame);
    try t.expect(v.tiles.?.rect(7) != null and v.event(mark) == .redraw and v.marks == 2);
    try t.expect(v.event(mark) == .redraw and v.marks == 1 and !v.marked[7]);
    try t.expect(v.event(enter) == .quit and v.accepted);
}

test "Space on an unseen page returns for review instead of printing another path" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var v = try setup(&list);
    defer v.deinit();
    var grid = try ui.Grid.init(t.allocator, 40, 10);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(c, frame);
    try t.expect(v.event(key(.right)) == .redraw);
    try t.expect(v.event(key(.char)) == .redraw and v.missed == 1);
    v.draw(c, frame);
    try t.expect(v.marks == 0 and v.visible());
    _ = v.event(key(.right));
    v.draw(c, frame);
    try t.expect(v.index == 2 and v.event(key(.enter)) == .redraw);
    try t.expect(!v.accepted and v.index == 1 and v.marks == 0);
    try t.expect(v.event(key(.enter)) == .ignore);
    v.draw(c, frame);
    try t.expect(v.event(key(.char)) == .redraw and v.marked[1]);
    try t.expect(v.event(key(.enter)) == .quit and v.accepted);
}

test "keep a single click on focus gain and allow a double-click in one input burst" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var v = try setup(&list);
    defer v.deinit();
    var grid = try ui.Grid.init(t.allocator, 96, 24);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(c, frame);
    const a = v.tiles.?.rect(0).?;
    const b = v.tiles.?.rect(1).?;
    _ = v.eventAt(.{ .focus = false }, 0);
    _ = v.eventAt(mouse(.press, a.x, a.y), 1);
    _ = v.eventAt(mouse(.release, a.x, a.y), 2);
    _ = v.eventAt(.{ .focus = true }, 3);
    _ = v.eventAt(mouse(.press, a.x, a.y), 4);
    _ = v.eventAt(mouse(.release, a.x, a.y), 5);
    try t.expect(!v.preview);
    _ = v.eventAt(mouse(.press, b.x, b.y), 10);
    _ = v.eventAt(mouse(.release, b.x, b.y), 20);
    try t.expect(v.index == 1 and !v.preview);
    _ = v.eventAt(mouse(.press, b.x, b.y), 30);
    _ = v.eventAt(mouse(.release, b.x, b.y), 40);
    try t.expect(v.preview and v.index == 1 and v.event(key(.enter)) == .ignore);
    v.draw(c, frame);
    try t.expect(v.tiles.?.first == 1 and v.tiles.?.end == 2);
    _ = v.event(key(.left));
    v.draw(c, frame);
    try t.expect(v.index == 0 and v.tiles.?.first == 0);
    _ = v.event(key(.escape));
    v.draw(c, frame);
    try t.expect(!v.preview and v.index == 0);
}

test "arrows traverse one-column sheets and Esc can dismiss a pending preview" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var v = try setup(&list);
    defer v.deinit();
    var grid = try ui.Grid.init(t.allocator, 38, 16);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(c, frame);
    _ = v.event(key(.char));
    _ = v.event(key(.right));
    try t.expect(v.index == 1);
    _ = v.event(.{ .mouse = .{ .x = 1, .y = 2, .button = .wheel_down, .kind = .press, .mods = .{ .ctrl = true } } });
    try t.expect(v.index == 1);
    v.draw(c, frame);
    _ = v.event(key(.tab));
    try t.expect(v.preview and v.event(key(.escape)) == .redraw);
    v.draw(c, frame);
    try t.expect(!v.preview and v.index == 1 and !v.accepted and v.marked[0]);
    _ = v.event(key(.left));
    try t.expect(v.index == 0);
}

test "a drag, resize or blur cannot commit a held Print hint" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var v = try setup(&list);
    defer v.deinit();
    var grid = try ui.Grid.init(t.allocator, 96, 24);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(c, frame);
    const hint = v.hints.slots[@intFromEnum(View.Command.accept)];
    try t.expect(hint.w != 0);
    const down = mouse(.press, hint.x, v.hint_y);
    const up = mouse(.release, hint.x, v.hint_y);
    for (0..4) |i| {
        _ = v.event(down);
        try t.expect(v.pressed() == .accept);
        switch (i) {
            0 => _ = v.event(mouse(.move, hint.x + 1, v.hint_y)),
            1 => v.draw(c.view(.{ .w = 63, .h = 24 }), frame),
            2 => {
                _ = v.event(.{ .focus = false });
                _ = v.event(.{ .focus = true });
            },
            else => _ = v.event(.{ .mouse = .{ .x = hint.x, .y = v.hint_y, .button = .none, .kind = .move } }),
        }
        v.draw(c, frame);
        _ = v.event(up);
        try t.expect(!v.accepted and v.pressed() == null);
    }
    _ = v.event(down);
    try t.expect(v.event(up) == .quit and v.accepted);
}

test "no mark or Print target when the selected file cannot decode" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var v = try setup(&list);
    defer v.deinit();
    v.cache[0].?.deinit(t.allocator);
    v.cache[0] = Loader.Result{ .index = 0, .failure = error.InvalidPng };
    var grid = try ui.Grid.init(t.allocator, 96, 24);
    defer grid.deinit();
    v.draw(grid.canvas(), frame);
    try t.expect(v.hints.slots[@intFromEnum(View.Command.accept)].w == 0);
    try t.expect(v.hints.slots[@intFromEnum(View.Command.mark)].w == 0);
    try t.expect(v.event(key(.char)) == .ignore and v.event(key(.enter)) == .ignore);
    _ = v.event(key(.right));
    v.draw(grid.canvas(), frame);
    _ = v.event(key(.char));
    _ = v.event(key(.left));
    v.draw(grid.canvas(), frame);
    try t.expect(v.event(key(.enter)) == .quit and v.accepted and v.marks == 1 and v.marked[1]);
}

test "resizing and changing page keep the selected image visible with no dead slots" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var v = try setup(&list);
    defer v.deinit();
    var grid = try ui.Grid.init(t.allocator, 151, 42);
    defer grid.deinit();
    v.index = 7;
    for ([_]usize{ 1, 5, 6, 7, 14, 15, 16, 20, 21, 24, 42 }) |h| {
        for ([_]usize{ 1, 19, 20, 28, 36, 37, 51, 52, 53, 57, 79, 80, 81, 82, 83, 96, 111, 151 }) |w| {
            const c = grid.canvas().view(.{ .w = w, .h = h });
            v.draw(c, frame);
            if (w < 20 or h < 6) {
                try t.expect(v.tiles == null and v.shown == null);
                continue;
            }
            const page = v.tiles.?;
            try t.expect(page.rect(7) != null and page.end - page.first <= v.cache.len);
            for (page.first..page.end) |index| {
                const r = page.rect(index).?;
                try t.expect(r.h >= 3 and r.y + r.h <= h - 2 and r.x + r.w < w);
                try t.expect(page.hit(r.x, r.y) == index and v.find(index) != null);
            }
        }
    }
}

test "worker fills a visible page between paints without publishing unseen cards" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var wake = try ui.Waker.init();
    defer wake.deinit();
    var loader = Loader.init(t.allocator, list.values, &wake);
    defer loader.deinit();
    var v = try View.init(t.allocator, &list, &loader, 2, false);
    defer v.deinit();
    var grid = try ui.Grid.init(t.allocator, 96, 24);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(c, frame);

    // Drive the worker queues synchronously so no frame or clock races
    // can conceal a missing request between consecutive results.
    try t.expect((try loader.queue.take(false)).?.index == 2);
    try loader.job.sender.send(.{
        .generation = loader.generation,
        .index = 2,
        .bitmap = .{ .width = 1, .height = 1, .rgb = try t.allocator.dupe(u8, &.{ 4, 90, 180 }) },
    });
    try t.expect(v.onWake() == .redraw and v.find(2) != null);
    try t.expect(!v.visible() and v.event(key(.enter)) == .ignore);
    try t.expect(v.event(key(.char)) == .redraw and v.marks == 0);
    try t.expect((try loader.queue.take(false)).?.index == 0);
    try loader.job.sender.send(.{ .generation = loader.generation, .index = 0, .failure = error.FileNotFound });
    try t.expect(v.onWake() == .redraw);
    try t.expect((try loader.queue.take(false)).?.index == 1);

    // A click on another card retires the current selection. Wait for
    // the new layout instead of scheduling another old-page thumbnail.
    const card = v.tiles.?.rect(3).?;
    _ = v.eventAt(mouse(.press, card.x, card.y), 0);
    _ = v.eventAt(mouse(.release, card.x, card.y), 1);
    try t.expect(v.index == 3);
    try loader.job.sender.send(.{ .generation = loader.generation, .index = 1, .failure = error.InvalidPng });
    try t.expect(v.onWake() == .redraw and (try loader.queue.take(false)) == null);
    v.draw(c, frame);
    try t.expect((try loader.queue.take(false)).?.index == 3);
    _ = v.event(key(.end));
    try loader.job.sender.send(.{ .generation = loader.generation, .index = 3, .failure = error.InvalidPng });
    try t.expect(v.onWake() == .redraw and (try loader.queue.take(false)) == null);
    v.draw(c, frame);
    try t.expect((try loader.queue.take(false)).?.index == 7);
    const old = loader.generation;
    v.draw(c.view(.{ .w = 19, .h = 5 }), frame);
    try t.expect((try loader.queue.take(false)).?.index == null);
    try loader.job.sender.send(.{ .generation = old, .index = 7, .failure = error.InvalidPng });
    try t.expect(v.onWake() == .ignore and v.find(7) == null and v.loading == null);
    try t.expect(v.event(key(.enter)) == .ignore);
}

test "keep an on-page decode and discard a late bitmap after moving away and back" {
    var list = try ui.records.parse(t.allocator, paths, .nul);
    defer list.deinit();
    var wake = try ui.Waker.init();
    defer wake.deinit();
    var loader = Loader.init(t.allocator, list.values, &wake);
    defer loader.deinit();
    var v = try View.init(t.allocator, &list, &loader, 0, false);
    defer v.deinit();
    var grid = try ui.Grid.init(t.allocator, 96, 24);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(c, frame);
    const original = (try loader.queue.take(false)).?;
    _ = v.event(key(.right));
    v.draw(c, frame);
    try t.expect(v.loading == 0 and !loader.queue.superseded());

    // Shrink to a single card. Return before the next request is taken.
    const narrow = c.view(.{ .w = 40, .h = 10 });
    v.draw(narrow, frame);
    try t.expect(v.loading == 1 and loader.queue.superseded());
    _ = v.event(key(.left));
    v.draw(narrow, frame);
    const current = (try loader.queue.take(false)).?;
    try t.expect(current.index == 0 and current.generation != original.generation);
    try loader.job.sender.send(.{
        .index = 0,
        .generation = original.generation,
        .bitmap = .{ .width = 1, .height = 1, .rgb = try t.allocator.dupe(u8, &.{ 4, 90, 180 }) },
    });
    try t.expect(v.onWake() == .ignore and v.loading == 0 and v.find(0) == null);
    try t.expect(v.event(key(.enter)) == .ignore);
    try t.expect(v.event(key(.char)) == .redraw and v.marks == 0);
    try loader.job.sender.send(.{ .index = 0, .generation = current.generation, .failure = error.InvalidPng });
    try t.expect(v.onWake() == .redraw and v.loading == null);
    try t.expect(v.find(0).?.failure.? == error.InvalidPng);
}

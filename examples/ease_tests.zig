const std = @import("std");
const t = std.testing;
const ui = @import("tidal");
const Curve = @import("ease_curve.zig");
const Model = @import("ease_model.zig");
const Plot = @import("ease_plot.zig");

const frame = ui.app.Frame{ .seconds = 0, .focused = true, .last = .{} };

fn checkBounds(area: ui.Rect, c: ui.Canvas) !void {
    try t.expect(area.x >= c.ox and area.x + area.w <= c.ox + c.w);
    try t.expect(area.y >= c.oy and area.y + area.h <= c.oy + c.h);
    try t.expect(area.w > 0 and area.h > 0);
}

test "an offset pane keeps every control visible at layout boundaries" {
    var model = Model.init(t.allocator, .{ .curve = try Curve.parse("1, -.5, 0, 1.5"), .duration = 2500 });
    defer model.deinit();
    var grid = try ui.Grid.init(t.allocator, 148, 40);
    defer grid.deinit();
    const root = grid.canvas();
    const blank = root.get(0, 0);
    for ([_]usize{ 1, 16, 33, 34, 35, 40, 48, 70, 71, 72, 73, 81, 96, 100, 104, 131 }) |w| {
        for ([_]usize{ 1, 2, 8, 9, 10, 11, 14, 16, 17, 18, 19, 20, 22, 23, 24, 35 }) |h| {
            const c = root.view(.{ .x = 3, .y = 2, .w = w, .h = h });
            model.draw(c, frame);
            try t.expectEqualDeep(blank, root.get(2, 2));
            try t.expectEqualDeep(blank, root.get(3, 1));
            const layout = model.layout;
            if (w < 34 or h < 10) {
                try t.expectEqualDeep(Model.Layout{}, layout);
                try t.expectEqual(.ignore, model.event(.{ .key = .{ .code = .enter } }));
                try t.expectEqual(.ignore, model.event(.{ .key = .{ .code = .right } }));
                continue;
            }
            try checkBounds(layout.plot.?.map.area, c);
            try checkBounds(layout.time, c);
            try checkBounds(layout.duration, c);
            try checkBounds(layout.play, c);
            for (layout.handles) |r| try checkBounds(r, c);
            for (layout.choices) |r| {
                if (w >= 72 and h >= 17) try checkBounds(r, c) else try t.expectEqual(0, r.w);
            }
            try t.expectEqual(0, model.pixels.capacity);
        }
    }
}

test "animation sleeps when complete, reduced or interrupted" {
    for ([_]bool{ false, true }) |reduced| {
        var model = Model.init(t.allocator, .{ .duration = 500 });
        defer model.deinit();
        var screen = try ui.testing.init(t.allocator, &model, 88, 22, .{ .reduced_motion = reduced });
        defer screen.deinit();
        _ = screen.step(0);
        try t.expect(screen.step(1000) == null);
        screen.feed(" ");
        try t.expect(screen.step(0) != null);
        if (!reduced) {
            try t.expect(model.playing and model.time.value == 0);
            try t.expect(screen.step(10) == null);
            try t.expect(screen.step(240) != null);
            try t.expectEqual(500, model.time.value);
            try t.expect(screen.step(250) != null);
        }
        try t.expectEqual(1000, model.time.value);
        try t.expect(!model.playing and screen.step(4000) == null);
        screen.feed(" ");
        _ = screen.step(0);
        _ = screen.dispatch(.{ .focus = false });
        _ = screen.step(0);
        try t.expect(!model.playing and screen.step(4000) == null);
    }
}

fn mouse(x: usize, y: usize, kind: ui.input.MouseKind) ui.input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .kind = kind, .button = .left } };
}

test "second press aborts a lost release, changing reporting precision cancels a drag" {
    var model = Model.init(t.allocator, .{});
    defer model.deinit();
    var screen = try ui.testing.init(t.allocator, &model, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const plot = model.layout.plot.?;
    const at = plot.map.project(plot.handle(model.curve.a));
    const x: usize = @intFromFloat(at.x);
    const y: usize = @intFromFloat(at.y);
    const before = model.settings();
    _ = screen.dispatch(mouse(x, y, .press));
    _ = screen.dispatch(mouse(x + 6, y - 2, .move));
    try t.expect(model.curve.a.x > before.curve.a.x);
    _ = screen.dispatch(mouse(x, y, .press));
    try t.expectEqualDeep(before, model.settings());
    _ = screen.dispatch(mouse(x + 3, y, .move));
    var release = mouse(x + 2, y, .release);
    release.mouse.pixel = .{ .x = @intCast((x + 2) * 10), .y = @intCast(y * 18), .cell_w = 10, .cell_h = 18 };
    _ = screen.dispatch(release);
    try t.expectEqualDeep(before, model.settings());
    try t.expect(model.drag == null and !model.history.canUndo());

    _ = screen.dispatch(mouse(x, y, .press));
    _ = screen.dispatch(mouse(x + 6, y - 2, .move));
    var hover = mouse(x + 6, y - 2, .move);
    hover.mouse.button = .none;
    try t.expectEqual(.redraw, screen.dispatch(hover));
    _ = screen.dispatch(mouse(x + 6, y - 2, .release));
    try t.expectEqualDeep(before, model.settings());
    try t.expect(model.drag == null and !model.history.canUndo());
    _ = screen.dispatch(.{ .focus = false });
    screen.feed("1\r");
    try t.expect(!screen.finished() and !model.accepted);
    try t.expectEqualDeep(before, model.settings());
}

test "one duration gesture uses one undo step, cancellation preserves redo" {
    var model = Model.init(t.allocator, .{});
    defer model.deinit();
    var screen = try ui.testing.init(t.allocator, &model, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const d = model.layout.duration;
    const initial = model.settings();
    _ = screen.dispatch(mouse(d.x, d.y, .press));
    for (0..d.w) |i| {
        _ = screen.dispatch(mouse(d.x + i, d.y, .move));
        _ = screen.step(0);
    }
    _ = screen.dispatch(mouse(300, d.y, .release));
    try t.expectEqual(2500, model.settings().duration);
    try t.expect(model.history.canUndo());
    screen.feed("u");
    try t.expect(!model.history.canUndo() and model.history.canRedo());
    try t.expectEqualDeep(initial, model.settings());
    _ = screen.dispatch(mouse(d.x, d.y, .press));
    _ = screen.dispatch(mouse(d.x + 1, d.y, .move));
    try screen.resize(110, 26);
    _ = screen.step(0);
    try t.expectEqualDeep(initial, model.settings());
    try screen.expectContains("480 ms");
    screen.feed("U");
    try t.expectEqual(2500, model.settings().duration);
}

test "the active handle wins exact ties, arrow keys preserve thousandth precision" {
    var model = Model.init(t.allocator, .{ .curve = try Curve.parse(".5,.5,.5,.5") });
    defer model.deinit();
    var screen = try ui.testing.init(t.allocator, &model, 80, 25, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("b");
    _ = screen.step(0);
    const plot = model.layout.plot.?;
    const at = plot.map.project(plot.handle(model.curve.b));
    screen.click(@intFromFloat(at.x), @intFromFloat(at.y));
    screen.feed("\x1b[1;3D\x1b[1;2A");
    try t.expectEqualDeep(Curve.Point{ .x = 500, .y = 500 }, model.curve.a);
    try t.expectEqualDeep(Curve.Point{ .x = 499, .y = 600 }, model.curve.b);
}

test "RGB and Braille share transforms and keep both movement extremes hittable" {
    var grid = try ui.Grid.init(t.allocator, 80, 20);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 6, .y = 1, .w = 60, .h = 14 });
    var buf: [480 * 224 * 3]u8 = undefined;
    var surface = try ui.raster.Surface.init(480, 224, &buf);
    var previous: ?u64 = null;
    for ([_]bool{ true, false }) |rgb| {
        const plot = try Plot.init(c, if (rgb) .{ .w = 480, .h = 224 } else .{ .w = 120, .h = 56 }, rgb);
        for (Curve.presets) |p| {
            const state = Plot.State{ .curve = p.curve, .selected = .b, .progress = 0.63 };
            if (rgb) {
                try plot.render(surface.canvas(), state);
                const digest = std.hash.Wyhash.hash(123, &buf);
                try t.expect(previous == null or digest != previous.?);
                previous = digest;
            } else plot.cells(c, state, false);
            for ([_]Curve.Point{ p.curve.a, p.curve.b, .{ .x = 0, .y = -500 }, .{ .x = 1000, .y = 1500 } }) |point| {
                const pos = plot.handle(point);
                const cell = plot.map.project(pos);
                const target = plot.map.unproject(cell, .inside).?;
                try t.expect(plot.hit(target, point) != null);
                try t.expectEqual(@as(u32, @intCast(point.x)), plot.timeAt(target));
                try t.expectEqualDeep(point, plot.move(point, pos, pos, true));
            }
        }
    }
}

test "every usable width offers export once, focus, help and quit" {
    var model = Model.init(t.allocator, .{});
    defer model.deinit();
    var screen = try ui.testing.init(t.allocator, &model, 96, 10, .{});
    defer screen.deinit();
    for (33..118) |w| {
        try screen.resize(w, 10);
        _ = screen.step(0);
        const text = try screen.text(t.allocator);
        defer t.allocator.free(text);
        if (w == 33) {
            try t.expect(std.mem.indexOf(u8, text, "Enter") == null);
            continue;
        }
        try t.expectEqual(1, std.mem.count(u8, text, "Enter"));
        const css = model.layout.shortcuts.get(.css);
        const label = if (css.y == 0) "Enter  export CSS" else "Enter CSS";
        try t.expectEqual(label.len, css.w);
        try screen.expectContains(label);
        try screen.expectContains("Tab focus");
        try screen.expectContains("?");
        try screen.expectContains("q quit");
    }
    try screen.resize(96, 9);
    _ = screen.step(0);
    const text = try screen.text(t.allocator);
    defer t.allocator.free(text);
    try t.expect(std.mem.indexOf(u8, text, "Enter") == null);
}

test "export only on same-target release, with an offset and interruptions" {
    for ([_]usize{ 34, 96 }) |width| {
        var model = Model.init(t.allocator, .{});
        defer model.deinit();
        var grid = try ui.Grid.init(t.allocator, 110, 24);
        defer grid.deinit();
        const root = grid.canvas();
        const pane = root.view(.{ .x = 3, .y = 2, .w = width, .h = 14 });
        model.draw(pane, frame);
        const css = model.layout.shortcuts.get(.css);
        try checkBounds(css, pane);
        const press = mouse(css.x, css.y, .press);
        const release = mouse(css.x + css.w - 1, css.y, .release);
        // A keyboard edit can change hint positions inside an input batch.
        _ = model.event(.{ .key = .{ .code = .right } });
        try t.expect(model.event(press) == .ignore and model.event(release) == .ignore);
        var blurred = frame;
        blurred.focused = false;
        model.draw(pane, blurred);
        try t.expect(model.event(press) == .ignore and model.event(release) == .ignore);
        const interruptions = [_]ui.input.Event{
            mouse(css.x - 1, css.y, .move),
            mouse(css.x - 1, css.y, .release),
            .{ .key = .{ .code = .escape } },
            .{ .key = .{ .code = .tab } },
            .{ .focus = false },
            .paste_begin,
        };
        for (interruptions) |cancel| {
            model.draw(pane, frame);
            try t.expect(model.event(press) == .redraw);
            model.draw(pane, frame);
            try t.expect(root.get(css.x, css.y).style.attrs.underline);
            try t.expect(model.event(cancel) == .redraw);
            try t.expect(model.event(release) == .ignore);
            try t.expect(model.pressed == null and !model.accepted);
        }
        model.draw(pane, frame);
        _ = model.event(press);
        model.draw(root, frame);
        try t.expect(model.event(release) == .ignore and !model.accepted);
        model.draw(pane, frame);
        _ = model.event(press);
        model.draw(pane, frame);
        try t.expect(model.event(release) == .quit and model.accepted);
    }
}

test "single footer actions reuse keyboard behavior and grouped reminders stay inert" {
    var model = Model.init(t.allocator, .{});
    defer model.deinit();
    var screen = try ui.testing.init(t.allocator, &model, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    for ([_]Model.Shortcut{ .presets, .history }) |item| {
        const r = model.layout.shortcuts.get(item);
        try t.expect(r.w > 0);
        try t.expect(screen.dispatch(mouse(r.x, r.y, .press)) == .ignore);
        try t.expect(screen.dispatch(mouse(r.x, r.y, .release)) == .ignore);
    }
    const tab = model.layout.shortcuts.get(.tab);
    _ = screen.dispatch(mouse(tab.x, tab.y, .press));
    _ = screen.dispatch(mouse(tab.x, tab.y, .release));
    try t.expect(model.focus == .b);
    _ = screen.step(0);
    const play = model.layout.shortcuts.get(.play);
    _ = screen.dispatch(mouse(play.x, play.y, .press));
    _ = screen.dispatch(mouse(play.x, play.y, .release));
    _ = screen.step(0);
    try screen.expectContains("Space pause");
    _ = screen.dispatch(mouse(play.x, play.y, .press));
    _ = screen.step(3000);
    try screen.expectContains("Space play");
    try t.expect(screen.dispatch(mouse(play.x, play.y, .release)) == .ignore);
    try t.expect(!model.playing);
}

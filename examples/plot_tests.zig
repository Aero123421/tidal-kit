const std = @import("std");
const t = std.testing;
const ui = @import("tidal");
const Axes = @import("plot_axes.zig");
const Graph = @import("plot_graph.zig");
const Model = @import("plot_model.zig");
const Spectrum = @import("plot_spectrum.zig");
const frame = ui.app.Frame{ .seconds = 0, .focused = true, .last = .{} };
const readings = Axes.Source{
    .xs = &.{ 0, 1, 2, 4, 10, 40, 100 },
    .ys = .{
        &.{ 10, 90, 3, 9, 4, 100, 0 },
        &.{ -1, 0, -3, -2, -5, 0, 0 },
        &.{ 1, 1, 1, 1, 1, 1, 1 },
        &.{ 1, 5, 5, 5, 5, 5, 5 },
    },
    .names = .{ "Time (ms)", "Latency", "気温", "e\u{301}", "Depth" },
    .count = 4,
};

fn at(m: *const Model, kind: ui.input.MouseKind, x: usize) ui.input.Event {
    const target = m.layout.graph.?.area;
    return .{ .mouse = .{
        .x = target.x + x,
        .y = target.y + 1,
        .kind = kind,
        .button = .left,
    } };
}

test "all pane sizes clip controls to the owning view, and tiny views suspend confirmation" {
    var model = try Model.init(t.allocator, readings, .linear, .linear);
    defer model.deinit();
    var grid = try ui.Grid.init(t.allocator, 172, 50);
    defer grid.deinit();
    const root = grid.canvas();
    const stamp = ui.Style{ .fg = 0x776611, .bg = 0x333333 };
    for ([_]usize{ 1, 8, 26, 27, 28, 29, 31, 40, 50, 54, 60, 65, 72, 80, 96, 97, 120, 165 }) |w| {
        for ([_]usize{ 1, 4, 8, 9, 10, 11, 14, 16, 17, 18, 24, 30, 44 }) |h| {
            root.clear(stamp);
            const c = root.view(.{ .x = 3, .y = 2, .w = w, .h = h });
            model.draw(c, frame);
            for (0..w) |x| {
                try t.expectEqual(stamp, root.get(c.ox + x, 1).style);
                try t.expectEqual(stamp, root.get(c.ox + x, 2 + h).style);
            }
            for (0..h) |y| {
                try t.expectEqual(stamp, root.get(2, c.oy + y).style);
                try t.expectEqual(stamp, root.get(3 + w, c.oy + y).style);
            }
            if (w < 28 or h < 9) {
                try t.expect(model.layout.graph == null);
                try t.expectEqual(.ignore, model.event(.{ .key = .{ .code = .enter } }));
                try t.expect(model.accepted == null);
            } else {
                const plot = model.layout.graph.?.area;
                try t.expect(plot.w > 1 and plot.h > 1);
                for (model.layout.legend) |r| {
                    try t.expect(r.x >= c.ox and r.x + r.w <= c.ox + w and r.y < plot.y);
                    try t.expect(r.w > 0);
                }
                const row = model.layout.buttons.get(.export_row);
                const window = model.layout.buttons.get(.export_rows);
                try t.expect(row.w == "e Row".len and window.w == "Enter Range".len);
                try t.expect(row.x + row.w < window.x and row.y == window.y);
                const quit = model.layout.buttons.get(.quit);
                try t.expect(quit.w > 0 and quit.y == c.oy + h - 1);
            }
        }
    }
}

test "drag commits once, release uses its final coordinates, undo restores every row" {
    var m = try Model.init(t.allocator, readings, .linear, .linear);
    defer m.deinit();
    var grid = try ui.Grid.init(t.allocator, 110, 21);
    defer grid.deinit();
    const c = grid.canvas();
    m.draw(c, frame);
    _ = m.event(at(&m, .press, 40));
    _ = m.event(at(&m, .move, 10));
    try t.expectEqual(Axes.Range{ .first = 4, .end = 6 }, m.drag().?);
    try t.expect(!m.history.canUndo());
    _ = m.event(at(&m, .release, 2));
    try t.expectEqual(Axes.Range{ .first = 2, .end = 6 }, m.state.rows);
    try t.expect(m.history.canUndo());
    try t.expectEqual(.ignore, m.event(.{ .key = .{ .code = .enter } }));
    m.draw(c, frame);
    _ = m.event(.{ .key = .{ .code = .char, .cp = 'u' } });
    try t.expectEqual(readings.full(), m.state.rows);
    try t.expect(!m.history.canUndo());
    _ = m.event(.{ .key = .{ .code = .char, .cp = 'r' } });
    m.draw(c, frame);
    try t.expectEqual(.quit, m.event(.{ .key = .{ .code = .enter } }));
    try t.expectEqual(Axes.Range{ .first = 2, .end = 6 }, m.accepted.?);
}

test "interrupted selection cannot export a preview or consume the next click" {
    var m = try Model.init(t.allocator, readings, .linear, .linear);
    defer m.deinit();
    var grid = try ui.Grid.init(t.allocator, 110, 21);
    defer grid.deinit();
    m.draw(grid.canvas(), frame);
    const saved = m.cursor;
    for ([_]ui.input.Event{
        .{ .focus = false },
        .{ .key = .{ .code = .escape } },
        .{ .key = .{ .code = .enter } },
        .paste_begin,
        .{ .mouse = .{ .button = .none, .kind = .move, .x = 2, .y = 3 } },
    }) |ev| {
        _ = m.event(at(&m, .press, 5));
        _ = m.event(at(&m, .move, 99));
        try t.expect(m.drag() != null);
        _ = m.event(ev);
        _ = m.event(.{ .focus = true });
        _ = m.event(at(&m, .release, 99));
        try t.expectEqual(saved, m.cursor);
        try t.expectEqual(readings.full(), m.state.rows);
        try t.expect(!m.gesture.held and m.accepted == null);
    }
    _ = m.event(at(&m, .press, 2));
    _ = m.event(at(&m, .release, 2));
    try t.expectEqual(2, m.cursor);
}

test "log view distinguishes missing data, and closing help disarms stale Enter" {
    var m = try Model.init(t.allocator, readings, .linear, .linear);
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 70, 16, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(1);
    screen.feed("x");
    _ = screen.step(16);
    try screen.expectContains("Log X needs positive values");
    _ = screen.dispatch(at(&m, .press, 0));
    _ = screen.step(16);
    try screen.expectContains(readings.names[0]);
    _ = screen.dispatch(at(&m, .release, 0));
    screen.feed("y2");
    _ = screen.step(16);
    try screen.expectContains("No positive values");
    screen.feed("a");
    _ = screen.step(16);
    try t.expect(m.axes.?.y != null);
    screen.feed("?");
    _ = screen.step(16);
    try screen.expectContains("Plot controls");
    screen.feed("?\r");
    try t.expect(!screen.finished());
    _ = screen.step(16);
    screen.feed("\r");
    try t.expect(screen.finished());
}

test "four data series wrap in pairs and never reflow on a new reading or solo" {
    var data = readings;
    data.names = .{ "sec", "latency_p95_ms", "latency_p99_ms", "遅延の中央値", "errors" };
    data.ys[1] = &.{ 1, 2, 3, 7, 8, 9, -std.math.floatMax(f64) };
    var m = try Model.init(t.allocator, data, .linear, .linear);
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 56, 12, .{});
    defer screen.deinit();
    for ([_]usize{ 28, 32, 45, 48, 56, 72, 80, 96, 100, 104, 120, 124, 160, 192 }) |w| {
        try screen.resize(w, 12);
        _ = screen.step(16);
        _ = screen.press(.home);
        _ = screen.step(16);
        const graph = m.layout.graph.?.area;
        const cells = m.layout.legend;
        if (w >= 48 and w < 124) {
            try t.expect(cells[0].y == cells[1].y and cells[0].y + 1 == cells[2].y and cells[2].y == cells[3].y);
        }
        for (data.names[1..]) |name| try screen.expectContains(name);
        _ = screen.press(.end);
        _ = screen.step(16);
        try t.expectEqual(graph, m.layout.graph.?.area);
        try t.expectEqual(cells, m.layout.legend);
        screen.feed("1");
        _ = screen.step(16);
        try t.expectEqual(cells, m.layout.legend);
        screen.feed("a");
        _ = screen.step(16);
    }
}

test "spectra keep temperatures and graph geometry across the full readout range" {
    const spectrum = Spectrum.init();
    const src = Axes.Source.planck(&spectrum);
    var m = try Model.init(t.allocator, src, .log, .linear);
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 57, 16, .{});
    defer screen.deinit();
    for ([_]usize{ 28, 30, 33, 37, 38, 45, 50, 56, 57, 96 }) |w| {
        try screen.resize(w, 16);
        _ = screen.step(16);
        const graph = m.layout.graph.?.area;
        for ([_]ui.input.Code{ .home, .end }) |key| {
            _ = screen.press(key);
            _ = screen.step(16);
            for (Spectrum.names[1..]) |name| try screen.expectContains(name);
            try t.expectEqual(graph, m.layout.graph.?.area);
        }
        if (w == 57) try t.expectEqual(m.layout.legend[0].y, m.layout.legend[2].y);
    }
}

test "cell and high resolution plots with different origins pick the same physical wavelength" {
    const spectrum = Spectrum.init();
    const src = Axes.Source.planck(&spectrum);
    var m = try Model.init(t.allocator, src, .log, .linear);
    defer m.deinit();
    var grid = try ui.Grid.init(t.allocator, 66, 20);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 60, .h = 14 });
    const cells = Graph.init(c, m.axes.?, 120, 56);
    const pixels = Graph.init(c, m.axes.?, 600, 294);
    const bytes = try t.allocator.alloc(u8, 600 * 294 * 3);
    defer t.allocator.free(bytes);
    const image = try ui.raster.Surface.init(600, 294, bytes);
    pixels.rgb(&m, image.canvas());
    cells.cells(&m, c, true);
    for (0..c.w) |x| {
        const point = ui.input.Mouse{ .x = x + c.ox, .y = 2, .kind = .move, .button = .none };
        const lo = cells.axes.pick(src, m.state, cells.map.pointer(point, .inside).?.x);
        const hi = pixels.axes.pick(src, m.state, pixels.map.pointer(point, .inside).?.x);
        try t.expectEqual(lo, hi);
    }
}

test "a cache allocation failure streams the same visible dots" {
    var fail = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var streamed = try Model.init(fail.allocator(), readings, .linear, .linear);
    defer streamed.deinit();
    var cached = try Model.init(t.allocator, readings, .linear, .linear);
    defer cached.deinit();
    var a = try ui.Grid.init(t.allocator, 80, 24);
    defer a.deinit();
    var b = try ui.Grid.init(t.allocator, 80, 24);
    defer b.deinit();
    for (0..2) |_| {
        streamed.draw(a.canvas(), frame);
        cached.draw(b.canvas(), frame);
        try t.expect(!streamed.paths.strokes[0].valid);
        try t.expect(cached.paths.strokes[0].valid);
        for (0..24) |y| for (0..80) |x| try t.expectEqualDeep(a.canvas().get(x, y), b.canvas().get(x, y));
    }
}

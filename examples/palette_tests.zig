const std = @import("std");
const t = std.testing;
const ui = @import("tidal");
const Model = @import("palette_model.zig");
const Value = @import("palette_value.zig");

const frame = ui.app.Frame{ .seconds = 0, .focused = true, .last = .{} };

fn init() Model {
    return Model.init(t.allocator, Value.Settings.init(Value.defaults, false), .json);
}

fn mouse(x: usize, y: usize, kind: ui.input.MouseKind) ui.input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .kind = kind, .button = .left } };
}

fn verify(m: *Model, c: ui.Canvas) !void {
    const buttons = std.enums.values(Model.Button);
    for (buttons, 0..) |b, i| {
        const box = m.layout.buttons.get(b);
        if (box.w == 0) continue;
        try t.expect(box.x >= c.ox and box.y >= c.oy and box.h > 0);
        try t.expect(box.x + box.w <= c.ox + c.w and box.y + box.h <= c.oy + c.h);
        for (buttons[i + 1 ..]) |other| {
            const both = box.intersect(m.layout.buttons.get(other));
            try t.expect(both.w == 0 or both.h == 0);
        }
    }
}

test "bounds, hit targets and exported actions for narrow and offset panes" {
    var m = init();
    defer m.deinit();
    var grid = try ui.Grid.init(t.allocator, 192, 48);
    defer grid.deinit();
    const root = grid.canvas();
    const blank = root.get(0, 0);
    var mono = frame;
    mono.mode = .mono;
    for ([_]usize{ 1, 12, 39, 40, 41, 50, 51, 54, 57, 65, 70, 74, 76, 77, 78, 84, 86, 96, 140, 182 }) |w| {
        for ([_]usize{ 1, 10, 11, 12, 13, 14, 15, 16, 18, 19, 20, 21, 22, 23, 24, 30, 40 }) |h| {
            const c = root.view(.{ .x = 3, .y = 2, .w = w, .h = h });
            m.draw(c, mono);
            try t.expectEqualDeep(blank, root.get(3, 1));
            try t.expectEqualDeep(blank, root.get(2, 2));
            try verify(&m, c);
            if (w < 40 or h < 11) {
                try t.expect(m.layout.wheel == null);
                try t.expectEqual(.ignore, m.event(.{ .key = .{ .code = .enter } }));
                try t.expectEqual(.ignore, m.event(.{ .key = .{ .code = .right } }));
                continue;
            }
            try t.expect(m.layout.wheel != null);
            try t.expect(m.layout.rail.h > 1);
            for ([_]Model.Button{ .background, .text, .accent, .hex, .format, .export_theme, .contrast, .help, .quit }) |button|
                try t.expect(m.layout.buttons.get(button).w > 0);
            for ([_]u21{ 'x', '?' }) |cp| {
                _ = m.event(.{ .key = .{ .code = .char, .cp = cp } });
                m.draw(c, mono);
                try verify(&m, c);
                try t.expectEqual(0, m.layout.buttons.get(.export_theme).w);
                try t.expect(m.layout.buttons.get(.close).w > 0);
                _ = m.event(.{ .key = .{ .code = .escape } });
            }
        }
    }
    try t.expectEqual(0, m.cache.memory.capacity);
}

test "a drag, even with a held offset and a release outside, consumes one undo" {
    var m = init();
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try t.expect(screen.step(60000) == null);
    const w = m.layout.wheel.?;
    const p = w.map.project(w.location(m.seed()));
    const x: usize = @intFromFloat(p.x);
    const y: usize = @intFromFloat(p.y);
    const saved = m.settings;
    screen.click(x, y);
    try t.expectEqualDeep(saved, m.settings);
    try t.expect(!m.history.canUndo());
    _ = screen.step(0);

    _ = screen.dispatch(mouse(x, y, .press));
    _ = screen.dispatch(mouse(x - 1, y + 1, .move));
    _ = screen.step(0);
    try t.expect(m.seed().rgb != saved.seeds[2].rgb);
    _ = screen.dispatch(mouse(x, y, .move));
    try t.expectEqualDeep(saved, m.settings);
    _ = screen.dispatch(mouse(80, 23, .release));
    try t.expect(m.seed().hue > 270 and m.seed().radius == 1);
    const result = m.settings;
    try t.expect(!m.accepted);
    screen.feed("u");
    try t.expectEqualDeep(saved, m.settings);
    try t.expect(!m.history.canUndo());
    screen.feed("U");
    try t.expectEqualDeep(result, m.settings);
    try t.expect(m.cache.light == saved.seeds[2].light);
}

test "cancel on precision change, button loss, focus, Escape or resize restores the original" {
    var m = init();
    defer m.deinit();
    var grid = try ui.Grid.init(t.allocator, 120, 40);
    defer grid.deinit();
    const canvas = grid.canvas();
    const c = canvas.view(.{ .x = 3, .y = 1, .w = 96, .h = 24 });
    for ([_]bool{ false, true }) |light| {
        for (0..6) |i| {
            m.draw(c, frame);
            const box = if (light) m.layout.rail else m.layout.wheel.?.map.area;
            const x = box.x + box.w / 2;
            const y = box.y + box.h / 2;
            _ = m.event(mouse(x, y, .press));
            m.draw(c, frame);
            try t.expect(m.seed().rgb != m.initial.seeds[2].rgb);
            switch (i) {
                0 => {
                    var ev = mouse(x, y, .release);
                    ev.mouse.pixel = .{ .x = @intCast(x * 8), .y = @intCast(y * 16), .cell_w = 8, .cell_h = 16 };
                    _ = m.event(ev);
                },
                1 => _ = m.event(.{ .mouse = .{ .x = x, .y = y, .button = .none, .kind = .move } }),
                2 => _ = m.event(.{ .focus = false }),
                3 => _ = m.event(.{ .key = .{ .code = .escape } }),
                4 => m.draw(canvas, frame),
                5 => _ = m.event(mouse(x, y, .press)),
                else => unreachable,
            }
            try t.expectEqualDeep(m.initial, m.settings);
            try t.expect(!m.history.canUndo() and m.drag == null and !m.light.dragging());
            _ = m.event(mouse(x, y, .release));
            try t.expectEqualDeep(m.initial, m.settings);
        }
    }
}

test "rail returns exactly to the seed on the original thumb, commits lightness on release" {
    var m = init();
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    const r = m.layout.rail;
    const y = r.y + ((1000 - @as(usize, m.light.value)) * (r.h - 1) + 500) / 1000;
    screen.click(r.x, y);
    try t.expectEqualDeep(m.initial, m.settings);
    _ = screen.dispatch(mouse(r.x, y, .press));
    _ = screen.dispatch(mouse(r.x, r.y + r.h, .move));
    _ = screen.step(0);
    try t.expectEqual(0, m.seed().rgb);
    try t.expect(!m.history.canUndo());
    _ = screen.dispatch(mouse(r.x, 0, .release));
    try t.expectEqual(0xffffff, m.seed().rgb);
    screen.feed("u");
    try t.expectEqualDeep(m.initial, m.settings);
    try t.expect(!m.history.canUndo());
}

test "hex replacement, interrupted paste and batched Enter never export a stale theme" {
    var m = init();
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 57, 16, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.paste("#10a");
    _ = screen.step(0);
    try t.expectEqualStrings("#10a", m.editor.value());
    try t.expect(screen.textCursor() != null);
    screen.feed("\r\r");
    try t.expect(!m.accepted and !screen.finished());
    try t.expectEqual(0x1100aa, m.seed().rgb);
    _ = screen.step(0);
    try t.expect(screen.textCursor() == null);
    screen.feed("ux");
    _ = screen.step(0);
    try t.expectEqualStrings("#FF9364", m.editor.selected());
    screen.paste("#0a0\n");
    screen.feed("\r");
    _ = screen.step(0);
    try t.expect(m.editor.rejected and m.invalid and m.dialog == .hex);
    _ = screen.dispatch(.paste_begin);
    _ = screen.dispatch(.{ .paste_byte = '0' });
    m.pasteRecovery(true);
    m.pasteRecovery(false);
    _ = screen.dispatch(.paste_end);
    _ = screen.press(.enter);
    try t.expect(m.dialog == .hex);
    try t.expectEqualDeep(m.initial, m.settings);
    _ = screen.press(.escape);
    _ = screen.step(0);
    try t.expectEqual(.quit, screen.press(.enter));
    try t.expect(m.accepted);
}

test "non-exportable base has an explicit reversible recovery and preserves preferred ink" {
    var m = Model.init(t.allocator, Value.Settings.init(.{ 0x888888, 0x777777, 0x888888 }, true), .css);
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 40, 11, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try t.expect(m.theme == null and m.layout.buttons.get(.export_theme).w == 0);
    try t.expectEqual(.ignore, screen.press(.enter));
    const repair = m.layout.buttons.get(.repair);
    screen.click(repair.x, repair.y);
    _ = screen.step(0);
    const result = m.theme.?;
    try t.expect(Value.worst(result, .rgb) >= 7 and Value.worst(result, .indexed) >= 7);
    try t.expectEqualDeep(m.initial.seeds[1..3].*, m.settings.seeds[1..3].*);
    screen.feed("u");
    try t.expectEqualDeep(m.initial, m.settings);
    screen.feed("U");
    try t.expectEqualDeep(result, m.theme.?);
}

test "headless preview stays usable when both image buffers are unavailable" {
    var space: [0]u8 = .{};
    var pool = std.heap.FixedBufferAllocator.init(&space);
    var m = Model.init(pool.allocator(), Value.Settings.init(Value.defaults, false), .ts);
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try t.expect(m.layout.wheel.?.mono and m.wire_only);
    _ = screen.dispatch(mouse(18, 10, .press));
    _ = screen.step(0);
    _ = screen.dispatch(mouse(21, 12, .release));
    try t.expect(m.history.canUndo());
    try t.expectEqual(.quit, screen.press(.enter));
    try t.expect(m.accepted);
}

test "moving away and back from a saturated blue never clips the original seed" {
    for ([_]u32{ 0x0000ff, 0x0000df, 0x0000ab, 0x000066, 0x0000aa, 0x0102ff }) |rgb| {
        var m = Model.init(t.allocator, Value.Settings.init(.{ 0xffffff, 0, rgb }, false), .json);
        defer m.deinit();
        var screen = try ui.testing.init(t.allocator, &m, 72, 20, .{});
        defer screen.deinit();
        _ = screen.step(0);
        for ([_][]const u8{ "\x1b[C\x1b[D", "+-", "\x1b[B\x1b[A" }) |pair| {
            screen.feed(pair);
            try t.expectEqual(rgb, m.seed().rgb);
        }
    }
}

test "a half-cell tie on the vertical rail uses exactly the same row for drawing and hit testing" {
    var m = Model.init(t.allocator, Value.Settings.init(.{ 0, 0xffffff, 0xe6e6e6 }, false), .json);
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 96, 26, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    const r = m.layout.rail;
    try t.expectEqual(925, m.light.value);
    const y = r.y + 1;
    try t.expectEqual('▸', screen.renderer.canvas().get(r.x, y).cp);
    screen.click(r.x, y);
    try t.expectEqualDeep(m.initial, m.settings);
    try t.expect(!m.history.canUndo());
}

test "modified release ends a hex selection, focus loss disarms stale commands" {
    var m = init();
    defer m.deinit();
    var screen = try ui.testing.init(t.allocator, &m, 96, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x1b[O\x1b[C\rx");
    _ = screen.step(0);
    try t.expect(!screen.finished() and m.dialog == .none);
    try t.expectEqualDeep(m.initial, m.settings);
    screen.feed("\x1b[I");
    _ = screen.step(0);
    screen.feed("x");
    _ = screen.step(0);
    _ = screen.dispatch(mouse(36, 10, .press));
    try t.expect(m.editor.dragging());
    var release = mouse(36, 10, .release);
    release.mouse.mods.ctrl = true;
    _ = screen.dispatch(release);
    try t.expect(!m.editor.dragging());
    _ = screen.step(0);
    const apply = m.layout.buttons.get(.apply);
    screen.click(apply.x, apply.y);
    try t.expect(m.dialog == .none);
    _ = screen.step(0);
    const box = m.layout.buttons.get(.export_theme);
    _ = screen.dispatch(mouse(box.x, box.y, .press));
    _ = screen.step(0);
    _ = screen.dispatch(mouse(1, 2, .move));
    _ = screen.dispatch(mouse(box.x, box.y, .release));
    try t.expect(!m.accepted);
    _ = screen.step(0);
    _ = screen.dispatch(mouse(box.x, box.y, .press));
    try screen.resize(92, 23);
    _ = screen.step(0);
    _ = screen.dispatch(mouse(box.x, box.y, .release));
    try t.expect(!m.accepted);
}

const std = @import("std");
const t = std.testing;
const Grid = @import("data_grid.zig");
const Rect = @import("core.zig").Rect;
const input = @import("input.zig");

fn key(g: *Grid, code: input.Code, mods: input.Mods) Grid.Result {
    return g.handle(.{ .key = .{ .code = code, .mods = mods } });
}

fn mouse(g: *Grid, kind: input.MouseKind, x: usize, y: usize) Grid.Result {
    return g.handle(.{ .mouse = .{ .kind = kind, .button = if (kind == .release) .none else .left, .x = x, .y = y } });
}

fn publish(g: *Grid, r: Rect) !Grid.Frame {
    const frame = g.begin(r);
    try t.expect(g.commit(frame.ticket));
    return frame;
}

test "grid stationary release after revealing a clipped column keeps the pressed cell" {
    var g = try Grid.init(2, &.{ 4, 8, 2 }, 0);
    const r = Rect{ .x = 3, .y = 1, .w = 10, .h = 3 };
    const frame = try publish(&g, r);
    const x = r.x + r.w - 1;
    const y = frame.body.y;
    try t.expectEqual(1, frame.at(x).?);
    try t.expect(mouse(&g, .press, x, y) == .changed);
    const shifted = try publish(&g, r);
    try t.expectEqual(2, shifted.at(x).?);
    _ = mouse(&g, .release, x, y);
    try t.expectEqual(Grid.Cell{ .column = 1 }, g.selected().?);
    try t.expect(!g.dragging());
    try t.expect(!g.selection().contains(0, 2));

    // Motion along just one axis must not move the other after a reveal.
    try t.expect(g.select(.{}, false));
    _ = try publish(&g, r);
    _ = mouse(&g, .press, x, y);
    _ = try publish(&g, r);
    _ = mouse(&g, .move, x, y + 1);
    _ = mouse(&g, .release, x, y + 1);
    try t.expectEqual(Grid.Cell{ .row = 1, .column = 1 }, g.cursor);
}

test "grid stationary thumb release preserves exact scroll position even on a million records" {
    var g = try Grid.init(1_000_000, &.{4}, 0);
    const r = Rect{ .w = 10, .h = 6 };
    try t.expect(g.select(.{ .row = 123_456 }, false));
    const f = try publish(&g, r);
    _ = mouse(&g, .press, f.thumb.x, f.thumb.y);
    _ = try publish(&g, r);
    _ = mouse(&g, .release, f.thumb.x, f.thumb.y);
    try t.expectEqual(123_456, g.selected().?.row);
    try t.expectEqual(f.first, (try publish(&g, r)).first);
    const tiny = try publish(&g, .{ .w = 3, .h = 1 });
    _ = mouse(&g, .press, tiny.thumb.x, tiny.thumb.y);
    _ = mouse(&g, .release, tiny.thumb.x, 200);
    try t.expectEqual(123_456, g.cursor.row);
}

test "grid layout keeps every active column reachable and all hits inside tiny viewports" {
    const widths = [_]u32{ 2, 4, 1, 7, 3 };
    var g = try Grid.init(1, &widths, 0);
    var random = std.Random.DefaultPrng.init(0x1ebafa);
    const r = random.random();
    for (0..1200) |i| {
        const rows = ([_]usize{ 0, 1, 4, Grid.max_rows })[i % 4];
        const area = Rect{ .x = 11, .y = 8, .w = r.uintAtMost(usize, 25), .h = r.uintAtMost(usize, 6) };
        const col = i % widths.len;
        try t.expect(g.setRows(rows) and g.freeze(r.uintAtMost(usize, widths.len)));
        if (rows != 0) {
            try t.expect(g.select(.{ .row = if (r.boolean()) rows - 1 else 0, .column = col }, false));
        } else {
            _ = key(&g, .left, .{ .ctrl = true });
            for (0..col) |_| _ = key(&g, .right, .{});
        }
        const f = try publish(&g, area);
        if (area.w == 0 or area.h == 0) {
            try t.expect(f.spans.len == 0 and f.first == f.end and f.header.h == 0 and f.body.h == 0 and f.track.h == 0);
            continue;
        }
        const header: usize = @intFromBool(rows == 0 or area.h > 1);
        const height = area.h - header;
        const track: usize = @intFromBool(rows > height and area.w >= 3);
        try t.expectEqual(header, f.header.h);
        try t.expectEqual(area.y + header, f.body.y);
        try t.expectEqual(height, f.body.h);
        try t.expectEqual(area.w - track, f.body.w);
        try t.expectEqual(@min(rows, height), f.end - f.first);
        try t.expect(f.end <= rows and f.cell(f.end, col) == null);
        if (track != 0) {
            try t.expectEqual(f.body.x + f.body.w, f.track.x);
            try t.expect(f.at(f.track.x) == null and f.thumb.h != 0);
            try t.expectEqual(f.thumb, f.track.intersect(f.thumb));
        } else try t.expect(f.track.h == 0 and f.thumb.h == 0);
        try t.expect(f.frozen <= g.frozen);
        if (f.body.w >= 21) try t.expectEqual(g.frozen, f.frozen);
        const active = f.column(col).?;
        try t.expectEqual(@min(widths[col], f.body.w), active.width);
        if (rows != 0) try t.expect(f.cell(g.cursor.row, col) != null);
        try t.expectEqual(header > 0, f.cell(null, col) != null);
        var x = area.x;
        for (f.spans, 0..) |span, j| {
            if (j < f.frozen) {
                try t.expectEqual(j, span.column);
                try t.expectEqual(widths[j], span.width);
            } else if (j > f.frozen) try t.expectEqual(f.spans[j - 1].column + 1, span.column);
            try t.expectEqual(x, span.x);
            try t.expectEqual(span, f.column(span.column).?);
            try t.expect(span.width > 0 and span.width <= widths[span.column]);
            for (0..span.width) |offset| try t.expectEqual(span.column, f.at(x + offset).?);
            x += span.width;
            if (span.separator) |separator| {
                try t.expect(separator == x and f.at(x) == null);
                x += 1;
            }
            try t.expect(x <= area.x + f.body.w);
        }
    }
}

test "grid navigation, half-open rectangle, sorting empty headers and bounded dimensions" {
    try t.expectError(error.InvalidDimensions, Grid.init(1, &.{}, 0));
    try t.expectError(error.InvalidDimensions, Grid.init(1, &.{0}, 0));
    try t.expectError(error.InvalidDimensions, Grid.init(1, &.{8193}, 0));
    try t.expectError(error.InvalidDimensions, Grid.init(1, &.{1}, 2));
    try t.expectError(error.InvalidDimensions, Grid.init(1, &([_]u32{1} ** 257), 0));
    var g = try Grid.init(Grid.max_rows, &([_]u32{8192} ** 256), 256);
    try t.expect(!g.setWidth(256, 1) and !g.setWidth(0, 8193) and !g.freeze(257));
    try t.expect(g.width(256) == null and !g.setSort(.{ .column = 256 }));
    try t.expect(key(&g, .end, .{ .ctrl = true }) == .changed);
    const last = Grid.Cell{ .row = Grid.max_rows - 1, .column = 255 };
    try t.expectEqual(last, key(&g, .enter, .{}).activate);
    const f = try publish(&g, .{ .x = 8191, .y = 8191, .w = 100, .h = 100 });
    try t.expectEqual(1, f.body.w);
    try t.expectEqual(1, f.body.h);
    try t.expectEqual(Grid.max_rows, f.end);
    try t.expectEqual(255, f.at(8191).?);
    try t.expect(key(&g, .page_down, .{}) == .handled);
    try t.expect(key(&g, .home, .{ .shift = true, .ctrl = true }) == .changed);
    try t.expectEqual(Grid.Selection{ .row_end = Grid.max_rows, .column_end = 256 }, g.selection());
    try t.expect(!g.select(.{ .row = Grid.max_rows }, false) and !g.select(.{ .column = 256 }, false));
    try t.expect(g.selection().contains(last.row, last.column));
    try t.expect(key(&g, .escape, .{}) == .changed and key(&g, .escape, .{}) == .ignored);
    try t.expect(key(&g, .right, .{ .ctrl = true }) == .changed);
    try t.expect(g.setRows(0) and g.selected() == null);
    try t.expectEqual(Grid.Selection{}, g.selection());
    try t.expect(key(&g, .enter, .{}) == .ignored);
    try t.expect(key(&g, .left, .{}) == .changed);
    const sort = input.Event{ .key = .{ .code = .char, .cp = 's' } };
    try t.expectEqual(Grid.Sort{ .column = 254 }, g.handle(sort).sort);
    try t.expect(g.sort == null and g.setSort(.{ .column = 254 }));
    try t.expectEqual(Grid.Sort{ .column = 254, .descending = true }, g.handle(sort).sort);
    try t.expect(!g.sort.?.descending and g.setSort(null));
    try t.expect(key(&g, .tab, .{}) == .ignored);
    try t.expect(key(&g, .right, .{ .alt = true }) == .handled);
    try t.expectEqual(8191, key(&g, .left, .{ .alt = true }).resized.width);
}

test "grid tickets publish once, stale hits stop activation, pure keyboard batches stay live" {
    var g = try Grid.init(30, &.{ 4, 5 }, 0);
    const area = Rect{ .x = 1, .y = 2, .w = 14, .h = 4 };
    const f = try publish(&g, area);
    try t.expect(!g.commit(f.ticket) and g.pendingFrame(f.ticket) == null);
    try t.expect(g.setRows(30));
    try t.expect(key(&g, .end, .{}) == .changed);
    try t.expectEqual(29, key(&g, .enter, .{}).activate.row);
    try t.expect(mouse(&g, .press, f.body.x, f.body.y) == .ignored);
    try t.expect(key(&g, .enter, .{}) == .ignored);
    const abandoned = g.begin(area);
    const pending = g.begin(area);
    try t.expect(!g.commit(abandoned.ticket) and g.pendingFrame(pending.ticket) != null);
    _ = key(&g, .up, .{});
    try t.expect(!g.commit(pending.ticket));
    try t.expect(key(&g, .enter, .{}) == .ignored);
    const next = try publish(&g, area);
    try t.expectEqual(28, key(&g, .enter, .{}).activate.row);
    // Navigation changes the next view but the pointer targets the old rows.
    _ = key(&g, .home, .{});
    _ = mouse(&g, .press, next.body.x, next.body.y);
    _ = mouse(&g, .release, next.body.x, next.body.y);
    try t.expectEqual(next.first, key(&g, .enter, .{}).activate.row);
    for (0..5) |i| {
        const ticket = g.begin(area).ticket;
        try t.expect(switch (i) {
            0 => g.setRows(30),
            1 => g.select(.{}, false),
            2 => g.setSort(null),
            3 => g.freeze(1),
            else => g.setWidth(1, 3),
        });
        try t.expect(!g.commit(ticket));
    }
}

test "grid header separates host sort requests from resize preview, rollback and commit" {
    var g = try Grid.init(20, &.{ 5, 6 }, 0);
    const area = Rect{ .x = 4, .y = 2, .w = 20, .h = 4 };
    var f = try publish(&g, area);
    const heading = f.cell(null, 1).?;
    const request = mouse(&g, .press, heading.x, heading.y).sort;
    try t.expectEqual(Grid.Sort{ .column = 1 }, request);
    try t.expect(g.sort == null and g.setSort(request));
    f = try publish(&g, area);
    try t.expect(mouse(&g, .press, heading.x, heading.y).sort.descending);
    const edge = f.spans[0].separator.?;
    for ([_]input.Event{
        .{ .key = .{ .code = .escape } },
        .{ .focus = false },
        .paste_begin,
        .{ .mouse = .{ .kind = .move, .button = .none, .x = 0, .y = 0 } },
        .{ .mouse = .{ .kind = .press, .button = .left, .x = edge, .y = heading.y } },
    }) |cancel| {
        _ = try publish(&g, area);
        try t.expect(mouse(&g, .press, edge, heading.y) == .changed and g.dragging());
        _ = mouse(&g, .move, edge + 2, heading.y);
        try t.expectEqual(7, g.width(0).?);
        _ = try publish(&g, area);
        try t.expect(g.handle(cancel) == .changed and !g.dragging());
        try t.expectEqual(5, g.width(0).?);
        try t.expect(mouse(&g, .release, 0, 0) == .ignored);
    }
    _ = try publish(&g, area);
    _ = mouse(&g, .press, edge, heading.y);
    _ = mouse(&g, .move, edge + 2, heading.y);
    const ticket = g.begin(area).ticket;
    _ = key(&g, .tab, .{});
    try t.expect(!g.dragging() and !g.commit(ticket) and g.width(0) == 5);
    _ = try publish(&g, area);
    _ = mouse(&g, .press, edge, heading.y);
    _ = mouse(&g, .move, 0, 0);
    try t.expectEqual(1, g.width(0).?);
    _ = try publish(&g, .{ .w = 10, .h = 3 });
    try t.expect(!g.dragging() and g.width(0) == 5);
    _ = try publish(&g, area);
    _ = mouse(&g, .press, edge, heading.y);
    const effect = mouse(&g, .release, std.math.maxInt(usize), 0).resized;
    try t.expect(effect.column == 0 and effect.width == 8192 and !g.dragging());
}

test "grid buttonless motion rolls back cells and scrollbar even during a pending paint" {
    const area = Rect{ .x = 2, .y = 3, .w = 18, .h = 7 };
    const hover = input.Event{ .mouse = .{ .kind = .move, .button = .none, .x = 0, .y = 0 } };
    var g = try Grid.init(100, &.{ 4, 4, 4 }, 1);
    try t.expect(g.select(.{ .row = 38 }, false));
    try t.expect(g.select(.{ .row = 41, .column = 1 }, true));
    for ([_]bool{ false, true }) |thumb| {
        const f = try publish(&g, area);
        const start = if (thumb) f.thumb else f.body;
        const cursor = g.cursor;
        const anchor = g.anchor;
        const scroll = g.scroll;
        try t.expect(mouse(&g, .press, start.x, start.y) == .changed);
        _ = mouse(&g, .move, 15, 1000);
        const ticket = g.begin(area).ticket;
        if (!thumb) try t.expect(g.commit(ticket));
        try t.expect(g.dragging() and g.cursor.row != cursor.row);
        try t.expect(g.handle(hover) == .changed);
        try t.expect(!g.dragging() and !g.commit(ticket));
        try t.expect(g.handle(hover) == .ignored);
        try t.expect(mouse(&g, .release, 15, 1000) == .ignored);
        try t.expectEqual(cursor, g.cursor);
        try t.expectEqual(anchor, g.anchor);
        try t.expectEqual(scroll, g.scroll);
    }
}

test "grid track paging, thumb endpoints and captured range selection" {
    var g = try Grid.init(Grid.max_rows, &.{ 4, 4, 4 }, 1);
    const area = Rect{ .x = 2, .y = 3, .w = 18, .h = 7 };
    var f = try publish(&g, area);
    const x = f.track.x;
    try t.expect(mouse(&g, .press, x, f.track.y + 5) == .changed);
    try t.expectEqual(6, g.cursor.row);
    f = try publish(&g, area);
    _ = mouse(&g, .press, x, f.thumb.y);
    _ = mouse(&g, .move, x, 1000);
    f = try publish(&g, area);
    try t.expectEqual(Grid.max_rows, f.end);
    try t.expectEqual(Grid.max_rows - 1, g.cursor.row);
    _ = mouse(&g, .release, x, 0);
    try t.expect(!g.dragging() and g.cursor.row < f.body.h);
    f = try publish(&g, area);
    const a = f.cell(1, 0).?;
    const b = f.cell(4, 2).?;
    _ = mouse(&g, .press, a.x, a.y);
    _ = mouse(&g, .move, b.x, b.y);
    _ = mouse(&g, .release, b.x, b.y);
    try t.expectEqual(Grid.Selection{ .row_start = 1, .row_end = 5, .column_end = 3 }, g.selection());
    _ = g.handle(.{ .mouse = .{ .x = b.x, .y = f.body.y, .kind = .press, .button = .left, .mods = .{ .shift = true } } });
    try t.expectEqual(Grid.Selection{ .row_end = 2, .column_end = 3 }, g.selection());
    _ = key(&g, .escape, .{});
    try t.expectEqual(Grid.Selection{ .row_start = 1, .row_end = 5, .column_end = 3 }, g.selection());
    _ = g.handle(.{ .mouse = .{ .x = a.x, .y = a.y, .kind = .press, .button = .wheel_down } });
    _ = g.handle(.{ .mouse = .{ .x = a.x, .y = a.y, .kind = .press, .button = .wheel_left } });
    try t.expectEqual(Grid.Cell{ .row = 7, .column = 1 }, g.cursor);
}

test "grid painter requests only visible cells and uses source alignment across a frozen gap" {
    const Provider = struct {
        calls: usize = 0,
        ordered: bool = true,
        fn label(self: *@This(), row: ?usize, column: usize) []const u8 {
            // Two visible columns. The first two requests are for headings.
            const expected: ?usize = if (self.calls < 2) null else (Grid.max_rows - 4) + self.calls / 2;
            if (column != self.calls % 2 * 2 or row != expected) self.ordered = false;
            self.calls += 1;
            return if (column == 0) "海" else "X";
        }
    };
    var grid = try @import("core.zig").Grid.init(t.allocator, 16, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 10, .h = 4 });
    var g = try Grid.init(Grid.max_rows, &.{ 2, 7, 4 }, 1);
    try t.expect(g.setSort(.{ .column = 2, .descending = true }));
    try t.expect(g.select(.{ .row = Grid.max_rows - 1, .column = 2 }, true));
    for ([_]bool{ true, false }) |focus| {
        var source = Provider{};
        const f = g.draw(c, .{ .focused = focus, .alignments = &.{ .left, .left, .right } }, &source, Provider.label);
        try t.expect(f.frozen == 1 and f.column(1) == null and source.calls == 8 and source.ordered);
        try t.expectEqual('↓', c.get(6, 0).cp);
        try t.expectEqual('X', c.get(6, 3).cp);
        try t.expectEqual(focus, c.get(6, 3).style.attrs.reverse);
        try t.expect(c.get(0, 1).style.attrs.underline);
        try t.expectEqual(' ', grid.canvas().get(1, 1).cp);
    }
}

test "grid clipped redraw preserves capture but release during an abandoned paint rolls back" {
    const max = std.math.maxInt(usize);
    const area = Rect{ .x = 8170, .y = 8188, .w = max, .h = max };
    var g = try Grid.init(Grid.max_rows, &.{ 3, 5, 4 }, 1);
    const f = try publish(&g, area);
    try t.expectEqual(Rect{ .x = 8170, .y = 8188, .w = 22, .h = 4 }, f.bounds);
    try t.expect(mouse(&g, .press, max, max) == .ignored);
    const x = f.spans[0].separator.?;
    _ = mouse(&g, .press, x, area.y);
    _ = mouse(&g, .move, x + 2, area.y);
    _ = try publish(&g, area);
    try t.expect(g.dragging() and g.width(0) == 5);
    const ticket = g.begin(f.bounds).ticket;
    try t.expect(mouse(&g, .release, max, max) == .changed);
    try t.expect(!g.dragging() and !g.commit(ticket) and g.width(0) == 3);
    try t.expect(key(&g, .enter, .{}) == .ignored);
    _ = try publish(&g, area);
    try t.expect(mouse(&g, .move, max, max) == .ignored);
    try t.expect(key(&g, .enter, .{}) == .activate);
}

test "grid append preserves range, sorting and old hits until paint" {
    var g = try Grid.init(0, &.{ 4, 6 }, 1);
    const area = Rect{ .x = 2, .y = 1, .w = 15, .h = 6 };
    const empty = try publish(&g, area);
    try t.expect(g.appendRows(3));
    try t.expectEqual(Grid.Cell{}, g.selected().?);
    try t.expect(mouse(&g, .press, empty.body.x, empty.body.y + 1) == .ignored);
    try t.expect(g.setSort(.{ .column = 1 }));
    try t.expect(g.select(.{ .row = 2, .column = 1 }, true));
    const before = g.selection();
    const f = try publish(&g, area);
    try t.expect(g.appendRows(2));
    try t.expectEqual(before, g.selection());
    try t.expectEqual(1, g.sort.?.column);
    try t.expect(mouse(&g, .press, f.body.x, f.body.y + 4) == .ignored);
    try t.expect(mouse(&g, .press, f.body.x, f.body.y + 1) == .changed);
    try t.expect(g.appendRows(1)); // scrollbar appears on redraw
    const grown = try publish(&g, area);
    try t.expect(grown.track.w == 1 and g.dragging());
    _ = mouse(&g, .release, f.body.x, f.body.y + 4);
    try t.expectEqual(1, g.selection().row_start);
    try t.expectEqual(5, g.selection().row_end);
    try t.expect(g.setRows(g.rows));
    try t.expectEqual(4, g.selection().row_start); // replacement still resets the anchor
}

test "grid append validates count and invalidates only changed paint tickets" {
    var g = try Grid.init(Grid.max_rows - 1, &.{5}, 0);
    const area = Rect{ .w = 8, .h = 4 };
    var ticket = g.begin(area).ticket;
    try t.expect(!g.appendRows(2) and !g.appendRows(std.math.maxInt(usize)));
    try t.expectEqual(Grid.max_rows - 1, g.rows);
    try t.expect(g.appendRows(0) and !g.cancelDrag() and g.commit(ticket));
    ticket = g.begin(area).ticket;
    try t.expect(g.appendRows(1) and !g.commit(ticket));
    try t.expectEqual(Grid.max_rows, g.rows);
    try t.expect(!g.appendRows(1));
}

test "grid append keeps drag previews and cancellation restores original state" {
    var g = try Grid.init(12, &.{ 5, 5 }, 0);
    const area = Rect{ .w = 18, .h = 7 };
    const frame = try publish(&g, area);
    const x = frame.spans[0].separator.?;
    _ = mouse(&g, .press, x, 0);
    _ = mouse(&g, .move, x + 2, 0);
    try t.expect(g.appendRows(1));
    try t.expect(g.dragging() and g.width(0) == 7);
    const pending = g.begin(area);
    try t.expect(g.cancelDrag() and !g.commit(pending.ticket));
    try t.expect(!g.cancelDrag() and g.width(0) == 5 and g.rows == 13);
    _ = try publish(&g, area);
    _ = mouse(&g, .press, x, 0);
    try t.expect(g.appendRows(1));
    _ = try publish(&g, area);
    try t.expectEqual(9, mouse(&g, .release, x + 4, 0).resized.width);
}

test "grid thumb uses the painted count and adapts when appending shrinks it" {
    var g = try Grid.init(12, &.{5}, 0);
    const area = Rect{ .w = 8, .h = 7 };
    const f = try publish(&g, area);
    try t.expectEqual(3, f.thumb.h);
    _ = mouse(&g, .press, f.thumb.x, f.thumb.y + 2);
    try t.expect(g.appendRows(88));
    _ = mouse(&g, .move, f.thumb.x, f.track.y + 5);
    try t.expectEqual(6, g.cursor.row); // original last top row
    const changed = try publish(&g, area);
    try t.expect(changed.thumb.h == 1 and g.dragging());
    _ = mouse(&g, .move, f.thumb.x, f.track.y + 4);
    _ = mouse(&g, .release, f.thumb.x, f.track.y + 5);
    try t.expectEqual(94, g.cursor.row);
    try t.expect(!g.dragging());
}

test "Enter waits for a visible commit after a failed or hidden frame" {
    var g = try Grid.init(40, &.{ 3, 5, 6 }, 1);
    const area = Rect{ .x = 7, .y = 8, .w = 10, .h = 4 };
    try t.expect(g.cursorBounds() == null);
    try t.expect(key(&g, .enter, .{}) == .activate); // A keyboard-only controller.
    const first = try publish(&g, area);
    try t.expectEqual(first.cell(0, 0), g.cursorBounds());
    try t.expect(g.setRows(40));
    try t.expect(g.cursorBounds() == null and key(&g, .enter, .{}) == .ignored);
    try t.expect(key(&g, .up, .{}) == .handled);
    try t.expect(key(&g, .enter, .{}) == .ignored);
    try t.expect(key(&g, .down, .{}) == .changed);
    try t.expectEqual(1, key(&g, .enter, .{}).activate.row);
    try t.expect(g.cursorBounds() == null);

    const abandoned = g.begin(area);
    try t.expect(g.cursorBounds() == null and key(&g, .enter, .{}) == .ignored);
    try t.expect(key(&g, .down, .{}) == .changed);
    try t.expect(!g.commit(abandoned.ticket));
    try t.expect(key(&g, .enter, .{}) == .ignored);
    try t.expect(g.setRows(40));
    try t.expect(key(&g, .home, .{}) == .changed);
    try t.expect(key(&g, .enter, .{}) == .ignored);
    for ([_]Rect{ .{ .w = 0, .h = 7 }, .{ .w = 80, .h = 0 }, .{ .x = 8192, .w = 3, .h = 3 } }) |hidden| {
        _ = try publish(&g, hidden);
        try t.expect(g.cursorBounds() == null and key(&g, .enter, .{}) == .ignored);
        _ = key(&g, .down, .{});
        try t.expect(key(&g, .enter, .{}) == .ignored);
    }
    const recovered = try publish(&g, area);
    try t.expectEqual(recovered.cell(3, 0), g.cursorBounds());
    try t.expectEqual(3, key(&g, .enter, .{}).activate.row);
}

test "a visible cursor follows navigation through frozen and clipped columns without another layout" {
    var g = try Grid.init(120, &.{ 3, 5, 6, 4 }, 1);
    const area = Rect{ .x = 7, .y = 8, .w = 11, .h = 4 };
    const frame = try publish(&g, area);
    try t.expectEqual(@as(usize, 1), frame.frozen);
    const original = g.cursorBounds().?;
    try t.expectEqual(Rect{ .x = 7, .y = 9, .w = 3, .h = 1 }, original);
    try t.expect(g.appendRows(4));
    try t.expectEqual(original, g.cursorBounds().?);
    _ = key(&g, .right, .{});
    _ = key(&g, .down, .{});
    try t.expectEqual(frame.cell(1, 1).?, g.cursorBounds().?);
    _ = key(&g, .right, .{ .ctrl = true });
    try t.expect(g.cursorBounds() == null);
    try t.expectEqual(Grid.Cell{ .row = 1, .column = 3 }, key(&g, .enter, .{}).activate);
    const scrolled = try publish(&g, area);
    try t.expectEqual(scrolled.cell(1, 3).?, g.cursorBounds().?);
    try t.expect(g.select(.{ .row = 1, .column = 0 }, true));
    try t.expectEqual(scrolled.cell(1, 0).?, g.cursorBounds().?);
    try t.expect(g.select(.{ .row = 123, .column = 0 }, true));
    try t.expect(g.cursorBounds() == null);
    const last = try publish(&g, area);
    try t.expectEqual(last.cell(123, 0).?, g.cursorBounds().?);
    try t.expect(g.setWidth(0, 2) and g.cursorBounds() == null);
    _ = try publish(&g, area);
    try t.expect(g.setRows(0));
    _ = try publish(&g, area);
    try t.expect(g.cursorBounds() == null and key(&g, .enter, .{}) == .ignored);
}

test "grid invalidation retires stale cells, selection drags and paint tickets" {
    var g = try Grid.init(10, &.{ 4, 8 }, 0);
    const area = Rect{ .w = 24, .h = 6 };
    try t.expect(key(&g, .enter, .{}) == .activate);
    const frame = try publish(&g, area);
    try t.expect(mouse(&g, .press, 1, frame.body.y + 2) == .changed);
    try t.expect(g.dragging() and g.cursor.row == 2);
    g.invalidateView();
    try t.expect(!g.dragging() and g.cursor.row == 0);
    try t.expect(g.cursorBounds() == null);
    try t.expect(mouse(&g, .release, 1, frame.body.y + 2) == .ignored);
    try t.expect(key(&g, .down, .{}) == .changed);
    try t.expect(key(&g, .enter, .{}) == .ignored);
    const ticket = g.begin(area).ticket;
    g.invalidateView();
    try t.expect(!g.commit(ticket));
    _ = try publish(&g, area);
    try t.expectEqual(1, key(&g, .enter, .{}).activate.row);
}

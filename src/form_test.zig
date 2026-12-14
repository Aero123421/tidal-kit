const std = @import("std");
const t = std.testing;
const core = @import("core.zig");
const form = @import("form.zig");
const Row = form.Row;

test "aligned form switches only below the whole label and minimum input" {
    const row = Row{ .label = "名前", .message = "検証中", .status = .pending, .min_input = 8 };
    try t.expectEqual(2, row.height(15));
    const wide = row.layout(15, 2);
    try t.expect(!wide.stacked and !wide.label_clipped and !wide.message_clipped);
    try t.expect(wide.input.x == 7 and wide.input.w == 8 and wide.marker.x == 5);
    const narrow = row.layout(14, 3);
    try t.expect(narrow.stacked and !narrow.label_clipped and !narrow.message_clipped);
    try t.expect(narrow.input.w == 14 and narrow.input.y == 1 and narrow.message.y == 2);
    const short = row.layout(14, 2);
    try t.expect(short.message.y == 0 and short.message.x == 8 and short.message.w == 6);
    try t.expect(short.height == 3 and !short.message_clipped);
    const tiny = row.layout(14, 1);
    try t.expect(tiny.label_clipped and tiny.message_clipped and tiny.input.w == 8);
}

test "layout stays in bounds and leaves a nested control and its IME anchor alone" {
    var grid = try core.Grid.init(t.allocator, 38, 7);
    defer grid.deinit();
    const screen = grid.canvas();
    const uni = @import("unicode.zig");
    const limit = std.math.maxInt(usize);
    const labels = [_][]const u8{ "", "URL", "既存のプロジェクト", "👩‍💻", "e\u{301}", "شماره" };
    var rng = std.Random.DefaultPrng.init(0x5be4bc);
    const rand = rng.random();
    for (0..6_000) |_| {
        const w = rand.uintAtMost(usize, 34);
        const h = rand.uintAtMost(usize, 5);
        const group = [_]usize{ 0, 1, 4, 12, 20, limit };
        const row = Row{
            .label = labels[rand.uintLessThan(usize, labels.len)],
            .message = labels[rand.uintLessThan(usize, labels.len)],
            .min_input = group[rand.uintLessThan(usize, group.len)],
            .label_width = group[rand.uintLessThan(usize, group.len)],
            .status = @enumFromInt(rand.int(u2)),
            .reserve_message = rand.boolean(),
        };
        const r = row.layout(w, h);
        try t.expectEqual(row.height(w), r.height);
        try t.expect(r.height == 0 or r.height <= 3);
        try t.expectEqual(uni.width(row.label) > r.label.w, r.label_clipped);
        try t.expectEqual(uni.width(row.message) > r.message.w, r.message_clipped);
        const parts = [_]core.Rect{ r.label, r.input, r.message, r.marker };
        for (parts, 0..) |a, i| {
            try t.expect(a.x + a.w <= w and a.y + a.h <= h);
            for (parts[i + 1 ..]) |b| {
                const overlap = a.intersect(b);
                try t.expect(overlap.h == 0 or overlap.w == 0);
            }
        }
        if (w == 0 or h == 0) {
            try t.expect(r.input.w == 0 and !r.stacked);
            continue;
        }
        try t.expect(r.input.w >= 1 and r.input.h == 1 and r.input.y == @intFromBool(r.stacked));
        if (row.status != .normal and w >= 3) try t.expect(r.marker.w == 1);
        screen.clear(.{ .bg = 0xfe938d });
        const c = screen.view(.{ .x = 2, .y = 1, .w = w, .h = h });
        const edit = c.view(r.input);
        edit.put(edit.w - 1, 0, 'X', .{});
        edit.setTextCursor(edit.w - 1, 0);
        const before = grid.text_cursor;
        try t.expectEqualDeep(r, row.draw(c, .{}));
        try t.expectEqualDeep(before, grid.text_cursor);
        try t.expect(edit.get(edit.w - 1, 0).cp == 'X');
        for (0..edit.w - 1) |x| try t.expect(edit.get(x, 0).style.bg == 0xfe938d);
        for (0..grid.h) |y| {
            try t.expect(screen.get(c.ox - 1, y).style.bg == 0xfe938d);
            try t.expect(screen.get(c.ox + w, y).style.bg == 0xfe938d);
        }
        if (r.marker.w != 0) {
            const marker = c.get(r.marker.x, r.marker.y);
            try t.expect(marker.cp == row.status.glyph().? and marker.style.attrs.bold);
            try t.expectEqual(row.status == .invalid, marker.style.attrs.reverse);
        }
    }
}

test "reserved message never moves the input as validation completes" {
    for (0..32) |w| for (0..5) |h| {
        var row = Row{ .label = "Path", .min_input = 8, .reserve_message = true };
        const base = row.layout(w, h);
        for ([_]form.Status{ .pending, .invalid, .valid, .normal }) |status| {
            row.status = status;
            row.message = if (status == .normal) "" else "Type a longer path";
            const next = row.layout(w, h);
            try t.expectEqual(base.input, next.input);
            try t.expectEqual(base.label, next.label);
            try t.expectEqual(base.height, next.height);
        }
    };
}

test "a labelled field keeps its own geometry, caret and identity through scrolling" {
    const view = @import("view.zig");
    const V = view.UI(enum { first, name, last });
    var g = try core.Grid.init(t.allocator, 36, 10);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 3, .y = 2, .w = 15, .h = 3 });
    var bytes: [64]u8 = undefined;
    var m = struct { name: view.Field }{ .name = view.Field.init(&bytes) };
    var v = V{};
    var window = view.Scroll{};
    const row = Row{ .label = "名前", .message = "検証中", .status = .pending, .min_input = 8 };
    const root = V.scrollColumn(&window, .{}, &.{
        V.button(.first, "Back"),
        V.formRow(row, &V.field(.name, "Name")),
        V.button(.last, "OK"),
    });
    v.draw(&m, c, root);
    try t.expect(v.last_error == null and v.focused() == .first);
    _ = v.handle(&m, .{ .key = .{ .code = .tab } });
    try t.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = '海' } }).changed == .name);
    for ([_]usize{ 15, 14, 13, 7, 3, 14, 15 }) |w| {
        const pane = c.view(.{ .w = w, .h = 3 });
        v.draw(&m, pane, root);
        try t.expect(v.focused() == .name and v.last_error == null);
        const input = v.bounds(.name).?;
        try t.expectEqual(row.layout(w, pane.h).input.w, input.w);
        try t.expectEqual(pane.ox + row.layout(w, pane.h).input.x, input.x);
        try t.expect(v.hit(input.x, input.y) == .name and v.hit(input.x + input.w, input.y) != .name);
        try t.expect(v.hit(input.x, input.y + 1) != .name);
        try t.expect(g.text_cursor.?.x == input.x + 2 and g.text_cursor.?.y == input.y);
        try t.expectEqualStrings("海", m.name.value());
    }
}

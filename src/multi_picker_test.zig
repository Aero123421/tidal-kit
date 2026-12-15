const std = @import("std");
const t = std.testing;
const MultiPicker = @import("multi_picker.zig");
const R = MultiPicker.Result;
const Picker = @import("picker.zig").Picker;
const core = @import("core.zig");
const input = @import("input.zig");
const snapshot = @import("snapshot.zig");
const labels = [_][]const u8{ "left", "京", "right", "京", "last", "京 / 夜" };
const Fixture = MultiPicker.Storage(labels.len, 16);

fn key(code: input.Code) input.Event {
    return .{ .key = .{ .code = code } };
}

fn shift(code: input.Code) input.Event {
    return .{ .key = .{ .code = code, .mods = .{ .shift = true } } };
}

fn char(cp: u21, ctrl: bool) input.Event {
    return .{ .key = .{ .code = .char, .cp = cp, .mods = .{ .ctrl = ctrl } } };
}

fn click(x: usize, y: usize, extend: bool) input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .button = .left, .kind = .press, .mods = .{ .shift = extend } } };
}

fn verify(m: *const MultiPicker, want: []const usize, visible: usize) !void {
    var out: [labels.len]usize = undefined;
    try t.expectEqualSlices(usize, want, try m.collect(&out));
    try t.expectEqual(want.len, m.total);
    try t.expectEqual(visible, m.visible);
}

test "multi picker filters preserve source identity and bulk scope" {
    var f = Fixture{};
    var m = try f.init(&labels);
    try t.expect(m.setChecked(4, true));
    try t.expect(m.setChecked(1, true));
    try t.expect(!m.setChecked(labels.len, true));
    try t.expect(!m.isChecked(std.math.maxInt(usize)));
    try t.expectEqual(R.changed, m.handle(char('京', false)));
    try verify(&m, &.{ 1, 4 }, 1);
    try t.expectEqual(R.changed, m.handle(char('t', true)));
    try verify(&m, &.{ 1, 3, 4, 5 }, 3);
    try t.expect(m.setChecked(0, true));
    try t.expect(m.setChecked(3, false));
    try verify(&m, &.{ 0, 1, 4, 5 }, 2);
    try t.expectEqual(R.changed, m.handle(char('t', true)));
    try t.expectEqual(R.changed, m.handle(char('t', true)));
    try verify(&m, &.{ 0, 4 }, 0);
    try t.expectEqual(R.changed, m.handle(char('z', false)));
    try t.expectEqual(R.confirmed, m.handle(key(.enter)));
    try verify(&m, &.{ 0, 4 }, 0);
    m.clearChecked();
    try t.expectEqualStrings("京z", m.picker.query());
    try t.expectEqual(R.ignored, m.handle(key(.enter)));
    try t.expectEqual(R.changed, m.handle(char('u', true)));
    try t.expectEqual(R.confirmed, m.handle(key(.enter)));
    try verify(&m, &.{0}, 1);
    m.reset();
    try verify(&m, &.{}, 0);
}

test "shift selection shrinks across its anchor without losing prior state" {
    var f = Fixture{};
    var m = try f.init(&labels);
    for ([_]usize{ 0, 3, 4 }) |i| try t.expect(m.setChecked(i, true));
    for (0..2) |_| _ = m.handle(key(.down));
    for (0..3) |_| _ = m.handle(shift(.down));
    try verify(&m, &.{ 0, 2, 3, 4, 5 }, 5);
    for (0..4) |_| _ = m.handle(shift(.up));
    try verify(&m, &.{ 0, 1, 2, 3, 4 }, 5);
    _ = m.handle(shift(.down));
    try verify(&m, &.{ 0, 2, 3, 4 }, 4);
    // Uncheck from 2 through 5 and restore the same mixed range.
    _ = m.handle(key(.f2));
    for (0..3) |_| _ = m.handle(shift(.down));
    try verify(&m, &.{0}, 1);
    for (0..3) |_| _ = m.handle(shift(.up));
    try verify(&m, &.{ 0, 3, 4 }, 3);
    _ = m.handle(char('京', false));
    for (0..2) |_| _ = m.handle(shift(.down));
    try verify(&m, &.{ 0, 1, 3, 4, 5 }, 3);
}

test "pointer hit tests target painted rows, never query, bar or superseded filter" {
    var f = Fixture{};
    var m = try f.init(&labels);
    var g = try core.Grid.init(t.allocator, 48, 12);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 3, .y = 2, .w = 40, .h = 6 });
    m.draw(c, .{});
    _ = m.handle(click(5, 2, false));
    _ = m.handle(click(42, 3, false));
    _ = m.handle(click(5, 7, false));
    try verify(&m, &.{}, 0);
    _ = m.handle(click(3, 4, false));
    _ = m.handle(click(3, 6, true));
    try verify(&m, &.{ 1, 2, 3 }, 3);
    _ = m.handle(click(3, 3, true));
    try verify(&m, &.{ 0, 1 }, 2);
    _ = m.handle(char('京', false));
    _ = m.handle(click(5, 3, false));
    try t.expectEqual(R.ignored, m.handle(key(.enter)));
    try t.expectEqual(R.ignored, m.handle(char('t', true)));
    try verify(&m, &.{ 0, 1 }, 1);
    m.draw(c, .{});
    var buf: [2048]u8 = undefined;
    const screen = buf[0..snapshot.copy(&g, &buf)];
    try t.expect(std.mem.indexOf(u8, screen, "2 checked  1 hidden") != null);
    try t.expect(std.mem.indexOf(u8, screen, "> [x] 京") != null);
    try t.expectEqual(R.confirmed, m.handle(key(.enter)));
}

test "multi picker rejects stale submissions and clipped compact targets" {
    var f = Fixture{};
    var m = try f.init(&labels);
    var g = try core.Grid.init(t.allocator, 62, 8);
    defer g.deinit();
    const c = g.canvas();
    _ = m.handle(key(.tab));
    _ = m.handle(.paste_begin);
    try t.expectEqual(R.rejected, m.handle(char('t', true)));
    _ = m.handle(.{ .paste_byte = '\t' });
    try t.expectEqual(R.rejected, m.handle(.paste_end));
    try t.expectEqual(R.rejected, m.handle(key(.enter)));
    try verify(&m, &.{0}, 1);
    _ = m.handle(char('u', true));
    for (0..9) |h| {
        for (0..63) |w| {
            const area = c.view(.{ .w = w, .h = h });
            m.draw(area, .{});
            if (h == 0 or w < 6 or (h == 1 and w < 18)) {
                try t.expectEqual(R.ignored, m.handle(key(.enter)));
                try t.expectEqual(R.ignored, m.handle(key(.tab)));
            }
            try verify(&m, &.{0}, 1);
        }
    }
    const row = c.view(.{ .w = 25, .h = 1 });
    m.draw(row, .{});
    _ = m.handle(key(.down));
    try t.expectEqual(R.ignored, m.handle(key(.tab)));
    m.draw(row, .{});
    try t.expectEqual(R.changed, m.handle(key(.tab)));
    try verify(&m, &.{ 0, 1 }, 2);
}

test "multi picker bit packing, short output and empty storage" {
    var f = Fixture{};
    var short = [_]u8{0xa5};
    const p = try f.base.init(&labels);
    try t.expectError(error.InsufficientStorage, MultiPicker.fromPicker(p, &short));
    try t.expectEqual(0xa5, short[0]);
    var empty = try f.init(&.{});
    try t.expectEqual(R.ignored, empty.handle(key(.enter)));
    try t.expectEqual(R.ignored, empty.handle(char('t', true)));
    var data: [11][]const u8 = @splat("sample");
    var storage = MultiPicker.Storage(data.len, 32){};
    for (0..data.len + 1) |n| {
        var m = try storage.init(data[0..n]);
        const end = @as(usize, 1) << @intCast(n);
        for (0..end) |pattern| {
            var wanted: [data.len]usize = undefined;
            var used: usize = 0;
            for (0..n) |i| {
                const on = pattern & (@as(usize, 1) << @intCast(i)) != 0;
                try t.expect(m.setChecked(i, on));
                if (on) {
                    wanted[used] = i;
                    used += 1;
                }
            }
            var out = [_]usize{97} ** data.len;
            if (used != 0) {
                try t.expectError(error.InsufficientStorage, m.collect(out[0 .. used - 1]));
                try t.expectEqual(97, out[0]);
            }
            try t.expectEqualSlices(usize, wanted[0..used], try m.collect(&out));
        }
    }
}

test "scrollbar tracks the thumb without checking rows and cancels on hover, keyboard, blur or resize" {
    var storage = Fixture{};
    var m = try storage.init(&labels);
    var g = try core.Grid.init(t.allocator, 48, 12);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 3, .y = 2, .w = 40, .h = 6 });
    m.draw(c, .{});
    const thumb = click(42, 4, true); // second cell of a two-row thumb
    const slide = input.Event{ .mouse = .{ .x = 7, .y = 5, .button = .left, .kind = .move } };
    try t.expectEqual(R.changed, m.handle(thumb));
    try t.expectEqual(R.changed, m.handle(slide));
    try t.expectEqual(1, m.picker.selected().?);
    m.draw(c, .{});
    const end = input.Event{ .mouse = .{ .x = 0, .y = 8, .button = .none, .kind = .release } };
    try t.expectEqual(R.changed, m.handle(end));
    try t.expectEqual(2, m.picker.selected().?);
    try t.expectEqual(R.ignored, m.handle(slide));
    try verify(&m, &.{}, 0);

    m.reset();
    m.draw(c, .{});
    _ = m.handle(thumb);
    _ = m.handle(slide);
    try t.expectEqual(R.ignored, m.handle(.{ .mouse = .{ .kind = .move, .button = .none, .x = 42, .y = 3 } }));
    try t.expectEqual(R.ignored, m.handle(end));
    try t.expectEqual(1, m.picker.selected().?);
    try verify(&m, &.{}, 0);

    m.reset();
    m.draw(c, .{});
    _ = m.handle(thumb);
    _ = m.handle(.{ .focus = false });
    try t.expectEqual(R.ignored, m.handle(end));
    _ = m.handle(thumb);
    m.draw(c.view(.{ .w = 20, .h = 6 }), .{});
    try t.expectEqual(R.ignored, m.handle(end));
    m.draw(c, .{});
    _ = m.handle(thumb);
    _ = m.handle(key(.f2));
    try t.expectEqual(R.ignored, m.handle(end));
    try verify(&m, &.{0}, 1);
}

test "a narrow multi picker keeps count and essential hints without advertising stale actions" {
    var f = Fixture{};
    var m = try f.init(&labels);
    var grid = try core.Grid.init(t.allocator, 32, 5);
    defer grid.deinit();
    var bytes: [512]u8 = undefined;
    const c = grid.canvas();
    m.tab_hint = true;
    m.draw(c, .{});
    try t.expect(std.mem.endsWith(u8, bytes[0..snapshot.copy(&grid, &bytes)], "0 checked  Tab check  Enter  Esc"));
    try t.expect(m.handle(shift(.enter)) == .ignored and m.total == 0);
    m.tab_hint = false;
    _ = m.handle(key(.f2));
    m.draw(c, .{});
    try t.expect(std.mem.indexOf(u8, bytes[0..snapshot.copy(&grid, &bytes)], "1 checked  F2 uncheck") != null);
    _ = m.handle(char('z', false));
    m.draw(c, .{});
    const none = bytes[0..snapshot.copy(&grid, &bytes)];
    try t.expect(std.mem.indexOf(u8, none, "1 checked  1 hidden") != null);
    try t.expect(std.mem.indexOf(u8, none, "F2") == null and std.mem.indexOf(u8, none, "Enter") != null);
    try t.expect(m.handle(shift(.enter)) == .ignored);
    try t.expect(m.handle(key(.enter)) == .confirmed);
}

test "unreadable results cannot be checked by click, range, key or bulk operation" {
    var f = Fixture{};
    var m = try f.init(&.{ "One", "   東京", "Three" });
    var g = try core.Grid.init(t.allocator, 24, 5);
    defer g.deinit();
    const c = g.canvas().view(.{ .w = 8, .h = 5 });
    m.draw(c, .{});
    try t.expect(c.get(6, 2).cp == '↔');
    try t.expect(m.handle(char('t', true)) == .ignored);
    _ = m.handle(click(0, 3, true)); // Unreadable item between endpoints.
    try verify(&m, &.{}, 0);
    _ = m.handle(shift(.up));
    _ = m.handle(click(1, 2, false));
    for ([_]input.Code{ .f2, .tab, .enter }) |code| {
        try t.expect(m.handle(key(code)) == .ignored and m.picker.selected() == 1);
    }
    try verify(&m, &.{}, 0);
    m.draw(g.canvas(), .{});
    _ = m.handle(key(.f2));
    try verify(&m, &.{1}, 1);
    // Existing checks are preserved across resizing and filtering.
    m.draw(c, .{});
    try t.expect(m.handle(key(.enter)) == .confirmed);
    try verify(&m, &.{1}, 1);
}

test "invalidating the picker blocks stale range edits without clearing the filter" {
    var f = Fixture{};
    var m = try f.init(&labels);
    var g = try core.Grid.init(t.allocator, 48, 7);
    defer g.deinit();
    try t.expectEqual(R.changed, m.handle(char('京', false)));
    try t.expectEqual(R.changed, m.handle(key(.f2)));
    m.draw(g.canvas(), .{});
    m.invalidateView();
    try t.expectEqual(Picker.Confirmation.stale, m.confirmation());
    try t.expectEqual(R.ignored, m.handle(click(2, 2, false)));
    try t.expectEqual(R.ignored, m.handle(shift(.down)));
    try t.expectEqual(R.ignored, m.handle(shift(.page_down)));
    try t.expectEqual(1, m.picker.selected().?);
    try t.expectEqual(R.ignored, m.handle(key(.tab)));
    try t.expectEqual(R.changed, m.handle(key(.down)));
    try t.expectEqual(3, m.picker.selected().?);
    try t.expectEqual(R.ignored, m.handle(key(.enter)));
    try t.expectEqualStrings("京", m.picker.query());
    try verify(&m, &.{1}, 1);
    m.draw(g.canvas(), .{});
    try t.expectEqual(R.confirmed, m.handle(key(.enter)));
    try verify(&m, &.{1}, 1);
}

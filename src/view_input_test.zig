//! A key, an SGR click and a bracketed paste can all share one read.
//! Repaint between any two bytes of the next report.
const std = @import("std");
const t = std.testing;
const testing = @import("testing.zig");
const UI = @import("view.zig").UI;
const Field = @import("field.zig");
const Canvas = @import("core.zig").Canvas;
const input = @import("input.zig");
const app = @import("app.zig");
const V = UI(enum { first, second });
const Sidebar = UI(enum { one, two });

const Model = struct {
    v: V = .{},
    first: Field,
    second: Field,
    submits: usize = 0,
    sidebar: Sidebar = .{},
    order: enum { none, before, after } = .none,

    fn init(a: []u8, b: []u8) @This() {
        return .{ .first = Field.init(a), .second = Field.init(b) };
    }

    pub fn event(self: *@This(), ev: input.Event) app.Action {
        if (ev == .key and ev.key.code == .enter) self.submits += 1;
        const result = self.v.handle(self, ev);
        if (ev == .key and ev.key.isCtrl('s') and self.v.focusForEvent(ev, .second)) return .redraw;
        if (ev == .key and ev.key.code == .down and self.v.moveFocusForEvent(ev)) return .redraw;
        return result.action;
    }

    fn extra(self: *@This(), c: Canvas) void {
        self.sidebar.draw(self, c.view(.{ .x = 24, .w = 8, .h = 4 }), Sidebar.column(.{}, &.{
            Sidebar.button(.one, "One"), Sidebar.button(.two, "Two"),
        }));
    }

    pub fn draw(self: *@This(), c: Canvas, _: app.Frame) void {
        if (self.order == .before) self.extra(c);
        self.v.draw(self, c.view(.{ .w = 22, .h = 5 }), V.column(.{}, &.{
            V.field(.first, "From"), V.field(.second, "To"),
        }));
        if (self.order == .after) self.extra(c);
    }
};

const opener = "\x1b[200~";
const click = "\x1b[<0;1;2M\x1b[<0;1;2m";

test "a split paste starts with the typed owner chosen earlier in that read" {
    inline for (.{ "\t", "\t\t\t", click, "\x13", "\x1b[B" }) |prefix| {
        for (1..opener.len) |cut| {
            var a: [24]u8 = undefined;
            var b: [24]u8 = undefined;
            var model = Model.init(&a, &b);
            var screen = try testing.init(t.allocator, &model, 40, 6, .{});
            defer screen.deinit();
            _ = screen.step(0);
            try t.expect(model.v.focused() == .first);
            screen.feed((prefix ++ opener)[0 .. prefix.len + cut]);
            try t.expect(model.v.focused() == .second);
            _ = screen.step(0);
            screen.feed(opener[cut..]);
            screen.feed("ok\x1b[201~");
            try t.expectEqualStrings("", model.first.value());
            try t.expectEqualStrings("ok", model.second.value());
            _ = screen.step(0);

            screen.feed(opener[0..cut]);
            try t.expect(model.v.focus(.first));
            try t.expect(model.v.focus(.second));
            try screen.resize(30, 6);
            _ = screen.step(0);
            screen.feed(opener[cut..]);
            screen.feed("old\x1b[201~\r");
            try t.expectEqualStrings("ok", model.second.value());
            try t.expectEqual(0, model.submits);
        }
    }
}

test "a second typed view contributes to both sides of a routing change" {
    inline for (.{ .before, .after }) |order| {
        var a: [24]u8 = undefined;
        var b: [24]u8 = undefined;
        var model = Model.init(&a, &b);
        model.order = order;
        var s = try testing.init(t.allocator, &model, 40, 6, .{});
        defer s.deinit();
        _ = s.step(0);
        s.feed("\t\x1b[20");
        _ = s.step(0);
        s.feed("0~海\x1b[201~");
        try t.expectEqualStrings("海", model.second.value());
        _ = s.step(0);
        s.feed("\t\x1b[200");
        try t.expect(model.sidebar.focus(.two));
        _ = s.step(0);
        s.feed("~stale\x1b[201~\r");
        try t.expectEqualStrings("", model.first.value());
        try t.expectEqual(0, model.submits);
    }
}

test "split reports distinguish a routed Tab from a later injected key" {
    var a: [24]u8 = undefined;
    var b: [24]u8 = undefined;
    var m = Model.init(&a, &b);
    var s = try testing.init(t.allocator, &m, 40, 6, .{});
    defer s.deinit();
    _ = s.step(0);
    s.feed("\t\x1b[2");
    _ = s.press(.tab);
    _ = s.step(0);
    s.feed("00~old\x1b[201~\r");
    try t.expectEqualStrings("", m.first.value());
    try t.expectEqual(0, m.submits);

    s.feed("\t\x1b[<0;1;");
    _ = s.step(0);
    s.feed("1M\x1b[<0;1;1m");
    try t.expect(m.v.focused() == .first);
    _ = s.step(0);
    s.feed("\t\x1b[<0;1;");
    try s.resize(42, 6);
    _ = s.step(0);
    s.feed("1M\x1b[<0;1;1m");
    try t.expect(m.v.focused() == .second);
}

test "a started paste loses only its owner and adjacent submit after a repaint" {
    const data = "\t\x1b[200~hi\x1b[201~";
    // The end delimiter may straddle the redraw, including a cut after ESC.
    for ("\t\x1b[200~".len..data.len) |cut| {
        var a: [24]u8 = undefined;
        var b: [24]u8 = undefined;
        var m = Model.init(&a, &b);
        var s = try testing.init(t.allocator, &m, 40, 6, .{});
        defer s.deinit();
        _ = s.step(0);
        s.feed(data[0..cut]);
        try t.expect(m.v.focused() == .second);
        try t.expect(m.v.focus(.first));
        _ = s.step(0);
        s.feed((data ++ "\r\n!")[cut..]);
        try t.expectEqualStrings("!", m.first.value());
        try t.expectEqualStrings("", m.second.value());
        try t.expectEqual(0, m.submits);
        s.feed("\r");
        try t.expectEqual(1, m.submits);

        s.feed(data[0..cut]);
        _ = s.step(0);
        s.feed((data ++ "\r")[cut..]);
        try t.expectEqualStrings("hi", m.second.value());
        try t.expectEqual(2, m.submits);
        try t.expect(!m.v.moveFocusForEvent(.{ .key = .{ .code = .up, .mods = .{ .alt = true } } }));
        try t.expect(!m.v.moveFocusForEvent(.{ .focus = true }));
    }
}

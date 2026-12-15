//! Optional pointer routing for shortcuts in an immediate-mode application.
//! Uses the same capture and release policy as buttons in a composed view.
const std = @import("std");
const core = @import("core.zig");
const hints = @import("hints.zig");
const bar = @import("hint_bar.zig");
const input = @import("input.zig");
const scene = @import("scene.zig");
const Point = @import("layout.zig").Point;
const limit = hints.max_items;

pub const Prepared = struct {
    items: [limit]hints.Item = undefined,
    options: hints.BarOptions,
    layout: hints.BarLayout = undefined,

    pub fn init(width: usize, height: usize, actions: anytype, options: hints.BarOptions, inactive: bool) hints.BarError!Prepared {
        var result: Prepared = undefined;
        try result.initInto(width, height, actions, options, inactive);
        return result;
    }

    pub fn initInto(result: *Prepared, width: usize, height: usize, actions: anytype, options: hints.BarOptions, inactive: bool) hints.BarError!void {
        if (actions.len > limit) return error.TooManyHints;
        result.options = options;
        const items = result.items[0..actions.len];
        for (actions, items, 0..) |a, *item, i| {
            item.* = a.item();
            if (inactive or a.disabled) try result.options.setDisabled(i, true);
        }
        try bar.measureInto(&result.layout, width, height, items, result.options);
    }

    pub fn captionHash(self: *const Prepared, i: usize) u64 {
        const slot = &self.layout.slots[i];
        if (slot.bounds.w == 0) return 0;
        const item = self.items[i];
        const key = std.hash.Wyhash.hash(@intFromEnum(self.layout.variant), item.key);
        return std.hash.Wyhash.hash(key, slot.labelText(item));
    }

    pub fn paint(self: *const Prepared, c: core.Canvas) void {
        bar.paint(c, self.items[0..self.layout.count], self.options, &self.layout);
    }
};

/// A row of buttons that leaves keyboard focus in the application. Id is
/// a stable enum or integer. Retains no content, canvas or renderer. Draw
/// every frame and call invalidate when hiding it or replacing its model.
pub fn Controller(comptime Id: type) type {
    switch (@typeInfo(Id)) {
        .@"enum", .int => {},
        else => @compileError("Shortcut IDs must be an enum or an integer"),
    }
    return struct {
        const Self = @This();
        pub const Action = hints.Action(Id);
        pub const Result = struct {
            activated: ?Id = null,
            consumed: bool = false,
            redraw: bool = false,
        };

        regions: [limit]scene.Region = undefined,
        ids: [limit]?Id = @splat(null),
        captions: [limit]u64 = undefined,
        epoch: usize = 0,
        len: usize = 0,
        captured: ?scene.Id = null,
        cancelled: bool = false,
        press: scene.Press = .{},
        pointer: ?Point = null,
        area: core.Rect = .{},
        focused: bool = true,

        fn router(self: *Self) scene.Scene {
            return .{
                .regions = &self.regions,
                .scopes = &.{},
                .len = self.len,
                .captured_id = self.captured,
                .cancelled_drag = self.cancelled,
            };
        }

        fn save(self: *Self, s: *const scene.Scene) void {
            self.len = s.len;
            self.captured = s.captured_id;
            self.cancelled = s.cancelled_drag;
        }

        pub fn invalidate(self: *Self) void {
            self.epoch +%= 1;
            self.cancelled = self.cancelled or self.captured != null;
            self.captured = null;
            self.press = .{};
            self.len = 0;
            self.pointer = null;
        }

        fn hot(self: *const Self, s: *const scene.Scene) ?scene.Id {
            const pt = self.pointer orelse return null;
            return if (self.focused and self.captured == null) s.hit(pt.x, pt.y) else null;
        }

        fn value(self: *const Self, id: ?scene.Id) ?Id {
            return self.ids[@intCast(id orelse return null)];
        }

        pub fn pressed(self: *const Self) ?Id {
            return self.value(self.press.pressed());
        }

        pub fn hovered(self: *Self) ?Id {
            const s = self.router();
            return self.value(self.hot(&s));
        }

        /// Absolute hit area of the first enabled, visible action with
        /// this ID. Use with testing.Screen.clickId after drawing the bar.
        pub fn bounds(self: *const Self, id: Id) ?core.Rect {
            if (!self.focused) return null;
            for (self.regions[0..self.len]) |r| {
                if (!r.hidden and r.pointer and !r.disabled and self.value(r.id) == id) return r.clip;
            }
            return null;
        }

        /// Plan the bar without painting or changing pointer state.
        pub fn measure(width: usize, height: usize, actions: []const Action, options: hints.BarOptions) hints.BarError!hints.BarLayout {
            var prepared: Prepared = undefined;
            try prepared.initInto(width, height, actions, options, false);
            return prepared.layout;
        }

        /// Prepare and paint in the same draw callback. The returned plan
        /// borrows the strings in actions. Prefer draw or Painter.presentActions.
        pub fn prepare(self: *Self, c: core.Canvas, actions: []const Action, options: hints.BarOptions) hints.BarError!Prepared {
            var result: Prepared = undefined;
            try self.prepareInto(&result, c, actions, options);
            return result;
        }

        fn prepareInto(self: *Self, result: *Prepared, c: core.Canvas, actions: []const Action, options: hints.BarOptions) hints.BarError!void {
            errdefer self.invalidate();
            try result.initInto(c.w, c.h, actions, options, false);
            const area = core.Rect{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
            if (!std.meta.eql(self.area, area)) self.invalidate();
            self.area = area;
            // A split VT press belongs to the painted targets. Recoloring
            // the same targets must not interrupt it or a pending paste.
            var targets = std.hash.Wyhash.init(c.grid.input_targets.pointer);
            std.hash.autoHash(&targets, .{ @intFromPtr(self), self.epoch });
            var s = self.router();
            s.beginFrame();
            for (result.layout.placements(), actions, 0..) |*slot, act, i| {
                const id = act.id orelse continue;
                if (slot.bounds.w == 0 or slot.disabled) continue;
                const caption = result.captionHash(i);
                if (self.captured == i and (self.ids[i] != id or self.captions[i] != caption))
                    s.cancelCapture();
                self.ids[i] = id;
                self.captions[i] = caption;
                const target = c.view(slot.bounds);
                std.hash.autoHash(&targets, .{ i, id, caption, target.ox, target.oy, target.w, target.h });
                s.register(i, target, .{ .focusable = false }) catch unreachable;
            }
            if (s.len != 0) c.grid.input_targets.pointer = targets.final();
            s.endFrame();
            self.press.sync(&s);
            if (self.press.hold == null) s.cancelCapture();
            self.save(&s);
            if (self.press.pressed()) |i| result.options.pressed = @intCast(i);
            if (self.hot(&s)) |i| result.options.hovered = @intCast(i);
        }

        pub fn draw(self: *Self, c: core.Canvas, actions: []const Action, options: hints.BarOptions) hints.BarError!hints.BarLayout {
            var prepared: Prepared = undefined;
            try self.prepareInto(&prepared, c, actions, options);
            prepared.paint(c);
            return prepared.layout;
        }

        fn receive(target: *?scene.Id, msg: scene.Routed) bool {
            target.* = msg.target;
            return true;
        }

        /// Forward all events, including drag and release outside the bar.
        /// Keyboard and paste events cancel a hold but stay with the host.
        /// A hover can request a redraw without consuming the event.
        pub fn handle(self: *Self, ev: input.Event) Result {
            var s = self.router();
            const before = self.press.pressed();
            const previous = self.hot(&s);
            const active = self.captured != null;
            if (ev == .focus) self.focused = ev.focus;
            if (self.focused and ev == .mouse) {
                const m = ev.mouse;
                self.pointer = if (m.kind == .move and m.button == .none) .{ .x = m.x, .y = m.y } else null;
            } else self.pointer = null;
            if (!self.focused and ev == .mouse) return .{};
            var target: ?scene.Id = null;
            const routed = s.dispatch(ev, &target, receive);
            self.press.update(&s, ev, target);
            if (self.press.hold == null) s.cancelCapture();
            self.save(&s);
            const activated = self.value(self.press.confirmed);
            const consumed = ev == .mouse and routed and (target == null or active or
                (ev.mouse.kind == .press and ev.mouse.button == .left));
            return .{
                .activated = activated,
                .consumed = consumed,
                .redraw = activated != null or before != self.press.pressed() or previous != self.hot(&s),
            };
        }
    };
}

const t = std.testing;
const Command = enum(u8) { save = 13, close = 29 };
const TestBar = Controller(Command);
const actions_for_test = [_]TestBar.Action{
    .{ .key = "↑↓", .label = "move" },
    .{ .id = .save, .key = "F2", .label = "保存" },
    .{ .id = .close, .key = "q", .label = "quit" },
};

fn mouse(kind: input.MouseKind, button: input.MouseButton, x: usize, y: usize) input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .kind = kind, .button = button } };
}

test "controller routes only a press and matching release, keeps keyboard ownership" {
    var grid = try core.Grid.init(t.allocator, 48, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 4, .y = 2, .w = 40, .h = 2 });
    var control: TestBar = .{};
    const options = hints.BarOptions{ .variant = .toolbar, .alignment = .center };
    const layout = try control.draw(c, &actions_for_test, options);
    try t.expectEqualDeep(layout, try TestBar.measure(c.w, c.h, &actions_for_test, options));
    const save_x = c.ox + layout.slots[1].key.x;
    const x = c.ox + layout.slots[0].key.x;
    try t.expect(!control.handle(mouse(.press, .left, x, c.oy)).consumed);
    try t.expect(control.pressed() == null);
    const hover = control.handle(mouse(.move, .none, save_x, c.oy));
    try t.expect(hover.redraw and !hover.consumed and control.hovered() == .save);
    const down = control.handle(mouse(.press, .left, save_x, c.oy));
    try t.expect(down.redraw and down.consumed and down.activated == null);
    try t.expect(control.pressed() == .save);
    _ = try control.draw(c, &actions_for_test, options);
    try t.expect(c.get(layout.slots[1].key.x, 0).style.attrs.reverse);
    const away = control.handle(mouse(.move, .left, 0, 0));
    try t.expect(away.redraw and away.consumed and control.pressed() == null);
    _ = control.handle(mouse(.move, .left, save_x, c.oy + 1));
    try t.expect(control.pressed() == .save);
    const done = control.handle(mouse(.release, .none, save_x, c.oy + 1));
    try t.expect(done.redraw and done.consumed and done.activated == .save);
    try t.expect(control.handle(mouse(.release, .left, save_x, c.oy + 1)).activated == null);
    try t.expect(!control.handle(.{ .key = .{ .code = .enter } }).consumed);
    try t.expect(!control.handle(.{ .key = .{ .code = .tab } }).consumed);
}

test "controller bounds use painted action IDs including clipped, disabled and repeated actions" {
    var grid = try core.Grid.init(t.allocator, 48, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 4, .y = 2, .w = 40, .h = 2 });
    var control: TestBar = .{};
    var actions = actions_for_test;
    actions[2].id = .save;
    try t.expect(control.bounds(.save) == null);
    const layout = try control.draw(c, &actions, .{ .variant = .toolbar });
    const first = layout.slots[1].bounds;
    try t.expectEqual(core.Rect{
        .x = c.ox + first.x,
        .y = c.oy + first.y,
        .w = first.w,
        .h = first.h,
    }, control.bounds(.save).?);
    try t.expect(control.bounds(.close) == null);
    actions[1].disabled = true;
    const second = try control.draw(c, &actions, .{});
    try t.expectEqual(c.ox + second.slots[2].bounds.x, control.bounds(.save).?.x);
    _ = control.handle(.{ .focus = false });
    try t.expect(control.bounds(.save) == null);
    _ = control.handle(.{ .focus = true });
    try t.expect(control.bounds(.save) != null);
    _ = try control.draw(c.view(.{ .w = 1, .h = 1 }), &actions, .{});
    try t.expect(control.bounds(.save) == null);
    _ = try control.draw(c, &actions, .{});
    control.invalidate();
    try t.expect(control.bounds(.save) == null);
}

test "controller abandons stale targets on mutation, resize, paste, focus loss and captured motion" {
    var grid = try core.Grid.init(t.allocator, 80, 6);
    defer grid.deinit();
    var control: TestBar = .{};
    const c = grid.canvas();
    for (0..14) |case| {
        var actions = actions_for_test;
        const layout = try control.draw(c, &actions, .{});
        const x = layout.slots[1].key.x;
        const down = mouse(.press, .left, x, 0);
        const up = mouse(.release, .left, x, 0);
        _ = control.handle(down);
        try t.expect(control.pressed() == .save);
        switch (case) {
            0 => control.invalidate(),
            1 => actions[1].id = .close,
            2 => actions[1].disabled = true,
            3 => actions[0].key = "Arrow keys",
            4 => _ = try control.draw(c.view(.{ .w = c.w - 1, .h = c.h }), &actions, .{}),
            5 => {
                _ = control.handle(.{ .focus = false });
                _ = control.handle(.{ .focus = true });
            },
            6 => try t.expect(!control.handle(.{ .key = .{ .code = .escape } }).consumed),
            7 => try t.expect(!control.handle(.paste_begin).consumed),
            8 => _ = control.handle(mouse(.move, .none, x, 0)),
            9 => _ = control.handle(mouse(.press, .wheel_down, x, 0)),
            10 => _ = try control.draw(c, &actions, .{ .variant = .toolbar }),
            11 => try t.expectError(error.InvalidOptions, control.draw(c, &actions, .{ .pressed = 4 })),
            12 => actions[1].label = "送信",
            13 => actions[1].key = "F3",
            else => unreachable,
        }
        _ = try control.draw(c, &actions, .{});
        try t.expect(control.pressed() == null);
        try t.expect(control.handle(up).activated == null);
        _ = try control.draw(c, &actions_for_test, .{});
        _ = control.handle(down);
        try t.expectEqual(Command.save, control.handle(up).activated.?);
    }
}

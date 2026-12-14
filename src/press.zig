//! Optional press-and-release activation for a Scene. Keep one Press per
//! scene. It borrows no canvas or region. Captured drags can use the same
//! router independently. Only act on confirmed IDs that represent buttons.
const std = @import("std");
const scene = @import("scene.zig");
const Rect = @import("core.zig").Rect;
const Point = @import("layout.zig").Point;
const input = @import("input.zig");
const Press = @This();
const Id = scene.Id;

const Hold = struct {
    id: Id,
    // A pointer-only shortcut can be held while typing focus stays in
    // the editor, or when its scope has no keyboard controls at all.
    owner: ?Id,
    area: Area,
    start: Point,
    pointer: Point,
    inside: bool,
};

hold: ?Hold = null,
/// Button candidate for the last routed event only. Compare against the
/// expected ID before acting and before processing any more input or layout.
confirmed: ?Id = null,

pub fn pressed(self: *const Press) ?Id {
    const h = self.hold orelse return null;
    return if (h.inside) h.id else null;
}

const Area = struct { clip: Rect, resize_epoch: u32 };

fn currentArea(s: *const scene.Scene, id: Id) ?Area {
    for (s.regions[0..s.len]) |r| {
        if (r.id == id and r.scope == s.activeScope() and !r.hidden and
            !r.disabled and r.pointer and r.capture and
            r.focusable == (s.focused_id == id)) return .{ .clip = r.clip, .resize_epoch = r.resize_epoch };
    }
    return null;
}

/// Call after endFrame and after moving focus programmatically. Capture
/// stays with the Scene, even if a resize invalidates the click gesture.
pub fn sync(self: *Press, s: *const scene.Scene) void {
    self.confirmed = null;
    const h = if (self.hold) |*h| h else return;
    const area = currentArea(s, h.id);
    if (s.captured_id != h.id or s.focused_id != h.owner or area == null or
        !std.meta.eql(area.?, h.area) or s.hit(h.start.x, h.start.y) != h.id)
    {
        self.hold = null;
        return;
    }
    h.inside = s.hit(h.pointer.x, h.pointer.y) == h.id;
}

/// Call once after each dispatch, with its target ID or null for a miss.
/// A plain Enter or Space can confirm without a pointer. For a mouse,
/// register capture, keep the same geometry, and release over the original
/// topmost target. A lost button report abandons the entire gesture.
pub fn update(self: *Press, s: *const scene.Scene, ev: input.Event, target: ?Id) void {
    self.confirmed = null;
    switch (ev) {
        .key => |k| {
            self.hold = null;
            if (target == s.focused_id and k.activates()) self.confirmed = target;
        },
        .focus => |focused| if (!focused) {
            self.hold = null;
        },
        .paste_begin, .paste_byte, .paste_end => self.hold = null,
        .mouse => |m| {
            const pt = Point{ .x = m.x, .y = m.y };
            if (m.kind == .press) {
                self.hold = null;
                const id = target orelse return;
                if (m.button != .left or id != s.captured_id or s.hit(m.x, m.y) != id) return;
                self.hold = .{
                    .id = id,
                    .owner = s.focused_id,
                    .area = currentArea(s, id) orelse return,
                    .start = pt,
                    .pointer = pt,
                    .inside = true,
                };
                return;
            }
            const h = self.hold orelse return;
            self.hold = null;
            if (target != h.id or s.focused_id != h.owner) return;
            if (m.kind == .move) {
                if (m.button != .left or s.captured_id != h.id) return;
                self.hold = h;
                self.hold.?.pointer = pt;
                self.hold.?.inside = s.hit(m.x, m.y) == h.id;
                return;
            }
            if (m.button != .left and m.button != .none) return;
            if (s.hit(m.x, m.y) == h.id) self.confirmed = h.id;
        },
    }
}

const Fixture = struct {
    const Self = @This();
    const Canvas = @import("core.zig").Canvas;
    regions: [3]scene.Region = undefined,
    scopes: [1]scene.Scope = undefined,
    s: scene.Scene = undefined,
    p: Press = .{},

    fn init(self: *Self) void {
        self.s = scene.Scene.init(&self.regions, &self.scopes);
    }

    fn frame(self: *Self, c: Canvas, covering: ?Rect, capture: bool) !void {
        self.s.beginFrame();
        try self.s.register(0, c, .{ .capture = capture });
        if (covering) |overlay| try self.s.register(1, c.view(overlay), .{ .disabled = true });
        self.s.endFrame();
        self.p.sync(&self.s);
    }

    fn receive(target: *?Id, msg: scene.Routed) bool {
        target.* = msg.target;
        return true;
    }

    fn send(self: *Self, event: input.Event) void {
        var target: ?Id = null;
        _ = self.s.dispatch(event, &target, receive);
        self.p.update(&self.s, event, target);
    }

    fn mouse(self: *Self, kind: input.MouseKind, button: input.MouseButton, x: usize) void {
        self.send(.{ .mouse = .{ .kind = kind, .button = button, .x = x, .y = 0 } });
    }
};

test "press follows the exposed area, never a disabled overlay or an interrupted hold" {
    const t = std.testing;
    var grid = try @import("core.zig").Grid.init(t.allocator, 12, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var f = Fixture{};
    f.init();
    const overlay = Rect{ .x = 8, .w = 4, .h = 1 };
    try f.frame(c, overlay, true);
    f.mouse(.press, .left, 2);
    try t.expect(f.p.pressed() == 0 and f.p.confirmed == null);
    f.mouse(.move, .left, 11);
    try t.expect(f.p.pressed() == null);
    f.mouse(.move, .left, 7);
    try f.frame(c, overlay, true);
    try t.expect(f.p.pressed() == 0);
    f.mouse(.release, .none, 7);
    try t.expect(f.p.confirmed == 0 and f.p.pressed() == null);
    f.mouse(.release, .none, 7);
    try t.expect(f.p.confirmed == null);
    for (0..10) |i| {
        try f.frame(c, null, true);
        f.mouse(.press, .left, 9);
        switch (i) {
            0 => f.send(.{ .focus = false }),
            1 => f.send(.{ .key = .{ .code = .escape } }),
            2 => f.send(.paste_begin),
            3 => f.mouse(.move, .none, 9),
            4 => f.mouse(.press, .wheel_up, 9),
            5 => try f.frame(c.view(.{ .w = 11, .h = 1 }), null, true),
            6 => try f.frame(c, overlay, true),
            7 => try f.frame(c, null, false),
            8 => {
                f.s.beginFrame();
                f.s.endFrame();
                f.p.sync(&f.s);
            },
            9 => f.mouse(.release, .left, 12),
            else => unreachable,
        }
        try t.expect(f.p.pressed() == null and f.p.confirmed == null);
        try f.frame(c, null, true);
        f.mouse(.release, .left, 7);
        try t.expect(f.p.confirmed == null);
    }
    f.mouse(.press, .left, 1);
    try f.frame(c, overlay, true);
    f.mouse(.release, .left, 9);
    try t.expect(f.p.confirmed == null);
}

test "press activation requires capture for pointer only, keyboard requires an unmodified key" {
    const t = std.testing;
    var grid = try @import("core.zig").Grid.init(t.allocator, 12, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var f = Fixture{};
    f.init();
    try f.frame(c, null, false);
    f.mouse(.press, .left, 2);
    f.mouse(.release, .left, 2);
    try t.expect(f.p.confirmed == null);
    for ([_]input.Key{ .{ .code = .enter }, .{ .code = .char, .cp = ' ' } }) |plain| {
        f.send(.{ .key = plain });
        try t.expect(f.p.confirmed == 0);
        try f.frame(c, null, false);
        try t.expect(f.p.confirmed == null);
        for ([_]input.Mods{ .{ .ctrl = true }, .{ .alt = true }, .{ .shift = true } }) |mods| {
            var k = plain;
            k.mods = mods;
            f.send(.{ .key = k });
            try t.expect(f.p.confirmed == null);
        }
    }
}

test "a successful resize invalidates a hold even if the same button is repainted at the same location" {
    const t = std.testing;
    var renderer = try @import("renderer.zig").Renderer.init(t.allocator, 20, 3);
    defer renderer.deinit();
    var fixture = Fixture{};
    fixture.init();
    const rect = Rect{ .w = 6, .h = 1 };
    try fixture.frame(renderer.canvas().view(rect), null, true);
    fixture.mouse(.press, .left, 1);
    try renderer.resize(20, 3);
    try t.expectError(error.InvalidSize, renderer.resize(0, 3));
    try fixture.frame(renderer.canvas().view(rect), null, true);
    try t.expectEqual(0, fixture.p.pressed().?);
    try renderer.resize(10, 2);
    try renderer.resize(20, 3);
    try fixture.frame(renderer.canvas().view(rect), null, true);
    try t.expectEqual(null, fixture.p.pressed());
    fixture.mouse(.release, .left, 1);
    try t.expectEqual(null, fixture.p.confirmed);
}

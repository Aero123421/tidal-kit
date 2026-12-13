//! Keyboard and pointer selection for caller-owned, one-line records.
//! Only the visible records need labels. No allocation or per-item state.
//! Use setLen when the collection changes and select after reordering by ID.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const Range = @import("virtual.zig").Range;
const Selection = @import("widgets.zig").Selection;
const Self = @This();

len: usize = 0,
selection: Selection = .{},
area: core.Rect = .{},
// A key and a click can arrive in one batch. Hit-test the pixels the user
// saw, even if keyboard navigation has already scrolled the next frame.
painted: Range = .{ .start = 0, .end = 0 },
activation: enum { blocked, keyboard, painted } = .blocked,

pub fn init(len: usize) Self {
    return .{ .len = len };
}

/// Keep the index if it still exists. Refilling an empty list starts at zero.
/// Call this even after a same-size reorder to ignore clicks until the next draw.
pub fn setLen(self: *Self, len: usize) void {
    if (self.activation == .painted) self.activation = .keyboard;
    self.painted = .{ .start = 0, .end = 0 };
    self.len = len;
    _ = self.select(self.selection.index);
}

pub fn selected(self: *const Self) ?usize {
    return if (self.len == 0) null else self.selection.index;
}

/// Index for Enter or another action. A query change can be followed by
/// keyboard navigation before repaint. A press on stale rows blocks actions
/// until a fresh draw. Draw a zero-size region when hiding the list.
pub fn activationIndex(self: *const Self) ?usize {
    return if (self.activation == .blocked) null else self.selected();
}

fn height(self: *const Self) usize {
    return if (self.area.w == 0) 0 else self.area.h;
}

fn reveal(self: *Self) void {
    const h = self.height();
    if (h > 0) {
        self.selection.fit(self.len, h);
    } else {
        self.selection.first = @min(self.selection.first, self.selection.index);
    }
}

/// Clamp index, scroll just enough to show it and report whether it moved.
pub fn select(self: *Self, index: usize) bool {
    const old = self.selection.index;
    self.selection.index = @min(index, self.len -| 1);
    self.reveal();
    return self.selection.index != old;
}

/// Half-open range for the most recent clipped canvas. Empty before draw.
pub fn visible(self: *const Self) Range {
    const h = self.height();
    if (h == 0) return .{ .start = 0, .end = 0 };
    const first = self.selection.first;
    return .{ .start = first, .end = @min(first +| h, self.len) };
}

/// Route keys to the focused list. Mouse coordinates are screen-relative.
/// Returns true only when selection moves. The host controls activation.
pub fn handle(self: *Self, event: input.Event) bool {
    const cursor = self.selection.index;
    const page = @max(1, self.height());
    const target = switch (event) {
        .key => |k| blk: {
            if (k.mods.alt or k.mods.ctrl or k.mods.shift) return false;
            break :blk switch (k.code) {
                .up => cursor -| 1,
                .down => cursor +| 1,
                .home => 0,
                .end => self.len -| 1,
                .page_up => cursor -| page,
                .page_down => cursor +| page,
                else => return false,
            };
        },
        .mouse => |m| blk: {
            const a = self.area;
            if (m.kind != .press or m.mods.alt or m.mods.ctrl or m.mods.shift or
                m.x < a.x or m.y < a.y or m.x - a.x >= a.w or m.y - a.y >= a.h) return false;
            if (self.activation != .painted) {
                if (m.button == .left) self.activation = .blocked;
                return false;
            }
            const range = self.painted;
            if (range.len() == 0) return false;
            break :blk switch (m.button) {
                .wheel_up => cursor -| 3,
                .wheel_down => cursor +| 3,
                .left => if (m.y - a.y < range.len()) range.start + (m.y - a.y) else return false,
                else => return false,
            };
        },
        else => return false,
    };
    return self.select(target);
}

/// Call paint(ctx, row, index, selected) for each visible record in order.
/// Clear the background first. Each borrowed row is clipped to one line.
/// Keep the list and underlying grid unchanged until draw returns.
pub fn draw(self: *Self, canvas: core.Canvas, ctx: anytype, comptime paint: anytype) void {
    self.activation = .blocked;
    self.area = .{ .x = canvas.ox, .y = canvas.oy, .w = canvas.w, .h = canvas.h };
    self.reveal();
    const range = self.visible();
    for (range.start..range.end, 0..) |index, offset| {
        const row = canvas.view(.{ .y = offset, .w = canvas.w, .h = 1 });
        paint(ctx, row, index, index == self.selection.index);
    }
    self.painted = range;
    if (self.height() != 0) self.activation = .painted;
}

const Recorder = struct {
    count: usize = 0,
    first: ?usize = null,
    marked: ?usize = null,

    fn paint(self: *Recorder, row: core.Canvas, index: usize, marked: bool) void {
        if (self.count == 0) self.first = index;
        std.debug.assert(row.h == 1 and row.w > 0);
        std.debug.assert(index == self.first.? + self.count);
        if (marked) {
            std.debug.assert(self.marked == null);
            self.marked = index;
        }
        self.count += 1;
    }
};

test "empty, huge and changing collections only supply visible records" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 12, 5);
    defer grid.deinit();
    var list: Self = .{};
    var probe: Recorder = .{};
    const canvas = grid.canvas();
    list.draw(canvas, &probe, Recorder.paint);
    try t.expect(list.selected() == null and probe.count == 0);
    try t.expect(!list.handle(.{ .key = .{ .code = .end } }));
    const max = std.math.maxInt(usize);
    list.setLen(max);
    try t.expect(list.handle(.{ .key = .{ .code = .end } }));
    try t.expect(!list.handle(.{ .key = .{ .code = .page_down } }));
    list.draw(canvas, &probe, Recorder.paint);
    try t.expectEqual(@as(usize, 5), probe.count);
    try t.expectEqual(@as(?usize, max - 5), probe.first);
    try t.expectEqual(@as(?usize, max - 1), probe.marked);
    list.setLen(2);
    try t.expectEqual(@as(?usize, 1), list.selected());
    try t.expectEqual(Range{ .start = 0, .end = 2 }, list.visible());
    list.setLen(0);
    list.setLen(100_000);
    try t.expectEqual(@as(?usize, 0), list.selected());
    probe = .{};
    list.draw(canvas.view(.{ .w = 0, .h = 5 }), &probe, Recorder.paint);
    try t.expect(probe.count == 0 and list.visible().len() == 0);
    try t.expect(list.handle(.{ .key = .{ .code = .page_down } }));
    try t.expectEqual(@as(?usize, 1), list.selected());
}

test "list routes plain keys and hits only within the last painted rectangle" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 18, 6);
    defer grid.deinit();
    var list = init(100_000);
    try t.expect(list.select(50));
    try t.expectEqual(@as(usize, 0), list.visible().len());
    var probe: Recorder = .{};
    const canvas = grid.canvas().view(.{ .x = 4, .y = 2, .w = 100, .h = 100 });
    list.draw(canvas, &probe, Recorder.paint);
    try t.expectEqual(Range{ .start = 47, .end = 51 }, list.visible());
    try t.expect(!list.handle(.{ .key = .{ .code = .up, .mods = .{ .ctrl = true } } }));
    try t.expect(!list.handle(.{ .paste_byte = '\r' }));
    var click = input.Mouse{ .x = 3, .y = 2, .kind = .press, .button = .left };
    try t.expect(!list.handle(.{ .mouse = click }));
    click.x = 18;
    try t.expect(!list.handle(.{ .mouse = click }));
    click.x = 4;
    try t.expect(list.handle(.{ .mouse = click }));
    try t.expectEqual(@as(?usize, 47), list.selected());
    click.button = .wheel_up;
    try t.expect(list.handle(.{ .mouse = click }));
    try t.expectEqual(@as(?usize, 44), list.selected());
    click.kind = .release;
    try t.expect(!list.handle(.{ .mouse = click }));
    list.setLen(2);
    click.kind = .press;
    click.button = .left;
    click.y = 4;
    try t.expect(!list.handle(.{ .mouse = click }));
    try t.expectEqual(@as(?usize, 1), list.selected());
}

test "batched pointer press uses the last completed paint" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 20, 3);
    defer grid.deinit();
    var list = init(100);
    var probe: Recorder = .{};
    list.draw(grid.canvas(), &probe, Recorder.paint);
    const click = input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = 1, .y = 0 } };
    try t.expect(list.handle(.{ .key = .{ .code = .end } }));
    try t.expectEqual(@as(usize, 97), list.visible().start);
    try t.expect(list.handle(click));
    try t.expectEqual(@as(?usize, 0), list.selected());
    _ = list.select(99);
    list.setLen(100);
    try t.expect(!list.handle(click));
    probe = .{};
    list.draw(grid.canvas(), &probe, Recorder.paint);
    try t.expect(list.handle(click));
    try t.expectEqual(@as(?usize, 97), list.selected());
}

test "activation needs a usable viewport and an uninterrupted choice" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 10, 3);
    defer grid.deinit();
    const body = grid.canvas().view(.{ .x = 2, .y = 1, .w = 10, .h = 3 });
    const click = input.Event{ .mouse = .{ .x = 2, .y = 2, .kind = .press, .button = .left } };
    var list = init(10);
    try t.expect(list.activationIndex() == null);
    var probe: Recorder = .{};
    list.draw(body, &probe, Recorder.paint);
    list.setLen(10);
    try t.expect(list.handle(.{ .key = .{ .code = .down } }));
    var outside = click;
    outside.mouse.y = 3;
    try t.expect(!list.handle(outside));
    try t.expectEqual(@as(?usize, 1), list.activationIndex());
    try t.expect(!list.handle(click));
    try t.expect(list.activationIndex() == null);
    try t.expectEqual(@as(?usize, 1), list.selected());
    list.setLen(2);
    try t.expect(list.handle(.{ .key = .{ .code = .home } }));
    try t.expect(list.activationIndex() == null);
    probe = .{};
    list.draw(body, &probe, Recorder.paint);
    try t.expectEqual(@as(?usize, 0), list.activationIndex());
    list.setLen(0);
    try t.expect(!list.handle(click));
    list.setLen(1);
    try t.expect(list.activationIndex() == null);
    list.setLen(0);
    list.draw(body, &probe, Recorder.paint);
    list.setLen(std.math.maxInt(usize));
    try t.expect(list.handle(.{ .key = .{ .code = .end } }));
    try t.expectEqual(std.math.maxInt(usize) - 1, list.activationIndex().?);
    list.draw(body.view(.{ .x = 8, .w = 1, .h = 1 }), &probe, Recorder.paint);
    try t.expect(list.activationIndex() == null);
    list.draw(body.view(.{ .w = 1, .h = 0 }), &probe, Recorder.paint);
    try t.expect(list.activationIndex() == null);
}

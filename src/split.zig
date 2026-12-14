//! A draggable, keyboard-adjustable divider. Keep one value in the model,
//! recalculate the areas when drawing and pass it absolute pointer events.
//! The divider is one column or row. The caller paints all three areas.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const layout_api = @import("layout.zig");
const Rect = core.Rect;
const Canvas = core.Canvas;
const Self = @This();
const limit = core.Grid.max_axis;

pub const Pane = enum { first, second };
pub const Options = struct {
    axis: layout_api.Axis = .horizontal,
    min_first: u16 = 1,
    min_second: u16 = 1,
    initial_percent: u8 = 50,
    /// When both minima and the divider do not fit, show only this pane.
    narrow: Pane = .first,
};
pub const Areas = struct { first: Rect, divider: Rect, second: Rect };
pub const Views = struct { first: Canvas, divider: Canvas, second: Canvas };

/// Save this preference across runs. 0 follows initial_percent. Otherwise
/// this is the first pane's share of the usable extent in basis points.
position: u16 = 0,
area: Rect = .{},
options: Options = .{},
painted: usize = 0,
drag_origin: ?u16 = null,

/// Restore a saved preference or pass 0 to reset. Establish a fresh layout
/// before routing another event. All other state is transient.
pub fn setPosition(self: *Self, value: u16) void {
    self.* = .{ .position = @min(value, 9999) };
}

pub fn dragging(self: Self) bool {
    return self.drag_origin != null;
}

/// Discard an in-progress drag. Useful when opening an overlay.
pub fn cancel(self: *Self) void {
    if (self.drag_origin) |saved| self.position = saved;
    self.drag_origin = null;
}

fn columns(self: Self) bool {
    return self.options.axis == .horizontal;
}

fn extent(self: Self) usize {
    return if (self.columns()) self.area.w else self.area.h;
}

fn fits(self: Self) bool {
    return self.area.w != 0 and self.area.h != 0 and
        self.extent() > @as(usize, self.options.min_first) + self.options.min_second;
}

fn clamp(self: Self, value: usize) usize {
    return std.math.clamp(value, self.options.min_first, self.extent() - 1 - self.options.min_second);
}

// A basis point is smaller than one cell even at the maximum axis (8192).
// Round both ways so a one-cell step is an exact round trip on wasm32 too.
fn cut(self: Self) usize {
    const ratio: usize = if (self.position == 0) @as(usize, self.options.initial_percent) * 100 else self.position;
    return self.clamp(((self.extent() - 1) * ratio + 5000) / 10000);
}

fn move(self: *Self, value: usize) void {
    const span = self.extent() - 1;
    const next = self.clamp(value);
    if (next != self.cut()) self.position = @intCast((next * 10000 + span / 2) / span);
}

fn part(self: Self, start: usize, length: usize) Rect {
    const a = self.area;
    return if (self.columns())
        .{ .x = a.x + start, .y = a.y, .w = length, .h = a.h }
    else
        .{ .x = a.x, .y = a.y + start, .w = a.w, .h = length };
}

/// Absolute, zero-based cells. Areas are clipped to the grid coordinate
/// space. Minima are at least one cell and percentages are clamped to 1..99.
/// Resizing or changing constraints during a drag cancels that gesture.
pub fn layout(self: *Self, area: Rect, options: Options) Areas {
    const valid = area.intersect(.{ .w = limit, .h = limit });
    var opts = options;
    opts.min_first = std.math.clamp(opts.min_first, 1, limit);
    opts.min_second = std.math.clamp(opts.min_second, 1, limit);
    opts.initial_percent = std.math.clamp(opts.initial_percent, 1, 99);
    if (!std.meta.eql(opts, self.options) or !std.meta.eql(valid, self.area)) self.cancel();
    self.options = opts;
    self.area = valid;
    self.position = @min(9999, self.position);
    const bar: usize = @intFromBool(self.fits());
    const n = self.extent();
    const first = if (bar != 0) self.cut() else if (opts.narrow == .first) n else 0;
    self.painted = first;
    return .{
        .first = self.part(0, first),
        .divider = self.part(first, bar),
        .second = self.part(first + bar, n - first - bar),
    };
}

/// Layout a canvas, including a nested canvas, without storing a grid pointer.
pub fn views(self: *Self, c: Canvas, options: Options) Views {
    const a = self.layout(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h }, options);
    return .{
        .first = child(c, a.first),
        .divider = child(c, a.divider),
        .second = child(c, a.second),
    };
}

fn child(c: Canvas, r: Rect) Canvas {
    return c.view(.{ .x = r.x - c.ox, .y = r.y - c.oy, .w = r.w, .h = r.h });
}

/// True means consumed and a redraw may be needed. Only offer keyboard
/// focus to one divider at a time. Forward releases outside the area too.
/// Focus loss and paste start roll back a drag and continue to other controls.
pub fn handle(self: *Self, event: input.Event, focused: bool) bool {
    if (!self.fits()) return false;
    switch (event) {
        .focus => |active| if (!active) self.cancel(),
        .paste_begin => self.cancel(),
        .mouse => |m| return self.pointer(m),
        .key => |key| {
            if (key.mods.ctrl or key.mods.alt) return false;
            if (key.code == .escape and self.dragging()) {
                self.cancel();
                return true;
            }
            if (!focused or self.dragging()) return false;
            const step: usize = if (key.mods.shift) 5 else 1;
            switch (key.code) {
                .home => self.move(0),
                .end => self.move(self.extent()),
                .enter => self.position = 0,
                .left, .right, .up, .down => {
                    if ((key.code == .left or key.code == .right) != self.columns()) return false;
                    const cut_at = self.cut();
                    self.move(if (key.code == .left or key.code == .up) cut_at -| step else cut_at + step);
                },
                else => return false,
            }
            return true;
        },
        else => {},
    }
    return false;
}

fn pointer(self: *Self, m: input.Mouse) bool {
    const a = self.area;
    const at = if (self.columns()) m.x -| a.x else m.y -| a.y;
    switch (m.kind) {
        .press => {
            if (m.button != .left and m.button != .middle) return false;
            self.cancel();
            // A key and a pointer event may arrive before another draw.
            // Only the divider visible in the previous frame is clickable.
            if (at != self.painted or m.x < a.x or m.y < a.y or m.x - a.x >= a.w or m.y - a.y >= a.h) return false;
            if (m.button == .middle) {
                self.position = 0;
            } else self.drag_origin = self.position;
        },
        .move, .release => {
            if (!self.dragging() or (m.button != .left and m.button != .none)) return false;
            // Hover after a lost release has no trustworthy drop position.
            if (m.kind == .move and m.button == .none) {
                self.cancel();
                return true;
            }
            self.move(at);
            if (m.kind == .release) self.drag_origin = null;
        },
    }
    return true;
}

const t = std.testing;

fn mouse(kind: input.MouseKind, x: usize, y: usize) input.Event {
    return .{ .mouse = .{ .kind = kind, .button = .left, .x = x, .y = y } };
}

test "every span rounds a one-cell adjustment without accumulating drift" {
    var split = Self{};
    for (3..limit + 1) |w| {
        const origin = split.layout(.{ .w = w, .h = 2 }, .{}).first.w;
        try t.expect(split.handle(.{ .key = .{ .code = .right } }, true));
        const new = split.layout(.{ .w = w, .h = 2 }, .{});
        try t.expectEqual(@min(origin + 1, w - 2), new.first.w);
        try t.expectEqual(w, new.first.w + new.divider.w + new.second.w);
        if (origin != new.first.w) {
            try t.expect(split.handle(.{ .key = .{ .code = .left } }, true));
            try t.expectEqual(origin, split.layout(.{ .w = w, .h = 2 }, .{}).first.w);
        }
        // Reset the preferred share to avoid measuring only an edge for even widths.
        split.setPosition(0);
    }
}

test "nested canvases use absolute pointer coordinates, clamp drags and restore preferences" {
    var g = try core.Grid.init(t.allocator, 64, 16);
    defer g.deinit();
    const parent = g.canvas().view(.{ .x = 5, .y = 2, .w = 41, .h = 10 });
    const opts = Options{ .min_first = 8, .min_second = 12, .initial_percent = 40, .narrow = .second };
    var s = Self{};
    try t.expect(!s.handle(mouse(.press, 0, 0), true));
    const a = s.views(parent, opts);
    try t.expectEqual(16, a.first.w);
    try t.expectEqual(21, a.divider.ox);
    try t.expectEqual(22, a.second.ox);
    try t.expect(!s.handle(.{ .key = .{ .code = .right } }, false));
    try t.expect(!s.handle(.{ .key = .{ .code = .up } }, true));
    try t.expect(s.handle(.{ .key = .{ .code = .right, .mods = .{ .shift = true } } }, true));
    try t.expectEqual(5250, s.position);
    try t.expect(!s.handle(mouse(.press, 26, 5), false)); // not painted yet
    const adjusted = s.views(parent, opts);
    try t.expectEqual(26, adjusted.divider.ox);
    try t.expect(!s.handle(mouse(.press, 26, 12), false));
    var hover = mouse(.move, 0, 0);
    hover.mouse.button = .none;
    var release = hover;
    release.mouse.kind = .release;
    for ([_]input.Event{ .{ .key = .{ .code = .escape } }, .{ .focus = false }, .paste_begin, hover }) |cancel_event| {
        try t.expect(s.handle(mouse(.press, 26, 5), false));
        try t.expect(s.handle(mouse(.move, std.math.maxInt(usize), 0), false));
        try t.expect(s.dragging());
        try t.expectEqual(7000, s.position);
        try t.expectEqual(28, s.views(parent, opts).first.w);
        try t.expectEqual(cancel_event == .key or cancel_event == .mouse, s.handle(cancel_event, false));
        try t.expect(!s.dragging());
        try t.expect(!s.handle(hover, false));
        try t.expect(!s.handle(release, false));
        try t.expectEqual(5250, s.position);
        try t.expectEqualDeep(adjusted, s.views(parent, opts));
    }
    try t.expect(s.handle(mouse(.press, 26, 5), false));
    try t.expect(s.handle(mouse(.move, 0, 5), false));
    const narrow = s.views(parent.view(.{ .w = 20, .h = 10 }), opts);
    try t.expect(!s.dragging());
    try t.expectEqual(0, narrow.divider.w);
    try t.expectEqual(20, narrow.second.w);
    try t.expect(!s.handle(mouse(.release, 0, 0), false));
    try t.expectEqualDeep(adjusted, s.views(parent, opts));
    try t.expect(s.handle(mouse(.press, 26, 5), false));
    try t.expect(s.handle(release, false));
    try t.expect(!s.dragging());
    try t.expectEqual(8, s.views(parent, opts).first.w);
    try t.expect(s.handle(.{ .key = .{ .code = .enter } }, true));
    try t.expectEqual(0, s.position);
    try t.expectEqualDeep(a, s.views(parent, opts));
}

test "rows, collapsed panes, saved position and zero area" {
    var split = Self{};
    var opts = Options{ .axis = .vertical, .min_first = 2, .min_second = 2 };
    const main = Rect{ .x = 10, .y = 10, .w = 3, .h = 21 };
    split.setPosition(7500);
    const parts = split.layout(main, opts);
    try t.expectEqual(15, parts.first.h);
    try t.expectEqual(25, parts.divider.y);
    try t.expectEqual(26, parts.second.y);
    try t.expect(split.handle(mouse(.press, 12, 25), false));
    try t.expect(split.handle(mouse(.move, 16, 3), false));
    try t.expectEqual(1000, split.position);
    try t.expect(split.handle(mouse(.release, 16, 9999), false));
    try t.expectEqual(9000, split.position);
    try t.expect(!split.handle(.{ .key = .{ .code = .left } }, true));
    try t.expect(!split.handle(.{ .key = .{ .code = .down, .mods = .{ .ctrl = true } } }, true));
    try t.expect(split.handle(.{ .key = .{ .code = .up } }, true));
    try t.expectEqual(8500, split.position);
    try t.expect(split.handle(.{ .key = .{ .code = .home } }, true));
    try t.expectEqual(1000, split.position);
    try t.expect(split.handle(.{ .key = .{ .code = .end } }, true));
    try t.expectEqual(9000, split.position);
    try t.expectEqual(3, split.layout(.{ .w = 20, .h = 3 }, opts).first.h);
    try t.expect(!split.handle(.{ .key = .{ .code = .home } }, true));
    try t.expectEqual(9000, split.position);
    const tiny = split.layout(.{}, opts);
    try t.expectEqual(0, tiny.first.w + tiny.divider.w + tiny.second.w);
    opts.min_first = 0;
    opts.initial_percent = 255;
    const large = split.layout(.{ .x = 8200, .y = 13, .w = std.math.maxInt(usize), .h = 12000 }, opts);
    try t.expectEqual(0, large.divider.w);
    try t.expectEqual(8192, large.first.y + large.first.h);
}

test "randomized constraints never overlap, lose cells or rewrite user preferences" {
    var prng = std.Random.DefaultPrng.init(0x0000_7180);
    const r = prng.random();
    for (0..10000) |_| {
        const rect = Rect{ .x = r.uintLessThan(usize, 2048), .y = r.uintLessThan(usize, 2048), .w = r.uintLessThan(usize, 5000), .h = r.uintLessThan(usize, 6000) };
        const opts = Options{
            .min_first = r.intRangeAtMost(u16, 1, 2000),
            .min_second = r.intRangeAtMost(u16, 1, 2000),
            .axis = if (r.boolean()) .horizontal else .vertical,
            .narrow = if (r.boolean()) .first else .second,
        };
        const position = r.uintLessThan(u16, 10000);
        var split = Self{ .position = position };
        const parts = split.layout(rect, opts);
        try t.expectEqual(position, split.position);
        var next = if (split.columns()) rect.x else rect.y;
        for ([_]Rect{ parts.first, parts.divider, parts.second }) |part_rect| {
            try t.expectEqualDeep(part_rect, rect.intersect(part_rect));
            try t.expectEqual(next, if (split.columns()) part_rect.x else part_rect.y);
            next += if (split.columns()) part_rect.w else part_rect.h;
        }
        try t.expectEqual(if (split.columns()) rect.x + rect.w else rect.y + rect.h, next);
        if (split.fits()) {
            try t.expect(split.painted >= opts.min_first);
            try t.expect(split.extent() - split.painted > opts.min_second);
            try t.expectEqual(1, if (split.columns()) parts.divider.w else parts.divider.h);
        } else try t.expectEqualDeep(rect, if (opts.narrow == .first) parts.first else parts.second);
    }
}

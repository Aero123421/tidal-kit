//! One-dimensional selection for a regularly sampled trace. Retains only
//! indices and hit geometry. Keep one Brush per independent source timeline.
//!
//!     var brush = ui.trace.Brush{};
//!     // Each frame, before handling input
//!     _ = brush.draw(canvas, samples, .{});
//!     // Another lane can use .{ .highlight = brush.range() }.
//!     // Route absolute events, including captured drags outside the plot.
//!     switch (brush.handle(event)) {
//!         .ignored => if (!brush.dragging() and event == .key and event.key.code == .enter) {
//!             if (brush.range()) |r| return zoom(r);
//!         },
//!         .preview, .changed, .cancelled => return .redraw,
//!     }
//!
//! Slice samples[r.first..r.end] for a committed range r. When changing
//! the source or zooming, reset the brush or map indices into the new slice.
const std = @import("std");
const trace = @import("trace.zig");
const input = @import("input.zig");
const Canvas = @import("core.zig").Canvas;
const Range = trace.Range;
const Brush = @This();

pub const Result = enum {
    ignored,
    /// Pointer capture started or continued. No selection is committed yet.
    preview,
    /// A navigation key or release committed a selection.
    changed,
    /// The previous selection was restored.
    cancelled,
};

const Ends = struct { anchor: usize, head: usize };
const Drag = struct { saved: ?Ends, origin: Range, pixel_width: u16 };

plot: trace.Plot = .{},
ends: ?Ends = null,
drag: ?Drag = null,

/// Current half-open source range, including a live drag preview.
pub fn range(b: *const Brush) ?Range {
    const s = b.ends orelse return null;
    return .{ .first = @min(s.anchor, s.head), .end = @max(s.anchor, s.head) + 1 };
}

/// Active sample. Shift extends from the opposite end, even across the anchor.
pub fn cursor(b: *const Brush) ?usize {
    return if (b.ends) |s| s.head else null;
}

pub fn dragging(b: *const Brush) bool {
    return b.drag != null;
}

/// After sync or draw, replace the selection with the intersection of
/// [first, end) and the current source. Null or an empty range clears it.
pub fn set(b: *Brush, selection: ?Range) void {
    b.setDirectional(selection, false);
}

/// Use reverse to keep the active end on the first sample after rebasing a
/// right-to-left drag into another window. Shift+arrows extend from that end.
pub fn setDirectional(b: *Brush, selection: ?Range, reverse: bool) void {
    b.drag = null;
    b.ends = null;
    const r = selection orelse return;
    const end = @min(r.end, b.plot.count);
    if (r.first >= end) return;
    b.ends = if (reverse) .{ .anchor = end - 1, .head = r.first } else .{ .anchor = r.first, .head = end - 1 };
}

/// Call on lost capture, focus transfer, or a change of source identity.
pub fn cancel(b: *Brush) Result {
    const d = b.drag orelse return .ignored;
    b.drag = null;
    b.ends = d.saved;
    return .cancelled;
}

/// Publish current hit geometry before painting a custom lane. Changing
/// bounds or count rolls back a preview. Resizing preserves committed indices,
/// clamping both ends on shrink. Changes to the vertical scale do not move time.
pub fn sync(b: *Brush, plot: trace.Plot) ?Range {
    if (plot.count != b.plot.count or !std.meta.eql(plot.area, b.plot.area)) _ = b.cancel();
    b.plot = plot;
    if (plot.count == 0) {
        b.ends = null;
    } else if (b.ends) |*s| {
        s.anchor = @min(s.anchor, plot.count - 1);
        s.head = @min(s.head, plot.count - 1);
    }
    return b.range();
}

/// Update hit geometry and draw. The brush supplies options.highlight.
pub fn draw(b: *Brush, c: Canvas, values: []const f32, options: trace.Options) trace.Plot {
    var opts = options;
    opts.highlight = b.sync(trace.Plot.init(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h }, values.len, null));
    b.plot = trace.draw(c, values, opts);
    return b.plot;
}

/// Left/Right collapse a range to that edge, then step by one. Home/End
/// select the bounds. Page keys move by a tenth of the source, rounded up.
/// Shift extends. Escape rolls back a drag and otherwise belongs to the host.
/// A left press selects a whole sample bucket (a dot column with pixel
/// reports, a cell otherwise). A drag includes both endpoint buckets. Pixel
/// width changes cancel the gesture. Navigation abandons an active preview.
pub fn handle(b: *Brush, event: input.Event) Result {
    if (b.plot.count == 0 or b.plot.area.w == 0 or b.plot.area.h == 0) return .ignored;
    return switch (event) {
        .focus => |focused| if (!focused) b.cancel() else .ignored,
        .key => |k| b.key(k),
        .mouse => |m| b.pointer(m),
        else => .ignored,
    };
}

fn key(b: *Brush, k: input.Key) Result {
    if (k.mods.ctrl or k.mods.alt) return .ignored;
    switch (k.code) {
        .escape => return if (!k.mods.shift) b.cancel() else .ignored,
        .left, .right, .home, .end, .page_up, .page_down => {},
        else => return .ignored,
    }
    _ = b.cancel();
    const last = b.plot.count - 1;
    const page = last / 10 + 1;
    const old = b.ends orelse {
        const start: usize = switch (k.code) {
            .left, .page_up, .end => last,
            else => 0,
        };
        b.ends = .{ .anchor = start, .head = start };
        return .changed;
    };
    const collapse = !k.mods.shift and old.head != old.anchor;
    const next = switch (k.code) {
        .home => 0,
        .end => last,
        .page_up => old.head -| page,
        .page_down => @min(last, old.head +| page),
        .left => if (collapse) @min(old.head, old.anchor) else old.head -| 1,
        .right => if (collapse) @max(old.head, old.anchor) else @min(last, old.head + 1),
        else => unreachable,
    };
    b.ends = .{ .anchor = if (k.mods.shift) old.anchor else next, .head = next };
    return .changed;
}

fn pixelWidth(m: input.Mouse) u16 {
    const p = m.pixel orelse return 0;
    if (p.cell_w < 2 or p.cell_h == 0 or p.x / p.cell_w != m.x) return 0;
    return p.cell_w;
}

// Holding beyond the left/right edge includes the outermost dot. Captured
// motion may cross lanes vertically without changing the selected time.
fn hit(b: *const Brush, m: input.Mouse, width: u16) Range {
    const a = b.plot.area;
    const x = std.math.clamp(m.x, a.x, a.x + a.w - 1);
    if (width == 0) return b.plot.at(x, a.y).?;
    const right = m.x > x or (m.x == x and m.pixel.?.x % width >= width / 2);
    return b.plot.dotAt(2 * x + @as(usize, @intFromBool(right)), 4 * a.y).?;
}

fn pointer(b: *Brush, m: input.Mouse) Result {
    const width = pixelWidth(m);
    if (m.kind == .press) {
        if (m.button != .left) return .ignored;
        const rollback = b.cancel();
        if (m.mods.ctrl or m.mods.alt or b.plot.at(m.x, m.y) == null) return rollback;
        const anchor = if (m.mods.shift and b.ends != null) b.ends.?.anchor else null;
        const origin = if (anchor) |i| Range{ .first = i, .end = i + 1 } else b.hit(m, width);
        b.drag = .{ .saved = b.ends, .origin = origin, .pixel_width = width };
    } else {
        if (b.drag == null) return .ignored;
        if (m.button == .none and m.kind == .move) return b.cancel();
        if (m.button != .left and m.button != .none) return .ignored;
        if (width != b.drag.?.pixel_width) return b.cancel();
    }
    const origin = b.drag.?.origin;
    const target = b.hit(m, width);
    b.ends = if (target.first < origin.first)
        .{ .anchor = origin.end - 1, .head = target.first }
    else
        .{ .anchor = origin.first, .head = target.end - 1 };
    if (m.kind != .release) return .preview;
    b.drag = null;
    return .changed;
}

fn sendKey(b: *Brush, code: input.Code, shift: bool) Result {
    return b.handle(.{ .key = .{ .code = code, .mods = .{ .shift = shift } } });
}

fn mouse(kind: input.MouseKind, x: usize) input.Event {
    return .{ .mouse = .{ .kind = kind, .button = .left, .x = x, .y = 2 } };
}

fn check(b: *const Brush, first: usize, end: usize, head: usize) !void {
    try std.testing.expectEqual(Range{ .first = first, .end = end }, b.range().?);
    try std.testing.expectEqual(head, b.cursor().?);
}

test "brush selects whole buckets in both directions and adjusts exact samples" {
    const t = std.testing;
    var b = Brush{};
    const p = trace.Plot.init(.{ .x = 3, .y = 1, .w = 10, .h = 2 }, 100, null);
    _ = b.sync(p);
    try t.expect(b.handle(mouse(.press, 2)) == .ignored and b.range() == null);
    try t.expect(b.handle(mouse(.press, 5)) == .preview);
    try check(&b, 20, 30, 29);
    try t.expect(b.handle(mouse(.move, 8)) == .preview);
    try check(&b, 20, 60, 59);
    _ = b.sync(p);
    try t.expect(b.handle(mouse(.release, 3)) == .changed and !b.dragging());
    try check(&b, 0, 30, 0);
    _ = sendKey(&b, .right, false);
    try check(&b, 29, 30, 29);
    _ = sendKey(&b, .right, false);
    _ = sendKey(&b, .page_up, true);
    try check(&b, 20, 31, 20);
    _ = sendKey(&b, .end, true);
    try check(&b, 30, 100, 99);
    _ = sendKey(&b, .left, false);
    try check(&b, 30, 31, 30);
    var extend = mouse(.press, 4);
    extend.mouse.mods.shift = true;
    _ = b.handle(extend);
    try check(&b, 10, 31, 10);
    var release = mouse(.release, std.math.maxInt(usize));
    release.mouse.button = .none;
    release.mouse.y = 0;
    _ = b.handle(release);
    try check(&b, 30, 100, 99);
    try t.expect(sendKey(&b, .escape, false) == .ignored and sendKey(&b, .enter, false) == .ignored);
    try t.expect(b.handle(.{ .key = .{ .code = .left, .mods = .{ .ctrl = true } } }) == .ignored);
    _ = sendKey(&b, .home, true);
    try check(&b, 0, 31, 0);
}

test "brush draws live previews, rolls back on blur and resize, and ignores stale releases" {
    const t = std.testing;
    var grid = try @import("core.zig").Grid.init(t.allocator, 12, 4);
    defer grid.deinit();
    const c = grid.canvas();
    const samples = [_]f32{1} ** 10;
    var b = Brush{};
    _ = b.draw(c, &samples, .{});
    b.set(.{ .first = 4, .end = 10 });
    const press = mouse(.press, 0);
    const release = mouse(.release, 11);
    var hover = mouse(.move, 20);
    hover.mouse.button = .none;
    for ([_]input.Event{ .{ .focus = false }, .{ .key = .{ .code = .escape } }, hover }) |abort| {
        _ = b.handle(press);
        _ = b.draw(c, &samples, .{});
        try t.expect(c.get(0, 2).style.attrs.reverse and !c.get(11, 2).style.attrs.reverse);
        try t.expect(b.handle(abort) == .cancelled);
        try t.expect(!b.dragging() and b.handle(hover) == .ignored);
        try t.expect(b.handle(release) == .ignored);
        try check(&b, 4, 10, 9);
    }
    _ = b.handle(press);
    _ = b.draw(c.view(.{ .x = 1, .w = 11, .h = 4 }), &samples, .{});
    try t.expect(b.handle(release) == .ignored and c.get(11, 2).style.attrs.reverse);
    try check(&b, 4, 10, 9);
    _ = b.handle(mouse(.press, 1));
    _ = b.draw(c.view(.{ .x = 1, .w = 11, .h = 4 }), samples[0..7], .{});
    try check(&b, 4, 7, 6);
    try t.expect(!b.dragging());
    _ = b.handle(press);
    _ = b.draw(c.view(.{ .w = 0, .h = 3 }), &samples, .{});
    try t.expect(sendKey(&b, .home, false) == .ignored);
    try check(&b, 4, 7, 6);
    _ = b.draw(c, &.{}, .{});
    try t.expect(b.range() == null and b.handle(press) == .ignored);
}

test "brush uses pixel halves, rolls back stale units, and lets navigation interrupt" {
    const t = std.testing;
    var b = Brush{};
    _ = b.sync(trace.Plot.init(.{ .x = 2, .y = 2, .w = 4, .h = 1 }, 80, null));
    var ev = mouse(.press, 2);
    ev.mouse.pixel = .{ .x = 20, .y = 32, .cell_w = 8, .cell_h = 16 };
    try t.expect(b.handle(ev) == .preview);
    try check(&b, 10, 20, 19);
    ev.mouse.kind = .release;
    ev.mouse.pixel.?.x = 19;
    try t.expect(b.handle(ev) == .changed);
    try check(&b, 0, 20, 0);
    ev.mouse.kind = .press;
    _ = b.handle(ev);
    try check(&b, 0, 10, 9);
    try t.expect(b.handle(mouse(.release, 2)) == .cancelled);
    try check(&b, 0, 20, 0);
    _ = b.handle(mouse(.press, 5));
    _ = sendKey(&b, .right, false);
    try check(&b, 19, 20, 19);
    try t.expect(b.handle(mouse(.release, 2)) == .ignored);
}

test "brush randomized source ranges, reversed drags and stale geometry" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(76912);
    const rand = prng.random();
    var b = Brush{};
    for (0..600) |i| {
        const width = rand.intRangeAtMost(usize, 1, 62);
        const count: usize = switch (i % 4) {
            0 => 1,
            1 => rand.intRangeAtMost(usize, 1, width),
            2 => rand.intRangeAtMost(usize, width, 2000),
            else => std.math.maxInt(usize),
        };
        var p = trace.Plot.init(.{ .x = 3, .y = 2, .w = width, .h = 1 }, count, null);
        _ = b.sync(p);
        _ = sendKey(&b, .end, false);
        _ = sendKey(&b, .page_down, true);
        try check(&b, count - 1, count, count - 1);
        const start = 3 + rand.uintLessThan(usize, width);
        const finish = rand.uintLessThan(usize, width + 6);
        const first = p.at(start, 2).?;
        const last = p.at(std.math.clamp(finish, 3, width + 2), 2).?;
        _ = b.handle(mouse(.press, start));
        _ = b.handle(mouse(.move, finish));
        const expected = Range{ .first = @min(first.first, last.first), .end = @max(first.end, last.end) };
        try t.expectEqual(expected, b.range().?);
        p.extent = .{ .min = -100, .max = 10 };
        const moved = rand.boolean();
        if (moved) p.area.x += 1;
        _ = b.sync(p);
        const release = b.handle(mouse(.release, finish));
        if (moved) {
            try t.expect(release == .ignored);
            try check(&b, count - 1, count, count - 1);
        } else {
            try t.expect(release == .changed);
            try t.expectEqual(expected, b.range().?);
        }
    }
}

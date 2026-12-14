//! All persistent editor state. Pixel and cell renderers report their last
//! visible geometry here. A complete drag occupies a single undo slot.
const std = @import("std");
const ui = @import("tidal");
const Curve = @import("ease_curve.zig");
const Plot = @import("ease_plot.zig");
const paint = @import("ease_paint.zig");
const Model = @This();
const Action = ui.app.Action;
const Settings = Curve.Settings;
const Mouse = ui.input.Mouse;
const Transition = ui.motion.Transition;
const Focus = enum(u2) { a, b, duration, time };
const History = struct {
    items: [32]Settings = undefined,
    len: usize = 0,

    fn push(h: *History, entry: Settings) void {
        if (h.len == h.items.len) {
            std.mem.copyForwards(Settings, h.items[0 .. h.len - 1], h.items[1..]);
            h.len -= 1;
        }
        h.items[h.len] = entry;
        h.len += 1;
    }

    fn pop(h: *History) ?Settings {
        if (h.len == 0) return null;
        h.len -= 1;
        return h.items[h.len];
    }
};

const Drag = struct {
    before: Settings,
    time: u32,
    origin: ui.image.Viewport.Position,
    control: Focus,
    scale: ?[2]u16,
};
pub const Shortcut = enum {
    tab,
    play,
    css,
    help,
    quit,
    presets,
    history,
    reset,

    fn key(self: Shortcut) ?ui.input.Key {
        return switch (self) {
            .tab => .{ .code = .tab },
            .play => .{ .code = .char, .cp = ' ' },
            .help => .{ .code = .char, .cp = '?' },
            .quit => .{ .code = .char, .cp = 'q' },
            .reset => .{ .code = .char, .cp = 'r' },
            .css => .{ .code = .enter },
            .presets, .history => null, // Reminders for several keys.
        };
    }
};

pub const Layout = struct {
    bounds: ui.Rect = .{},
    shortcuts: std.EnumArray(Shortcut, ui.Rect) = .initFill(.{}),
    playing: bool = false,
    plot: ?Plot = null,
    choices: [Curve.presets.len]ui.Rect = @splat(.{}),
    handles: [2]ui.Rect = @splat(.{}),
    duration: ui.Rect = .{},
    time: ui.Rect = .{},
    play: ui.Rect = .{},
};

allocator: std.mem.Allocator,
pixels: std.ArrayListUnmanaged(u8) = .empty,
initial: Settings,
curve: Curve,
duration: ui.Slider,
time: ui.Slider,
layout: Layout = .{},
focus: Focus = .a,
past: History = .{},
future: History = .{},
drag: ?Drag = null,
pressed: ?Shortcut = null,
before_slider: ?Settings = null,
playing: bool = false,
playback: ?Transition = null,
accepted: bool = false,
help: bool = false,
help_offset: usize = 0,
help_page: usize = 1,

pub fn init(allocator: std.mem.Allocator, options: Settings) Model {
    return .{
        .allocator = allocator,
        .initial = options,
        .curve = options.curve,
        .duration = ui.Slider.init(2450, options.duration - 50, 100) catch unreachable,
        .time = ui.Slider.init(1000, 400, 100) catch unreachable,
    };
}

pub fn deinit(m: *Model) void {
    m.pixels.deinit(m.allocator);
}

pub fn settings(m: *const Model) Settings {
    return .{ .curve = m.curve, .duration = m.duration.value + 50 };
}

pub fn progress(m: *const Model) f64 {
    return m.time.fraction();
}

pub fn value(m: *const Model) f64 {
    return m.curve.timing().at(m.progress());
}

fn stop(m: *Model) void {
    m.playback = null;
    m.playing = false;
}

fn play(m: *Model) void {
    if (m.playing) return m.stop();
    m.playing = true;
    m.playback = null;
}

fn change(m: *Model, previous: Settings) void {
    if (std.meta.eql(previous, m.settings())) return;
    m.past.push(previous);
    m.future.len = 0;
}

fn restore(m: *Model, data: Settings) void {
    m.stop();
    m.curve = data.curve;
    m.duration.set(data.duration - 50) catch unreachable;
}

fn undo(m: *Model, redo: bool) void {
    const old, const next = if (redo) .{ &m.future, &m.past } else .{ &m.past, &m.future };
    const entry = old.pop() orelse return;
    next.push(m.settings());
    m.restore(entry);
}

fn preset(m: *Model, index: usize) void {
    m.stop();
    const before = m.settings();
    m.curve = Curve.presets[index].curve;
    m.change(before);
}

fn interrupt(m: *Model) bool {
    if (m.drag) |drag| {
        m.restore(drag.before);
        m.time.set(drag.time) catch unreachable;
        m.drag = null;
        return true;
    }
    m.before_slider = null;
    return m.duration.cancel() == .cancelled or m.time.cancel() == .cancelled;
}

/// Call after measurement, before paint. A capture cannot outlive its
/// transform. Resizing a rail also cancels the gesture without an undo.
pub fn sync(m: *Model, layout: Layout) void {
    if (!std.meta.eql(layout.bounds, m.layout.bounds) or layout.playing != m.layout.playing) m.pressed = null;
    if (m.drag != null and !std.meta.eql(layout.plot, m.layout.plot)) _ = m.interrupt();
    if (m.duration.sync(layout.duration, .horizontal) == .cancelled) m.before_slider = null;
    _ = m.time.sync(layout.time, .horizontal);
    m.layout = layout;
}

fn hit(r: ui.Rect, mouse: Mouse) bool {
    return mouse.x >= r.x and mouse.x - r.x < r.w and mouse.y >= r.y and mouse.y - r.y < r.h;
}

fn scale(mouse: Mouse) ?[2]u16 {
    return if (mouse.pixel) |p| .{ p.cell_w, p.cell_h } else null;
}

fn scrub(m: *Model, plot: Plot, pos: ui.image.Viewport.Position) void {
    m.time.set(plot.timeAt(pos)) catch unreachable;
}

fn move(m: *Model, mouse: Mouse, drag: Drag) Action {
    const release = mouse.kind == .release and (mouse.button == .left or mouse.button == .none);
    if (!release and !(mouse.kind == .move and mouse.button == .left)) return .ignore;
    const plot = m.layout.plot orelse return .ignore;
    if (!std.meta.eql(scale(mouse), drag.scale)) {
        _ = m.interrupt();
        return .redraw;
    }
    const pos = plot.map.pointer(mouse, .clamp) orelse return .ignore;
    switch (drag.control) {
        .a => m.curve.a = plot.move(drag.before.curve.a, drag.origin, pos, mouse.mods.shift),
        .b => m.curve.b = plot.move(drag.before.curve.b, drag.origin, pos, mouse.mods.shift),
        .time => m.scrub(plot, pos),
        .duration => unreachable,
    }
    if (release) {
        m.drag = null;
        m.change(drag.before);
    }
    return .redraw;
}

fn adjust(m: *Model, control: Focus, ev: ui.input.Event) Action {
    const rail = if (control == .time) &m.time else &m.duration;
    const before = m.settings();
    const result = rail.handle(ev);
    if (result == .ignored) return .ignore;
    m.stop();
    m.focus = control;
    if (control == .duration) switch (result) {
        .preview => if (m.before_slider == null) {
            m.before_slider = before;
        },
        .changed => {
            m.change(m.before_slider orelse before);
            m.before_slider = null;
        },
        .cancelled => m.before_slider = null,
        .ignored => unreachable,
    };
    return .redraw;
}

fn pointer(m: *Model, mouse: Mouse) Action {
    // A new left press after a missed release starts a fresh gesture.
    const cancelled = mouse.kind == .press and mouse.button == .left and m.interrupt();
    if (cancelled) m.layout.shortcuts = .initFill(.{});
    const action = m.route(mouse);
    return if (cancelled and action == .ignore) .redraw else action;
}

fn route(m: *Model, mouse: Mouse) Action {
    if (m.drag) |d| return m.move(mouse, d);
    if (m.time.dragging()) return m.adjust(.time, .{ .mouse = mouse });
    if (m.duration.dragging()) return m.adjust(.duration, .{ .mouse = mouse });
    if (mouse.kind != .press) return .ignore;
    if (hit(m.layout.time, mouse)) return m.adjust(.time, .{ .mouse = mouse });
    if (hit(m.layout.duration, mouse)) return m.adjust(.duration, .{ .mouse = mouse });
    if (mouse.button != .left) return .ignore;
    for (std.enums.values(Shortcut)) |item| {
        if (hit(m.layout.shortcuts.get(item), mouse) and item.key() != null) {
            m.pressed = item;
            return .redraw;
        }
    }
    for (m.layout.choices, 0..) |r, i| if (hit(r, mouse)) {
        m.preset(i);
        return .redraw;
    };
    for (m.layout.handles, 0..) |r, i| if (hit(r, mouse)) {
        m.focus = if (i == 0) .a else .b;
        return .redraw;
    };
    if (hit(m.layout.play, mouse)) {
        m.play();
        return .redraw;
    }
    const plot = m.layout.plot orelse return .ignore;
    const pos = plot.map.pointer(mouse, .inside) orelse return .ignore;
    const a = plot.hit(pos, m.curve.a) orelse std.math.inf(f64);
    const b = plot.hit(pos, m.curve.b) orelse std.math.inf(f64);
    m.stop();
    m.focus = if (std.math.isInf(a) and std.math.isInf(b)) .time else if (a < b or (a == b and m.focus == .a)) .a else .b;
    m.drag = .{ .before = m.settings(), .origin = pos, .control = m.focus, .time = m.time.value, .scale = scale(mouse) };
    if (m.focus == .time) m.scrub(plot, pos);
    return .redraw;
}

fn nudge(m: *Model, key: ui.input.Key) Action {
    const delta: i16 = if (key.mods.alt) 1 else if (key.mods.shift) 100 else 10;
    const before = m.settings();
    const control = if (m.focus == .a) &m.curve.a else &m.curve.b;
    control.* = switch (key.code) {
        .left => control.move(-delta, 0),
        .right => control.move(delta, 0),
        .up => control.move(0, delta),
        .down => control.move(0, -delta),
        else => return .ignore,
    };
    m.stop();
    m.change(before);
    return .redraw;
}

fn keyEvent(m: *Model, key: ui.input.Key) Action {
    if (key.mods.ctrl) return .ignore;
    const dragging = m.drag != null or m.duration.dragging() or m.time.dragging();
    if (dragging) {
        if (key.code != .escape and key.code != .tab) return .ignore;
        _ = m.interrupt();
        if (key.code == .escape) return .redraw;
    }
    if (m.help) {
        const last = paint.help_lines.len -| m.help_page;
        switch (key.code) {
            .escape, .enter => m.help = false,
            .char => if (key.cp == '?' or key.cp == 'q') {
                m.help = false;
            } else return .ignore,
            .up => m.help_offset -|= 1,
            .down => m.help_offset = @min(last, m.help_offset + 1),
            .page_up => m.help_offset -|= m.help_page,
            .page_down => m.help_offset = @min(last, m.help_offset + m.help_page),
            .home => m.help_offset = 0,
            .end => m.help_offset = last,
            else => return .ignore,
        }
        return .redraw;
    }
    if (m.layout.plot == null) {
        if (key.mods.alt) return .ignore;
        if (key.code == .escape or (key.code == .char and key.cp == 'q')) return .quit;
        if (key.code != .char or key.cp != '?') return .ignore;
    }
    if (!key.mods.alt) switch (key.code) {
        .escape => return .quit,
        .enter => {
            m.accepted = true;
            return .quit;
        },
        .tab => m.focus = @enumFromInt(@as(u2, @intFromEnum(m.focus)) +% (if (key.mods.shift) @as(u2, 3) else 1)),
        .char => switch (key.cp) {
            '1'...'6' => m.preset(key.cp - '1'),
            'a', 'A' => m.focus = .a,
            'b', 'B' => m.focus = .b,
            'd', 'D' => m.focus = .duration,
            't', 'T' => m.focus = .time,
            'q' => return .quit,
            ' ' => m.play(),
            'u', 'U' => m.undo(key.cp == 'U'),
            'r' => {
                const before = m.settings();
                m.restore(m.initial);
                m.change(before);
                m.time.set(400) catch unreachable;
            },
            '[' => return m.adjust(.time, .{ .key = .{ .code = .left, .mods = .{ .shift = true } } }),
            ']' => return m.adjust(.time, .{ .key = .{ .code = .right, .mods = .{ .shift = true } } }),
            '?' => {
                m.stop();
                m.help = true;
                m.help_offset = 0;
            },
            else => return .ignore,
        },
        else => return switch (m.focus) {
            .a, .b => m.nudge(key),
            .time, .duration => m.adjust(m.focus, .{ .key = key }),
        },
    } else if (m.focus == .a or m.focus == .b) {
        return m.nudge(key);
    } else return .ignore;
    return .redraw;
}

pub fn event(m: *Model, ev: ui.input.Event) Action {
    const action = m.dispatch(ev);
    // An edit may relocate Enter between header and footer before repaint.
    if (action == .redraw and m.pressed == null) m.layout.shortcuts = .initFill(.{});
    return action;
}

fn dispatch(m: *Model, ev: ui.input.Event) Action {
    // A click must end on the same visible action. Leaving it cancels
    // permanently, even if the pointer crosses back before release.
    const pending = m.pressed;
    if (pending) |item| {
        m.pressed = null;
        if (ev == .mouse) {
            const mouse = ev.mouse;
            if (hit(m.layout.shortcuts.get(item), mouse)) {
                if (mouse.kind == .move and mouse.button == .left) m.pressed = item;
                if (mouse.kind == .release and (mouse.button == .left or mouse.button == .none))
                    return m.keyEvent(item.key().?);
            }
            return .redraw;
        }
        if (ev == .key and ev.key.code == .escape) return .redraw;
    }
    const result: Action = switch (ev) {
        .key => |k| m.keyEvent(k),
        .mouse => |mouse| if (!m.help) m.pointer(mouse) else .ignore,
        .focus => |focused| if (!focused) blk: {
            m.stop();
            _ = m.interrupt();
            break :blk .redraw;
        } else .ignore,
        else => .ignore,
    };
    return if (pending != null and result == .ignore) .redraw else result;
}

pub fn draw(m: *Model, c: ui.Canvas, frame: ui.app.Frame) void {
    if (!frame.focused) m.pressed = null;
    if (!paint.fits(c)) m.stop();
    if (m.playing) {
        if (m.playback == null) {
            m.playback = Transition.init(0) catch unreachable;
            m.playback.?.retarget(frame.seconds, 1000, Curve.unit(m.settings().duration), .linear) catch unreachable;
        }
        const sample = m.playback.?.sample(frame.seconds, frame.reduced_motion) catch unreachable;
        m.time.set(@intFromFloat(@round(sample.value))) catch unreachable;
        if (sample.active) {
            _ = frame.requestFrame(30);
        } else m.stop();
    }
    paint.draw(m, c, frame);
    if (!frame.focused) m.layout.shortcuts = .initFill(.{});
}

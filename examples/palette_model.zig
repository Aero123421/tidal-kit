//! A color edit is a transaction. Preview at pointer speed, then commit
//! once on release. Losing capture restores the whole starting seed.
const std = @import("std");
const ui = @import("tidal");
const Value = @import("palette_value.zig");
const Wheel = @import("palette_wheel.zig");
const paint = @import("palette_paint.zig");
const Model = @This();
const Action = ui.app.Action;
const Settings = Value.Settings;
const Format = @import("palette_export.zig").Format;
const Point = ui.image.PaneMap.Position;
const Key = ui.input.Key;
const Mouse = ui.input.Mouse;

pub const Button = enum {
    background,
    text,
    accent,
    format,
    preview,
    export_theme,
    contrast,
    repair,
    hex,
    reset,
    undo,
    redo,
    help,
    quit,
    apply,
    close,
};

pub const Layout = struct {
    bounds: ui.Rect = .{},
    wheel: ?Wheel = null,
    rail: ui.Rect = .{},
    buttons: std.EnumArray(Button, ui.Rect) = .initFill(.{}),
};

const Drag = struct {
    before: Settings,
    scale: ?[2]u16,
    origin: Point,
    grab: ?Point,
};

allocator: std.mem.Allocator,
initial: Settings,
settings: Settings,
theme: ?ui.widgets.Theme,
format: Format,
preview: ui.renderer.Mode = .rgb,
role: Value.Role = .accent,
history: ui.History(Settings, 48) = .{},
accepted: bool = false,
cache: Wheel.Cache = .{},
wire_only: bool = false,
device: ui.renderer.Mode = .rgb,
light: ui.Slider,
layout: Layout = .{},
drag: ?Drag = null,
before_light: ?Settings = null,
pressed: ?Button = null,
dialog: enum { none, hex, help } = .none,
painted: bool = false,
focused: bool = true,
editor: ui.Field = undefined,
storage: [48]u8 = undefined,
invalid: bool = false,
recovering: bool = false,
help_offset: usize = 0,
help_page: usize = 0,

pub fn init(a: std.mem.Allocator, settings: Settings, format: Format) Model {
    return .{
        .allocator = a,
        .initial = settings,
        .settings = settings,
        .theme = settings.theme() catch null,
        .format = format,
        .light = ui.Slider.init(1000, lightValue(settings.seeds[2]), 100) catch unreachable,
    };
}

pub fn deinit(m: *Model) void {
    m.cache.deinit(m.allocator);
}

pub fn seed(m: *const Model) Value.Seed {
    return m.settings.seeds[@intFromEnum(m.role)];
}

fn lightValue(s: Value.Seed) u32 {
    return @intFromFloat(@round(s.light * 1000));
}

fn syncLight(m: *Model) void {
    m.light.set(lightValue(m.seed())) catch unreachable;
}

fn restore(m: *Model, value: Settings) void {
    m.settings = value;
    m.theme = value.theme() catch null;
    m.syncLight();
}

fn change(m: *Model, value: Settings) void {
    if (m.history.commit(m.settings, value)) m.restore(value);
}

fn withSeed(m: *const Model, s: Value.Seed) Settings {
    var next = m.settings;
    next.seeds[@intFromEnum(m.role)] = s;
    return next;
}

fn adjust(m: *Model, dl: f64, dh: f64, dr: f64) Action {
    const s = m.seed();
    m.change(m.withSeed(s.change(s.light + dl, s.hue + dh, s.radius + dr)));
    return .redraw;
}

/// Cancel without consuming a spot in history or losing a redo.
fn interrupt(m: *Model) bool {
    if (m.drag) |d| {
        m.drag = null;
        m.restore(d.before);
        return true;
    }
    if (m.before_light) |before| {
        m.before_light = null;
        _ = m.light.cancel();
        m.restore(before);
        return true;
    }
    return false;
}

pub fn sync(m: *Model, layout: Layout) void {
    if (!std.meta.eql(layout.bounds, m.layout.bounds) or !std.meta.eql(layout.wheel, m.layout.wheel) or
        !std.meta.eql(layout.rail, m.layout.rail))
    {
        m.pressed = null;
        _ = m.interrupt();
    }
    _ = m.light.sync(layout.rail, .vertical);
    m.layout = layout;
}

fn hit(r: ui.Rect, mouse: Mouse) bool {
    return mouse.x >= r.x and mouse.x - r.x < r.w and mouse.y >= r.y and mouse.y - r.y < r.h;
}

fn scale(mouse: Mouse) ?[2]u16 {
    return if (mouse.pixel) |p| .{ p.cell_w, p.cell_h } else null;
}

fn seek(m: *Model, w: Wheel, p: Point) void {
    const d = m.drag.?;
    const s = d.before.seeds[@intFromEnum(m.role)];
    const value = if (d.grab) |origin| blk: {
        if (std.meta.eql(d.origin, p)) break :blk s;
        break :blk w.pick(s, .{ .x = origin.x + (p.x - d.origin.x), .y = origin.y + (p.y - d.origin.y) });
    } else w.pick(s, p);
    m.restore(m.withSeed(value));
}

fn lightEvent(m: *Model, mouse: Mouse) Action {
    switch (m.light.handle(.{ .mouse = mouse })) {
        .ignored => return .ignore,
        .cancelled => _ = m.interrupt(),
        .preview, .changed => |result| {
            // Save an owned snapshot before replacing any part of settings.
            // An orelse expression may still refer to the live settings.
            if (m.before_light == null) m.before_light = m.settings;
            const before = m.before_light.?;
            const s = before.seeds[@intFromEnum(m.role)];
            const next = if (m.light.value == lightValue(s)) s else s.change(m.light.fraction(), s.hue, s.radius);
            m.settings = m.withSeed(next);
            m.theme = m.settings.theme() catch null;
            if (result == .changed) {
                _ = m.history.commit(before, m.settings);
                m.before_light = null;
            }
        },
    }
    return .redraw;
}

fn pointer(m: *Model, mouse: Mouse) Action {
    if (m.drag != null or m.before_light != null) {
        if (mouse.kind == .press or (mouse.button != .left and !(mouse.kind == .release and mouse.button == .none))) {
            _ = m.interrupt();
            return .redraw;
        }
        if (m.drag) |d| {
            const w = m.layout.wheel.?;
            const p = w.map.pointer(mouse, .clamp);
            if (!std.meta.eql(scale(mouse), d.scale) or p == null) {
                _ = m.interrupt();
                return .redraw;
            }
            m.seek(w, p.?);
            if (mouse.kind == .release) {
                m.drag = null;
                _ = m.history.commit(d.before, m.settings);
            }
            return .redraw;
        }
        return m.lightEvent(mouse);
    }
    if (!m.painted) return .ignore;
    if (m.dialog == .hex and m.editor.dragging()) {
        if (mouse.kind == .move and mouse.button == .none) {
            m.editor.cancelDrag();
            return .redraw;
        }
        return m.fieldEvent(.{ .mouse = mouse });
    }
    if (mouse.mods.ctrl or mouse.mods.alt) return .ignore;
    if (mouse.kind == .press and mouse.button == .left) {
        for (std.enums.values(Button)) |item| {
            if (hit(m.layout.buttons.get(item), mouse)) {
                m.pressed = item;
                return .redraw;
            }
        }
    }
    if (m.dialog == .hex) return m.fieldEvent(.{ .mouse = mouse });
    if (mouse.kind != .press) return .ignore;
    if (mouse.button == .wheel_up or mouse.button == .wheel_down) {
        const up = mouse.button == .wheel_up;
        if (m.dialog == .help) return m.helpEvent(.{ .code = if (up) .up else .down });
        const step: f64 = if (mouse.mods.shift) 0.1 else 0.01;
        if (hit(m.layout.rail, mouse) or (m.layout.wheel != null and m.layout.wheel.?.map.pointer(mouse, .inside) != null))
            return m.adjust(if (up) step else -step, 0, 0);
        return .ignore;
    }
    if (m.dialog != .none or mouse.button != .left) return .ignore;
    if (hit(m.layout.rail, mouse)) return m.lightEvent(mouse);
    const wheel = m.layout.wheel orelse return .ignore;
    const p = wheel.map.pointer(mouse, .inside) orelse return .ignore;
    const grabbed = wheel.grab(m.seed(), p);
    if (!grabbed and !wheel.contains(p)) return .ignore;
    m.drag = .{
        .before = m.settings,
        .scale = scale(mouse),
        .origin = p,
        .grab = if (grabbed) wheel.location(m.seed()) else null,
    };
    m.seek(wheel, p);
    return .redraw;
}

fn openHex(m: *Model) void {
    m.dialog = .hex;
    m.painted = false;
    m.invalid = false;
    // Initialize the borrowed slices only when the model has its final address.
    m.editor = ui.Field.init(&m.storage);
    _ = m.editor.set(&Value.hex(m.seed().rgb));
    m.editor.selectBytes(0, m.editor.value().len) catch unreachable;
}

fn close(m: *Model) Action {
    m.dialog = .none;
    m.painted = false;
    return .redraw;
}

fn fieldEvent(m: *Model, ev: ui.input.Event) Action {
    switch (m.editor.handle(ev)) {
        .ignored => return .ignore,
        .cancelled => return m.close(),
        .edited => m.invalid = false,
        .moved => {},
        .rejected => m.invalid = true,
        .submitted => {
            if (!m.painted) return .ignore;
            const rgb = Value.parse(m.editor.value()) catch {
                m.invalid = true;
                return .redraw;
            };
            if (rgb != m.seed().rgb) m.change(m.withSeed(.fromRgb(rgb)));
            return m.close();
        },
    }
    return .redraw;
}

fn activate(m: *Model, b: Button) Action {
    switch (b) {
        .background, .text, .accent => {
            m.role = switch (b) {
                .background => .background,
                .text => .text,
                else => .accent,
            };
            m.syncLight();
        },
        .format => m.format = @enumFromInt((@as(usize, @intFromEnum(m.format)) + 1) % std.meta.fields(Format).len),
        .preview => m.preview = switch (m.device) {
            .mono => return .ignore,
            .indexed => if (m.preview == .mono) .indexed else .mono,
            .rgb => switch (m.preview) {
                .rgb => .indexed,
                .indexed => .mono,
                .mono => .rgb,
            },
        },
        .export_theme => {
            if (m.theme == null or !m.painted or m.dialog != .none or m.recovering) return .ignore;
            m.accepted = true;
            return .quit;
        },
        .contrast => {
            var next = m.settings;
            next.high = !next.high;
            m.change(next);
        },
        .repair => m.change(m.settings.repair()),
        .hex => m.openHex(),
        .reset => m.change(m.initial),
        .undo => m.restore(m.history.undo(m.settings) orelse return .ignore),
        .redo => m.restore(m.history.redo(m.settings) orelse return .ignore),
        .help => {
            m.dialog = .help;
            m.painted = false;
            m.help_offset = 0;
        },
        .quit => return .quit,
        .apply => return m.fieldEvent(.{ .key = .{ .code = .enter } }),
        .close => return m.close(),
    }
    return .redraw;
}

fn helpEvent(m: *Model, k: Key) Action {
    const last = paint.help_lines.len -| m.help_page;
    switch (k.code) {
        .enter, .escape, .f1 => return m.close(),
        .char => if (k.cp == '?' or k.cp == 'q') return m.close() else return .ignore,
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

fn key(m: *Model, k: Key) Action {
    if (!paint.fitsSize(m.layout.bounds.w, m.layout.bounds.h)) {
        if (k.code == .escape) return if (m.dialog == .none) .quit else m.close();
        if (m.dialog == .none and k.code == .char and k.cp == 'q') return .quit;
        return .ignore;
    }
    if (m.dialog == .hex) return m.fieldEvent(.{ .key = k });
    if (k.mods.alt or k.mods.ctrl) return .ignore;
    if (m.dialog == .help) return m.helpEvent(k);
    if (m.drag != null or m.before_light != null) {
        if (k.code != .escape and k.code != .tab) return .ignore;
        _ = m.interrupt();
        if (k.code == .escape) return .redraw;
    }
    const step: f64 = if (k.mods.shift) 10 else 1;
    switch (k.code) {
        .escape => return .quit,
        .enter => return m.activate(.export_theme),
        .tab => {
            m.role = m.role.next(k.mods.shift);
            m.syncLight();
            return .redraw;
        },
        .up => return m.adjust(0, 0, 0.01 * step),
        .down => return m.adjust(0, 0, -0.01 * step),
        .left => return m.adjust(0, -step, 0),
        .right => return m.adjust(0, step, 0),
        .page_up => return m.adjust(0.1, 0, 0),
        .page_down => return m.adjust(-0.1, 0, 0),
        .f1 => return m.activate(.help),
        .char => return switch (k.cp) {
            '1' => m.activate(.background),
            '2' => m.activate(.text),
            '3' => m.activate(.accent),
            '+', '=' => m.adjust(0.01, 0, 0),
            '-' => m.adjust(-0.01, 0, 0),
            'h' => m.activate(.contrast),
            'f' => m.activate(.format),
            'v' => m.activate(.preview),
            'x' => m.activate(.hex),
            'g' => m.activate(.repair),
            'r' => m.activate(.reset),
            'u' => m.activate(.undo),
            'U' => m.activate(.redo),
            '?' => m.activate(.help),
            'q' => .quit,
            else => .ignore,
        },
        else => return .ignore,
    }
}

fn dispatch(m: *Model, ev: ui.input.Event) Action {
    const pending = m.pressed;
    if (pending) |item| {
        m.pressed = null;
        if (ev == .mouse) {
            const mouse = ev.mouse;
            if (hit(m.layout.buttons.get(item), mouse) and !mouse.mods.ctrl and !mouse.mods.alt) {
                if (mouse.kind == .move and mouse.button == .left) m.pressed = item;
                if (mouse.kind == .release and (mouse.button == .left or mouse.button == .none))
                    return m.activate(item);
            }
            return .redraw;
        }
        if (ev == .key and ev.key.code == .escape) return .redraw;
    }
    return switch (ev) {
        .key => |k| m.key(k),
        .mouse => |mouse| m.pointer(mouse),
        .focus => |focused| blk: {
            m.focused = focused;
            if (m.dialog == .hex) _ = m.fieldEvent(ev);
            if (!focused) {
                m.painted = false;
                _ = m.interrupt();
            }
            break :blk .redraw;
        },
        .paste_begin, .paste_byte, .paste_end => blk: {
            if (ev == .paste_begin and m.dialog == .none) {
                _ = m.interrupt();
                m.openHex();
                _ = m.fieldEvent(ev);
                break :blk .redraw;
            }
            break :blk if (m.dialog == .hex) m.fieldEvent(ev) else .ignore;
        },
    };
}

pub fn event(m: *Model, ev: ui.input.Event) Action {
    if (!m.focused and ev != .focus) return .ignore;
    const pending = m.pressed;
    const action = m.dispatch(ev);
    if (action == .redraw and m.pressed == null) m.layout.buttons = .initFill(.{});
    return if (action == .ignore and pending != null) .redraw else action;
}

pub fn pasteRecovery(m: *Model, discarding: bool) void {
    m.recovering = discarding;
    if (m.dialog == .hex) {
        _ = m.editor.reject();
        m.invalid = true;
    }
}

pub fn draw(m: *Model, c: ui.Canvas, frame: ui.app.Frame) void {
    m.focused = frame.focused;
    if (!frame.focused) {
        m.pressed = null;
        _ = m.interrupt();
    }
    m.device = frame.mode;
    m.painted = paint.fitsSize(c.w, c.h) and frame.focused;
    paint.draw(m, c, frame);
}

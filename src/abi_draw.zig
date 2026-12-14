//! Shared native and WebAssembly drawing parameters.
const std = @import("std");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const design = @import("design.zig");
const Context = @import("ffi.zig").Context;

pub const Rect = extern struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,

    pub fn fromRect(r: core.Rect) Rect {
        return .{ .x = @intCast(r.x), .y = @intCast(r.y), .w = @intCast(r.w), .h = @intCast(r.h) };
    }

    pub fn area(self: Rect) core.Rect {
        return .{ .x = self.x, .y = self.y, .w = self.w, .h = self.h };
    }

    pub fn from(c: core.Canvas) Rect {
        return .{ .x = @intCast(c.ox), .y = @intCast(c.oy), .w = @intCast(c.w), .h = @intCast(c.h) };
    }
};

pub const Theme = extern struct { bg: u32, fg: u32, muted: u32, edge: u32, accent: u32, selected: u32 };

pub fn checkedState(bits: u32) ?design.State {
    if (bits > 31) return null;
    return .{
        .hovered = bits & 1 != 0,
        .selected = bits & 2 != 0,
        .focused = bits & 4 != 0,
        .pressed = bits & 8 != 0,
        .disabled = bits & 16 != 0,
    };
}

pub fn checkedPatch(fg: u32, bg: u32, opacity: u32, add: u32, remove: u32) ?core.StylePatch {
    const keep = std.math.maxInt(u32);
    if ((fg > 0xffffff and fg != keep) or (bg > 0xffffff and bg != keep) or
        opacity > 255 or (add | remove) > 63) return null;
    return .{
        .fg = if (fg == keep) null else fg,
        .bg = if (bg == keep) null else bg,
        .opacity = @as(f32, @floatFromInt(opacity)) / 255,
        .add = @bitCast(@as(u8, @intCast(add))),
        .remove = @bitCast(@as(u8, @intCast(remove))),
    };
}

/// New ABI calls reject invalid RGB components. Older calls retain their
/// established masking behavior through theme().
pub fn checkedTheme(raw: ?*const Theme) ?widgets.Theme {
    if (raw) |t| {
        inline for (std.meta.fields(Theme)) |field| {
            if (@field(t, field.name) > 0xffffff) return null;
        }
    }
    return theme(raw);
}

pub fn fromTheme(value: widgets.Theme) Theme {
    var result: Theme = undefined;
    inline for (std.meta.fields(Theme)) |field| @field(result, field.name) = @field(value, field.name);
    return result;
}

pub const Style = extern struct {
    fg: u32,
    bg: u32,
    attrs: u32,

    pub fn read(self: Style) ?core.Style {
        if (self.attrs > 63 or self.fg > 0xffffff or self.bg > 0xffffff) return null;
        return .{ .fg = self.fg, .bg = self.bg, .attrs = @bitCast(@as(u8, @intCast(self.attrs))) };
    }

    pub fn from(value: core.Style) Style {
        return .{ .fg = value.fg, .bg = value.bg, .attrs = @as(u8, @bitCast(value.attrs)) };
    }
};

pub fn theme(raw: ?*const Theme) widgets.Theme {
    const t = raw orelse return .{};
    var ret: widgets.Theme = .{};
    inline for (std.meta.fields(Theme)) |field| @field(ret, field.name) = @field(t, field.name) & 0xffffff;
    return ret;
}

pub fn canvas(ctx: ?*Context, area: ?*const Rect) ?core.Canvas {
    const r = area orelse return null;
    return (ctx orelse return null).renderer.canvas().view(r.area());
}

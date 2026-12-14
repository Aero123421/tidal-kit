//! Shared native and WebAssembly drawing parameters.
const std = @import("std");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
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

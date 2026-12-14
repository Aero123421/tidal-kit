//! Shared native and WebAssembly adapter for the shortcut row.
const std = @import("std");
const ffi = @import("ffi.zig");
const abi = @import("abi_draw.zig");
const hints = @import("hints.zig");
const failed = std.math.maxInt(u32);

const Hint = extern struct {
    key: ?[*]const u8,
    key_len: u32,
    label: ?[*]const u8,
    label_len: u32,
    compact: ?[*]const u8,
    compact_len: u32,
    priority: u32,

    fn text(ptr: ?[*]const u8, len: u32, remaining: *u32) ?[]const u8 {
        if (len == 0) return "";
        if (len > remaining.*) return null;
        remaining.* -= len;
        const bytes = (ptr orelse return null)[0..len];
        return if (std.unicode.utf8ValidateSlice(bytes)) bytes else null;
    }

    fn read(hint: Hint, remaining: *u32) ?hints.Item {
        if (hint.priority > 255 or (hint.compact == null and hint.compact_len != 0)) return null;
        return .{
            .key = text(hint.key, hint.key_len, remaining) orelse return null,
            .label = text(hint.label, hint.label_len, remaining) orelse return null,
            .compact = if (hint.compact) |str| text(str, hint.compact_len, remaining) orelse return null else null,
            .priority = @intCast(hint.priority),
        };
    }
};

const Style = extern struct {
    gap: u32,
    alignment: u32,
    pressed: u32,
    key_fg: u32,
    key_bg: u32,
    key_attrs: u32,
    label_fg: u32,
    label_bg: u32,
    label_attrs: u32,

    fn read(s: Style, count: usize) ?hints.Options {
        if (s.alignment > 2 or s.pressed > count or (s.key_attrs | s.label_attrs) > 63 or
            (s.key_fg | s.key_bg | s.label_fg | s.label_bg) > 0xffffff) return null;
        return .{
            .gap = s.gap,
            .alignment = @enumFromInt(s.alignment),
            .pressed = if (s.pressed == 0) null else s.pressed - 1,
            .key = ffi.style(s.key_fg, s.key_bg, s.key_attrs),
            .label = ffi.style(s.label_fg, s.label_bg, s.label_attrs),
        };
    }
};

const Span = extern struct { x: u32, width: u32, compact: u32 };

export fn tidal_hints(ctx: ?*ffi.Context, area: ?*const abi.Rect, raw: ?[*]const Hint, count: u32, style: ?*const Style, out: ?[*]Span) u32 {
    const rect = area orelse return failed;
    if (count > hints.max_items or (ctx == null and rect.w > @import("core.zig").Grid.max_axis)) return failed;
    const options = if (style) |s| s.read(count) orelse return failed else hints.Options{};
    var scratch: [hints.max_items]hints.Item = undefined;
    const items = scratch[0..count];
    var budget: u32 = 1 << 20;
    for (items, 0..) |*item, i| item.* = (raw orelse return failed)[i].read(&budget) orelse return failed;
    const result = if (ctx) |ui|
        hints.draw(ui.renderer.canvas().view(rect.area()), items, options) catch return failed
    else
        hints.layout(if (rect.h == 0) 0 else rect.w, items, options) catch return failed;
    if (out) |spans| {
        for (result.spans(), 0..) |s, i| spans[i] = .{ .x = s.x, .width = s.w, .compact = @intFromBool(s.compact) };
    }
    return @intCast(result.shown);
}

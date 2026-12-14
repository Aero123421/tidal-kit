//! Shared memory layout and input validation for cell and pixel bars.
//! This file does not import the renderer or export a symbol on its own.
const std = @import("std");
const abi = @import("abi_draw.zig");
const hints = @import("hints.zig");

pub const Hint = extern struct {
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

pub fn readItems(raw: ?[*]const Hint, items: []hints.Item, budget: *u32) bool {
    for (items, 0..) |*item, i| item.* = (raw orelse return false)[i].read(budget) orelse return false;
    return true;
}

pub const BarOptions = extern struct {
    variant: u32,
    alignment: u32,
    gap: u32,
    padding: u32,
    wrap: u32,
    hovered: u32,
    selected: u32,
    focused: u32,
    pressed: u32,
    disabled_lo: u32,
    disabled_hi: u32,
    overrides: u32,
    key: abi.Style,
    label: abi.Style,
    surface: abi.Style,
    divider: abi.Style,
    primary: u32,
    trailing: u32,
    separator: ?[*]const u8,
    separator_len: u32,
    reserve: ?[*]const u32,
    reserve_len: u32,

    fn index(value: u32) ?usize {
        return if (value > 0) value - 1 else null;
    }

    fn read(self: *const BarOptions, remaining: *u32) ?hints.BarOptions {
        if (self.alignment > 2 or self.wrap > 1 or self.overrides > 31) return null;
        if (self.separator == null and self.separator_len != 0) return null;
        if (self.reserve_len > hints.max_items or (self.reserve == null and self.reserve_len != 0)) return null;
        var opts = hints.BarOptions{
            .variant = std.meta.intToEnum(hints.Variant, self.variant) catch return null,
            .alignment = @enumFromInt(self.alignment),
            .gap = self.gap,
            .keep_gap = self.overrides & 16 != 0,
            .primary = index(self.primary),
            .trailing = index(self.trailing),
            .reserve = if (self.reserve) |ptr| ptr[0..self.reserve_len] else &.{},
            .padding = index(self.padding),
            .wrap = self.wrap != 0,
            .hovered = index(self.hovered),
            .selected = index(self.selected),
            .focused = index(self.focused),
            .pressed = index(self.pressed),
            .disabled = self.disabled_lo | (@as(u64, self.disabled_hi) << 32),
        };
        if (self.separator) |str| opts.separator = Hint.text(str, self.separator_len, remaining) orelse return null;
        inline for (.{ "key", "label", "surface", "divider" }, 0..) |name, shift| {
            if (self.overrides & (1 << shift) != 0)
                @field(opts, name) = @field(self, name).read() orelse return null;
        }
        return opts;
    }
};

pub const Placement = extern struct {
    bounds: abi.Rect,
    cap: abi.Rect,
    key: abi.Rect,
    label: abi.Rect,
    separator: abi.Rect,
    compact: u32,
    disabled: u32,

    fn from(p: *const hints.Placement) Placement {
        return .{
            .bounds = abi.Rect.fromRect(p.bounds),
            .cap = abi.Rect.fromRect(p.cap),
            .key = abi.Rect.fromRect(p.key),
            .label = abi.Rect.fromRect(p.label),
            .separator = abi.Rect.fromRect(p.separator),
            .compact = @intFromBool(p.compact),
            .disabled = @intFromBool(p.disabled),
        };
    }
};

pub const BarLayout = extern struct { frame: abi.Rect, variant: u32, gap: u32, padding: u32, background: u32 };

/// The decoded slices borrow only the caller's UTF-8 input.
pub fn decode(items: []hints.Item, raw: ?[*]const Hint, style: ?*const BarOptions, theme: ?*const abi.Theme) ?hints.BarOptions {
    var budget: u32 = 1 << 20;
    var options = if (style) |s| s.read(&budget) orelse return null else hints.BarOptions{};
    options.theme = abi.checkedTheme(theme) orelse return null;
    if (!readItems(raw, items, &budget)) return null;
    return options;
}

pub fn write(result: *const hints.BarLayout, slots: ?[*]Placement, out: ?*BarLayout) u32 {
    if (slots) |dest| {
        for (result.placements(), 0..) |*p, i| dest[i] = Placement.from(p);
    }
    if (out) |dest| dest.* = .{
        .frame = abi.Rect.fromRect(result.frame),
        .variant = @intFromEnum(result.variant),
        .gap = @intCast(result.gap),
        .padding = @intCast(result.padding),
        .background = result.background,
    };
    return @intCast(result.shown);
}

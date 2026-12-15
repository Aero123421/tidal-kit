//! Responsive shortcut bars. A placement is useful to both a painter and
//! an input router. It never stores a slice of an application's labels.
const std = @import("std");
const core = @import("core.zig");
const design = @import("design.zig");
const widgets = @import("widgets.zig");
const hints = @import("hints.zig");
const metrics = @import("hint_metrics.zig");
const contrast = @import("palette.zig");
const Text = []const u8;
const Rect = core.Rect;
const Style = core.Style;
const max_items = hints.max_items;
const max_axis = core.Grid.max_axis;

pub const Variant = enum(u32) { minimal, keycaps, segmented, floating, toolbar };
pub const BarError = hints.Error || error{ InvalidHeight, InvalidOptions };

pub const BarStyles = struct {
    key: Style,
    label: Style,
    surface: Style,
    divider: Style,
};

pub const BarOptions = struct {
    variant: Variant = .minimal,
    /// Null inherits the view's theme, or the default on a bare canvas.
    theme: ?widgets.Theme = null,
    alignment: widgets.Align = .left,
    /// Start a right-aligned group at this original item index. When
    /// present, preceding shortcuts stay on the left. Gaps are inert.
    trailing: ?usize = null,
    /// Preferred minimum content widths, indexed by the original item.
    /// Reserve the wider caption of a toggle to keep its neighbors still.
    /// Zero or an omitted index uses the measured width. Spare cells after
    /// each item stay inert. The group yields to visible text as needed.
    reserve: []const u32 = &.{},
    /// Emphasize the key and caption without selecting the action.
    /// Explicit key and label styles keep their ink and gain bold weight.
    primary: ?usize = null,
    /// Preferred space between targets. Zero requests the default (2).
    gap: usize = 2,
    /// Keep at least gap cells between items on the same row. When the
    /// bar fills, compact, wrap or drop an action before reducing that gap.
    /// The default allows a single cell between adjacent targets.
    keep_gap: bool = false,
    /// Cells on each side of the item. Keycaps also pad the key before
    /// a caption. The whole padded item is clickable.
    /// Automatic is zero for minimal and one for all other variants.
    padding: ?usize = null,
    /// Use additional rows of the supplied area if needed.
    wrap: bool = false,
    /// Null chooses the variant default, an empty string hides the divider.
    separator: ?Text = null,
    /// All indices refer to the original items, including hidden items.
    hovered: ?usize = null,
    selected: ?usize = null,
    focused: ?usize = null,
    pressed: ?usize = null,
    /// Bit i disables item i. Use setDisabled for a runtime index.
    disabled: u64 = 0,
    /// Optional complete styles, before hover, focus and press cues.
    key: ?Style = null,
    label: ?Style = null,
    surface: ?Style = null,
    divider: ?Style = null,

    pub fn palette(self: BarOptions) widgets.Theme {
        return self.theme orelse .{};
    }

    pub fn setDisabled(self: *BarOptions, index: usize, disabled: bool) BarError!void {
        if (index >= max_items) return error.InvalidOptions;
        const bit = @as(u64, 1) << @intCast(index);
        if (disabled) self.disabled |= bit else self.disabled &= ~bit;
    }

    pub fn isDisabled(self: BarOptions, index: usize) bool {
        return index < max_items and self.disabled & (@as(u64, 1) << @intCast(index)) != 0;
    }

    pub fn separatorText(self: BarOptions, actual: Variant) Text {
        return self.separator orelse if (actual == .segmented) "│" else "";
    }

    /// Resolve the palette for the variant actually used at this size.
    pub fn baseStyles(self: BarOptions, actual: Variant) BarStyles {
        const t = self.palette();
        const panel = actual == .segmented or actual == .toolbar;
        const surface = self.surface orelse design.style(t, if (panel) .control else .surface, .{});
        const key = switch (actual) {
            .minimal => Style{ .fg = t.fg, .bg = surface.bg, .attrs = .{ .bold = true } },
            .keycaps => design.style(t, .keycap, .{}),
            else => Style{ .fg = t.accent, .bg = surface.bg, .attrs = .{ .bold = true } },
        };
        return .{
            .surface = surface,
            .key = self.key orelse key,
            .label = self.label orelse .{ .fg = if (panel) t.fg else t.muted, .bg = surface.bg },
            .divider = self.divider orelse .{ .fg = t.muted, .bg = surface.bg },
        };
    }

    pub fn styles(self: BarOptions, actual: Variant, index: usize) BarStyles {
        var base = self.baseStyles(actual);
        const theme = self.palette();
        if (self.primary == index) {
            if (self.key == null) base.key.fg = theme.accent;
            base.key.attrs.bold = true;
            if (self.label == null) base.label.fg = theme.accent;
            base.label.attrs.bold = true;
        }
        const state = design.State{
            .disabled = self.isDisabled(index),
            .pressed = self.pressed == index,
            .focused = self.focused == index,
            .selected = self.selected == index,
            .hovered = self.hovered == index,
        };
        if (state.hovered and !state.disabled and !state.pressed and !state.focused and !state.selected) {
            // A single surface connects the key to its caption. The
            // underline still identifies the target with colors disabled.
            inline for (.{ "surface", "key", "label" }) |part| {
                const style = &@field(base, part);
                style.bg = theme.selected;
                style.fg = theme.fg;
                style.attrs.reverse = false;
            }
            base.key.attrs.underline = true;
            return base;
        }
        return .{
            .key = textStyle(theme, base.key, state),
            .label = textStyle(theme, base.label, state),
            .surface = design.apply(theme, base.surface, state),
            .divider = base.divider,
        };
    }

    fn textStyle(theme: widgets.Theme, base: Style, state: design.State) Style {
        var result = design.apply(theme, base, state);
        // A custom keycap can use the palette's muted color as its
        // background. Keep a disabled shortcut readable on that surface.
        if (state.disabled and result.bg != theme.bg and result.bg != theme.selected and
            contrast.score(result.fg, &.{result.bg}) < 4.5)
        {
            result.fg = contrast.semantic(&.{result.bg}, base.fg, theme.bg, 4.5);
            result.attrs = .{ .italic = true };
        }
        return result;
    }

    fn validate(self: BarOptions, count: usize) BarError!void {
        if (self.gap > max_axis or (self.padding orelse 0) > max_axis) return error.InvalidOptions;
        if (self.reserve.len > count) return error.InvalidOptions;
        for (self.reserve) |width| if (width > max_axis) return error.InvalidOptions;
        if (count < max_items and self.disabled >> @intCast(count) != 0) return error.InvalidOptions;
        for ([_]?usize{ self.primary, self.trailing, self.hovered, self.selected, self.focused, self.pressed }) |opt| {
            if (opt) |i| if (i >= count) return error.InvalidOptions;
        }
        inline for (std.meta.fields(widgets.Theme)) |field| {
            if (@field(self.palette(), field.name) > 0xffffff) return error.InvalidOptions;
        }
        for ([_]?Style{ self.key, self.label, self.surface, self.divider }) |opt| {
            if (opt) |s| if (s.fg > 0xffffff or s.bg > 0xffffff or s.attrs._pad != 0)
                return error.InvalidOptions;
        }
    }
};

/// All rectangles are relative to the supplied canvas. A zero-width part
/// is absent. A gap or separator is never part of an action.
pub const Placement = struct {
    bounds: Rect = .{},
    cap: Rect = .{},
    key: Rect = .{},
    label: Rect = .{},
    separator: Rect = .{},
    compact: bool = false,
    disabled: bool = false,

    pub fn labelText(self: Placement, item: hints.Item) Text {
        return if (self.compact) item.compact orelse item.label else item.label;
    }

    pub fn contains(self: Placement, x: usize, y: usize) bool {
        const b = self.bounds;
        return x >= b.x and x - b.x < b.w and y >= b.y and y - b.y < b.h;
    }
};

pub const BarLayout = struct {
    count: usize,
    shown: usize = 0,
    /// Occupied rectangle including any border. The painter replaces
    /// frame.h rows starting at row zero, including alignment space.
    frame: Rect = .{},
    variant: Variant,
    gap: usize = 0,
    padding: usize = 0,
    /// Resolved RGB underlay for a terminal image of this bar.
    background: core.Color = 0,
    slots: [max_items]Placement = @splat(.{}),

    pub fn placements(self: *const BarLayout) []const Placement {
        return self.slots[0..self.count];
    }

    /// Return the original index, skipping hidden and disabled targets.
    pub fn hit(self: *const BarLayout, x: usize, y: usize) ?usize {
        for (self.placements(), 0..) |*slot, i| {
            if (!slot.disabled and slot.contains(x, y)) return i;
        }
        return null;
    }
};

const Entry = struct {
    key: usize = 0,
    full: usize = 0,
    short: usize = 0,
    spare: usize = 0,
    form: enum { hidden, short, full } = .hidden,

    fn label(self: Entry) usize {
        return if (self.form == .short) self.short else self.full;
    }

    fn size(self: Entry, variant: Variant, padding: usize) usize {
        const text = self.label();
        if (variant == .toolbar) return @max(self.key, text) + 2 * padding;
        const caption = if (text == 0) 0 else 1 + text + if (variant == .keycaps) padding else 0;
        return self.key + 2 * padding + caption;
    }
};

const Lines = struct {
    line: [max_items]usize = undefined,
    width: [max_items]usize = undefined,
    count: usize = 0,
};

const Flow = struct {
    width: usize,
    rows: usize,
    variant: Variant,
    min_gap: usize,
    occupied: usize = 0,

    // One-line bars are common. Their width depends only on the sum, so
    // adding a lower-priority command or expanding a caption costs O(1).
    // Wrapping depends on source order and needs a new packing pass.
    fn admit(self: *Flow, entries: []const Entry, extra: usize) bool {
        if (self.rows != 1) return self.fits(entries, 0, self.min_gap, null);
        if (extra > self.width - self.occupied) return false;
        self.occupied += extra;
        return true;
    }

    /// Greedy source-order packing minimizes rows for a fixed set of
    /// unbreakable items. Probe using only integers, materialize once.
    fn fits(self: Flow, entries: []const Entry, padding: usize, gap: usize, out: ?*Lines) bool {
        var used: usize = 0;
        var count: usize = 0;
        for (entries, 0..) |e, i| {
            if (e.form == .hidden) continue;
            const w = e.size(self.variant, padding) + e.spare;
            if (w > self.width) return false;
            if (used == 0 or used + gap + w > self.width) {
                if (count == self.rows) return false;
                count += 1;
                used = w;
            } else used += gap + w;
            if (out) |lines| {
                lines.line[i] = count - 1;
                lines.width[count - 1] = used;
                lines.count = count;
            }
        }
        return true;
    }

    /// Restore uniform spacing without displacing any chosen label.
    fn spacing(self: Flow, entries: []const Entry, preferred: usize, padding: ?usize) usize {
        var lo: usize = if (padding == null) 0 else self.min_gap;
        var hi = @min(preferred, self.width);
        while (lo < hi) {
            const mid = (lo + hi + 1) / 2;
            if (self.fits(entries, padding orelse mid, if (padding != null) mid else self.min_gap, null))
                lo = mid
            else
                hi = mid - 1;
        }
        return lo;
    }
};

fn offset(alignment: widgets.Align, spare: usize) usize {
    return switch (alignment) {
        .left => 0,
        .center => spare / 2,
        .right => spare,
    };
}

fn position(result: *BarLayout, flow: Flow, entries: []const Entry, opts: BarOptions, border: usize, divider: usize) void {
    var lines: Lines = .{};
    const success = flow.fits(entries, result.padding, result.gap, &lines);
    std.debug.assert(success);
    const stacked = flow.variant == .toolbar;
    const height: usize = if (stacked) 2 else 1;
    const split = opts.trailing orelse entries.len;
    const alignment = if (opts.trailing == null) opts.alignment else .left;
    var left = flow.width;
    var right: usize = 0;
    if (lines.count == result.shown) result.gap = 0;
    var x: usize = 0;
    var last: ?usize = null;
    var at_end = false;
    for (entries, result.slots[0..entries.len], 0..) |e, *slot, i| {
        if (e.form == .hidden) continue;
        const line = lines.line[i];
        const y = border + line * height;
        if (last != line) {
            x = border + offset(alignment, flow.width - lines.width[line]);
            at_end = false;
        } else {
            if ((i < split or at_end) and divider > 0 and divider <= result.gap) {
                slot.separator = .{ .x = x + (result.gap - divider) / 2, .y = y, .w = divider, .h = height };
            }
            x += result.gap;
        }
        if (i >= split and !at_end) {
            x += flow.width - lines.width[line];
            at_end = true;
        }
        last = line;
        const w = e.size(flow.variant, result.padding);
        const outer = result.variant != .keycaps;
        const cap_w = if (outer) e.key else e.key + 2 * result.padding;
        const cap_x = if (stacked) x + (w - cap_w) / 2 else if (outer) x + result.padding else x;
        slot.bounds = .{ .x = x, .y = y, .w = w, .h = height };
        slot.cap = .{ .x = cap_x, .y = y, .w = cap_w, .h = 1 };
        slot.key = .{ .x = cap_x + (cap_w - e.key) / 2, .y = y, .w = e.key, .h = 1 };
        const label = e.label();
        if (label > 0) slot.label = .{
            .x = if (stacked) x + (w - label) / 2 else cap_x + cap_w + 1,
            .y = y + height - 1,
            .w = label,
            .h = 1,
        };
        slot.compact = e.form == .short;
        left = @min(left, x - border);
        x += w + e.spare;
        right = @max(right, x + border);
    }
    result.frame = .{ .x = left, .w = right - left, .h = lines.count * height + border * 2 };
}

/// Plan in cells without a screen or allocator. First admit the shortest
/// permitted forms by priority. Then restore full labels in that order,
/// then padding and gaps. Source order never changes, even when wrapping.
pub fn measureBar(width: usize, height: usize, items: []const hints.Item, options: BarOptions) BarError!BarLayout {
    var result: BarLayout = undefined;
    try measureInto(&result, width, height, items, options);
    return result;
}

// Build directly in the caller's plan. A complete layout holds five
// rectangles per action, so nested error-union returns are expensive.
pub fn measureInto(result: *BarLayout, width: usize, height: usize, items: []const hints.Item, options: BarOptions) BarError!void {
    if (items.len > max_items) return error.TooManyHints;
    if (width > max_axis) return error.InvalidWidth;
    if (height > max_axis) return error.InvalidHeight;
    try options.validate(items.len);
    result.* = .{ .count = items.len, .variant = options.variant };
    if ((result.variant == .floating and (width < 3 or height < 3)) or
        (result.variant == .toolbar and height < 2)) result.variant = .keycaps;
    const surface = options.baseStyles(result.variant).surface;
    result.background = if (surface.attrs.reverse) surface.fg else surface.bg;
    for (result.slots[0..items.len], 0..) |*s, i| s.disabled = options.isDisabled(i);
    if (width == 0 or height == 0 or items.len == 0) return;

    var indices: [max_items]u8 = undefined;
    const order = metrics.rank(items, &indices);
    var scratch: [max_items]Entry = undefined;
    const entries = scratch[0..items.len];
    const stacked = result.variant == .toolbar;
    var border: usize = @intFromBool(result.variant == .floating);
    const gap = if (options.gap == 0) 2 else options.gap;
    var flow = Flow{
        .width = width - 2 * border,
        .rows = if (!options.wrap) 1 else if (stacked) height / 2 else height - 2 * border,
        .variant = result.variant,
        .min_gap = if (options.keep_gap) gap else 1,
    };
    @memset(entries, .{});
    for (order) |i| {
        const item = items[i];
        const e = &entries[i];
        e.key = metrics.measure(item.key, width);
        if (e.key > width or widgets.actionCaption(item.key, e.key) == null) continue;
        e.full = metrics.measure(item.label, width);
        e.short = if (item.compact) |text| metrics.measure(text, width) else e.full;
        e.form = if (e.short < e.full) .short else .full;
        // Never lose the first admissible action to a decorative frame.
        if (border != 0 and result.shown == 0 and e.size(.floating, 0) > flow.width and e.size(.floating, 0) <= width) {
            border = 0;
            flow.width = width;
            flow.rows = if (options.wrap) height else 1;
            result.variant = .keycaps;
            flow.variant = .keycaps;
        }
        const cost = e.size(flow.variant, 0) + if (result.shown != 0) flow.min_gap else 0;
        if (flow.admit(entries, cost)) result.shown += 1 else e.form = .hidden;
    }
    if (result.shown == 0) return;
    for (order) |i| {
        const e = &entries[i];
        if (e.form != .short) continue;
        const old = e.size(flow.variant, 0);
        e.form = .full;
        if (!flow.admit(entries, e.size(flow.variant, 0) - old)) e.form = .short;
    }
    // Apply the reservations together. If they cannot all fit with the
    // visible labels, prefer natural spacing to a partially aligned row.
    // Keep spare cells out of bounds so they neither light up nor click.
    if (options.reserve.len != 0) {
        const reserved = entries[0..options.reserve.len];
        for (reserved, options.reserve) |*e, width_hint| {
            if (e.form != .hidden) e.spare = width_hint -| e.size(flow.variant, 0);
        }
        if (!flow.fits(entries, 0, flow.min_gap, null)) {
            for (reserved) |*e| e.spare = 0;
        }
    }
    const pad = options.padding orelse @as(usize, @intFromBool(result.variant != .minimal));
    result.padding = flow.spacing(entries, pad, null);
    result.gap = flow.spacing(entries, gap, result.padding);
    const divider = metrics.measure(options.separatorText(result.variant), flow.width);
    if (divider > result.gap and divider <= flow.width and flow.fits(entries, result.padding, divider, null))
        result.gap = divider;
    position(result, flow, entries, options, border, divider);
}

fn outline(c: core.Canvas, style: Style) void {
    for ([_]usize{ 0, c.h - 1 }) |y| c.fill(.{ .x = 1, .y = y, .w = c.w - 2, .h = 1 }, '─', style);
    for ([_]usize{ 0, c.w - 1 }) |x| c.fill(.{ .x = x, .y = 1, .w = 1, .h = c.h - 2 }, '│', style);
    c.put(0, 0, '╭', style);
    c.put(c.w - 1, 0, '╮', style);
    c.put(0, c.h - 1, '╰', style);
    c.put(c.w - 1, c.h - 1, '╯', style);
}

/// Paint only the rows in the returned frame. When redrawing a bar that
/// shrinks, clear or repaint the old area first. Keys and events stay in
/// the application. Use hit with coordinates relative to the same view.
pub fn bar(c: core.Canvas, items: []const hints.Item, options: BarOptions) BarError!BarLayout {
    var result: BarLayout = undefined;
    try paintInto(&result, c, items, options);
    return result;
}

pub fn paintInto(result: *BarLayout, c: core.Canvas, items: []const hints.Item, options: BarOptions) BarError!void {
    try measureInto(result, c.w, c.h, items, options);
    paint(c, items, options, result);
}

// Called only with a plan for the same canvas and borrowed items.
pub fn paint(c: core.Canvas, items: []const hints.Item, options: BarOptions, result: *const BarLayout) void {
    if (result.shown == 0) return;
    const base = options.baseStyles(result.variant);
    c.view(.{ .w = c.w, .h = result.frame.h }).clear(base.surface);
    if (result.variant == .floating) outline(c.view(result.frame), base.divider);
    const separator = options.separatorText(result.variant);
    for (result.placements(), items, 0..) |*slot, item, i| {
        if (slot.bounds.w == 0) continue;
        const styles = options.styles(result.variant, i);
        const div = slot.separator;
        for (0..div.h) |row| _ = c.text(div.x, div.y + row, separator, base.divider);
        if (!styles.surface.eql(base.surface)) c.view(slot.bounds).clear(styles.surface);
        c.view(slot.cap).clear(styles.key);
        _ = c.text(slot.key.x, slot.key.y, item.key, styles.key);
        if (slot.label.w > 0) _ = c.text(slot.label.x, slot.label.y, slot.labelText(item), styles.label);
    }
}

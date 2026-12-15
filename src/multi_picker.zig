//! Multiple choice over Picker's stable, borrowed labels. Reserve two bits
//! per source item. The second bit remembers state while extending a range.
//! Filtering never reorders or removes checks. Painting and navigation
//! visit only visible rows. All storage belongs to the caller.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const widgets = @import("widgets.zig");
const hints = @import("hints.zig");
const Picker = @import("picker.zig").Picker;
const Appearance = @import("picker.zig").Appearance;
const design = @import("design.zig");
const MultiPicker = @This();
const Review = @import("multi_review.zig");

/// Read selected(), count and query() here. Mutate through MultiPicker only.
picker: Picker,
bits: []u8,
total: usize = 0,
visible: usize = 0,
range: ?Range = null,
usable: bool = true,
/// Standalone prompts can consume Tab. In forms, let the focus router
/// consume it and advertise F2 instead.
tab_hint: bool = false,
/// Opt in only if F3 belongs to this prompt. The default leaves the key
/// available to the enclosing app. Review borrows the same match buffer.
review_enabled: bool = false,
review: ?Review = null,

const Range = struct { anchor: usize, end: usize, value: bool };
pub const Result = enum { ignored, changed, rejected, cancelled, confirmed };

/// A checked set takes precedence over the current row, even when all
/// checks are hidden by the filter. This never adds a check.
pub fn confirmation(self: *const MultiPicker) Picker.Confirmation {
    if (self.review != null) return Review.confirmation(self);
    return self.check(true);
}

fn check(self: *const MultiPicker, accept: bool) Picker.Confirmation {
    return @import("picker.zig").checkConfirmation(&self.picker, accept and self.total != 0, self.usable);
}

pub fn bytesFor(len: usize) usize {
    return len / 4 + @as(usize, @intFromBool(len % 4 != 0));
}

pub fn Storage(comptime items: usize, comptime query_bytes: usize) type {
    return struct {
        base: Picker.Storage(items, query_bytes) = .{},
        bits: [bytesFor(items)]u8 = undefined,

        pub fn init(self: *@This(), labels: []const []const u8) !MultiPicker {
            return fromPicker(try self.base.init(labels), &self.bits);
        }
    };
}

/// Transfer a freshly initialized Picker (including initLinePrompt).
/// Keep its label, index, query and check buffers disjoint and in place.
/// Custom filtering is unsupported. This control relies on source order.
pub fn fromPicker(picker: Picker, storage: []u8) !MultiPicker {
    const n = bytesFor(picker.labels.len);
    if (storage.len < n) return error.InsufficientStorage;
    if (picker.matches.len != picker.labels.len) return error.CustomPicker;
    @memset(storage[0..n], 0);
    return .{ .picker = picker, .bits = storage[0..n] };
}

/// Invalidate the old viewport while preserving the checked set and query.
pub fn invalidateView(self: *MultiPicker) void {
    self.picker.invalidateView();
    self.usable = false;
    self.range = null;
}

pub fn reset(self: *MultiPicker) void {
    if (self.review != null) self.invalidateView();
    self.review = null;
    self.picker.reset();
    self.clearChecked();
}

/// Keep the current query, cursor and position in the list.
pub fn clearChecked(self: *MultiPicker) void {
    self.endReview();
    self.range = null;
    @memset(self.bits, 0);
    self.total = 0;
    self.visible = 0;
}

fn mask(i: usize) u8 {
    return @as(u8, 1) << @as(u3, @intCast((i % 4) * 2));
}

pub fn isChecked(self: *const MultiPicker, i: usize) bool {
    return i < self.picker.labels.len and self.bits[i / 4] & mask(i) != 0;
}

/// Set a check on a source row, even if the current filter hides it.
/// Returns false only for an out-of-bounds index.
pub fn setChecked(self: *MultiPicker, i: usize, value: bool) bool {
    if (i >= self.picker.labels.len) return false;
    if (self.review != null and self.isChecked(i) == value) return true;
    self.endReview();
    self.range = null;
    const matches = self.picker.matches[0..self.picker.count];
    const shown = matches.len == self.picker.labels.len or
        std.sort.binarySearch(usize, matches, i, struct {
            fn order(a: usize, b: usize) std.math.Order {
                return std.math.order(a, b);
            }
        }.order) != null;
    self.set(i, value, shown);
    return true;
}

fn set(self: *MultiPicker, i: usize, value: bool, shown: bool) void {
    if (self.isChecked(i) == value) return;
    self.bits[i / 4] ^= mask(i);
    if (value) {
        self.total += 1;
        if (shown) self.visible += 1;
    } else {
        self.total -= 1;
        if (shown) self.visible -= 1;
    }
}

pub const Iterator = struct {
    bits: []const u8,
    offset: usize = 0,
    remaining: u8 = 0,

    pub fn next(it: *Iterator) ?usize {
        while (it.remaining == 0) {
            if (it.offset >= it.bits.len) return null;
            it.remaining = it.bits[it.offset] & 0x55;
            it.offset += 1;
        }
        const i: usize = @ctz(it.remaining);
        it.remaining &= it.remaining - 1;
        return (it.offset - 1) * 4 + i / 2;
    }
};

/// Yields original zero-based indices. Do not mutate until iteration ends.
pub fn checked(self: *const MultiPicker) Iterator {
    return .{ .bits = self.bits };
}

pub fn collect(self: *const MultiPicker, out: []usize) error{InsufficientStorage}![]usize {
    if (out.len < self.total) return error.InsufficientStorage;
    var it = self.checked();
    for (out[0..self.total]) |*i| i.* = it.next().?;
    return out[0..self.total];
}

fn refresh(self: *MultiPicker) void {
    self.range = null;
    self.visible = 0;
    if (self.total == 0) return;
    for (self.picker.matches[0..self.picker.count]) |i| self.visible += @intFromBool(self.isChecked(i));
}

// Range coordinates are offsets in the filtered list. Snapshot on entry,
// restore on exit, including when the user crosses the original anchor.
fn cover(self: *MultiPicker, row: usize, value: bool) void {
    const i = self.picker.matches[row];
    const bit = mask(i) << 1;
    const pair = &self.bits[i / 4];
    pair.* = if (self.isChecked(i)) pair.* | bit else pair.* & ~bit;
    self.set(i, value, true);
}

fn startRange(self: *MultiPicker, anchor: usize, value: bool) void {
    self.range = .{ .anchor = anchor, .end = anchor, .value = value };
    self.cover(anchor, value);
}

fn extend(self: *MultiPicker, from: usize) void {
    const target = self.picker.selection.index;
    const old = if (self.range) |r| r.end else from;
    if (!self.readableRange(@min(old, target), @max(old, target) + 1)) {
        self.range = null;
        return;
    }
    if (self.range == null) self.startRange(from, true);
    const r = &self.range.?;
    while (r.end != target) {
        const step = if (r.end < target) r.end + 1 else r.end - 1;
        if ((r.end < r.anchor and target > r.end) or (r.end > r.anchor and target < r.end)) {
            const i = self.picker.matches[r.end];
            self.set(i, self.bits[i / 4] & (mask(i) << 1) != 0, true);
        } else self.cover(step, r.value);
        r.end = step;
    }
}

// A range or bulk check is atomic. Never silently add an unreadable
// item between two visible endpoints.
fn readableRange(self: *const MultiPicker, first: usize, end: usize) bool {
    for (self.picker.matches[first..end]) |index| {
        if (!self.picker.readable(index)) return false;
    }
    return true;
}

/// Check every match unless they are all checked already. Preserve hidden
/// checks. Hosts that invoke this action directly must guard stale input.
pub fn toggleMatches(self: *MultiPicker) void {
    self.endReview();
    self.range = null;
    const value = self.visible != self.picker.count;
    for (self.picker.matches[0..self.picker.count]) |i| self.set(i, value, true);
}

// The frozen list includes rows removed with F2 so that a second F2
// can put each one back. External mutations return to the search first.
fn endReview(self: *MultiPicker) void {
    const r = self.review orelse return;
    if (self.picker.paste.active) self.picker.paste.displaced = true;
    self.review = null;
    @import("picker.zig").restoreSearch(&self.picker, r.search);
    self.invalidateView();
    self.refresh();
}

/// Enable F3 only when the host routes it to this control. Turning it
/// off during review returns to the original search, retaining edits to
/// the checked set. Draw after changing this setting.
pub fn setReviewEnabled(self: *MultiPicker, enabled: bool) void {
    if (!enabled) self.endReview();
    self.review_enabled = enabled;
}

/// True while the frozen list of checks owns the input and row indices.
pub fn reviewing(self: *const MultiPicker) bool {
    return self.review != null;
}

/// Keys, paste and pointer input use Picker's normal validation and
/// absolute coordinates. Space remains available for the query.
pub fn handle(self: *MultiPicker, ev: input.Event) Result {
    const p = &self.picker;
    if (self.review != null) {
        const action = Review.handle(self, ev);
        switch (action) {
            .back => self.endReview(),
            .toggle => {
                const i = p.selected().?;
                self.set(i, !self.isChecked(i), true);
            },
            .result => |result| return result,
        }
        return .changed;
    }
    const from = p.selection.index;
    const before = p.editor.revision;
    if (ev == .key) {
        const k = ev.key;
        const plain = !k.mods.ctrl and !k.mods.alt;
        if (self.review_enabled and plain and !k.mods.shift and k.code == .f3) {
            if (self.confirmation() != .checked) return .ignored;
            Review.open(self);
            return .changed;
        }
        // A range edit is one action. Never move its endpoint without
        // applying the checks when the previous viewport has gone away.
        if (!self.usable and plain and k.mods.shift) switch (k.code) {
            .up, .down, .page_up, .page_down => return .ignored,
            else => {},
        };
        const toggle = plain and (k.code == .tab or (k.code == .f2 and !k.mods.shift));
        const accept = plain and !k.mods.shift and k.code == .enter;
        if (toggle or accept or k.isCtrl('t')) {
            p.query_pointer.cancel();
            p.thumb_offset = null;
            // Toggling needs a readable row. Enter can submit existing
            // checks without a visible row.
            switch (self.check(accept)) {
                .pending_paste, .rejected => {
                    p.rejected = true;
                    return .rejected;
                },
                .checked => {
                    self.range = null;
                    return .confirmed;
                },
                .current => {},
                else => return .ignored,
            }
            const i = p.selected().?;
            if (accept) {
                self.range = null;
                self.set(i, true, true);
                return .confirmed;
            }
            if (toggle) {
                self.startRange(from, !self.isChecked(i));
                if (k.code == .tab) {
                    self.range = null;
                    p.selection.move(if (k.mods.shift) -1 else 1, p.count);
                }
            } else {
                if (!self.readableRange(0, p.count)) return .ignored;
                self.toggleMatches();
            }
            return .changed;
        }
    }
    const result = p.handle(ev);
    if (before != p.editor.revision or (ev == .key and ev.key.isCtrl('u'))) self.refresh();
    switch (result) {
        .chosen => unreachable, // Enter is intercepted above.
        .cancelled => return .cancelled,
        .rejected => return .rejected,
        .ignored => return .ignored,
        .changed => {},
    }
    if (ev == .mouse) {
        const m = ev.mouse;
        const a = p.area;
        if (m.kind == .press and m.button == .left and m.x >= a.x and m.x - a.x < a.w and
            m.y >= a.y and m.y - a.y < a.h)
        {
            if (p.confirmable()) |i| {
                if (m.mods.shift) self.extend(from) else self.startRange(p.selection.index, !self.isChecked(i));
            } else self.range = null;
        } else if (p.selection.index != from) self.range = null;
    } else if (ev == .key and p.selection.index != from and p.editor.revision == before) {
        const mods = ev.key.mods;
        if (mods.shift and !mods.alt and !mods.ctrl and self.usable and !p.paste.active) {
            self.extend(from);
        } else self.range = null;
    }
    return .changed;
}

pub fn draw(self: *MultiPicker, c: core.Canvas, theme: widgets.Theme) void {
    self.drawFocused(c, theme, true);
}

pub fn drawFocused(self: *MultiPicker, c: core.Canvas, theme: widgets.Theme, focused: bool) void {
    self.drawWith(c, Appearance.themed(theme, focused));
}

/// Draw the same measured query, checks and status using a scoped system.
/// Only focused and disabled participate. The host still routes events.
pub fn drawStyled(self: *MultiPicker, c: core.Canvas, sys: *const design.System, state: design.State) void {
    self.drawWith(c, Appearance.styled(sys, state));
}

fn drawWith(self: *MultiPicker, c: core.Canvas, appearance: Appearance) void {
    const look = appearance.inWindow(c);
    const theme = look.theme;
    const ctx = PaintContext{
        .owner = self,
        .marker = look.rows.marker,
        .normal = Checks.init(&look, false),
        .selected = Checks.init(&look, true),
    };
    const state = design.State{ .disabled = look.disabled };
    const footer = if (look.system) |sys| sys.style(.footer, state) else core.Style{ .fg = theme.accent, .bg = theme.bg, .attrs = .{ .bold = true } };
    var options = hints.Options.themed(theme);
    if (look.system) |sys| {
        options.key = sys.style(.body, state);
        options.label = sys.style(.secondary, state);
        if (sys.styles.body.bg == null) options.key.bg = footer.bg;
        if (sys.styles.secondary.bg == null) options.label.bg = footer.bg;
        if (!look.disabled and !sys.styles.body.remove.bold) options.key.attrs.bold = true;
    }
    if (self.review != null) return Review.draw(self, c, &look, footer, options, ctx, PaintContext.paint);
    var buf: [64]u8 = undefined;
    const hidden = self.total - self.visible;
    const summary = if (hidden == 0)
        std.fmt.bufPrint(&buf, "{d} checked", .{self.total}) catch unreachable
    else
        std.fmt.bufPrint(&buf, "{d} checked  {d} hidden", .{ self.total, hidden }) catch unreachable;
    const inline_status = c.h == 1;
    const min_picker: usize = if (inline_status) 12 else if (c.h == 2) 10 else 6;
    const room = if (inline_status) c.w -| (min_picker + 1) else c.w;
    var compact: [48]u8 = undefined;
    const status = if (room >= summary.len) summary else if (hidden == 0)
        std.fmt.bufPrint(&compact, "[x] {d}", .{self.total}) catch unreachable
    else
        std.fmt.bufPrint(&compact, "{d} ({d}h)", .{ self.total, hidden }) catch unreachable;
    self.usable = c.h != 0 and c.w >= min_picker and room >= status.len;
    if (!self.usable) return look.grow(&self.picker, c);
    const width = if (inline_status) c.w - status.len - 1 else c.w;
    const pane = c.view(.{ .w = width, .h = @max(1, c.h - 1) });
    look.drawRows(&self.picker, pane, ctx, PaintContext.paint);
    self.picker.painted.labels = .multi;
    const x = if (inline_status) width + 1 else 0;
    const y = c.h - 1;
    c.view(.{ .x = x -| 1, .y = y, .w = c.w, .h = 1 }).clear(if (look.system != null) footer else theme.normal());
    if (self.review_enabled and !inline_status and Review.drawSearchHints(self, c.view(.{ .y = y, .w = c.w, .h = 1 }), options)) return;
    _ = c.text(x, y, status, footer);
    if (inline_status) return;
    const at = status.len + 2;
    if (c.w <= at) return;
    const selected = self.picker.confirmable();
    const toggle: []const u8 = if (self.tab_hint) "Tab" else "F2";
    const accept = selected != null or (self.total != 0 and self.confirmation() == .checked);
    const row = c.view(.{ .x = at, .y = y, .w = c.w - at, .h = 1 });
    _ = hints.draw(row, &.{
        .{ .key = if (selected != null) toggle else "", .label = if (selected != null and self.isChecked(selected.?)) "uncheck" else "check", .priority = 4 },
        .{ .key = if (accept) "Enter" else "", .label = "accept", .compact = "", .priority = 3 },
        .{ .key = if (selected != null) "Ctrl+T" else "", .label = "matches" },
        .{ .key = "Esc", .label = "cancel", .compact = "", .priority = 2 },
    }, options) catch unreachable;
}

// A check is independent from the selection and keyboard focus. Resolve
// both variants once per surface, regardless of the number of matches.
const Checks = struct {
    on: core.Style,
    off: core.Style,

    fn init(look: *const Appearance, selected: bool) Checks {
        if (look.system) |sys| {
            const state = design.State{ .disabled = look.disabled, .selected = selected };
            const surface = if (selected) look.rows.selected_surface else look.rows.surface;
            var on = sys.style(.accent, state);
            var off = sys.style(.secondary, state);
            if (sys.styles.accent.bg == null) on.bg = surface.bg;
            if (sys.styles.secondary.bg == null) off.bg = surface.bg;
            return .{ .on = on, .off = off };
        }
        if (selected) return .{ .on = look.rows.selected_label, .off = look.rows.selected_label };
        return .{
            .on = .{ .fg = look.theme.accent, .bg = look.theme.bg, .attrs = .{ .bold = true } },
            .off = .{ .fg = look.theme.muted, .bg = look.theme.bg },
        };
    }
};

const PaintContext = struct {
    owner: *MultiPicker,
    marker: core.Style,
    normal: Checks,
    selected: Checks,

    fn paint(ctx: PaintContext, c: core.Canvas, row: Picker.Row) void {
        const pad = Picker.LabelLayout.multi.rowPadding(&ctx.owner.picker, c.w, row.label);
        const full = pad == 6;
        const on = ctx.owner.isChecked(row.index);
        if (row.selected) c.put(0, 0, '>', ctx.marker);
        const checks = if (row.selected) ctx.selected else ctx.normal;
        _ = c.text(if (full) 2 else 1, 0, if (full) (if (on) "[x]" else "[ ]") else (if (on) "x" else " "), if (on) checks.on else checks.off);
        const label = c.view(.{ .x = pad, .w = c.w -| pad, .h = 1 });
        if (row.selected) {
            if (ctx.owner.review) |*r| return r.paintLabel(label, row);
        }
        ctx.owner.picker.paintLabel(label, row);
    }
};

test {
    _ = @import("multi_picker_test.zig");
    _ = @import("multi_review_test.zig");
}

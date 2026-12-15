//! A temporary view of a multi-picker's output. The search editor stays in
//! place. Reuse its index buffer until the user returns, so the space needed
//! is independent of the number and length of the labels.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const widgets = @import("widgets.zig");
const hints = @import("hints.zig");
const uni = @import("unicode.zig");
const Picker = @import("picker.zig").Picker;
const Appearance = @import("picker.zig").Appearance;
const Multi = @import("multi_picker.zig");
const Review = @This();

search: widgets.Selection,
offset: usize = 0,
width: usize = 0,
clipped: bool = false,

pub fn open(m: *Multi) void {
    const p = &m.picker;
    m.review = .{ .search = p.selection };
    const current = p.selected();
    p.selection = .{};
    var it = m.checked();
    for (p.matches[0..m.total], 0..) |*match, row| {
        match.* = it.next().?;
        if (match.* == current) p.selection.index = row;
    }
    p.count = m.total;
    m.visible = m.total;
    m.invalidateView();
}

pub fn confirmation(m: *const Multi) Picker.Confirmation {
    const state = @import("picker.zig").checkConfirmation(&m.picker, m.total != 0, m.usable);
    // An empty review never falls back to selecting its highlighted row.
    if (state == .current) return .no_matches;
    return state;
}

// A panned row can reveal text after leading spaces or hide the last
// visible character. Paint and toggle must use the very same slice.
fn caption(r: *const Review, label: []const u8) ?[]const u8 {
    const left = @as(usize, @intFromBool(r.offset != 0));
    return widgets.actionCaption(label[r.offset..], r.width -| left);
}

fn toggleState(m: *const Multi) Picker.Confirmation {
    const p = &m.picker;
    switch (p.confirmation()) {
        .current, .unreadable => {},
        else => |state| return state,
    }
    if (!m.usable) return .too_small;
    return if (m.review.?.caption(p.labels[p.selected().?]) != null) .current else .unreadable;
}

const Action = union(enum) { back, toggle, result: Multi.Result };
const ignored = Action{ .result = .ignored };
const changed = Action{ .result = .changed };
const rejected = Action{ .result = .rejected };

pub fn handle(m: *Multi, ev: input.Event) Action {
    const p = &m.picker;
    const r = &m.review.?;
    const before = p.selection.index;
    switch (ev) {
        .paste_begin, .paste_byte, .paste_end => {
            // There is no edit field here. Consume the transaction without
            // changing the saved query or releasing its bytes to shortcuts.
            p.thumb_offset = null;
            if (p.paste.feed(ev) == .pending) return if (ev == .paste_begin) changed else ignored;
            p.rejected = true;
            return rejected;
        },
        .key => |k| {
            p.thumb_offset = null;
            if (k.mods.ctrl or k.mods.alt or k.mods.shift) return ignored;
            switch (k.code) {
                .escape, .f3 => return .back,
                .enter => return switch (confirmation(m)) {
                    .checked => .{ .result = .confirmed },
                    .pending_paste, .rejected => rejected,
                    else => ignored,
                },
                .f2 => return switch (toggleState(m)) {
                    .current => .toggle,
                    .pending_paste, .rejected => rejected,
                    else => ignored,
                },
                .home, .end => {
                    p.stale_press = false;
                    p.rejected = false;
                    p.selection.index = if (k.code == .home) 0 else p.count - 1;
                    if (before != p.selection.index) r.offset = 0;
                    return changed;
                },
                .left, .right => {
                    if (!m.usable) return ignored;
                    const label = p.labels[p.selected().?];
                    return if (r.pan(label, k.code == .right)) changed else ignored;
                },
                .up, .down, .page_up, .page_down => {},
                else => return ignored,
            }
        },
        .mouse => |mouse| if (mouse.mods.shift or mouse.mods.ctrl or mouse.mods.alt) {
            p.thumb_offset = null;
            return ignored;
        },
        .focus => {},
    }
    switch (p.handle(ev)) {
        .changed => {},
        .rejected => return rejected,
        .ignored => return ignored,
        .cancelled, .chosen => unreachable,
    }
    if (before != p.selection.index) r.offset = 0;
    if (ev == .mouse and m.usable) {
        const mouse = ev.mouse;
        const a = p.area;
        if (mouse.kind == .press and mouse.button == .left and mouse.x >= a.x and mouse.x - a.x < a.w and
            mouse.y >= a.y and mouse.y - a.y < a.h and toggleState(m) == .current) return .toggle;
    }
    return changed;
}

// A pan moves roughly four cells. Walk display glyphs rather than bytes
// and keep the last page full, including when a resize reveals more text.
fn pan(r: *Review, label: []const u8, right: bool) bool {
    const start = r.offset;
    if (right) {
        if (r.width < 4) return false;
        const room = r.width - @as(usize, @intFromBool(start > 0));
        if (uni.fitPrefix(label[start..], room, false).bytes == label.len - start) return false;
        r.offset += uni.fitPrefix(label[start..], @min(4, room - 2), false).bytes;
        r.fit(label);
    } else {
        var cells: usize = 0;
        while (r.offset > 0 and cells < 4) {
            r.offset = uni.previous(label[0..r.offset]);
            cells += uni.next(label[r.offset..]).?.width;
        }
    }
    return start != r.offset;
}

fn fit(r: *Review, label: []const u8) void {
    if (r.offset == 0) return;
    const room = r.width -| 1;
    const tail = uni.fitPrefix(label[r.offset..], room, false);
    if (tail.bytes != label.len - r.offset) return;
    var cells = tail.cells;
    while (r.offset > 0) {
        const prev = uni.previous(label[0..r.offset]);
        const width = uni.next(label[prev..]).?.width;
        if (cells + width > room + @as(usize, @intFromBool(prev == 0))) break;
        cells += width;
        r.offset = prev;
    }
}

pub fn paintLabel(r: *Review, c: core.Canvas, row: Picker.Row) void {
    r.width = c.w;
    r.fit(row.label);
    const left = @as(usize, @intFromBool(r.offset != 0));
    if (left != 0) c.put(0, 0, '…', row.style);
    const pane = c.view(.{ .x = left, .w = c.w -| left, .h = 1 });
    const text = row.label[r.offset..];
    r.clipped = left != 0 or uni.fitPrefix(text, pane.w, false).bytes < text.len;
    if (r.caption(row.label)) |shown| {
        widgets.label(pane, shown, .left, row.style);
    } else pane.put(0, 0, '↔', row.style);
}

pub fn draw(m: *Multi, c: core.Canvas, look: *const Appearance, title: core.Style, keys: hints.Options, ctx: anytype, comptime paint: fn (@TypeOf(ctx), core.Canvas, Picker.Row) void) void {
    const p = &m.picker;
    const r = &m.review.?;
    var buf: [48]u8 = undefined;
    const position = std.fmt.bufPrint(&buf, "{d}/{d}", .{ p.selection.index + 1, p.count }) catch unreachable;
    // Always reserve enough room to restore every item, even if none
    // remain. Changing a check must not make the prompt too small.
    const digits = std.fmt.count("{d}", .{p.count});
    c.clear(look.rows.surface);
    m.usable = c.h >= 3 and c.w >= @max("F2 Enter  Esc".len + digits, "Review  ".len + digits * 2 + 1);
    if (!m.usable) {
        p.beginRows(.{});
        const reason = if (c.h < 3) "Resize to review" else "Widen to review";
        const text = if (c.w >= reason.len) reason else if (c.w >= 4) "Grow" else "↔";
        _ = c.text(0, 0, text, title);
        if (c.h >= 2) _ = hints.draw(c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 }), &.{
            .{ .key = "Esc", .label = "Back", .compact = "" },
        }, keys) catch unreachable;
        return;
    }
    if (!look.focused) {
        p.thumb_offset = null;
        if (p.paste.active) p.paste.displaced = true;
    }
    const list = c.view(.{ .y = 1, .w = c.w, .h = c.h - 2 });
    look.drawList(p, list, null, false, ctx, paint);
    p.painted.labels = .multi;

    const foot = c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 });
    if (look.system != null) foot.clear(title);
    const header = c.view(.{ .w = c.w - position.len - 1, .h = 1 });
    const ready = !p.rejected and !p.paste.active;
    const message = if (p.paste.active) "Pasting…" else if (p.rejected) "Esc to edit" else if (m.total == 0) (if (header.w >= 12) "None checked" else "None") else "Review";
    widgets.label(header, message, .left, title);
    _ = c.text(c.w - position.len, 0, position, look.rows.label);
    const pan_in_header = r.clipped and c.w < 38 and ready and m.total != 0 and header.w >= 13;
    if (pan_in_header) {
        const x: usize = if (header.w >= 14) 8 else 7;
        _ = hints.draw(header.view(.{ .x = x, .w = header.w - x, .h = 1 }), &.{.{ .key = "←→", .label = "Pan" }}, keys) catch unreachable;
    }

    const checked = m.isChecked(p.selected().?);
    const can_toggle = toggleState(m) == .current;
    const can_accept = confirmation(m) == .checked;
    var total_buf: [32]u8 = undefined;
    const enter = std.fmt.bufPrint(&total_buf, "Enter {d}", .{m.total}) catch unreachable;
    const short = c.w < 30;
    const verb = if (short) (if (checked) "Drop" else "Undo") else (if (checked) "Remove " else "Restore");
    const pan_in_footer = r.clipped and !pan_in_header and (c.w >= 38 or !can_accept);
    const move = c.w >= 38 and (!pan_in_footer or c.w >= 52);
    _ = hints.draw(foot, &.{
        .{ .key = if (can_toggle) "F2" else "", .label = verb, .compact = "", .priority = 5 },
        .{ .key = if (can_accept) enter else "", .priority = 6 },
        .{ .key = if (move) "↑↓" else "", .label = "Move" },
        .{ .key = if (pan_in_footer) "←→" else "", .label = "Pan", .priority = 2 },
        .{ .key = if (c.w >= 58 and p.count > list.h) "PgUp PgDn" else "", .label = "Page" },
        .{ .key = "Esc", .label = "Back", .compact = "", .priority = 4 },
    }, keys) catch unreachable;
}

/// A narrow status line identifies the real output count. Hidden checks
/// matter more than a reminder of how to toggle one more row.
pub fn drawSearchHints(m: *const Multi, bar: core.Canvas, options: hints.Options) bool {
    if (m.total == 0 or m.confirmation() != .checked) return false;
    var total_buf: [32]u8 = undefined;
    var hidden_buf: [32]u8 = undefined;
    const enter = std.fmt.bufPrint(&total_buf, "Enter {d}", .{m.total}) catch unreachable;
    const hidden = m.total - m.visible;
    const minimum = "F3  Esc".len + enter.len;
    if (bar.w < minimum) return false;
    // Hidden is context for the whole set. Keep it separate from F3,
    // which always opens all checks, including the visible ones.
    var left: usize = 0;
    if (hidden != 0) {
        const available = bar.w -| (minimum + 1);
        var count = std.fmt.bufPrint(&hidden_buf, "{d} hidden", .{hidden}) catch unreachable;
        if (count.len > available)
            count = std.fmt.bufPrint(&hidden_buf, "{d}h", .{hidden}) catch unreachable;
        if (count.len > available) return false;
        _ = bar.text(0, 0, count, options.label);
        const gap: usize = if (available == count.len or available == count.len + " Review".len) 1 else 2;
        left = count.len + gap;
    }
    const selected = m.picker.confirmable();
    const room = bar.w - left;
    const toggle = if (m.tab_hint) "Tab" else "F2";
    const wide = room >= 42 and selected != null;
    _ = hints.draw(bar.view(.{ .x = left, .w = room, .h = 1 }), &.{
        .{ .key = "F3", .label = "Review", .compact = "", .priority = 5 },
        .{ .key = if (wide) toggle else "", .label = if (wide and m.isChecked(selected.?)) "Uncheck" else "Check" },
        .{ .key = if (room >= 60 and selected != null) "Ctrl+T" else "", .label = "Matches" },
        .{ .key = enter, .priority = 6 },
        .{ .key = "Esc", .label = "Cancel", .compact = "", .priority = 3 },
    }, options) catch unreachable;
    return true;
}

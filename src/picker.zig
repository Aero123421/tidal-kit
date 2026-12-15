//! Search a stable, borrowed list. The host decides what a choice means.
//! Only filtering scans the labels. Navigation and painting use match indices.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const Query = @import("casefold.zig").Query;
const widgets = @import("widgets.zig");
const design = @import("design.zig");
const hints = @import("hints.zig");
const Paste = @import("interaction.zig").Paste;
const filter_placeholder = "Filter";

// A single result row has no room to page or drag a thumb.
fn needsScrollbar(width: usize, rows: usize, count: usize) bool {
    return rows > 1 and width >= 3 and count > rows;
}

pub const Picker = struct {
    labels: []const []const u8,
    matches: []usize,
    count: usize = 0,
    selection: widgets.Selection = .{},
    editor: widgets.Editor,
    query_pointer: @import("line_pointer.zig") = .{},
    paste: Paste,
    area: core.Rect = .{},
    rows: usize = 0,
    // Filtering invalidates area but the terminal still shows these rows.
    painted: struct {
        area: core.Rect = .{},
        first: usize = 0,
        count: usize = 0,
        scrollbar: bool = false,
        // Custom painters own their row content. Built-in layouts can
        // check the next selection even before another draw.
        labels: ?LabelLayout = null,
        // Before the first draw, headless clients may submit directly.
        // A compact preview permits only its painted source index.
        confirmation: union(enum) { any, only: ?usize, retired } = .any,
    } = .{},
    thumb_offset: ?usize = null,
    stale_press: bool = false,
    /// Keep the original query and selection visible. Enter cannot confirm
    /// a stale selection after a failed edit.
    rejected: bool = false,
    line_paste: bool = false,

    pub const Result = union(enum) {
        ignored,
        changed,
        rejected,
        cancelled,
        /// Index in the original list, even after filtering.
        chosen: usize,
    };

    /// Convenience storage. Keep it in place while the picker is in use.
    pub fn Storage(comptime items: usize, comptime query_bytes: usize) type {
        return struct {
            indices: [items]usize = undefined,
            scratch: [query_bytes * 2]u8 = undefined,

            pub fn init(self: *@This(), labels: []const []const u8) !Picker {
                return Picker.init(labels, &self.indices, &self.scratch);
            }
        };
    }

    /// Keep labels immutable and all three buffers alive and disjoint.
    /// Provide one index per item and two bytes per byte of query capacity
    /// (one half for the editor and one half for atomic bracketed paste).
    pub fn init(labels: []const []const u8, indices: []usize, scratch: []u8) !Picker {
        const n = scratch.len / 2;
        if (indices.len < labels.len or n == 0) return error.InsufficientStorage;
        var self = Picker{
            .labels = labels,
            .matches = indices[0..labels.len],
            .editor = widgets.Editor.init(scratch[0..n]),
            .paste = .{ .storage = scratch[n..][0..n] },
        };
        self.filter();
        return self;
    }

    /// Use just the query editor, paste handling and navigation. After
    /// initialization, reset and every query edit, the host fills matches
    /// and sets count before the next event. The host draws its own rows.
    pub fn initCustom(indices: []usize, scratch: []u8) !Picker {
        var self = try init(&.{}, indices, scratch);
        self.matches = indices;
        return self;
    }

    /// A prompt accepts a complete copied line of up to 4096 UTF-8 bytes,
    /// with room for an optional CRLF in the paste buffer.
    pub const LineBuffer = [4096 * 2 + 2]u8;

    pub fn initLinePrompt(labels: []const []const u8, indices: []usize, scratch: *LineBuffer) !Picker {
        var self = try init(labels, indices, scratch[0 .. 4096 * 2]);
        self.paste.storage = scratch[4096..];
        self.line_paste = true;
        return self;
    }

    /// The last painted cells no longer exist. Preserve the edit, pending
    /// paste and selection. A new draw re-enables confirmation and clicks.
    pub fn invalidateView(self: *Picker) void {
        self.painted = .{ .confirmation = .retired };
        self.area = .{};
        self.rows = 0;
        self.thumb_offset = null;
        self.query_pointer = .{};
        self.stale_press = false;
    }

    pub fn reset(self: *Picker) void {
        self.editor.clear();
        self.paste = .{ .storage = self.paste.storage };
        self.filter();
    }

    pub fn query(self: *const Picker) []const u8 {
        return self.editor.text();
    }

    /// Highlighted item for previews. Use confirmable() for a separate
    /// submit button or shortcut, since the visible value can be stale.
    pub fn selected(self: *const Picker) ?usize {
        return if (self.count == 0) null else self.matches[self.selection.index];
    }

    /// What plain Enter would do inside this picker, independent of host
    /// focus, modal routing or validation. Values match tidal.h.
    pub const Confirmation = enum(u32) {
        current = 1,
        checked = 2,
        pending_paste = 3,
        rejected = 4,
        too_small = 5,
        stale = 6,
        no_matches = 7,
        unreadable = 8,

        pub fn canConfirm(self: Confirmation) bool {
            return self == .current or self == .checked;
        }
    };

    /// Inspect without dispatching an event, changing a check or copying
    /// any text. A compact preview can be stale even if the labels match.
    pub fn confirmation(self: *const Picker) Confirmation {
        return checkConfirmation(self, false, true);
    }

    /// The original item index that Enter would choose right now. Read at
    /// activation time, even if a button was enabled in the previous draw.
    /// A one-line preview must be repainted after filtering or moving.
    pub fn confirmable(self: *const Picker) ?usize {
        return if (self.confirmation() == .current) self.selected() else null;
    }

    pub const LabelLayout = enum {
        single,
        multi,

        pub fn padding(self: LabelLayout, width: usize) usize {
            return switch (self) {
                .single => if (width >= 4) 2 else 0,
                .multi => if (width >= 8) 6 else 2,
            };
        }

        // Keep the narrower marker if spending the reclaimed column on
        // decoration would clip the label. A shared query/preview row
        // already uses its own layout and never reserved a scrollbar.
        pub fn rowPadding(self: LabelLayout, p: *const Picker, width: usize, label: []const u8) usize {
            const pad = self.padding(width);
            if (p.painted.area.h == 1 and p.painted.confirmation == .any) {
                const compact = self.padding(width -| 1);
                if (compact < pad and @import("unicode.zig").fitPrefix(label, width - pad, false).bytes < label.len)
                    return compact;
            }
            return pad;
        }
    };

    /// Check a source label against the built-in row layout. Headless
    /// pickers and hosts drawing their own rows have no label constraint.
    pub fn readable(self: *const Picker, index: usize) bool {
        const layout = self.painted.labels orelse return true;
        if (index >= self.labels.len) return false;
        var w = self.painted.area.w;
        if (self.painted.confirmation == .any and self.count != self.painted.count) {
            // Filtering in this input batch can add or remove a scrollbar.
            w += @intFromBool(self.painted.scrollbar);
            if (needsScrollbar(w, self.painted.area.h, self.count)) w -= 1;
        }
        const label = self.labels[index];
        return widgets.actionCaption(label, w -| layout.rowPadding(self, w, label)) != null;
    }

    fn filter(self: *Picker) void {
        self.rejected = false;
        self.stale_press = false;
        self.selection = .{};
        self.area = .{};
        self.thumb_offset = null;
        self.query_pointer = .{};
        self.count = 0;
        const q = Query.init(self.query());
        for (self.labels, 0..) |label, i| {
            if (q.indexOf(label) == null) continue;
            self.matches[self.count] = i;
            self.count += 1;
        }
    }

    fn move(self: *Picker, delta: isize) Result {
        self.rejected = false;
        self.stale_press = false;
        self.selection.move(delta, self.count);
        return .changed;
    }

    fn insert(self: *Picker, bytes: []const u8) Result {
        if (bytes.len == 0) return .ignored;
        if (!self.editor.insert(bytes)) return .rejected;
        self.filter();
        return .changed;
    }

    /// Pass terminal coordinates. A click selects a painted row, Enter accepts.
    /// A discarded press on a previous result blocks Enter until rows are
    /// redrawn or the user explicitly moves the selection or edits the query.
    pub fn handle(self: *Picker, ev: input.Event) Result {
        if (ev == .key or ev == .paste_begin or (ev == .focus and !ev.focus)) {
            self.query_pointer.cancel();
            self.thumb_offset = null;
        }
        const cursor = self.editor.cursor;
        const anchor = self.editor.anchor;
        const revision = self.editor.revision;
        const result = self.process(ev);
        // A rejected Enter must not erase bytes still arriving. An actual
        // edit supersedes the prefix, even when the focus router consumed
        // its delimiter. A cursor move alone cannot authorize submission.
        if (self.paste.active) {
            if (revision != self.editor.revision or (ev == .key and ev.key.isCtrl('u'))) {
                self.paste = .{ .storage = self.paste.storage };
            } else if (cursor != self.editor.cursor or anchor != self.editor.anchor) {
                self.paste.displaced = true;
            }
        }
        if (result == .rejected) self.rejected = true;
        return result;
    }

    // Match View's track paging and preserve the highlighted row within
    // the viewport while dragging. A track is never a selectable item.
    fn handleScrollbar(self: *Picker, m: input.Mouse) Result {
        const a = self.painted.area;
        if (!self.painted.scrollbar or self.area.h == 0 or self.count != self.painted.count) return .ignored;
        if (m.kind == .press) {
            if (m.x < a.x or m.x - a.x != a.w or m.y < a.y or m.y - a.y >= a.h) return .ignored;
            const bar = widgets.Scrollbar.init(self.count, a.h, self.painted.first) orelse return .ignored;
            switch (m.button) {
                .wheel_up => return self.move(-3),
                .wheel_down => return self.move(3),
                .left => {
                    const row = m.y - a.y;
                    const page: isize = @intCast(a.h);
                    if (row < bar.top) return self.move(-page);
                    if (row >= bar.top + bar.thumb) return self.move(page);
                    if (bar.travel == 0) return .ignored;
                    self.thumb_offset = row - bar.top;
                    return .changed;
                },
                else => return .ignored,
            }
        }
        const offset = self.thumb_offset orelse return .ignored;
        if (m.button != .left and !(m.kind == .release and m.button == .none)) return .ignored;
        if (m.kind == .release) self.thumb_offset = null;
        const bar = widgets.Scrollbar.init(self.count, a.h, self.selection.first) orelse return .ignored;
        const top = @min(bar.travel, m.y -| a.y -| offset);
        if (top == bar.top) return .ignored;
        const visible_row = @min(self.selection.index -| self.selection.first, a.h - 1);
        self.selection.first = bar.firstAt(top);
        self.selection.index = self.selection.first + visible_row;
        self.stale_press = false;
        self.rejected = false;
        return .changed;
    }

    fn process(self: *Picker, ev: input.Event) Result {
        switch (self.paste.feed(ev)) {
            .complete => |bytes| {
                var end = bytes.len;
                if (self.line_paste and end > 0) {
                    if (std.mem.endsWith(u8, bytes, "\r\n")) {
                        end -= 2;
                    } else if (bytes[end - 1] == '\n' or bytes[end - 1] == '\r') {
                        end -= 1;
                    }
                    if (end == 0) return .rejected;
                }
                return self.insert(bytes[0..end]);
            },
            .pending => return .ignored,
            .rejected => return .rejected,
            .other => {},
        }
        if (ev == .mouse) {
            const m = ev.mouse;
            if (m.kind == .press or (m.kind == .move and m.button == .none)) self.thumb_offset = null;
            if (self.query_pointer.handle(&self.editor, m)) return .changed;
            const a = self.painted.area;
            if (m.kind != .press or m.x < a.x or m.y < a.y or m.x - a.x >= a.w or m.y - a.y >= a.h) return self.handleScrollbar(m);
            const row = m.y - a.y;
            if (self.area.h == 0 or self.count != self.painted.count) {
                // Only a press over a former item can imply an attempted
                // choice. Ignore empty space, the scrollbar and wheel input.
                if (m.button == .left and row < self.painted.count -| self.painted.first)
                    self.stale_press = true;
                return .ignored;
            }
            switch (m.button) {
                .wheel_up => return self.move(-3),
                .wheel_down => return self.move(3),
                .left => {
                    if (row >= self.count -| self.painted.first) return .ignored;
                    self.rejected = false;
                    self.stale_press = false;
                    self.selection = .{ .first = self.painted.first, .index = self.painted.first + row };
                    return .changed;
                },
                else => return .ignored,
            }
        }
        if (ev != .key) return .ignored;
        const k = ev.key;
        if (!k.mods.ctrl and !k.mods.alt) switch (k.code) {
            .escape => return .cancelled,
            .enter => {
                if (k.mods.shift) return .ignored;
                return switch (self.confirmation()) {
                    .current => .{ .chosen = self.selected().? },
                    .pending_paste, .rejected => .rejected,
                    else => .ignored,
                };
            },
            .up => return self.move(-1),
            .down => return self.move(1),
            .page_up => return self.move(-@as(isize, @intCast(@max(1, self.rows)))),
            .page_down => return self.move(@intCast(@max(1, self.rows))),
            .char => {
                var buf: [4]u8 = undefined;
                if (k.cp > 0x10ffff) return .rejected;
                const n = std.unicode.utf8Encode(k.cp, &buf) catch return .rejected;
                return self.insert(buf[0..n]);
            },
            else => {},
        };
        const before = self.editor.revision;
        if (!self.editor.handle(k)) return .ignored;
        if (self.editor.revision != before or k.isCtrl('u')) self.filter();
        return .changed;
    }

    pub fn draw(self: *Picker, c: core.Canvas, theme: widgets.Theme) void {
        self.drawFocused(c, theme, true);
    }

    /// A standalone prompt can use the empty part of its filter for shortcuts.
    /// Keep every result row and give the full field back to the first edit.
    pub fn drawPrompt(self: *Picker, c: core.Canvas, theme: widgets.Theme) void {
        self.draw(c, theme);
        if (c.h < 2 or self.query().len != 0 or self.rejected or self.paste.active) return;
        const start = 2 + filter_placeholder.len + 2;
        if (c.w < start + "Esc".len + 1) return;
        const bar = c.view(.{ .x = start, .w = c.w - start - 1, .h = 1 });
        var options = hints.Options.themed(theme);
        options.alignment = .right;
        options.key.bg = theme.selected;
        options.label.bg = theme.selected;
        _ = hints.draw(bar, &.{
            .{ .key = if (self.count > 1) "↑↓" else "" },
            .{ .key = if (self.confirmable() != null) "Enter" else "", .label = "select", .compact = "", .priority = 1 },
            .{ .key = "Esc", .label = "cancel", .compact = "", .priority = 2 },
        }, options) catch unreachable;
    }

    /// Share the picker with other focusable controls. Keep the selection
    /// visible when another control owns the keyboard.
    pub fn drawFocused(self: *Picker, c: core.Canvas, theme: widgets.Theme, focused: bool) void {
        self.drawWith(c, Appearance.themed(theme, focused));
    }

    /// Apply a scoped system without changing selection or hit geometry.
    /// Only focused and disabled participate. The host still routes events.
    pub fn drawStyled(self: *Picker, c: core.Canvas, sys: *const design.System, state: design.State) void {
        self.drawWith(c, Appearance.styled(sys, state));
    }

    fn drawWith(self: *Picker, c: core.Canvas, appearance: Appearance) void {
        const look = appearance.inWindow(c);
        look.drawRows(self, c, LabelContext{ .owner = self, .styles = &look.rows }, drawLabel);
        self.painted.labels = .single;
    }

    pub const Row = struct {
        /// Original source index, independent of sorting or filtering.
        index: usize,
        /// Empty for an externally supplied match without a label.
        label: []const u8,
        selected: bool,
        style: core.Style,
    };

    const LabelContext = struct { owner: *Picker, styles: *const widgets.ListStyles };

    fn drawLabel(ctx: LabelContext, row: core.Canvas, item: Row) void {
        const pad = LabelLayout.single.rowPadding(ctx.owner, row.w, item.label);
        var caption = item;
        if (item.selected) {
            if (pad > 0) row.put(0, 0, '>', ctx.styles.marker) else caption.style = ctx.styles.compact_label orelse item.style;
        }
        const label = row.view(.{ .x = pad, .w = row.w - pad, .h = 1 });
        ctx.owner.paintLabel(label, caption);
    }

    /// Draw the label after custom row decorations. A one-column row
    /// requires repaint before confirming a different selection. External
    /// matches without source labels can only be checked at paint time.
    pub fn paintLabel(self: *Picker, label: core.Canvas, item: Row) void {
        const caption = widgets.actionCaption(item.label, label.w);
        if (item.selected and (label.w == 1 or (caption == null and self.labels.len == 0)))
            self.painted.confirmation = .{ .only = if (caption != null) item.index else null };
        const text = caption orelse {
            label.put(0, 0, '↔', item.style);
            return;
        };
        if (label.w <= 2) {
            _ = label.text(0, 0, text, item.style);
        } else widgets.label(label, text, .left, item.style);
    }

    /// For hosts painting their own list. Call once before drawing rows.
    /// Pass the absolute content rectangle excluding the query and scrollbar.
    /// Snapshot the visible origin independently of subsequent keyboard moves.
    pub fn beginRows(self: *Picker, area: core.Rect) void {
        self.query_pointer = .{};
        self.recordRows(area);
    }

    /// Like beginRows, with a single-line query painted on row 0 of c.
    /// Retain the painted origin through a drag and ignore warning labels.
    pub fn beginRowsWithQuery(self: *Picker, area: core.Rect, c: core.Canvas, focused: bool) void {
        if (self.rejected) {
            self.query_pointer = .{};
        } else self.query_pointer.painted(&self.editor, c, focused);
        if (!focused or !c.grid.window_focused) {
            self.thumb_offset = null;
            if (self.paste.active) self.paste.displaced = true;
        }
        self.recordRows(area);
    }

    fn recordRows(self: *Picker, area: core.Rect) void {
        if (self.count != self.painted.count or !std.meta.eql(area, self.area)) self.thumb_offset = null;
        self.area = area;
        self.rows = area.h;
        self.selection.fit(self.count, area.h);
        self.painted = .{ .area = area, .first = self.selection.first, .count = self.count };
        if (area.w == 0 or area.h == 0) {
            self.painted.confirmation = .{ .only = null };
        } else self.stale_press = false;
    }

    /// Paint and enable the track directly beside a beginRows area.
    /// Pass the full list canvas, including the last column for the track.
    pub fn drawScrollbar(self: *Picker, list: core.Canvas, theme: widgets.Theme) void {
        self.painted.scrollbar = true;
        widgets.scrollbar(list, self.count, self.selection.first, theme);
    }

    /// Keep the built-in query, selection, scroll and hit testing, and
    /// paint your own one-line rows. Each row is already clipped and
    /// cleared to item.style. Draw a visible selection cue in mono too.
    /// On one line, share the row between the query and selected item.
    /// Fewer than six columns cannot fit both. Enter waits for a resize.
    pub fn drawRows(self: *Picker, c: core.Canvas, theme: widgets.Theme, focused: bool, ctx: anytype, comptime paint: fn (@TypeOf(ctx), core.Canvas, Row) void) void {
        const look = Appearance.themed(theme, focused).inWindow(c);
        look.drawRows(self, c, ctx, paint);
    }
};

/// Rebuild the borrowed match buffer after a temporary review. Keep the
/// editor, any pending input and the original position in the search list.
pub fn restoreSearch(p: *Picker, selection: widgets.Selection) void {
    const rejected = p.rejected;
    p.filter();
    p.selection = selection;
    p.rejected = rejected;
}

/// Shared with MultiPicker and the layout recorder. A headless picker
/// starts with .any even though its area is empty. A painted Grow
/// placeholder uses .only with an empty area and must block confirmation.
pub fn checkConfirmation(p: *const Picker, checked: bool, usable: bool) Picker.Confirmation {
    if (p.paste.active) return .pending_paste;
    if (p.rejected) return .rejected;
    if (p.painted.confirmation == .retired) return .stale;
    if (!usable or (p.painted.confirmation == .only and (p.painted.area.w == 0 or p.painted.area.h == 0)))
        return .too_small;
    if (p.stale_press) return .stale;
    if (checked) return .checked;
    const index = p.selected() orelse return .no_matches;
    switch (p.painted.confirmation) {
        .retired => unreachable,
        .any => {},
        .only => |shown| {
            if (p.area.h == 0) return .stale;
            if (shown == null and (p.painted.labels == null or !p.readable(index))) return .unreadable;
            if (index != shown) return .stale;
        },
    }
    return if (p.readable(index)) .current else .unreadable;
}

// Shared by typed lists and both pickers. Resolve once per state, never
// once per row. A label or marker inherits the surface unless explicitly set.
pub fn listStyles(sys: *const design.System, focused: bool, disabled: bool) widgets.ListStyles {
    const normal = design.State{ .disabled = disabled };
    const selected = design.State{ .disabled = disabled, .selected = true, .focused = focused };
    const surface = sys.style(.row, normal);
    const selected_surface = sys.style(.row, selected);
    var label = sys.style(.body, normal);
    var selected_label = sys.style(.body, selected);
    var marker = sys.style(.marker, selected);
    if (sys.styles.body.bg == null) {
        label.bg = surface.bg;
        selected_label.bg = selected_surface.bg;
    }
    if (sys.styles.marker.bg == null) marker.bg = selected_surface.bg;
    return .{
        .surface = surface,
        .label = label,
        .selected_surface = selected_surface,
        .selected_label = selected_label,
        .compact_label = if (focused and !disabled) marker else null,
        .marker = marker,
    };
}

pub const Appearance = struct {
    theme: widgets.Theme,
    system: ?*const design.System = null,
    focused: bool,
    disabled: bool = false,
    retain_query: bool = false,
    rows: widgets.ListStyles,

    pub fn themed(theme: widgets.Theme, focused: bool) Appearance {
        const selected = theme.selectionStyle(focused);
        return .{
            .theme = theme,
            .focused = focused,
            .rows = .{
                .surface = theme.normal(),
                .label = theme.normal(),
                .selected_surface = selected,
                .selected_label = selected,
                .marker = selected,
            },
        };
    }

    pub fn styled(sys: *const design.System, state: design.State) Appearance {
        const focused = state.focused and !state.disabled;
        return .{
            .theme = sys.theme,
            .system = sys,
            .focused = focused,
            .disabled = state.disabled,
            .rows = listStyles(sys, focused, state.disabled),
        };
    }

    // An inactive terminal keeps the same editor origin without a caret.
    pub fn inWindow(look: Appearance, c: core.Canvas) Appearance {
        if (c.grid.window_focused or !look.focused) return look;
        var background = if (look.system) |sys| styled(sys, .{}) else themed(look.theme, false);
        background.retain_query = true;
        return background;
    }

    fn surface(look: *const Appearance) core.Style {
        return if (look.system) |sys| sys.style(.body, .{ .disabled = look.disabled }) else look.theme.normal();
    }

    pub fn grow(look: *const Appearance, p: *Picker, c: core.Canvas) void {
        const normal = look.surface();
        c.clear(normal);
        p.beginRowsWithQuery(.{}, c.view(.{}), look.focused);
        const style = if (!look.focused) normal else if (look.system) |sys|
            sys.style(.marker, .{ .focused = true })
        else
            look.theme.focusStyle();
        _ = c.text(0, 0, if (c.w >= 4) "Grow" else "↔", style);
    }

    fn query(look: *const Appearance, p: *Picker, field: core.Canvas) void {
        if (!p.rejected) {
            widgets.field(field, &p.editor, filter_placeholder, look.focused or look.retain_query, look.theme);
            if (look.system) |sys| {
                if (look.disabled) field.restyle(.{ .fg = look.theme.muted, .add = look.theme.disabledAttrs() });
                field.restyle(sys.styles.field);
            }
            return;
        }
        const full = "! Input rejected   Edit or move";
        const medium = "! Rejected  Edit or move";
        const short = "! Edit or move";
        const retry = "! Retry";
        const text: []const u8 = if (field.w >= full.len)
            full
        else if (field.w >= medium.len)
            medium
        else if (field.w >= short.len)
            short
        else if (field.w >= retry.len)
            retry
        else
            "!";
        var warning = if (look.system) |sys| sys.style(.warning, .{ .disabled = look.disabled }) else core.Style{
            .fg = look.theme.accent,
            .bg = look.theme.bg,
            .attrs = .{ .bold = true },
        };
        if (look.system != null) field.clear(warning);
        _ = field.text(1, 0, text[1..], warning);
        if (look.focused and (look.system == null or !look.system.?.styles.warning.remove.reverse)) warning.attrs.reverse = true;
        field.put(0, 0, '!', warning);
    }

    pub fn drawRows(look: *const Appearance, self: *Picker, c: core.Canvas, ctx: anytype, comptime paint: fn (@TypeOf(ctx), core.Canvas, Picker.Row) void) void {
        const compact = c.h == 1;
        if (compact and c.w < 6) return look.grow(self, c);
        c.clear(look.surface());
        const theme = look.theme;
        const query_width = if (compact) c.w / 3 else c.w;
        const field = c.view(.{ .w = query_width, .h = 1 });
        look.query(self, field);
        const list = if (compact) blk: {
            const divider = if (look.system) |sys| sys.style(.secondary, .{ .disabled = look.disabled }) else core.Style{ .fg = theme.muted, .bg = theme.bg };
            c.put(query_width, 0, '│', divider);
            break :blk c.view(.{ .x = query_width + 1, .w = c.w - query_width - 1, .h = 1 });
        } else c.view(.{ .y = 1, .w = c.w, .h = c.h -| 1 });
        look.drawList(self, list, field, compact, ctx, paint);
    }

    /// Share the same clipping, row selection and pointer targets when
    /// the host replaces the query field with a read-only heading.
    pub fn drawList(look: *const Appearance, self: *Picker, list: core.Canvas, field: ?core.Canvas, compact: bool, ctx: anytype, comptime paint: fn (@TypeOf(ctx), core.Canvas, Picker.Row) void) void {
        const theme = look.theme;
        const scroll = needsScrollbar(list.w, list.h, self.count);
        const width = list.w - @as(usize, @intFromBool(scroll));
        const area = core.Rect{ .x = list.ox, .y = list.oy, .w = width, .h = list.h };
        if (field) |query_field|
            self.beginRowsWithQuery(area, query_field, look.focused or look.retain_query)
        else
            self.beginRows(area);
        if (list.h == 0 or width == 0) return;
        if (compact) self.painted.confirmation = .{ .only = self.selected() };
        if (self.count == 0) {
            const empty = if (look.system) |sys| sys.style(.secondary, .{ .disabled = look.disabled }) else core.Style{ .fg = theme.muted, .bg = theme.bg };
            widgets.label(list, "No matches", .left, empty);
            return;
        }
        const first = self.selection.first;
        for (self.matches[first..][0..@min(self.count - first, list.h)], 0..) |index, y| {
            const row = list.view(.{ .y = y, .w = width, .h = 1 });
            const active = first + y == self.selection.index;
            const style = if (active) look.rows.selected_label else look.rows.label;
            if (active) row.clear(look.rows.selected_surface) else if (look.system != null) row.clear(look.rows.surface);
            paint(ctx, row, .{
                .index = index,
                .label = if (index < self.labels.len) self.labels[index] else "",
                .selected = active,
                .style = style,
            });
        }
        if (scroll) {
            self.drawScrollbar(list, theme);
            if (look.disabled) list.view(.{ .x = width, .w = 1, .h = list.h }).restyle(.{ .add = theme.disabledAttrs() });
        }
    }
};

test "picker maps duplicate labels, keeps paste atomic, rejects stale hit regions" {
    const t = std.testing;
    var indices: [4]usize = undefined;
    var scratch: [12]u8 = undefined;
    const names = [_][]const u8{ "a", "波 Build", "c", "波 Build" };
    try t.expectError(error.InsufficientStorage, Picker.init(&names, indices[0..2], &scratch));
    var p = try Picker.init(&names, &indices, &scratch);
    var grid = try core.Grid.init(t.allocator, 18, 6);
    defer grid.deinit();
    const area = grid.canvas().view(.{ .x = 2, .y = 1, .h = 4, .w = 12 });
    p.draw(area, .{});
    const click = input.Event{ .mouse = .{ .x = 3, .y = 3, .button = .left, .kind = .press } };
    try t.expect(p.handle(click) == .changed and p.selected() == 1);
    _ = p.handle(.paste_begin);
    for ("波 b") |b| _ = p.handle(.{ .paste_byte = b });
    try t.expect(p.handle(.paste_end) == .changed and p.count == 2);
    try t.expect(p.handle(click) == .ignored and p.selected() == 1);
    p.draw(area, .{});
    _ = p.handle(click);
    try t.expectEqual(3, p.handle(.{ .key = .{ .code = .enter } }).chosen);
    _ = p.handle(.paste_begin);
    try t.expect(p.handle(.paste_end) == .ignored);
    try t.expectEqualStrings("波 b", p.query());
    try t.expectEqual(3, p.selected().?);
    for ([_][]const u8{ "1234567", "xx", "\r", "\xff" }) |bad| {
        _ = p.handle(.paste_begin);
        try t.expect(p.confirmable() == null);
        for (bad) |b| _ = p.handle(.{ .paste_byte = b });
        try t.expect(p.handle(.paste_end) == .rejected);
        try t.expect(p.confirmable() == null);
        try t.expectEqualStrings("波 b", p.query());
        try t.expectEqual(3, p.selected().?);
    }
    _ = p.handle(.{ .key = .{ .code = .char, .cp = 'z' } });
    try t.expect(p.selected() == null and p.handle(.{ .key = .{ .code = .enter } }) == .ignored);
    p.reset();
    for (0..12) |i| {
        p.draw(area.view(.{ .w = i, .h = i % 5 }), .{});
        _ = p.handle(.{ .key = .{ .code = .page_down } });
    }
    try t.expectEqual(3, p.selected().?);
    try t.expect(p.handle(.{ .key = .{ .code = .escape } }) == .cancelled);
}

test "two-column picker preserves a wide label as focus and selection move" {
    var storage: Picker.Storage(2, 8) = undefined;
    var p = try storage.init(&.{ "海", "波" });
    var grid = try core.Grid.init(std.testing.allocator, 2, 3);
    defer grid.deinit();
    const c = grid.canvas();
    p.drawFocused(c, .{}, false);
    try std.testing.expect(c.get(0, 1).cp == '海' and c.get(0, 1).style.attrs.underline);
    try std.testing.expect(p.handle(.{ .key = .{ .code = .down } }) == .changed);
    p.drawFocused(c, .{}, true);
    try std.testing.expect(c.get(0, 2).cp == '波' and c.get(0, 2).style.attrs.reverse);
    try std.testing.expect(c.get(1, 2).cp == 0 and !c.get(0, 1).style.attrs.underline);
}

fn feedPaste(picker: *Picker, bytes: []const u8) Picker.Result {
    _ = picker.handle(.paste_begin);
    for (bytes) |b| _ = picker.handle(.{ .paste_byte = b });
    return picker.handle(.paste_end);
}

test "prompt hints keep five rows, make way for the query and leave one-line previews intact" {
    const t = std.testing;
    var storage: Picker.Storage(5, 64) = undefined;
    var p = try storage.init(&.{ "alpha", "beta", "delta", "omega", "Tokyo" });
    var grid = try core.Grid.init(t.allocator, 40, 6);
    defer grid.deinit();
    const c = grid.canvas();
    p.drawPrompt(c, .{});
    try t.expectEqual(5, p.rows);
    try t.expectEqual('T', c.get(2, 5).cp);
    try t.expectEqual('l', c.get(38, 0).cp);
    const compact = c.view(.{ .w = 16, .h = 4 });
    p.drawPrompt(compact, .{});
    try t.expectEqual('F', compact.get(2, 0).cp);
    try t.expectEqual('E', compact.get(12, 0).cp);
    try t.expectEqual('c', compact.get(14, 0).cp);
    _ = p.handle(.{ .key = .{ .code = .char, .cp = 'T' } });
    p.drawPrompt(compact, .{});
    try t.expectEqual('T', compact.get(0, 0).cp);
    try t.expectEqual(' ', compact.get(12, 0).cp);
    p.reset();
    p.drawPrompt(c.view(.{ .h = 1, .w = c.w }), .{});
    try t.expectEqual('│', c.get(13, 0).cp);
    try t.expectEqual('a', c.get(16, 0).cp);
}

test "line prompts accept one clipboard line ending up to the full query limit" {
    const t = std.testing;
    const long = "A" ** 4093 ++ "波";
    const labels = [_][]const u8{ "first", "second", long };
    var indices: [3]usize = undefined;
    var scratch: Picker.LineBuffer = undefined;
    var p = try Picker.initLinePrompt(&labels, &indices, &scratch);
    const enter = input.Event{ .key = .{ .code = .enter } };
    for ([_][]const u8{ "second\n", "second\r\n", "second\r" }) |line| {
        p.reset();
        try t.expect(feedPaste(&p, line) == .changed);
        try t.expectEqualStrings("second", p.query());
        try t.expectEqual(@as(usize, 1), p.handle(enter).chosen);
    }
    p.reset();
    try t.expect(feedPaste(&p, long ++ "\r\n") == .changed);
    try t.expectEqual(@as(usize, 2), p.handle(enter).chosen);
    try t.expectEqualStrings(long, p.query());
    try t.expect(p.handle(.{ .key = .{ .code = .char, .cp = 'b' } }) == .rejected);
    try t.expect(p.handle(enter) == .rejected);
}

test "failed filtering never confirms a stale result and shows how to recover" {
    const t = std.testing;
    var indices: [2]usize = undefined;
    var scratch: Picker.LineBuffer = undefined;
    var p = try Picker.initLinePrompt(&.{ "first", "second" }, &indices, &scratch);
    const enter = input.Event{ .key = .{ .code = .enter } };
    for ([_][]const u8{ "\r\n", "second\n\n", "first\nsecond", "b\x00", "\xff", "a" ** 4097, "x" ** 4099 }) |bad| {
        try t.expect(feedPaste(&p, bad) == .rejected);
        try t.expect(p.rejected and p.handle(enter) == .rejected);
        try t.expect(p.selected() == 0 and p.query().len == 0);
    }
    var grid = try core.Grid.init(t.allocator, 42, 3);
    defer grid.deinit();
    p.draw(grid.canvas(), .{});
    try t.expectEqual(@as(u21, '!'), grid.canvas().get(0, 0).cp);
    _ = p.handle(.{ .key = .{ .code = .down } });
    try t.expectEqual(@as(usize, 1), p.handle(enter).chosen);
    try t.expect(feedPaste(&p, "\x00") == .rejected);
    try t.expect(feedPaste(&p, "sec") == .changed);
    try t.expectEqual(@as(usize, 1), p.handle(enter).chosen);
    try t.expect(feedPaste(&p, "\x00") == .rejected);
    _ = p.handle(.{ .key = .{ .code = .char, .cp = 'u', .mods = .{ .ctrl = true } } });
    try t.expectEqual(@as(usize, 0), p.handle(enter).chosen);

    var embedded = try Picker.init(p.labels, &indices, &scratch);
    try t.expect(feedPaste(&embedded, "second\n") == .rejected);
    try t.expect(embedded.handle(enter) == .rejected);
    embedded.reset();
    try t.expectEqual(@as(usize, 0), embedded.handle(enter).chosen);
}

test "picker folds mixed scripts and keeps original query, indices and duplicate order" {
    const t = std.testing;
    const labels = [_][]const u8{ "other", "ÉCOLE", "ΟΔΟΣ", "Проект", "οδός", "οδΟς", "Straße", "東京" };
    var storage: Picker.Storage(labels.len, 64) = undefined;
    var p = try storage.init(&labels);
    const Case = struct { []const u8, []const usize };
    for ([_]Case{
        .{ "éco", &.{1} },
        .{ "οδος", &.{ 2, 5 } },
        .{ "ΟΔΌΣ", &.{4} },
        .{ "РОЕ", &.{3} },
        .{ "STRAẞE", &.{6} },
        .{ "STRASSE", &.{} },
        .{ "京", &.{7} },
    }) |case| {
        const query, const expected = case;
        p.reset();
        try t.expect(feedPaste(&p, query) == .changed);
        try t.expectEqualStrings(query, p.query());
        try t.expectEqualSlices(usize, expected, p.matches[0..p.count]);
    }
    p.reset();
    for ([_]u21{ 'ο', 'δ', 'ο', 'Σ' }) |cp|
        try t.expect(p.handle(.{ .key = .{ .code = .char, .cp = cp } }) == .changed);
    try t.expect(p.handle(.{ .key = .{ .code = .down } }) == .changed);
    try t.expectEqual(5, p.handle(.{ .key = .{ .code = .enter } }).chosen);
}

test "custom picker delegates rows and resets the host's matches after edits" {
    var indices: [2]usize = .{ 17, 43 };
    var scratch: [64]u8 = undefined;
    var p = try Picker.initCustom(&indices, &scratch);
    p.count = 2;
    try std.testing.expect(p.handle(.{ .key = .{ .code = .down } }) == .changed);
    try std.testing.expectEqual(43, p.selected().?);
    var grid = try core.Grid.init(std.testing.allocator, 12, 3);
    defer grid.deinit();
    p.draw(grid.canvas(), .{});
    try std.testing.expect(feedPaste(&p, "π") == .changed);
    try std.testing.expect(p.selected() == null and p.count == 0);
}

test "custom rows retain filtering, original indices and clipped click targets" {
    const t = std.testing;
    const Counter = struct {
        calls: usize = 0,
        last: usize = 0,
        fn paint(self: *@This(), c: core.Canvas, item: Picker.Row) void {
            self.calls += 1;
            self.last = item.index;
            _ = c.print(0, 0, "{d}{s}{s}", .{ item.index, if (item.selected) @as([]const u8, ">") else " ", item.label }, item.style);
        }
    };
    var grid = try core.Grid.init(t.allocator, 15, 5);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 8, .h = 3 });
    var storage = Picker.Storage(4, 32){};
    var p = try storage.init(&.{ "one", "中文", "test", "two" });
    var count = Counter{};
    p.drawRows(c, .{}, true, &count, Counter.paint);
    try t.expectEqual(2, count.calls);
    try t.expectEqual('0', c.get(0, 1).cp);
    try t.expect(p.handle(.{ .key = .{ .code = .char, .cp = 't' } }) == .changed);
    const click = input.Event{ .mouse = .{ .x = 3, .y = 3, .button = .left, .kind = .press } };
    try t.expect(p.handle(click) == .ignored);
    p.drawRows(c, .{}, true, &count, Counter.paint);
    try t.expectEqual(4, count.calls);
    try t.expectEqual(3, count.last);
    try t.expectEqual('2', c.get(0, 1).cp);
    try t.expect(p.handle(click) == .changed and p.selected() == 3);
    p.drawRows(c, .{}, false, &count, Counter.paint);
    try t.expectEqual('>', c.get(1, 2).cp);
    try t.expect(c.get(1, 2).style.attrs.underline);
    try t.expectEqual(' ', grid.canvas().get(10, 2).cp);
}

test "a stale press cannot confirm the first new match in a batch" {
    const t = std.testing;
    const labels = [_][]const u8{ "zero", "one", "Café A", "three", "four", "Café B" };
    var storage: Picker.Storage(labels.len, 12) = undefined;
    var p = try storage.init(&labels);
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 4, .y = 1, .w = 10, .h = 3 });
    const click = input.Event{ .mouse = .{ .x = 5, .y = 3, .kind = .press, .button = .left } };
    const enter = input.Event{ .key = .{ .code = .enter } };
    for ([_]bool{ false, true }) |focused| {
        p.reset();
        p.drawFocused(c, .{}, focused);
        try t.expect(feedPaste(&p, "café") == .changed);
        try t.expect(p.handle(click) == .ignored);
        try t.expect(p.selected() == 2 and p.confirmable() == null);
        try t.expect(p.handle(enter) == .ignored);
        try t.expect(p.handle(enter) == .ignored and !p.rejected);
        p.drawFocused(c, .{}, focused);
        try t.expectEqual(2, p.confirmable().?);
        try t.expectEqual(2, p.handle(enter).chosen);
        try t.expect(p.handle(click) == .changed);
        try t.expectEqual(5, p.handle(enter).chosen);
    }
}

test "only discarded left presses on previously painted items block activation" {
    const t = std.testing;
    var storage: Picker.Storage(3, 16) = undefined;
    var p = try storage.init(&.{ "other", "aa", "ab" });
    var grid = try core.Grid.init(t.allocator, 16, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 8, .h = 5 });
    const click = input.Mouse{ .x = 2, .y = 2, .button = .left, .kind = .press };
    const enter = input.Event{ .key = .{ .code = .enter } };
    // A keyboard-only prompt can submit even before its first frame.
    try t.expect(feedPaste(&p, "a") == .changed);
    try t.expectEqual(1, p.handle(enter).chosen);
    p.reset();
    p.draw(c, .{});
    try t.expect(feedPaste(&p, "a") == .changed);
    for ([_]input.Mouse{
        .{ .x = 2, .y = 2, .button = .left, .kind = .release },
        .{ .x = 2, .y = 2, .button = .left, .kind = .move },
        .{ .x = 2, .y = 2, .button = .right, .kind = .press },
        .{ .x = 2, .y = 2, .button = .wheel_down, .kind = .press },
        .{ .x = 2, .y = 1, .button = .left, .kind = .press }, // query
        .{ .x = 2, .y = 5, .button = .left, .kind = .press }, // blank
        .{ .x = 10, .y = 2, .button = .left, .kind = .press }, // outside
    }) |m| {
        try t.expect(p.handle(.{ .mouse = m }) == .ignored);
        try t.expectEqual(1, p.handle(enter).chosen);
    }
    try t.expect(p.handle(.{ .mouse = click }) == .ignored);
    try t.expect(p.handle(.{ .key = .{ .code = .left } }) == .changed);
    try t.expect(p.handle(enter) == .ignored);
    p.draw(c.view(.{ .w = 5, .h = 1 }), .{}); // no preview
    try t.expect(p.stale_press and p.handle(enter) == .ignored);
    try t.expect(p.handle(.{ .key = .{ .code = .down } }) == .changed);
    try t.expect(!p.stale_press and p.handle(enter) == .ignored);
    p.draw(c.view(.{ .w = 8, .h = 1 }), .{});
    try t.expectEqual(2, p.handle(enter).chosen);
}

test "a queued click after page navigation resolves the painted slice" {
    const t = std.testing;
    var storage: Picker.Storage(8, 16) = undefined;
    var p = try storage.init(&.{ "0", "1", "2", "3", "4", "5", "6", "7" });
    var grid = try core.Grid.init(t.allocator, 16, 3);
    defer grid.deinit();
    p.selection.index = 4;
    p.draw(grid.canvas(), .{});
    try t.expectEqual(3, p.selection.first);
    try t.expect(p.handle(.{ .key = .{ .code = .page_down } }) == .changed);
    p.selection.fit(p.count, p.rows); // Host has already revealed the next viewport.
    try t.expectEqual(5, p.selection.first);
    const click = input.Event{ .mouse = .{ .x = 0, .y = 1, .button = .left, .kind = .press } };
    try t.expect(p.handle(click) == .changed);
    try t.expectEqual(3, p.handle(.{ .key = .{ .code = .enter } }).chosen);
    try t.expectEqual(3, p.selection.first);
}

test "modified word keys edit the filter without stealing host commands" {
    const t = std.testing;
    var storage: Picker.Storage(2, 32) = .{};
    var p = try storage.init(&.{ "東京　大阪", "東京　京都" });
    try t.expect(p.insert("東京　大阪") == .changed);
    try t.expect(p.handle(.{ .key = .{ .code = .left, .mods = .{ .alt = true, .shift = true } } }) == .changed);
    try t.expectEqualStrings("大阪", p.editor.selected());
    try t.expectEqual(1, p.count);
    try t.expect(p.handle(.{ .key = .{ .code = .delete, .mods = .{ .ctrl = true } } }) == .changed);
    try t.expectEqual(2, p.count);
    try t.expectEqualStrings("東京　", p.query());
    try t.expect(p.handle(.{ .key = .{ .code = .enter, .mods = .{ .alt = true } } }) == .ignored);
    try t.expect(p.handle(.{ .key = .{ .code = .char, .cp = 'u', .mods = .{ .alt = true } } }) == .ignored);
    try t.expectEqualStrings("東京　", p.query());
}

test "standalone query drag uses painted cells and leaves the result alone" {
    const t = std.testing;
    var storage: Picker.Storage(2, 32) = .{};
    var p = try storage.init(&.{ "A海", "AB" });
    var g = try core.Grid.init(t.allocator, 24, 6);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 2, .y = 1, .w = 10, .h = 4 });
    try t.expect(feedPaste(&p, "A海") == .changed);
    p.draw(c, .{});
    const press = input.Event{ .mouse = .{ .x = 3, .y = 1, .kind = .press, .button = .left } };
    const release = input.Event{ .mouse = .{ .x = 12, .y = 3, .kind = .release, .button = .none } };
    try t.expect(p.handle(press) == .changed);
    try t.expect(p.handle(.{ .mouse = .{ .x = 5, .y = 1, .kind = .move, .button = .none } }) == .ignored);
    try t.expect(p.handle(release) == .ignored);
    try t.expectEqualStrings("", p.editor.selected());
    try t.expect(p.handle(press) == .changed);
    try t.expect(p.handle(release) == .changed);
    try t.expectEqualStrings("海", p.editor.selected());
    try t.expectEqual(0, p.confirmable().?);
    try t.expect(feedPaste(&p, "B") == .changed);
    try t.expectEqualStrings("AB", p.query());
    try t.expectEqual(1, p.confirmable().?);
    try t.expect(p.handle(press) == .ignored); // old painted query
    p.draw(c, .{});
    try t.expect(p.handle(press) == .changed);
    p.drawFocused(c, .{}, false);
    try t.expect(p.handle(release) == .ignored);
    p.draw(c, .{});
    _ = p.handle(press);
    p.draw(c.view(.{ .w = 5, .h = 4 }), .{});
    try t.expect(p.handle(release) == .ignored);
    p.beginRows(.{ .x = 0, .y = 2, .w = 10, .h = 2 });
    try t.expect(p.handle(press) == .ignored); // caller now draws its own query
}

test "a new query edit supersedes a paste whose tail was consumed by a router" {
    const t = std.testing;
    var storage: Picker.Storage(2, 16) = .{};
    var p = try storage.init(&.{ "sea", "bay" });
    _ = p.handle(.paste_begin);
    _ = p.handle(.{ .paste_byte = 's' });
    try t.expect(p.confirmable() == null);
    try t.expect(p.handle(.{ .key = .{ .code = .char, .cp = 'b' } }) == .changed);
    try t.expectEqual(1, p.confirmable().?);
    try t.expectEqualStrings("b", p.query());
    try t.expect(p.handle(.paste_end) == .rejected);
    try t.expectEqualStrings("b", p.query());
    try t.expect(p.confirmable() == null);
}

test "query warning cannot move the cursor and a displaced paste cannot overwrite text" {
    const t = std.testing;
    var storage: Picker.Storage(1, 16) = .{};
    var p = try storage.init(&.{"abcd"});
    var g = try core.Grid.init(t.allocator, 10, 2);
    defer g.deinit();
    try t.expect(feedPaste(&p, "abc") == .changed);
    p.draw(g.canvas(), .{});
    const press = input.Event{ .mouse = .{ .x = 1, .y = 0, .kind = .press, .button = .left } };
    _ = p.handle(.paste_begin);
    _ = p.handle(.{ .paste_byte = 'd' });
    try t.expect(p.handle(press) == .changed);
    try t.expect(p.handle(.paste_end) == .rejected);
    try t.expectEqualStrings("abc", p.query());
    try t.expect(p.confirmable() == null);
    p.draw(g.canvas(), .{});
    try t.expect(p.handle(press) == .ignored);
    try t.expect(p.confirmable() == null);
}

test "one line previews one source item and holds Enter until a changed selection is painted" {
    const t = std.testing;
    var storage: Picker.Storage(3, 32) = .{};
    var p = try storage.init(&.{ "alpha", "beta", "東京" });
    var grid = try core.Grid.init(t.allocator, 30, 4);
    defer grid.deinit();
    const row = grid.canvas().view(.{ .x = 2, .y = 1, .w = 24, .h = 1 });
    const enter = input.Event{ .key = .{ .code = .enter } };
    const down = input.Event{ .key = .{ .code = .down } };
    try t.expectEqual(0, p.handle(enter).chosen); // headless
    p.draw(row, .{});
    try t.expectEqual('│', row.get(8, 0).cp);
    try t.expectEqual('a', row.get(11, 0).cp);
    try t.expectEqual(0, p.handle(enter).chosen);
    try t.expect(p.handle(down) == .changed);
    try t.expect(p.selected() == 1 and p.confirmable() == null);
    try t.expect(p.handle(enter) == .ignored and !p.rejected);
    p.drawFocused(row, .{}, false);
    try t.expect(row.get(11, 0).cp == 'b' and row.get(11, 0).style.attrs.underline);
    try t.expectEqual(1, p.confirmable().?);
    try t.expect(feedPaste(&p, "東") == .changed);
    try t.expect(p.handle(enter) == .ignored);
    p.draw(row, .{});
    try t.expect(row.get(11, 0).cp == '東' and row.get(11, 0).style.attrs.reverse);
    try t.expectEqual(2, p.handle(enter).chosen);

    const click = input.Event{ .mouse = .{ .x = 13, .y = 1, .kind = .press, .button = .left } };
    try t.expect(p.handle(click) == .changed and p.query_pointer.drag == null);
    try t.expect(p.handle(.{ .mouse = .{ .x = 2, .y = 1, .kind = .press, .button = .left } }) == .changed);
    try t.expect(p.editor.cursor == 0 and p.query_pointer.drag != null);
    _ = p.handle(.{ .key = .{ .code = .char, .cp = 'u', .mods = .{ .ctrl = true } } });
    try t.expect(p.handle(click) == .ignored and p.confirmable() == null);
    p.draw(row, .{});
    try t.expectEqual(0, p.confirmable().?);
    try t.expect(feedPaste(&p, "bad\n") == .rejected);
    p.draw(row, .{});
    try t.expect(row.get(0, 0).cp == '!' and p.handle(enter) == .rejected);
    p.draw(grid.canvas(), .{});
    _ = p.handle(down);
    try t.expectEqual(1, p.handle(enter).chosen); // normal batched keys
}

test "tiny previews require visible results and recover through resize without losing query" {
    const t = std.testing;
    var storage: Picker.Storage(2, 16) = .{};
    var p = try storage.init(&.{ "東京", "大阪" });
    var grid = try core.Grid.init(t.allocator, 20, 3);
    defer grid.deinit();
    const enter = input.Event{ .key = .{ .code = .enter } };
    try t.expect(feedPaste(&p, "東") == .changed);
    for (0..12) |w| {
        const row = grid.canvas().view(.{ .w = w, .h = 1 });
        p.draw(row, .{});
        if (w < 6) {
            if (w > 0) try t.expectEqual(@as(u21, if (w >= 4) 'G' else '↔'), row.get(0, 0).cp);
            try t.expect(p.confirmable() == null and p.handle(enter) == .ignored);
            try t.expect(p.handle(.{ .key = .{ .code = .escape } }) == .cancelled);
        } else {
            var shown = false;
            for (w / 3 + 1..w) |x| if (row.get(x, 0).cp == '東') {
                try t.expectEqual(0, row.get(x + 1, 0).cp);
                shown = true;
            };
            try t.expect(shown and p.handle(enter).chosen == 0);
        }
    }
    for ([_]core.Rect{ .{ .w = 8, .h = 0 }, .{ .w = 0, .h = 3 }, .{ .w = 1, .h = 3 } }) |size| {
        p.draw(grid.canvas().view(size), .{});
        try t.expect(p.handle(enter) == .ignored);
    }
    p.draw(grid.canvas().view(.{ .w = 2, .h = 3 }), .{});
    try t.expectEqual('東', grid.canvas().get(0, 1).cp);
    try t.expectEqualStrings("東", p.query());
    try t.expectEqual(0, p.handle(enter).chosen);
}

test "one result row uses the last cell for the label, selection and wheel" {
    const t = std.testing;
    var g = try core.Grid.init(t.allocator, 12, 5);
    defer g.deinit();
    const c = g.canvas().view(.{ .x = 2, .y = 1, .w = 7, .h = 3 });
    const short = c.view(.{ .w = c.w, .h = 2 });
    var storage = Picker.Storage(4, 8){};
    var p = try storage.init(&.{ "   東京", "   大阪", "two", "three" });
    const last = input.Mouse{ .kind = .press, .button = .left, .x = 8, .y = 2 };
    var wheel = last;
    wheel.button = .wheel_down;
    const enter = input.Event{ .key = .{ .code = .enter } };
    p.draw(c, .{});
    try t.expect(p.painted.scrollbar and p.area.w == 6 and p.confirmable() == null);
    try t.expect(p.handle(.{ .mouse = last }) == .changed and p.thumb_offset != null);
    p.draw(short, .{});
    try t.expect(!p.painted.scrollbar and p.thumb_offset == null and p.area.w == 7);
    try t.expect(c.get(5, 1).cp == '東' and c.get(6, 1).cp == 0);
    try t.expect(p.handle(.{ .mouse = wheel }) == .changed and p.selected() == 3);
    // A click still targets the painted row until the next draw.
    try t.expect(p.handle(.{ .mouse = last }) == .changed and p.handle(enter).chosen == 0);
    try t.expect(feedPaste(&p, "\x00") == .rejected);
    p.draw(short, .{});
    try t.expect(p.handle(enter) == .rejected);
    try t.expect(p.handle(.{ .mouse = last }) == .changed and p.confirmable() == 0);
    // Two matches still overflow one row, including before the repaint.
    try t.expect(feedPaste(&p, " ") == .changed and p.count == 2 and p.confirmable() == 0);
    try t.expect(p.handle(.{ .mouse = last }) == .ignored and p.confirmable() == null);
    p.draw(short, .{});
    try t.expect(p.handle(enter).chosen == 0);
}

test "one result row keeps a readable label when a wider marker would crowd it out" {
    const t = std.testing;
    var g = try core.Grid.init(t.allocator, 8, 3);
    defer g.deinit();
    inline for (.{ Picker, @import("multi_picker.zig") }) |T| {
        const single = T == Picker;
        var storage = T.Storage(2, 8){};
        var control = try storage.init(&.{ if (single) "  海" else "    海", "OK" });
        const p = if (single) &control else &control.picker;
        const c = g.canvas().view(.{ .w = if (single) 4 else 8, .h = if (single) 2 else 3 });
        control.drawStyled(c, &.{}, .{ .focused = true });
        try t.expect(c.get(c.w - 2, 1).cp == '海' and c.get(c.w - 1, 1).cp == 0);
        try t.expect(p.confirmable() == 0);
        try t.expect(control.handle(.{ .mouse = .{ .x = c.w - 1, .y = 1, .kind = .press, .button = .left } }) == .changed);
        if (!single) try t.expect(control.isChecked(0));
        // Narrowing to the sole match must not make its label disappear.
        try t.expect(control.handle(.{ .key = .{ .code = .char, .cp = '海' } }) == .changed);
        try t.expect(p.count == 1 and p.confirmable() == 0);
        control.draw(c, .{});
        try t.expect(c.get(c.w - 2, 1).cp == '海' and p.confirmable() == 0);
    }
}

test "picker checks the actual caption after a click, filter, scrollbar change or resize" {
    const t = std.testing;
    const enter = input.Event{ .key = .{ .code = .enter } };
    var g = try core.Grid.init(t.allocator, 16, 6);
    defer g.deinit();
    const c = g.canvas();
    var storage = Picker.Storage(5, 32){};
    var p = try storage.init(&.{ "ok", "   削除", "　", "\u{200b}", "" });
    const narrow = c.view(.{ .w = 6, .h = 6 });
    p.draw(narrow, .{});
    try t.expect(p.confirmable() == 0);
    for (1..5) |index| {
        try t.expect(narrow.get(2, index + 1).cp == '↔');
        const e = input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = 0, .y = index + 1 } };
        try t.expect(p.handle(e) == .changed and p.selected() == index);
        try t.expect(p.confirmable() == null and p.handle(enter) == .ignored);
    }
    p.selection = .{ .index = 1 };
    for (1..8) |w| {
        p.draw(c.view(.{ .w = w, .h = 3 }), .{});
        try t.expect(p.handle(enter) == .ignored and p.selected() == 1);
    }
    // Filtering removes the scrollbar. The first glyph now fits exactly.
    try t.expect(feedPaste(&p, "削") == .changed and p.confirmable() == 1);
    p.draw(c.view(.{ .w = 7, .h = 3 }), .{});
    try t.expect(c.get(5, 1).cp == '削' and p.handle(enter).chosen == 1);
    p.reset();
    _ = p.handle(.{ .key = .{ .code = .down } });
    try t.expect(p.handle(enter) == .ignored); // scrollbar returns
    p.draw(c, .{});
    try t.expect(p.handle(enter).chosen == 1);
    _ = p.handle(.{ .key = .{ .code = .down } });
    try t.expect(p.handle(enter) == .ignored);

    // A host can supply its own identifying text, such as a row number.
    p.beginRows(.{ .w = 5, .h = 4 });
    try t.expect(p.handle(enter).chosen == 2);
}

test "picker rejection fits the measured query and never hides the focused warning" {
    const t = std.testing;
    var storage = Picker.Storage(1, 8){};
    var p = try storage.init(&.{"one"});
    var g = try core.Grid.init(t.allocator, 80, 3);
    defer g.deinit();
    const sys = design.System{ .styles = .{ .warning = .{ .fg = 0xfe12ca }, .secondary = .{ .fg = 0x809090 } } };
    try t.expect(feedPaste(&p, "z") == .changed and p.count == 0);
    try t.expect(feedPaste(&p, "\x00") == .rejected);
    for ([_]usize{ 6, 36, 56, 80, 36 }, [_]usize{ 1, 1, 1, 1, 3 }, [_][]const u8{
        "!", "! Retry", "! Edit or move", "! Rejected  Edit or move", "! Input rejected   Edit or move",
    }) |w, h, expected| {
        const c = g.canvas().view(.{ .w = w, .h = h });
        for ([_]bool{ true, false }) |focused| {
            p.drawStyled(c, &sys, .{ .focused = focused });
            for (expected, 0..) |ch, x| {
                const cell = c.get(x, 0);
                try t.expect(cell.cp == ch and cell.style.fg == 0xfe12ca);
                try t.expect(cell.style.attrs.reverse == (focused and x == 0));
            }
            if (h > 1) try t.expect(c.get(0, 1).style.fg == 0x809090);
            try t.expect(g.text_cursor == null and p.query_pointer.area.w == 0 and p.confirmable() == null);
        }
    }
    var custom = sys;
    custom.styles.warning.remove.reverse = true;
    p.drawStyled(g.canvas(), &custom, .{ .focused = true });
    try t.expect(!g.canvas().get(0, 0).style.attrs.reverse);
    try t.expectEqualStrings("z", p.query());
}

test "picker focus and disabled cues survive clipping, high contrast and mono" {
    const palette = @import("palette.zig");
    const t = std.testing;
    var g = try core.Grid.init(t.allocator, 28, 6);
    defer g.deinit();
    const root = g.canvas();
    inline for (.{ Picker, @import("multi_picker.zig") }) |T| {
        var storage = T.Storage(2, 8){};
        var control = try storage.init(&.{ "海", "blue" });
        const p = if (T == Picker) &control else &control.picker;
        for ([_]design.Preset{ .harbor, .high_contrast_light, .high_contrast_dark }) |preset| {
            const sys = design.System{ .theme = design.preset(preset) };
            const high = preset != .harbor;
            for ([_]bool{ true, false }) |disabled| {
                for ([_]bool{ false, true }) |rejected| for (0..5) |h| for (0..27) |w| {
                    p.rejected = rejected;
                    root.fill(root.bounds(), '~', .{});
                    const c = root.view(.{ .x = 1, .y = 1, .w = w, .h = h });
                    control.drawStyled(c, &sys, .{ .focused = true, .disabled = disabled });
                    for (g.cells, 0..) |cell, i| {
                        const x = i % g.w;
                        const y = i / g.w;
                        if (x == 0 or x > w or y == 0 or y > h) {
                            try t.expect(cell.cp == '~');
                            continue;
                        }
                        const attrs = cell.style.attrs;
                        if (disabled) {
                            try t.expect(!attrs.reverse and (if (high) attrs.italic and !attrs.dim else attrs.dim));
                        }
                        if (cell.cp != ' ' and cell.cp != 0)
                            try t.expect(palette.score(cell.style.fg, &.{cell.style.bg}) >= @as(f64, if (high) 7 else 4.5));
                    }
                    if (disabled) try t.expect(g.text_cursor == null);
                    if (w == 0 or h == 0) continue;
                    if (p.area.h == 0) {
                        try t.expect(c.get(0, 0).style.attrs.reverse == !disabled);
                        try t.expect(g.text_cursor == null and p.query_pointer.area.h == 0 and p.confirmable() == null);
                    } else if (!disabled) {
                        try t.expect((g.text_cursor == null) == rejected and c.get(0, 0).style.attrs.reverse);
                        if (rejected) try t.expect(c.get(0, 0).cp == '!' and p.query_pointer.area.w == 0);
                        const selected = root.get(p.area.x, p.area.y);
                        try t.expect(selected.style.attrs.reverse);
                    }
                };
            }
        }
    }
}

test "picker invalidation preserves the pending query and retires old targets" {
    const t = std.testing;
    var indices: [2]usize = undefined;
    var scratch: [24]u8 = undefined;
    var p = try Picker.init(&.{ "first", "last" }, &indices, &scratch);
    var grid = try core.Grid.init(t.allocator, 24, 5);
    defer grid.deinit();
    const enter = input.Event{ .key = .{ .code = .enter } };
    try t.expectEqual(0, p.handle(enter).chosen);
    p.draw(grid.canvas(), .{});
    _ = p.handle(.paste_begin);
    _ = p.handle(.{ .paste_byte = 'l' });
    p.invalidateView();
    try t.expectEqual(Picker.Confirmation.pending_paste, p.confirmation());
    try t.expect(p.handle(.paste_end) == .changed);
    try t.expectEqualStrings("l", p.query());
    try t.expectEqual(Picker.Confirmation.stale, p.confirmation());
    try t.expect(p.handle(enter) == .ignored);
    p.draw(grid.canvas(), .{});
    try t.expectEqual(1, p.handle(enter).chosen);
}

//! Optional metadata from one typed view. Attach recorder.sink() to
//! view.inspector before drawing. Keep the recorder at a stable address
//! until detached. Records are replaced on the next draw or invalidate.
//! Only enum tags and error names are retained as strings. No captions,
//! model pointers, canvases, or borrowed nodes survive a draw.
const std = @import("std");
const core = @import("core.zig");
const layout = @import("layout.zig");
const design = @import("design.zig");
const scene = @import("scene.zig");
const picker_impl = @import("picker.zig");

pub const Viewer = @import("inspection_viewer.zig");

pub const Kind = enum {
    row,
    column,
    panel,
    flow,
    form_row,
    scroll_column,
    label,
    paragraph,
    progress,
    sparkline,
    spacer,
    hint_bar,
    hint,
    button,
    checkbox,
    field,
    text_area,
    list,
    tabs,
    picker,
    multi_picker,
    slider,
    custom,
};

pub const ClipReason = enum { empty, track, padding, border, caption, text, covered, minimum };

/// A local reason a control would refuse confirmation on this frame.
/// Focus, modal scope and disabled state are independent. The application's
/// own validation rules are never evaluated here.
pub const InputIssue = enum {
    pending_paste,
    rejected,
    stale,
    no_matches,
    too_small,
    unreadable,
};

/// Snapshot of a picker. Indices are zero-based, with first in the
/// filtered order and selected in the original collection. Bounds are
/// absolute. A rejection replaces the query with a warning. A Grow
/// placeholder has no query or result area. No query or label is stored.
pub const PickerInfo = struct {
    query: core.Rect,
    results: core.Rect,
    count: usize,
    first: usize,
    selected: ?usize,
    /// All checked items, including hidden matches. Null for a single picker.
    checked: ?usize,
    /// Rows follow the snapshot of checks taken on entry, not the query.
    reviewing: bool = false,

    pub fn visible(self: PickerInfo) usize {
        return if (self.results.w == 0) 0 else @min(self.count -| self.first, self.results.h);
    }
};

/// The selected item of a drawn list or tab strip. The index is zero-based.
/// The slot is the absolute row (excluding any scrollbar) or tab rectangle.
/// Label width excludes a row marker and its padding. No label is retained.
pub const SelectionInfo = struct {
    index: usize,
    count: usize,
    slot: core.Rect,
    label_width: usize,
};

pub const Record = struct {
    kind: Kind,
    /// Static enum tag, independent of sparse numeric values.
    id: ?[]const u8 = null,
    parent: ?usize = null,
    /// Zero at each root, including a dialog body.
    depth: usize,
    scope: scene.Id,
    /// Absolute allocated cells and inner canvas after border, padding
    /// and single-row constraints. Offscreen placeholders expose no cells.
    outer: core.Rect,
    content: core.Rect,
    /// Visible region geometry, even if disabled or blocked by a modal.
    clip: ?core.Rect = null,
    /// Parent's resolved track or bounded specification, when applicable.
    track: ?layout.Track = null,
    spec: ?layout.TrackSpec = null,
    axis: ?layout.Axis = null,
    stack_below: usize = 0,
    stacked: bool = false,
    /// Requested spacing, before compacting to fit.
    gap: usize = 0,
    /// Semantic role for system-styled content. Composite widgets can
    /// have multiple roles. Style is a sample from the final painted grid.
    part: ?design.Part = null,
    style: ?core.Style = null,
    text_cells: ?usize = null,
    reason: ?ClipReason = null,
    input_issue: ?InputIssue = null,
    picker: ?PickerInfo = null,
    selection: ?SelectionInfo = null,
    focused: bool = false,
    captured: bool = false,
    pressed: bool = false,
    disabled: bool = false,
    hidden: bool = false,
    clipped: bool = false,
    offscreen: bool = false,
    blocked: bool = false,
    pointer: bool = false,
    focusable: bool = false,
    caption_visible: bool = true,

    /// One sample point, relative to outer. A panel samples its title
    /// or border, a label its first cell, most controls their content origin.
    sample_x: usize = 0,
    sample_y: usize = 0,

    /// Available cells for the selected caption, or the inner control width.
    pub fn textWidth(self: *const Record) usize {
        return if (self.selection) |s| s.label_width else self.content.w;
    }

    /// Read only the state produced by this draw. A checked set can be
    /// submitted when none of its items match the current filter.
    pub fn recordMultiPicker(self: *Record, m: *const @import("multi_picker.zig")) void {
        self.pickerState(&m.picker, m.total, m.reviewing(), m.confirmation());
    }

    pub fn recordPicker(self: *Record, p: *const picker_impl.Picker, checked: ?usize) void {
        const area = p.painted.area;
        self.pickerState(p, checked, false, picker_impl.checkConfirmation(p, (checked orelse 0) != 0, area.w > 0 and area.h > 0));
    }

    fn pickerState(self: *Record, p: *const picker_impl.Picker, checked: ?usize, reviewing: bool, state: picker_impl.Picker.Confirmation) void {
        const results = p.painted.area;
        const small = results.w == 0 or results.h == 0;
        self.picker = .{
            .query = p.query_pointer.area,
            .results = results,
            .count = p.count,
            .first = p.painted.first,
            .selected = p.selected(),
            .checked = checked,
            .reviewing = reviewing,
        };
        self.input_issue = switch (state) {
            .current, .checked => null,
            inline else => |issue| @field(InputIssue, @tagName(issue)),
        };
        if (self.reason == null) {
            if (small) self.reason = .minimum else if (self.input_issue == .unreadable) self.reason = .caption;
        }
        if (self.part != null) self.part = if (small) .marker else if (p.rejected) .warning else .field;
    }
};

pub const Stats = struct {
    generation: usize = 0,
    /// Includes entries omitted for lack of capacity.
    seen: usize = 0,
    omitted: usize = 0,
    controls: usize = 0,
    /// Counts below describe the retained records only.
    offscreen: usize = 0,
    clipped: usize = 0,
    disabled: usize = 0,
    error_name: ?[]const u8 = null,
};

/// Facts supplied by a custom painter. Use the same rectangles as its
/// event handler. Coordinates are absolute, including for nested canvases.
pub const Note = struct {
    parent: ?usize = null,
    content: ?core.Rect = null,
    part: ?design.Part = null,
    text_cells: ?usize = null,
    reason: ?ClipReason = null,
    focused: bool = false,
    disabled: bool = false,
    pointer: bool = false,
    focusable: bool = false,
};

pub fn Recorder(comptime capacity: usize) type {
    return struct {
        storage: [capacity]Record = undefined,
        output: Sink = .{},

        pub fn sink(self: *@This()) *Sink {
            self.output.storage = &self.storage;
            return &self.output;
        }
    };
}

fn contains(r: core.Rect, x: usize, y: usize) bool {
    return x >= r.x and x - r.x < r.w and y >= r.y and y - r.y < r.h;
}

pub const Sink = struct {
    storage: []Record = &.{},
    stats: Stats = .{},
    // The extra level holds actions inside a hint bar at maximum depth.
    ancestors: [@import("scroll_form.zig").max_depth + 1]usize = undefined,
    next_track: ?layout.Track = null,
    next_spec: ?layout.TrackSpec = null,
    uncertain_hits: bool = false,

    pub fn init(storage: []Record) Sink {
        return .{ .storage = storage };
    }

    pub fn records(self: *const Sink) []const Record {
        return self.storage[0 .. self.stats.seen - self.stats.omitted];
    }

    pub fn find(self: *const Sink, id: []const u8) ?usize {
        for (self.records(), 0..) |r, i| if (std.mem.eql(u8, r.id orelse continue, id)) return i;
        return null;
    }

    /// Same pointer eligibility and stacking order as UI.hit at draw time,
    /// ignoring capture. If omitted controls may overlap, fail closed.
    pub fn hit(self: *const Sink, x: usize, y: usize) ?usize {
        if (self.uncertain_hits) return null;
        const items = self.records();
        var i = items.len;
        while (i != 0) {
            i -= 1;
            const r = &items[i];
            if (r.blocked or !r.pointer or r.hidden or !contains(r.clip orelse continue, x, y)) continue;
            return if (r.disabled) null else i;
        }
        return null;
    }

    /// Pick a pointer target or the deepest decoration under the cursor.
    /// This is an inspection query, never a substitute for event routing.
    pub fn pick(self: *const Sink, x: usize, y: usize) ?usize {
        if (self.hit(x, y)) |i| return i;
        const items = self.records();
        var i = items.len;
        while (i != 0) {
            i -= 1;
            const r = &items[i];
            if (!r.blocked and !r.offscreen and contains(r.outer, x, y)) return i;
        }
        return null;
    }

    pub fn parent(self: *const Sink, i: usize) ?usize {
        const items = self.records();
        return if (i < items.len) items[i].parent else null;
    }

    pub fn firstChild(self: *const Sink, i: usize) ?usize {
        const items = self.records();
        return if (i < items.len and i + 1 < items.len and items[i + 1].parent == i) i + 1 else null;
    }

    pub fn nextSibling(self: *const Sink, i: usize) ?usize {
        const items = self.records();
        if (i >= items.len) return null;
        for (items[i + 1 ..], i + 1..) |r, j| {
            if (r.depth <= items[i].depth) return if (r.parent == items[i].parent) j else null;
        }
        return null;
    }

    /// Internal view writer. A second measurement reuses the generation.
    pub fn reset(self: *Sink, new_frame: bool) void {
        const generation = self.stats.generation +% @as(usize, @intFromBool(new_frame));
        self.stats = .{ .generation = generation };
        self.next_track = null;
        self.next_spec = null;
        self.uncertain_hits = false;
    }

    /// Add a record from an immediate-mode painter after reset(true).
    /// Supply children directly after their parent, in paint order.
    /// The optional ID must be a static name, never a file or a field value.
    pub fn note(self: *Sink, kind: Kind, comptime id: ?[]const u8, outer: core.Rect, facts: Note) ?usize {
        const index = self.stats.seen;
        if (facts.pointer or facts.focusable) self.stats.controls += 1;
        const depth = if (facts.parent) |p| blk: {
            if (p >= self.records().len) return self.omit();
            const d = self.storage[p].depth;
            if (d + 1 >= self.ancestors.len or self.ancestors[d] != p or self.records()[self.records().len - 1].depth < d)
                return self.omit();
            break :blk d + 1;
        } else 0;
        // Keep an unbroken prefix. A child cannot refer to a parent that
        // failed to fit and a partial frame must never invent a hit.
        if (self.stats.omitted != 0 or index >= self.storage.len) return self.omit();
        const r = self.append(.{
            .kind = kind,
            .id = id,
            .depth = depth,
            .scope = 0,
            .outer = outer,
            .content = outer.intersect(facts.content orelse outer),
            .clip = outer,
            .part = facts.part,
            .text_cells = facts.text_cells,
            .focused = facts.focused,
            .disabled = facts.disabled,
            .focusable = facts.focusable,
            .pointer = facts.pointer,
            .reason = facts.reason,
        }).?;
        if (r.reason == null and (r.text_cells orelse 0) > r.content.w) r.reason = .text;
        r.clipped = r.reason != null;
        if (r.clipped) self.stats.clipped += 1;
        if (r.disabled) self.stats.disabled += 1;
        return index;
    }

    fn omit(self: *Sink) ?usize {
        self.stats.seen += 1;
        self.stats.omitted += 1;
        self.uncertain_hits = true;
        return null;
    }

    pub fn append(self: *Sink, item: Record) ?*Record {
        const index = self.stats.seen;
        self.stats.seen += 1;
        if (index >= self.storage.len) {
            self.stats.omitted += 1;
            return null;
        }
        const r = &self.storage[index];
        r.* = item;
        self.ancestors[r.depth] = index;
        if (r.depth != 0) r.parent = self.ancestors[r.depth - 1];
        r.track = self.next_track;
        r.spec = self.next_spec;
        self.next_track = null;
        self.next_spec = null;
        if (r.offscreen) {
            r.outer = .{};
            r.content = .{};
            r.hidden = true;
            self.stats.offscreen += 1;
            return r;
        }
        // An empty intersection to the left or above outer can have its
        // origin before the allocation. It has no meaningful sample.
        r.sample_x = r.content.x -| r.outer.x;
        r.sample_y = r.content.y -| r.outer.y;
        if (r.parent) |p| {
            const axis = self.storage[p].axis;
            const cells = if (axis == .horizontal) r.outer.w else r.outer.h;
            if (r.spec) |spec| {
                if (cells < @max(1, spec.min)) r.reason = .track;
            } else if (r.track) |track| {
                if (axis != null and track == .fixed and cells < track.fixed) r.reason = .track;
            }
        }
        r.hidden = r.content.w == 0 or r.content.h == 0;
        if (r.hidden and r.reason == null) {
            r.reason = if (r.outer.w == 0 or r.outer.h == 0)
                .empty
            else if (r.kind == .panel and (r.outer.w <= 2 or r.outer.h <= 2))
                .border
            else
                .padding;
        }
        return r;
    }

    /// Match registered controls in declaration order after the paint pass
    /// has finished resolving focus and testing caption occlusion.
    pub fn finish(self: *Sink, c: core.Canvas, s: *const scene.Scene, controls: anytype, captured: ?scene.Id, pressed: ?scene.Id) void {
        var n: usize = 0;
        for (self.storage[0..self.records().len]) |*r| {
            if (r.id != null) {
                const region = &s.regions[n];
                n += 1;
                const ctrl = &controls[@intCast(region.id)];
                r.focused = c.grid.window_focused and s.focused_id == region.id;
                r.captured = captured == region.id;
                r.pressed = c.grid.window_focused and pressed == region.id;
                r.focusable = region.focusable;
                r.pointer = region.pointer;
                r.hidden = r.hidden or region.hidden;
                r.disabled = region.disabled;
                r.caption_visible = ctrl.caption_visible;
                if (ctrl.kind == .multi_picker) r.kind = .multi_picker;
                if (r.selection) |item| {
                    if (r.kind == .list and r.part != null)
                        r.part = if (r.focused and item.label_width == item.slot.w) .marker else .body;
                }
                if (!r.hidden) r.clip = region.clip;
                if (!r.offscreen and r.reason == null) {
                    if (region.clipped) r.reason = .empty else if (region.hidden or !r.caption_visible) r.reason = .covered;
                }
            }
            if (r.disabled) self.stats.disabled += 1;
            if (r.reason != null and !r.offscreen) {
                r.clipped = true;
                self.stats.clipped += 1;
            }
            if (r.blocked or r.hidden or r.sample_x >= r.outer.w or r.sample_y >= r.outer.h) continue;
            r.style = c.get(r.outer.x - c.ox + r.sample_x, r.outer.y - c.oy + r.sample_y).style;
        }
        self.stats.controls = s.len;
        self.uncertain_hits = n < s.len and s.may_overlap;
    }
};

test {
    _ = @import("inspection_test.zig");
    _ = Viewer;
}

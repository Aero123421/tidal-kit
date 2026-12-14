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

pub const ClipReason = enum { empty, track, padding, border, caption, text, covered };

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
        r.sample_x = r.content.x - r.outer.x;
        r.sample_y = r.content.y - r.outer.y;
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
                r.focused = s.focused_id == region.id;
                r.captured = captured == region.id;
                r.pressed = pressed == region.id;
                r.focusable = region.focusable;
                r.pointer = region.pointer;
                r.hidden = r.hidden or region.hidden;
                r.disabled = region.disabled;
                r.caption_visible = ctrl.caption_visible;
                if (ctrl.kind == .multi_picker) r.kind = .multi_picker;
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
}

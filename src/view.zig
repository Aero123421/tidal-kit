//! Compose a borrowed tree for one draw. UI retains only control IDs, geometry
//! and input metadata. State lives on the model passed to draw and handle.
const std = @import("std");
const core = @import("core.zig");
const hints = @import("hints.zig");
const PreparedBar = @import("hint_controller.zig").Prepared;
const widgets = @import("widgets.zig");
const design = @import("design.zig");
const System = design.System;
const inspection = @import("inspection.zig");
const areaOf = @import("data.zig").area;
const unicode = @import("unicode.zig");
const scene = @import("scene.zig");
const layout = @import("layout.zig");
const forms = @import("scroll_form.zig");
pub const Scroll = forms.Scroll;
pub const ScrollOptions = forms.Options;
const input = @import("input.zig");
const TextArea = @import("textarea.zig");
const Picker = @import("picker.zig").Picker;
const MultiPicker = @import("multi_picker.zig");
const Slider = @import("slider.zig");
pub const Field = @import("field.zig");
const FormRow = @import("form.zig").Row;
const Action = @import("app.zig").Action;
const Canvas = core.Canvas;
const Theme = widgets.Theme;
const Text = []const u8;

pub const Box = struct {
    /// Preferred uniform gutter. Shrinks before clipping fixed tracks.
    gap: usize = 0,
    /// A row becomes a column below this many available columns.
    stack_below: usize = 0,
    /// One bounded track per child, in declaration order. Supersedes
    /// per-child sizing on this axis. A row that stacks uses the
    /// children's ordinary height settings. Borrowed only for this draw.
    tracks: ?[]const layout.TrackSpec = null,
};

pub const FlowOptions = struct {
    gap: usize = 1,
    /// Preferred space between lines. Shrinks before clipping rows.
    row_gap: usize = 0,
    /// Position each line independently.
    alignment: widgets.Align = .left,
};

pub const max_depth = forms.max_depth;
pub const max_children = 64;
pub const max_nodes = 1024;
pub const max_dialogs = 16;
pub const DrawError = error{ TooDeep, TooManyChildren, TooManyNodes, InvalidControl, MissingState, DuplicateId, DuplicateShortcut, NestedScroll };

const Kind = enum {
    button,
    checkbox,
    field,
    text_area,
    picker,
    multi_picker,
    slider,
    list,
    tabs,
    custom,
    hint,

    fn isPicker(kind: Kind) bool {
        return kind == .picker or kind == .multi_picker;
    }
};
// Compact indices into this draw only. No borrowed nodes or Scroll pointers
// survive draw. Column 0 denotes an ordinary control.
const Slot = struct { column: u16 = 0, child: u8 = 0, offscreen: bool = false };
const Control = struct {
    slot: Slot = .{},
    kind: Kind,
    axis: layout.Axis = .horizontal,
    release: bool = false,
    caption_visible: bool = true,
    label_hash: u64 = 0,
    shortcut: ?u21 = null,
    count: usize = 0,
    first: usize = 0,
    visible: usize = 0,
    readable_first: usize = 0,
    readable_end: usize = 0,
};

/// Keep equal hit targets. Once two neighbours are visible, add another
/// only when all captions can keep a blank cell between them. A wider strip
/// should never turn "Account US" and "Account UK" into two "Account…" tabs.
///
/// For a fixed cursor and scroll offset, each larger fitted window adds
/// exactly one label on its left or right. Measure only that new label.
/// Stop at the first overflow, even for an arbitrarily long borrowed string.
fn tabPage(labels: []const Text, selection: widgets.Selection, columns: usize) usize {
    const limit = @min(labels.len, @max(1, columns / 8));
    if (limit <= 2) return limit;
    var first = labels.len;
    var widest: usize = 0;
    for (1..limit + 1) |count| {
        const width = columns / @max(3, count);
        if (widest >= width) return count - 1;
        var probe = selection;
        probe.fit(labels.len, count);
        const added = if (probe.first < first) probe.first else probe.first + count - 1;
        const label = labels[added];
        const span = unicode.fitPrefix(label, width - 1, false);
        if (span.bytes < label.len) return @max(2, count - 1);
        widest = @max(widest, span.cells);
        first = probe.first;
    }
    return limit;
}

const Appearance = struct {
    theme: Theme,
    system: ?*const System = null,

    fn surface(self: Appearance) core.Style {
        return if (self.system) |sys| sys.style(.body, .{}) else self.theme.normal();
    }
};

const listStyles = @import("picker.zig").listStyles;

const Custom = struct {
    ctx: *anyopaque,
    paint: *const fn (*anyopaque, Canvas, Theme, bool) void,
};

/// One slot per tag, independently of the enum's integer representation.
/// Pass a pointer to the same state struct to draw and handle. A stateful
/// control reads the field named by its ID. Buttons need no state.
pub fn UI(comptime Id: type) type {
    // Explicit tag values may have holes and need not be sorted.
    const Index = struct {
        const tags = std.enums.values(Id);
        const count = tags.len;
        fn indexOf(id: Id) usize {
            return std.mem.indexOfScalar(Id, tags, id).?;
        }
        fn keyForIndex(index: usize) Id {
            return tags[index];
        }
    };
    if (!@typeInfo(Id).@"enum".is_exhaustive or Index.count == 0) @compileError("UI expects a non-empty exhaustive enum");
    return struct {
        const Self = @This();
        theme: Theme = .{},
        /// Optional caller-owned design system. Keep it valid during draws.
        /// Its theme supersedes theme above. Gap and padding remain explicit
        /// so changing styles never moves a control or its pointer target.
        system: ?*const System = null,
        /// Opt in to frame metadata. Borrow a stable sink until detached.
        inspector: ?*inspection.Sink = null,

        last_error: ?DrawError = null,
        regions: [Index.count]scene.Region = undefined,
        controls: [Index.count]Control = undefined,
        len: usize = 0,
        scopes: [max_dialogs]scene.Scope = undefined,
        depth: usize = 0,
        focus_id: ?scene.Id = null,
        input_epoch: usize = 0,
        // Only continuous changes made by handle() can precede a split
        // opener in the same read. Programmatic or layout changes break it.
        routed: ?struct { from: u64, to: u64 } = null,
        suspended_id: ?scene.Id = null,
        captured_id: ?scene.Id = null,
        press: scene.Press = .{},
        // Only remember a successful hit. Coordinates are bounded by Grid.max_axis.
        hint_hover: ?struct { id: Id, x: u16, y: u16 } = null,
        window_focused: bool = true,
        sliding: ?Id = null,
        dialog_frame: ?core.Rect = null,
        dismiss_outside: bool = false,
        guard_release: bool = false,
        drag_state: ?struct { thumb_offset: ?usize = null, bounds: core.Rect } = null,
        paste_owner: ?struct { id: Id, kind: Kind, lost: bool = false } = null,

        fn appearance(self: *const Self) Appearance {
            return .{ .theme = if (self.system) |sys| sys.theme else self.theme, .system = self.system };
        }

        pub const Result = struct {
            action: Action = .ignore,
            target: ?Id = null,
            activated: ?Id = null,
            changed: ?Id = null,
            /// Preview and cancellation repaint without committing a value.
            /// A committed slider change also sets changed.
            adjustment: ?Slider.Result = null,
            rejected: ?Id = null,
            cancelled: bool = false,
            /// Borrow-free event and coordinates for custom controls.
            routed: ?scene.Routed = null,

            pub fn route(self: Result, id: Id) ?scene.Routed {
                return if (self.target == id) self.routed else null;
            }
        };

        pub const Dialog = struct {
            /// A stable, nonzero identity for this dialog instance. Use
            /// distinct IDs along an open path. Independent of control IDs.
            scope_id: scene.Id = 1,
            title: Text = "",
            width: usize = 44,
            height: usize = 9,
            dim: f32 = 0.6,
            body: Node,
            /// Resolve against the current layout, including during resize.
            /// An unavailable anchor hides the panel but keeps the scope.
            anchor: ?union(enum) {
                control: Id,
                area: core.Rect,
                point: layout.Point,
            } = null,
            placement: scene.Placement = .{},
            border: bool = true,
            /// Report cancelled on a left press outside the entire frame.
            dismiss_outside: bool = false,

            fn options(self: Dialog, theme: Theme, anchor: ?core.Rect) scene.ModalOptions {
                return .{
                    .theme = theme,
                    .width = self.width,
                    .height = self.height,
                    .dim = self.dim,
                    .anchor = anchor,
                    .placement = self.placement,
                    .border = self.border,
                };
            }
        };

        pub const HintAction = hints.Action(Id);

        const HintBar = struct {
            options: *const hints.BarOptions,
            actions: []const HintAction,

            // Keep item and placement buffers out of recursive sizing and walk.
            noinline fn frame(spec: HintBar, c: Canvas) DrawError!core.Rect {
                var plan: PreparedBar = undefined;
                try spec.prepare(&plan, c, spec.options.palette(), false);
                return plan.layout.frame;
            }

            fn prepare(spec: HintBar, plan: *PreparedBar, c: Canvas, theme: Theme, inactive: bool) DrawError!void {
                var options = spec.options.*;
                if (options.theme == null) options.theme = theme;
                return plan.initInto(c.w, c.h, spec.actions, options, inactive) catch |err| switch (err) {
                    error.TooManyHints => error.TooManyChildren,
                    else => error.InvalidControl,
                };
            }
        };

        pub const Node = struct {
            content: union(enum) {
                group: struct { axis: layout.Axis, options: Box, children: []const Node, title: ?Text = null },
                flow: Flow,
                form_row: struct { row: FormRow, control: *const Node },
                scroll_column: struct { column: forms.Column, children: []const Node },
                label: Text,
                paragraph: Text,
                progress: f32,
                sparkline: []const f32,
                spacer,
                hint_bar: HintBar,
                button: Text,
                checkbox: Text,
                field: Text,
                text_area,
                list: []const Text,
                tabs: []const Text,
                picker,
                slider: layout.Axis,
                custom: Custom,
            },
            id: ?Id = null,
            tone: enum { normal, accent, muted } = .normal,
            alignment: widgets.Align = .left,
            size: ?layout.Track = null,
            horizontal: ?layout.Track = null,
            vertical: ?layout.Track = null,
            intrinsic: bool = false,
            palette: ?Theme = null,
            system: ?*const System = null,
            part: ?design.Part = null,
            pad_x: usize = 0,
            pad_y: usize = 0,
            inactive: bool = false,
            release: bool = false,
            pointer_only: bool = false,
            key: ?u21 = null,

            pub fn fixed(node: Node, n: usize) Node {
                var out = node;
                out.size = .{ .fixed = n };
                return out;
            }
            pub fn flex(node: Node, weight: u16) Node {
                var out = node;
                out.size = .{ .flex = weight };
                return out;
            }
            pub fn percent(node: Node, n: u8) Node {
                var out = node;
                out.size = .{ .percent = n };
                return out;
            }
            /// Override the track only when the parent arranges children horizontally.
            pub fn width(node: Node, value: layout.Track) Node {
                var out = node;
                out.horizontal = value;
                return out;
            }
            /// Override the track in a column or after a responsive row stacks.
            pub fn height(node: Node, value: layout.Track) Node {
                var out = node;
                out.vertical = value;
                return out;
            }
            /// Fit labels, buttons and checkboxes including padding. In a
            /// column, reserve the wrapped height of a paragraph or the
            /// current height of a row, column or panel. Fit nested groups
            /// individually. Explicit tracks take precedence.
            pub fn fit(node: Node) Node {
                var out = node;
                out.intrinsic = true;
                return out;
            }
            pub fn padding(node: Node, x: usize, y: usize) Node {
                var out = node;
                out.pad_x = x;
                out.pad_y = y;
                return out;
            }
            pub fn accent(node: Node) Node {
                var out = node;
                out.part = null;
                out.tone = .accent;
                return out;
            }
            pub fn muted(node: Node) Node {
                var out = node;
                out.part = null;
                out.tone = .muted;
                return out;
            }
            pub fn alignText(node: Node, alignment: widgets.Align) Node {
                var out = node;
                out.alignment = alignment;
                return out;
            }
            /// Use an inherited system part for text or a paragraph. With
            /// no system, retain the ordinary normal, muted or accent tone.
            pub fn semantic(node: Node, part: design.Part) Node {
                var out = node;
                out.part = part;
                return out;
            }
            /// Borrow a system for this subtree through draw. The last
            /// withSystem or themed modifier wins. Siblings are unaffected.
            pub fn withSystem(node: Node, system: *const System) Node {
                var out = node;
                out.palette = null;
                out.system = system;
                return out;
            }
            /// Use the original widget styles for this subtree.
            pub fn themed(node: Node, palette: Theme) Node {
                var out = node;
                out.system = null;
                out.palette = palette;
                return out;
            }
            pub fn disabled(node: Node, value: bool) Node {
                var out = node;
                out.inactive = value;
                return out;
            }
            /// On a button or checkbox require a left release over the
            /// original control. Drag away to cancel. Keyboard use is unchanged.
            pub fn onRelease(node: Node) Node {
                var out = node;
                out.release = true;
                return out;
            }
            /// Click a button or checkbox without moving keyboard focus.
            /// Pair with a shortcut or an application key for keyboard access.
            pub fn pointerOnly(node: Node) Node {
                var out = node;
                out.pointer_only = true;
                return out;
            }
            /// Alt + scalar activates a button/checkbox, focuses other controls.
            pub fn shortcut(node: Node, cp: u21) Node {
                var out = node;
                out.key = cp;
                return out;
            }

            // Called only after validation, once when the focused control
            // is offscreen. Find its route and reuse matching window starts.
            fn findPath(node: *const Node, target: Id, path: *forms.Path, level: usize) bool {
                const children = switch (node.content) {
                    .group => |box| box.children,
                    .form_row => |entry| return entry.control.findPath(target, path, level + 1),
                    .flow => |box| box.children,
                    .scroll_column => |box| box.children,
                    .label, .paragraph, .progress, .sparkline, .spacer => return false,
                    else => return node.id == target,
                };
                for (children, 0..) |*child, i| {
                    if (!child.findPath(target, path, level + 1)) continue;
                    path[level].child = @intCast(i);
                    if (node.content == .scroll_column) {
                        const old = node.content.scroll_column.column.state.nested;
                        for (path[level..], old[level..]) |*step, saved| {
                            step.first = saved.first;
                            if (step.child != saved.child) break;
                        }
                    }
                    return true;
                }
                return false;
            }

            fn groupAxis(node: *const Node, width_cells: usize) layout.Axis {
                const group = node.content.group;
                return if (width_cells < group.options.stack_below) .vertical else group.axis;
            }

            fn arranged(node: *const Node, c: Canvas, specs: []const layout.TrackSpec) DrawError!layout.Arrangement {
                const group = node.content.group;
                if (specs.len != group.children.len) return error.InvalidControl;
                return layout.arrange(c.bounds(), group.axis, group.options.gap, specs) catch error.InvalidControl;
            }

            // Fitting and painting must agree on widths at every breakpoint.
            fn placeGroup(node: *const Node, c: Canvas, sizes: []layout.Track, views: []Canvas, sizing: *Sizing) DrawError!void {
                const axis = node.groupAxis(c.w);
                const group = node.content.group;
                if (group.options.tracks) |specs| {
                    // Validate even on the stacked side of a breakpoint.
                    const plan = try node.arranged(c, specs);
                    if (axis == group.axis) {
                        for (plan.items(), sizes, views) |rect, *size, *view| {
                            size.* = .{ .fixed = if (axis == .horizontal) rect.w else rect.h };
                            view.* = c.view(rect);
                        }
                        return;
                    }
                }
                for (group.children, sizes) |*child, *size_spec| size_spec.* = try child.track(axis, c, false, sizing);
                const gap = layout.compactGap(if (axis == .horizontal) c.w else c.h, group.options.gap, sizes);
                _ = layout.splitInto(c, axis, gap, sizes, views) catch unreachable;
            }

            fn track(node: *const Node, axis: layout.Axis, parent: Canvas, auto_fit: bool, sizing: *Sizing) DrawError!layout.Track {
                if (if (axis == .horizontal) node.horizontal else node.vertical) |value| return value;
                if (node.size) |size| return size;
                if (node.content == .slider and node.content.slider != axis)
                    return .{ .fixed = 1 +| (if (axis == .horizontal) node.pad_x else node.pad_y) *| 2 };
                if (auto_fit or node.intrinsic) {
                    const x = node.pad_x *| 2;
                    const y = node.pad_y *| 2;
                    switch (node.content) {
                        .hint_bar => |spec| {
                            const frame = try spec.frame(parent.view(parent.bounds().inset(node.pad_x, node.pad_y)));
                            return .{ .fixed = if (axis == .vertical) y +| frame.h else x +| frame.w };
                        },
                        .label, .button, .checkbox => |label| {
                            if (axis == .vertical) return .{ .fixed = y +| 1 };
                            const extra: usize = switch (node.content) {
                                .checkbox => if (label.len == 0) 3 else 4,
                                .button => 2,
                                else => 0,
                            };
                            // Measure at most one viewport of a long label.
                            var n = x +| extra;
                            var tail = label;
                            while (n < parent.w) {
                                const glyph = unicode.next(tail) orelse break;
                                n += glyph.width;
                                tail = tail[glyph.len..];
                            }
                            return .{ .fixed = n };
                        },
                        .paragraph, .flow, .group => if (axis == .vertical)
                            return .{ .fixed = try sizing.height(node, parent) },
                        else => {},
                    }
                }
                if (axis == .vertical) switch (node.content) {
                    .form_row, .hint_bar => return .{ .fixed = try sizing.height(node, parent) },
                    .label, .button, .checkbox, .field, .progress, .sparkline, .tabs => return .{ .fixed = 1 },
                    else => {},
                };
                return .{ .flex = 1 };
            }
        };

        // A fit request can look ahead through nested groups before walk
        // validates them. Share one budget across each container's children,
        // including sibling subtrees that alias the same borrowed storage.
        const Sizing = struct {
            depth: usize,
            remaining: usize = max_nodes,

            // Cross-axis height of a side-by-side item. Its main-axis size
            // has already been spent on width, never reuse it as a height.
            fn height(self: *Sizing, node: *const Node, c: Canvas) DrawError!usize {
                const y = node.pad_y *| 2;
                if (node.content == .form_row)
                    return y +| node.content.form_row.row.height(c.w -| node.pad_x *| 2);
                if (node.content == .hint_bar)
                    return y +| (try node.content.hint_bar.frame(c.view(c.bounds().inset(node.pad_x, node.pad_y)))).h;
                if (node.content == .paragraph)
                    return y +| widgets.paragraphHeight(node.content.paragraph, c.w -| node.pad_x *| 2, c.h -| y);
                if (!node.intrinsic or (node.content != .group and node.content != .flow)) return y +| 1;

                const is_flow = node.content == .flow;
                const count = if (is_flow) node.content.flow.children.len else node.content.group.children.len;
                if (self.depth >= max_depth) return error.TooDeep;
                if (count > max_children) return error.TooManyChildren;
                if (count > self.remaining) return error.TooManyNodes;
                self.remaining -= count;
                self.depth += 1;
                defer self.depth -= 1;

                const border: usize = @intFromBool(!is_flow and node.content.group.title != null);
                const inner = c.view(c.bounds().inset(node.pad_x +| border, node.pad_y +| border));
                const rows = if (is_flow) (try node.content.flow.place(inner, null, self, null)).height else try self.groupHeight(node, inner);
                return @min(c.h, y +| (2 * border) +| rows);
            }

            fn groupHeight(self: *Sizing, node: *const Node, c: Canvas) DrawError!usize {
                const group = node.content.group;
                const children = group.children;
                const gap = group.options.gap;
                if (group.axis == .vertical) if (group.options.tracks) |specs| {
                    const plan = try node.arranged(c, specs);
                    var rows = plan.gap * (plan.shown -| 1);
                    for (plan.items(), specs) |r, spec| {
                        if (r.h != 0) rows += @max(1, spec.min);
                    }
                    return rows;
                };
                if (node.groupAxis(c.w) == .vertical) {
                    var rows = gap *| (children.len -| 1);
                    for (children) |*child| {
                        const track = try child.track(.vertical, c, false, self);
                        // As in compactGap, reserve one row per positive
                        // relative track. Actual shares still use splitInto.
                        rows +|= switch (track) {
                            .fixed => |n| n,
                            .percent => |p| @intFromBool(p != 0),
                            .flex => |weight| @intFromBool(weight != 0),
                        };
                    }
                    return rows;
                }

                // A child's stack threshold or wrapping width depends on the
                // real horizontal split, including gutters and rounding.
                var tracks: [max_children]layout.Track = undefined;
                var areas: [max_children]Canvas = undefined;
                const views = areas[0..children.len];
                try node.placeGroup(c, tracks[0..children.len], views, self);
                var rows: usize = 0;
                for (children, views) |*child, area| {
                    if (area.w != 0) rows = @max(rows, try self.height(child, area));
                }
                return rows;
            }
        };

        const Flow = struct {
            options: FlowOptions,
            children: []const Node,

            const Placement = struct { height: usize, items: forms.Range = .{} };

            // The parent column measures with no output. A scrolling form
            // needs the remaining lines too, for keyboard-only controls.
            fn place(spec: Flow, c: Canvas, output: ?[]Canvas, sizing: *Sizing, request: ?forms.Request) DrawError!Placement {
                if (output) |areas| @memset(areas, c.view(.{}));
                if (c.w == 0 or c.h == 0 or spec.children.len > max_children)
                    return .{ .height = 0, .items = .{ .end = spec.children.len } };
                var starts: [max_children + 1]u8 = undefined;
                var heights: [max_children]usize = undefined;
                starts[0] = 0;
                heights[0] = 0;
                var wrap = layout.Wrap{ .c = c, .gap_x = spec.options.gap };
                var breaks: usize = 0;
                for (spec.children, 0..) |*child, i| {
                    const w = switch (try child.track(.horizontal, c, true, sizing)) {
                        .fixed => |n| @min(c.w, n),
                        .percent => |p| if (p == 0) 0 else @max(1, c.w * @min(p, 100) / 100),
                        .flex => |weight| if (weight == 0) 0 else c.w,
                    };
                    if (w == 0) continue;
                    const h = if (child.vertical) |height| switch (height) {
                        .fixed => |n| @min(c.h, n),
                        else => continue, // Rejected during validation.
                    } else @min(c.h, try sizing.height(child, c.view(.{ .w = w, .h = c.h })));
                    if (h == 0) continue;
                    const top = wrap.y;
                    const area = wrap.next(w, h);
                    if (wrap.y >= c.h and request == null) break;
                    if (wrap.y != top) {
                        breaks += 1;
                        starts[breaks] = @intCast(i);
                    }
                    heights[breaks] = wrap.row_h;
                    if (output) |areas| {
                        areas[i] = area;
                        if (request != null) {
                            areas[i].oy = c.oy;
                            areas[i].h = h;
                        }
                    }
                }
                const rows = @min(c.h, wrap.y + wrap.row_h);
                const gap = if (breaks == 0) 0 else @min(spec.options.row_gap, (c.h - rows) / breaks);
                const height = rows + gap * breaks;
                const areas = output orelse return .{ .height = height };
                const count = breaks + 1;
                starts[count] = @intCast(areas.len);
                var lines = forms.Range{ .end = count };
                if (request) |req| {
                    // Bookmarks use child indices so rewrapping can move
                    // both the previous start and the target to new lines.
                    var start: usize = 0;
                    var reveal: ?usize = null;
                    for (starts[0..count], 0..) |index, line| {
                        if (index <= req.first) start = line;
                        if (req.reveal) |item| {
                            if (index <= item) reveal = line;
                        }
                    }
                    lines = forms.window(heights[0..count], c.h, start, reveal);
                }
                var y = c.oy;
                for (lines.first..lines.end) |line| {
                    const items = areas[starts[line]..starts[line + 1]];
                    var end = items.len;
                    while (end != 0 and items[end - 1].w == 0) end -= 1;
                    if (end == 0) continue;
                    const last = items[end - 1];
                    const spare = c.ox + c.w - last.ox - last.w;
                    const dx = switch (spec.options.alignment) {
                        .left => 0,
                        .center => spare / 2,
                        .right => spare,
                    };
                    for (items) |*item| {
                        if (item.w == 0) continue;
                        item.ox += dx;
                        item.oy = y;
                    }
                    y += heights[line] + gap;
                }
                return .{ .height = height, .items = .{ .first = starts[lines.first], .end = starts[lines.end] } };
            }
        };

        pub fn column(options: Box, children: []const Node) Node {
            return .{ .content = .{ .group = .{ .axis = .vertical, .options = options, .children = children } } };
        }
        /// A vertical form that reveals keyboard focus one whole child at a
        /// time. Keep a separate Scroll per column. Direct children may be
        /// groups. An overflowing column, stacked row or flow inside the
        /// window follows focus by whole children or wrapped lines. Keep
        /// enough room inside panel borders and padding. A scrolling
        /// column cannot contain another scrolling column.
        pub fn scrollColumn(state: *Scroll, options: ScrollOptions, children: []const Node) Node {
            return .{ .content = .{ .scroll_column = .{
                .column = .{ .state = state, .options = options },
                .children = children,
            } } };
        }
        pub fn row(options: Box, children: []const Node) Node {
            return .{ .content = .{ .group = .{ .axis = .horizontal, .options = options, .children = children } } };
        }
        /// Pack controls left to right, wrapping whole items onto new lines.
        /// Fits labels, buttons and checkboxes by default. In a column this
        /// reserves the packed height. Multiline groups may use fit() or fixed heights.
        pub fn flow(options: FlowOptions, children: []const Node) Node {
            return .{ .content = .{ .flow = .{ .options = options, .children = children } }, .intrinsic = true };
        }
        pub fn panel(title: Text, children: []const Node) Node {
            var node = column(.{}, children);
            node.content.group.title = title;
            return node;
        }
        pub fn text(label: Text) Node {
            return .{ .content = .{ .label = label } };
        }
        pub fn paragraph(label: Text) Node {
            return .{ .content = .{ .paragraph = label } };
        }
        pub fn progress(value: f32) Node {
            return .{ .content = .{ .progress = value } };
        }
        pub fn sparkline(values: []const f32) Node {
            return .{ .content = .{ .sparkline = values } };
        }
        pub fn spacer() Node {
            return .{ .content = .spacer };
        }
        /// Borrow options and actions for one draw. Each ID registers a
        /// pointer-only release target. Key captions never bind shortcuts.
        pub fn hintBar(options: *const hints.BarOptions, actions: []const HintAction) Node {
            return .{ .content = .{ .hint_bar = .{ .options = options, .actions = actions } } };
        }

        pub fn button(id: Id, label: Text) Node {
            return .{ .id = id, .content = .{ .button = label } };
        }
        pub fn checkbox(id: Id, label: Text) Node {
            return .{ .id = id, .content = .{ .checkbox = label } };
        }
        /// Label and supporting text around a single-row control. The
        /// original child owns keyboard focus, hit testing and the caret.
        /// Keep the child alive through draw, as with a row's children.
        pub fn formRow(row_spec: FormRow, control: *const Node) Node {
            return .{ .content = .{ .form_row = .{ .row = row_spec, .control = control } } };
        }
        pub fn field(id: Id, placeholder: Text) Node {
            return .{ .id = id, .content = .{ .field = placeholder } };
        }
        /// Multiline editor. Enter inserts a newline and Tab moves focus.
        pub fn textArea(id: Id) Node {
            return .{ .id = id, .content = .text_area };
        }
        pub fn list(id: Id, labels: []const Text) Node {
            return .{ .id = id, .content = .{ .list = labels } };
        }
        pub fn tabs(id: Id, labels: []const Text) Node {
            return .{ .id = id, .content = .{ .tabs = labels } };
        }
        /// Bind a Picker or MultiPicker. In a form, Tab traverses controls.
        /// F2 toggles a check. Read checked() on activation.
        pub fn picker(id: Id) Node {
            return .{ .id = id, .content = .picker };
        }
        /// Horizontal rails rise to the right. Vertical rails rise upward.
        pub fn slider(id: Id, axis: layout.Axis) Node {
            return .{ .id = id, .content = .{ .slider = axis } };
        }
        /// Paint immediately with fn(ctx, Canvas, Theme, focused: bool) void.
        /// A null ID makes the node decorative. The context never escapes draw.
        pub fn custom(id: ?Id, ctx: anytype, comptime callback: anytype) Node {
            const Adapter = struct {
                fn call(ptr: *anyopaque, c: Canvas, t: Theme, active: bool) void {
                    const typed: @TypeOf(ctx) = @ptrCast(@alignCast(ptr));
                    callback(typed, c, t, active);
                }
            };
            return .{ .id = id, .content = .{ .custom = .{ .ctx = @constCast(ctx), .paint = Adapter.call } } };
        }

        fn router(self: *Self) scene.Scene {
            return .{
                .regions = &self.regions,
                .scopes = &self.scopes,
                .len = self.len,
                .depth = self.depth,
                .focused_id = self.focus_id,
                .suspended_id = self.suspended_id,
                .captured_id = self.captured_id,
            };
        }

        fn ownerStamp(self: *const Self) u64 {
            const kind = if (self.focus_id) |id| @intFromEnum(self.controls[@intCast(id)].kind) else 0;
            const owner = [_]u64{ @intFromPtr(self), self.input_epoch, self.depth, self.focus_id orelse Index.count, kind };
            return std.hash.Wyhash.hash(0, std.mem.asBytes(&owner));
        }

        fn saveRoute(self: *Self, s: *const scene.Scene, ev: input.Event) void {
            if ((ev != .key and ev != .mouse) or self.focus_id == s.focused_id) return self.save(s);
            const before = self.ownerStamp();
            var from = before;
            if (self.routed) |last| {
                if (last.to == before) from = last.from;
            }
            self.save(s);
            self.routed = .{ .from = from, .to = self.ownerStamp() };
        }

        fn save(self: *Self, s: *const scene.Scene) void {
            self.len = s.len;
            if (self.focus_id != s.focused_id or self.depth != s.depth) self.input_epoch +%= 1;
            self.depth = s.depth;
            self.focus_id = s.focused_id;
            self.suspended_id = s.suspended_id;
            self.captured_id = s.captured_id;
            // The router is rebuilt for every event. Keep guarding the
            // tail across draws even if the captured control disappears.
            if (s.captured_id != null) self.guard_release = true;
            if (s.captured_id) |id| {
                if (id != s.focused_id and (self.drag_state != null or self.controls[@intCast(id)].kind == .text_area or self.controls[@intCast(id)].kind == .slider))
                    self.captured_id = null;
            }
            if (self.captured_id == null) self.drag_state = null;
            self.press.sync(s);
            if (self.captured_id) |id| {
                if (self.controls[@intCast(id)].release and self.press.hold == null) self.captured_id = null;
            }
            if (self.paste_owner) |*owner| {
                if (!self.window_focused or self.focused() != owner.id or self.controls[Index.indexOf(owner.id)].kind != owner.kind)
                    owner.lost = true;
            }
        }

        /// Call when a structural or data change invalidates painted targets.
        /// Blocks control events until the next draw, retaining the preferred
        /// focus ID. Return its action from the app's event or tick handler.
        pub fn invalidate(self: *Self) Action {
            if (self.inspector) |sink| sink.reset(false);
            self.input_epoch +%= 1;
            self.len = 0;
            self.hint_hover = null;
            self.dialog_frame = null;
            self.dismiss_outside = false;
            self.captured_id = null;
            self.drag_state = null;
            self.press = .{};
            if (self.paste_owner) |*owner| owner.lost = true;
            return .redraw;
        }

        pub fn focused(self: *const Self) ?Id {
            if (self.len == 0) return null;
            return Index.keyForIndex(@intCast(self.focus_id orelse return null));
        }

        /// Owner of a live left-button drag. A custom control can compare
        /// this ID with its preview after focus, layout or input changes.
        pub fn captured(self: *const Self) ?Id {
            return Index.keyForIndex(@intCast(self.captured_id orelse return null));
        }

        /// An onRelease control is held and the pointer is still over it.
        pub fn pressed(self: *const Self) ?Id {
            return Index.keyForIndex(@intCast(self.press.pressed() orelse return null));
        }

        /// Absolute, clipped hit rectangle from the last draw. Absent,
        /// disabled, zero-sized and modal-blocked controls return null.
        /// Invalidating the view or failing a draw clears all rectangles.
        pub fn bounds(self: *const Self, id: Id) ?core.Rect {
            const index = Index.indexOf(id);
            const scope = if (self.depth == 0) scene.root_scope else self.scopes[self.depth - 1].id;
            for (self.regions[0..self.len]) |r| {
                if (r.id == index and r.scope == scope and r.pointer and !r.hidden and !r.disabled) return r.clip;
            }
            return null;
        }

        pub fn focus(self: *Self, id: Id) bool {
            var s = self.router();
            defer self.save(&s);
            return s.focus(Index.indexOf(id));
        }

        /// Focus a field in direct response to a key or mouse event, such
        /// as returning to the first invalid field on Ctrl+S. A subsequent
        /// paste may start in the same terminal read. For background changes
        /// use focus() instead, so a pending paste cannot follow.
        pub fn focusForEvent(self: *Self, ev: input.Event, id: Id) bool {
            var s = self.router();
            defer self.saveRoute(&s, ev);
            return s.focus(Index.indexOf(id));
        }

        /// Preview spatial focus on the last complete layout without moving.
        pub fn neighbor(self: *Self, code: input.Code) ?Id {
            const s = self.router();
            return Index.keyForIndex(@intCast(s.neighbor(code) orelse return null));
        }

        /// Move within the visible scope without wrapping. Redraw on success.
        pub fn moveFocus(self: *Self, code: input.Code) bool {
            var s = self.router();
            if (!s.moveFocus(code)) return false;
            self.save(&s);
            return true;
        }

        /// Opt in to spatial navigation for unmodified arrow keys the
        /// control left to the app. Preserve a following split paste.
        pub fn moveFocusForEvent(self: *Self, ev: input.Event) bool {
            if (ev != .key or ev.key.mods.ctrl or ev.key.mods.alt or ev.key.mods.shift) return false;
            var s = self.router();
            if (!s.moveFocus(ev.key.code)) return false;
            self.saveRoute(&s, ev);
            return true;
        }

        /// Compare with application state to guard transitions between a
        /// modal opening or closing and the next scheduled draw.
        pub fn modalActive(self: *const Self) bool {
            return self.depth != 0;
        }

        /// Dialogs in the last successful frame, outermost first. Useful
        /// for checking transitions when several events arrive together.
        pub fn modalDepth(self: *const Self) usize {
            return self.depth;
        }

        /// Identity of the dialog that owns input, or null at the root.
        pub fn modalId(self: *const Self) ?scene.Id {
            return if (self.depth == 0) null else self.scopes[self.depth - 1].id;
        }

        /// Absolute outer rectangle, including the border. A modal with no
        /// visible frame still blocks the underlying controls.
        pub fn modalBounds(self: *const Self) ?core.Rect {
            return self.dialog_frame;
        }

        /// Topmost eligible control under the pointer, ignoring capture.
        pub fn hit(self: *Self, x: usize, y: usize) ?Id {
            const s = self.router();
            return Index.keyForIndex(@intCast(s.hit(x, y) orelse return null));
        }

        pub fn draw(self: *Self, model: anytype, c: Canvas, root: Node) void {
            self.drawModal(model, c, root, null);
        }

        /// A non-null dialog traps focus and pointer events until removed.
        pub fn drawModal(self: *Self, model: anytype, c: Canvas, root: Node, dialog: ?Dialog) void {
            self.drawDialogs(model, c, root, if (dialog) |d| &.{d} else &.{});
        }

        /// Paint the root and each open dialog in order. Only the top layer
        /// receives input. Invalidate when changing layers between frames.
        pub fn drawDialogs(self: *Self, model: anytype, c: Canvas, root: Node, dialogs: []const Dialog) void {
            self.tryDrawDialogs(model, c, root, dialogs) catch |err| {
                c.clear(self.appearance().surface());
                widgets.label(c, @errorName(err), .left, self.appearance().surface());
            };
        }

        /// Validate the tree before touching the canvas. Failure clears old
        /// hit regions and focus. A subsequent valid frame recovers normally.
        pub fn tryDraw(self: *Self, model: anytype, c: Canvas, root: Node, dialog: ?Dialog) DrawError!void {
            return self.tryDrawDialogs(model, c, root, if (dialog) |d| &.{d} else &.{});
        }

        /// Use distinct nonzero scope IDs for up to max_dialogs open layers.
        /// Control IDs remain unique across the whole tree. Closing a layer
        /// restores its parent's focus, subject to visibility and eligibility.
        pub fn tryDrawDialogs(self: *Self, model: anytype, c: Canvas, root: Node, dialogs: []const Dialog) DrawError!void {
            // A manual host can signal focus via handle(), the built-in
            // runtime also supplies it while painting. Never leak an inactive
            // nested view's state into the rest of the frame.
            const foreground = c.grid.window_focused;
            c.grid.window_focused = foreground and self.window_focused;
            defer c.grid.window_focused = foreground;
            if (self.inspector) |sink| sink.reset(true);
            errdefer |err| {
                self.last_error = err;
                _ = self.invalidate();
                if (self.inspector) |sink| sink.stats.error_name = @errorName(err);
                _ = self.reconcileSlider(model, true);
                self.depth = 0;
                self.focus_id = null;
                self.suspended_id = null;
            }
            // Hosts that only forward keys and pointer events still receive
            // a background frame. Do not let a held click survive that frame.
            if (!c.grid.window_focused) {
                self.cancelTextDrag(model);
                self.captured_id = null;
                self.drag_state = null;
                self.press = .{};
                _ = self.interruptPaste(model);
            }
            var s = self.router();
            if (dialogs.len > max_dialogs) return error.TooDeep;
            var ids: [max_dialogs]scene.Id = undefined;
            for (dialogs, 0..) |d, i| {
                if (d.scope_id == scene.root_scope) return error.InvalidControl;
                ids[i] = d.scope_id;
            }
            const changed = s.beginScopedFrame(ids[0..dialogs.len]) catch |err| switch (err) {
                error.DuplicateScope => return error.DuplicateId,
                error.ScopesFull => return error.TooDeep,
            };
            if (changed) {
                self.input_epoch +%= 1;
                self.cancelTextDrag(model);
                _ = self.interruptPaste(model);
                _ = self.reconcileSlider(model, true);
                self.press = .{};
            }
            // The first pass discovers the complete Tab order, including
            // keyboard-only rows. Only a newly hidden focus needs a second
            // geometry pass. Both are paint-free, even for custom controls.
            var pass = Pass{ .s = &s, .inspector = self.inspector };
            var anchors: [max_dialogs]?core.Rect = undefined;
            try self.measure(model, &pass, c, &root, dialogs, &anchors);
            var reveal = Slot{};
            var path: forms.Path = @splat(.{});
            if (s.focused_id) |focused_id| {
                const slot = self.controls[@intCast(focused_id)].slot;
                if (slot.offscreen) {
                    reveal = slot;
                    const surface = if (dialogs.len > 0) &dialogs[dialogs.len - 1].body else &root;
                    const found = surface.findPath(Index.keyForIndex(@intCast(focused_id)), &path, 0);
                    std.debug.assert(found);
                    s.beginFrame();
                    if (self.inspector) |sink| sink.reset(false);
                    pass = .{ .s = &s, .reveal = reveal, .path = &path, .inspector = self.inspector };
                    try self.measure(model, &pass, c, &root, dialogs, &anchors);
                }
            }
            // Offscreen children skip paint. Reconcile after validation so
            // batched focus + Enter cannot use a stale selection or preview.
            for (s.regions[0..s.len]) |r| {
                const index: usize = @intCast(r.id);
                const ctrl = self.controls[index];
                if (!ctrl.slot.offscreen and !r.hidden) continue;
                const id = Index.keyForIndex(index);
                if (ctrl.kind.isPicker()) {
                    const state = try pickerBase(model, id, ctrl.kind);
                    state.painted.confirmation = .{ .only = null };
                    if (ctrl.kind == .multi_picker) (try binding(MultiPicker, model, id)).usable = false;
                } else if (ctrl.slot.offscreen and (ctrl.kind == .list or ctrl.kind == .tabs)) {
                    const sel = try binding(widgets.Selection, model, id);
                    sel.fit(ctrl.count, ctrl.visible);
                }
            }
            self.save(&s);
            // Recheck the final layout after scrolling, clipping and dialogs.
            // A replacement under a stationary pointer needs its own motion.
            if (self.hint_hover) |h| {
                if (changed or !c.grid.window_focused or self.hit(h.x, h.y) != h.id or
                    self.controls[Index.indexOf(h.id)].kind != .hint) self.hint_hover = null;
            }
            _ = self.reconcileSlider(model, false);
            self.last_error = null;
            self.dialog_frame = null;
            self.dismiss_outside = false;

            c.clear(self.appearance().surface());
            pass = .{ .s = &s, .painting = true, .reveal = reveal, .path = &path };
            try self.walk(model, &pass, c, &root, self.appearance(), false, 1);
            for (dialogs, 0..) |*d, i| {
                pass.scope = d.scope_id;
                const overlay = scene.modal(c, d.title, d.options(self.appearance().theme, anchors[i]));
                const f = overlay.frame;
                self.dialog_frame = if (f.w != 0 and f.h != 0)
                    .{ .x = f.ox, .y = f.oy, .w = f.w, .h = f.h }
                else
                    null;
                self.dismiss_outside = d.dismiss_outside;
                try self.walk(model, &pass, overlay.body, &d.body, self.appearance(), false, 1);
            }
            if (self.inspector) |sink| {
                self.inspectInputs(sink, model, &s);
                sink.finish(c, &s, @as([]const Control, &self.controls), self.captured_id, self.press.pressed());
            }
            // A split VT opener belongs to this view and keyboard owner.
            // Geometry can change independently while the owner survives.
            const targets = &c.grid.input_targets;
            const owner = self.ownerStamp();
            var previous = owner;
            if (self.routed) |route| {
                if (route.to == owner) previous = route.from;
                self.routed = null;
            }
            targets.addOwner(owner, previous);
            const identity = [_]u64{ @intFromPtr(self), s.depth };
            targets.pointer = std.hash.Wyhash.hash(targets.pointer, std.mem.asBytes(&identity));
            targets.pointer = std.hash.Wyhash.hash(targets.pointer, std.mem.sliceAsBytes(ids[0..s.depth]));
            for (s.regions[0..s.len]) |r| {
                if (!r.pointer or r.hidden or r.scope != s.activeScope()) continue;
                const ctrl = &self.controls[@intCast(r.id)];
                const a = r.clip;
                const region_key = [_]u64{
                    r.id,                     a.x,                       a.y,                     a.w, a.h, @intFromEnum(ctrl.kind), ctrl.label_hash,
                    @intFromBool(r.disabled), @intFromBool(r.focusable), @intFromBool(r.capture),
                };
                targets.pointer = std.hash.Wyhash.hash(targets.pointer, std.mem.asBytes(&region_key));
            }
        }

        const Pass = struct {
            s: *scene.Scene,
            painting: bool = false,
            // Only the final measurement sees the whole tree, including
            // virtual scroll children. Painting never appends records.
            inspector: ?*inspection.Sink = null,
            scope: scene.Id = 0,
            remaining: usize = max_nodes,
            columns: u16 = 0,
            slot: Slot = .{},
            reveal: Slot = .{},
            // Only a reveal replaces the saved branch. Descending into
            // any other child clears branch until we return to its parent.
            path: ?*forms.Path = null,
            branch: ?*const forms.Path = null,
        };

        fn measure(self: *Self, model: anytype, pass: *Pass, c: Canvas, root: *const Node, dialogs: []const Dialog, anchors: *[max_dialogs]?core.Rect) DrawError!void {
            try self.walk(model, pass, c, root, self.appearance(), false, 1);
            for (dialogs, 0..) |*d, i| {
                pass.scope = d.scope_id;
                anchors[i] = if (d.anchor) |target| switch (target) {
                    .control => |id| blk: {
                        // Only controls already measured in this frame can
                        // anchor a dialog. Scroll placeholders have no pixels.
                        const index = Index.indexOf(id);
                        for (pass.s.regions[0..pass.s.len]) |r| {
                            if (r.id == index and r.pointer and !r.hidden and !r.disabled) break :blk r.clip;
                        }
                        break :blk core.Rect{};
                    },
                    .area => |r| r,
                    .point => |p| core.Rect{ .x = p.x, .y = p.y, .w = 1, .h = 1 },
                } else null;
                const overlay = scene.measureModal(c, d.options(self.appearance().theme, anchors[i]));
                try self.walk(model, pass, overlay.body, &d.body, self.appearance(), false, 1);
            }
            pass.s.endFrame();
        }

        // The measurement pass can run twice. Inspect only the final paint,
        // after a compact picker has chosen which result it can confirm.
        noinline fn inspectInputs(self: *const Self, sink: *inspection.Sink, model: anytype, s: *const scene.Scene) void {
            var n: usize = 0;
            for (sink.storage[0..sink.records().len]) |*r| {
                if (r.id == null) continue;
                const region = s.regions[n];
                n += 1;
                if (r.hidden or r.offscreen or region.hidden or r.blocked) continue;
                const index: usize = @intCast(region.id);
                const id = Index.keyForIndex(index);
                const ctrl = &self.controls[index];
                switch (ctrl.kind) {
                    .picker => r.recordPicker(binding(Picker, model, id) catch continue, null),
                    .multi_picker => {
                        const state = binding(MultiPicker, model, id) catch continue;
                        r.recordMultiPicker(state);
                    },
                    .field => {
                        const state = binding(Field, model, id) catch continue;
                        if (state.submission() == null)
                            r.input_issue = if (state.paste.active) .pending_paste else .rejected;
                    },
                    .text_area => {
                        const state = binding(TextArea, model, id) catch continue;
                        r.input_issue = switch (state.submissionState()) {
                            .ready => null,
                            .pending_paste => .pending_paste,
                            .rejected => .rejected,
                        };
                    },
                    .list, .tabs => {
                        const sel = binding(widgets.Selection, model, id) catch continue;
                        if (ctrl.count == 0) {
                            r.input_issue = .no_matches;
                        } else if (sel.index < ctrl.readable_first or sel.index >= ctrl.readable_end) {
                            r.input_issue = .unreadable;
                            if (r.reason == null) r.reason = .caption;
                        }
                    },
                    else => {},
                }
            }
        }

        noinline fn inspectNode(sink: *inspection.Sink, pass: *const Pass, node: *const Node, outer: Canvas, c: Canvas, styled: bool, inactive: bool, depth: usize) void {
            const kind: inspection.Kind = switch (node.content) {
                .group => |group| if (group.title != null) .panel else if (group.axis == .horizontal) .row else .column,
                inline else => |_, tag| @field(inspection.Kind, @tagName(tag)),
            };
            const r = sink.append(.{
                .kind = kind,
                .depth = depth - 1,
                .scope = pass.scope,
                .outer = areaOf(outer),
                .content = areaOf(c),
                .offscreen = pass.slot.offscreen,
                .blocked = pass.scope != pass.s.activeScope(),
                .disabled = inactive,
            }) orelse return;
            if (styled) r.part = switch (node.content) {
                .group => |g| if (g.title != null) .title else .body,
                .label, .paragraph => node.part orelse switch (node.tone) {
                    .normal => .body,
                    .muted => .secondary,
                    .accent => .accent,
                },
                .field, .text_area, .picker => .field,
                .button, .checkbox => .button,
                .list => .row,
                .tabs => .tab,
                .hint_bar => .footer,
                else => null,
            };
            switch (node.content) {
                .group => |g| {
                    if (g.title) |title| {
                        const has_title = title.len > 0 and outer.w >= 7;
                        if (styled and !has_title) r.part = .rule;
                        r.sample_x = if (has_title) 3 else 0;
                        r.sample_y = 0;
                    }
                    r.axis = node.groupAxis(c.w);
                    r.stacked = r.axis.? != g.axis;
                    r.stack_below = g.options.stack_below;
                    r.gap = g.options.gap;
                },
                .scroll_column => |col| {
                    r.axis = .vertical;
                    r.gap = col.column.options.gap;
                },
                .flow => |flow_spec| r.gap = flow_spec.options.gap,
                .slider => |axis| r.axis = axis,
                .label, .button, .checkbox => |label| {
                    const width = unicode.width(label);
                    r.text_cells = width;
                    if (kind == .label and width != 0) r.sample_x += widgets.fitLabel(label, c.w, node.alignment).x;
                    if (kind == .button) r.sample_y += (c.h -| 1) / 2;
                    const reserve = if (kind == .checkbox) widgets.checkboxLabelStart(label, c.w) else 0;
                    if (!r.offscreen and r.reason == null and width > c.w -| reserve) {
                        r.reason = if (node.pad_x != 0 and width <= outer.w -| reserve)
                            .padding
                        else if (kind == .label) .text else .caption;
                    }
                },
                else => {},
            }
        }

        // Use the same fitted selection as the painter. Measure the complete
        // caption only for a retained record. Never store borrowed text.
        noinline fn inspectChoice(r: *inspection.Record, c: Canvas, labels: []const Text, sel: widgets.Selection, visible: usize) void {
            if (labels.len == 0 or r.offscreen or r.hidden) return;
            const index = sel.index - sel.first;
            const is_tab = r.kind == .tabs;
            const sizes = widgets.listLayout(c.w, labels.len > c.h);
            const slot = if (is_tab) tabArea(c, index, visible) else c.view(.{ .y = index, .w = sizes.row, .h = 1 });
            const width = if (is_tab) slot.w else sizes.label;
            const caption = labels[sel.index];
            const needed = unicode.width(caption);
            const readable = widgets.actionCaption(caption, width);
            const offset = if (is_tab) widgets.fitLabel(readable orelse caption, width, .center).x else sizes.row - sizes.label;
            r.selection = .{ .index = sel.index, .count = labels.len, .slot = areaOf(slot), .label_width = width };
            r.text_cells = needed;
            r.sample_x = slot.ox - r.outer.x + offset;
            r.sample_y = slot.oy - r.outer.y;
            if (r.reason == null) {
                if (readable == null) r.reason = .caption else if (needed > width) r.reason = .text;
            }
        }

        fn walk(self: *Self, model: anytype, pass: *Pass, canvas: Canvas, node: *const Node, inherited: Appearance, disabled: bool, depth: usize) DrawError!void {
            if (depth > max_depth) return error.TooDeep;
            if (pass.remaining == 0) return error.TooManyNodes;
            if ((node.release or node.pointer_only) and node.content != .button and node.content != .checkbox) return error.InvalidControl;
            if (node.key != null and node.id == null) return error.InvalidControl;
            pass.remaining -= 1;
            const inactive = disabled or node.inactive;
            var look = if (node.palette) |theme|
                Appearance{ .theme = theme }
            else if (node.system) |sys|
                Appearance{ .theme = sys.theme, .system = sys }
            else
                inherited;
            var t = look.theme;
            if (inactive) {
                t.fg = t.muted;
                t.accent = t.muted;
            }
            look.theme = t;
            var c = canvas;
            if (pass.painting and (node.palette != null or node.system != null)) c.clear(look.surface());
            if (node.content == .group) {
                if (node.content.group.title) |title| {
                    c = if (!pass.painting)
                        c.view(c.bounds().inset(1, 1))
                    else if (look.system) |sys|
                        widgets.panelStyled(c, title, look.surface(), sys.style(.rule, .{}), sys.style(.title, .{ .disabled = inactive }))
                    else
                        widgets.panel(c, title, t);
                }
            }
            c = c.view(c.bounds().inset(node.pad_x, node.pad_y));
            if (node.content == .field or node.content == .checkbox or node.content == .tabs) c.h = @min(c.h, 1);
            if (pass.inspector) |sink| inspectNode(sink, pass, node, canvas, c, look.system != null, inactive, depth);
            if (node.content == .hint_bar) {
                if (node.id != null or node.key != null) return error.InvalidControl;
                try self.walkHints(pass, c, node.content.hint_bar, t, inactive, depth);
                if (pass.painting) {
                    if (look.system) |sys| c.restyle(sys.styles.footer);
                }
                return;
            }
            if (node.content == .form_row) {
                const entry = node.content.form_row;
                const parts = if (pass.painting) entry.row.draw(c, t) else entry.row.layout(c.w, c.h);
                return self.walk(model, pass, c.view(parts.input), entry.control, look, inactive, depth + 1);
            }
            if (node.content == .group or node.content == .scroll_column or node.content == .flow) {
                const scrolling = node.content == .scroll_column;
                const children = switch (node.content) {
                    .group => |spec| spec.children,
                    .scroll_column => |spec| spec.children,
                    .flow => |spec| spec.children,
                    else => unreachable,
                };
                if (children.len > max_children) return error.TooManyChildren;
                var areas: [max_children]Canvas = undefined;
                const views = areas[0..children.len];
                var sizing = Sizing{ .depth = depth };
                const level = depth - 1;
                const parent_slot = pass.slot;
                const parent_branch = pass.branch;
                defer {
                    pass.slot = parent_slot;
                    pass.branch = parent_branch;
                }
                var tracks: [max_children]layout.Track = undefined;
                const sizes = tracks[0..children.len];
                var range = forms.Range{ .end = children.len };
                var branch = pass.branch;
                const nested = parent_slot.column != 0;
                const on_path = nested and branch != null and parent_slot.column == pass.reveal.column;
                const request = forms.Request{
                    .first = if (branch) |path| path[level].first else 0,
                    .reveal = if (on_path) branch.?[level].child else null,
                };
                if (node.content == .flow) {
                    range = (try node.content.flow.place(c, views, &sizing, if (nested) request else null)).items;
                    for (children) |*child| {
                        if (child.vertical) |height| if (height != .fixed) return error.InvalidControl;
                    }
                } else if (scrolling) {
                    if (pass.slot.column != 0) return error.NestedScroll;
                    for (children, sizes) |*child, *track| track.* = try child.track(.vertical, c, false, &sizing);
                    const spec = node.content.scroll_column.column;
                    pass.columns += 1;
                    const reveal: ?usize = if (pass.columns == pass.reveal.column) pass.reveal.child else null;
                    range = forms.place(max_children, c, spec.options.gap, sizes, views, .{ .first = spec.state.first, .reveal = reveal });
                    branch = if (reveal != null) pass.path.? else &spec.state.nested;
                } else {
                    try node.placeGroup(c, sizes, views, &sizing);
                    // Preserve ordinary layout until it would clip a track.
                    // Nested windows reuse the outer column's keyboard order.
                    if (nested and node.groupAxis(c.w) == .vertical and forms.clipped(sizes, views))
                        range = forms.place(max_children, c, node.content.group.options.gap, sizes, views, request);
                }
                if (on_path) pass.path.?[level].first = @intCast(range.first);
                for (children, views, 0..) |*child, area, i| {
                    const offscreen = parent_slot.offscreen or i < range.first or i >= range.end;
                    if (pass.painting and offscreen) continue;
                    pass.slot = if (scrolling) .{ .column = pass.columns, .child = @intCast(i) } else parent_slot;
                    pass.slot.offscreen = offscreen;
                    pass.branch = if (branch != null and branch.?[level].child == i) branch else null;
                    if (pass.inspector) |sink| {
                        if (node.content == .flow) {
                            sink.next_track = child.horizontal orelse child.size;
                        } else if (node.content == .group and node.content.group.options.tracks != null and node.groupAxis(c.w) == node.content.group.axis) {
                            sink.next_spec = node.content.group.options.tracks.?[i];
                        } else sink.next_track = sizes[i];
                    }
                    try self.walk(model, pass, area, child, look, inactive, depth + 1);
                }
                if (pass.painting and scrolling) {
                    node.content.scroll_column.column.state.* = .{ .first = range.first, .end = range.end, .nested = branch.?.* };
                }
                return;
            }
            if (!pass.painting) return self.register(model, pass, node, c, inactive);
            if (c.w == 0 or c.h == 0) return;
            const active = if (node.id) |id| pass.s.isFocused(Index.indexOf(id)) else false;
            // Width was checked during registration. Only overlapping
            // layouts need a second check with the complete paint order.
            // Virtual shortcut targets skip paint and keep their width check.
            if (pass.s.may_overlap and node.content == .button and pass.scope == pass.s.activeScope()) {
                const index = Index.indexOf(node.id.?);
                if (pass.s.buttonCaption(index, node.content.button) == .hidden) {
                    self.controls[index].caption_visible = false;
                    if (self.captured_id == index) {
                        self.captured_id = null;
                        self.press = .{};
                    }
                }
            }
            try self.paint(model, node, c, look, active, inactive);
            if (inactive and node.id != null) switch (node.content) {
                .button, .checkbox, .custom => {},
                .list, .tabs, .picker, .field, .text_area => if (look.system == null) c.restyle(.{ .add = t.disabledAttrs() }),
                else => c.restyle(.{ .add = t.disabledAttrs() }),
            };
        }

        noinline fn walkHints(self: *Self, pass: *Pass, c: Canvas, spec: HintBar, theme: Theme, inactive: bool, depth: usize) DrawError!void {
            var plan: PreparedBar = undefined;
            try spec.prepare(&plan, c, theme, inactive);
            if (pass.painting) {
                if (!c.grid.window_focused) return plan.paint(c);
                if (self.pressed()) |held| {
                    for (spec.actions, 0..) |action, i| {
                        if (action.id == held) plan.options.pressed = i;
                    }
                } else if (self.hint_hover) |h| {
                    for (spec.actions, 0..) |action, i| {
                        if (action.id == h.id) plan.options.hovered = i;
                    }
                }
                return plan.paint(c);
            }
            // Register hidden IDs too, for duplicate detection.
            for (spec.actions, plan.layout.placements(), 0..) |action, *slot, i| {
                const id = action.id orelse continue;
                const area = c.view(slot.bounds);
                if (pass.inspector) |sink| {
                    _ = sink.append(.{
                        .kind = .hint,
                        .depth = depth,
                        .scope = pass.scope,
                        .outer = areaOf(area),
                        .content = areaOf(area),
                        .offscreen = pass.slot.offscreen,
                        .blocked = pass.scope != pass.s.activeScope(),
                        .disabled = slot.disabled,
                    });
                }
                try self.addControl(pass, Index.indexOf(id), area, .{
                    .kind = .hint,
                    .slot = pass.slot,
                    .release = true,
                    .label_hash = plan.captionHash(i),
                }, slot.disabled, true);
            }
        }

        fn register(self: *Self, model: anytype, pass: *Pass, node: *const Node, c: Canvas, inactive: bool) DrawError!void {
            const kind: Kind = switch (node.content) {
                .button => .button,
                .checkbox => .checkbox,
                .field => .field,
                .text_area => .text_area,
                .picker => .picker,
                .slider => .slider,
                .list => .list,
                .tabs => .tabs,
                .custom => if (node.id != null) .custom else return,
                else => return,
            };
            const id = node.id orelse return error.InvalidControl;
            const index = Index.indexOf(id);
            var control = Control{ .kind = kind, .shortcut = node.key, .slot = pass.slot, .release = node.release };
            // Keep focus stable across a transient resize. Moving it to
            // another action could let the same Enter confirm a different
            // command. Reject activation while only an ellipsis is visible.
            control.caption_visible = switch (node.content) {
                .button => |caption| widgets.actionCaption(caption, c.w) != null,
                .checkbox => |caption| caption.len == 0 or widgets.actionCaption(caption, c.w -| widgets.checkboxLabelStart(caption, c.w)) != null,
                else => true,
            };
            if (kind == .button or kind == .checkbox) {
                const label = if (kind == .button) node.content.button else node.content.checkbox;
                control.label_hash = std.hash.Wyhash.hash(0, label);
            }
            switch (control.kind) {
                .field => _ = try binding(Field, model, id),
                .text_area => {
                    _ = try binding(TextArea, model, id);
                    control.visible = c.h;
                },
                .checkbox => _ = try binding(bool, model, id),
                .slider => {
                    _ = try binding(Slider, model, id);
                    control.axis = node.content.slider;
                },
                .picker => {
                    if (binding(MultiPicker, model, id)) |m| {
                        control.kind = .multi_picker;
                        control.count = m.picker.count;
                        control.visible = c.h -| 2; // Query and check summary.
                    } else |_| {
                        control.count = (try binding(Picker, model, id)).count;
                        control.visible = c.h -| 1;
                    }
                },
                .list, .tabs => {
                    var sel = (try binding(widgets.Selection, model, id)).*;
                    const labels = if (kind == .list) node.content.list else node.content.tabs;
                    control.count = labels.len;
                    // A PageDown can follow Tab in the same input batch.
                    control.visible = if (kind == .list) c.h else tabPage(labels, sel, c.w);
                    // Check the current page and adjacent pages for batched
                    // navigation + Enter without retaining borrowed captions.
                    const page = control.visible;
                    sel.fit(control.count, page);
                    if (pass.inspector) |sink| {
                        if (sink.stats.omitted == 0)
                            inspectChoice(&sink.storage[sink.stats.seen - 1], c, labels, sel, page);
                    }
                    control.readable_first = sel.first -| page;
                    control.readable_end = @min(control.count, sel.first +| page +| page);
                    for (control.readable_first..control.readable_end) |i| {
                        // A tab outside the page slides into the nearest
                        // edge slot. Rounding can make that slot wider.
                        const width = if (kind == .list)
                            widgets.listLabelWidth(c.w, control.count > c.h)
                        else
                            tabArea(c, @min(i -| sel.first, page - 1), page).w;
                        if (widgets.actionCaption(labels[i], width) != null) continue;
                        if (i >= sel.index) {
                            control.readable_end = i;
                            break;
                        }
                        control.readable_first = i + 1;
                    }
                },
                else => {},
            }
            if (node.key) |key| for (self.regions[0..pass.s.len]) |r| {
                if (r.scope == pass.scope and self.controls[@intCast(r.id)].shortcut == key) return error.DuplicateShortcut;
            };
            try self.addControl(pass, index, c, control, inactive, node.pointer_only);
        }

        fn addControl(self: *Self, pass: *Pass, index: usize, c: Canvas, control: Control, inactive: bool, pointer_only: bool) DrawError!void {
            pass.s.register(index, c, .{
                .disabled = inactive,
                .scope = pass.scope,
                .focusable = !pointer_only,
                .spatial = !pass.slot.offscreen and control.caption_visible,
                .pointer = !pass.slot.offscreen,
                .capture = control.release or control.kind == .custom or control.kind == .text_area,
            }) catch return error.DuplicateId;
            if (pass.inspector) |sink| {
                if (sink.stats.omitted == 0) {
                    const record = &sink.storage[sink.stats.seen - 1];
                    record.id = @tagName(Index.keyForIndex(index));
                    if (!control.caption_visible and !record.offscreen and record.reason == null) record.reason = .caption;
                }
            }
            if (pass.s.captured_id == index) {
                const previous = self.controls[index];
                if (control.kind != previous.kind or control.release != previous.release or
                    (control.release and control.label_hash != previous.label_hash)) pass.s.release();
                if (self.drag_state) |grab| {
                    const new_bounds = pass.s.regions[pass.s.len - 1].bounds;
                    if (control.count != previous.count or !std.meta.eql(grab.bounds, new_bounds))
                        pass.s.release();
                }
            }
            self.controls[index] = control;
        }

        fn tabArea(c: Canvas, i: usize, count: usize) Canvas {
            const x = i * c.w / count;
            return c.view(.{ .x = x, .w = (i + 1) * c.w / count - x, .h = 1 });
        }

        fn paint(self: *Self, model: anytype, node: *const Node, c: Canvas, look: Appearance, owner: bool, inactive: bool) DrawError!void {
            const t = look.theme;
            const active = owner and c.grid.window_focused;
            switch (node.content) {
                .group, .scroll_column, .flow, .form_row, .hint_bar => unreachable,
                .spacer => {},
                .label, .paragraph => |label| {
                    const style = if (look.system) |sys| sys.style(node.part orelse switch (node.tone) {
                        .normal => .body,
                        .muted => .secondary,
                        .accent => .accent,
                    }, .{ .disabled = inactive }) else design.style(t, switch (node.tone) {
                        .normal => .text,
                        .muted => .muted,
                        .accent => .accent,
                    }, .{});
                    if (node.content == .label) widgets.label(c, label, node.alignment, style) else _ = widgets.paragraph(c, label, style);
                },
                .progress => |value| widgets.progress(c, value, t),
                .sparkline => |values| widgets.sparkline(c, values, t),
                .button, .checkbox => |label| {
                    const checked = if (node.content == .checkbox) (try binding(bool, model, node.id.?)).* else null;
                    const pressed_now = c.grid.window_focused and self.pressed() == node.id;
                    if (look.system) |sys| {
                        const mark = sys.style(.button, .{ .disabled = inactive, .pressed = pressed_now, .focused = active });
                        if (checked) |value| widgets.checkboxStyled(c, label, value, mark) else widgets.buttonStyled(c, label, mark);
                    } else {
                        const state: widgets.ButtonState = if (inactive) .disabled else if (pressed_now) .pressed else if (active) .focused else .normal;
                        if (checked) |value| widgets.checkbox(c, label, value, state, t) else widgets.buttonState(c, label, state, t);
                    }
                },
                .text_area => {
                    const area = try binding(TextArea, model, node.id.?);
                    if (look.system) |sys|
                        area.drawStyled(c, sys, .{ .focused = owner, .disabled = inactive })
                    else
                        area.draw(c, active, t);
                },
                .slider => |axis| _ = (try binding(Slider, model, node.id.?)).draw(c, axis, active, t),
                .field => |label| {
                    const state = try binding(Field, model, node.id.?);
                    if (look.system) |sys|
                        state.drawStyled(c, label, sys, .{ .focused = owner, .disabled = inactive })
                    else
                        state.draw(c, label, owner, t);
                },
                .picker => {
                    const id = node.id.?;
                    const state_flags = design.State{ .focused = owner, .disabled = inactive };
                    if (self.controls[Index.indexOf(id)].kind == .multi_picker) {
                        const state = try binding(MultiPicker, model, id);
                        const saved = state.tab_hint;
                        state.tab_hint = false;
                        defer state.tab_hint = saved;
                        if (look.system) |sys| state.drawStyled(c, sys, state_flags) else state.drawFocused(c, t, owner);
                    } else {
                        const state = try binding(Picker, model, id);
                        if (look.system) |sys| state.drawStyled(c, sys, state_flags) else state.drawFocused(c, t, owner);
                    }
                },
                .list, .tabs => |labels| {
                    const sel = try binding(widgets.Selection, model, node.id.?);
                    const control = &self.controls[Index.indexOf(node.id.?)];
                    if (control.kind == .list) {
                        if (look.system) |sys| {
                            widgets.listStyled(c, labels, sel, t, listStyles(sys, active, inactive));
                        } else widgets.listFocused(c, labels, sel, t, active);
                    } else {
                        sel.fit(labels.len, control.visible);
                        const selected = if (look.system) |sys|
                            sys.style(.tab, .{ .selected = true, .focused = active, .disabled = inactive })
                        else if (active) t.focusStyle() else t.selectionStyle(false);
                        const normal = if (look.system) |sys|
                            sys.style(.tab, .{ .disabled = inactive })
                        else
                            design.style(t, .muted, .{});
                        for (0..control.visible) |i| {
                            const tab = tabArea(c, i, control.visible);
                            const caption = labels[sel.first + i];
                            const label = widgets.actionCaption(caption, tab.w) orelse caption;
                            const current = sel.first + i == sel.index;
                            const mark = if (current) selected else normal;
                            if (current or look.system != null) tab.clear(mark);
                            widgets.label(tab, label, .center, mark);
                        }
                    }
                    if (active and labels.len == 0) c.put(0, 0, ' ', t.focusStyle());
                    control.first = sel.first;
                    // A page can move underneath a partial mouse report
                    // without changing the outer control's rectangle.
                    const page = [_]usize{ sel.first, control.visible, labels.len };
                    control.label_hash = std.hash.Wyhash.hash(0, std.mem.asBytes(&page));
                },
                .custom => |v| v.paint(v.ctx, c, t, active),
            }
        }

        fn binding(comptime T: type, model: anytype, id: Id) DrawError!*T {
            switch (id) {
                inline else => |tag| {
                    const name = @tagName(tag);
                    if (@hasField(@TypeOf(model.*), name)) {
                        const ptr = &@field(model.*, name);
                        if (@TypeOf(ptr) == *T) return ptr;
                        if (@TypeOf(ptr.*) == *T) return ptr.*;
                    }
                    return error.MissingState;
                },
            }
        }

        fn pickerBase(model: anytype, id: Id, kind: Kind) DrawError!*Picker {
            return if (kind == .multi_picker) &(try binding(MultiPicker, model, id)).picker else binding(Picker, model, id);
        }

        // Keep just the id across frames. A model can disappear under a
        // modal or leave the layout entirely while the mouse is down.
        fn reconcileSlider(self: *Self, model: anytype, interrupt: bool) bool {
            const id = self.sliding orelse return false;
            const index = Index.indexOf(id);
            const state = binding(Slider, model, id) catch null;
            if (!interrupt and self.captured_id == index and self.focused() == id) {
                const ctrl = self.controls[index];
                if (state) |value| if (self.bounds(id)) |area| {
                    if (ctrl.kind == .slider and ctrl.axis == value.axis and value.dragging() and
                        std.meta.eql(value.area, area)) return false;
                };
            }
            if (self.captured_id == index) self.captured_id = null;
            self.sliding = null;
            if (state) |value| return value.cancel() == .cancelled;
            return false;
        }

        // Input may span multiple layout passes. Never finish a prefix or
        // suffix in a control that lost ownership, even if it reappeared.
        /// A foreground-only host drops the entire tail. Release the storage
        /// now but keep the owner for raw hosts that deliver the delimiter.
        fn interruptPaste(self: *Self, model: anytype) ?Id {
            const owner = self.paste_owner orelse return null;
            self.abandonPaste(model);
            self.paste_owner = .{ .id = owner.id, .kind = owner.kind, .lost = true };
            return owner.id;
        }

        fn abandonPaste(self: *Self, model: anytype) void {
            const owner = self.paste_owner orelse return;
            self.paste_owner = null;
            const pending = switch (owner.kind) {
                .field => return (binding(Field, model, owner.id) catch return).cancelPaste(),
                .text_area => return (binding(TextArea, model, owner.id) catch return).cancelPaste(),
                .picker, .multi_picker => blk: {
                    const picker_state = pickerBase(model, owner.id, owner.kind) catch return;
                    if (!picker_state.paste.active) return;
                    // The old selection is a preview after any failed paste,
                    // even if the picker regained focus before the delimiter.
                    picker_state.rejected = true;
                    break :blk &picker_state.paste;
                },
                else => return,
            };
            pending.* = .{ .storage = pending.storage };
        }

        // A hover, a new press or a shortcut can bypass the original
        // editor entirely. End its local drag without moving the selection.
        fn cancelTextDrag(self: *Self, model: anytype) void {
            const index = self.captured_id orelse return;
            const id = Index.keyForIndex(@intCast(index));
            const kind = self.controls[@intCast(index)].kind;
            switch (kind) {
                .field => (binding(Field, model, id) catch return).cancelDrag(),
                .picker, .multi_picker => (pickerBase(model, id, kind) catch return).query_pointer.cancel(),
                .text_area => (binding(TextArea, model, id) catch return).model.cancelDrag(),
                else => return,
            }
            self.captured_id = null;
            self.drag_state = null;
        }

        fn dragTail(m: input.Mouse) bool {
            return (m.kind == .move and m.button == .left) or
                (m.kind == .release and (m.button == .left or m.button == .none));
        }

        // Even a wheel or Tab can change what Enter confirms after refocus.
        // Leave cancellation and unrelated scrolling available to the host.
        fn blurred(self: *Self, ev: input.Event) Result {
            switch (ev) {
                .key => |k| {
                    if (k.isCtrl('c')) return .{};
                    if (k.code == .escape and !k.mods.alt and !k.mods.ctrl and !k.mods.shift)
                        return .{ .cancelled = true };
                },
                .mouse => |m| {
                    // A drag tail can arrive after focus has already returned.
                    if ((m.kind == .press and m.button == .left) or dragTail(m))
                        self.guard_release = m.kind != .release;
                    if (!self.modalActive() and m.kind == .press) switch (m.button) {
                        .wheel_up, .wheel_down, .wheel_left, .wheel_right => if (self.hit(m.x, m.y) == null) return .{},
                        else => {},
                    };
                },
                else => {},
            }
            return .{ .action = if (self.len != 0 or self.modalActive()) .redraw else .ignore };
        }

        fn outsidePress(self: *Self, m: input.Mouse) ?Result {
            if (self.guard_release) {
                if (dragTail(m)) {
                    if (m.kind == .release) self.guard_release = false;
                    if (self.captured_id == null) return .{};
                }
                if (m.kind == .press and m.button == .left) self.guard_release = false;
            }
            if (!self.dismiss_outside or m.kind != .press or m.button != .left) return null;
            if (self.dialog_frame) |f| {
                if (m.x >= f.x and m.y >= f.y and m.x - f.x < f.w and m.y - f.y < f.h) return null;
            }
            // The release may arrive after the base layer is visible again.
            self.guard_release = true;
            return .{ .cancelled = true, .action = self.invalidate() };
        }

        /// Dispatch against the last successful draw. Unowned keys return
        /// .ignore unless a modal blocks them. Escape sets cancelled.
        pub fn handle(self: *Self, model: anytype, ev: input.Event) Result {
            const focus_changed = ev == .focus and self.window_focused != ev.focus;
            if (ev == .focus) {
                self.window_focused = ev.focus;
                if (!ev.focus) self.hint_hover = null;
            } else if (!self.window_focused) {
                // Finish rejecting a paste started before blur, but never
                // give a new paste an owner until focus returns.
                if (ev == .paste_begin) self.abandonPaste(model);
                if (ev != .paste_end or self.paste_owner == null) return self.blurred(ev);
            }
            const new_gesture = switch (ev) {
                .paste_begin => true,
                .mouse => |m| (m.kind == .press and m.button == .left) or (m.kind == .move and m.button == .none),
                else => false,
            };
            if (new_gesture or ev == .key) self.cancelTextDrag(model);
            const interrupted = self.reconcileSlider(model, new_gesture or
                (ev == .key and (ev.key.code == .tab or ev.key.mods.alt)));
            if (ev == .mouse) {
                if (self.outsidePress(ev.mouse)) |result| {
                    if (self.press.hold != null) {
                        self.press = .{};
                        self.captured_id = null;
                    }
                    return result;
                }
            }
            var s = self.router();
            defer self.saveRoute(&s, ev);
            var result = Result{};
            if (interrupted or focus_changed) result.action = .redraw;
            if (ev == .focus and !ev.focus) result.rejected = self.interruptPaste(model);
            const held = self.press.pressed();
            if (self.press.hold != null and (ev == .key or ev == .paste_begin)) {
                s.release();
                if (held != null) result.action = .redraw;
            }
            // A fresh edit or navigation takes precedence over the old drag,
            // including a filter that happens to match the same number of rows.
            if (self.drag_state != null and (ev == .key or ev == .paste_begin)) s.release();
            if (self.captured_id) |id| {
                // A hover without the pressed button ends a lost drag.
                if (self.controls[@intCast(id)].kind == .custom and ev == .mouse and
                    ev.mouse.kind == .move and ev.mouse.button != .left) s.release();
            }
            // Input interleaved by a host must never commit a paste into a
            // selection created after that paste started.
            if (self.paste_owner) |*owner| {
                if (owner.kind == .field or owner.kind.isPicker()) {
                    if (ev == .key or (ev == .mouse and ev.mouse.kind == .press and ev.mouse.button == .left))
                        owner.lost = true;
                }
            }
            switch (ev) {
                .paste_begin => {
                    self.abandonPaste(model);
                    const id = self.focused() orelse return result;
                    self.paste_owner = .{ .id = id, .kind = self.controls[Index.indexOf(id)].kind };
                },
                .paste_byte, .paste_end => {
                    const owner = self.paste_owner orelse return result;
                    if (owner.lost) {
                        if (ev == .paste_byte) return result;
                        self.abandonPaste(model);
                        return .{ .action = .redraw, .rejected = owner.id };
                    }
                    if (ev == .paste_end) self.paste_owner = null;
                },
                else => {},
            }
            result.cancelled = ev == .key and ev.key.code == .escape and !ev.key.mods.alt and !ev.key.mods.ctrl;
            if (ev == .key and ev.key.code == .char and ev.key.mods.alt and !ev.key.mods.ctrl) {
                for (self.regions[0..self.len]) |r| {
                    const control = self.controls[@intCast(r.id)];
                    if (control.shortcut != ev.key.cp) continue;
                    if (r.focusable) {
                        if (!s.focus(r.id)) continue;
                    } else if (r.disabled or r.hidden or r.scope != s.activeScope() or !r.pointer) continue;
                    const id = Index.keyForIndex(@intCast(r.id));
                    result.target = id;
                    result.action = .redraw;
                    if (control.kind == .checkbox or control.kind == .button) {
                        self.respond(model, id, .{ .event = .{ .key = .{ .code = .enter } }, .bounds = r.bounds, .current = r.id, .target = r.id }, &result) catch {
                            result.rejected = id;
                        };
                    }
                    return result;
                }
            }
            const Route = struct {
                fn receive(out: *Result, msg: scene.Routed) bool {
                    out.routed = msg;
                    out.target = Index.keyForIndex(@intCast(msg.current));
                    return false;
                }
            };
            if (ev == .mouse and ev.mouse.kind == .press and ev.mouse.button == .left) self.drag_state = null;
            if (s.dispatch(ev, &result, Route.receive)) result.action = .redraw;
            const route = if (result.routed) |msg| msg.current else null;
            if (ev == .mouse) {
                const m = ev.mouse;
                const previous = if (self.hint_hover) |h| h.id else null;
                const next = if (m.kind == .move and m.button == .none and
                    route != null and self.controls[@intCast(route.?)].kind == .hint) result.target else null;
                self.hint_hover = if (next) |id| .{ .id = id, .x = @intCast(m.x), .y = @intCast(m.y) } else null;
                if (previous != next) result.action = .redraw;
            }
            const release = if (route) |id| self.controls[@intCast(id)].release else false;
            if (release or self.press.hold != null) {
                self.press.update(&s, ev, if (release) route else null);
                if (self.press.pressed() != held) result.action = .redraw;
                if (release and ev == .mouse and self.press.hold == null and s.captured_id == route) s.release();
            }
            if (result.routed) |*msg| {
                // Batched Tab + typing can reach a row before its first paint.
                // Do not expose the measurement canvas as a real hit region.
                const control = self.controls[@intCast(msg.current)];
                if (control.slot.offscreen) {
                    msg.bounds = .{};
                    // Tab can reach a virtual button before its reveal is
                    // painted. Only an explicit shortcut may activate it now.
                    if (control.kind == .button and ev == .key and ev.key.activates()) {
                        result.rejected = result.target;
                        result.action = .redraw;
                        return result;
                    }
                }
                if (ev == .mouse) {
                    if (control.kind == .custom) {
                        const m = ev.mouse;
                        if (m.kind == .press and m.button == .left) {
                            self.drag_state = .{ .bounds = msg.bounds };
                        } else if (self.captured_id != msg.current and dragTail(m)) return .{};
                    }
                    // TextArea ends selection on a geometry change or wheel
                    // scroll. Keep the view's capture in step with the editor.
                    if (control.kind == .text_area and s.captured_id == msg.current and ev.mouse.kind == .press) {
                        switch (ev.mouse.button) {
                            .left => self.drag_state = .{ .bounds = msg.bounds },
                            .wheel_up, .wheel_down => s.release(),
                            else => {},
                        }
                    }
                    if (self.wheelColumn(&s, msg.*)) return .{ .action = .redraw };
                    if (self.selectText(model, &s, msg.*, &result)) return result;
                    if (self.scroll(model, &s, msg.*, &result)) return result;
                }
            }
            if (result.routed) |msg| self.respond(model, result.target.?, msg, &result) catch {
                result.rejected = result.target;
            };
            if (result.adjustment) |effect| {
                result.action = .redraw;
                if (effect == .preview) {
                    self.sliding = result.target;
                    if (!s.capture(route.?)) _ = self.reconcileSlider(model, true);
                } else if (result.target == self.sliding) {
                    self.sliding = null;
                    s.release();
                }
            }
            if (result.activated != null or result.changed != null or result.rejected != null) result.action = .redraw;
            return result;
        }

        // Move by one eligible control without wrapping or leaving the
        // column. Lists, editors and custom controls own their wheel events.
        fn wheelColumn(self: *Self, s: *scene.Scene, msg: scene.Routed) bool {
            const m = msg.event.mouse;
            if (m.kind != .press or s.captured_id != null) return false;
            const up = m.button == .wheel_up;
            if (!up and m.button != .wheel_down) return false;
            const control = self.controls[@intCast(msg.current)];
            const group_id = control.slot.column;
            if (group_id == 0 or (control.kind != .button and control.kind != .hint and control.kind != .checkbox and control.kind != .field)) return false;
            var anchor = msg.current;
            if (s.focused_id) |focused_id| {
                if (self.controls[@intCast(focused_id)].slot.column == group_id) anchor = focused_id;
            }
            var overflow = false;
            var found = false;
            var next: ?scene.Id = null;
            for (0..s.len) |i| {
                const r = s.regions[if (up) s.len - 1 - i else i];
                const slot = self.controls[@intCast(r.id)].slot;
                if (slot.column != group_id or r.hidden or r.disabled) continue;
                overflow = overflow or slot.offscreen;
                if (found and next == null and r.focusable) next = r.id;
                if (r.id == anchor) found = true;
            }
            return overflow and s.focus(next orelse return false);
        }

        fn selectText(self: *Self, model: anytype, s: *scene.Scene, msg: scene.Routed, result: *Result) bool {
            const m = msg.event.mouse;
            const ctrl = self.controls[@intCast(msg.current)];
            if (ctrl.kind != .field and !ctrl.kind.isPicker()) return false;
            if (m.kind == .press) {
                if (m.button != .left or msg.local.?.y != 0) return false;
            } else {
                const drag = self.drag_state orelse return false;
                if (drag.thumb_offset != null or self.captured_id != msg.current) return false;
                if (m.button != .left and !(m.kind == .release and m.button == .none)) return false;
            }
            const id = result.target.?;
            if (ctrl.kind == .field) {
                const state = binding(Field, model, id) catch return false;
                if (state.handle(msg.event) != .moved) return false;
            } else {
                const state = pickerBase(model, id, ctrl.kind) catch return false;
                // Compact layouts share the query row with a result and
                // possibly the summary. Only the query starts a text drag.
                const query_rect = state.query_pointer.area;
                if (m.kind == .press and (m.x < query_rect.x or m.x - query_rect.x >= query_rect.w)) return false;
                if (state.handle(msg.event) != .changed) return false;
            }
            if (m.kind == .press and s.capture(msg.current)) self.drag_state = .{ .bounds = msg.bounds };
            result.action = .redraw;
            return true;
        }

        // Only thumb drags capture the pointer. Track presses page exactly
        // like the keyboard, and never select the item behind the track.
        fn scroll(self: *Self, model: anytype, s: *scene.Scene, msg: scene.Routed, result: *Result) bool {
            const m = msg.event.mouse;
            const dragging = self.drag_state != null and self.drag_state.?.thumb_offset != null and self.captured_id == msg.current;
            if (m.kind != .press and !dragging) return false;
            const ctrl = self.controls[@intCast(msg.current)];
            if (!ctrl.kind.isPicker() and ctrl.kind != .list) return false;
            const id = result.target.?;
            const picker_state = if (ctrl.kind.isPicker()) pickerBase(model, id, ctrl.kind) catch return false else null;
            const inset: usize = @intFromBool(picker_state != null);
            const rows = ctrl.visible;
            const count = if (picker_state) |p| p.count else ctrl.count;
            // A filter edit clears the painted hit area until the next draw.
            if (picker_state) |p| if (p.area.h == 0 or !p.painted.scrollbar) return false;
            if (msg.bounds.w < 3 or rows == 0 or count <= rows) return false;
            const sel = if (picker_state) |p| &p.selection else binding(widgets.Selection, model, id) catch return false;
            const bar = widgets.Scrollbar.init(count, rows, sel.first).?;
            const y = msg.clamped.?.y -| inset;
            if (m.kind == .press) {
                const point = msg.local orelse return false;
                if (point.x != msg.bounds.w - 1 or point.y < inset or point.y - inset >= rows) return false;
                const page: isize = @intCast(rows);
                switch (m.button) {
                    .wheel_up => sel.move(-3, count),
                    .wheel_down => sel.move(3, count),
                    .left => {
                        if (y >= bar.top and y < bar.top + bar.thumb) {
                            if (bar.travel != 0 and s.capture(msg.current)) self.drag_state = .{ .thumb_offset = y - bar.top, .bounds = msg.bounds };
                            return true;
                        }
                        sel.move(if (y < bar.top) -page else page, count);
                    },
                    else => return false,
                }
            } else {
                if (m.button != .left and !(m.kind == .release and m.button == .none)) return false;
                const top = @min(bar.travel, y -| self.drag_state.?.thumb_offset.?);
                if (top == bar.top) return true;
                const visible_row = @min(sel.index -| sel.first, rows - 1);
                sel.first = bar.firstAt(top);
                sel.index = sel.first + visible_row;
            }
            if (picker_state) |p| {
                p.rejected = false;
                if (ctrl.kind == .multi_picker) (binding(MultiPicker, model, id) catch return false).range = null;
            }
            result.changed = id;
            result.action = .redraw;
            return true;
        }

        // A page key can arrive before a just-focused row has been painted.
        // Supply the measured height only while the widget handles this key.
        // Its previous viewport must remain intact for pointer hit testing.
        fn handleMeasured(state: anytype, height: *usize, ctrl: Control, ev: input.Event) @TypeOf(state.handle(ev)) {
            if (!ctrl.slot.offscreen or ev != .key or
                (ev.key.code != .page_up and ev.key.code != .page_down)) return state.handle(ev);
            const painted = height.*;
            height.* = ctrl.visible;
            defer height.* = painted;
            return state.handle(ev);
        }

        fn respond(self: *Self, model: anytype, id: Id, msg: scene.Routed, result: *Result) DrawError!void {
            const ev = msg.event;
            const ctrl = self.controls[Index.indexOf(id)];
            const plain = ev == .key and !ev.key.mods.alt and !ev.key.mods.ctrl;
            const enter = plain and !ev.key.mods.shift and ev.key.code == .enter;
            const click = ev == .mouse and ev.mouse.kind == .press and ev.mouse.button == .left;
            const pointer = if (ctrl.release) ev == .mouse and self.press.confirmed == msg.current else click;
            const activate = pointer or (ev == .key and ev.key.activates());
            if (activate and !ctrl.caption_visible) {
                result.rejected = id;
                result.action = .redraw;
                return;
            }
            switch (ctrl.kind) {
                .custom => {},
                .button, .hint => if (activate) {
                    result.activated = id;
                },
                .checkbox => if (activate) {
                    const checked = try binding(bool, model, id);
                    checked.* = !checked.*;
                    result.changed = id;
                },
                .slider => {
                    const state = try binding(Slider, model, id);
                    const effect = state.handle(ev);
                    if (effect == .ignored) return;
                    result.adjustment = effect;
                    if (effect == .changed) result.changed = id;
                    if (effect == .cancelled) result.cancelled = false;
                },
                .text_area => {
                    const state = try binding(TextArea, model, id);
                    // A modal, invalidation, Tab or a new press may have ended
                    // capture without routing a release to this editor.
                    if (ev == .mouse and ev.mouse.kind != .press and self.captured_id != msg.current) {
                        state.model.cancelDrag();
                        return;
                    }
                    // The editor tracks its painted origin and handles drags outside it.
                    switch (handleMeasured(state, &state.model.viewport.h, ctrl, ev) catch .rejected) {
                        .edited => result.changed = id,
                        .moved => result.action = .redraw,
                        .rejected => result.rejected = id,
                        .ignored => {},
                    }
                },
                .field => {
                    const state = try binding(Field, model, id);
                    // Only selectText owns captured mouse events. A stale release
                    // can otherwise arrive here after Tab or invalidation.
                    if (ev == .mouse) return;
                    const was_rejected = state.rejected;
                    switch (state.handle(ev)) {
                        .submitted => result.activated = id,
                        .edited => result.changed = id,
                        .moved => result.action = .redraw,
                        .rejected => result.rejected = id,
                        .cancelled => if (was_rejected) {
                            result.action = .redraw;
                        },
                        .ignored => {},
                    }
                },
                .picker => {
                    const state = try binding(Picker, model, id);
                    // Only selectText and scroll can own a drag.
                    if (ev == .mouse and ev.mouse.kind != .press) return;
                    switch (handleMeasured(state, &state.rows, ctrl, ev)) {
                        .changed => result.changed = id,
                        .chosen => result.activated = id,
                        .rejected => result.rejected = id,
                        .cancelled, .ignored => {},
                    }
                },
                .multi_picker => {
                    const state = try binding(MultiPicker, model, id);
                    if (ev == .mouse and ev.mouse.kind != .press) return;
                    switch (handleMeasured(state, &state.picker.rows, ctrl, ev)) {
                        .changed => {
                            // Escape first leaves review. The surrounding
                            // dialog must stay open for the restored query.
                            if (ev == .key and ev.key.code == .escape) result.cancelled = false;
                            result.changed = id;
                        },
                        .confirmed => result.activated = id,
                        .rejected => result.rejected = id,
                        .cancelled, .ignored => {},
                    }
                },
                .list, .tabs => {
                    if (ctrl.count == 0) return;
                    const sel = try binding(widgets.Selection, model, id);
                    const horizontal = ctrl.kind == .tabs;
                    const page: isize = @intCast(ctrl.visible);
                    if (enter) {
                        if (sel.index < ctrl.readable_first or sel.index >= ctrl.readable_end) {
                            result.rejected = id;
                            result.action = .redraw;
                            return;
                        }
                        result.activated = id;
                        return;
                    }
                    if (plain) switch (ev.key.code) {
                        .up => if (!horizontal) sel.move(-1, ctrl.count) else return,
                        .down => if (!horizontal) sel.move(1, ctrl.count) else return,
                        .left => if (horizontal) sel.move(-1, ctrl.count) else return,
                        .right => if (horizontal) sel.move(1, ctrl.count) else return,
                        .page_up => sel.move(-page, ctrl.count),
                        .page_down => sel.move(page, ctrl.count),
                        .home => sel.index = 0,
                        .end => sel.index = ctrl.count - 1,
                        else => return,
                    } else if (ev == .mouse and ev.mouse.kind == .press) switch (ev.mouse.button) {
                        .wheel_up => sel.move(if (horizontal) -1 else -3, ctrl.count),
                        .wheel_down => sel.move(if (horizontal) 1 else 3, ctrl.count),
                        .left => {
                            const p = msg.local orelse return;
                            const i = ctrl.first + if (horizontal) ((p.x + 1) * ctrl.visible - 1) / msg.bounds.w else p.y;
                            if (i >= ctrl.count) return;
                            sel.index = i;
                        },
                        else => return,
                    } else return;
                    result.changed = id;
                },
            }
        }
    };
}

const TestId = enum { query, group, save, done, menu, other, status, cancel };
const TestUI = UI(TestId);
const TestModel = struct {
    query: Field,
    group: widgets.Selection = .{},
    menu: widgets.Selection = .{},
    done: bool = false,
    other: Picker,
};

test "view binds model state, routes Tab, keyboard activation and atomic paste" {
    var grid = try core.Grid.init(std.testing.allocator, 41, 12);
    defer grid.deinit();
    const labels = &.{ "One", "Two", "Three" };
    var storage: Picker.Storage(3, 20) = undefined;
    var bytes: [40]u8 = undefined;
    var m = TestModel{ .query = Field.init(&bytes), .other = try storage.init(labels) };
    var v = TestUI{};
    v.draw(&m, grid.canvas(), TestUI.column(.{}, &.{
        TestUI.field(.query, "Search"),
        TestUI.checkbox(.done, "Complete"),
        TestUI.tabs(.group, labels),
        TestUI.list(.menu, labels),
        TestUI.picker(.other),
        TestUI.button(.save, "Save"),
    }));
    try std.testing.expect(v.last_error == null);
    try std.testing.expect(v.focused() == .query);
    try std.testing.expect(pasteInto(&v, &m, "水").changed == .query);
    try std.testing.expect(pasteInto(&v, &m, "012345678901234567890").rejected == .query);
    try std.testing.expectEqualStrings("水", m.query.value());
    try std.testing.expect(v.handle(&m, mouseEvent(1, 0, .left)).action == .redraw);
    try std.testing.expect(m.query.editor.cursor == 0);
    try std.testing.expect(v.handle(&m, keyEvent(.right)).action == .redraw and m.query.editor.cursor == 3);
    try std.testing.expect(v.handle(&m, keyEvent(.left)).action == .redraw);
    try std.testing.expect(v.handle(&m, keyEvent(.delete)).changed == .query);
    try std.testing.expectEqualStrings("", m.query.value());
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == .query);
    try std.testing.expect(v.handle(&m, keyEvent(.tab)).action == .redraw);
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).changed == .done and m.done);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.handle(&m, keyEvent(.right)).changed == .group and m.group.index == 1);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.handle(&m, keyEvent(.down)).changed == .menu and m.menu.index == 1);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(pasteInto(&v, &m, "wo").changed == .other);
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == .other and m.other.selected() == 1);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == .save);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.focused() == .query);
}

fn keyEvent(code: input.Code) input.Event {
    return .{ .key = .{ .code = code } };
}
fn mouseEvent(x: usize, y: usize, button: input.MouseButton) input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .kind = .press, .button = button } };
}
fn pasteInto(v: *TestUI, model: anytype, bytes: Text) TestUI.Result {
    _ = v.handle(model, .paste_begin);
    for (bytes) |b| _ = v.handle(model, .{ .paste_byte = b });
    return v.handle(model, .paste_end);
}

test "shortcuts require a control and remain active inside a form row" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 40, 6);
    defer grid.deinit();
    const c = grid.canvas();
    var v = V{};
    var bytes: [20]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    const name = V.field(.query, "Name");
    const misplaced = V.formRow(.{ .label = "Name" }, &name).shortcut('n');
    const alt_n = input.Event{ .key = .{ .code = .char, .cp = 'n', .mods = .{ .alt = true } } };
    const good = V.formRow(.{ .label = "Name" }, &name.shortcut('n'));
    try v.tryDraw(&m, c, V.column(.{}, &.{ V.button(.cancel, "Back"), good }), null);
    try t.expect(v.focused() == .cancel and v.handle(&m, alt_n).target == .query);
    try t.expect(v.focused() == .query);
    try t.expectError(error.InvalidControl, v.tryDraw(&m, c, V.column(.{}, &.{
        V.button(.save, "Remove").shortcut('n'), misplaced,
    }), null));
    try t.expect(v.handle(&m, alt_n).activated == null);
    try t.expectError(error.InvalidControl, v.tryDraw(&m, c, V.text("Name").shortcut('n'), null));
}

test "view traps modal shortcuts, clicks and Tab, and restores focus by ID" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 45, 12);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    const c = grid.canvas();
    const root = V.column(.{}, &.{
        V.button(.save, "Save").shortcut('s'), V.button(.done, "Done").disabled(true), V.button(.menu, "More"),
    });
    const dialog = V.Dialog{ .title = "Confirm", .body = V.row(.{}, &.{ V.button(.status, "OK"), V.button(.cancel, "Cancel") }) };
    const back = input.Event{ .key = .{ .code = .tab, .mods = .{ .shift = true } } };
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 's', .mods = .{ .alt = true } } };
    v.draw(&m, c, root);
    try expect(v.focused() == .save and !v.focus(.done));
    try expect(v.neighbor(.down) == .menu and !v.moveFocus(.up));
    try expect(v.handle(&m, keyEvent(.down)).action == .ignore and v.focused() == .save);
    try expect(v.handle(&m, mouseEvent(0, 1, .left)).activated == null);
    try expect(v.handle(&m, back).action == .redraw and v.focused() == .menu);
    v.drawModal(&m, c, root, dialog);
    try expect(v.modalActive() and v.focused() == .status);
    try expect(v.neighbor(.right) == .cancel and v.neighbor(.down) == null);
    try expect(v.moveFocus(.right) and v.focused() == .cancel);
    try expect(!v.moveFocus(.right) and v.moveFocus(.left) and v.focused() == .status);
    try expect(v.handle(&m, shortcut).activated == null);
    try expect(v.handle(&m, mouseEvent(0, 0, .left)).target == null);
    try expect(v.handle(&m, back).action == .redraw and v.focused() == .cancel);
    v.drawModal(&m, c, root, dialog);
    try expect(v.focused() == .cancel and v.handle(&m, keyEvent(.escape)).cancelled);
    v.draw(&m, c, root);
    try expect(!v.modalActive() and v.focused() == .menu);
    try expect(v.handle(&m, shortcut).activated == .save and v.focused() == .save);
    v.draw(&m, c, V.button(.menu, "Only"));
    try expect(v.focused() == .menu);
}

test "view routes clicks to painted tabs and list rows with nested offsets" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 38, 10);
    defer grid.deinit();
    var v = V{};
    var m = struct { group: widgets.Selection = .{}, menu: widgets.Selection = .{} }{};
    const labels = &.{ "red", "green", "blue", "white", "black" };
    const root = V.panel("Choice", &.{ V.tabs(.group, labels), V.list(.menu, labels) });
    const c = grid.canvas().view(.{ .x = 2, .y = 2, .w = 27, .h = 5 });
    v.draw(&m, c, root);
    try expect(v.handle(&m, mouseEvent(10, 3, .left)).changed == .group and m.group.index == 0);
    try expect(v.handle(&m, mouseEvent(11, 3, .left)).changed == .group and m.group.index == 1);
    _ = v.handle(&m, keyEvent(.end));
    v.draw(&m, c, root);
    try expect(v.handle(&m, mouseEvent(3, 3, .left)).changed == .group and m.group.index == 2);
    try expect(v.handle(&m, mouseEvent(4, 5, .left)).changed == .menu and m.menu.index == 1);
    try expect(v.handle(&m, mouseEvent(4, 4, .wheel_down)).changed == .menu and m.menu.index == 4);
    v.draw(&m, c, root);
    try expect(v.handle(&m, mouseEvent(3, 4, .left)).changed == .menu and m.menu.index == 3);
    try expect(v.handle(&m, mouseEvent(27, 4, .left)).changed == .menu and m.menu.index == 1);
    try expect(v.handle(&m, mouseEvent(28, 4, .left)).target == null);
}

test "view custom paint inherits theme, captures drag and adapts to stacking" {
    const V = TestUI;
    const expect = std.testing.expect;
    const Probe = struct {
        calls: usize = 0,
        fn render(self: *@This(), c: Canvas, t: Theme, active: bool) void {
            self.calls += 1;
            c.put(0, 0, if (active) 'X' else '-', .{ .fg = t.accent });
        }
    };
    var grid = try core.Grid.init(std.testing.allocator, 30, 6);
    defer grid.deinit();
    var probe = Probe{};
    var v = V{};
    var m = struct {}{};
    var nodes = [_]V.Node{ V.custom(.status, &probe, Probe.render).percent(50), V.button(.save, "Save") };
    const root = V.row(.{ .stack_below = 25 }, &nodes).themed(.{ .accent = 0x123456 });
    v.draw(&m, grid.canvas(), root);
    try expect(probe.calls == 1 and grid.cells[0].cp == 'X' and grid.cells[0].style.fg == 0x123456);
    const press = v.handle(&m, mouseEvent(14, 2, .left));
    try expect(press.route(.status).?.local.?.x == 14 and press.route(.save) == null);
    var drag = mouseEvent(29, 3, .left);
    drag.mouse.kind = .move;
    const moved = v.handle(&m, drag);
    try expect(moved.target == .status and moved.routed.?.local == null and moved.routed.?.clamped.?.x == 14);
    drag.mouse.kind = .release;
    _ = v.handle(&m, drag);
    try expect(v.handle(&m, mouseEvent(15, 2, .left)).activated == .save);
    v.draw(&m, grid.canvas().view(.{ .w = 24, .h = 6 }), root);
    try expect(probe.calls == 2 and grid.cells[0].cp == '-');
    try expect(v.handle(&m, mouseEvent(1, 3, .left)).activated == .save);
}

test "view validation fails closed on duplicate IDs, unusable bindings, cycles and large trees" {
    const V = TestUI;
    const expectError = std.testing.expectError;
    var grid = try core.Grid.init(std.testing.allocator, 16, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var v = V{};
    var m = struct {}{};
    const save_button = V.button(.save, "Save").shortcut('s');
    v.draw(&m, c, save_button);
    const before = grid.cells[0];
    try expectError(error.DuplicateId, v.tryDraw(&m, c, V.column(.{}, &.{ save_button, V.button(.save, "Save") }), null));
    try std.testing.expect(before.eql(grid.cells[0]) and v.focused() == null);
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try expectError(error.DuplicateShortcut, v.tryDraw(&m, c, V.row(.{}, &.{ save_button, V.button(.done, "Done").shortcut('s') }), null));
    try expectError(error.MissingState, v.tryDraw(&m, c, V.field(.query, "Find"), null));
    var cycle: [1]V.Node = undefined;
    cycle[0] = V.column(.{}, &cycle);
    try expectError(error.TooDeep, v.tryDraw(&m, c, cycle[0], null));
    const wide = [_]V.Node{V.spacer()} ** (max_children + 1);
    try expectError(error.TooManyChildren, v.tryDraw(&m, c, V.row(.{}, &wide), null));
    const many = [_]V.Node{V.row(.{}, wide[0..max_children])} ** max_children;
    try expectError(error.TooManyNodes, v.tryDraw(&m, c, V.column(.{}, &many), null));
    v.draw(&m, c, save_button);
    try std.testing.expect(v.last_error == null and v.handle(&m, keyEvent(.enter)).activated == .save);
}

test "view rejects a paste that loses its owner across frames and maps unsorted sparse tags" {
    const V = UI(enum(u8) { name = 1, open = 7, save = 3 });
    var grid = try core.Grid.init(std.testing.allocator, 30, 6);
    defer grid.deinit();
    var bytes: [20]u8 = undefined;
    var m = struct { name: Field }{ .name = Field.init(&bytes) };
    var v = V{};
    const c = grid.canvas();
    const form = V.column(.{}, &.{ V.field(.name, "Name"), V.button(.open, "Open"), V.button(.save, "Save") });
    v.draw(&m, c, form);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'A' });
    v.draw(&m, c, V.text("Enlarge"));
    _ = v.handle(&m, .{ .paste_byte = 'B' });
    v.draw(&m, c, form);
    _ = v.handle(&m, .{ .paste_byte = 'C' });
    try std.testing.expect(v.handle(&m, .paste_end).rejected == .name);
    try std.testing.expect(m.name.value().len == 0 and !m.name.paste.active);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'X' });
    v.draw(&m, c, form);
    try std.testing.expect(v.handle(&m, .paste_end).changed == .name);
    try std.testing.expectEqualStrings("X", m.name.value());
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.focused() == .open);
}

test "wide or translated tabs remain distinct when the strip gains a slot" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 84, 6);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = TestUI{};
    for (&[_][3]Text{
        .{ "請求書作成", "請求書履歴", "設定" },
        .{ "Account US", "Account UK", "More" },
    }) |*labels| {
        const root = TestUI.tabs(.menu, labels);
        for (23..81) |w| {
            const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = w, .h = 1 });
            m.menu = .{};
            const count: usize = if (w < 33) 2 else 3;
            v.draw(&m, c, root);
            for (0..count) |i| {
                const start = i * w / count;
                const end = (i + 1) * w / count;
                const label = labels[i];
                var x = start + (end - start - unicode.width(label)) / 2;
                var rest = label;
                while (unicode.next(rest)) |glyph| {
                    try t.expectEqual(glyph.cp, c.get(x, 0).cp);
                    x += glyph.width;
                    rest = rest[glyph.len..];
                }
                try t.expect(x < end and c.get(x, 0).cp == ' ');
                for (start..end) |col| {
                    _ = v.handle(&m, mouseEvent(2 + col, 1, .left));
                    try t.expectEqual(i, m.menu.index);
                }
            }
            _ = v.handle(&m, keyEvent(.home));
            for (0..labels.len) |i| {
                v.draw(&m, c, root);
                try t.expectEqual(i, m.menu.index);
                try t.expect(i >= m.menu.first and i < m.menu.first + count);
                try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
                _ = v.handle(&m, keyEvent(.right));
            }
        }
    }
}

test "tab page measures the fitted window for any cursor and scroll offset" {
    const t = std.testing;
    const labels = [_]Text{ "First", "文字幅", "e\u{301}", "東京駅に集合", "👍", "A", "This tab is unusually long", "B", "Last" };
    for (0..labels.len + 2) |index| {
        for (0..labels.len + 2) |start| {
            const sel = widgets.Selection{ .index = index, .first = start };
            for (1..160) |width| {
                const limit = @min(labels.len, @max(1, width / 8));
                var expected = limit;
                while (expected > 2) : (expected -= 1) {
                    var window = sel;
                    window.fit(labels.len, expected);
                    var fits = true;
                    for (labels[window.first..][0..expected]) |caption| {
                        if (unicode.width(caption) >= width / expected) fits = false;
                    }
                    if (fits) break;
                }
                try t.expectEqual(expected, tabPage(&labels, sel, width));
            }
        }
    }
}

test "disabled selection is visible when focus moves and the marker does not fit" {
    const t = std.testing;
    const V = TestUI;
    const labels = &.{ "個人", "法人", "全社" };
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    var model = struct {
        group: widgets.Selection = .{ .index = 1 },
        menu: widgets.Selection = .{ .index = 1 },
    }{};
    var sys = System{};
    var ui = V{ .system = &sys };
    const node = V.column(.{}, &.{
        V.tabs(.group, labels).disabled(true),
        V.row(.{}, &.{V.list(.menu, labels).width(.{ .fixed = 5 }).disabled(true)}).fixed(3),
        V.button(.save, "Save"),
    });
    for (std.enums.values(design.Preset)) |preset| {
        sys.theme = design.preset(preset);
        const c = grid.canvas();
        ui.draw(&model, c, node);
        try t.expect(ui.focused() == .save);
        for ([_]core.Style{ c.get(12, 0).style, c.get(0, 2).style }) |s|
            try t.expect(s.attrs.underline and !s.attrs.reverse);
        try t.expect(!c.get(2, 0).style.attrs.underline and !c.get(0, 1).style.attrs.underline);
        _ = ui.handle(&model, mouseEvent(1, 0, .left));
        _ = ui.handle(&model, mouseEvent(1, 1, .wheel_down));
        try t.expect(ui.focused() == .save and model.group.index == 1 and model.menu.index == 1);
    }
}

test "tabs require a readable selection across resize, clicks and batched navigation" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 17, 1);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = TestUI{};
    const root = TestUI.tabs(.menu, &.{ "削除", "Save", "\u{200b}", "　" }).shortcut('m');
    const c = grid.canvas();
    const enter = keyEvent(.enter);
    const one = c.view(.{ .w = 1, .h = 1 });
    v.draw(&m, one, root);
    try t.expect(v.handle(&m, enter).rejected == .menu and v.focused() == .menu);
    v.draw(&m, c.view(.{ .w = 2, .h = 1 }), root);
    try t.expect(c.get(0, 0).cp == '削' and v.handle(&m, enter).activated == .menu);
    _ = v.handle(&m, keyEvent(.right));
    v.draw(&m, one, root);
    try t.expect(c.get(0, 0).cp == 'S' and v.handle(&m, enter).activated == .menu);
    _ = v.handle(&m, keyEvent(.right));
    try t.expect(v.handle(&m, enter).rejected == .menu);
    v.draw(&m, c, root);
    _ = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'm', .mods = .{ .alt = true } } });
    try t.expect(v.handle(&m, enter).rejected == .menu);
    _ = v.handle(&m, mouseEvent(16, 0, .left));
    try t.expect(m.menu.index == 2 and v.handle(&m, enter).rejected == .menu);
    _ = v.handle(&m, keyEvent(.end));
    v.draw(&m, c, root);
    try t.expect(v.handle(&m, enter).rejected == .menu);

    // A 17-cell strip has eight cells on the left and nine on the right.
    m.menu = .{};
    const pair = TestUI.tabs(.menu, &.{ "       海", "       海" });
    v.draw(&m, c, pair);
    try t.expect(v.handle(&m, enter).rejected == .menu);
    _ = v.handle(&m, mouseEvent(8, 0, .left));
    v.draw(&m, c, pair);
    try t.expect(c.get(15, 0).cp == '海' and v.handle(&m, enter).activated == .menu);
}

test "narrow lists preserve wide labels and block Enter on unreadable rows" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 6, 3);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = TestUI{};
    const root = TestUI.list(.menu, &.{ "東京", "大阪", "A" });
    const c = grid.canvas();
    v.draw(&m, c.view(.{ .w = 5, .h = 2 }), root); // Four cells plus scrollbar.
    try t.expect(c.get(0, 0).cp == '東' and c.get(2, 0).cp == '京');
    _ = v.handle(&m, keyEvent(.down));
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
    v.draw(&m, c.view(.{ .w = 2, .h = 3 }), root);
    try t.expect(c.get(0, 1).cp == '大');
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
    const narrow = c.view(.{ .w = 1, .h = 3 });
    v.draw(&m, narrow, root);
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .menu);
    try t.expect(v.focused() == .menu);
    _ = v.handle(&m, keyEvent(.down));
    v.draw(&m, narrow, root);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
    _ = v.handle(&m, keyEvent(.up));
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .menu);
    v.draw(&m, c, root);
    try t.expect(c.get(0, 1).cp == '›' and c.get(1, 1).cp == '大');
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);

    // A jump beyond the checked pages needs one more draw.
    const one = c.view(.{ .w = 6, .h = 1 });
    _ = v.handle(&m, keyEvent(.home));
    v.draw(&m, one, root);
    _ = v.handle(&m, keyEvent(.end));
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .menu);
    v.draw(&m, one, root);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
}

test "view invalidation blocks stale list submissions until the next draw" {
    const V = TestUI;
    var grid = try core.Grid.init(std.testing.allocator, 30, 5);
    defer grid.deinit();
    var v = V{};
    var m = struct { menu: widgets.Selection = .{} }{};
    const c = grid.canvas();
    v.draw(&m, c, V.column(.{}, &.{ V.button(.save, "Save").shortcut('s'), V.list(.menu, &.{ "A", "B" }) }));
    try std.testing.expect(v.focus(.menu));
    _ = v.handle(&m, keyEvent(.end));
    try std.testing.expect(m.menu.index == 1);
    try std.testing.expect(v.invalidate() == .redraw);
    _ = v.handle(&m, keyEvent(.tab));
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try std.testing.expect(v.handle(&m, mouseEvent(0, 0, .left)).activated == null);
    try std.testing.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 's', .mods = .{ .alt = true } } }).activated == null);
    v.draw(&m, c, V.column(.{}, &.{ V.button(.save, "Save"), V.list(.menu, &.{"A"}) }));
    try std.testing.expect(v.focused() == .menu and m.menu.index == 0);
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
}

test "mono Tab moves reverse video while unfocused selections stay underlined" {
    const V = TestUI;
    const expect = std.testing.expect;
    var renderer = try @import("renderer.zig").Renderer.init(std.testing.allocator, 16, 8);
    defer renderer.deinit();
    renderer.setMode(.mono);
    const c = renderer.canvas();
    const labels = &.{ "海", "Bay" };
    var storage: Picker.Storage(2, 12) = undefined;
    var bytes: [24]u8 = undefined;
    var m = TestModel{ .query = Field.init(&bytes), .other = try storage.init(labels) };
    const root = V.column(.{}, &.{
        V.button(.save, "Save"),
        V.checkbox(.done, "Done"),
        V.tabs(.group, labels),
        V.list(.menu, labels).fixed(2),
        V.picker(.other).fixed(3),
    });
    var v = V{};
    var buffer: [1024]u8 = undefined;
    for ([_]usize{ 0, 1, 2, 3, 5 }) |focus_row| {
        v.draw(&m, c, root);
        for (0..8) |y| {
            const attrs = c.get(0, y).style.attrs;
            const focused = y == focus_row or (y == 6 and focus_row == 5);
            try expect(attrs.reverse == focused);
            try expect(attrs.underline == (!focused and (y == 2 or y == 3 or y == 6)));
        }
        var out = std.io.fixedBufferStream(&buffer);
        _ = try renderer.present(out.writer());
        const ansi = out.getWritten();
        try expect(std.mem.indexOf(u8, ansi, ";7m") != null);
        if (focus_row == 0) try expect(std.mem.indexOf(u8, ansi, ";4m") != null);
        try expect(std.mem.indexOf(u8, ansi, "38;") == null and std.mem.indexOf(u8, ansi, "48;") == null);
        _ = v.handle(&m, keyEvent(.tab));
    }
    const empty = V.column(.{}, &.{ V.tabs(.group, &.{}), V.list(.menu, &.{}) });
    v.draw(&m, c, empty);
    try expect(c.get(0, 0).style.attrs.reverse);
    _ = v.handle(&m, keyEvent(.tab));
    v.draw(&m, c, empty);
    try expect(!c.get(0, 0).style.attrs.reverse and c.get(0, 1).style.attrs.reverse);
}

test "text area edits without submission, traverses focus and rejects displaced paste" {
    const V = UI(enum { body, save });
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 20, 5);
    defer grid.deinit();
    var m = struct { body: TextArea }{ .body = try TextArea.init(std.testing.allocator, "a", 5) };
    defer m.body.deinit();
    var v = V{};
    const root = V.column(.{}, &.{ V.textArea(.body).shortcut('b'), V.button(.save, "Save") });
    v.draw(&m, grid.canvas(), root);
    try expect(v.focused() == .body);
    const newline = v.handle(&m, keyEvent(.enter));
    try expect(newline.changed == .body and newline.activated == null);
    try std.testing.expectEqualStrings("a\n", m.body.text());
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'x' });
    _ = v.handle(&m, keyEvent(.tab));
    try expect(v.focused() == .save);
    _ = v.handle(&m, .{ .key = .{ .code = .tab, .mods = .{ .shift = true } } });
    try expect(v.focused() == .body);
    _ = v.handle(&m, .{ .paste_byte = 'y' });
    try expect(v.handle(&m, .paste_end).rejected == .body and !m.body.paste.active);
    try std.testing.expectEqualStrings("a\n", m.body.text());
    try expect(v.focus(.save));
    const shortcut = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'b', .mods = .{ .alt = true } } });
    try expect(shortcut.activated == null and v.focused() == .body);
    _ = v.handle(&m, .paste_begin);
    for ("b\rc") |b| try expect(v.handle(&m, .{ .paste_byte = b }).action == .ignore);
    v.draw(&m, grid.canvas(), root);
    try std.testing.expectEqualStrings("a\n", m.body.text());
    try expect(v.handle(&m, .paste_end).changed == .body);
    try expect(v.handle(&m, keyEvent(.enter)).rejected == .body);
    try std.testing.expectEqualStrings("a\nb\nc", m.body.text());
    const move = v.handle(&m, keyEvent(.left));
    try expect(move.action == .redraw and move.changed == null and m.body.state().column == 0);
}

test "text area uses absolute coordinates and captures selection outside the panel" {
    const V = UI(enum { body, save });
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 10);
    defer grid.deinit();
    var body = try TextArea.init(std.testing.allocator, "abc\ndef", 20);
    defer body.deinit();
    var m = struct { body: *TextArea }{ .body = &body };
    var v = V{};
    const c = grid.canvas().view(.{ .x = 4, .y = 2, .w = 16, .h = 6 });
    v.draw(&m, c, V.panel("Draft", &.{ V.button(.save, "Save"), V.textArea(.body) }));
    try expect(v.focused() == .save);
    _ = v.handle(&m, mouseEvent(6, 5, .left));
    try expect(v.focused() == .body and body.state().row == 1 and body.state().column == 1);
    var drag = mouseEvent(0, 4, .left);
    drag.mouse.kind = .move;
    try expect(v.handle(&m, drag).target == .body);
    const range = body.state().selection;
    try std.testing.expectEqualStrings("abc\nd", body.text()[range.start..range.end]);
    drag.mouse.kind = .release;
    try expect(v.handle(&m, drag).target == .body and v.captured_id == null);
}

test "view keeps the focused field usable as a fixed sidebar stacks" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 60, 10);
    defer grid.deinit();
    var bytes: [32]u8 = undefined;
    var m = struct { menu: widgets.Selection = .{}, query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    const root = V.row(.{ .stack_below = 48, .gap = 1 }, &.{
        V.list(.menu, &.{ "One", "Two" }).width(.{ .fixed = 24 }).height(.{ .percent = 30 }),
        V.field(.query, "Search"),
    });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try expect(v.handle(&m, mouseEvent(25, 0, .left)).target == .query);
    v.draw(&m, c.view(.{ .w = 32, .h = 10 }), root);
    try expect(v.focused() == .query);
    try expect(v.handle(&m, mouseEvent(31, 3, .left)).target == .query);
    try expect(pasteInto(&v, &m, "水").changed == .query);
    try expect(v.handle(&m, mouseEvent(31, 1, .left)).target == .menu);
    _ = v.handle(&m, keyEvent(.tab));
    v.draw(&m, c, root);
    try expect(v.focused() == .query and grid.cells[25].cp == '水');
}

test "view fits label and controls in glyph cells and preserves padding when stacked" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 6);
    defer grid.deinit();
    var m = struct { done: bool = false }{};
    var v = V{};
    const root = V.row(.{ .stack_below = 18 }, &.{
        V.text("e\u{301}水").fit(),
        V.checkbox(.done, "OK").fit().padding(1, 0),
        V.button(.save, "保存").padding(0, 1).fit(),
        V.button(.cancel, "Cancel"),
    });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try expect(grid.cells[1].cp == '水' and grid.cells[4].cp == '[');
    try expect(v.handle(&m, mouseEvent(9, 0, .left)).changed == .done);
    try expect(v.handle(&m, mouseEvent(10, 0, .left)).target == null);
    try expect(v.handle(&m, mouseEvent(16, 2, .left)).activated == .save);
    try expect(v.handle(&m, mouseEvent(17, 2, .left)).activated == .cancel);
    v.draw(&m, c.view(.{ .w = 12, .h = 6 }), root);
    try expect(v.handle(&m, mouseEvent(11, 3, .left)).activated == .save);
    try expect(v.handle(&m, mouseEvent(11, 5, .left)).activated == .cancel);
    v.draw(&m, c, V.column(.{}, &.{
        V.paragraph("水水水\r\nA").fit().padding(13, 0),
        V.button(.save, "OK"),
    }));
    try expect(grid.cells[2 * 30 + 13].cp == 'A');
    try expect(v.handle(&m, mouseEvent(0, 3, .left)).activated == .save);
}

test "view rejects a field or picker paste interrupted by terminal blur" {
    var storage: Picker.Storage(2, 8) = undefined;
    var bytes: [16]u8 = undefined;
    var m = TestModel{ .query = Field.init(&bytes), .other = try storage.init(&.{ "x", "y" }) };
    var v = TestUI{};
    var grid = try core.Grid.init(std.testing.allocator, 20, 4);
    defer grid.deinit();
    const root = TestUI.column(.{}, &.{ TestUI.field(.query, ""), TestUI.picker(.other) });
    v.draw(&m, grid.canvas(), root);
    inline for (.{ .query, .other }) |id| {
        try std.testing.expect(v.focus(id));
        _ = v.handle(&m, .paste_begin);
        _ = v.handle(&m, .{ .paste_byte = 'x' });
        _ = v.handle(&m, .{ .focus = false });
        v.draw(&m, grid.canvas(), root);
        _ = v.handle(&m, .{ .focus = true });
        _ = v.handle(&m, .{ .paste_byte = 'y' });
        try std.testing.expect(v.handle(&m, .paste_end).rejected == id);
        try std.testing.expect(m.query.value().len == 0 and m.other.query().len == 0);
    }
    try std.testing.expect(v.handle(&m, keyEvent(.enter)).rejected == .other);
    try std.testing.expect(pasteInto(&v, &m, "y").changed == .other and m.other.selected() == 1);
}

test "text area ignores a stale drag after Tab moves focus" {
    const V = UI(enum { body, save });
    var grid = try core.Grid.init(std.testing.allocator, 30, 4);
    defer grid.deinit();
    var m = struct { body: TextArea }{ .body = try TextArea.init(std.testing.allocator, "abcdef", 16) };
    defer m.body.deinit();
    var v = V{};
    v.draw(&m, grid.canvas(), V.column(.{}, &.{ V.textArea(.body), V.button(.save, "Save") }));
    _ = v.handle(&m, mouseEvent(1, 0, .left));
    _ = v.handle(&m, keyEvent(.tab));
    var end = mouseEvent(5, 0, .left);
    end.mouse.kind = .release;
    _ = v.handle(&m, end);
    try std.testing.expect(v.focused() == .save and m.body.state().column == 1);
}

test "scrollbar jumps one page and captures a nested drag without activating a row" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 16);
    defer grid.deinit();
    var m = struct { menu: widgets.Selection = .{ .index = 1 } }{};
    var v = V{};
    const labels = [_]Text{"file"} ** 18;
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 12, .h = 9 });
    const root = V.panel("Files", &.{ V.list(.menu, &labels), V.button(.save, "Save") });
    v.draw(&m, c, root);
    try expect(v.focus(.save));
    // Six visible rows. The thumb occupies rows 2 and 3.
    const jump = v.handle(&m, mouseEvent(12, 7, .left));
    try expect(jump.changed == .menu and jump.activated == null and m.menu.index == 7 and v.focused() == .menu);
    _ = v.handle(&m, keyEvent(.home));
    _ = v.handle(&m, keyEvent(.down));
    v.draw(&m, c, root);
    const press = v.handle(&m, mouseEvent(12, 3, .left));
    try expect(press.changed == null and press.activated == null and v.captured_id != null);
    var drag = mouseEvent(0, 5, .left);
    drag.mouse.kind = .move;
    try expect(v.handle(&m, drag).changed == .menu and m.menu.first == 6 and m.menu.index == 7);
    v.draw(&m, c, root);
    try expect(grid.canvas().get(12, 4).cp == '┃');
    drag.mouse.kind = .release;
    drag.mouse.y = 8;
    const end = v.handle(&m, drag);
    try expect(end.changed == .menu and end.activated == null and v.captured_id == null);
    try expect(m.menu.first == 12 and m.menu.index == 13);
    try expect(v.handle(&m, keyEvent(.enter)).activated == .menu);
}

test "picker dispatch and inspector agree on the last cell of a single result row" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 16, 6);
    defer grid.deinit();
    var storage = MultiPicker.Storage(3, 8){};
    var m = struct { other: MultiPicker }{ .other = try storage.init(&.{ "abcd", "efgh", "ijkl" }) };
    var recorder = inspection.Recorder(1){};
    var v = TestUI{ .inspector = recorder.sink() };
    const root = TestUI.picker(.other);
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 10, .h = 4 });
    const press = mouseEvent(11, 2, .left);
    v.draw(&m, c, root);
    try t.expect(recorder.output.records()[0].picker.?.results.w == 9);
    _ = v.handle(&m, press);
    try t.expect(v.captured() == .other and m.other.total == 0);
    v.draw(&m, c.view(.{ .w = 10, .h = 3 }), root);
    try t.expect(v.captured() == null);
    try t.expectEqual(core.Rect{ .x = 2, .y = 2, .w = 10, .h = 1 }, recorder.output.records()[0].picker.?.results);
    try t.expect(c.get(9, 1).cp == 'd');
    try t.expect(v.handle(&m, press).changed == .other and m.other.isChecked(0));
    try t.expect(v.handle(&m, mouseEvent(11, 2, .wheel_down)).changed == .other);
    try t.expect(m.other.picker.selected() == 2 and m.other.total == 1);
}

test "picker thumb uses result rows only and loses capture on blur" {
    const V = TestUI;
    const expect = std.testing.expect;
    const labels = [_]Text{"result"} ** 16;
    var storage: Picker.Storage(labels.len, 8) = undefined;
    var m = struct { other: Picker }{ .other = try storage.init(&labels) };
    var grid = try core.Grid.init(std.testing.allocator, 20, 6);
    defer grid.deinit();
    var v = V{};
    const c = grid.canvas();
    const root = V.picker(.other);
    v.draw(&m, c, root);
    _ = v.handle(&m, mouseEvent(19, 1, .left));
    var drag = mouseEvent(0, 5, .left);
    drag.mouse.kind = .move;
    const result = v.handle(&m, drag);
    try expect(result.changed == .other and result.activated == null and m.other.selected() == 11);
    v.draw(&m, c, root);
    _ = v.handle(&m, .{ .focus = false });
    drag.mouse.y = 0;
    try expect(v.handle(&m, drag).changed == null and m.other.selected() == 11);
    try expect(v.handle(&m, mouseEvent(19, 1, .wheel_up)).changed == null and m.other.selected() == 11);
    _ = v.handle(&m, .{ .focus = true });
    try expect(v.handle(&m, keyEvent(.enter)).activated == .other and m.other.selected() == 11);
    try expect(v.handle(&m, mouseEvent(19, 1, .wheel_up)).changed == .other and m.other.selected() == 8);
    _ = v.handle(&m, mouseEvent(19, 5, .left));
    try expect(v.captured_id != null);
    try expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'r' } }).changed == .other);
    try expect(v.captured_id == null);
    try expect(v.handle(&m, mouseEvent(19, 5, .left)).changed == null and m.other.selected() == 0);
}

test "a hidden multi picker keeps its checks but cannot confirm them before being revealed" {
    const t = std.testing;
    const V = TestUI;
    var storage: MultiPicker.Storage(2, 16) = .{};
    var model = struct { other: MultiPicker }{ .other = try storage.init(&.{ "first", "second" }) };
    var grid = try core.Grid.init(t.allocator, 32, 7);
    defer grid.deinit();
    var v = V{};
    var window = Scroll{};
    const root = V.scrollColumn(&window, .{}, &.{
        V.button(.save, "Save").fixed(1),
        V.picker(.other).fixed(5),
    });
    try t.expect(model.other.setChecked(1, true));
    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(model.other.confirmation() == .checked);
    const narrow = grid.canvas().view(.{ .w = 32, .h = 1 });
    try v.tryDraw(&model, narrow, root, null);
    try t.expect(model.other.confirmation() == .too_small);
    _ = v.handle(&model, keyEvent(.tab));
    try t.expect(v.handle(&model, keyEvent(.enter)).activated == null);
    try v.tryDraw(&model, grid.canvas(), root, null);
    try t.expect(model.other.confirmation() == .checked and model.other.isChecked(1));
    try t.expect(v.handle(&model, keyEvent(.enter)).activated == .other);
}

test "offscreen lists and tabs fit new data before batched focus and Enter" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 12, 2);
    defer grid.deinit();
    const labels = [_]Text{ "one", "two", "three", "four" };
    const narrow = grid.canvas().view(.{ .w = 12, .h = 1 });
    const back = input.Event{ .key = .{ .code = .tab, .mods = .{ .shift = true } } };
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 'm', .mods = .{ .alt = true } } };
    for ([_]bool{ false, true }) |tabs| {
        for ([_]input.Event{ keyEvent(.tab), back, shortcut }, [_]usize{ 1, 2, 0 }) |focus_event, count| {
            var m = struct { menu: widgets.Selection = .{} }{};
            var v = V{};
            var window = Scroll{};
            var children = [_]V.Node{
                V.button(.save, "Save"),
                if (tabs) V.tabs(.menu, &labels) else V.list(.menu, &labels),
            };
            const root = V.scrollColumn(&window, .{}, &children);
            try v.tryDraw(&m, grid.canvas(), root, null);
            _ = v.handle(&m, keyEvent(.tab));
            _ = v.handle(&m, keyEvent(.end));
            try v.tryDraw(&m, grid.canvas(), root, null);
            try t.expect(m.menu.index == 3 and m.menu.first == 3);
            _ = v.handle(&m, keyEvent(.tab));

            _ = v.invalidate();
            const items = labels[0..count];
            children[1] = (if (tabs) V.tabs(.menu, items) else V.list(.menu, items)).shortcut('m');
            try v.tryDraw(&m, narrow, root, null);
            try t.expect(v.focused() == .save and v.bounds(.menu) == null);
            try t.expect(m.menu.index == count -| 1 and m.menu.first == m.menu.index);
            _ = v.handle(&m, focus_event);
            const activation = v.handle(&m, keyEvent(.enter));
            try t.expect(v.focused() == .menu);
            try t.expect(activation.activated == if (count == 0) null else TestId.menu);
            const before = m.menu;
            try v.tryDraw(&m, narrow, root, null);
            try t.expect(v.bounds(.menu) != null);
            try t.expectEqual(before, m.menu);
        }
    }
}

test "stacking or shrinking the dataset cancels an active thumb drag but keeps focus" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 60, 12);
    defer grid.deinit();
    const labels = [_]Text{"row"} ** 40;
    var m = struct { menu: widgets.Selection = .{} }{};
    var v = V{};
    var nodes = [_]V.Node{
        V.button(.save, "Save").width(.{ .fixed = 10 }),
        V.list(.menu, &labels),
    };
    const root = V.row(.{ .stack_below = 48 }, &nodes);
    const wide = grid.canvas();
    const narrow = wide.view(.{ .w = 28, .h = 12 });
    v.draw(&m, wide, root);
    _ = v.handle(&m, mouseEvent(59, 0, .left));
    try expect(v.captured_id != null and v.focused() == .menu);
    v.draw(&m, narrow, root);
    try expect(v.captured_id == null and v.focused() == .menu);
    var drag = mouseEvent(27, 11, .left);
    drag.mouse.kind = .move;
    try expect(v.handle(&m, drag).changed == null and m.menu.index == 0);
    _ = v.handle(&m, mouseEvent(27, 1, .left));
    try expect(v.captured_id != null);
    nodes[1] = V.list(.menu, labels[0..20]);
    v.draw(&m, narrow, root);
    try expect(v.captured_id == null and v.focused() == .menu);
    drag.mouse.kind = .release;
    try expect(v.handle(&m, drag).changed == null and m.menu.index == 0);
}

test "view input keeps modified Enter with the host and redraws after clearing an error" {
    const t = std.testing;
    var bytes: [8]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = TestUI{};
    var grid = try core.Grid.init(t.allocator, 16, 1);
    defer grid.deinit();
    v.draw(&m, grid.canvas(), TestUI.field(.query, "Name"));
    try t.expect(m.query.set("full"));
    const bad = input.Event{ .key = .{ .code = .char, .cp = '!' } };
    try t.expect(v.handle(&m, bad).rejected == .query);
    const escape = v.handle(&m, keyEvent(.escape));
    try t.expect(escape.cancelled and escape.action == .redraw and m.query.submission() != null);
    try t.expect(escape.changed == null and escape.activated == null);
    for ([_]input.Mods{ .{ .shift = true }, .{ .ctrl = true }, .{ .alt = true } }) |mods| {
        const r = v.handle(&m, .{ .key = .{ .code = .enter, .mods = mods } });
        try t.expect(r.activated == null and r.rejected == null and r.action == .ignore);
    }
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .query);
}

test "view input cancels the editor drag when capture ends outside the editor" {
    const t = std.testing;
    const V = TestUI;
    var bytes: [16]u8 = undefined;
    var storage: Picker.Storage(1, 8) = undefined;
    var m = struct { query: Field, other: Picker, menu: TextArea }{
        .query = Field.init(&bytes),
        .other = try storage.init(&.{"abc"}),
        .menu = try TextArea.init(t.allocator, "abc", 16),
    };
    defer m.menu.deinit();
    try t.expect(m.query.set("abc"));
    var grid = try core.Grid.init(t.allocator, 16, 6);
    defer grid.deinit();
    var v = V{};
    const root = V.column(.{}, &.{ V.field(.query, ""), V.picker(.other).fixed(2), V.textArea(.menu).fixed(2), V.button(.save, "Save") });
    v.draw(&m, grid.canvas(), root);
    try t.expect(v.focus(.other) and pasteInto(&v, &m, "abc").changed == .other);
    var hover = mouseEvent(1, 5, .none);
    hover.mouse.kind = .move;
    for ([_]TestId{ .query, .other, .menu }) |id| {
        for ([_]input.Event{ hover, keyEvent(.tab), mouseEvent(1, 5, .left), keyEvent(.end) }) |interrupt| {
            try t.expect(v.focus(id));
            v.draw(&m, grid.canvas(), root);
            const y = v.bounds(id).?.y;
            _ = v.handle(&m, mouseEvent(0, y, .left));
            var drag = mouseEvent(1, y, .left);
            drag.mouse.kind = .move;
            _ = v.handle(&m, drag);
            try t.expect(v.captured() == id);
            _ = v.handle(&m, interrupt);
            try t.expect(v.captured() == null);
            try t.expect(!m.query.dragging() and m.other.query_pointer.drag == null and m.menu.model.viewport.drag_at == null);
            drag.mouse.kind = .release;
            drag.mouse.x = 3;
            const late = v.handle(&m, drag);
            try t.expect(late.changed == null and late.activated == null);
            const selected = switch (id) {
                .query => m.query.selected(),
                .other => m.other.editor.selected(),
                .menu => m.menu.selected(),
                else => unreachable,
            };
            try t.expectEqualStrings(if (interrupt == .key and interrupt.key.code == .end) "" else "a", selected);
        }
    }
}

test "view input releases text area capture after resizing or scrolling during selection" {
    const t = std.testing;
    var m = struct { menu: TextArea }{ .menu = try TextArea.init(t.allocator, "one\ntwo\nthree", 32) };
    defer m.menu.deinit();
    var grid = try core.Grid.init(t.allocator, 10, 2);
    defer grid.deinit();
    const root = TestUI.textArea(.menu);
    var v = TestUI{};
    for ([_]bool{ true, false }) |resize| {
        v.draw(&m, grid.canvas(), root);
        _ = v.handle(&m, mouseEvent(1, 0, .left));
        try t.expect(v.captured() == .menu);
        if (resize) {
            v.draw(&m, grid.canvas().view(.{ .w = 8, .h = 2 }), root);
        } else _ = v.handle(&m, mouseEvent(1, 0, .wheel_down));
        try t.expect(m.menu.model.viewport.drag_at == null);
        try t.expect(v.captured() == null);
    }
}

test "field drag uses the painted origin and replaces a selection atomically" {
    const V = TestUI;
    const t = std.testing;
    var bytes: [16]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 25, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 14, .h = 4 });
    const root = V.panel("Edit", &.{ V.field(.query, ""), V.button(.save, "Save") });
    try t.expect(m.query.editor.insert("a海e\u{301}z"));
    v.draw(&m, c, root);
    _ = v.handle(&m, mouseEvent(5, 2, .left));
    var drag = mouseEvent(7, 3, .left);
    drag.mouse.kind = .move;
    try t.expect(v.handle(&m, drag).target == .query);
    try t.expectEqualStrings("海e\u{301}", m.query.editor.selected());
    v.draw(&m, c, root);
    drag.mouse.kind = .release;
    try t.expect(v.handle(&m, drag).activated == null and v.captured_id == null);
    try t.expect(pasteInto(&v, &m, "1234567").rejected == .query);
    try t.expectEqualStrings("海e\u{301}", m.query.editor.selected());
    try t.expect(pasteInto(&v, &m, "123456").changed == .query);
    try t.expectEqualStrings("a123456z", m.query.value());
    _ = v.handle(&m, .{ .key = .{ .code = .left, .mods = .{ .shift = true } } });
    try t.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'X' } }).changed == .query);
    try t.expectEqualStrings("a12345Xz", m.query.value());
    var shift_click = mouseEvent(8, 2, .left);
    shift_click.mouse.mods.shift = true;
    _ = v.handle(&m, shift_click);
    try t.expectEqualStrings("5X", m.query.editor.selected());
    _ = v.handle(&m, .{ .focus = false });
    drag.mouse.x = 3;
    _ = v.handle(&m, drag);
    try t.expectEqualStrings("5X", m.query.editor.selected());
    _ = v.handle(&m, .{ .focus = true });
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'Y' });
    _ = v.handle(&m, mouseEvent(3, 2, .left));
    try t.expect(v.handle(&m, .paste_end).rejected == .query);
    try t.expectEqualStrings("a12345Xz", m.query.value());
}

test "picker query drag stays separate from row selection and cancels on typing" {
    const V = TestUI;
    const t = std.testing;
    var storage: Picker.Storage(2, 8) = undefined;
    var m = struct { other: Picker }{ .other = try storage.init(&.{ "A海", "AB" }) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 8, 4);
    defer grid.deinit();
    const c = grid.canvas();
    v.draw(&m, c, V.picker(.other));
    _ = pasteInto(&v, &m, "A海");
    v.draw(&m, c, V.picker(.other));
    _ = v.handle(&m, mouseEvent(1, 0, .left));
    var drag = mouseEvent(9, 2, .left);
    drag.mouse.kind = .move;
    try t.expect(v.handle(&m, drag).action == .redraw);
    try t.expectEqualStrings("海", m.other.editor.selected());
    try t.expect(m.other.selected() == 0);
    const replace = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'B' } });
    try t.expect(replace.changed == .other and v.captured_id == null and m.other.selected() == 1);
    drag.mouse.kind = .release;
    drag.mouse.x = 0;
    _ = v.handle(&m, drag);
    try t.expectEqualStrings("AB", m.other.query());
    try t.expect(m.other.editor.selected().len == 0 and m.other.editor.cursor == 2);
}

test "field drags in a scrolled subview extend over the clipped edge" {
    const V = TestUI;
    const t = std.testing;
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 14, 3);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 4, .h = 1 });
    const root = V.field(.query, "");
    try t.expect(m.query.editor.insert("a海xyz"));
    v.draw(&m, c, root);
    try t.expect(c.get(0, 0).cp == 'x');
    _ = v.handle(&m, mouseEvent(6, 1, .left));
    var drag = mouseEvent(0, 0, .left);
    drag.mouse.kind = .move;
    _ = v.handle(&m, drag);
    try t.expectEqualStrings("海xyz", m.query.editor.selected());
    v.draw(&m, c, root);
    try t.expect(c.get(0, 0).cp == '海' and c.get(0, 0).style.attrs.underline);
    _ = v.handle(&m, keyEvent(.home));
    v.draw(&m, c, root);
    _ = v.handle(&m, mouseEvent(3, 1, .left));
    drag.mouse.x = 12;
    _ = v.handle(&m, drag);
    try t.expectEqualStrings("a海x", m.query.editor.selected());
}

test "view compacts gaps before clipping controls in short forms and stacked rows" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 7);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const form = V.row(.{ .gap = 1, .stack_below = 26 }, &.{
        V.button(.query, "First"), V.button(.other, "Next"),
        V.button(.cancel, "Back"), V.button(.save, "Save"),
    });
    const c = grid.canvas();
    v.draw(&m, c, form);
    try expect(v.focus(.save));
    for ([_]usize{ 7, 6, 4 }) |height| {
        v.draw(&m, c.view(.{ .w = 24, .h = height }), form);
        try expect(v.focused() == .save);
        const y: usize = if (height == 7) 6 else 3;
        try expect(v.bounds(.save).?.y == y);
        for ([_]@TypeOf(v.focused().?){ .query, .other, .cancel, .save }) |id| {
            _ = v.handle(&m, keyEvent(.tab));
            try expect(v.focused() == id);
        }
        try expect(v.handle(&m, mouseEvent(20, y, .left)).activated == .save);
    }
    v.draw(&m, c.view(.{ .w = 24, .h = 3 }), form);
    try expect(v.bounds(.save) == null and v.focused() == null);
    try expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try expect(v.bounds(.cancel).?.y == 2);
    _ = v.handle(&m, .{ .key = .{ .code = .tab, .mods = .{ .shift = true } } });
    try expect(v.focused() == .cancel);
}

test "view bounds follow clipped nested controls and disappear on invalidation or failed draw" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 7);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const root = V.panel("Form", &.{
        V.row(.{ .gap = 8 }, &.{
            V.button(.save, "Save").fixed(5),
            V.button(.cancel, "Cancel").fixed(7),
        }).padding(1, 0),
    });
    const c = grid.canvas().view(.{ .x = 4, .y = 2, .w = 16, .h = 4 });
    try expect(v.bounds(.save) == null);
    v.draw(&m, c, root);
    try std.testing.expectEqual(core.Rect{ .x = 11, .y = 3, .w = 7, .h = 2 }, v.bounds(.cancel).?);
    _ = v.invalidate();
    try expect(v.bounds(.save) == null);
    v.draw(&m, c.view(.{ .w = 0, .h = 4 }), root);
    try expect(v.bounds(.cancel) == null and v.focused() == null);
    v.draw(&m, c, root);
    try std.testing.expectError(error.DuplicateId, v.tryDraw(&m, c, V.column(.{}, &.{
        V.button(.save, "A"), V.button(.save, "B"),
    }), null));
    try expect(v.bounds(.save) == null and v.bounds(.cancel) == null);
}

test {
    _ = @import("scroll_form_test.zig");
    _ = @import("dialog_test.zig");
    _ = @import("view_input_test.zig");
}

test "field rejection survives traversal and interrupted paste even after focus returns" {
    const V = TestUI;
    const t = std.testing;
    var bytes: [8]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 16, 2);
    defer grid.deinit();
    const root = V.column(.{}, &.{ V.field(.query, ""), V.button(.save, "Save") });
    v.draw(&m, grid.canvas(), root);
    try t.expect(pasteInto(&v, &m, "test").changed == .query);
    try t.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'X' } }).rejected == .query);
    _ = v.handle(&m, keyEvent(.tab));
    v.draw(&m, grid.canvas(), root);
    _ = v.handle(&m, keyEvent(.tab));
    const stale = v.handle(&m, keyEvent(.enter));
    try t.expect(stale.rejected == .query and stale.activated == null);
    try t.expect(v.handle(&m, keyEvent(.escape)).cancelled);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .query);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'a' });
    try t.expect(v.focus(.save) and v.focus(.query));
    try t.expect(v.handle(&m, .paste_end).rejected == .query);
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .query);
    try t.expect(v.handle(&m, keyEvent(.backspace)).changed == .query);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .query);
}

test "flow wraps multilingual actions, preserves focus and drops clipped shortcuts on resize" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 45, 6);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const actions = V.flow(.{}, &.{
        V.button(.menu, "資料を選択").fit(),
        V.button(.query, "Compare"),
        V.button(.status, "Details"),
        V.button(.save, "Export").shortcut('e'),
    });
    const root = V.column(.{}, &.{ actions, V.button(.cancel, "Close") });
    const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = 41, .h = 4 });
    v.draw(&m, c, root);
    try expect(v.bounds(.save).?.x == 35 and v.bounds(.cancel).?.y == 2);
    const small = c.view(.{ .w = 26, .h = 3 });
    v.draw(&m, small, root);
    try expect(c.get(1, 0).cp == '資' and c.get(2, 0).cp == 0);
    try expect(v.hit(4, 1) == .menu and v.hit(14, 1) == null);
    try std.testing.expectEqual(core.Rect{ .x = 12, .y = 2, .w = 8, .h = 1 }, v.bounds(.save).?);
    try expect(v.bounds(.cancel).?.y == 3);
    for ([_]TestId{ .query, .status, .save, .cancel }) |id| {
        _ = v.handle(&m, keyEvent(.tab));
        try expect(v.focused() == id);
    }
    _ = v.handle(&m, .{ .key = .{ .code = .tab, .mods = .{ .shift = true } } });
    try expect(v.focused() == .save);
    v.draw(&m, c, root);
    try expect(v.focused() == .save and v.hit(12, 2) == .cancel);
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 'e', .mods = .{ .alt = true } } };
    v.draw(&m, small.view(.{ .w = 26, .h = 1 }), root);
    try expect(v.bounds(.save) == null and !v.focus(.save));
    try expect(v.handle(&m, shortcut).activated == null);
    v.draw(&m, small, root);
    try expect(v.handle(&m, shortcut).activated == .save);
    try expect(v.handle(&m, mouseEvent(2, 2, .left)).activated == .status);
}

test "flow aligns each line, measures padded paragraphs and compacts row gaps" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 18, 8);
    defer grid.deinit();
    var m = struct { done: bool = false }{};
    var v = V{};
    const body = V.flow(.{ .alignment = .right, .gap = 2, .row_gap = 2 }, &.{
        V.paragraph("水水水").fixed(6).padding(1, 0),
        V.button(.menu, "Hidden").fixed(0),
        V.checkbox(.done, "e\u{301}"),
        V.button(.save, "OK").fixed(2).width(.{ .fixed = 6 }).height(.{ .fixed = 2 }),
    }).padding(1, 0);
    const root = V.column(.{}, &.{ body, V.button(.cancel, "Close") });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try expect(c.get(5, 0).cp == '水' and c.get(5, 1).cp == '水');
    try expect(v.bounds(.done).?.x == 12 and v.bounds(.menu) == null);
    try std.testing.expectEqual(core.Rect{ .x = 11, .y = 4, .w = 6, .h = 2 }, v.bounds(.save).?);
    try expect(v.bounds(.cancel).?.y == 6);
    for (4..7) |h| {
        v.draw(&m, c.view(.{ .w = 18, .h = h }), body);
        try expect(v.bounds(.save).?.y == h - 2 and v.bounds(.save).?.h == 2);
        try expect(v.handle(&m, mouseEvent(16, 0, .left)).changed == .done);
    }
}

test "flow centers whole items at tiny widths and validates hidden children" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 16, 3);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const actions = V.flow(.{ .alignment = .center, .gap = 0 }, &.{
        V.button(.menu, "水"), V.button(.save, "OK"), V.button(.cancel, "Close").flex(1),
    });
    const c = grid.canvas();
    for (0..17) |w| {
        v.draw(&m, c.view(.{ .w = w, .h = 3 }), actions);
        if (w == 0) {
            try expect(v.focused() == null);
            continue;
        }
        const top = v.bounds(.menu).?;
        const next = v.bounds(.save).?;
        try expect(top.w == @min(4, w) and next.w == top.w);
        const occupied = if (w < 8) top.w else 8;
        try expect(top.x == (w - occupied) / 2);
        try expect(if (w < 8) next.x == top.x and next.y == 1 else next.x == top.x + 4 and next.y == 0);
        try expect(v.bounds(.cancel).?.y == next.y + 1 and v.bounds(.cancel).?.w == w);
        try expect(v.hit(next.x + next.w - 1, next.y) == .save);
    }
    v.draw(&m, c.view(.{ .w = 7, .h = 2 }), V.flow(.{ .gap = 0 }, &.{
        V.button(.menu, "水"), V.button(.save, "OK"), V.button(.cancel, "x").percent(50),
    }));
    try std.testing.expectEqual(core.Rect{ .x = 4, .y = 1, .w = 3, .h = 1 }, v.bounds(.cancel).?);
    const item = V.button(.menu, "水");
    try std.testing.expectError(error.DuplicateId, v.tryDraw(&m, c, V.flow(.{}, &.{ item, item.fixed(0) }), null));
    try std.testing.expectError(error.InvalidControl, v.tryDraw(&m, c, V.flow(.{}, &.{item.height(.{ .flex = 1 })}), null));
}

test "button release feedback, disabled attributes and checkbox activation use the painted target" {
    const V = TestUI;
    const t = std.testing;
    var m = struct { done: bool = false }{};
    var v = V{};
    var g = try core.Grid.init(t.allocator, 24, 3);
    defer g.deinit();
    const c = g.canvas();
    const root = V.column(.{}, &.{
        V.button(.save, "Save").onRelease(),
        V.button(.cancel, "Cancel").onRelease().disabled(true),
        V.checkbox(.done, "Done").onRelease(),
    });
    v.draw(&m, c, root);
    try t.expect(v.focused() == .save and v.pressed() == null);
    try t.expect(c.get(10, 1).style.attrs.dim and !c.get(10, 0).style.attrs.dim);
    const held = v.handle(&m, mouseEvent(10, 0, .left));
    try t.expect(held.action == .redraw and held.activated == null and v.pressed() == .save);
    v.draw(&m, c, root);
    try t.expect(c.get(10, 0).style.attrs.underline);
    var event = mouseEvent(10, 1, .left);
    event.mouse.kind = .move;
    try t.expect(v.handle(&m, event).action == .redraw and v.pressed() == null);
    v.draw(&m, c, root);
    try t.expect(!c.get(10, 0).style.attrs.underline);
    event.mouse.y = 0;
    try t.expect(v.handle(&m, event).action == .redraw and v.pressed() == .save);
    event.mouse.kind = .release;
    event.mouse.button = .none;
    try t.expect(v.handle(&m, event).activated == .save and v.pressed() == null);
    try t.expect(v.handle(&m, event).activated == null);
    try t.expect(v.handle(&m, mouseEvent(2, 2, .left)).changed == null and !m.done);
    v.draw(&m, c, root);
    try t.expect(v.pressed() == .done and c.get(0, 2).style.attrs.underline);
    event.mouse.y = 2;
    try t.expect(v.handle(&m, event).changed == .done and m.done);
    try t.expect(v.handle(&m, keyEvent(.enter)).changed == .done and !m.done);
    try t.expectError(error.InvalidControl, v.tryDraw(&m, c, V.text("Info").onRelease(), null));
}

test "blurred keys and wheel cannot change the next confirmation" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 32, 6);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var scroll = Scroll{};
    const choices = V.scrollColumn(&scroll, .{}, &.{
        V.button(.cancel, "Cancel"), V.button(.save, "Delete").shortcut('d'), V.button(.other, "Help"),
    });
    const dialog = V.Dialog{ .width = 24, .height = 4, .body = choices };
    const root = V.text("Actions");
    const shortcut = input.Event{ .key = .{ .code = .char, .cp = 'd', .mods = .{ .alt = true } } };
    for ([_]input.Event{ keyEvent(.tab), mouseEvent(5, 2, .wheel_down), shortcut, keyEvent(.enter) }) |ev| {
        var v = V{};
        try v.tryDraw(&m, c, root, dialog);
        try expect(v.focused() == .cancel and v.hit(5, 2) == .cancel);
        _ = v.handle(&m, .{ .focus = false });
        const r = v.handle(&m, ev);
        try expect(r.activated == null and v.focused() == .cancel);
        try expect(r.action == .redraw and r.target == null);
        try expect(v.handle(&m, mouseEvent(0, 0, .wheel_down)).action == .redraw);
        try expect(v.handle(&m, keyEvent(.escape)).cancelled);
        const ctrl_c = input.Event{ .key = .{ .code = .char, .cp = 'c', .mods = .{ .ctrl = true } } };
        try expect(v.handle(&m, ctrl_c).action == .ignore);
        _ = v.handle(&m, .{ .focus = true });
        try v.tryDraw(&m, c, root, dialog);
        try expect(v.handle(&m, keyEvent(.enter)).activated == .cancel);
        try expect(v.handle(&m, shortcut).activated == .save);
    }
}

test "blurred edits stay out of the field and unrelated scrolling passes through" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 24, 4);
    defer grid.deinit();
    var bytes: [32]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    v.draw(&m, grid.canvas(), V.text("Status"));
    _ = v.handle(&m, .{ .focus = false });
    try expect(v.handle(&m, keyEvent(.enter)).action == .ignore);
    v.draw(&m, grid.canvas(), V.field(.query, "Name"));
    try expect(v.handle(&m, mouseEvent(0, 2, .wheel_down)).action == .ignore);
    try expect(v.handle(&m, mouseEvent(0, 0, .wheel_down)).action == .redraw);
    _ = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'x' } });
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'A' });
    _ = v.handle(&m, .{ .focus = true });
    _ = v.handle(&m, .{ .paste_byte = 'B' });
    try expect(v.handle(&m, .paste_end).changed == null and m.query.value().len == 0);
    try expect(pasteInto(&v, &m, "ok").changed == .query);

    // A paste that already had an owner still reports the interrupted edit.
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'C' });
    try expect(v.handle(&m, .{ .focus = false }).rejected == .query);
    try expect(!m.query.paste.active and m.query.submission() == null);
    try expect(v.handle(&m, .paste_end).rejected == .query);
    _ = v.handle(&m, .{ .focus = true });
    try expect(v.handle(&m, keyEvent(.enter)).rejected == .query);
    try std.testing.expectEqualStrings("ok", m.query.value());
}

test "blurred presses cannot retarget Enter, edit or dismiss a dialog" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 40, 10);
    defer grid.deinit();
    const c = grid.canvas();
    const root = V.button(.other, "Options");
    const dialog = V.Dialog{ .width = 26, .height = 7, .dismiss_outside = true, .body = V.column(.{}, &.{
        V.button(.cancel, "Cancel"), V.button(.save, "Delete").onRelease(), V.checkbox(.done, "Send"),
    }) };
    var v = V{};
    var m = struct { done: bool = false }{};
    v.drawModal(&m, c, root, dialog);
    try expect(v.focused() == .cancel);
    const save = v.bounds(.save).?;
    const press = mouseEvent(save.x, save.y, .left);
    _ = v.handle(&m, .{ .focus = false });
    try expect(v.handle(&m, press).target == null and v.focused() == .cancel);
    try expect(v.pressed() == null and v.captured() == null);
    _ = v.handle(&m, .{ .focus = true });
    v.drawModal(&m, c.view(.{ .w = 38, .h = 10 }), root, dialog);
    var tail = press;
    tail.mouse.kind = .move;
    try expect(v.handle(&m, tail).target == null);
    tail.mouse.kind = .release;
    tail.mouse.button = .none;
    try expect(v.handle(&m, tail).target == null);
    try expect(v.handle(&m, keyEvent(.enter)).activated == .cancel);

    _ = v.handle(&m, .{ .focus = false });
    const done = v.bounds(.done).?;
    const cancel = v.bounds(.cancel).?;
    try expect(v.handle(&m, mouseEvent(done.x, done.y, .left)).changed == null and !m.done);
    try expect(v.handle(&m, mouseEvent(cancel.x, cancel.y, .left)).activated == null);
    try expect(!v.handle(&m, mouseEvent(0, 0, .left)).cancelled and v.modalActive());
    // A new press still works even if the previous release was lost.
    _ = v.handle(&m, .{ .focus = true });
    try expect(v.handle(&m, press).target == .save and v.pressed() == .save);
    try expect(v.handle(&m, tail).activated == .save);
}

test "a released pointer cannot confirm a different control, label, frame or gesture" {
    const V = TestUI;
    const t = std.testing;
    var m = struct {}{};
    var v = V{};
    var g = try core.Grid.init(t.allocator, 32, 4);
    defer g.deinit();
    const c = g.canvas();
    const node = V.button(.save, "Apply").onRelease();
    var up = mouseEvent(3, 0, .left);
    up.mouse.kind = .release;
    for (0..10) |i| {
        v.draw(&m, c, node);
        _ = v.handle(&m, mouseEvent(3, 0, .left));
        try t.expect(v.pressed() == .save);
        switch (i) {
            0 => _ = v.invalidate(),
            1 => _ = v.handle(&m, .{ .focus = false }),
            2 => _ = v.handle(&m, keyEvent(.tab)),
            3 => _ = v.handle(&m, .paste_begin),
            4 => v.draw(&m, c, V.button(.save, "Delete").onRelease()),
            5 => v.draw(&m, c, node.disabled(true)),
            6 => v.draw(&m, c.view(.{ .x = 1, .w = 31, .h = 4 }), node),
            7 => v.draw(&m, c, V.button(.cancel, "Apply").onRelease()),
            8 => v.drawModal(&m, c, node, .{ .body = V.button(.cancel, "OK").onRelease() }),
            9 => v.draw(&m, c, V.button(.save, "Apply")),
            else => unreachable,
        }
        try t.expect(v.pressed() == null);
        // Regaining window focus must not revive the interrupted hold.
        if (i == 1) _ = v.handle(&m, .{ .focus = true });
        v.draw(&m, c, node);
        var move = up;
        move.mouse.kind = .move;
        try t.expect(v.handle(&m, move).target == null);
        const late = v.handle(&m, up);
        try t.expect(late.target == null and late.activated == null);
        if (i == 3) _ = v.handle(&m, .paste_end);
    }
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .save);
    v.draw(&m, c, V.button(.save, "Apply"));
    try t.expect(v.handle(&m, mouseEvent(3, 0, .left)).activated == .save);
}

test "typed picker scopes style query, rows, checks and status independently" {
    const t = std.testing;
    const sys = System{ .styles = .{
        .body = .{ .fg = 0xf4f5f6 },
        .row = .{ .bg = 0x142434 },
        .field = .{ .fg = 0xe5e7ea, .bg = 0x302440 },
        .marker = .{ .fg = 0xaaeeff },
        .accent = .{ .fg = 0xffaacc },
        .footer = .{ .fg = 0xf8efcc, .bg = 0x392416 },
    } };
    var g = try core.Grid.init(t.allocator, 36, 7);
    defer g.deinit();
    const c = g.canvas();
    const V = TestUI;
    var v = V{ .system = &sys };
    var a = MultiPicker.Storage(2, 8){};
    var b = Picker.Storage(2, 8){};
    var m = struct { other: MultiPicker, query: Picker }{
        .other = try a.init(&.{ "Blue", "Red" }),
        .query = try b.init(&.{ "Sea", "Sky" }),
    };
    try t.expect(m.other.setChecked(0, true));
    const picker_node = V.picker(.other).fixed(4);
    const single = V.picker(.query).fixed(3);
    const tree = V.column(.{}, &.{ picker_node, single.withSystem(&sys).themed(.dusk) });
    v.draw(&m, c, tree);
    try t.expect(v.focused() == .other);
    try t.expect(c.get(0, 0).style.bg == 0x302440 and c.get(0, 0).style.attrs.reverse);
    try t.expect(c.get(2, 0).style.fg == 0xe5e7ea);
    try t.expect(c.get(0, 1).style.attrs.reverse and c.get(0, 1).style.fg == 0xaaeeff);
    try t.expect(c.get(3, 1).cp == 'x' and c.get(3, 1).style.fg == 0xffaacc);
    try t.expect(c.get(6, 1).cp == 'B' and c.get(6, 1).style.attrs.underline);
    try t.expect(c.get(6, 2).style.fg == 0xf4f5f6);
    for ([_]usize{ 0, 3, 6, 18 }) |x| for (1..3) |y|
        try t.expect(c.get(x, y).style.bg == 0x142434);
    try t.expect(c.get(0, 3).cp == '1' and c.get(0, 3).style.fg == 0xf8efcc);
    try t.expect(c.get(11, 3).style.bg == 0x392416);
    try t.expect(c.get(0, 4).style.bg == Theme.dusk.selected);
    try t.expect(c.get(2, 5).style.eql(Theme.dusk.selectionStyle(false)));
    _ = v.handle(&m, keyEvent(.tab));
    v.draw(&m, c, V.column(.{}, &.{ picker_node, single.themed(.dusk).withSystem(&sys) }));
    try t.expect(v.focused() == .query);
    try t.expect(!c.get(0, 1).style.attrs.reverse and c.get(6, 1).style.attrs.underline);
    try t.expect(c.get(3, 1).cp == 'x');
    try t.expect(c.get(0, 4).style.bg == 0x302440 and c.get(0, 4).style.attrs.reverse);
    try t.expect(c.get(0, 5).style.fg == 0xaaeeff and c.get(0, 5).style.attrs.reverse);
    try t.expect(c.get(2, 5).style.fg == 0xf4f5f6 and c.get(2, 5).style.bg == 0x142434);
}

test "typed picker retains a visible keyboard owner through rejection and tiny resizes" {
    const t = std.testing;
    const sys = System{};
    var g = try core.Grid.init(t.allocator, 36, 5);
    defer g.deinit();
    const c = g.canvas();
    const V = TestUI;
    inline for (.{ Picker, MultiPicker }) |T| {
        var storage = T.Storage(2, 8){};
        var m = struct { other: T }{ .other = try storage.init(&.{ "sea", "sky" }) };
        const p = if (T == Picker) &m.other else &m.other.picker;
        for ([_]?*const System{ null, &sys }) |system| {
            var v = V{ .system = system };
            const tree = V.column(.{}, &.{ V.picker(.other), V.button(.save, "Save").fixed(1) });
            v.draw(&m, c, tree);
            try t.expect(v.focused() == .other);
            try t.expect(pasteInto(&v, &m, "z").changed == .other);
            try t.expect(pasteInto(&v, &m, "\x00").rejected == .other);
            try t.expect(p.count == 0);
            for ([_]usize{ 36, 4, 1, 36 }) |w| {
                const pane = c.view(.{ .w = w, .h = if (w == 36) 5 else 2 });
                v.draw(&m, pane, tree);
                const ch: u21 = if (w == 36) '!' else if (w == 4) 'G' else '↔';
                try t.expect(c.get(0, 0).cp == ch and c.get(0, 0).style.attrs.reverse);
                try t.expect(g.text_cursor == null and p.confirmable() == null);
                try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
                _ = v.handle(&m, keyEvent(.tab));
                v.draw(&m, pane, tree);
                try t.expect(v.focused() == .save and !c.get(0, 0).style.attrs.reverse);
                _ = v.handle(&m, keyEvent(.tab));
                try t.expect(v.focused() == .other);
                try t.expectEqualStrings("z", p.query());
            }
            try t.expect(v.handle(&m, keyEvent(.backspace)).changed == .other);
            v.draw(&m, c, tree);
            try t.expect(!p.rejected and p.confirmable() == 0 and g.text_cursor != null);
        }
    }
}

test "multi picker keeps Tab for focus, owns F2, and scrolls only the result rows" {
    const t = std.testing;
    const labels = [_]Text{"result"} ** 16;
    var storage = MultiPicker.Storage(labels.len, 16){};
    var m = struct { other: MultiPicker }{ .other = try storage.init(&labels) };
    m.other.tab_hint = true;
    var g = try core.Grid.init(t.allocator, 46, 7);
    defer g.deinit();
    const c = g.canvas();
    const V = TestUI;
    const root = V.column(.{}, &.{ V.picker(.other).fixed(6), V.button(.save, "Save") });
    var v = V{};
    v.draw(&m, c, root);
    try t.expect(v.focused() == .other);
    try t.expect(m.other.tab_hint);
    try t.expectEqual(@as(u21, 'F'), c.get(11, 5).cp);
    try t.expect(v.handle(&m, keyEvent(.f2)).changed == .other);
    try t.expectEqual(1, m.other.total);
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.focused() == .save and m.other.isChecked(0));
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.focused() == .other and m.other.total == 1);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .other);
    v.draw(&m, c, root);
    _ = v.handle(&m, mouseEvent(45, 5, .left));
    try t.expect(v.captured_id == null and m.other.picker.selected() == 0);
    _ = v.handle(&m, mouseEvent(45, 1, .left));
    var drag = mouseEvent(2, 5, .left);
    drag.mouse.kind = .move;
    try t.expect(v.handle(&m, drag).changed == .other);
    try t.expect(m.other.picker.selected() == 12 and m.other.isChecked(0));
    v.draw(&m, c, root);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'r' });
    _ = v.handle(&m, keyEvent(.tab));
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.handle(&m, .paste_end).rejected == .other);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try t.expectEqualStrings("", m.other.picker.query());
    try t.expectEqual(1, m.other.total);
}

test "compact picker accepts a click on its preview without capturing a text drag" {
    const t = std.testing;
    const labels = [_]Text{ "海", "空" };
    var storage = MultiPicker.Storage(labels.len, 16){};
    var m = struct { other: MultiPicker }{ .other = try storage.init(&labels) };
    var g = try core.Grid.init(t.allocator, 48, 1);
    defer g.deinit();
    var v = TestUI{};
    v.draw(&m, g.canvas(), TestUI.picker(.other));
    _ = v.handle(&m, mouseEvent(20, 0, .left));
    try t.expect(m.other.isChecked(0) and v.captured_id == null);
    _ = v.handle(&m, mouseEvent(45, 0, .left));
    try t.expect(m.other.isChecked(0) and v.captured_id == null);
    _ = v.handle(&m, mouseEvent(2, 0, .left));
    try t.expect(v.captured_id != null);
}

test "slider drags route outside the rail and Esc reverts without dismissing a modal" {
    const t = std.testing;
    const V = TestUI;
    var m = struct { other: Slider }{ .other = try Slider.init(100, 26, 10) };
    var grid = try core.Grid.init(t.allocator, 40, 10);
    defer grid.deinit();
    var v = V{};
    const root = V.button(.save, "Apply");
    const dialog = V.Dialog{ .title = "Volume", .body = V.slider(.other, .horizontal), .width = 23, .height = 3 };
    try v.tryDraw(&m, grid.canvas(), root, dialog);
    const r = v.bounds(.other).?;
    const press = v.handle(&m, mouseEvent(r.x + r.w - 1, r.y, .left));
    try t.expect(press.adjustment == .preview and press.changed == null and m.other.value == 100);
    try v.tryDraw(&m, grid.canvas(), root, dialog);
    try t.expect(v.captured_id != null and m.other.dragging());
    var move = mouseEvent(1, 9, .left);
    move.mouse.kind = .move;
    try t.expect(v.handle(&m, move).adjustment == .preview);
    try t.expectEqual(0, m.other.value);
    const esc = v.handle(&m, keyEvent(.escape));
    try t.expect(esc.adjustment == .cancelled and !esc.cancelled and esc.changed == null);
    try t.expect(!m.other.dragging() and m.other.value == 26 and v.captured_id == null);
    try t.expect(v.handle(&m, keyEvent(.escape)).cancelled);
    _ = v.handle(&m, mouseEvent(r.x, r.y, .left));
    var release = mouseEvent(39, 9, .none);
    release.mouse.kind = .release;
    const commit = v.handle(&m, release);
    try t.expect(commit.adjustment == .changed and commit.changed == .other);
    try t.expectEqual(100, m.other.value);
    try t.expect(v.captured_id == null and !m.other.dragging());
    try t.expect(v.handle(&m, keyEvent(.left)).changed == .other);
    try t.expectEqual(99, m.other.value);
}

test "slider capture is reconciled before a changed tree paints, even when the slider disappears" {
    const t = std.testing;
    const V = TestUI;
    var m = struct { other: Slider }{ .other = try Slider.init(100, 12, 10) };
    var grid = try core.Grid.init(t.allocator, 41, 10);
    defer grid.deinit();
    const c = grid.canvas();
    const root = V.column(.{}, &.{ V.slider(.other, .horizontal), V.button(.save, "Save") });
    for (0..8) |interruption| {
        var v = V{};
        try v.tryDraw(&m, c, root, null);
        try t.expectEqual(1, v.bounds(.other).?.h);
        try t.expect(v.handle(&m, mouseEvent(20, 0, .left)).adjustment == .preview);
        try t.expect(m.other.value == 50 and m.other.dragging());
        switch (interruption) {
            0 => _ = v.handle(&m, .{ .focus = false }),
            1 => _ = v.handle(&m, keyEvent(.tab)),
            2 => v.draw(&m, c, V.button(.save, "Save")),
            3 => v.draw(&m, c.view(.{ .w = 19, .h = 10 }), root),
            4 => v.draw(&m, c, V.slider(.other, .vertical)),
            5 => try v.tryDraw(&m, c, root, .{ .title = "Confirm", .body = V.button(.cancel, "Cancel") }),
            6 => {
                _ = v.invalidate();
                v.draw(&m, c, root);
            },
            7 => _ = v.handle(&m, mouseEvent(1, 1, .left)),
            else => unreachable,
        }
        try t.expect(m.other.value == 12 and !m.other.dragging() and v.sliding == null);
        var release = mouseEvent(40, 0, .none);
        release.mouse.kind = .release;
        try t.expect(v.handle(&m, release).adjustment == null);
        try t.expectEqual(12, m.other.value);
    }
}

test "fitted panels measure nested breakpoints at the actual split width" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 32, 12);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    const pair = V.row(.{ .stack_below = 10, .gap = 1 }, &.{
        V.button(.save, "Save"), V.button(.cancel, "Back"),
    }).fit();
    const panel = V.panel("Edit", &.{ pair, V.text("Status") }).padding(1, 1).fit();
    const row = V.row(.{ .gap = 1 }, &.{ V.text("Label").fixed(6), panel }).fit();
    const root = V.column(.{}, &.{ row, V.button(.menu, "More") });
    // 6 label + 1 gutter + 2 border + 2 padding leaves exactly ten at 21.
    for (12..31) |w| {
        const c = grid.canvas().view(.{ .x = 2, .y = 1, .w = w, .h = 10 });
        try v.tryDraw(&m, c, root, null);
        const stacked = w < 21;
        const rows: usize = if (stacked) 8 else 6;
        try t.expect(v.bounds(.save).?.y == 3);
        try t.expect(v.bounds(.cancel).?.y == if (stacked) @as(usize, 5) else 3);
        try t.expect(v.bounds(.menu).?.y == 1 + rows);
        try t.expect(c.get(7, rows - 1).cp == '╰');
    }
}

test "fitted row measures wrapped paragraphs and respects track overrides in flow" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    const row = V.row(.{}, &.{
        V.paragraph("水水水").width(.{ .fixed = 4 }).fit(),
        V.button(.save, "Go"),
    }).fit();
    const c = grid.canvas();
    const root = V.column(.{}, &.{ row, V.button(.menu, "Menu") });
    try v.tryDraw(&m, c, root, null);
    try t.expect(v.bounds(.save).?.h == 2 and v.bounds(.menu).?.y == 2);
    try t.expect(c.get(0, 1).cp == '水');
    const pair = V.row(.{ .stack_below = 9 }, &.{ V.button(.done, "A"), V.button(.cancel, "B") }).fit();
    for ([_]usize{ 8, 9 }) |w| {
        const lines = V.flow(.{}, &.{ pair.fixed(w), V.button(.menu, "Details").flex(1) });
        try v.tryDraw(&m, c, lines, null);
        try t.expect(v.bounds(.menu).?.y == if (w < 9) @as(usize, 2) else 1);
    }
    try v.tryDraw(&m, c, V.flow(.{}, &.{pair.fixed(8).height(.{ .fixed = 1 })}), null);
    try t.expect(v.bounds(.cancel) == null);
    try v.tryDraw(&m, c, V.column(.{}, &.{ row.height(.{ .fixed = 3 }), V.button(.menu, "Menu") }), null);
    try t.expect(v.bounds(.menu).?.y == 3);
}

test "fitted group lookahead is bounded and never invokes custom painters" {
    const V = TestUI;
    const t = std.testing;
    const Probe = struct {
        calls: usize = 0,
        fn paint(self: *@This(), _: Canvas, _: Theme, _: bool) void {
            self.calls += 1;
        }
    };
    var grid = try core.Grid.init(t.allocator, 16, 5);
    defer grid.deinit();
    const c = grid.canvas();
    var m = Probe{};
    var v = V{};
    var chain: [max_depth]V.Node = undefined;
    chain[0] = V.custom(.menu, &m, Probe.paint);
    for (1..max_depth) |i| {
        const child = chain[i - 1 .. i];
        chain[i] = if (i % 2 == 0) V.row(.{}, child).fit() else V.column(.{}, child).fit();
    }
    try v.tryDraw(&m, c, chain[max_depth - 1], null);
    try t.expect(m.calls == 1 and v.focused() == .menu);
    var cycle: [1]V.Node = undefined;
    cycle[0] = V.column(.{}, &cycle).fit();
    try t.expectError(error.TooDeep, v.tryDraw(&m, c, cycle[0], null));
    cycle[0] = V.flow(.{}, &cycle);
    try t.expectError(error.TooDeep, v.tryDraw(&m, c, cycle[0], null));
    const leaves = [_]V.Node{chain[0]} ** max_children;
    const many = [_]V.Node{V.column(.{}, &leaves).fit()} ** max_children;
    try t.expectError(error.TooManyNodes, v.tryDraw(&m, c, V.column(.{}, &many), null));
    try t.expect(m.calls == 1 and v.focused() == null);
}

test "custom capture belongs to the focused control at its original clipped bounds" {
    const V = TestUI;
    const t = std.testing;
    const Probe = struct {
        fn render(_: *@This(), _: Canvas, _: Theme, _: bool) void {}
    };
    var grid = try core.Grid.init(t.allocator, 24, 6);
    defer grid.deinit();
    var m = Probe{};
    const area = grid.canvas();
    const c = area.view(.{ .x = 2, .y = 1, .w = 20, .h = 4 });
    const source = V.custom(.status, &m, Probe.render);
    const other = V.custom(.other, &m, Probe.render).shortcut('o');
    const root = V.row(.{ .stack_below = 20 }, &.{ source, other });
    const press = mouseEvent(3, 1, .left);
    var drag = mouseEvent(20, 3, .left);
    drag.mouse.kind = .move;
    var up = drag;
    up.mouse.kind = .release;
    up.mouse.button = .none;

    for (0..13) |case| {
        var v = V{};
        v.draw(&m, c, root);
        try t.expect(v.handle(&m, press).target == .status);
        v.draw(&m, c, root);
        try t.expect(v.captured() == .status);
        try t.expect(v.handle(&m, drag).route(.status).?.clamped.?.x == 9);
        switch (case) {
            0 => _ = v.handle(&m, keyEvent(.tab)),
            1 => try t.expect(v.focus(.other)),
            2 => _ = v.handle(&m, .{ .key = .{ .code = .char, .cp = 'o', .mods = .{ .alt = true } } }),
            3 => _ = v.handle(&m, .{ .focus = false }),
            4 => _ = v.handle(&m, .paste_begin),
            5 => _ = v.invalidate(),
            6 => v.draw(&m, c.view(.{ .w = 19, .h = 4 }), root),
            7 => v.draw(&m, area.view(.{ .x = 3, .y = 1, .w = 20, .h = 4 }), root),
            8 => v.draw(&m, c, V.row(.{}, &.{ source.disabled(true), other })),
            9 => v.draw(&m, c, V.row(.{}, &.{ V.button(.status, "New"), other })),
            10 => v.draw(&m, c, other),
            11 => v.drawModal(&m, c, root, .{ .body = V.button(.save, "OK") }),
            12 => {
                var hover = drag;
                hover.mouse.button = .none;
                try t.expect(v.handle(&m, hover).target == .other);
            },
            else => unreachable,
        }
        try t.expect(v.captured() == null);
        v.draw(&m, c, if (case % 2 == 0) V.button(.save, "Replaced") else root);
        try t.expect(v.handle(&m, drag).target == null);
        try t.expect(v.handle(&m, up).target == null);
        v.draw(&m, c, root);
        try t.expect(v.handle(&m, up).target == null);
        // The first fresh press and its release outside still work.
        if (case == 3) _ = v.handle(&m, .{ .focus = true });
        try t.expect(v.handle(&m, press).target == .status);
        try t.expect(v.handle(&m, up).route(.status).?.local == null);
        try t.expect(v.captured() == null);
    }
}

test "covering only the button caption blocks activation and interrupts a held click" {
    const V = TestUI;
    const t = std.testing;
    var m = struct {}{};
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const button = V.button(.save, "Delete").shortcut('d').onRelease();
    const cover = V.button(.cancel, "Busy").disabled(true);
    const middle = c.view(.{ .x = 1, .w = 6, .h = 1 });
    v.draw(&m, c, button);
    var pointer = mouseEvent(0, 0, .left);
    _ = v.handle(&m, pointer);
    try t.expect(v.captured_id != null);

    // Supply intersecting siblings directly to both layout passes.
    var s = v.router();
    s.beginFrame();
    var pass = V.Pass{ .s = &s };
    for ([_]bool{ false, true }) |painting| {
        pass.painting = painting;
        try v.walk(&m, &pass, c, &button, v.appearance(), false, 1);
        try v.walk(&m, &pass, middle, &cover, v.appearance(), false, 1);
        if (!painting) {
            s.endFrame();
            v.save(&s);
        }
    }
    try t.expect(v.focused() == .save and v.captured_id == null);
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .save);
    try t.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'd', .mods = .{ .alt = true } } }).rejected == .save);
    v.draw(&m, c, button);
    pointer.mouse.kind = .release;
    try t.expect(v.handle(&m, pointer).activated == null);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == .save);
}

test "unreadable action captions keep focus but reject clicks, keys and shortcuts" {
    const V = TestUI;
    const t = std.testing;
    var m = struct { done: bool = false }{};
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 12, 3);
    defer grid.deinit();
    const root = V.column(.{}, &.{
        V.button(.save, "削除").shortcut('d').onRelease(),
        V.button(.cancel, "Cancel"),
        V.checkbox(.done, "保存").shortcut('s'),
    });
    const c = grid.canvas();
    v.draw(&m, c, root);
    try t.expect(v.focused() == .save);
    v.draw(&m, c.view(.{ .w = 1, .h = 3 }), root);
    try t.expect(v.focused() == .save and c.get(0, 1).cp == 'C');
    try t.expect(v.neighbor(.down) == null and !v.moveFocus(.down));
    try t.expect(v.focus(.cancel) and v.neighbor(.up) == null and v.focus(.save));
    try t.expect(v.handle(&m, keyEvent(.enter)).rejected == .save);
    try t.expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'd', .mods = .{ .alt = true } } }).rejected == .save);
    var pointer = mouseEvent(0, 0, .left);
    _ = v.handle(&m, pointer);
    pointer.mouse.kind = .release;
    try t.expect(v.handle(&m, pointer).rejected == .save);
    try t.expect(v.focused() == .save);
    v.draw(&m, c.view(.{ .w = 2, .h = 3 }), root);
    try t.expect(c.get(0, 0).cp == '削');
    for ([_]input.Key{ .{ .code = .enter }, .{ .code = .char, .cp = ' ' } }) |plain| {
        var modified = plain;
        modified.mods.shift = true;
        try t.expect(v.handle(&m, .{ .key = modified }).activated == null);
        try t.expect(v.handle(&m, .{ .key = plain }).activated == .save);
    }
    const toggle = input.Event{ .key = .{ .code = .char, .cp = 's', .mods = .{ .alt = true } } };
    try t.expect(v.handle(&m, toggle).rejected == .done and !m.done);
    v.draw(&m, c.view(.{ .w = 4, .h = 3 }), root);
    try t.expect(c.get(2, 2).cp == '保');
    try t.expect(v.handle(&m, toggle).changed == .done and m.done);
}

test "an unfocused field stays distinguishable from a disabled one even with only placeholder text" {
    const V = TestUI;
    const t = std.testing;
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    var grid = try core.Grid.init(t.allocator, 6, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const first = V.button(.save, "Save");
    const field = V.field(.query, "Number");
    v.draw(&m, c, V.column(.{}, &.{ first, field }));
    const active = c.get(0, 1);
    v.draw(&m, c, V.column(.{}, &.{ first, field.disabled(true) }));
    try t.expect(active.cp == 'N' and !active.style.attrs.dim and c.get(0, 1).style.attrs.dim);
    try t.expect(v.bounds(.query) == null);
    v.theme = widgets.Theme.highContrastLight;
    v.draw(&m, c, V.column(.{}, &.{ first, field.disabled(true) }));
    const disabled = c.get(0, 1).style;
    try t.expect(disabled.attrs.italic and !disabled.attrs.dim);
}

test "pointer-only buttons and checkboxes preserve the caret and skip Tab" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 18, 4);
    defer grid.deinit();
    const c = grid.canvas();
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field, done: bool = false }{ .query = Field.init(&bytes) };
    var v = V{};
    const root = V.column(.{}, &.{
        V.field(.query, "Search"),
        V.button(.menu, "Help").pointerOnly().onRelease().shortcut('h'),
        V.checkbox(.done, "Done").pointerOnly().shortcut('d'),
        V.button(.cancel, "Cancel"),
    });
    v.draw(&m, c, root);
    try expect(v.last_error == null and v.focused() == .query and !v.focus(.menu));
    try expect(v.hit(0, 1) == .menu and v.hit(0, 2) == .done);
    const press = mouseEvent(0, 1, .left);
    var release = press;
    release.mouse.kind = .release;
    try expect(v.handle(&m, press).activated == null and v.pressed() == .menu);
    v.draw(&m, c, root);
    try expect(v.focused() == .query and v.pressed() == .menu);
    try expect(v.handle(&m, release).activated == .menu and v.focused() == .query);
    try expect(v.handle(&m, mouseEvent(0, 2, .left)).changed == .done and m.done);
    try expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'h', .mods = .{ .alt = true } } }).activated == .menu);
    try expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 'd', .mods = .{ .alt = true } } }).changed == .done);
    try expect(!m.done and v.focused() == .query);
    try expect(pasteInto(&v, &m, "海").changed == .query);
    _ = v.handle(&m, press);
    _ = v.handle(&m, keyEvent(.tab));
    try expect(v.focused() == .cancel and v.pressed() == null);
    try expect(v.handle(&m, release).activated == null);
    try expect(v.handle(&m, keyEvent(.enter)).activated == .cancel);
    try std.testing.expectError(error.InvalidControl, v.tryDraw(&m, c, V.field(.query, "Input").pointerOnly(), null));
}

test "split VT reports track typed targets independently from repaint and resize" {
    const t = std.testing;
    const wire = @import("input_boundary.zig");
    var tty = struct {
        parser: input.Parser = .{},
        boundary: wire.Boundary = .{},

        fn read(self: *@This(), bytes: []const u8) ?input.Event {
            for (bytes) |b| {
                self.boundary.byte(b);
                if (self.parser.feed(b)) |ev| {
                    if (self.boundary.deliver(ev)) return ev;
                }
            }
            return null;
        }
    }{};
    var grid = try core.Grid.init(t.allocator, 38, 6);
    defer grid.deinit();
    var v = TestUI{};
    var bytes: [32]u8 = undefined;
    var model = struct { query: Field, done: bool = false }{ .query = Field.init(&bytes) };
    const form = TestUI.column(.{}, &.{ TestUI.field(.query, "Search"), TestUI.checkbox(.done, "Done") });
    v.draw(&model, grid.canvas(), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("\x1b[<0;1;1") == null);
    v.draw(&model, grid.canvas(), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("M").? == .mouse);

    try t.expect(tty.read("\x1b[200") == null);
    v.draw(&model, grid.canvas().view(.{ .w = 21, .h = 4 }), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("~").? == .paste_begin);
    try t.expect(tty.read("\x1b[201~").? == .paste_end);

    try t.expect(tty.read("\x1b[200") == null);
    try t.expect(v.focus(.done));
    v.draw(&model, grid.canvas(), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("~OLD\x03\x1b[201~") == null);
    try t.expect(tty.read("\x1b[<0;1;1") == null);
    _ = v.invalidate();
    v.draw(&model, grid.canvas(), form);
    wire.painted(&tty, &grid);
    try t.expect(tty.read("M\x1b[<0;1;1m") == null);
    try t.expect(tty.read("\x1b[<0;1;1M").? == .mouse);

    var bar = hints.Controller(TestId){};
    var actions = [_]TestUI.HintAction{.{ .id = .save, .key = "s" }};
    _ = try bar.draw(grid.canvas(), &actions, .{});
    wire.painted(&tty, &grid);
    try t.expect(tty.read("\x1b[<0;1;1") == null);
    _ = try bar.draw(grid.canvas(), &actions, .{ .hovered = 0 });
    wire.painted(&tty, &grid);
    try t.expect(tty.read("M").? == .mouse);
    try t.expect(tty.read("\x1b[<0;1;1") == null);
    actions[0].id = .done;
    _ = try bar.draw(grid.canvas(), &actions, .{});
    wire.painted(&tty, &grid);
    try t.expect(tty.read("M\x1b[<0;1;1m") == null);
}

test "bounded row suspends a collapsed action, respects origins and stacks by height" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 80, 10);
    defer grid.deinit();
    var m = struct {}{};
    var ui = V{};
    const tree = V.row(.{ .gap = 2, .stack_below = 12, .tracks = &.{
        .{ .min = 6, .max = 6, .priority = 1 }, .{ .min = 12 },
    } }, &.{
        V.button(.cancel, "Cancel").height(.{ .fixed = 2 }),
        V.button(.save, "Save").height(.{ .fixed = 1 }),
    });
    const c = grid.canvas();
    const wide = c.view(.{ .x = 8, .y = 4, .w = 21, .h = 5 });
    try ui.tryDraw(&m, wide, tree, null);
    try t.expect(ui.focus(.cancel));
    try t.expectEqual(core.Rect{ .x = 16, .y = 4, .w = 13, .h = 5 }, ui.bounds(.save).?);
    const small = wide.view(.{ .w = 14, .h = 5 });
    try ui.tryDraw(&m, small, tree, null);
    try t.expect(ui.bounds(.cancel) == null and ui.focused() == null);
    try t.expect(ui.handle(&m, keyEvent(.enter)).activated == null);
    try t.expectEqual(core.Rect{ .x = 8, .y = 4, .w = 14, .h = 5 }, ui.bounds(.save).?);
    try ui.tryDraw(&m, wide, tree, null);
    try t.expect(ui.focused() == .cancel);
    try t.expect(ui.handle(&m, mouseEvent(17, 5, .left)).activated == .save);
    try ui.tryDraw(&m, wide.view(.{ .w = 11, .h = 5 }), tree, null);
    try t.expectEqual(core.Rect{ .x = 8, .y = 4, .w = 11, .h = 2 }, ui.bounds(.cancel).?);
    try t.expectEqual(core.Rect{ .x = 8, .y = 8, .w = 11, .h = 1 }, ui.bounds(.save).?);
    try t.expect(ui.focused() == .save);
}

test "bounded columns fit to admitted minima and validate even when stacked" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 20, 20);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var ui = V{};
    const tree = V.column(.{}, &.{
        V.column(.{ .gap = 1, .tracks = &.{ .{ .min = 3, .priority = 4 }, .{ .min = 2 } } }, &.{
            V.button(.query, "Edit"),
            V.button(.cancel, "Cancel"),
        }).fit(),
        V.button(.save, "Save").flex(1),
    });
    try ui.tryDraw(&m, c, tree, null);
    try t.expectEqual(3, ui.bounds(.query).?.h);
    try t.expectEqual(4, ui.bounds(.cancel).?.y);
    try t.expectEqual(6, ui.bounds(.save).?.y);
    try t.expectEqual(14, ui.bounds(.save).?.h);
    try ui.tryDraw(&m, c.view(.{ .w = 20, .h = 4 }), tree, null);
    try t.expect(ui.bounds(.query) == null);
    try t.expectEqual(2, ui.bounds(.cancel).?.h);
    try t.expectEqual(2, ui.bounds(.save).?.h);
    const missing = V.row(.{ .tracks = &.{.{}}, .stack_below = 32 }, &.{ V.button(.save, "Save"), V.text("Name") });
    try t.expectError(error.InvalidControl, ui.tryDraw(&m, c, missing, null));
    try t.expect(ui.bounds(.save) == null);
    const invalid = V.column(.{ .tracks = &.{.{ .min = 6, .max = 5 }} }, &.{V.button(.save, "Save")});
    try t.expectError(error.InvalidControl, ui.tryDraw(&m, c, invalid, null));
}

test "hint bar hover follows only enabled targets without moving the text selection" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 44, 5);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 40, .h = 3 });
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    try t.expect(m.query.set("東京 line"));
    try m.query.selectBytes(0, "東京".len);
    var v = V{};
    const bar = V.hintBar(&.{}, &.{
        .{ .id = .save, .key = "s", .label = "Save" },
        .{ .key = "n/N", .label = "Move" },
        .{ .id = .done, .key = "d", .label = "Done", .disabled = true },
    });
    const root = V.column(.{}, &.{ V.field(.query, "Search"), bar });
    try v.tryDraw(&m, c, root, null);
    const save = v.bounds(.save).?;
    var hover = mouseEvent(save.x, save.y, .none);
    hover.mouse.kind = .move;
    const over = v.handle(&m, hover);
    try t.expect(over.target == .save and over.activated == null and over.action == .redraw);
    try v.tryDraw(&m, c, root, null);
    try t.expect(c.get(0, 1).style.attrs.underline and !c.get(0, 1).style.attrs.reverse);
    try t.expect(!c.get(2, 1).style.attrs.underline);
    hover.mouse.x = save.x + save.w - 1;
    try t.expect(v.handle(&m, hover).action == .ignore);
    hover.mouse.x += 1;
    try t.expect(v.handle(&m, hover).action == .redraw);
    try v.tryDraw(&m, c, root, null);
    try t.expect(!c.get(0, 1).style.attrs.underline);
    for ([_]usize{ 8, 18 }) |x| {
        hover.mouse.x = c.ox + x;
        const miss = v.handle(&m, hover);
        try t.expect(miss.target == null and miss.action == .ignore);
        try v.tryDraw(&m, c, root, null);
        try t.expect(!c.get(x, 1).style.attrs.underline);
    }
    try t.expect(v.focused() == .query and v.pressed() == null);
    try t.expectEqualStrings("東京", m.query.selected());
}

test "hint bar hover rechecks the clipped layout and active dialog before painting" {
    const V = TestUI;
    const t = std.testing;
    var r = try @import("renderer.zig").Renderer.init(t.allocator, 32, 8);
    defer r.deinit();
    r.setMode(.mono);
    var v = V{};
    var m = struct {}{};
    const bar = V.hintBar(&.{}, &.{
        .{ .id = .menu, .key = "m", .label = "Menu" },
        .{ .id = .save, .key = "s", .label = "Save", .priority = 1 },
    });
    try v.tryDraw(&m, r.canvas(), bar, null);
    var hover = mouseEvent(0, 0, .none);
    hover.mouse.kind = .move;
    _ = v.handle(&m, hover);
    try v.tryDraw(&m, r.canvas(), bar, null);
    var bytes: [2048]u8 = undefined;
    var stream = std.io.fixedBufferStream(&bytes);
    _ = try r.present(stream.writer());
    try t.expect(std.mem.indexOf(u8, stream.getWritten(), ";4m") != null);

    // The other action now occupies this cell. It needs fresh movement.
    try r.resize(6, 8);
    try v.tryDraw(&m, r.canvas(), bar, null);
    try t.expect(v.hit(0, 0) == .save and !r.canvas().get(0, 0).style.attrs.underline);
    _ = v.handle(&m, hover);
    try v.tryDraw(&m, r.canvas(), bar, null);
    try t.expect(r.canvas().get(0, 0).style.attrs.underline);
    try r.resize(32, 8);
    const c = r.canvas();
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(8, 0).style.attrs.underline);
    _ = v.handle(&m, hover);
    const dialog = V.Dialog{ .width = 16, .height = 5, .body = V.hintBar(&.{}, &.{.{ .id = .cancel, .key = "Esc" }}) };
    try v.tryDraw(&m, c, bar, dialog);
    try t.expect(!c.get(0, 0).style.attrs.underline and v.handle(&m, hover).target == null);
    const cancel = v.bounds(.cancel).?;
    var inside = mouseEvent(cancel.x, cancel.y, .none);
    inside.mouse.kind = .move;
    _ = v.handle(&m, inside);
    try v.tryDraw(&m, c, bar, dialog);
    try t.expect(c.get(cancel.x, cancel.y).style.attrs.underline);
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(0, 0).style.attrs.underline);
    _ = v.handle(&m, hover);
    _ = v.handle(&m, .{ .focus = false });
    _ = v.handle(&m, .{ .focus = true });
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(0, 0).style.attrs.underline);
    _ = v.handle(&m, hover);
    _ = v.invalidate();
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(0, 0).style.attrs.underline);
}

test "hint bar hover cannot turn a captured drag or a lost release into a click" {
    const V = TestUI;
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 32, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var v = V{};
    const bar = V.hintBar(&.{}, &.{
        .{ .id = .save, .key = "s" }, .{ .id = .menu, .key = "m" },
    });
    try v.tryDraw(&m, c, bar, null);
    const press = mouseEvent(0, 0, .left);
    const x = v.bounds(.menu).?.x;
    var move = mouseEvent(x, 0, .left);
    move.mouse.kind = .move;
    var release = move;
    release.mouse.kind = .release;
    _ = v.handle(&m, press);
    _ = v.handle(&m, move);
    try v.tryDraw(&m, c, bar, null);
    try t.expect(!c.get(0, 0).style.attrs.underline and !c.get(x, 0).style.attrs.underline);
    try t.expect(v.handle(&m, release).activated == null);
    _ = v.handle(&m, press);
    move.mouse.button = .none;
    try t.expect(v.handle(&m, move).activated == null and v.captured() == null);
    try v.tryDraw(&m, c, bar, null);
    try t.expect(c.get(x, 0).style.attrs.underline and !c.get(0, 0).style.attrs.underline);
    try t.expect(v.handle(&m, release).activated == null);
}

test "hint bar inherits theme and confirms only pointer releases without stealing text focus" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 40, 5);
    defer grid.deinit();
    const c = grid.canvas();
    var bytes: [40]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    const bar = V.hintBar(&.{ .variant = .keycaps }, &.{
        .{ .id = .save, .key = "s", .label = "Save" },
        .{ .key = "↑↓", .label = "Move" },
        .{ .id = .done, .key = "D", .disabled = true },
    });
    const root = V.column(.{}, &.{ V.field(.query, "Search"), bar, V.button(.cancel, "Cancel") }).themed(Theme.dusk);
    try v.tryDraw(&m, c, root, null);
    try expect(v.focused() == .query and !v.focus(.save));
    try expect(c.get(1, 1).style.fg == Theme.dusk.accent);
    try expect(v.bounds(.done) == null);
    const save = v.bounds(.save).?;
    for (0..c.w) |x| try expect(v.hit(x, 1) == if (x < save.w) TestId.save else null);
    try expect(v.handle(&m, .{ .key = .{ .code = .char, .cp = 's' } }).changed == .query);
    const press = mouseEvent(save.x, save.y, .left);
    var release = mouseEvent(save.x + save.w - 1, save.y, .left);
    release.mouse.kind = .release;
    _ = v.handle(&m, .{ .focus = false });
    try expect(v.handle(&m, press).activated == null and v.pressed() == null);
    try expect(v.captured() == null and v.handle(&m, release).activated == null);
    _ = v.handle(&m, press);
    _ = v.handle(&m, .{ .focus = true });
    try expect(v.handle(&m, release).activated == null);
    try expect(v.handle(&m, press).activated == null and v.pressed() == .save);
    try v.tryDraw(&m, c, root, null);
    const attrs = c.get(1, 1).style.attrs;
    try expect(attrs.reverse and attrs.underline);
    try expect(v.handle(&m, release).activated == .save and v.focused() == .query);
    _ = v.handle(&m, press);
    _ = v.handle(&m, keyEvent(.tab));
    try expect(v.focused() == .cancel and v.handle(&m, release).activated == null);
}

test "hint bar fits width, wraps at actual track width and hides low priorities" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 32, 8);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var v = V{};
    const actions = &[_]V.HintAction{
        .{ .id = .menu, .key = "m", .label = "Menu" },
        .{ .id = .save, .key = "s", .label = "Save", .priority = 1 },
    };
    const bar = V.hintBar(&.{ .variant = .toolbar, .wrap = true }, actions);
    const below = V.button(.done, "Done");
    try v.tryDraw(&m, c, V.row(.{}, &.{ bar.fit(), below }), null);
    // Two four-column captions, each with a one-column inset on both
    // sides, plus the two-column gap.
    try expect(v.bounds(.done).?.x == 14);
    const narrow = c.view(.{ .x = 1, .y = 1, .w = 6, .h = 6 });
    try v.tryDraw(&m, narrow, V.column(.{}, &.{ bar, below }), null);
    try expect(v.bounds(.done).?.y == 5 and v.hit(2, 4) == .save and v.hit(2, 2) == .menu);
    try v.tryDraw(&m, narrow, V.hintBar(&.{}, actions), null);
    try expect(v.bounds(.menu) == null and v.hit(1, 1) == .save);
    try std.testing.expectError(error.DuplicateId, v.tryDraw(&m, narrow, V.column(.{}, &.{
        V.hintBar(&.{}, actions), V.button(.menu, "Other"),
    }), null));
    try expect(v.bounds(.save) == null);
}

test "held hint actions cancel on command changes, disabled ancestors and modal transitions" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 30, 8);
    defer grid.deinit();
    const c = grid.canvas();
    var m = struct {}{};
    var v = V{};
    const bar = V.hintBar(&.{}, &.{.{ .id = .save, .key = "s", .label = "Save" }});
    const press = mouseEvent(0, 0, .left);
    var release = press;
    release.mouse.kind = .release;
    for ([_]V.Node{
        V.hintBar(&.{}, &.{.{ .id = .save, .key = "s", .label = "Send" }}),
        V.hintBar(&.{ .disabled = 1 }, &.{.{ .id = .save, .key = "s", .label = "Save" }}),
        V.column(.{}, &.{bar}).disabled(true),
        V.spacer(),
    }) |replacement| {
        try v.tryDraw(&m, c, bar, null);
        _ = v.handle(&m, press);
        try expect(v.pressed() == .save);
        try v.tryDraw(&m, c, replacement, null);
        try expect(v.pressed() == null and v.handle(&m, release).activated == null);
    }
    try v.tryDraw(&m, c, bar, null);
    _ = v.handle(&m, press);
    try v.tryDraw(&m, c, bar, .{ .body = V.hintBar(&.{}, &.{.{ .id = .cancel, .key = "Cancel" }}) });
    try expect(v.bounds(.save) == null and v.bounds(.cancel) != null);
    try expect(v.handle(&m, release).activated == null);
    try std.testing.expectError(error.InvalidControl, v.tryDraw(&m, c, V.hintBar(&.{ .focused = 0 }, &.{}), null));
    const many = [_]V.HintAction{.{ .key = "x" }} ** (hints.max_items + 1);
    try std.testing.expectError(error.TooManyChildren, v.tryDraw(&m, c, V.hintBar(&.{}, &many), null));
}

test "view design system inherits through panels and restores siblings after explicit overrides" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 20, 7);
    defer grid.deinit();
    const sys = System{ .styles = .{
        .rule = .{ .fg = 0x456789 },
        .title = .{ .fg = 0xabcdef },
        .button = .{ .fg = 0x123456 },
    } };
    const paper = System{ .theme = design.preset(.paper) };
    var v = V{ .system = &sys };
    var m = struct {}{};
    const root = V.panel("Heading", &.{
        V.text("Title").semantic(.title),
        V.column(.{}, &.{V.text("Alternate").muted()}).withSystem(&paper).fixed(1),
        V.paragraph("Legacy").withSystem(&paper).themed(Theme.dusk).fixed(1),
        V.button(.save, "Save").onRelease(),
        V.button(.done, "Done").disabled(true),
    });
    try v.tryDraw(&m, grid.canvas(), root, null);
    try expect(grid.cells[0].style.eql(sys.style(.rule, .{})));
    try expect(grid.cells[3].style.eql(sys.style(.title, .{})));
    try expect(grid.cells[21].style.eql(sys.style(.title, .{})));
    try expect(grid.cells[41].style.eql(paper.style(.secondary, .{})));
    try expect(grid.cells[61].style.eql(Theme.dusk.normal()));
    try expect(grid.cells[81].style.eql(sys.style(.button, .{ .focused = true })));
    try expect(grid.cells[101].style.eql(sys.style(.button, .{ .disabled = true })));
    _ = v.handle(&m, mouseEvent(1, 4, .left));
    try v.tryDraw(&m, grid.canvas(), root, null);
    try expect(grid.cells[81].style.eql(sys.style(.button, .{ .pressed = true })));
    v.system = null;
    try v.tryDraw(&m, grid.canvas(), root, null);
    try expect(grid.cells[21].style.eql(v.theme.normal()));
    try expect(v.hit(1, 4) == .save and v.pressed() == .save);
}

test "view design system uses separate list marker and label cues with stable hit targets" {
    const V = TestUI;
    const expect = std.testing.expect;
    var grid = try core.Grid.init(std.testing.allocator, 12, 5);
    defer grid.deinit();
    const sys = System{ .styles = .{
        .field = .{ .bg = 0x234567 },
        .tab = .{ .fg = 0x56789a },
        .row = .{ .fg = 0x112233 },
    } };
    var v = V{};
    var bytes: [32]u8 = undefined;
    var m = struct { query: Field, group: widgets.Selection = .{}, menu: widgets.Selection = .{} }{ .query = Field.init(&bytes) };
    const labels = &.{ "One", "Two", "Three" };
    const root = V.column(.{}, &.{
        V.list(.menu, labels).fixed(3), V.tabs(.group, labels), V.field(.query, "Search"),
    }).withSystem(&sys);
    try v.tryDraw(&m, grid.canvas(), root, null);
    const selected = design.State{ .selected = true, .focused = true };
    try expect(grid.cells[0].style.eql(sys.style(.marker, selected)));
    try expect(grid.cells[1].style.eql(sys.style(.row, selected)));
    try expect(grid.cells[2].style.eql(sys.style(.body, selected)));
    try expect(grid.cells[36].style.eql(sys.style(.tab, .{ .selected = true })));
    try expect(grid.cells[48].style.bg == 0x234567);
    try v.tryDraw(&m, grid.canvas().view(.{ .w = 4, .h = 5 }), root, null);
    try expect(grid.cells[0].cp == 'O' and grid.cells[0].style.attrs.reverse);
    _ = v.handle(&m, mouseEvent(1, 2, .left));
    try expect(m.menu.index == 2);
    try v.tryDraw(&m, grid.canvas(), root, null);
    try expect(grid.cells[24].style.eql(sys.style(.marker, selected)));
}

test "view design system list inherits blended row backgrounds unless explicitly overridden" {
    var grid = try core.Grid.init(std.testing.allocator, 8, 2);
    defer grid.deinit();
    var sys = System{ .styles = .{ .row = .{ .bg = 0xabcdef, .opacity = 0.5 } } };
    var v = TestUI{ .system = &sys };
    var m = struct { menu: widgets.Selection = .{} }{};
    const root = TestUI.list(.menu, &.{ "One", "Two" });
    try v.tryDraw(&m, grid.canvas(), root, null);
    const selected = sys.style(.row, .{ .selected = true, .focused = true }).bg;
    for (grid.cells[0..8]) |cell| try std.testing.expectEqual(selected, cell.style.bg);
    for (grid.cells[8..16]) |cell| try std.testing.expectEqual(sys.style(.row, .{}).bg, cell.style.bg);
    sys.styles.body.bg = 0x123456;
    sys.styles.marker.bg = 0xfedcba;
    try v.tryDraw(&m, grid.canvas(), root, null);
    try std.testing.expectEqual(0xfedcba, grid.cells[0].style.bg);
    try std.testing.expectEqual(selected, grid.cells[1].style.bg);
    try std.testing.expectEqual(0x123456, grid.cells[2].style.bg);
    try std.testing.expectEqual(0x123456, grid.cells[10].style.bg);
}

test "view design system footer patch is scoped to the bar and preserves targets" {
    const V = TestUI;
    const sys = System{ .styles = .{ .footer = .{ .bg = 0x142634 } } };
    var grid = try core.Grid.init(std.testing.allocator, 30, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var v = V{};
    var m = struct {}{};
    const bar = V.hintBar(&.{}, &.{.{ .id = .save, .key = "s", .label = "Save" }});
    const root = V.column(.{}, &.{ bar.withSystem(&sys), V.button(.cancel, "Cancel") });
    try v.tryDraw(&m, c, root, null);
    const bounds = v.bounds(.save).?;
    try std.testing.expect(v.hit(bounds.x, bounds.y) == .save);
    try std.testing.expect(c.get(bounds.x, bounds.y).style.bg == 0x142634);
    try std.testing.expect(c.get(0, 1).style.bg != 0x142634);
}

test "wheel focus skips pointer-only controls in both directions" {
    const V = TestUI;
    var grid = try core.Grid.init(std.testing.allocator, 20, 2);
    defer grid.deinit();
    var v = V{};
    var m = struct {}{};
    var scroll = Scroll{};
    const root = V.scrollColumn(&scroll, .{}, &.{
        V.button(.save, "First"), V.button(.menu, "Mouse").pointerOnly(), V.button(.done, "Last"),
    });
    try v.tryDraw(&m, grid.canvas(), root, null);
    try std.testing.expect(v.focused() == .save and v.bounds(.done) == null);
    _ = v.handle(&m, mouseEvent(0, 0, .wheel_down));
    try std.testing.expect(v.focused() == .done);
    try v.tryDraw(&m, grid.canvas(), root, null);
    try std.testing.expect(v.hit(0, 0) == .menu);
    _ = v.handle(&m, mouseEvent(0, 0, .wheel_up));
    try std.testing.expect(v.focused() == .save);
}

test "background window keeps the keyboard owner, viewport and selection without a live caret" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 8, 4);
    defer grid.deinit();
    const c = grid.canvas();
    var store: [64]u8 = undefined;
    var picks: Picker.Storage(3, 32) = undefined;
    var m = TestModel{ .query = Field.init(&store), .other = try picks.init(&.{ "Osaka", "東京", "横浜" }) };
    try t.expect(m.query.set("0123456789abc"));
    try m.query.selectBytes(10, 13);
    var inspection_data: inspection.Recorder(8) = .{};
    const sink = inspection_data.sink();
    var v = V{ .inspector = sink };
    const root = V.column(.{}, &.{
        V.field(.query, ""),
        V.button(.save, "Save").onRelease(),
        V.list(.menu, &.{ "Osaka", "東京" }).fixed(2),
    });
    v.draw(&m, c, root);
    const cursor = grid.text_cursor.?;
    try t.expect(cursor.x == 7 and c.get(0, 0).cp == '6');
    const state = m.query.editor.first;
    try t.expect(sink.records()[sink.find("query").?].focused);
    try t.expectEqual(Action.redraw, v.handle(&m, .{ .focus = false }).action);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .query and grid.text_cursor == null);
    try t.expect(!sink.records()[sink.find("query").?].focused);
    try t.expectEqual(state, m.query.editor.first);
    try t.expect(c.get(0, 0).cp == '6' and c.get(4, 0).style.attrs.underline);
    try t.expect(!c.get(7, 0).style.attrs.reverse);
    try t.expectEqual(Action.redraw, v.handle(&m, .{ .focus = true }).action);
    v.draw(&m, c, root);
    try t.expectEqual(cursor, grid.text_cursor.?);
    try t.expectEqualStrings("abc", m.query.selected());
    try t.expect(c.get(7, 0).style.attrs.reverse);

    const down = input.Event{ .mouse = .{ .button = .left, .kind = .press, .x = 2, .y = 1 } };
    _ = v.handle(&m, down);
    try t.expect(v.pressed() == .save);
    _ = v.handle(&m, .{ .focus = false });
    v.draw(&m, c, root);
    try t.expect(v.pressed() == null and v.focused() == .save and !c.get(0, 1).style.attrs.reverse);
    _ = v.handle(&m, .{ .focus = true });
    var up = down;
    up.mouse.kind = .release;
    try t.expect(v.handle(&m, up).activated == null);
    v.draw(&m, c, root);
    try t.expect(c.get(0, 1).style.attrs.reverse);
    try t.expect(v.focus(.menu));
    _ = v.handle(&m, keyEvent(.down));
    _ = v.handle(&m, .{ .focus = false });
    v.draw(&m, c, root);
    try t.expect(v.focused() == .menu and m.menu.index == 1);
    try t.expect(c.get(0, 3).style.attrs.underline and !c.get(0, 3).style.attrs.reverse);
    _ = v.handle(&m, .{ .focus = true });
    v.draw(&m, c, root);
    try t.expect(c.get(0, 3).style.attrs.reverse);
}

test "a background window frame disarms a modal even in a host that only forwards keys and mouse" {
    const V = TestUI;
    const t = std.testing;
    const Model = struct {
        v: V,
        modal: bool = false,
        submitted: bool = false,

        pub fn event(self: *@This(), ev: input.Event) Action {
            if (ev == .focus) return .ignore;
            const result = self.v.handle(self, ev);
            if (result.activated == .save) self.modal = true;
            if (result.activated == .status) self.submitted = true;
            if (result.cancelled) self.modal = false;
            return result.action;
        }

        pub fn draw(self: *@This(), c: Canvas, _: @import("app.zig").Frame) void {
            const dialog = V.Dialog{ .title = "Save?", .body = V.row(.{}, &.{
                V.button(.cancel, "Cancel"), V.button(.status, "OK").onRelease(),
            }) };
            self.v.tryDraw(self, c, V.button(.save, "Save"), if (self.modal) dialog else null) catch unreachable;
        }
    };
    const sys = System{ .theme = design.preset(.paper) };
    for ([_]@import("renderer.zig").Mode{ .rgb, .mono }) |mode| {
        var m = Model{ .v = .{ .system = &sys } };
        var s = try @import("testing.zig").init(t.allocator, &m, 60, 12, .{ .mode = mode, .focused_input = true });
        defer s.deinit();
        _ = s.step(0);
        _ = s.press(.enter);
        _ = s.step(0);
        const rect = m.v.bounds(.status).?;
        var click = input.Event{ .mouse = .{ .kind = .press, .button = .left, .x = @intCast(rect.x), .y = @intCast(rect.y) } };
        _ = s.dispatch(click);
        _ = s.step(0);
        try t.expect(m.v.pressed() == .status);
        _ = s.dispatch(.{ .focus = false });
        const bg = s.step(0).?;
        try t.expect(bg.bytes != 0 and m.v.modalActive());
        try t.expect(m.v.focused() == .status and m.v.pressed() == null and m.v.captured() == null);
        const c = s.renderer.canvas();
        try t.expect(!c.get(rect.x, rect.y).style.attrs.reverse);
        _ = s.dispatch(.{ .focus = true });
        click.mouse.kind = .release;
        _ = s.dispatch(click);
        _ = s.step(0);
        try t.expect(!m.submitted and m.v.focused() == .status);
        try t.expect(c.get(rect.x, rect.y).style.attrs.reverse);
        _ = s.press(.escape);
        _ = s.step(0);
        try t.expect(!m.v.modalActive() and m.v.focused() == .save);
    }
}

test "stacked dialogs restore each layer, anchor to previous controls and guard a stale release" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 60, 18);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const c = grid.canvas().view(.{ .x = 3, .y = 1, .w = 52, .h = 16 });
    const root = V.column(.{}, &.{ V.button(.save, "Save"), V.button(.menu, "More") });
    const review = V.Dialog{
        .scope_id = 7,
        .title = "Review",
        .width = 27,
        .height = 6,
        .body = V.column(.{}, &.{ V.button(.cancel, "Cancel"), V.button(.status, "Details") }),
    };
    const help = V.Dialog{
        .scope_id = 9,
        .title = "Help",
        .width = 21,
        .height = 5,
        .anchor = .{ .control = .status },
        .dismiss_outside = true,
        .body = V.column(.{}, &.{ V.button(.other, "Back").onRelease(), V.button(.done, "Next") }),
    };
    try v.tryDrawDialogs(&m, c, root, &.{});
    try t.expect(v.focus(.menu));
    v.drawModal(&m, c, root, review);
    try t.expect(v.focused() == .cancel and v.focus(.status));
    _ = v.invalidate();
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    try v.tryDrawDialogs(&m, c, root, &.{ review, help });
    try t.expectEqual(2, v.modalDepth());
    try t.expectEqual(9, v.modalId().?);
    const f = v.modalBounds().?;
    try t.expect(f.x >= c.ox and f.y >= c.oy and f.x + f.w <= c.ox + c.w and f.y + f.h <= c.oy + c.h);
    try t.expect(v.focused() == .other and v.bounds(.menu) == null and v.bounds(.status) == null);
    try t.expect(!v.focus(.cancel));
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.focused() == .done);
    _ = v.handle(&m, keyEvent(.tab));
    try t.expect(v.focused() == .other);
    const target = v.bounds(.other).?;
    var click = mouseEvent(target.x, target.y, .left);
    _ = v.handle(&m, click);
    try v.tryDrawDialogs(&m, c, root, &.{ review, help });
    try t.expect(v.pressed() == .other);
    var sibling = help;
    sibling.scope_id = 12;
    try v.tryDrawDialogs(&m, c, root, &.{ review, sibling });
    try t.expect(v.captured() == null and v.pressed() == null);
    click.mouse.kind = .release;
    try t.expect(v.handle(&m, click).activated == null);
    const outside = v.handle(&m, mouseEvent(c.ox, c.oy, .left));
    try t.expect(outside.cancelled);
    v.drawModal(&m, c, root, review);
    try t.expect(v.focused() == .status and v.modalId().? == 7);
    var tail = mouseEvent(c.ox, c.oy, .left);
    tail.mouse.kind = .release;
    try t.expect(v.handle(&m, tail).target == null);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .menu and v.modalId() == null and v.modalBounds() == null);
}

test "a changed dialog ancestor interrupts paste even if input bounds and ID match" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 40, 16);
    defer grid.deinit();
    var bytes: [32]u8 = undefined;
    var m = struct { query: Field }{ .query = Field.init(&bytes) };
    var v = V{};
    const c = grid.canvas();
    const root = V.button(.menu, "Open");
    var review = V.Dialog{ .scope_id = 7, .body = V.button(.save, "Save") };
    const entry = V.Dialog{ .scope_id = 9, .body = V.field(.query, "Label") };
    v.draw(&m, c, root);
    v.drawDialogs(&m, c, root, &.{ review, entry });
    try t.expect(v.focused() == .query);
    const area = v.bounds(.query);
    _ = v.handle(&m, .paste_begin);
    _ = v.handle(&m, .{ .paste_byte = 'a' });
    grid.input_targets = .{};
    v.drawDialogs(&m, c, root, &.{ review, entry });
    try t.expect(m.query.paste.active);
    const stable = grid.input_targets;
    grid.input_targets = .{};
    review.scope_id += 1;
    v.drawDialogs(&m, c, root, &.{ review, entry });
    try t.expectEqualDeep(area, v.bounds(.query));
    try t.expect(grid.input_targets.owner != stable.owner and grid.input_targets.pointer != stable.pointer);
    try t.expect(!m.query.paste.active);
    _ = v.handle(&m, .{ .paste_byte = 'b' });
    try t.expect(v.handle(&m, .paste_end).rejected == .query);
    try t.expectEqualStrings("", m.query.value());
    _ = pasteInto(&v, &m, "new");
    try t.expectEqualStrings("new", m.query.value());
    try v.tryDrawDialogs(&m, c, root, &.{review});
    try t.expect(v.focused() == .save);
    v.draw(&m, c, root);
    try t.expect(v.focused() == .menu);
}

test "an invalid dialog chain never paints a partial frame or leaves a stale target" {
    const t = std.testing;
    const V = TestUI;
    var grid = try core.Grid.init(t.allocator, 40, 12);
    defer grid.deinit();
    var m = struct {}{};
    var v = V{};
    const c = grid.canvas();
    const root = V.button(.save, "Save");
    const dialog = V.Dialog{ .scope_id = 4, .body = V.text("Waiting") };
    var stack = [_]V.Dialog{dialog} ** (max_dialogs + 1);
    for (&stack, 1..) |*d, index| d.scope_id = index;
    try v.tryDrawDialogs(&m, c, root, stack[0..max_dialogs]);
    try t.expect(v.modalActive() and v.modalDepth() == max_dialogs and v.focused() == null);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    for ([_]DrawError{ error.DuplicateId, error.InvalidControl, error.TooDeep, error.DuplicateId }, 0..) |expected, i| {
        v.draw(&m, c, root);
        try t.expect(v.focused() == .save);
        c.put(0, 0, '*', .{});
        var bad = dialog;
        bad.scope_id = 0;
        const result = switch (i) {
            0 => v.tryDrawDialogs(&m, c, root, &.{ dialog, dialog }),
            1 => v.tryDrawDialogs(&m, c, root, &.{bad}),
            2 => v.tryDrawDialogs(&m, c, root, &stack),
            else => v.tryDrawDialogs(&m, c, root, &.{.{ .body = V.button(.save, "Again") }}),
        };
        try t.expectError(expected, result);
        try t.expectEqual(@as(u21, '*'), c.get(0, 0).cp);
        try t.expect(v.focused() == null and v.modalId() == null and v.modalBounds() == null);
        try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    }
}

test "review takes the first Escape and reports zero output to the inspector" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 32, 6);
    defer grid.deinit();
    var storage = MultiPicker.Storage(3, 8){};
    var m = struct { other: MultiPicker }{ .other = try storage.init(&.{ "abcd", "efgh", "ijkl" }) };
    m.other.setReviewEnabled(true);
    try t.expect(m.other.setChecked(1, true));
    var recorder = inspection.Recorder(1){};
    var v = TestUI{ .inspector = recorder.sink() };
    const root = TestUI.picker(.other);
    const c = grid.canvas();
    v.draw(&m, c, root);
    try t.expect(v.handle(&m, keyEvent(.f3)).changed == .other);
    try t.expect(m.other.reviewing());
    v.draw(&m, c, root);
    try t.expect(v.handle(&m, keyEvent(.f2)).changed == .other);
    v.draw(&m, c, root);
    const record = recorder.output.records()[0];
    try t.expect(record.picker.?.reviewing and record.picker.?.checked == 0);
    try t.expect(record.input_issue == .no_matches);
    try t.expect(v.handle(&m, keyEvent(.enter)).activated == null);
    const back = v.handle(&m, keyEvent(.escape));
    try t.expect(back.changed == .other and !back.cancelled and !m.other.reviewing());
    v.draw(&m, c, root);
    try t.expect(!recorder.output.records()[0].picker.?.reviewing);
    try t.expect(v.handle(&m, keyEvent(.escape)).cancelled);
}

test "composed fields and standalone editors apply the same translucent patch once" {
    const t = std.testing;
    const V = UI(enum { title, body });
    var bytes: [64]u8 = undefined;
    var m = struct { title: Field, body: TextArea }{
        .title = Field.init(&bytes),
        .body = try TextArea.init(t.allocator, "OK\n下書", 32),
    };
    defer m.body.deinit();
    try t.expect(m.title.set("東京"));
    const extend = input.Event{ .key = .{ .code = .left, .mods = .{ .shift = true } } };
    _ = m.title.handle(extend);
    _ = try m.body.handle(extend);
    for ([_]usize{ 24, 80 }) |w| {
        var tree = try core.Grid.init(t.allocator, w, 6);
        defer tree.deinit();
        var direct = try core.Grid.init(t.allocator, w, 6);
        defer direct.deinit();
        for ([_]design.Preset{ .harbor, .paper, .high_contrast_dark, .high_contrast_light }) |preset| {
            const sys = System{ .theme = design.preset(preset), .styles = .{
                .field = .{ .bg = 0x335577, .opacity = 0.5, .add = .{ .underline = true } },
            } };
            var v = V{ .system = &sys };
            for ([_]bool{ false, true, false }) |disabled| {
                for ([_]bool{ false, true }) |body| {
                    const root = if (body) V.textArea(.body) else V.field(.title, "Title");
                    tree.canvas().clear(sys.theme.normal());
                    direct.canvas().clear(sys.theme.normal());
                    try v.tryDraw(&m, tree.canvas(), root.disabled(disabled), null);
                    const state = design.State{ .focused = true, .disabled = disabled };
                    if (body) m.body.drawStyled(direct.canvas(), &sys, state) else m.title.drawStyled(direct.canvas(), "Title", &sys, state);
                    try t.expectEqualSlices(core.Cell, direct.cells, tree.cells);
                    try t.expectEqual(direct.text_cursor, tree.text_cursor);
                    try t.expectEqual(!disabled, tree.text_cursor != null);
                    try t.expect(tree.cells[0].style.attrs.underline);
                    if (!body) try t.expect(!tree.cells[w].style.attrs.underline);
                }
            }
        }
    }
}

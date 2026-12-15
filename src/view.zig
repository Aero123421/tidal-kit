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

pub const FlowOptions = layout.FlowOptions;

pub const max_depth = forms.max_depth;
const packing = @import("layout_flow.zig");
pub const max_children = packing.capacity;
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
        /// Underline the caption of an unfocused button or checkbox on
        /// pointer motion. Enable terminal.hover separately to receive it.
        button_hover: bool = false,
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
        pointer_hover: ?Hover = null,
        window_focused: bool = true,
        sliding: ?Id = null,
        dialog_frame: ?core.Rect = null,
        dismiss_outside: bool = false,
        guard_release: bool = false,
        drag_state: ?struct { thumb_offset: ?usize = null, bounds: core.Rect } = null,
        paste_owner: ?struct { id: Id, kind: Kind, lost: bool = false } = null,

        const Hover = struct {
            id: Id,
            x: u16,
            y: u16,
            button: ?struct { kind: Kind, caption: u64, bounds: core.Rect, slot: Slot, release: bool, shortcut: ?u21 } = null,
        };

        fn hoverTarget(self: *const Self, id: Id, x: usize, y: usize) ?Hover {
            const ctrl = self.controls[Index.indexOf(id)];
            var target = Hover{ .id = id, .x = @intCast(x), .y = @intCast(y) };
            if (ctrl.kind == .hint) return target;
            if (!self.button_hover or (ctrl.kind != .button and ctrl.kind != .checkbox) or
                !ctrl.caption_visible or self.focused() == id or self.captured_id != null) return null;
            target.button = .{
                .kind = ctrl.kind,
                .caption = ctrl.label_hash,
                .bounds = self.bounds(id) orelse return null,
                .slot = ctrl.slot,
                .release = ctrl.release,
                .shortcut = ctrl.shortcut,
            };
            return target;
        }

        fn appearance(self: *const Self) Appearance {
            return .{ .theme = if (self.system) |sys| sys.theme else self.theme, .system = self.system };
        }

        pub const Result = struct {
            action: Action = .ignore,
            /// A key may clear hover and still belong to the host. After
            /// handling unowned keys, redraw if this flag is set.
            hover_changed: bool = false,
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
                if (axis == .vertical) {
                    _ = try sizing.columnTracks(group.children, c, sizes);
                } else {
                    for (group.children, sizes) |*child, *size_spec| size_spec.* = try child.track(axis, c, false, sizing, null);
                }
                const gap = layout.compactGap(if (axis == .horizontal) c.w else c.h, group.options.gap, sizes);
                _ = layout.splitInto(c, axis, gap, sizes, views) catch unreachable;
            }

            fn track(node: *const Node, axis: layout.Axis, parent: Canvas, auto_fit: bool, sizing: *Sizing, gaps: ?*Flow.Gaps) DrawError!layout.Track {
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
                            return .{ .fixed = try sizing.height(node, parent, gaps) },
                        else => {},
                    }
                }
                if (axis == .vertical) switch (node.content) {
                    .form_row, .hint_bar => return .{ .fixed = try sizing.height(node, parent, gaps) },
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
            fn height(self: *Sizing, node: *const Node, c: Canvas, gaps: ?*Flow.Gaps) DrawError!usize {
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
                const rows = if (is_flow) blk: {
                    const plan = try node.content.flow.place(inner, null, self, null);
                    if (gaps) |out| out.* = plan.gaps;
                    break :blk plan.height;
                } else try self.groupHeight(node, inner);
                return @min(c.h, y +| (2 * border) +| rows);
            }

            // Measure each child once. A fitted flow can spend whole sets
            // of uniform row gaps only after reserving its siblings' tracks.
            // Explicit heights have no discretionary rows.
            fn columnTracks(self: *Sizing, children: []const Node, c: Canvas, sizes: []layout.Track) DrawError!usize {
                var gaps: [max_children]Flow.Gaps = undefined;
                var spare = c.h;
                var has_gaps = false;
                for (children, sizes, gaps[0..children.len]) |*child, *size, *gap| {
                    gap.* = .{};
                    size.* = try child.track(.vertical, c, false, self, gap);
                    if (gap.rows != 0) {
                        size.fixed -= gap.rows;
                        has_gaps = true;
                    }
                    // Match compactGap's minimum for relative tracks.
                    spare -|= switch (size.*) {
                        .fixed => |n| n,
                        .percent => |p| @intFromBool(p != 0),
                        .flex => |weight| @intFromBool(weight != 0),
                    };
                }
                if (!has_gaps) return c.h - spare;
                for (sizes, gaps[0..children.len]) |*size, gap| {
                    if (spare == 0) break;
                    if (gap.rows == 0) continue;
                    const restore = @min(spare, gap.rows);
                    const rows = restore - restore % gap.breaks;
                    size.fixed += rows;
                    spare -= rows;
                }
                return c.h - spare;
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
                var tracks: [max_children]layout.Track = undefined;
                if (node.groupAxis(c.w) == .vertical) {
                    const rows = try self.columnTracks(children, c, tracks[0..children.len]);
                    return rows +| gap *| (children.len -| 1);
                }

                // A child's stack threshold or wrapping width depends on the
                // real horizontal split, including gutters and rounding.
                var areas: [max_children]Canvas = undefined;
                const views = areas[0..children.len];
                try node.placeGroup(c, tracks[0..children.len], views, self);
                var rows: usize = 0;
                for (children, views) |*child, area| {
                    if (area.w != 0) rows = @max(rows, try self.height(child, area, null));
                }
                return rows;
            }
        };

        const Flow = struct {
            options: FlowOptions,
            children: []const Node,

            const Gaps = struct { breaks: usize = 0, rows: usize = 0 };
            const Placement = struct { height: usize, items: forms.Range = .{}, gaps: Gaps = .{} };

            // The parent column measures with no output. A scrolling form
            // needs the remaining lines too, for keyboard-only controls.
            fn place(spec: Flow, c: Canvas, output: ?[]Canvas, sizing: *Sizing, request: ?forms.Request) DrawError!Placement {
                if (output) |areas| @memset(areas, c.view(.{}));
                if (c.w == 0 or c.h == 0 or spec.children.len > max_children)
                    return .{ .height = 0, .items = .{ .end = spec.children.len } };
                var rows = packing.Rows{};
                for (spec.children, 0..) |*child, i| {
                    const w = switch (try child.track(.horizontal, c, true, sizing, null)) {
                        .fixed => |n| @min(c.w, n),
                        .percent => |p| if (p == 0) 0 else @max(1, c.w * @min(p, 100) / 100),
                        .flex => |weight| if (weight == 0) 0 else c.w,
                    };
                    if (w == 0) continue;
                    const h = if (child.vertical) |height| switch (height) {
                        .fixed => |n| @min(c.h, n),
                        else => continue, // Rejected during validation.
                    } else @min(c.h, try sizing.height(child, c.view(.{ .w = w, .h = c.h }), null));
                    if (h == 0) continue;
                    const x = rows.append(i, w, h, c.w, spec.options.gap);
                    if (rows.top >= c.h and request == null) break;
                    if (output) |areas| {
                        areas[i] = c.view(.{ .x = x, .w = w, .h = if (request != null) h else @min(h, c.h - rows.top) });
                    }
                }
                const metrics = rows.finish(spec.children.len, c.h, spec.options.row_gap);
                const areas = output orelse {
                    const breaks = rows.count -| 1;
                    return .{ .height = metrics.height, .gaps = .{ .breaks = breaks, .rows = metrics.gap * breaks } };
                };
                const count = rows.count;
                if (count == 0) return .{ .height = 0, .items = .{ .end = areas.len } };
                const starts = &rows.starts;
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
                    lines = forms.window(rows.heights[0..count], c.h, start, reveal);
                }
                var y = c.oy;
                for (lines.first..lines.end) |line| {
                    const items = areas[starts[line]..starts[line + 1]];
                    const dx = rows.offset(line, c.w, spec.options);
                    for (items) |*item| {
                        if (item.w == 0) continue;
                        item.ox += dx;
                        item.oy = y;
                    }
                    y += rows.heights[line] + metrics.gap;
                }
                return .{ .height = metrics.height, .items = .{ .first = starts[lines.first], .end = starts[lines.end] } };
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
            if (self.focus_id != s.focused_id or self.depth != s.depth) {
                self.input_epoch +%= 1;
                if (self.pointer_hover != null and self.pointer_hover.?.button != null) self.pointer_hover = null;
            }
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
            self.pointer_hover = null;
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
            if (self.pointer_hover) |h| {
                if (changed or !c.grid.window_focused or self.hit(h.x, h.y) != h.id or
                    !std.meta.eql(self.pointer_hover, self.hoverTarget(h.id, h.x, h.y))) self.pointer_hover = null;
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
                    _ = try sizing.columnTracks(children, c, sizes);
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
                    if (self.pointer_hover != null and self.pointer_hover.?.id == node.id) self.pointer_hover = null;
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
                } else if (self.pointer_hover) |h| {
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
                    if (self.pointer_hover != null and self.pointer_hover.?.id == node.id) {
                        // Keep the control surface and checkbox mark neutral.
                        const mark = if (look.system) |sys| sys.style(.button, .{ .hovered = true }) else design.style(t, .control, .{ .hovered = true });
                        const x = if (checked != null) widgets.checkboxLabelStart(label, c.w) else 0;
                        const y = if (checked != null) 0 else (c.h - 1) / 2;
                        const caption = c.view(.{ .x = x, .y = y, .w = c.w -| x, .h = 1 });
                        if (widgets.actionCaption(label, caption.w)) |visible|
                            widgets.label(caption, visible, if (checked != null) .left else .center, mark);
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
            const hover_lost = ev == .focus and !ev.focus and self.pointer_hover != null;
            if (ev == .focus) {
                self.window_focused = ev.focus;
                if (!ev.focus) self.pointer_hover = null;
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
            var result = Result{ .hover_changed = hover_lost };
            if (interrupted or focus_changed) result.action = .redraw;
            if ((ev == .key or ev == .paste_begin) and self.pointer_hover != null and self.pointer_hover.?.button != null) {
                self.pointer_hover = null;
                result.hover_changed = true;
            }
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
                const previous = if (self.pointer_hover) |h| h.id else null;
                self.pointer_hover = if (m.kind == .move and m.button == .none and result.target != null)
                    self.hoverTarget(result.target.?, m.x, m.y)
                else
                    null;
                const next = if (self.pointer_hover) |h| h.id else null;
                if (previous != next) {
                    result.hover_changed = true;
                    result.action = .redraw;
                }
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

// These two tests need private layout functions. Keep the public API
// scenarios in focused suites so each group can run with -Dtest-filter.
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

const fixture = @import("view_test_helpers.zig");
const TestUI = fixture.TestUI;
const keyEvent = fixture.keyEvent;
const mouseEvent = fixture.mouseEvent;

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

test {
    _ = @import("view_controls_test.zig");
    _ = @import("view_editing_test.zig");
    _ = @import("view_layout_test.zig");
    _ = @import("view_focus_test.zig");
    _ = @import("view_style_test.zig");
    _ = @import("scroll_form_test.zig");
    _ = @import("dialog_test.zig");
    _ = @import("view_input_test.zig");
}

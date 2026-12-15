//! Full shortcut labels, including the actions that did not fit the footer.
//! The caller owns the text, the scroll position and all input bindings.
//! No text or canvas is retained. Measurement and paint use the same plan.
const std = @import("std");
const core = @import("core.zig");
const design = @import("design.zig");
const hints = @import("hints.zig");
const uni = @import("unicode.zig");
const Wrapped = @import("widgets.zig").WrappedText;
const max_axis = core.Grid.max_axis;
const limit = hints.max_items;

pub const Position = struct {
    /// Zero-based index in the original array of shortcuts.
    item: usize = 0,
    /// Nonzero only when one action exceeds the entire viewport.
    line: usize = 0,
};

pub const Options = struct {
    first: Position = .{},
    /// Zero uses the defaults. Below this label width the key sits above it.
    gap: usize = 2,
    min_label: usize = 12,
    /// Bit i disables item i, in addition to any disabled action.
    disabled: u64 = 0,
    /// Keys use .title and labels use .body. Only disabled keys dim, so
    /// captions explaining how to enable an action stay legible. Null uses Harbor.
    system: ?*const design.System = null,
};

pub const Layout = struct {
    /// Pass one of these positions back as Options.first. At an edge,
    /// requesting further movement returns the same position.
    first: Position = .{},
    previous: Position = .{},
    next: Position = .{},
    page_up: Position = .{},
    page_down: Position = .{},
    last: Position = .{},
    /// Visible range [first.item, end), including partial tall items.
    end: usize = 0,
    count: usize = 0,
    rows: usize = 0,
    total_rows: usize = 0,
    /// Column of aligned labels. Longer key names get their own row.
    /// Zero means all keys and labels are stacked.
    label_x: usize = 0,
};

const Row = struct {
    key: Wrapped,
    label: Wrapped,
    disabled: bool,
    stacked: bool = false,
    key_rows: usize = 0,
    height: usize = 0,

    fn measure(self: *Row, width: usize, label_x: usize) void {
        const x = if (self.stacked) 0 else label_x;
        const all = std.math.maxInt(usize);
        self.key_rows = self.key.height(width, all);
        const label_rows = self.label.height(width - x, all);
        const rows = if (x == 0) self.key_rows + label_rows else @max(self.key_rows, label_rows);
        self.height = @max(1, rows);
    }

    fn paint(self: Row, c: core.Canvas, label_x: usize, skip: usize, system: *const design.System) void {
        const x = if (self.stacked) 0 else label_x;
        const state = design.State{ .disabled = self.disabled };
        const key_area = c.view(.{ .w = if (x == 0) c.w else x, .h = @min(c.h, self.key_rows -| skip) });
        _ = self.key.draw(key_area, skip, system.style(.title, state));
        const offset = if (x == 0) self.key_rows else 0;
        const y = offset -| skip;
        const label_area = c.view(.{ .x = x, .y = y, .w = c.w - x, .h = c.h -| y });
        _ = self.label.draw(label_area, skip -| offset, system.style(.body, .{}));
    }
};

/// Pack whole shortcuts back from the end. Only split a single shortcut
/// when it could not fit on an otherwise empty page.
fn tail(rows: []const Row, height: usize) Position {
    var i = rows.len;
    var room = height;
    while (i > 0 and rows[i - 1].height <= room) {
        room -= rows[i - 1].height;
        i -= 1;
    }
    if (i != 0 and i == rows.len) return .{ .item = i - 1, .line = rows[i - 1].height - height };
    return .{ .item = i };
}

fn clamp(rows: []const Row, height: usize, last: Position, requested: Position) Position {
    if (requested.item > last.item) return last;
    const line = @min(requested.line, rows[requested.item].height -| height);
    return .{ .item = requested.item, .line = line };
}

fn page(rows: []const Row, height: usize, requested: Position, result: *Layout) void {
    result.last = tail(rows, height);
    const start = clamp(rows, height, result.last, requested);
    result.first = start;
    if (start.line != 0) {
        result.previous = .{ .item = start.item, .line = start.line - 1 };
        result.page_up = .{ .item = start.item, .line = start.line -| height };
    } else if (start.item != 0) {
        const prev = start.item - 1;
        result.previous = .{ .item = prev, .line = rows[prev].height -| height };
        result.page_up = tail(rows[0..start.item], height);
    }

    const remaining = rows[start.item].height - start.line;
    result.rows = @min(remaining, height);
    result.end = start.item + 1;
    if (remaining > height) {
        result.next = .{ .item = start.item, .line = start.line + 1 };
        result.page_down = clamp(rows, height, result.last, .{ .item = start.item, .line = start.line + height });
        return;
    }
    while (result.end < rows.len and result.rows + rows[result.end].height <= height) {
        result.rows += rows[result.end].height;
        result.end += 1;
    }
    result.next = clamp(rows, height, result.last, .{ .item = start.item + 1 });
    result.page_down = clamp(rows, height, result.last, .{ .item = result.end });
}

fn needsTwoCells(rows: []const Row) bool {
    for (rows) |row| {
        var text = row.label.text;
        while (uni.next(text)) |glyph| {
            if (glyph.width > 1) return true;
            text = text[glyph.len..];
        }
    }
    return false;
}

fn plan(width: usize, height: usize, rows: []Row, options: Options) Layout {
    var layout = Layout{ .count = rows.len };
    if (rows.len == 0 or width == 0) return layout;
    const gap = if (options.gap == 0) 2 else options.gap;
    var minimum = if (options.min_label == 0) 12 else options.min_label;
    if (minimum == 1 and needsTwoCells(rows)) minimum = 2;
    // A single long chord should not force every short key onto two rows.
    const key_limit = width -| (gap + minimum);
    for (rows) |*row| {
        const cells = uni.width(row.key.text);
        row.stacked = cells > key_limit or std.mem.indexOfAny(u8, row.key.text, "\r\n") != null;
        if (!row.stacked and cells != 0) layout.label_x = @max(layout.label_x, cells + gap);
    }
    for (rows) |*row| {
        row.measure(width, layout.label_x);
        layout.total_rows += row.height;
    }
    if (height != 0) page(rows, height, options.first, &layout);
    return layout;
}

fn paint(canvas: core.Canvas, rows: []const Row, system: *const design.System, layout: Layout) void {
    canvas.clear(system.style(.body, .{}));
    var skip = layout.first.line;
    var y: usize = 0;
    for (rows[layout.first.item..layout.end]) |row| {
        const h = @min(row.height - skip, canvas.h - y);
        row.paint(canvas.view(.{ .y = y, .w = canvas.w, .h = h }), layout.label_x, skip, system);
        y += h;
        skip = 0;
    }
}

fn render(c: ?core.Canvas, width: usize, height: usize, items: anytype, options: Options) hints.BarError!Layout {
    if (items.len > limit) return error.TooManyHints;
    if (width > max_axis) return error.InvalidWidth;
    if (height > max_axis) return error.InvalidHeight;
    if (options.gap > max_axis or options.min_label > max_axis) return error.InvalidOptions;
    if (items.len < limit and options.disabled >> @intCast(items.len) != 0) return error.InvalidOptions;

    var scratch: [limit]Row = undefined;
    const rows = scratch[0..items.len];
    var remaining: usize = 1 << 20;
    for (items, rows, 0..) |item, *row, i| {
        const is_action = comptime @hasField(@TypeOf(item), "disabled");
        const hint: hints.Item = if (is_action) item.item() else item;
        for ([_][]const u8{ hint.key, hint.label, hint.compact orelse "" }) |text| {
            if (text.len > remaining) return error.InvalidOptions;
            remaining -= text.len;
        }
        row.* = .{
            .key = .{ .text = hint.key, .wrap = .glyph },
            .label = .{ .text = hint.label, .wrap = .prose },
            .disabled = options.disabled & (@as(u64, 1) << @intCast(i)) != 0 or (is_action and item.disabled),
        };
    }
    const result = plan(width, height, rows, options);
    if (c) |canvas| paint(canvas, rows, options.system orelse &design.System{}, result);
    return result;
}

/// Pass an array, array pointer or slice of hints.Item or hints.Action(Id).
/// Use total_rows to size a dialog before drawing. Supply a zero height
/// to measure just the wrapped height. The text budget is 1 MiB.
pub fn measureGuide(width: usize, height: usize, items: anytype, options: Options) hints.BarError!Layout {
    return render(null, width, height, items, options);
}

/// Clear the area and draw a read-only list in declaration order. Unlike
/// a compact bar, this always uses the full label, regardless of priority.
pub fn guide(c: core.Canvas, items: anytype, options: Options) hints.BarError!Layout {
    return render(c, c.w, c.h, items, options);
}

/// Update only options.first from an unmodified navigation key or wheel
/// press inside an absolute screen rectangle. Re-measure at the requested
/// position so multiple keys received between frames never collapse.
/// Returns true for handled events, including movement at either boundary.
pub fn scrollGuide(options: *Options, area: core.Rect, items: anytype, event: @import("input.zig").Event) hints.BarError!bool {
    if (area.w == 0 or area.h == 0) return false;
    const code: @import("input.zig").Code = switch (event) {
        .key => |k| if (k.mods.ctrl or k.mods.alt or k.mods.shift) return false else k.code,
        .mouse => |m| blk: {
            if (m.kind != .press or m.mods.ctrl or m.mods.alt or m.mods.shift or
                m.x < area.x or m.y < area.y or m.x - area.x >= area.w or m.y - area.y >= area.h)
                return false;
            break :blk switch (m.button) {
                .wheel_up => .up,
                .wheel_down => .down,
                else => return false,
            };
        },
        else => return false,
    };
    switch (code) {
        .up, .down, .page_up, .page_down, .home, .end => {},
        else => return false,
    }
    const layout = try measureGuide(area.w, area.h, items, options.*);
    options.first = switch (code) {
        .up => layout.previous,
        .down => layout.next,
        .page_up => layout.page_up,
        .page_down => layout.page_down,
        .home => .{},
        .end => layout.last,
        else => unreachable,
    };
    return true;
}

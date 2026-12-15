//! Borrow a value-only design system for one call. Validation finishes
//! before changing the caller's grid or returning any geometry.
const std = @import("std");
const core = @import("core.zig");
const draw = @import("abi_draw.zig");
const design = @import("design.zig");
const workspace = @import("workspace.zig");
const Context = @import("ffi.zig").Context;
const Rect = draw.Rect;
const max_axis = core.Grid.max_axis;
const automatic = std.math.maxInt(u32);
const max_text = 1 << 20;
const Text = []const u8;

const Patch = extern struct {
    part: u32,
    fg: u32 = automatic,
    bg: u32 = automatic,
    opacity: u32 = 255,
    add: u32 = 0,
    remove: u32 = 0,
};

pub const System = extern struct {
    density: u32 = 0,
    flags: u32 = 0,
    theme: draw.Theme = std.mem.zeroes(draw.Theme),
    inset_cells: u32 = 0,
    gap_cells: u32 = 0,
    styles: ?[*]const Patch = null,
    count: u32 = 0,

    pub fn read(raw: ?*const System) ?design.System {
        var system = design.System{};
        const config = raw orelse return system;
        if (config.flags > 7 or config.count > std.meta.fields(design.Part).len) return null;
        system.density = switch (config.density) {
            0 => .regular,
            1 => .compact,
            2 => .spacious,
            else => return null,
        };
        if (config.flags & 1 != 0) system.theme = draw.checkedTheme(&config.theme) orelse return null;
        if (config.flags & 2 != 0) {
            if (config.inset_cells > max_axis) return null;
            system.inset_cells = config.inset_cells;
        }
        if (config.flags & 4 != 0) {
            if (config.gap_cells > max_axis) return null;
            system.gap_cells = config.gap_cells;
        }
        if (config.count == 0) return system;
        var used = std.EnumSet(design.Part).initEmpty();
        for ((config.styles orelse return null)[0..config.count]) |entry| {
            const part = std.meta.intToEnum(design.Part, entry.part) catch return null;
            if (used.contains(part)) return null;
            used.insert(part);
            const patch = draw.checkedPatch(entry.fg, entry.bg, entry.opacity, entry.add, entry.remove) orelse return null;
            switch (part) {
                inline else => |tag| @field(system.styles, @tagName(tag)) = patch,
            }
        }
        return system;
    }
};

/// Shared validation for controls that support focus and disabled paint.
/// Resolve all values before drawing so a rejected call cannot move a caret.
pub const Control = struct {
    canvas: core.Canvas,
    system: design.System,
    state: design.State,

    pub fn read(ctx: ?*Context, area: ?*const Rect, sys: ?*const System, bits: u32) ?Control {
        const state = draw.checkedState(bits) orelse return null;
        if (state.hovered or state.selected or state.pressed) return null;
        const rect = bounds(area) orelse return null;
        return .{
            .canvas = (ctx orelse return null).renderer.canvas().view(rect),
            .system = System.read(sys) orelse return null,
            .state = state,
        };
    }
};

export fn tidal_system_style(sys: ?*const System, part: u32, state: u32, out: ?*draw.Style) u32 {
    const dest = out orelse return 0;
    const system = System.read(sys) orelse return 0;
    const tag = std.meta.intToEnum(design.Part, part) catch return 0;
    dest.* = draw.Style.from(system.style(tag, draw.checkedState(state) orelse return 0));
    return 1;
}

export fn tidal_system_spacing(sys: ?*const System, width: u32, out: ?*[2]u32) u32 {
    const dest = out orelse return 0;
    const system = System.read(sys) orelse return 0;
    if (width > max_axis) return 0;
    dest.* = .{ @intCast(system.inset(width)), @intCast(system.gap(width)) };
    return 1;
}

const Options = extern struct {
    breakpoint: u32 = 80,
    minimum: u32 = 30,
    maximum: u32 = 52,
    percent: u32 = 40,
    detail_only: u32 = 0,

    fn read(opts: ?*const Options) ?workspace.Options {
        const o = opts orelse return .{};
        if (o.breakpoint > max_axis or o.minimum == 0 or o.minimum > o.maximum or
            o.maximum > max_axis or o.percent > 100 or o.detail_only > 1) return null;
        return .{
            .breakpoint = o.breakpoint,
            .minimum = o.minimum,
            .maximum = o.maximum,
            .percent = @intCast(o.percent),
            .detail_only = o.detail_only == 1,
        };
    }
};

const Layout = extern struct { list: Rect, detail: Rect, has_detail: u32 };

pub fn bounds(raw: ?*const Rect) ?core.Rect {
    const r = (raw orelse return null).area();
    if (r.x +| r.w > max_axis or r.y +| r.h > max_axis) return null;
    return r;
}

export fn tidal_workspace_split(area: ?*const Rect, sys: ?*const System, opts: ?*const Options, out: ?*Layout) u32 {
    const dest = out orelse return 0;
    const system = System.read(sys) orelse return 0;
    const panes = workspace.layout(bounds(area) orelse return 0, system, Options.read(opts) orelse return 0);
    dest.* = .{
        .list = Rect.fromRect(panes.list),
        .detail = Rect.fromRect(panes.detail orelse .{}),
        .has_detail = @intFromBool(panes.detail != null),
    };
    return 1;
}

fn line(ptr: ?[*]const u8, len: u32, remaining: *usize) ?Text {
    if (len == 0) return "";
    if (len > remaining.*) return null;
    remaining.* -= len;
    const bytes = (ptr orelse return null)[0..len];
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.indexOfAny(u8, bytes, "\r\n") != null) return null;
    return bytes;
}

export fn tidal_workspace_panel(ctx: ?*Context, area: ?*const Rect, sys: ?*const System, title: ?[*]const u8, len: u32, inside: ?*Rect) u32 {
    const out = inside orelse return 0;
    const system = System.read(sys) orelse return 0;
    const c = draw.canvas(ctx, area) orelse return 0;
    var remaining: usize = max_text;
    const name = line(title, len, &remaining) orelse return 0;
    out.* = Rect.from(workspace.panel(c, system, name));
    return 1;
}

const Heading = extern struct {
    title: ?[*]const u8 = null,
    title_len: u32 = 0,
    context: ?[*]const u8 = null,
    context_len: u32 = 0,
    meta: ?[*]const u8 = null,
    meta_len: u32 = 0,
    inset: u32 = automatic,
};

export fn tidal_workspace_heading(ctx: ?*Context, area: ?*const Rect, sys: ?*const System, heading: ?*const Heading) u32 {
    const h = heading orelse return 0;
    if (h.inset != automatic and h.inset > max_axis) return 0;
    const system = System.read(sys) orelse return 0;
    const c = draw.canvas(ctx, area) orelse return 0;
    var remaining: usize = max_text;
    workspace.heading(c, system, .{
        .title = line(h.title, h.title_len, &remaining) orelse return 0,
        .context = line(h.context, h.context_len, &remaining) orelse return 0,
        .meta = line(h.meta, h.meta_len, &remaining) orelse return 0,
        .inset = if (h.inset == automatic) null else h.inset,
    });
    return 1;
}

const StatusFact = extern struct {
    text: ?[*]const u8 = null,
    text_len: u32 = 0,
    short_text: ?[*]const u8 = null,
    short_len: u32 = 0,
    part: u32 = 0,
    priority: u32 = 0,
    trailing: u32 = 0,
    reserve_cells: u32 = 0,
};

const StatusSlot = extern struct { bounds: Rect, form: u32 };

export fn tidal_workspace_status(ctx: ?*Context, area: ?*const Rect, sys: ?*const System, facts: ?[*]const StatusFact, count: u32, out: ?[*]StatusSlot) u32 {
    const rect = bounds(area) orelse return 0;
    const system = System.read(sys) orelse return 0;
    if (count > workspace.max_facts or (count != 0 and (facts == null or out == null))) return 0;
    var storage: [workspace.max_facts]workspace.Fact = undefined;
    const items = storage[0..count];
    var remaining: usize = max_text;
    for (items, 0..) |*item, i| {
        const raw = facts.?[i];
        if (raw.priority > 255 or raw.trailing > 1) return 0;
        item.* = .{
            .text = line(raw.text, raw.text_len, &remaining) orelse return 0,
            .short = line(raw.short_text, raw.short_len, &remaining) orelse return 0,
            .part = std.meta.intToEnum(design.Part, raw.part) catch return 0,
            .priority = @intCast(raw.priority),
            .trailing = raw.trailing == 1,
            .reserve_cells = raw.reserve_cells,
        };
    }
    const layout = if (ctx) |surface|
        workspace.paintStatus(surface.renderer.canvas().view(rect), system, items) catch return 0
    else
        workspace.measureStatus(rect, system, items) catch return 0;
    for (layout.placements(), 0..) |slot, i|
        out.?[i] = .{ .bounds = Rect.fromRect(slot.bounds), .form = @intFromEnum(slot.form) };
    return 1;
}

const Row = extern struct {
    label: ?[*]const u8 = null,
    label_len: u32 = 0,
    meta: ?[*]const u8 = null,
    meta_len: u32 = 0,
    state: u32 = 0,
    strong: u32 = 0,
    minimum: u32 = 12,
    match_start: u32 = 0,
    match_end: u32 = 0,

    fn read(self: Row) ?workspace.Row {
        if (self.strong > 1 or self.minimum > max_axis) return null;
        var remaining: usize = max_text;
        const label = line(self.label, self.label_len, &remaining) orelse return null;
        const meta = line(self.meta, self.meta_len, &remaining) orelse return null;
        const start = self.match_start;
        const end = self.match_end;
        if (start != 0 or end != 0) {
            if (start >= end or end > label.len or label[start] & 0xc0 == 0x80 or
                (end < label.len and label[end] & 0xc0 == 0x80)) return null;
        }
        return .{
            .label = label,
            .meta = meta,
            .state = draw.checkedState(self.state) orelse return null,
            .strong = self.strong == 1,
            .minimum = self.minimum,
            .match = if (end == 0) null else .{ .start = start, .end = end },
        };
    }
};

const RowLayout = extern struct { label: Rect, meta: Rect, label_cells: u32, clipped: u32 };

export fn tidal_workspace_row(ctx: ?*Context, area: ?*const Rect, sys: ?*const System, row: ?*const Row, out: ?*RowLayout) u32 {
    const dest = out orelse return 0;
    const system = System.read(sys) orelse return 0;
    const data = (row orelse return 0).read() orelse return 0;
    const result = if (ctx) |surface|
        workspace.paintRow(draw.canvas(surface, area) orelse return 0, system, data)
    else
        workspace.measureRow(bounds(area) orelse return 0, system, data);
    dest.* = .{
        .label = Rect.fromRect(result.label),
        .meta = Rect.fromRect(result.meta),
        .label_cells = @intCast(result.label_cells),
        .clipped = @intFromBool(result.clipped),
    };
    return 1;
}

const t = std.testing;
const frame = Rect{ .x = 2, .y = 1, .w = 80, .h = 3 };

test "workspace ABI checks every style and state before producing output" {
    const sentinel = draw.Style{ .fg = 5, .bg = 6, .attrs = 3 };
    var style = sentinel;
    var spacing: [2]u32 = .{ 99, 99 };
    var layout: Layout = .{ .list = frame, .detail = frame, .has_detail = 9 };
    const invalid = [_]System{
        .{ .density = 3 },                    .{ .flags = 8 },                    .{ .count = 1 },                                                                                            .{ .styles = &.{.{ .part = 0 }}, .count = 18 },
        .{ .flags = 2, .inset_cells = 8193 }, .{ .flags = 4, .gap_cells = 8193 }, .{ .flags = 1, .theme = .{ .bg = 0, .fg = 0, .accent = 0x1000000, .muted = 0, .edge = 0, .selected = 0 } },
    };
    for (&invalid) |*sys| {
        try t.expectEqual(0, tidal_system_style(sys, 0, 0, &style));
        try t.expectEqual(0, tidal_system_spacing(sys, 96, &spacing));
        try t.expectEqual(0, tidal_workspace_split(&frame, sys, null, &layout));
    }
    const invalid_patches = [_]Patch{
        .{ .part = 17 },           .{ .part = 0 },               .{ .part = 1, .fg = 0x1000000 }, .{ .part = 1, .bg = 0xfffffffe },
        .{ .part = 1, .add = 64 }, .{ .part = 1, .remove = 64 }, .{ .part = 1, .opacity = 256 },
    };
    for (invalid_patches) |bad| {
        const sys = System{ .count = 2, .styles = &.{ .{ .part = 0 }, bad } };
        try t.expectEqual(0, tidal_system_style(&sys, 1, 2, &style));
    }
    try t.expectEqual(0, tidal_system_style(null, 0, 32, &style));
    try t.expectEqual(0, tidal_system_style(null, 0xffffffff, 0, &style));
    try t.expectEqual(0, tidal_system_style(null, 0, 0, null));
    try t.expectEqual(0, tidal_system_spacing(null, 8193, &spacing));
    try t.expectEqual(0, tidal_workspace_split(null, null, null, &layout));
    try t.expectEqual(0, tidal_workspace_split(&.{ .x = 8192, .y = 0, .w = 1, .h = 1 }, null, null, &layout));
    for (&[_]Options{ .{ .percent = 101 }, .{ .maximum = 8193 }, .{ .minimum = 76 }, .{ .minimum = 0 }, .{ .breakpoint = 8193 }, .{ .detail_only = 2 } }) |*opts| {
        try t.expectEqual(0, tidal_workspace_split(&frame, null, opts, &layout));
    }
    try t.expectEqualDeep(sentinel, style);
    try t.expectEqualDeep([2]u32{ 99, 99 }, spacing);
    try t.expectEqual(9, layout.has_detail);
    try t.expectEqual(1, tidal_workspace_split(&frame, null, null, &layout));
    try t.expectEqualDeep(Rect{ .x = 2, .y = 1, .w = 32, .h = 3 }, layout.list);
    try t.expectEqualDeep(Rect{ .x = 36, .y = 1, .w = 46, .h = 3 }, layout.detail);
    try t.expectEqual(1, tidal_system_spacing(null, 96, &spacing));
    try t.expectEqualDeep([2]u32{ 1, 2 }, spacing);
    const theme = design.preset(.paper);
    const sys = System{ .flags = 7, .theme = draw.fromTheme(theme), .gap_cells = 0, .inset_cells = 3, .styles = &.{.{ .part = 1, .fg = 0, .opacity = 128, .add = 4, .remove = 1 }}, .count = 1 };
    try t.expectEqual(1, tidal_system_spacing(&sys, 5, &spacing));
    try t.expectEqualDeep([2]u32{ 2, 0 }, spacing);
    try t.expectEqual(1, tidal_system_style(&sys, 1, 0, &style));
    try t.expectEqualDeep(draw.Style{ .fg = core.mix(theme.fg, 0, 128.0 / 255.0), .bg = theme.bg, .attrs = 4 }, style);
}

test "workspace ABI borrows UTF-8 for one call and invalid rows are atomic" {
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 84, 5), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    defer ctx.output.deinit();
    const c = ctx.renderer.canvas();
    c.fill(c.bounds(), '#', .{});
    var output = RowLayout{ .label = frame, .meta = frame, .label_cells = 101, .clipped = 9 };
    const expected = output;
    const invalid = [_]Row{
        .{ .label_len = 1 },                                 .{ .meta_len = 1 },                                                  .{ .label = "x", .label_len = max_text + 1 },
        .{ .label = "\xff", .label_len = 1 },                .{ .meta = "z\r", .meta_len = 2 },                                   .{ .state = 64 },
        .{ .strong = 2 },                                    .{ .minimum = 8193 },                                                .{ .label = "海", .label_len = 3, .match_start = 1, .match_end = 3 },
        .{ .label = "海", .label_len = 3, .match_end = 1 }, .{ .label = "x", .label_len = 1, .match_start = 1, .match_end = 1 }, .{ .label = "x", .label_len = 1, .match_end = 2 },
    };
    for (&invalid) |*bad| {
        try t.expectEqual(0, tidal_workspace_row(&ctx, &frame, null, bad, &output));
        try t.expectEqual(0, tidal_workspace_row(null, &frame, null, bad, &output));
    }
    try t.expectEqual(0, tidal_workspace_row(&ctx, &frame, null, &.{}, null));
    try t.expectEqual(0, tidal_workspace_heading(&ctx, &frame, null, &.{ .meta = "ok\n", .meta_len = 3 }));
    try t.expectEqual(0, tidal_workspace_heading(&ctx, &frame, null, &.{ .inset = 8193 }));
    try t.expectEqual(0, tidal_workspace_heading(&ctx, &frame, null, &.{ .title = "x", .title_len = 1, .context = "y", .context_len = max_text }));
    var inside = frame;
    try t.expectEqual(0, tidal_workspace_panel(&ctx, &frame, null, null, 1, &inside));
    try t.expectEqualDeep(frame, inside);
    try t.expectEqualDeep(expected, output);
    for (ctx.renderer.grid.cells) |cell| try t.expectEqual(@as(u21, '#'), cell.cp);
    try t.expectEqual(1, tidal_workspace_panel(&ctx, &frame, null, "Title", 5, &inside));
    try t.expectEqualDeep(Rect{ .x = 3, .y = 2, .w = 78, .h = 1 }, inside);
    try t.expectEqual(1, tidal_workspace_heading(&ctx, &inside, null, &.{ .title = "海", .title_len = 3 }));
    try t.expectEqual(@as(u21, '海'), c.get(4, 2).cp);
    const row = Row{ .label = "海.txt", .label_len = 7, .match_end = 3, .meta = "42", .meta_len = 2, .state = 6 };
    var measured: RowLayout = undefined;
    try t.expectEqual(1, tidal_workspace_row(null, &inside, null, &row, &measured));
    try t.expectEqual(1, tidal_workspace_row(&ctx, &inside, null, &row, &output));
    try t.expectEqualDeep(measured, output);
    try t.expectEqual(@as(u32, 6), output.label_cells);
    try t.expect(c.get(4, 2).style.attrs.reverse);
    try t.expectEqual(@as(u21, '#'), c.get(1, 2).cp);
}

test "status ABI rejects a malformed last item before writing any cells or slots" {
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 84, 5), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    defer ctx.output.deinit();
    const c = ctx.renderer.canvas();
    c.fill(c.bounds(), '#', .{});
    const sentinel = [_]StatusSlot{.{ .bounds = frame, .form = 9 }} ** 2;
    var out = sentinel;
    const ok = StatusFact{ .text = "海", .text_len = 3, .part = 2 };
    var items = [_]StatusFact{ ok, ok };
    try t.expectEqual(0, tidal_workspace_status(&ctx, &frame, null, &items, 65, &out));
    try t.expectEqual(0, tidal_workspace_status(&ctx, &frame, null, null, 2, &out));
    try t.expectEqual(0, tidal_workspace_status(&ctx, &frame, null, &items, 2, null));
    for ([_]StatusFact{
        .{ .text_len = 1 },
        .{ .text = "A", .text_len = 1, .priority = 256 },
        .{ .text = "A", .text_len = 1, .trailing = 2 },
        .{ .text = "A", .text_len = 1, .part = 17 },
        .{ .text = "A", .text_len = 1, .reserve_cells = 8193 },
        .{ .text = "A", .text_len = 1, .short_text = "x\x00", .short_len = 2 },
        .{ .text = "A", .text_len = max_text },
    }) |bad| {
        items[1] = bad;
        try t.expectEqual(0, tidal_workspace_status(&ctx, &frame, null, &items, 2, &out));
        try t.expectEqual(0, tidal_workspace_status(null, &frame, null, &items, 2, &out));
    }
    try t.expectEqualDeep(sentinel, out);
    for (ctx.renderer.grid.cells) |cell| try t.expectEqual(@as(u21, '#'), cell.cp);
    items[1] = ok;
    items[1].trailing = 1;
    var plan = sentinel;
    try t.expectEqual(1, tidal_workspace_status(null, &frame, null, &items, 2, &plan));
    try t.expectEqual(1, tidal_workspace_status(&ctx, &frame, null, &items, 2, &out));
    try t.expectEqualDeep(plan, out);
    try t.expectEqual(@as(u21, '海'), c.get(80, 1).cp);
    try t.expectEqual(1, tidal_workspace_status(&ctx, &frame, null, null, 0, null));
    try t.expectEqual(@as(u21, ' '), c.get(80, 1).cp);
}

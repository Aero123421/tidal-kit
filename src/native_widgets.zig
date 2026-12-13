//! Native component bindings. Region coordinates are absolute. A picker owns
//! all memory needed after the call, including its UTF-8 label bytes.
const std = @import("std");
const builtin = @import("builtin");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const layout = @import("layout.zig");
const input = @import("input.zig");
const richtext = @import("richtext.zig");
const Picker = @import("picker.zig").Picker;
const Context = @import("ffi.zig").Context;
const allocator = if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const failed = std.math.maxInt(u32);
const max_tracks = 64;

pub const Rect = extern struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,

    fn from(c: core.Canvas) Rect {
        return .{ .x = @intCast(c.ox), .y = @intCast(c.oy), .w = @intCast(c.w), .h = @intCast(c.h) };
    }
};

const Track = extern struct { kind: u32, value: u32 };
pub const Theme = extern struct { bg: u32, fg: u32, muted: u32, edge: u32, accent: u32, selected: u32 };

pub fn theme(raw: ?*const Theme) widgets.Theme {
    const t = raw orelse return .{};
    var ret: widgets.Theme = .{};
    inline for (std.meta.fields(Theme)) |field| @field(ret, field.name) = @field(t, field.name) & 0xffffff;
    return ret;
}

pub fn canvas(ctx: ?*Context, area: ?*const Rect) ?core.Canvas {
    const r = area orelse return null;
    return (ctx orelse return null).renderer.canvas().view(.{ .x = r.x, .y = r.y, .w = r.w, .h = r.h });
}

fn text(bytes: ?[*]const u8, len: u32) ?[]const u8 {
    if (len == 0) return "";
    if (len > 1 << 20) return null;
    return (bytes orelse return null)[0..len];
}

export fn tidal_layout_split(ctx: ?*Context, area: ?*const Rect, axis: u32, gap: u32, raw: ?[*]const Track, count: u32, out: ?[*]Rect) u32 {
    const c = canvas(ctx, area) orelse return 0;
    if (axis > 1 or count == 0 or count > max_tracks) return 0;
    const dest = out orelse return 0;
    var tracks: [max_tracks]layout.Track = undefined;
    var results: [max_tracks]core.Canvas = undefined;
    for ((raw orelse return 0)[0..count], 0..) |t, i| {
        tracks[i] = switch (t.kind) {
            0 => .{ .fixed = t.value },
            1 => if (t.value <= 100) .{ .percent = @intCast(t.value) } else return 0,
            2 => .{ .flex = std.math.cast(u16, t.value) orelse return 0 },
            else => return 0,
        };
    }
    const cells = layout.splitInto(c, if (axis == 0) .horizontal else .vertical, gap, tracks[0..count], &results) catch unreachable;
    for (cells, 0..) |v, i| dest[i] = Rect.from(v);
    return 1;
}

export fn tidal_label(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, alignment: u32, colors: ?*const Theme) u32 {
    if (alignment > 2) return 0;
    widgets.label(canvas(ctx, area) orelse return 0, text(raw, len) orelse return 0, @enumFromInt(alignment), theme(colors).normal());
    return 1;
}

export fn tidal_button(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, focused: u32, colors: ?*const Theme) u32 {
    if (focused > 1) return 0;
    widgets.button(canvas(ctx, area) orelse return 0, text(raw, len) orelse return 0, focused == 1, theme(colors));
    return 1;
}

export fn tidal_panel_title(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, colors: ?*const Theme, out: ?*Rect) u32 {
    const dest = out orelse return 0;
    dest.* = Rect.from(widgets.panel(canvas(ctx, area) orelse return 0, text(raw, len) orelse return 0, theme(colors)));
    return 1;
}

export fn tidal_paragraph(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, colors: ?*const Theme) u32 {
    return @intCast(widgets.paragraph(canvas(ctx, area) orelse return failed, text(raw, len) orelse return failed, theme(colors).normal()));
}

export fn tidal_markdown(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, first: u32, colors: ?*const Theme) u32 {
    const t = theme(colors);
    return @intCast(richtext.markdownAt(canvas(ctx, area) orelse return failed, text(raw, len) orelse return failed, first, .{
        .bg = t.bg,
        .fg = t.fg,
        .accent = t.accent,
        .muted = t.muted,
        .code_bg = t.selected,
    }));
}

const charts = @import("charts.zig");
const max_bars = 131072;
const Bar = extern struct {
    up: u32,
    down: u32,
    muted: u8,

    fn read(value: Bar) charts.Bar {
        return .{ .up = value.up, .down = value.down, .muted = value.muted != 0 };
    }
};
const BarOptions = extern struct { selected: u32 = 0, logarithmic: u32 = 0, monochrome: u32 = 0 };
const BarRange = extern struct { first: u32, end: u32 };
const Plot = extern struct {
    area: Rect,
    count: u32,
    columns: u32,
    axis: u32,

    // Foreign callers can supply arbitrary geometry. Bound all products
    // used in Plot.at and Plot.band, including on 32-bit targets.
    fn checked(self: Plot) ?charts.Plot {
        const a = self.area;
        if (self.count > max_bars) return null;
        const plot = charts.Plot.init(.{ .x = a.x, .y = a.y, .w = a.w, .h = a.h }, self.count);
        if (self.columns != plot.columns or self.columns == 0 or self.axis < a.y or self.axis >= a.y + a.h) return null;
        return plot;
    }
};

export fn tidal_diverging_bars(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const Bar, count: u32, options: ?*const BarOptions, out: ?*Plot) u32 {
    const c = canvas(ctx, area) orelse return 0;
    const dest = out orelse return 0;
    const opts = if (options) |o| o.* else BarOptions{};
    if (count > max_bars or opts.selected > count or opts.logarithmic > 1 or opts.monochrome > 1) return 0;
    const bars: []const Bar = if (count == 0) &.{} else (raw orelse return 0)[0..count];
    for (bars) |b| if (b.muted > 1) return 0;
    const plot = charts.divergingBarsFrom(c, bars, .{
        .selected = if (opts.selected == 0) null else opts.selected - 1,
        .scale = if (opts.logarithmic == 1) .logarithmic else .linear,
        .monochrome = opts.monochrome == 1 or ctx.?.renderer.mode == .mono,
    }, Bar.read);
    dest.* = .{ .area = Rect.from(c), .count = count, .columns = @intCast(plot.columns), .axis = @intCast(plot.axis) };
    return 1;
}

export fn tidal_plot_at(raw: ?*const Plot, x: u32, y: u32, out: ?*BarRange) u32 {
    const plot = (raw orelse return 0).checked() orelse return 0;
    const hit = plot.at(x, y) orelse return 0;
    (out orelse return 0).* = .{ .first = @intCast(hit.first), .end = @intCast(hit.end) };
    return 1;
}

export fn tidal_plot_band(raw: ?*const Plot, index: u32, out: ?*Rect) u32 {
    const plot = (raw orelse return 0).checked() orelse return 0;
    const b = plot.band(index) orelse return 0;
    (out orelse return 0).* = .{ .x = @intCast(b.x), .y = @intCast(b.y), .w = @intCast(b.w), .h = @intCast(b.h) };
    return 1;
}

const OwnedPicker = struct {
    arena: std.heap.ArenaAllocator,
    picker: Picker,
    scratch: [2048]u8,

    fn init(bytes: []const u8) !*OwnedPicker {
        const count = std.mem.count(u8, bytes, "\x00");
        if (count > 131072 or (bytes.len != 0 and bytes[bytes.len - 1] != 0) or
            !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidLabels;
        const self = try allocator.create(OwnedPicker);
        errdefer allocator.destroy(self);
        self.arena = std.heap.ArenaAllocator.init(allocator);
        errdefer self.arena.deinit();
        const mem = self.arena.allocator();
        const labels = try mem.alloc([]const u8, count);
        const copy = try mem.dupe(u8, bytes);
        var it = std.mem.splitScalar(u8, copy, 0);
        for (labels) |*label| label.* = it.next().?;
        self.picker = try Picker.init(labels, try mem.alloc(usize, count), &self.scratch);
        return self;
    }
};

export fn tidal_picker_create(bytes: ?[*]const u8, len: u32) ?*OwnedPicker {
    if (len > 16 << 20) return null;
    const packed_labels = if (len == 0) "" else (bytes orelse return null)[0..len];
    return OwnedPicker.init(packed_labels) catch null;
}

export fn tidal_picker_destroy(handle: ?*OwnedPicker) void {
    const self = handle orelse return;
    self.arena.deinit();
    allocator.destroy(self);
}

export fn tidal_picker_reset(handle: ?*OwnedPicker) void {
    if (handle) |self| self.picker.reset();
}

export fn tidal_picker_count(handle: ?*const OwnedPicker) u32 {
    const self = handle orelse return 0;
    return @intCast(self.picker.count);
}

export fn tidal_picker_selected(handle: ?*const OwnedPicker) u32 {
    const self = handle orelse return 0;
    return @intCast((self.picker.selected() orelse return 0) + 1);
}

export fn tidal_picker_query(handle: ?*const OwnedPicker, out: ?[*]u8, capacity: u32) u32 {
    const self = handle orelse return failed;
    const s = self.picker.query();
    if (capacity >= s.len) if (out) |ptr| {
        @memcpy(ptr[0..s.len], s);
    };
    return @intCast(s.len);
}

fn decode(raw: *const [6]u32) ?input.Event {
    const tag, const code, const cp, const mask, const x, const y = raw.*;
    if (mask > 7) return null;
    const mods = input.Mods{ .ctrl = mask & 1 != 0, .alt = mask & 2 != 0, .shift = mask & 4 != 0 };
    return switch (tag) {
        1 => if (code > @intFromEnum(input.Code.f12) or cp > 0x10ffff or (cp >= 0xd800 and cp <= 0xdfff)) null else .{
            .key = .{ .code = @enumFromInt(code), .cp = @intCast(cp), .mods = mods },
        },
        2 => if (code > @intFromEnum(input.MouseButton.wheel_right) or cp > @intFromEnum(input.MouseKind.move)) null else .{
            .mouse = .{ .button = @enumFromInt(code), .kind = @enumFromInt(cp), .mods = mods, .x = x, .y = y },
        },
        3 => if (cp <= 1) .{ .focus = cp == 1 } else null,
        4 => .paste_begin,
        5 => if (cp <= 255) .{ .paste_byte = @intCast(cp) } else null,
        6 => .paste_end,
        else => null,
    };
}

pub fn eventFromWords(in: ?*const [6]u32) ?input.Event {
    const raw = in orelse return null;
    var words: [6]u32 = undefined;
    for (raw, 0..) |word, i| words[i] = std.mem.littleToNative(u32, word);
    return decode(&words);
}

export fn tidal_picker_event(handle: ?*OwnedPicker, in: ?*const [6]u32) u32 {
    const self = handle orelse return failed;
    const event = eventFromWords(in) orelse return failed;
    return switch (self.picker.handle(event)) {
        .ignored => 0,
        .changed => 1,
        .cancelled => 2,
        .rejected => 3,
        .chosen => |i| @intCast(4 + i),
    };
}

export fn tidal_picker_draw(handle: ?*OwnedPicker, ctx: ?*Context, area: ?*const Rect, focused: u32, colors: ?*const Theme) u32 {
    const self = handle orelse return 0;
    if (focused > 1) return 0;
    self.picker.drawFocused(canvas(ctx, area) orelse return 0, theme(colors), focused == 1);
    return 1;
}

const TextArea = @import("textarea.zig");

export fn tidal_textarea_create(raw: ?[*]const u8, len: u32, max_bytes: u32) ?*TextArea {
    const bytes = text(raw, len) orelse return null;
    const h = allocator.create(TextArea) catch return null;
    h.* = TextArea.init(allocator, bytes, max_bytes) catch {
        allocator.destroy(h);
        return null;
    };
    return h;
}

export fn tidal_textarea_destroy(handle: ?*TextArea) void {
    const h = handle orelse return;
    h.deinit();
    allocator.destroy(h);
}

export fn tidal_textarea_set(handle: ?*TextArea, raw: ?[*]const u8, len: u32) u32 {
    const h = handle orelse return 0;
    h.set(text(raw, len) orelse return 0) catch return 0;
    return 1;
}

export fn tidal_textarea_insert(handle: ?*TextArea, raw: ?[*]const u8, len: u32) u32 {
    const h = handle orelse return 0;
    h.insert(text(raw, len) orelse return 0) catch return 0;
    return 1;
}

export fn tidal_textarea_text(handle: ?*const TextArea, out: ?[*]u8, capacity: u32) u32 {
    const h = handle orelse return failed;
    const bytes = h.text();
    if (capacity >= bytes.len) if (out) |ptr| {
        @memcpy(ptr[0..bytes.len], bytes);
    };
    return @intCast(bytes.len);
}

export fn tidal_textarea_state(handle: ?*const TextArea, out: ?*[5]u32) u32 {
    const h = handle orelse return 0;
    const dest = out orelse return 0;
    const s = h.state();
    dest.* = .{ @intCast(s.row), @intCast(s.column), @intCast(s.line_count), @intCast(s.selection.start), @intCast(s.selection.end) };
    return 1;
}

export fn tidal_textarea_event(handle: ?*TextArea, in: ?*const [6]u32) u32 {
    const h = handle orelse return failed;
    const event = eventFromWords(in) orelse return failed;
    return @intFromEnum(h.handle(event) catch return failed);
}

export fn tidal_textarea_draw(handle: ?*TextArea, ctx: ?*Context, area: ?*const Rect, focused: u32, colors: ?*const Theme) u32 {
    const h = handle orelse return 0;
    if (focused > 1) return 0;
    h.draw(canvas(ctx, area) orelse return 0, focused == 1, theme(colors));
    return 1;
}

fn dispatch(handle: *OwnedPicker, words: [6]u32) u32 {
    var v: [6]u32 = undefined;
    for (words, 0..) |word, i| v[i] = std.mem.nativeToLittle(u32, word);
    return tidal_picker_event(handle, &v);
}

test "owned native picker rejects malformed data and invalid event codes without changing state" {
    const t = std.testing;
    try t.expect(tidal_picker_create("abc", 3) == null);
    try t.expect(tidal_picker_create("\xff\x00", 2) == null);
    try t.expect(tidal_picker_create(null, 1) == null);
    try t.expect(tidal_picker_create(null, 1 << 25) == null);
    const p = tidal_picker_create(null, 0).?;
    defer tidal_picker_destroy(p);
    try t.expectEqual(0, tidal_picker_count(p));
    try t.expectEqual(0, tidal_picker_selected(p));
    for ([_][6]u32{
        .{ 1, 28, 0, 0, 0, 0 },  .{ 1, 0, 0xd800, 0, 0, 0 }, .{ 2, 0, 3, 0, 0, 0 },
        .{ 2, 8, 0, 0, 0, 0 },   .{ 3, 0, 99, 0, 0, 0 },     .{ 5, 0, 256, 0, 0, 0 },
        .{ 1, 0, 'j', 8, 0, 0 }, .{ 9, 0, 0, 0, 0, 0 },
    }) |invalid| try t.expectEqual(failed, dispatch(p, invalid));
    try t.expectEqual(0, tidal_picker_query(p, null, 0));
}

test "native picker preserves duplicates, copies bytes and records clicks in screen coordinates" {
    const t = std.testing;
    var labels = "one\x00海\x00two\x00海\x00".*;
    const p = tidal_picker_create(&labels, labels.len).?;
    defer tidal_picker_destroy(p);
    @memset(&labels, 0);
    try t.expectEqual(1, dispatch(p, .{ 1, 0, '海', 0, 0, 0 }));
    try t.expectEqual(2, tidal_picker_count(p));
    try t.expectEqual(2, tidal_picker_selected(p));
    var small = [_]u8{ 42, 42, 42 };
    try t.expectEqual(3, tidal_picker_query(p, &small, 2));
    try t.expectEqual(42, small[0]);
    try t.expectEqual(3, tidal_picker_query(p, &small, 3));
    try t.expectEqualStrings("海", &small);
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 40, 12), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    const r = Rect{ .x = 7, .y = 3, .w = 20, .h = 6 };
    try t.expectEqual(1, tidal_picker_draw(p, &ctx, &r, 1, null));
    try t.expectEqual(1, dispatch(p, .{ 2, 0, 0, 0, 10, 5 }));
    try t.expectEqual(4, tidal_picker_selected(p));
    try t.expectEqual(4 + 3, dispatch(p, .{ 1, 1, 0, 0, 0, 0 }));
    tidal_picker_reset(p);
    try t.expectEqual(4, tidal_picker_count(p));
    try t.expectEqual(1, tidal_picker_selected(p));
}

test "native layout clips the parent before partitioning and does not partially write on error" {
    const t = std.testing;
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 40, 12), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    const area = Rect{ .x = 8, .y = 5, .w = failed, .h = failed };
    var out = [_]Rect{area} ** 3;
    var tracks = [_]Track{ .{ .kind = 0, .value = 4 }, .{ .kind = 2, .value = 3 }, .{ .kind = 1, .value = 101 } };
    try t.expectEqual(0, tidal_layout_split(&ctx, &area, 0, 1, &tracks, 3, &out));
    for (out) |rect| try t.expectEqualDeep(area, rect);
    tracks[2].value = 50;
    try t.expectEqual(1, tidal_layout_split(&ctx, &area, 0, 1, &tracks, 3, &out));
    try t.expectEqualDeep(Rect{ .x = 13, .y = 5, .w = 11, .h = 7 }, out[1]);
    try t.expectEqualDeep(Rect{ .x = 25, .y = 5, .w = 15, .h = 7 }, out[2]);
    try t.expectEqual(0, tidal_label(&ctx, &area, "bad", 3, 3, null));
    try t.expectEqual(0, tidal_button(&ctx, &area, null, 1, 0, null));
    try t.expectEqual(failed, tidal_markdown(&ctx, &area, null, 1, 0, null));
    try t.expectEqual(1, tidal_panel_title(&ctx, &area, "Pane", 4, null, &out[0]));
    try t.expectEqualDeep(Rect{ .x = 9, .y = 6, .w = 30, .h = 5 }, out[0]);
}

test "native bar chart validates input before drawing and rejects forged plot geometry" {
    const t = std.testing;
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 8, 6), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    const r = Rect{ .x = 7, .y = 1, .w = failed, .h = failed };
    var bars = [_]Bar{ .{ .up = failed, .down = 1, .muted = 0 }, .{ .up = failed, .down = 2, .muted = 0 } };
    var plot: Plot = undefined;
    try t.expectEqual(1, tidal_diverging_bars(&ctx, &r, &bars, 2, &.{ .selected = 2 }, &plot));
    try t.expectEqual(1, plot.columns);
    const saved = plot;
    var hit: BarRange = undefined;
    try t.expectEqual(1, tidal_plot_at(&plot, 7, 5, &hit));
    try t.expectEqualDeep(BarRange{ .first = 0, .end = 2 }, hit);
    try t.expectEqual(0, tidal_diverging_bars(&ctx, &r, &bars, 2, &.{ .selected = 3 }, &plot));
    try t.expectEqual(0, tidal_diverging_bars(&ctx, &r, &bars, 2, &.{ .logarithmic = 2 }, &plot));
    try t.expectEqual(0, tidal_diverging_bars(&ctx, &r, &bars, 2, &.{ .monochrome = 2 }, &plot));
    bars[1].muted = 2;
    try t.expectEqual(0, tidal_diverging_bars(&ctx, &r, &bars, 2, null, &plot));
    try t.expectEqualDeep(saved, plot);
    try t.expectEqual('◆', ctx.renderer.canvas().get(7, plot.axis).cp);
    var band: Rect = undefined;
    plot.columns = failed;
    try t.expectEqual(0, tidal_plot_band(&plot, 1, &band));
    plot = saved;
    plot.area.w = failed;
    try t.expectEqual(0, tidal_plot_at(&plot, 7, 5, &hit));
    try t.expectEqual(0, tidal_plot_band(&plot, 0, &band));
    ctx.renderer.setMode(.mono);
    bars = .{ .{ .up = 0, .down = 8, .muted = 0 }, .{ .up = 0, .down = 1, .muted = 0 } };
    try t.expectEqual(1, tidal_diverging_bars(&ctx, &.{ .x = 0, .y = 0, .w = 2, .h = 2 }, &bars, 2, null, &plot));
    try t.expectEqual('▀', ctx.renderer.canvas().get(1, 1).cp);
}

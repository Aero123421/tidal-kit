//! Native component bindings. Region coordinates are absolute.
const std = @import("std");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const layout = @import("layout.zig");
const richtext = @import("richtext.zig");
const Context = @import("ffi.zig").Context;
const failed = std.math.maxInt(u32);
const max_tracks = 64;

const draw = @import("abi_draw.zig");
pub const Rect = draw.Rect;
pub const Theme = draw.Theme;
pub const theme = draw.theme;
pub const canvas = draw.canvas;
const Track = extern struct { kind: u32, value: u32 };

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

export fn tidal_label_style(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, alignment: u32, fg: u32, bg: u32, attrs: u32) u32 {
    if (alignment > 2) return 0;
    widgets.label(canvas(ctx, area) orelse return 0, text(raw, len) orelse return 0, @enumFromInt(alignment), @import("ffi.zig").style(fg, bg, attrs));
    return 1;
}

export fn tidal_button(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, focused: u32, colors: ?*const Theme) u32 {
    if (focused > 1) return 0;
    return tidal_button_ex(ctx, area, raw, len, focused, colors);
}

export fn tidal_button_ex(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, state: u32, colors: ?*const Theme) u32 {
    if (state > 3) return 0;
    widgets.buttonState(canvas(ctx, area) orelse return 0, text(raw, len) orelse return 0, @enumFromInt(state), theme(colors));
    return 1;
}

export fn tidal_checkbox(ctx: ?*Context, area: ?*const Rect, raw: ?[*]const u8, len: u32, checked: u32, state: u32, colors: ?*const Theme) u32 {
    if (checked > 1 or state > 3) return 0;
    widgets.checkbox(canvas(ctx, area) orelse return 0, text(raw, len) orelse return 0, checked == 1, @enumFromInt(state), theme(colors));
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

pub const eventFromWords = @import("abi_input.zig").eventFromWords;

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

test "form captions and button states retain their geometry in mono" {
    const t = std.testing;
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 9, 4), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    ctx.renderer.setMode(.mono);
    const c = ctx.renderer.canvas();
    const label = Rect{ .x = 1, .y = 0, .w = 6, .h = 2 };
    const button = Rect{ .x = 1, .y = 1, .w = 6, .h = 1 };
    const check = Rect{ .x = 1, .y = 2, .w = 6, .h = 2 };
    c.fill(c.bounds(), '*', .{});
    try t.expectEqual(1, tidal_label_style(&ctx, &label, "A海川月", 10, 2, 0x234567, 0xfedcba, 0x208));
    try t.expectEqual('A', c.get(1, 0).cp);
    try t.expectEqual('…', c.get(6, 0).cp);
    const style = c.get(6, 0).style;
    try t.expect(style.fg == 0x234567 and style.bg == 0xfedcba and style.attrs.underline);
    try t.expectEqual(1, tidal_button_ex(&ctx, &button, "保存", 6, 1, null));
    const focused = c.get(2, 1);
    try t.expect(focused.cp == '保' and focused.style.attrs.reverse and !focused.style.attrs.underline);
    try t.expectEqual(1, tidal_button_ex(&ctx, &button, "保存", 6, 2, null));
    const held = c.get(2, 1);
    try t.expect(held.cp == focused.cp and held.style.attrs.underline and held.style.attrs.reverse);
    try t.expectEqual(1, tidal_checkbox(&ctx, &check, "ok", 2, 1, 3, null));
    try t.expect(c.get(2, 2).cp == 'x' and c.get(5, 2).style.attrs.dim);
    try t.expect(c.get(0, 2).cp == '*' and c.get(1, 3).cp == '*' and c.get(7, 2).cp == '*');
    try t.expectEqual(0, tidal_button(&ctx, &button, "bad", 3, 2, null));
    try t.expectEqual(0, tidal_button_ex(&ctx, &button, "bad", 3, 4, null));
    try t.expectEqual(0, tidal_label_style(&ctx, &button, "bad", 3, 4, 0, 0, 0));
    try t.expectEqual(0, tidal_checkbox(&ctx, &button, null, 0, 2, 0, null));
    try t.expectEqual(0, tidal_checkbox(&ctx, &button, "bad", 3, 1, 4, null));
    try t.expect(held.eql(c.get(2, 1)));
    var tiny = check;
    tiny.w = 1;
    try t.expectEqual(1, tidal_checkbox(&ctx, &tiny, null, 0, 0, 0, null));
    try t.expectEqual('-', c.get(1, 2).cp);
    try t.expectEqual(1, tidal_checkbox(&ctx, &tiny, null, 0, 1, 1, null));
    try t.expectEqual('x', c.get(1, 2).cp);
}

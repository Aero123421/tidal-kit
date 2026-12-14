//! Optional RGB24 shortcut bars. Geometry, priorities and state are shared
//! with hints.bar. Use bar on an existing raster or Painter in a live app.
const std = @import("std");
const hints = @import("hints.zig");
const core = @import("core.zig");
const raster = @import("raster.zig");
const font = @import("typeface.zig");
const Frame = @import("app.zig").Frame;
const Rect = core.Rect;
const Canvas = raster.Canvas;

pub const Options = struct {
    cell_w: usize = 10,
    cell_h: usize = 24,
    /// Borrowed for this call. Lookups must be stable between measuring and
    /// painting. Use emSize for the atlas size (18 at the default scale).
    fallback: ?font.Fallback = null,
};

/// Reusable RGB scratch for a live shortcut bar. The zero value allocates
/// nothing. Reuse one painter for successive bars in a frame. The terminal
/// queue copies each finished image. An unchanged bar can reuse its last
/// raster without retaining any strings, grid or controller.
pub const Painter = struct {
    buffer: std.ArrayListUnmanaged(u8) = .empty,
    raster_key: ?u64 = null,
    /// Optional glyphs borrowed during present(). Leave null for the
    /// built-in face and automatic cell fallback for unsupported labels.
    fallback: ?font.Fallback = null,
    /// The last call queued an image. A subsequent dialog can still keep
    /// the text visible instead. Never use this flag to choose a hit area.
    queued: bool = false,

    pub fn deinit(self: *Painter, allocator: std.mem.Allocator) void {
        self.buffer.deinit(allocator);
        self.* = .{};
    }

    /// The cell plan controls both painters and all pointer input.
    /// Allocation failure, a small font, an unsupported glyph or a cell-only
    /// terminal keeps ordinary text. Use the same allocator until deinit.
    pub fn present(self: *Painter, allocator: std.mem.Allocator, frame: Frame, c: core.Canvas, items: []const hints.Item, options: hints.BarOptions) hints.BarError!hints.BarLayout {
        self.queued = false;
        const cells = try hints.bar(c, items, options);
        self.enhance(allocator, frame, c, items, options, &cells);
        return cells;
    }

    /// Paint a typed controller with the same cell geometry and release
    /// policy as controller.draw(). Useful for a standalone application.
    pub fn presentActions(self: *Painter, allocator: std.mem.Allocator, frame: Frame, c: core.Canvas, controller: anytype, actions: []const @TypeOf(controller.*).Action, options: hints.BarOptions) hints.BarError!hints.BarLayout {
        self.queued = false;
        const prepared = try controller.prepare(c, actions, options);
        prepared.paint(c);
        self.enhance(allocator, frame, c, prepared.items[0..actions.len], prepared.options, &prepared.layout);
        return prepared.layout;
    }

    fn enhance(self: *Painter, allocator: std.mem.Allocator, frame: Frame, c: core.Canvas, items: []const hints.Item, options: hints.BarOptions, cells: *const hints.BarLayout) void {
        const rows = c.view(.{ .w = c.w, .h = cells.frame.h });
        const size = frame.overlaySize(rows) orelse return;
        // A fallback can change its mask without changing the text.
        const key = if (self.fallback == null) rasterKey(size, items, options, cells) else null;
        const reuse = key != null and self.raster_key == key;
        if (!reuse) self.raster_key = null;
        self.buffer.resize(allocator, size.w * size.h * 3) catch return;
        const surface = raster.Surface.init(size.w, size.h, self.buffer.items) catch return;
        if (!reuse) {
            const layout = Layout{
                .cells = cells.*,
                .area = .{ .w = size.w, .h = size.h },
                .clip = surface.canvas().bounds,
                .cell_w = size.cell_w,
                .cell_h = size.cell_h,
            };
            paint(surface.canvas(), &layout, items, options, .{
                .cell_w = size.cell_w,
                .cell_h = size.cell_h,
                .fallback = self.fallback,
            }) catch return;
            self.raster_key = key;
        }
        self.queued = frame.overlay(rows, surface.image(), cells.background);
    }

    // Only the pixels are reusable. Always repaint terminal cells and
    // register the overlay again so clipping and occlusion stay current.
    fn rasterKey(size: @import("image.zig").OverlaySize, items: []const hints.Item, options: hints.BarOptions, cells: *const hints.BarLayout) u64 {
        const variant = cells.variant;
        var has_divider = false;
        var hash = std.hash.Wyhash.init(0);
        std.hash.autoHash(&hash, .{ size, variant, cells.frame, cells.background });
        std.hash.autoHash(&hash, .{ options.baseStyles(variant).divider, options.palette().accent });
        for (cells.placements(), items, 0..) |slot, item, i| {
            if (slot.bounds.w == 0) continue;
            has_divider = has_divider or slot.separator.w != 0;
            const label = if (slot.label.w == 0) "" else slot.labelText(item);
            std.hash.autoHash(&hash, .{ slot, paintStyles(options, variant, i) });
            std.hash.autoHash(&hash, .{ options.focused == i, options.pressed == i, item.key.len, label.len });
            hash.update(item.key);
            hash.update(label);
        }
        if (has_divider) hash.update(options.separatorText(variant));
        return hash.final();
    }
};

pub const Layout = struct {
    cells: hints.BarLayout,
    area: Rect,
    cell_w: usize,
    cell_h: usize,
    clip: raster.Bounds,

    /// Project a local placement (or frame) into absolute pixels, before clipping.
    pub fn rect(self: *const Layout, r: Rect) Rect {
        return .{
            .x = self.area.x +| r.x *| self.cell_w,
            .y = self.area.y +| r.y *| self.cell_h,
            .w = r.w *| self.cell_w,
            .h = r.h *| self.cell_h,
        };
    }

    /// Absolute coordinates on the RGB surface. Retain the layout of the
    /// presented frame for pointer dispatch.
    pub fn hit(self: *const Layout, x: usize, y: usize) ?usize {
        if (x < self.clip.x0 or x >= self.clip.x1 or y < self.clip.y0 or y >= self.clip.y1) return null;
        return self.cells.hit((x - self.area.x) / self.cell_w, (y - self.area.y) / self.cell_h);
    }
};

fn f(n: usize) f32 {
    return @floatFromInt(n);
}

fn box(r: Rect) raster.Rect {
    return .{ .x = f(r.x), .y = f(r.y), .w = f(r.w), .h = f(r.h) };
}

fn resolve(style: core.Style) core.Style {
    var s = style;
    if (s.attrs.reverse) std.mem.swap(u32, &s.fg, &s.bg);
    if (s.attrs.dim) s.fg = core.mix(s.fg, s.bg, 0.25);
    return s;
}

/// Pick one size for the whole row. A wide letter, a short caption or
/// hovering a button must never change the size of its neighbors.
pub fn emSize(cell_w: usize, cell_h: usize) ?u16 {
    if (cell_w < 5 or cell_w > 256 or cell_h < 11 or cell_h > 320) return null;
    const em = @round(@min(f(cell_h) * 0.84, f(cell_w) * 1.8));
    if (em < f(cell_h) * 0.65 or em > 256) return null;
    return @intFromFloat(em);
}

const Run = struct {
    y: f32,
    size: f32,

    fn fit(r: Rect, text: []const u8, style: core.Style, opts: Options) !Run {
        const em = emSize(opts.cell_w, opts.cell_h) orelse return error.TextTooLarge;
        const size = f(em);
        const face = font.Mono{ .pitch = f(opts.cell_w), .oblique = style.attrs.italic };
        const m = face.metrics(text, .{ .size = size, .bold = style.attrs.bold, .fallback = opts.fallback });
        if (m.missing != 0 or (face.oblique and m.fallback != 0)) return error.MissingGlyph;
        // The baseline is a function of cell geometry alone. Check the
        // actual ink too, including the side bearings of external masks.
        const baseline = @round((f(opts.cell_h) + size * 0.62) / 2);
        const y = baseline - m.baseline;
        const top = if (m.fallback > 0) @min(y, @round(y)) else y;
        const bottom = if (m.fallback > 0) @max(y, @round(y)) else y;
        if (m.advance != f(r.w) or m.left < 0 or m.right > f(r.w) or
            top + m.top < 0 or bottom + m.bottom > f(r.h)) return error.TextTooLarge;
        return .{ .y = f(r.y) + y, .size = size };
    }

    fn draw(run: Run, target: Canvas, r: Rect, text: []const u8, style: core.Style, opts: Options) void {
        const c = target.clip(box(r));
        const s = resolve(style);
        const face = font.Mono{ .pitch = f(opts.cell_w), .oblique = s.attrs.italic };
        const advance = face.text(c, f(r.x), run.y, text, .{
            .size = run.size,
            .bold = s.attrs.bold,
            .color = s.fg,
            .fallback = opts.fallback,
        });
        const weight = @max(1, @round(run.size / 16));
        if (s.attrs.underline) c.rect(.{ .x = f(r.x), .y = f(r.y + r.h) - weight, .w = advance, .h = weight }, 0, s.fg, 255);
        if (s.attrs.strike) c.rect(.{ .x = f(r.x), .y = @round(run.y + run.size * 0.57), .w = advance, .h = weight }, 0, s.fg, 255);
    }
};

fn inset(r: Rect, dx: f32, dy: f32) raster.Rect {
    const mx = @min(dx, f(r.w) / 2);
    const my = @min(dy, f(r.h) / 2);
    return .{ .x = f(r.x) + mx, .y = f(r.y) + my, .w = f(r.w) - 2 * mx, .h = f(r.h) - 2 * my };
}

const Runs = struct { key: Run, label: Run, divider: Run };

// Terminals need attribute cues for focus, hover and press. Here we can
// draw a single continuous rule or tint across the whole action. Leave
// application-supplied decorations alone in the resting state.
fn paintStyles(options: hints.BarOptions, variant: hints.Variant, i: usize) hints.BarStyles {
    if (options.isDisabled(i)) return options.styles(variant, i);
    if (options.pressed == i) {
        var s = options.styles(variant, i);
        s.key.attrs.underline = false;
        s.label.attrs.underline = false;
        return s;
    }
    if (options.focused == i) {
        var plain = options;
        plain.hovered = null;
        plain.focused = null;
        return plain.styles(variant, i);
    }
    var s = options.styles(variant, i);
    if (options.hovered == i and options.selected != i) {
        const theme = options.palette();
        const panel = resolve(options.baseStyles(variant).surface).bg;
        const tint = core.mix(panel, theme.fg, 0.14);
        s.surface.bg = tint;
        s.surface.attrs.reverse = false;
        s.key.bg = tint;
        s.key.attrs.reverse = false;
        s.key.attrs.underline = false;
        s.label.bg = tint;
        s.label.attrs.reverse = false;
    }
    return s;
}

/// Paint complete cell rows in an absolute pixel area (origin + extent on
/// each axis <= 8192). A parent clip restricts drawing and hit testing, not
/// layout. On MissingGlyph or TextTooLarge, use hints.bar on a cell canvas
/// of area.w / cell_w by area.h / cell_h. No errors modify the destination.
pub fn bar(target: Canvas, area: Rect, items: []const hints.Item, options: hints.BarOptions, pixels: Options) !Layout {
    const limit = core.Grid.max_axis;
    if (pixels.cell_w == 0 or pixels.cell_h == 0 or pixels.cell_w > limit or pixels.cell_h > limit or
        area.x +| area.w > limit or area.y +| area.h > limit) return error.InvalidScale;
    const c = target.clip(box(area));
    const layout = Layout{
        .cells = try hints.measureBar(area.w / pixels.cell_w, area.h / pixels.cell_h, items, options),
        .area = area,
        .cell_w = pixels.cell_w,
        .cell_h = pixels.cell_h,
        .clip = c.bounds,
    };
    try paint(c, &layout, items, options, pixels);
    return layout;
}

fn paint(c: Canvas, layout: *const Layout, items: []const hints.Item, options: hints.BarOptions, pixels: Options) !void {
    if (layout.cells.shown == 0) return;
    const variant = layout.cells.variant;
    const base = options.baseStyles(variant);
    const separator = options.separatorText(variant);
    const rule = std.mem.eql(u8, separator, "│");

    // Validate the entire visible row before changing a single pixel.
    var runs: [hints.max_items]Runs = undefined;
    for (layout.cells.placements(), items, 0..) |slot, item, i| {
        if (slot.bounds.w == 0) continue;
        const s = paintStyles(options, variant, i);
        runs[i].key = try Run.fit(layout.rect(slot.key), item.key, s.key, pixels);
        if (slot.label.w != 0)
            runs[i].label = try Run.fit(layout.rect(slot.label), slot.labelText(item), s.label, pixels);
        if (slot.separator.w != 0 and !rule)
            runs[i].divider = try Run.fit(layout.rect(slot.separator), separator, base.divider, pixels);
    }

    const unit = f(pixels.cell_h) / 21;
    const weight = @max(1, @round(unit));
    const frame = layout.rect(layout.cells.frame);
    const panel = layout.cells.background;
    const divider = resolve(base.divider);
    c.rect(.{ .x = f(layout.area.x), .y = f(layout.area.y), .w = f(layout.area.w), .h = f(frame.h) }, 0, panel, 255);
    if (variant == .floating) {
        const outer = inset(frame, f(layout.cell_w) / 2, f(layout.cell_h) / 2);
        c.border(outer, 6 * unit, weight, divider.fg, 110);
    }

    for (layout.cells.placements(), items, 0..) |slot, item, i| {
        if (slot.bounds.w == 0) continue;
        const s = paintStyles(options, variant, i);
        if (slot.separator.w != 0) {
            const r = layout.rect(slot.separator);
            if (divider.bg != panel) c.rect(box(r), 0, divider.bg, 255);
            if (rule) {
                const line = inset(r, 0, @round(f(r.h) * 0.24));
                c.rect(.{ .x = @round(line.x + (line.w - weight) / 2), .y = line.y, .w = weight, .h = line.h }, 0, divider.fg, 255);
            } else {
                var d = r;
                d.h = pixels.cell_h;
                for (0..slot.separator.h) |_| {
                    runs[i].divider.draw(c, d, separator, base.divider, pixels);
                    d.y += pixels.cell_h;
                    runs[i].divider.y += f(pixels.cell_h);
                }
            }
        }

        const bounds = layout.rect(slot.bounds);
        const key = layout.rect(slot.key);
        const label = layout.rect(slot.label);
        const key_bg = resolve(s.key).bg;
        const label_bg = resolve(s.label).bg;
        const surface = resolve(s.surface).bg;
        const pressed = !slot.disabled and options.pressed == i;
        const focused = !slot.disabled and options.focused == i;
        // One continuous surface per interaction. Keep key text and labels
        // on the cell grid in every state, including the two-row toolbar.
        const radius = (if (variant == .minimal or variant == .segmented) @as(f32, 0) else 4 * unit);
        const face = inset(bounds, 0, if (radius > 0) weight else 0);
        if (surface != panel) {
            c.rect(face, radius, surface, 255);
        }
        // A custom or reversed key may rely on its own background for
        // contrast. Hover, selection and press already unify the colors.
        if (key_bg != surface) {
            const cap = layout.rect(slot.cap);
            const margin = @min((f(cap.w) - f(key.w)) / 2, 0.6 * f(pixels.cell_w));
            c.rect(inset(cap, margin, weight), 3 * unit, key_bg, 255);
        }
        if (label.w != 0 and label_bg != surface) c.rect(box(label), 0, label_bg, 255);
        runs[i].key.draw(c, key, item.key, s.key, pixels);
        if (label.w != 0) runs[i].label.draw(c, label, slot.labelText(item), s.label, pixels);
        if (focused and !pressed) {
            // A full-width toolbar label can cover the entire bottom row.
            const h = 2 * weight;
            const rule_rect = inset(bounds, @min(f(pixels.cell_w) / 2, f(bounds.w) / 6), 0);
            c.rect(.{ .x = rule_rect.x, .y = rule_rect.y + rule_rect.h - h, .w = rule_rect.w, .h = h }, 0, options.palette().accent, 255);
        }
    }
}

test "pixel bars share placement, wrap, hit and disabled semantics under a parent clip" {
    const t = std.testing;
    var bytes: [256 * 128 * 3]u8 = undefined;
    const surface = try raster.Surface.init(256, 128, &bytes);
    const area = Rect{ .x = 5, .y = 3, .w = 247, .h = 122 };
    const items = [_]hints.Item{
        .{ .key = "W", .label = "Write" },
        .{ .key = "Esc", .label = "Close" },
        .{ .key = "←", .label = "Back", .compact = "" },
    };
    const c = surface.canvas().clip(.{ .x = 12, .y = 0, .w = 230, .h = 128 });
    for (std.enums.values(hints.Variant)) |variant| {
        surface.canvas().clear(0xff00ff);
        const options = hints.BarOptions{ .variant = variant, .wrap = true, .disabled = 2, .focused = 0 };
        const reference = try hints.measureBar(24, 5, &items, options);
        const result = try bar(c, area, &items, options, .{});
        try t.expectEqual(variant, result.cells.variant);
        try t.expectEqualSlices(hints.Placement, reference.placements(), result.cells.placements());
        try t.expect(result.cells.shown >= 2);
        const first = result.rect(result.cells.placements()[0].bounds);
        try t.expectEqual(0, result.hit(first.x + first.w - 1, first.y + first.h - 1).?);
        const disabled = result.rect(result.cells.placements()[1].bounds);
        try t.expectEqual(null, result.hit(disabled.x + disabled.w / 2, disabled.y));
        for (0..128) |y| {
            for (0..256) |x| {
                const inside = x >= 12 and x < 242 and y >= 3 and y < 3 + reference.frame.h * 24;
                const expected = if (inside) reference.hit((x - 5) / 10, (y - 3) / 24) else null;
                try t.expectEqual(expected, result.hit(x, y));
                try t.expectEqual(!inside, surface.image().pixel(x, y) == 0xff00ff);
            }
        }
    }
}

test "preflight prevents partial painting and accepts an external mask" {
    const t = std.testing;
    var bytes: [240 * 24 * 3]u8 = @splat(77);
    const c = (try raster.Surface.init(240, 24, &bytes)).canvas();
    const area = Rect{ .w = 240, .h = 24 };
    const items = [_]hints.Item{ .{ .key = "A" }, .{ .key = "B", .label = "月", .compact = "" } };
    try t.expectError(error.InvalidScale, bar(c, area, &items, .{}, .{ .cell_w = 0 }));
    try t.expectError(error.InvalidScale, bar(c, .{ .x = std.math.maxInt(usize), .w = 1 }, &items, .{}, .{}));
    try t.expectError(error.TextTooLarge, bar(c, area, &items, .{}, .{ .cell_h = 4 }));
    try t.expectError(error.MissingGlyph, bar(c, area, &items, .{ .variant = .floating }, .{}));
    try t.expectError(error.MissingGlyph, bar(c, area, &items, .{ .separator = "星" }, .{}));
    try t.expect(std.mem.allEqual(u8, &bytes, 77));

    const atlas = font.Atlas{ .size = 18, .glyphs = &.{
        .{ .scalar = '月', .mask = .{ .w = 2, .h = 2, .bytes = &.{ 255, 0, 0, 255 }, .advance = 8 } },
    } };
    const result = try bar(c, area, &items, .{ .variant = .floating }, .{ .fallback = atlas.fallback() });
    try t.expectEqual(hints.Variant.keycaps, result.cells.variant);
    try t.expect(!std.mem.allEqual(u8, &bytes, 77));
    const compact = try bar(c, .{ .w = 30, .h = 24 }, &items, .{}, .{});
    try t.expect(compact.cells.placements()[1].compact);
}

test "pixel states change paint and preserve the original hit area" {
    const t = std.testing;
    var bytes: [180 * 24 * 3]u8 = undefined;
    const c = (try raster.Surface.init(180, 24, &bytes)).canvas();
    var hashes: [6]u64 = undefined;
    for ([_]hints.BarOptions{ .{}, .{ .hovered = 0 }, .{ .selected = 0 }, .{ .focused = 0 }, .{ .pressed = 0 }, .{ .disabled = 1 } }, 0..) |state, index| {
        var options = state;
        options.variant = .keycaps;
        const result = try bar(c, .{ .w = 180, .h = 24 }, &.{.{ .key = "Tab", .label = "Next" }}, options, .{});
        try t.expectEqual(if (index == 5) @as(?usize, null) else 0, result.hit(1, 1));
        hashes[index] = std.hash.Wyhash.hash(0, &bytes);
        for (hashes[0..index]) |prior| try t.expect(prior != hashes[index]);
    }
}

test "focused and reversed bars preserve the key background and the entire focus line" {
    const t = std.testing;
    var bytes: [160 * 48 * 3]u8 = undefined;
    const surface = try raster.Surface.init(160, 48, &bytes);
    const items = [_]hints.Item{.{ .key = "Q", .label = "Quit" }};
    const panel: core.Style = .{ .fg = 0xf2f1fc, .bg = 0x0b0e18, .attrs = .{ .reverse = true } };
    const paper: core.Style = .{ .fg = panel.bg, .bg = 0xffffff };
    for ([_]hints.BarOptions{
        .{ .variant = .keycaps, .key = paper, .focused = 0 },
        .{ .surface = panel },
    }) |options| {
        const plan = try bar(surface.canvas(), .{ .w = 160, .h = 24 }, &items, options, .{});
        const key = plan.rect(plan.cells.slots[0].key);
        const bg = if (options.key != null) paper.bg else panel.bg;
        try t.expectEqual(bg, surface.image().pixel(key.x + key.w / 2, 2));
        var ink: usize = 0;
        for (4..19) |y| {
            for (key.x..key.x + key.w) |x| {
                if (surface.image().pixel(x, y) != bg) ink += 1;
            }
        }
        try t.expect(ink > 15);
    }
    const toolbar = hints.BarOptions{ .variant = .toolbar, .padding = 0, .label = paper, .focused = 0 };
    const plan = try bar(surface.canvas(), .{ .w = 160, .h = 48 }, &items, toolbar, .{});
    const label = plan.rect(plan.cells.slots[0].label);
    for (label.x + 5..label.x + label.w - 5) |x| {
        try t.expectEqual(toolbar.palette().accent, surface.image().pixel(x, 47));
    }
}

test "live bars retain whole text through a dialog, unsupported glyph, small font and exhausted storage" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 42, 6);
    defer grid.deinit();
    var queue = @import("image_queue.zig").Queue{ .allocator = t.allocator };
    defer queue.deinit();
    var painter: Painter = .{};
    defer painter.deinit(t.allocator);
    const c = grid.canvas().view(.{ .x = 1, .y = 1, .w = 40, .h = 5 });
    const entries = [_]hints.Item{ .{ .key = "s", .label = "Save" }, .{ .key = "q", .label = "Quit" } };
    const opts = hints.BarOptions{ .variant = .floating, .alignment = .center };
    var frame = Frame{ .seconds = 0, .focused = true, .last = .{}, .pictures = &queue };
    const normal = try painter.present(t.allocator, frame, c, &entries, opts);
    try t.expect(!painter.queued and painter.buffer.capacity == 0);
    try t.expectEqual(3, normal.frame.h);
    const save = normal.slots[0].label;
    const first = normal.slots[0].key;
    for (0..3) |pass| {
        queue.begin(&grid, .{ .w = 421, .h = 144 });
        const layout = try painter.present(t.allocator, frame, c, &entries, opts);
        try t.expect(painter.queued and queue.used == 1);
        try t.expectEqualDeep(normal, layout);
        try t.expectEqual(@as(u21, 'S'), c.get(save.x, save.y).cp);
        var preview = (try queue.preview(&grid)).?;
        defer preview.deinit();
        try t.expectEqual(@as(u21, 's'), preview.canvas().get(first.x + c.ox, first.y + c.oy).cp);
        if (pass == 1) {
            c.put(save.x, save.y, 'X', .{});
            try t.expect(queue.takeVisible(&grid, 0, true) == null);
            try t.expectEqual(@as(u21, 'X'), c.get(save.x, save.y).cp);
            try t.expectEqual(@as(u21, 's'), c.get(first.x, first.y).cp);
        } else {
            const placement = queue.takeVisible(&grid, 0, true).?;
            try t.expectEqual(Rect{ .x = 1, .y = 1, .w = 40, .h = 3 }, placement.area);
            try t.expectEqual(400, placement.source.w);
            try t.expectEqual(72, placement.source.h);
        }
    }
    queue.begin(&grid, .{ .w = 420, .h = 144 });
    const missing = try painter.present(t.allocator, frame, c, &.{.{ .key = "s", .label = "保存" }}, opts);
    const label = missing.slots[0].label;
    try t.expect(!painter.queued and queue.used == 0);
    try t.expectEqual(@as(u21, '保'), c.get(label.x, label.y).cp);
    frame.mode = .mono;
    _ = try painter.present(t.allocator, frame, c, &entries, opts);
    try t.expect(!painter.queued and queue.used == 0);
    frame.mode = .rgb;
    queue.begin(&grid, .{ .w = 42, .h = 6 });
    _ = try painter.present(t.allocator, frame, c, &entries, opts);
    try t.expect(!painter.queued and queue.used == 0);
    queue.begin(&grid, .{ .w = 420, .h = 144 });
    var empty = std.heap.FixedBufferAllocator.init(&.{});
    var small: Painter = .{};
    defer small.deinit(empty.allocator());
    const again = try small.present(empty.allocator(), frame, c, &entries, opts);
    try t.expectEqualDeep(normal, again);
    try t.expect(!small.queued and queue.used == 0);
    try t.expectEqual(@as(u21, 'S'), c.get(save.x, save.y).cp);
}

test "wide and narrow letters keep a single baseline, fixed em and consistent cap height" {
    const t = std.testing;
    const r = Rect{ .x = 0, .y = 0, .w = 30, .h = 21 };
    const scale = Options{ .cell_w = 10, .cell_h = 21 };
    try t.expectEqual(18, emSize(10, 21).?);
    try t.expectEqual(13, emSize(8, 16).?);
    try t.expectEqual(null, emSize(2, 15));
    try t.expectEqual(null, emSize(10, 4));
    try t.expectEqual(null, emSize(2, std.math.maxInt(usize)));
    const regular = try Run.fit(r, "iii", .{}, scale);
    const bold = try Run.fit(r, "WWW", .{ .attrs = .{ .bold = true } }, scale);
    try t.expectEqual(regular, bold);
    try t.expectEqual(18, bold.size);
    try t.expectEqual(16, @round(regular.y + regular.size * 0.864));
    var rgb: [150 * 21 * 3]u8 = @splat(0);
    const target = try raster.Surface.init(150, 21, &rgb);
    const o = hints.BarOptions{
        .key = .{ .fg = 0xffffff, .bg = 0, .attrs = .{ .bold = true } },
        .label = .{ .fg = 0xffffff, .bg = 0 },
        .surface = .{ .bg = 0 },
    };
    const result = try bar(target.canvas(), .{ .w = 150, .h = 21 }, &.{.{ .key = "WWW", .label = "Mix" }}, o, scale);
    const words = result.cells.slots[0];
    for ([_]Rect{ result.rect(words.key), result.rect(words.label) }) |part| {
        var top: usize = part.h;
        var bottom: usize = 0;
        for (0..part.h) |y| {
            for (part.x..part.x + part.w) |x| {
                if (target.image().pixel(x, y) == 0) continue;
                top = @min(top, y);
                bottom = @max(bottom, y);
            }
        }
        try t.expect(top >= 2 and top <= 3);
        try t.expect(bottom >= 15 and bottom <= 16);
    }
}

test "an italic disabled cue survives a high contrast theme with identical ink" {
    const t = std.testing;
    const theme = @import("widgets.zig").Theme.highContrastLight;
    const key = core.Style{ .fg = theme.muted, .bg = theme.bg };
    var options = hints.BarOptions{ .theme = theme, .key = key, .label = key };
    var rgb: [120 * 21 * 3]u8 = undefined;
    const target = try raster.Surface.init(120, 21, &rgb);
    const area = Rect{ .w = 120, .h = 21 };
    const items = [_]hints.Item{.{ .key = "Q", .label = "Quit" }};
    const enabled = try bar(target.canvas(), area, &items, options, .{ .cell_h = 21 });
    try t.expectEqual(0, enabled.hit(1, 1).?);
    const upright = std.hash.Wyhash.hash(0, &rgb);
    options.disabled = 1;
    try t.expect(options.styles(.minimal, 0).key.attrs.italic);
    const disabled = try bar(target.canvas(), area, &items, options, .{ .cell_h = 21 });
    try t.expectEqual(null, disabled.hit(1, 1));
    try t.expect(upright != std.hash.Wyhash.hash(0, &rgb));
}

test "a reusable raster tracks changing captions, state, scale and borrowed masks" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 26, 1);
    defer grid.deinit();
    var queue = @import("image_queue.zig").Queue{ .allocator = t.allocator };
    defer queue.deinit();
    var painter: Painter = .{};
    defer painter.deinit(t.allocator);
    const frame = Frame{ .seconds = 0, .focused = true, .last = .{}, .pictures = &queue };
    var caption = "Save".*;
    var items = [_]hints.Item{ .{ .key = "s", .label = &caption }, .{ .key = "q", .label = "Quit" } };
    var opts = hints.BarOptions{ .separator = "/" };
    var width: usize = 260;
    var mask = [_]u8{ 255, 0, 0, 255 };
    const atlas = font.Atlas{ .size = 18, .glyphs = &.{
        .{ .scalar = '月', .mask = .{ .w = 2, .h = 2, .bytes = &mask, .advance = 8 } },
    } };
    var reference: [286 * 21 * 3]u8 = undefined;
    const Step = enum { first, reuse, rename, hover, focus, recolor, press, divider, rescale, mask, remap, missing };
    for (std.enums.values(Step)) |step| {
        switch (step) {
            .first, .reuse => {},
            .rename => caption = "Send".*,
            .hover => opts.hovered = 0,
            .focus => opts.focused = 0,
            .recolor => opts.theme = .{ .accent = 0xff0fc3 },
            .press => opts.pressed = 0,
            .divider => opts.separator = "|",
            .rescale => width = 286,
            .mask => {
                width = 260;
                items[0].label = "月";
                painter.fallback = atlas.fallback();
            },
            .remap => mask = .{ 0, 255, 255, 0 },
            .missing => painter.fallback = null,
        }
        queue.begin(&grid, .{ .w = width, .h = 21 });
        const plan = try painter.present(t.allocator, frame, grid.canvas(), &items, opts);
        if (step == .missing) {
            try t.expect(!painter.queued and painter.raster_key == null);
            try t.expectEqual(@as(u21, '月'), grid.canvas().get(plan.slots[0].label.x, 0).cp);
            continue;
        }
        try t.expect(painter.queued);
        try t.expectEqual(painter.fallback == null, painter.raster_key != null);
        const surface = try raster.Surface.init(width, 21, reference[0 .. width * 21 * 3]);
        _ = try bar(surface.canvas(), .{ .w = width, .h = 21 }, &items, opts, .{
            .cell_w = width / grid.w,
            .cell_h = 21,
            .fallback = painter.fallback,
        });
        try t.expectEqualSlices(u8, surface.bytes, painter.buffer.items);
    }
}

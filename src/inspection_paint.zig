//! Viewer layout and interaction hints. The captured screen stays at 1:1.
const std = @import("std");
const core = @import("core.zig");
const inspection = @import("inspection.zig");
const unicode = @import("unicode.zig");
const snapshot = @import("snapshot.zig");
const fmt = std.fmt.bufPrint;
const Viewer = inspection.Viewer;
const Canvas = core.Canvas;
const Rect = core.Rect;
const Text = []const u8;

fn bounds(c: Canvas) Rect {
    return .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
}

fn glyph(cell: core.Cell, buf: *[unicode.max_glyph_bytes]u8) Text {
    if (cell.cp == 0) return "clipped";
    if (cell.cp == ' ' and cell.tail.a == 0) return "space";
    return snapshot.cellText(cell, buf);
}

fn cells(cell: core.Cell) usize {
    return if (cell.tail.wide) 2 else 1;
}

fn reveal(first: usize, span: usize, size: usize, origin: usize, target: usize, width: usize) usize {
    if (size >= span) return first;
    const last = target + @min(size, width);
    return @min(first + span - size, @max(@min(origin, target), last -| size));
}

fn source(v: *Viewer, c: Canvas) void {
    const area = c.view(.{ .w = v.frame.w, .h = v.frame.h });
    v.viewport = bounds(area);
    if (area.w == 0 or area.h == 0) return;
    const cell = v.cell();
    const width = cells(cell);
    v.origin_x = reveal(v.bounds.x, v.bounds.w, area.w, v.origin_x, v.x, width);
    v.origin_y = reveal(v.bounds.y, v.bounds.h, area.h, v.origin_y, v.y, 1);
    v.frame.draw(area, .{ .source_x = v.origin_x - v.bounds.x, .source_y = v.origin_y - v.bounds.y });
    if (!v.focused or cell.cp == 0 or v.x + width > v.origin_x + area.w or v.details) return;
    const cursor = area.view(.{ .x = v.x - v.origin_x, .y = v.y - v.origin_y, .w = width, .h = 1 });
    if (cell.style.attrs.reverse)
        cursor.restyle(.{ .remove = .{ .reverse = true } })
    else
        cursor.restyle(.{ .add = .{ .reverse = true } });
}

fn exitHint(v: *const Viewer, c: Canvas) void {
    const text: Text = if (v.details) "Frozen   Esc for frame" else if (c.w >= 32) "Frozen   Esc to return to app" else "Frozen   Esc to close";
    @import("widgets.zig").label(c, text, .left, v.system.style(.accent, .{}));
}

fn readout(v: *const Viewer, c: Canvas) void {
    if (v.show_exit) return exitHint(v, c);
    const sys = &v.system;
    var buf: [unicode.max_glyph_bytes]u8 = undefined;
    const cell = v.cell();
    const title = sys.style(.title, .{});
    var x = if (c.w >= 44)
        c.print(0, 0, "Frozen {d}×{d}", .{ v.frame.w, v.frame.h }, title)
    else
        c.text(0, 0, "Frozen", title);
    const info = sys.style(.accent, .{});
    const record = v.selection();
    const choice = if (record) |r| r.selection else null;
    if (choice) |item| {
        // On a narrow screen the choice and its space budget take priority.
        x += 2 + c.print(x + 2, 0, "{s}{d}/{d}", .{
            if (c.w >= 44) @as(Text, "Selected ") else "", item.index + 1, item.count,
        }, title);
    } else {
        x += 2 + c.print(x + 2, 0, "{d},{d}  {s}", .{ v.x, v.y, glyph(cell, &buf) }, title);
    }
    if (record != null and record.?.text_cells != null) {
        const r = record.?;
        x += 2 + c.print(x + 2, 0, "{s}{d} in {d}", .{
            if (c.w >= 44) @as(Text, "Text ") else "", r.text_cells.?, r.textWidth(),
        }, info);
    } else if (record != null and record.?.reason != null) {
        x += 2 + c.text(x + 2, 0, @tagName(record.?.reason.?), info);
    } else {
        x += 2 + c.print(x + 2, 0, "{d} cell{s}", .{ cells(cell), if (cell.tail.wide) @as(Text, "s") else "" }, info);
    }
    if (choice != null and c.w >= x + 16)
        x += 2 + c.print(x + 2, 0, "{d},{d}  {s}", .{ v.x, v.y, glyph(cell, &buf) }, title);
    if (v.viewport.w == v.frame.w and v.viewport.h == v.frame.h) return;
    var line: [64]u8 = undefined;
    const message = if (v.viewport.w < v.frame.w or v.bounds.y != 0)
        fmt(&line, "View {d},{d}", .{ v.origin_x, v.origin_y }) catch return
    else
        fmt(&line, "Rows {d}–{d}/{d}", .{ v.origin_y, v.origin_y +| (v.viewport.h -| 1), v.frame.h }) catch return;
    const w = unicode.width(message);
    if (c.w >= x + w + 2) _ = c.text(c.w - w, 0, message, sys.style(.secondary, .{}));
}

const Properties = struct {
    c: Canvas,
    v: *const Viewer,
    count: usize = 0,

    fn column(self: *const Properties, label: Text) usize {
        return if (self.c.w >= 32) 14 else @max(unicode.width(label) + 1, if (self.c.w >= 22) @as(usize, 11) else 0);
    }

    fn next(self: *Properties) ?Canvas {
        const index = self.count;
        self.count += 1;
        if (index < self.v.detail_top or index - self.v.detail_top >= self.c.h) return null;
        return self.c.view(.{ .y = index - self.v.detail_top, .w = self.c.w, .h = 1 });
    }

    fn row(self: *Properties, label: Text, value: Text, accent: bool) void {
        const c = self.next() orelse return;
        const sys = &self.v.system;
        const w = self.column(label);
        _ = c.text(0, 0, label, sys.style(.secondary, .{}));
        const style = if (accent) sys.style(.accent, .{}) else sys.style(.body, .{});
        const area = c.view(.{ .x = w, .w = c.w, .h = 1 });
        @import("workspace.zig").middle(area, value, style);
    }

    fn pair(self: *Properties, label: Text, comptime format: Text, args: anytype) void {
        var buf: [128]u8 = undefined;
        self.row(label, fmt(&buf, format, args) catch "…", false);
    }

    fn rect(self: *Properties, label: Text, r: Rect) void {
        self.pair(label, "{d},{d}  {d}×{d}", .{ r.x, r.y, r.w, r.h });
    }

    fn state(self: *Properties, r: *const inspection.Record) void {
        if (r.input_issue) |issue| {
            self.row("Enter", switch (issue) {
                .pending_paste => "paste in progress",
                .rejected => "input rejected",
                .stale => "stale pointer",
                .no_matches => "no results",
                .too_small => "resize required",
                .unreadable => "label not visible",
            }, true);
        } else if (!r.caption_visible) self.row("Enter", "label not visible", true);
        if (r.selection) |item| self.pair("Selected", "{d}/{d}", .{ item.index + 1, item.count });
        if (r.text_cells) |len| {
            var buf: [64]u8 = undefined;
            const clipped = r.reason == .text;
            const label = if (!clipped) "Text" else if (self.c.w >= 32) "Text clipped" else "Clipped";
            const value = if (self.c.w >= 32)
                fmt(&buf, "{d} cell{s} in {d}", .{ len, if (len == 1) @as(Text, "") else "s", r.textWidth() }) catch "…"
            else
                fmt(&buf, "{d} in {d}", .{ len, r.textWidth() }) catch "…";
            self.row(label, value, clipped);
        }
        if (r.reason) |reason| {
            if (reason != .text or r.text_cells == null) self.row("Clipped", @tagName(reason), true);
        }
        if (r.offscreen) self.row("Viewport", "outside", true) else {
            if (r.selection) |item| self.rect("Slot", item.slot);
            self.rect("Bounds", r.outer);
            if (!std.meta.eql(r.content, r.outer)) self.rect("Content", r.content);
            if (r.clip) |clip| {
                if (!std.meta.eql(clip, r.content) and !std.meta.eql(clip, r.outer)) self.rect("Visible", clip);
            }
        }
        if (r.id) |id| self.row("ID", id, false);
        self.row("Kind", @tagName(r.kind), false);
        if (r.part) |part| self.row("Part", @tagName(part), false);
        if (r.picker) |p| {
            if (p.query.w > 0) self.rect("Query", p.query);
            if (p.results.w > 0) self.rect("Results", p.results);
            self.pair("Rows", "{d} of {d} visible", .{ p.visible(), p.count });
            if (p.selected) |index| self.pair("Source index", "{d}", .{index});
            if (p.checked) |checked| self.pair("Checked", "{d}", .{checked});
        }
        if (r.parent) |p| {
            const parent = self.v.metadata.records()[p];
            self.row("Parent", parent.id orelse @tagName(parent.kind), false);
        }
        if (r.blocked) self.row("Input", "behind dialog", false);
        if (r.disabled) self.row("State", "disabled", false);
        if (r.captured) self.row("Capture", "active", false);
        if (r.pressed) self.row("Pressed", "yes", false);
        if (r.axis) |axis| self.row("Axis", @tagName(axis), false);
        if (r.stack_below > 0) self.pair("Stack", "below {d}{s}", .{ r.stack_below, if (r.stacked) @as(Text, " (active)") else "" });
        if (r.gap > 0) self.pair("Gap", "{d} requested", .{r.gap});
        if (r.spec) |spec| {
            if (spec.max != 0)
                self.pair("Track", "{d}–{d} cells", .{ spec.min, spec.max })
            else
                self.pair("Track", "min {d}  weight {d}", .{ spec.min, spec.weight });
        } else if (r.track) |track| switch (track) {
            .fixed => |n| self.pair("Track", "{d} fixed", .{n}),
            .flex => |n| self.pair("Track", "flex {d}", .{n}),
            .percent => |n| self.pair("Track", "{d}%", .{n}),
        };
    }

    // Measure the captured colors before drawing the inspection cursor.
    // Reverse is symmetric. Dim and user terminal palettes are unknowable.
    fn contrast(self: *Properties, style: core.Style) void {
        const ratio = @import("color.zig").contrastRatio;
        const rgb = ratio(style.fg, style.bg, .rgb).?;
        const indexed = ratio(style.fg, style.bg, .indexed).?;
        const label = "Contrast";
        // Use the wide label column for the breakpoint so that growing
        // from 31 to 32 columns never adds another line.
        if (self.c.w >= 14 + "RGB 21.00  256 21.00".len) {
            self.pair(label, "RGB {d:.2}  256 {d:.2}", .{ rgb, indexed });
        } else if (self.c.w >= self.column("RGB ratio") + "21.00".len) {
            // Either line can be the first visible row after scrolling.
            self.pair("RGB ratio", "{d:.2}", .{rgb});
            self.pair("256 ratio", "{d:.2}", .{indexed});
        } else {
            self.pair("RGB", "{d:.2}", .{rgb});
            self.pair("256", "{d:.2}", .{indexed});
        }
    }

    fn describe(self: *Properties) void {
        const v = self.v;
        const sys = &v.system;
        const cell = v.cell();
        // The title stays visible when scrolling long property lists. Keep
        // room for the property on a one-line canvas.
        if (self.c.h > 1) {
            const header = self.c.view(.{ .w = self.c.w, .h = 1 });
            const style = if (v.details) sys.style(.accent, .{}) else sys.style(.title, .{});
            if (v.show_exit) {
                exitHint(v, header);
            } else _ = header.print(0, 0, "Frozen {d}×{d}", .{ v.frame.w, v.frame.h }, style);
            self.c = self.c.view(.{ .y = 1, .w = self.c.w, .h = self.c.h - 1 });
        }
        if (self.next()) |line| {
            var buf: [unicode.max_glyph_bytes]u8 = undefined;
            _ = line.print(0, 0, "{d},{d}   {s}   {d} cell{s}", .{
                v.x, v.y, glyph(cell, &buf), cells(cell), if (cell.tail.wide) @as(Text, "s") else "",
            }, sys.style(.title, .{}));
        }
        if (v.selection()) |r| {
            if (self.c.h >= 17) _ = self.next();
            self.state(r);
        }
        const meta = &v.metadata;
        if (meta.stats.error_name) |message| self.row("Draw", message, true);
        if (meta.stats.seen > 0) {
            if (meta.uncertain_hits) {
                self.row("Pointer", "unknown", false);
            } else if (meta.hit(v.x, v.y)) |i| {
                const target = meta.records()[i];
                self.row("Pointer", target.id orelse @tagName(target.kind), false);
            } else self.row("Pointer", "none", false);
            for (meta.records()) |r| {
                if (r.focused) {
                    self.row("Focus", r.id orelse @tagName(r.kind), false);
                    break;
                }
            }
        }
        if (self.c.h >= 17) _ = self.next();
        inline for (.{ cell.style.fg, cell.style.bg }, .{ "Foreground", "Background" }) |color, label| {
            if (self.next()) |line| {
                const tag = if (line.w >= 19) label else label[0..1];
                const left = self.column(tag);
                _ = line.text(0, 0, tag, sys.style(.secondary, .{}));
                _ = line.print(left, 0, "#{X:0>6}", .{color}, sys.style(.body, .{}));
                if (line.w > left + 9) line.put(left + 9, 0, ' ', .{ .bg = color });
            }
        }
        self.contrast(cell.style);
        var attrs: [64]u8 = undefined;
        var used: usize = 0;
        inline for (.{ "bold", "dim", "italic", "underline", "reverse", "strike" }) |name| {
            if (@field(cell.style.attrs, name)) {
                if (used != 0) {
                    attrs[used] = ' ';
                    used += 1;
                }
                @memcpy(attrs[used..][0..name.len], name);
                used += name.len;
            }
        }
        if (used == 0) self.row("Style", "plain", false) else {
            var remaining: Text = attrs[0..used];
            const width = @max(10, self.c.w -| self.column("Style"));
            while (remaining.len > width) {
                const n = std.mem.lastIndexOfScalar(u8, remaining[0 .. width + 1], ' ') orelse break;
                self.row(if (remaining.ptr == attrs[0..].ptr) "Style" else "", remaining[0..n], false);
                remaining = remaining[n + 1 ..];
            }
            self.row(if (remaining.ptr == attrs[0..].ptr) "Style" else "", remaining, false);
        }
        if (cell.cp != 0) {
            var buf: [unicode.max_glyph_bytes]u8 = undefined;
            const text = snapshot.cellText(cell, &buf);
            var it = (std.unicode.Utf8View.init(text) catch unreachable).iterator();
            var first = true;
            while (it.nextCodepoint()) |cp| {
                self.pair(if (first) "Code point" else "", "U+{X:0>4}", .{cp});
                first = false;
            }
        }
        if (meta.stats.omitted != 0) self.pair("Omitted", "{d} records", .{meta.stats.omitted});
    }
};

fn details(v: *Viewer, c: Canvas) void {
    v.properties = bounds(c);
    var p = Properties{ .v = v, .c = c };
    p.describe();
    v.detail_limit = p.count -| p.c.h;
    if (v.detail_top > v.detail_limit) {
        v.detail_top = v.detail_limit;
        c.clear(v.system.style(.body, .{}));
        p = .{ .v = v, .c = c };
        p.describe();
    }
}

fn footer(v: *Viewer, c: Canvas) void {
    var items: [6]Viewer.Footer.Action = undefined;
    var n: usize = 0;
    if (v.details) {
        if (v.detail_limit != 0) {
            items[n] = .{ .key = "↑↓", .label = "More", .compact = "", .priority = 9 };
            n += 1;
        }
    } else if (c.w >= 52 or v.metadata.stats.clipped == 0) {
        items[n] = .{ .key = "←↑↓→", .label = "Move", .priority = 3 };
        n += 1;
    }
    if (v.metadata.stats.clipped > 0 and (!v.details or c.w >= 44)) {
        items[n] = .{ .id = .next, .key = "]", .label = "Next clip", .compact = "Clip", .priority = 6 };
        n += 1;
        if (c.w >= 64 and v.metadata.stats.clipped > 1) {
            items[n] = .{ .id = .previous, .key = "[", .label = "Previous", .compact = "Prev", .priority = 1 };
            n += 1;
        }
    }
    if (v.selection() != null and v.selection().?.parent != null and (!v.details or c.w >= 48)) {
        items[n] = .{ .id = .parent, .key = "p", .label = "Parent", .priority = 5 };
        n += 1;
    }
    items[n] = .{ .id = .details, .key = "Tab", .label = if (v.details) "Frame" else "Details", .compact = if (v.details) "" else "Info", .priority = 10 };
    items[n + 1] = .{ .id = .close, .key = "Esc", .label = if (v.details) "Back" else "Close", .compact = if (c.w < 28) "" else null, .priority = 11 };
    const inset = @as(usize, @intFromBool(c.w >= 60));
    const surface = v.system.style(.row, .{ .selected = true });
    c.clear(surface);
    _ = v.footer.draw(c.view(.{ .x = inset, .w = c.w -| (inset * 2), .h = 1 }), items[0 .. n + 2], .{
        .theme = v.system.theme,
        .surface = surface,
        .primary = if (v.details) n else 0,
        .trailing = n,
        .gap = 2,
        .keep_gap = c.w >= 40,
        .padding = 0,
    }) catch unreachable;
    c.restyle(v.system.styles.footer);
}

pub fn draw(v: *Viewer, c: Canvas) void {
    c.clear(v.system.style(.body, .{}));
    v.properties = .{};
    v.viewport = .{};
    if (c.w == 0 or c.h == 0) {
        v.footer.invalidate();
        return;
    }
    const body = c.view(.{ .w = c.w, .h = if (c.h > 1) c.h - 1 else 1 });
    if (c.w >= v.frame.w + 36 and body.h >= 7) {
        source(v, body.view(.{ .w = v.frame.w, .h = body.h }));
        details(v, body.view(.{ .x = v.frame.w + 2, .w = body.w, .h = body.h }));
    } else if (v.details) {
        details(v, body);
    } else {
        if (body.h > 1) source(v, body.view(.{ .w = c.w, .h = body.h - 1 }));
        readout(v, body.view(.{ .y = body.h - 1, .w = c.w, .h = 1 }));
    }
    if (c.h > 1) footer(v, c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 })) else v.footer.invalidate();
}

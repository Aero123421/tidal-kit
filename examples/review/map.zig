//! Browse the entire comparison using only the file list. No patch is read
//! until Enter opens one file. Adjacent files share a bar on dense branches.
const std = @import("std");
const ui = @import("tidal");
const store = @import("store.zig");
const chrome = @import("chrome.zig");
const Map = @This();
const Canvas = ui.Canvas;
const Text = []const u8;
const Range = ui.charts.Range;
const theme = chrome.theme;
const palette = chrome.palette;
const ink = chrome.ink;
const bold = chrome.bold;
const part = chrome.part;
const line = chrome.line;
const capacity = 160;

// Even at two groups per level, sixteen splits cover the 50,000-file cap.
parents: [16]Range = undefined,
depth: usize = 0,
scope: Range,
anchor: usize,
scale: ui.charts.Scale = .logarithmic,
bars: [capacity]ui.charts.Bar = undefined,
binary: [capacity]bool = undefined,
columns: usize = 0,
available: usize = 0,
page: usize = 1,
cached: bool = false,
peak: usize = 0,
plus_width: usize = 0,
minus_width: usize = 0,
plot: ui.charts.Plot = .{},
rows: ui.Rect = .{},
first: usize = 0,

pub fn init(list: *const store.Listing, index: usize, size: ui.Rect) Map {
    std.debug.assert(index < list.files.len);
    var map = Map{ .scope = .{ .first = 0, .end = list.files.len }, .anchor = index };
    map.resize(size.w);
    map.page = geometry(size.w, size.h, list).page;
    return map;
}

fn padding(width: usize) usize {
    return if (width >= 80) 3 else if (width >= 32) 1 else 0;
}

// Keyboard events may arrive in the same batch as a zoom. Update their
// grouping immediately, leaving aggregation and mouse targets for draw.
fn resize(self: *Map, width: usize) void {
    const available = @min(capacity, @max(2, width -| (2 * padding(width))));
    if (self.available == available) return;
    self.available = available;
    self.regroup();
}

fn regroup(self: *Map) void {
    const n = self.count();
    self.columns = if (n <= self.available) n else @max(2, self.available / 3);
    self.cached = false;
    self.rows = .{};
    self.plot = .{};
}

fn count(self: *const Map) usize {
    return self.scope.end - self.scope.first;
}

fn group(self: *const Map, i: usize) Range {
    const n = self.count();
    return .{
        .first = self.scope.first + i * n / self.columns,
        .end = self.scope.first + (i + 1) * n / self.columns,
    };
}

fn selected(self: *const Map) usize {
    return ((self.anchor - self.scope.first + 1) * self.columns - 1) / self.count();
}

fn fit(self: *Map, list: *const store.Listing, width: usize) void {
    self.resize(width);
    if (self.cached) return;
    self.cached = true;
    self.peak = 0;
    self.plus_width = 0;
    self.minus_width = 0;
    for (self.bars[0..self.columns], 0..) |*bar, i| {
        const r = self.group(i);
        bar.* = .{ .muted = true };
        self.binary[i] = true;
        for (list.files[r.first..r.end], list.visits[r.first..r.end]) |f, visit| {
            bar.up += f.added orelse 0;
            bar.down += f.removed orelse 0;
            bar.muted = bar.muted and visit.viewed;
            self.binary[i] = self.binary[i] and f.added == null;
        }
        self.peak = @max(self.peak, bar.up +| bar.down);
        self.plus_width = @max(self.plus_width, std.fmt.count("+{d}", .{bar.up}));
        self.minus_width = @max(self.minus_width, std.fmt.count("-{d}", .{bar.down}));
    }
}

fn move(self: *Map, delta: isize) void {
    const before = self.selected();
    const index = if (delta < 0) before -| @abs(delta) else @min(before + @abs(delta), self.columns - 1);
    if (before != index) self.anchor = self.group(index).first;
}

pub const Result = union(enum) { ignore, redraw, cancel, quit, open: usize };

fn enter(self: *Map) Result {
    const current = self.group(self.selected());
    if (current.end == current.first + 1) return .{ .open = current.first };
    self.parents[self.depth] = self.scope;
    self.depth += 1;
    self.scope = current;
    self.regroup();
    return .redraw;
}

fn back(self: *Map) Result {
    if (self.depth == 0) return .cancel;
    self.depth -= 1;
    self.scope = self.parents[self.depth];
    self.regroup();
    return .redraw;
}

pub fn handle(self: *Map, ev: ui.input.Event) Result {
    // Do not use stale hit targets after a zoom until the host repaints.
    if (ev == .mouse and ev.mouse.kind == .press) {
        const m = ev.mouse;
        switch (m.button) {
            .wheel_up => self.move(-1),
            .wheel_down => self.move(1),
            .left => {
                const rows = self.rows;
                const index = if (self.plot.at(m.x, m.y)) |r| r.first else if (m.x >= rows.x and m.x - rows.x < rows.w and
                    m.y >= rows.y and m.y - rows.y < rows.h) self.first + m.y - rows.y else return .ignore;
                if (index >= self.columns) return .ignore;
                if (index == self.selected()) return self.enter();
                self.anchor = self.group(index).first;
            },
            else => return .ignore,
        }
        return .redraw;
    }
    if (ev != .key or ev.key.mods.ctrl or ev.key.mods.alt) return .ignore;
    const k = ev.key;
    if (k.code == .escape) return self.back();
    if (k.code == .char) switch (k.cp) {
        'q', 'Q' => return .quit,
        'm' => return .cancel,
        's' => {
            self.scale = if (self.scale == .linear) .logarithmic else .linear;
            return .redraw;
        },
        else => {},
    };
    const page: isize = @intCast(@max(1, self.page));
    switch (k.code) {
        .left, .up => self.move(-1),
        .right, .down => self.move(1),
        .page_up => self.move(-page),
        .page_down => self.move(page),
        .home => self.anchor = self.scope.first,
        .end => self.anchor = self.scope.end - 1,
        .enter => return self.enter(),
        .char => switch (k.cp) {
            'h', 'k', '[' => self.move(-1),
            'l', 'j', ']' => self.move(1),
            'g' => self.anchor = self.scope.first,
            'G' => self.anchor = self.scope.end - 1,
            else => return .ignore,
        },
        else => return .ignore,
    }
    return .redraw;
}

fn heading(self: *const Map, c: Canvas) void {
    const label = if (self.columns == self.count()) "file" else "group";
    const scale: Text = if (self.scale == .linear) "linear" else "log";
    const used = c.print(0, 0, "File map   {d} {s}{s}", .{ self.columns, label, if (self.columns == 1) "" else "s" }, bold(theme.fg, theme.bg));
    if (self.peak == 0 or c.w < used + scale.len + 3) return;
    const right = c.w - scale.len;
    _ = c.text(right, 0, scale, ink(theme.muted, theme.bg));
    if (right >= used + 32) {
        _ = c.text(right - 29, 0, "↑ additions", ink(palette.added, theme.bg));
        _ = c.text(right - 15, 0, "↓ deletions", ink(palette.removed, theme.bg));
    }
}

fn histogram(self: *Map, c: Canvas, mono: bool) void {
    const w = @min(c.w, self.columns * 10);
    const x = (c.w - w) / 2;
    const chart = c.view(.{ .x = x, .w = w, .h = c.h });
    self.plot = ui.charts.divergingBars(chart, self.bars[0..self.columns], .{
        .theme = theme,
        .up = palette.added,
        .down = palette.removed,
        .monochrome = mono,
        .selected = self.selected(),
        .scale = self.scale,
    });
    if (c.h == 0 or w == 0) return;
    const y = self.plot.axis - c.oy;
    const border = ink(theme.edge, theme.bg);
    c.fill(.{ .y = y, .w = x, .h = 1 }, '─', border);
    c.fill(.{ .x = x + w, .y = y, .w = c.w - x - w, .h = 1 }, '─', border);
}

fn folder(path: Text) Text {
    return if (std.mem.indexOfScalar(u8, path, '/')) |i| path[0 .. i + 1] else "./";
}

// The selected name gets priority even when its band is one cell wide.
// The other names are centered over contiguous runs of the same folder.
fn directories(self: *const Map, c: Canvas, list: *const store.Listing) void {
    if (self.plot.columns == 0) return;
    const selected_index = self.selected();
    const name = folder(list.labels[self.anchor]);
    const b = self.plot.band(selected_index).?;
    const w = @min(c.w, ui.width(name));
    const center = b.x - c.ox + (b.w - 1) / 2;
    const x = @min(c.w - w, center -| (w / 2));
    ui.widgets.label(part(c, x, w), name, .left, bold(theme.accent, theme.bg));
    var i: usize = 0;
    var root_shown = std.mem.eql(u8, name, "./");
    while (i < self.columns) {
        const other = folder(list.labels[self.group(i).first]);
        const start = self.plot.band(i).?.x - c.ox;
        const first = i;
        i += 1;
        while (i < self.columns and std.mem.eql(u8, folder(list.labels[self.group(i).first]), other)) i += 1;
        if (selected_index >= first and selected_index < i) continue;
        const root = std.mem.eql(u8, other, "./");
        if (root and root_shown) continue;
        const last = self.plot.band(i - 1).?;
        const span = last.x + last.w - c.ox - start;
        const len = ui.width(other);
        if (len >= span) continue;
        const left = start + (span - len - 1) / 2;
        if (left <= x + w and left + len >= x) continue;
        _ = c.text(left, 0, other, ink(theme.muted, theme.bg));
        root_shown = root_shown or root;
    }
}

fn entry(self: *const Map, c: Canvas, list: *const store.Listing, i: usize, mono: bool) void {
    const selected_row = i == self.selected();
    const bg = if (selected_row) theme.selected else theme.bg;
    const range = self.group(i);
    const sample = self.bars[i];
    const stats = chrome.Counts{ .added = sample.up, .removed = sample.down };
    const single = range.end == range.first + 1;
    const fg = if (selected_row) theme.fg else if (sample.muted) theme.muted else 0xcbd2e5;
    const color = if (selected_row) theme.accent else theme.muted;
    const item = list.files[range.first];
    const binary = self.binary[i];
    const size = @max(6, self.plus_width + self.minus_width + 1);
    const prefix: usize = if (c.w >= 38) 4 else 2;
    var right = c.w -| 1;
    if (selected_row) {
        c.clear(ink(fg, bg));
        c.put(0, 0, if (mono) '>' else '▌', bold(theme.accent, bg));
    }
    if (prefix == 4) c.put(2, 0, if (sample.muted) 'x' else if (single) item.status else '+', ink(color, bg));
    if (right >= prefix + size + 8) {
        right -= size;
        if (binary) {
            ui.widgets.label(part(c, right, size), "binary", .right, ink(fg, bg));
        } else stats.aligned(part(c, right, size), self.minus_width, bg, selected_row);
        right -= 2;
    }
    if (c.w >= 70 and right >= 42 and !mono and self.peak != 0) {
        const width: usize = @min(23, c.w / 5);
        right -= width + 1;
        const total = sample.up +| sample.down;
        const length = (@as(u128, width) * total + self.peak - 1) / self.peak;
        stats.meter(part(c, right, @intCast(length)), bg, !selected_row);
        right -= 2;
    }
    const label = part(c, prefix, right -| prefix);
    var style = if (selected_row) bold(fg, bg) else ink(fg, bg);
    style.attrs.reverse = selected_row and mono;
    if (single) {
        ui.widgets.pathLabel(label, list.labels[range.first], ink(if (selected_row) chrome.blue else theme.muted, bg), style);
    } else {
        const used = label.print(0, 0, "{d}–{d}   ", .{ range.first + 1, range.end }, style);
        if (used < label.w) {
            const start = list.labels[range.first];
            const end = list.labels[range.end - 1];
            const common = std.mem.indexOfDiff(u8, start, end) orelse start.len;
            const dir = if (std.mem.lastIndexOfScalar(u8, start[0..common], '/')) |slash| start[0 .. slash + 1] else "";
            if (dir.len != 0) {
                ui.widgets.label(part(label, used, label.w - used), dir, .left, style);
            } else {
                const left = folder(start);
                const right_name = folder(end);
                const text = part(label, used, label.w - used);
                const width = ui.width(left) + ui.width(right_name) + 1;
                if (!std.mem.eql(u8, left, right_name) and width <= text.w) {
                    _ = text.print(0, 0, "{s}…{s}", .{ left, right_name }, style);
                } else _ = text.print(0, 0, "{d} files", .{range.end - range.first}, style);
            }
        }
    }
}

const Geometry = struct {
    heading: usize,
    top: usize,
    graph: usize,
    gap: usize,
    page: usize,
    footer: bool,
};

// Keep the number of rows stable across zoom levels. With only binary
// or mode changes the axis is enough, leaving more room for filenames.
fn geometry(width: usize, height: usize, list: *const store.Listing) Geometry {
    const spacious: usize = @intFromBool(height >= 19);
    const top: usize = @intFromBool(height >= 3) + 2 * spacious;
    const foot: usize = @intFromBool(height >= 2);
    const empty = list.added == 0 and list.removed == 0;
    const h = if (height < 7 or width < 2) 0 else if (empty) 1 else (height - top - foot) * 3 / 5;
    const gap: usize = @as(usize, @intFromBool(h >= 3)) + spacious;
    return .{
        .heading = spacious,
        .top = top,
        .graph = h,
        .gap = gap,
        .page = height -| (top + h + gap + foot),
        .footer = foot > 0,
    };
}

pub fn draw(self: *Map, list: *const store.Listing, c: Canvas, mono: bool) void {
    c.clear(theme.normal());
    const body = c.view(c.bounds().inset(padding(c.w), 0));
    self.fit(list, c.w);
    const g = geometry(c.w, c.h, list);
    self.page = g.page;
    if (g.top != 0) self.heading(line(body, g.heading));
    self.histogram(body.view(.{ .y = g.top, .w = body.w, .h = g.graph }), mono);
    if (g.gap > 0) self.directories(line(body, g.top + g.graph), list);
    const rows = body.view(.{ .y = g.top + g.graph + g.gap, .w = body.w, .h = g.page });
    self.rows = .{ .x = rows.ox, .y = rows.oy, .w = rows.w, .h = rows.h };
    self.first = @min(self.columns -| rows.h, self.selected() -| (rows.h / 2));
    for (self.first..@min(self.columns, self.first + rows.h)) |i| self.entry(line(rows, i - self.first), list, i, mono);
    if (g.footer) {
        const bar = line(c, c.h - 1);
        bar.clear(ink(theme.muted, chrome.rail));
        const target = self.group(self.selected());
        const action: Text = if (target.end - target.first > 1) "zoom" else "open";
        const shortcuts = [_]chrome.Hint{
            .{ "Esc", "back" }, .{ "Enter", action },     .{ "←/→", "move" }, .{ "s", "scale" },
            .{ "g/G", "ends" }, .{ "PgUp/PgDn", "page" }, .{ "m", "close" },      .{ "q", "quit" },
        };
        if (self.peak == 0) {
            const without_scale = shortcuts[0..3].* ++ shortcuts[4..].*;
            chrome.hints(bar, &without_scale, mono);
        } else chrome.hints(bar, &shortcuts, mono);
    }
}

test "file map groups 50,000 paths, preserves a file across zoom and rejects stale clicks" {
    const t = std.testing;
    const n = 50_000;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try a.alloc(@import("git.zig").File, n);
    const paths = try a.alloc(Text, n);
    const visits = try a.alloc(store.Visit, n);
    @memset(files, .{ .path = "src/a.zig", .added = 1, .removed = 3 });
    @memset(paths, "src/a.zig");
    @memset(visits, .{});
    const list = store.Listing{
        .arena = undefined,
        .picker = undefined,
        .files = files,
        .labels = paths,
        .visits = visits,
        .added = n,
        .removed = 3 * n,
    };
    var grid = try ui.Grid.init(a, 160, 30);
    defer grid.deinit();
    const c = grid.canvas();
    var map = Map.init(&list, 0, c.bounds());
    map.draw(&list, c, false);
    var total: usize = 0;
    for (map.bars[0..map.columns]) |bar| {
        total += bar.up;
        try t.expectEqual(bar.up * 3, bar.down);
    }
    try t.expectEqual(n, total);

    const click = ui.input.Event{ .mouse = .{
        .kind = .press,
        .button = .left,
        .x = map.plot.band(map.columns - 1).?.x,
        .y = map.plot.axis,
    } };
    try t.expect(map.handle(click) == .redraw);
    try t.expectEqual(map.columns - 1, map.selected());
    try t.expect(map.handle(click) == .redraw);
    try t.expectEqual(1, map.depth);
    try t.expect(map.handle(click) == .ignore);
    _ = map.handle(.{ .key = .{ .code = .end } });
    try t.expectEqual(n - 1, map.anchor);
    _ = map.handle(.{ .key = .{ .code = .escape } });
    try t.expectEqual(0, map.depth);
    for ([_]usize{ 80, 36, 2, 1, 99, 159, 48, 1 }) |w| {
        map.draw(&list, c.view(.{ .w = w, .h = 13 }), true);
        try t.expectEqual(n, map.group(map.selected()).end);
    }
    // All events in a single frame, even on a one-cell terminal.
    const enter_key = ui.input.Event{ .key = .{ .code = .enter } };
    var jumps: usize = 0;
    while (map.handle(enter_key) == .redraw) : (jumps += 1) try t.expect(jumps < 16);
    try t.expectEqual(n - 1, map.handle(enter_key).open);
    while (map.depth > 0) _ = map.handle(.{ .key = .{ .code = .escape } });
    try t.expectEqual(n - 1, map.anchor);
    try t.expect(map.handle(.{ .key = .{ .code = .escape } }) == .cancel);
}

test "page keys use the same row count immediately after opening and zooming" {
    const t = std.testing;
    var map = Map.init(&.{
        .arena = undefined,
        .picker = undefined,
        .files = &([_]@import("git.zig").File{.{ .path = "a", .added = 1, .removed = 0 }} ** 480),
        .labels = undefined,
        .visits = undefined,
        .added = 480,
    }, 0, .{ .w = 80, .h = 17 });
    const page_down = ui.input.Event{ .key = .{ .code = .page_down } };
    _ = map.handle(page_down);
    try t.expectEqual(100, map.anchor);
    _ = map.handle(.{ .key = .{ .code = .enter } });
    _ = map.handle(page_down);
    try t.expectEqual(105, map.anchor);
    try t.expectEqual(105, map.handle(.{ .key = .{ .code = .enter } }).open);
}

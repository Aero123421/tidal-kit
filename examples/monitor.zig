//! Read-only local monitor. No network, process enumeration, or subprocesses.
const std = @import("std");
const os = @import("builtin").os.tag;
const ui = @import("tidal");
const metrics = ui.metrics;
const w = ui.widgets;
const Canvas = ui.Canvas;
const Text = []const u8;
const bg = 0x0a101b;
const card = 0x101a2a;
const rule = 0x25354b;
const muted = 0x97aac3;
const ink = 0xe7f0ff;
const mint = 0x63edce;
const orchid = 0xbb9bff;
const gold = 0xffbf76;
const blue = 0x65b5ff;
const mib = 1024 * 1024;
const gib = 1024 * mib;
const max_points = 120;
const intervals = [_]f64{ 0.5, 1, 2, 5 };

fn f(n: anytype) f64 {
    return @floatFromInt(n);
}
fn st(fg: u32) ui.Style {
    return .{ .fg = fg, .bg = bg };
}
fn onCard(fg: u32) ui.Style {
    return .{ .fg = fg, .bg = card };
}
fn line(c: Canvas, y: usize) Canvas {
    return c.view(.{ .y = y, .w = c.w, .h = 1 });
}
fn inner(c: Canvas, title: Text, accent: u32) Canvas {
    const v = w.panel(c, title, .{ .accent = accent, .bg = card, .edge = rule });
    return v.view(v.bounds().inset(1, 0));
}
fn right(c: Canvas, y: usize, color: u32, comptime fmt: Text, args: anytype) void {
    var buf: [128]u8 = undefined;
    const label = std.fmt.bufPrint(&buf, fmt, args) catch return;
    w.label(line(c, y), label, .right, onCard(color));
}

const Series = struct {
    data: [max_points]?f64 = @splat(null),
    n: usize = 0,
    head: usize = 0,

    fn add(self: *Series, v: ?f64) void {
        self.data[self.head] = v;
        self.head = (self.head + 1) % max_points;
        self.n = @min(self.n + 1, max_points);
    }
    fn at(self: *const Series, i: usize) ?f64 {
        if (i >= self.n) return null;
        return self.data[(self.head + max_points - self.n + i) % max_points];
    }
    fn peak(self: *const Series) ?f64 {
        var hi: ?f64 = null;
        for (self.data) |v| if (v) |x| {
            hi = @max(hi orelse 0, x);
        };
        return hi;
    }
    fn draw(self: *const Series, c: Canvas, title: Text, color: u32, adaptive: bool) void {
        const v = inner(c, title, color);
        if (v.w < 13 or v.h < 3) return;
        const last = self.at(self.n -| 1);
        if (last) |x| {
            _ = v.print(0, 0, "{d:.1}%", .{x * 100}, .{ .fg = ink, .bg = card, .attrs = .{ .bold = true } });
        } else _ = v.text(0, 0, "—", onCard(muted));
        if (v.w >= 22) {
            if (self.peak()) |x| right(v, 0, muted, "peak {d:.1}%", .{x * 100}) else right(v, 0, muted, "no data", .{});
        }
        const maximum = if (adaptive) @max(0.1, @ceil((self.peak() orelse 1) * 10) / 10) else 1;
        if (v.h >= 4) {
            _ = v.print(0, v.h - 1, "0–{d:.0}%", .{maximum * 100}, onCard(muted));
            if (v.w >= 24) right(v, v.h - 1, muted, "{d} / 120", .{self.n});
        }
        const graph = v.view(.{ .y = 1, .w = v.w, .h = v.h - (if (v.h >= 4) @as(usize, 2) else 1) });
        const p = ui.graphics.Pixels.braille(graph);
        // Equal horizontal spacing per recorded sample. Missing readings leave gaps.
        const xlim: usize = @intCast(p.width() - 1);
        const ylim: usize = @intCast(p.height() - 1);
        for (0..graph.h) |y| {
            var x: usize = 0;
            while (x < graph.w) : (x += 5) graph.put(x, y, '·', onCard(rule));
        }
        var prev: ?struct { x: i32, y: i32 } = null;
        for (0..self.n) |i| {
            const sample = self.at(i) orelse {
                prev = null;
                continue;
            };
            const x: i32 = @intCast(if (self.n < 2) xlim else i * xlim / (self.n - 1));
            const y: i32 = @intFromFloat(@round(f(ylim) * (1 - std.math.clamp(sample / maximum, 0, 1))));
            if (prev) |a| p.line(a.x, a.y, x, y, color) else p.plot(x, y, color);
            prev = .{ .x = x, .y = y };
            if (i + 1 == self.n) p.disc(x, y, 1, ink);
        }
        // Give the curve depth without changing sample coordinates.
        for (0..graph.w) |x| {
            var under = false;
            for (0..graph.h) |y| {
                const cell = graph.get(x, y);
                if (cell.cp >= 0x2800 and cell.cp <= 0x28ff) under = true;
                if (under) {
                    var style = cell.style;
                    style.bg = ui.mix(card, color, 0.16 - 0.125 * @as(f32, @floatCast(f(y) / f(graph.h))));
                    graph.put(x, y, if (cell.cp == '·') ' ' else cell.cp, style);
                }
            }
        }
    }
};

const Lane = struct {
    index: usize,
    rate: ?f64,
    fn busier(_: void, a: Lane, b: Lane) bool {
        const left = a.rate orelse -1;
        const right_value = b.rate orelse -1;
        return if (left == right_value) a.index < b.index else left > right_value;
    }
};
const Monitor = struct {
    reading: metrics.Reading = .{},
    last_time: ?f64 = null,
    cpu: Series = .{},
    ram: Series = .{},
    lanes: [metrics.max_cores]Lane = undefined,
    lane_history: [metrics.max_cores][48]u8 = @splat(@splat(255)),
    lane_head: usize = 0,
    count: usize = 0,
    self_cpu: ?f64 = null,
    cadence: usize = 1,
    paused: bool = false,
    adaptive: bool = true,
    sorted: bool = false,
    expanded: bool = false,
    offset: usize = 0,
    page_size: usize = 1,
    repaint: bool = true,
    last_width: usize = 0,
    last_height: usize = 0,

    fn ingest(self: *Monitor, r: metrics.Reading, seconds: f64) void {
        const previous = &self.reading;
        const dt = seconds - (self.last_time orelse seconds);
        self.self_cpu = if (dt > 0 and previous.self_seconds != null and r.self_seconds != null and r.self_seconds.? >= previous.self_seconds.?) (r.self_seconds.? - previous.self_seconds.?) / dt else null;
        self.cpu.add(if (previous.cpu != null and r.cpu != null and dt > 0) r.cpu.?.busy(previous.cpu.?) else null);
        self.ram.add(if (r.ram) |m| m.ratio() else null);
        self.count = 0;
        for (&r.cores, 0..) |counter, i| {
            self.lane_history[i][self.lane_head] = 255;
            const current = counter orelse continue;
            self.lanes[self.count] = .{ .index = i, .rate = if (previous.cores[i] != null and dt > 0) current.busy(previous.cores[i].?) else null };
            if (self.lanes[self.count].rate) |v| self.lane_history[i][self.lane_head] = @intFromFloat(@round(v * 100));
            self.count += 1;
        }
        self.lane_head = (self.lane_head + 1) % 48;
        self.reading = r;
        self.last_time = seconds;
        self.sortLanes();
    }
    fn sortLanes(self: *Monitor) void {
        if (self.sorted) {
            std.mem.sort(Lane, self.lanes[0..self.count], {}, Lane.busier);
        } else {
            std.mem.sort(Lane, self.lanes[0..self.count], {}, struct {
                fn less(_: void, a: Lane, b: Lane) bool {
                    return a.index < b.index;
                }
            }.less);
        }
    }
    fn page(self: *Monitor, forward: bool) void {
        if (forward) {
            if (self.offset + self.page_size < self.count) self.offset += self.page_size;
        } else self.offset -|= self.page_size;
    }
    pub fn animating(self: *Monitor) bool {
        return !self.paused;
    }
    pub fn event(self: *Monitor, ev: ui.input.Event) ui.app.Action {
        switch (ev) {
            .key => |k| switch (k.code) {
                .escape => return .quit,
                .tab => {
                    self.expanded = !self.expanded;
                    self.offset = 0;
                },
                .left, .up, .page_up => self.page(false),
                .right, .down, .page_down => self.page(true),
                .home => self.offset = 0,
                .end => self.offset = (self.count -| 1) / self.page_size * self.page_size,
                .char => switch (k.cp) {
                    'q', 'Q' => return .quit,
                    ' ' => {
                        self.paused = !self.paused;
                        if (!self.paused) self.last_time = null;
                    },
                    's', 'S' => {
                        self.sorted = !self.sorted;
                        self.offset = 0;
                        self.sortLanes();
                    },
                    'a', 'A' => self.adaptive = !self.adaptive,
                    '+', '=' => self.cadence -|= 1,
                    '-' => self.cadence = @min(intervals.len - 1, self.cadence + 1),
                    'r', 'R' => {
                        self.cpu = .{};
                        self.ram = .{};
                        self.lane_history = @splat(@splat(255));
                        self.last_time = null;
                    },
                    else => return .ignore,
                },
                else => return .ignore,
            },
            .focus => |focused| {
                if (focused) self.last_time = null;
            },
            .mouse => |m| {
                if (m.kind != .press) return .ignore;
                switch (m.button) {
                    .wheel_up => self.page(false),
                    .wheel_down => self.page(true),
                    else => return .ignore,
                }
            },
            else => return .ignore,
        }
        self.repaint = true;
        return .redraw;
    }
    fn coreGrid(self: *Monitor, c: Canvas) void {
        const v = inner(c, "Logical CPUs", mint);
        if (v.w < 15 or v.h < 2) return;
        if (self.count == 0) {
            _ = v.text(0, 0, "No per-core data", onCard(muted));
            if (v.h > 1) _ = v.text(0, 1, "Tab returns to overview", onCard(muted));
            self.offset = 0;
            return;
        }
        const cols = @max(1, @min(self.count, v.w / 23, 4));
        const rows = v.h - 1;
        self.page_size = rows * cols;
        self.offset = @min(self.offset, self.count - 1) / self.page_size * self.page_size;
        const end = @min(self.count, self.offset + self.page_size);
        const visible = self.lanes[self.offset..end];
        const stride = @min(4, rows / ((visible.len + cols - 1) / cols));
        for (visible, 0..) |item, i| {
            const x = (i % cols) * v.w / cols;
            const y = (i / cols) * stride;
            const space: usize = if (i % cols + 1 == cols) 0 else 2;
            const n = (i % cols + 1) * v.w / cols - x - space;
            const lane = v.view(.{ .x = x, .y = y, .w = n, .h = 1 });
            _ = lane.print(0, 0, "{d:0>2}", .{item.index}, onCard(muted));
            if (item.rate) |rate| {
                const accent: u32 = if (rate >= 0.85) gold else if (rate >= 0.55) blue else mint;
                const meter = lane.view(.{ .x = 4, .w = n - 11, .h = 1 });
                w.progress(meter, @floatCast(rate), .{ .edge = rule, .accent = accent });
                right(lane, 0, if (rate >= 0.85) gold else ink, "{d:.1}%", .{rate * 100});
            } else right(lane, 0, muted, "—", .{});
            if (stride >= 3) {
                const length = @min(n - 4, 48);
                for (0..length) |j| {
                    const tick = self.lane_history[item.index][(self.lane_head + 48 - length + j) % 48];
                    const x0 = x + 4 + j;
                    if (tick == 255) {
                        v.put(x0, y + 1, '·', onCard(rule));
                        continue;
                    }
                    const cp: u21 = if (tick == 0) '▁' else 0x2580 + @as(u21, @intFromFloat(@ceil(f(tick) * 8 / 100)));
                    const color = if (tick == 0) rule else ui.mix(blue, gold, @floatCast(f(tick) / 100));
                    v.put(x0, y + 1, cp, onCard(color));
                }
            }
        }
        _ = v.text(0, v.h - 1, if (self.sorted) "BUSY" else "ID", onCard(muted));
        if (v.w >= 17) right(v, v.h - 1, muted, "{d}–{d} / {d}", .{ self.offset + 1, end, self.count });
    }

    fn facts(self: *const Monitor, c: Canvas) void {
        const v = inner(c, "System", blue);
        if (v.w < 27 or v.h == 0) return;
        const r = &self.reading;
        const labels = [_]Text{ "Uptime", "Load", "RAM", "Avail", "Swap", "Self CPU", "Self max" };
        const gap: usize = if (v.h >= 13) 2 else 1;
        for (labels, 0..) |name, index| {
            const y = index * gap;
            if (y >= v.h) break;
            _ = v.text(0, y, name, onCard(muted));
            const readout = v.view(.{ .x = 9, .y = y, .w = v.w - 9, .h = 1 });
            switch (index) {
                0 => if (r.uptime) |t| {
                    right(readout, 0, ink, "{d}d {d:0>2}h {d:0>2}m", .{ t / 86400, t / 3600 % 24, t / 60 % 60 });
                    continue;
                },
                1 => if (r.load) |a| {
                    right(readout, 0, ink, "{d:.2} {d:.2} {d:.2}", .{ a[0], a[1], a[2] });
                    continue;
                },
                2 => if (r.ram) |ram| {
                    right(readout, 0, orchid, "{d:.1} / {d:.1} GiB", .{ f(ram.total - ram.available) / gib, f(ram.total) / gib });
                    continue;
                },
                3 => if (r.ram) |ram| {
                    right(readout, 0, ink, "{d:.2} GiB", .{f(ram.available) / gib});
                    continue;
                },
                4 => if (r.swap) |s| {
                    if (s.total == 0) right(readout, 0, muted, "off", .{}) else right(readout, 0, ink, "{d:.1} / {d:.1} GiB", .{ f(s.total - s.available) / gib, f(s.total) / gib });
                    continue;
                },
                5 => if (self.self_cpu) |cpu| {
                    right(readout, 0, ink, "{d:.2}%", .{cpu * 100});
                    continue;
                },
                6 => if (r.self_peak) |peak| {
                    right(readout, 0, ink, "{d:.2} MiB", .{f(peak) / mib});
                    continue;
                },
                else => {},
            }
            right(readout, 0, muted, "—", .{});
        }
    }

    fn render(self: *Monitor, screen: Canvas, focused: bool) void {
        screen.clear(st(ink));
        if (screen.w < 42 or screen.h < 14) {
            _ = screen.text(0, 0, "TIDAL  /  MONITOR", st(mint));
            _ = screen.text(0, 2, "Resize to 42 × 14   q quit", st(muted));
            return;
        }
        const c = ui.layout.center(screen, @min(158, screen.w - 2), @min(48, screen.h - (if (screen.h >= 24) @as(usize, 2) else 0)));
        const live = !self.paused and focused;
        _ = c.text(1, 0, "///", st(mint));
        _ = c.text(5, 0, "tidal", .{ .fg = ink, .bg = bg, .attrs = .{ .bold = true } });
        _ = c.text(11, 0, "/ monitor", st(muted));
        if (c.w >= 68) {
            if (self.reading.core_count > 0) {
                _ = c.print(24, 0, "{s}   ·   {d} logical", .{ metrics.system_name, self.reading.core_count }, st(muted));
            } else _ = c.text(24, 0, metrics.system_name, st(muted));
        }
        _ = c.print(c.w - 17, 0, "{d:.1}s", .{intervals[self.cadence]}, st(muted));
        _ = c.text(c.w - 9, 0, if (live) "● LIVE" else "Ⅱ HOLD", st(if (live) mint else gold));
        const gap: usize = if (c.h >= 22) 1 else 0;
        const body = c.view(.{ .y = 1 + gap, .w = c.w, .h = c.h - 2 - 2 * gap });
        if (self.expanded) {
            self.coreGrid(body);
        } else {
            const both = body.w >= 66;
            const charts_h = @min(16, @max(6, body.h * 48 / 100));
            const charts = ui.layout.split(body.view(.{ .w = body.w, .h = charts_h }), .horizontal, 1, &.{ .{ .flex = 1 }, .{ .flex = 1 } });
            self.cpu.draw(charts[0], "CPU busy", mint, self.adaptive);
            self.ram.draw(charts[1], if (os == .macos) "RAM est." else "RAM used", orchid, self.adaptive);
            const lower = body.view(.{ .y = charts_h + gap, .w = body.w, .h = body.h - charts_h - gap });
            if (both and self.count > 0) {
                const width = @min(45, @max(34, lower.w / 3));
                self.coreGrid(lower.view(.{ .w = lower.w - width - 1, .h = lower.h }));
                self.facts(lower.view(.{ .x = lower.w - width, .w = width, .h = lower.h }));
            } else self.facts(lower);
        }
        const keys = if (c.w >= 106)
            "tab  view    ↑↓  page    s  sort    a  scale    +/−  rate    r  reset    space  hold    q  quit"
        else if (c.w >= 68) "tab view   ↑↓ page   s sort   a scale   +/- rate   space hold   q quit" else "tab view  ↑↓ page  space hold  q quit";
        w.label(line(c, c.h - 1), keys, .center, st(muted));
    }
    pub fn draw(self: *Monitor, c: Canvas, frame: ui.app.Frame) void {
        if (frame.focused and !self.paused and (self.last_time == null or frame.seconds - self.last_time.? >= intervals[self.cadence])) {
            self.ingest(metrics.Reading.sample(), frame.seconds);
            self.repaint = true;
        }
        if (!self.repaint and self.last_width == c.w and self.last_height == c.h) return;
        self.last_width = c.w;
        self.last_height = c.h;
        self.repaint = false;
        self.render(c, frame.focused);
    }
};

/// Print a measured sample without terminal escape sequences for scripts.
fn once() !void {
    var timer = try std.time.Timer.start();
    var m = Monitor{};
    m.ingest(metrics.Reading.sample(), f(timer.read()) / 1e9);
    std.time.sleep(250 * std.time.ns_per_ms);
    m.ingest(metrics.Reading.sample(), f(timer.read()) / 1e9);
    const out = std.io.getStdOut().writer();
    const r = &m.reading;
    try out.print("system={s}\n", .{metrics.system_name});
    if (r.core_count > 0) try out.print("logical_cpus={d}\n", .{r.core_count});
    if (m.cpu.at(1)) |cpu| try out.print("cpu_percent={d:.2}\n", .{cpu * 100});
    if (r.ram) |ram| try out.print("memory_available_bytes={d}\nmemory_total_bytes={d}\n", .{ ram.available, ram.total });
    if (r.swap) |swap| try out.print("swap_available_bytes={d}\nswap_total_bytes={d}\n", .{ swap.available, swap.total });
    if (r.uptime) |t| try out.print("uptime_seconds={d}\n", .{t});
    if (r.load) |load| try out.print("load_1m={d:.2}\nload_5m={d:.2}\nload_15m={d:.2}\n", .{ load[0], load[1], load[2] });
    if (m.self_cpu) |cpu| try out.print("self_cpu_percent={d:.3}\n", .{cpu * 100});
    if (r.self_peak) |peak| try out.print("self_peak_rss_bytes={d}\n", .{peak});
}

pub fn main() !void {
    var args = try std.process.argsWithAllocator(std.heap.page_allocator);
    defer args.deinit();
    _ = args.skip();
    if (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--once")) return once();
        if (std.mem.eql(u8, arg, "--help")) return std.io.getStdOut().writeAll("Tidal Monitor   [--once]\n--once  Print available counters as key=value and exit.\nTab view | arrows page | s sort | a scale | +/- rate | space pause | r reset | q quit\n");
        return error.UnknownOption;
    }
    if (!std.io.getStdOut().isTty() or !std.io.getStdIn().isTty()) return once();
    var app = Monitor{};
    try ui.run(std.heap.page_allocator, &app, .{ .fps = 2, .reduced_motion = false, .terminal = .{ .standalone = true, .focus = true, .mouse = true } });
}

test "bounded history retains order, gaps, and recent peak" {
    var h = Series{};
    h.add(1);
    h.add(null);
    for (0..max_points - 1) |i| h.add(f(i) / max_points);
    try std.testing.expect(h.n == max_points and h.at(0) == null and h.at(1).? == 0);
    try std.testing.expectEqual(f(max_points - 2) / max_points, h.peak().?);
}

test "readings, rank, pause, reconnect, resize, sparse and crowded processors" {
    var m = Monitor{};
    var r = metrics.Reading{};
    r.ram = .{ .total = 1024, .available = 448 };
    r.cpu = .{ .total = 600, .idle = 400 };
    r.cores[0] = r.cpu;
    r.cores[5] = r.cpu;
    r.core_count = 2;
    m.ingest(r, 0);
    try std.testing.expect(m.count == 2 and m.lanes[1].rate == null);
    r.cores[0] = .{ .total = 700, .idle = 480 };
    r.cores[5] = .{ .total = 700, .idle = 420 };
    r.cpu = .{ .total = 800, .idle = 500 };
    m.ingest(r, 1);
    try std.testing.expectEqual(@as(f64, 0.5), m.cpu.at(1).?);
    _ = m.event(.{ .key = .{ .code = .char, .cp = 's' } });
    try std.testing.expect(m.lanes[0].index == 5 and m.lanes[1].index == 0);
    _ = m.event(.{ .key = .{ .code = .char, .cp = ' ' } });
    try std.testing.expect(!m.animating());
    _ = m.event(.{ .key = .{ .code = .char, .cp = ' ' } });
    try std.testing.expect(m.animating() and m.last_time == null);
    m.ingest(r, 10);
    try std.testing.expect(m.cpu.at(2) == null);
    var grid = try ui.Grid.init(std.testing.allocator, 168, 60);
    defer grid.deinit();
    for (0..3) |stage| {
        if (stage == 1) {
            @memset(&r.cores, r.cpu);
            m.ingest(r, 11);
            @memset(&r.cores, metrics.Ticks{ .total = 850, .idle = 520 });
            m.ingest(r, 12);
        }
        if (stage == 2) m.ingest(.{}, 13);
        for (0..2) |view| {
            m.expanded = view == 1;
            for (0..168) |width| {
                const c = grid.canvas().view(.{ .w = width, .h = width % 60 });
                _ = m.event(.{ .key = .{ .code = .end } });
                m.render(c, true);
            }
        }
    }
}

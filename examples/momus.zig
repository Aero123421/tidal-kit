//! Momus, a read-only viewer for an append-only JSONL event stream.
//! With no path, play the clearly labelled, embedded local sample.
const std = @import("std");
const ui = @import("tidal");
const Canvas = ui.Canvas;
const Text = []const u8;
const w = ui.widgets;
const Viewport = ui.virtual.Viewport;
const demo: Text = @embedFile("agents.jsonl");
const max_line = 32 * 1024;
const max_text = 64 * 1024;
const max_agents = 16;
const max_events = 512;
const budget = 64 * 1024;
const bg = 0x0b101c;
const paper = 0x101929;
const surface = 0x162235;
const edge = 0x2b3a53;
const muted = 0x96a8c4;
const ink = 0xf0f4ff;
const mint = 0x65e6c8;
const lilac = 0xb99afa;
const blue = 0x78bcff;
const coral = 0xff8b76;
const amber = 0xffcb83;
const palette = [_]u32{ mint, lilac, blue, amber, 0xff98c2, 0x90efaf };
fn style(fg: u32, back: u32) ui.Style {
    return .{ .fg = fg, .bg = back };
}
fn strong(fg: u32, back: u32) ui.Style {
    return .{ .fg = fg, .bg = back, .attrs = .{ .bold = true } };
}
fn color(id: usize) u32 {
    return palette[id % palette.len];
}
fn row(c: Canvas, y: usize) Canvas {
    return c.view(.{ .y = y, .w = c.w, .h = 1 });
}
fn at(c: Canvas, x: usize, y: usize, n: usize) Canvas {
    return c.view(.{ .x = x, .y = y, .w = n, .h = 1 });
}
fn fmtEnd(c: Canvas, s: ui.Style, comptime pattern: Text, params: anytype) void {
    var scratch: [96]u8 = undefined;
    w.label(c, std.fmt.bufPrint(&scratch, pattern, params) catch "…", .right, s);
}

const State = enum {
    waiting,
    running,
    done,
    @"error",
    fn tint(self: State) u32 {
        return switch (self) {
            .waiting => muted,
            .running => blue,
            .done => mint,
            .@"error" => coral,
        };
    }
    fn mark(self: State) u21 {
        return switch (self) {
            .waiting => '◌',
            .running => '●',
            .done => '✓',
            .@"error" => '!',
        };
    }
};
// Keep JSON types exact. The default Zig converters also accept byte arrays
// as strings, numeric strings as counters and numeric enum tags as states.
fn Field(comptime T: type) type {
    return struct {
        value: T,
        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(source.*))!@This() {
            const token = try source.nextAllocMax(allocator, .alloc_if_needed, options.max_value_len.?);
            if (T == Text or T == State) {
                const str = switch (token) {
                    inline .string, .allocated_string => |str| str,
                    else => return error.UnexpectedToken,
                };
                if (T == State) return .{ .value = std.meta.stringToEnum(State, str) orelse return error.InvalidEnumTag };
                return .{ .value = str };
            }
            const num = switch (token) {
                inline .number, .allocated_number => |num| num,
                else => return error.UnexpectedToken,
            };
            return .{ .value = if (T == u64) try std.fmt.parseInt(u64, num, 10) else try std.fmt.parseFloat(f64, num) };
        }
    };
}
const Message = struct {
    agent: Field(Text),
    state: ?Field(State) = null,
    text: ?Field(Text) = null,
    tokens: ?Field(u64) = null,
    cost_usd: ?Field(f64) = null,
};
const Agent = struct {
    name: [96]u8 = undefined,
    name_len: usize = 0,
    state: State = .waiting,
    tokens: ?u64 = null,
    cost: ?f64 = null,
    buf: [max_text]u8 = undefined,
    len: usize = 0,
    clipped: bool = false,
    view: Viewport = .{ .follow = true },
    fn title(a: *const Agent) Text {
        return a.name[0..a.name_len];
    }
    fn output(a: *const Agent) Text {
        return a.buf[0..a.len];
    }
    fn append(a: *Agent, s: Text) void {
        if (s.len == 0) return;
        // A decoded event is at most max_line bytes. Compact in sizeable
        // chunks to amortize copies for many small streaming tokens.
        if (a.len + s.len > max_text) {
            var first = @max(max_text / 4, a.len + s.len - max_text);
            const cutoff = @min(first + 1024, a.len);
            if (std.mem.indexOfScalar(u8, a.buf[first..cutoff], '\n')) |i| first += i + 1;
            while (first < a.len and a.buf[first] & 0xc0 == 0x80) first += 1;
            std.mem.copyForwards(u8, a.buf[0 .. a.len - first], a.buf[first..a.len]);
            a.len -= first;
            a.clipped = true;
            a.view.first = 0;
        }
        @memcpy(a.buf[a.len..][0..s.len], s);
        a.len += s.len;
    }
};

const Item = struct {
    sequence: u64,
    agent: usize,
    state: State,
    snippet: [160]u8 = undefined,
    len: usize = 0,
    fn preview(i: *const Item) Text {
        return i.snippet[0..i.len];
    }
};
const Store = struct {
    agents: [max_agents]Agent = undefined,
    count: usize = 0,
    events: [max_events]Item = undefined,
    next: usize = 0,
    retained: usize = 0,
    accepted: u64 = 0,
    rejected: u64 = 0,
    view: Viewport = .{ .follow = true },
    pending: [max_line]u8 = undefined,
    pending_len: usize = 0,
    overflow: bool = false,

    fn create(alloc: std.mem.Allocator) !*Store {
        const s = try alloc.create(Store);
        s.reset();
        return s;
    }
    fn reset(s: *Store) void {
        // Do not instantiate a megabyte-sized array on the caller's stack.
        s.count = 0;
        s.next = 0;
        s.retained = 0;
        s.accepted = 0;
        s.rejected = 0;
        s.view = .{ .follow = true };
        s.pending_len = 0;
        s.overflow = false;
    }
    fn find(s: *Store, name: Text) ?usize {
        for (s.agents[0..s.count], 0..) |*a, i| if (std.mem.eql(u8, a.title(), name)) return i;
        if (s.count == max_agents) return null;
        const i = s.count;
        s.count += 1;
        const a = &s.agents[i];
        a.* = .{ .name_len = name.len };
        @memcpy(a.name[0..name.len], name);
        return i;
    }
    fn record(s: *Store, bytes: Text) bool {
        if (bytes.len == 0 or bytes.len > max_line or !std.unicode.utf8ValidateSlice(bytes)) return false;
        var buf: [max_line * 4]u8 = undefined;
        var arena = std.heap.FixedBufferAllocator.init(&buf);
        const m = std.json.parseFromSliceLeaky(Message, arena.allocator(), bytes, .{ .ignore_unknown_fields = true }) catch return false;
        const agent = m.agent.value;
        if (agent.len > 96 or std.mem.trim(u8, agent, " \t\n\r").len == 0) return false;
        const name = std.unicode.Utf8View.init(agent) catch return false;
        var it = name.iterator();
        while (it.nextCodepoint()) |cp| if (ui.unicode.continuation(cp) != cp) return false;
        if (m.cost_usd) |amount| if (amount.value < 0 or !std.math.isFinite(amount.value) or amount.value > 1e12) return false;
        const chunk = if (m.text) |text| text.value else "";
        if (chunk.len > max_line or !std.unicode.utf8ValidateSlice(chunk)) return false;
        const i = s.find(agent) orelse return false;
        const a = &s.agents[i];
        if (m.state) |state| a.state = state.value;
        if (m.tokens) |tokens| a.tokens = tokens.value;
        if (m.cost_usd) |amount| a.cost = amount.value;
        a.append(chunk);
        s.accepted +|= 1;
        const item_ptr = &s.events[s.next];
        item_ptr.* = .{ .sequence = s.accepted, .agent = i, .state = a.state };
        const clean = std.mem.trim(u8, chunk, " \r\t\n");
        const summary = if (clean.len != 0) clean else if (m.state != null) "State update" else if (m.cost_usd != null or m.tokens != null) "Usage update" else if (m.text != null) "Whitespace" else "Agent event";
        var n = @min(item_ptr.snippet.len, summary.len);
        while (n < summary.len and summary[n] & 0xc0 == 0x80) n -= 1;
        for (summary[0..n], 0..) |ch, j| item_ptr.snippet[j] = if (std.ascii.isWhitespace(ch)) ' ' else ch;
        item_ptr.len = n;
        s.next = (s.next + 1) % max_events;
        if (s.retained == max_events) s.view.pruned(1) else s.retained += 1;
        return true;
    }
    fn item(s: *const Store, i: usize) *const Item {
        return &s.events[(s.next + max_events - s.retained + i) % max_events];
    }
    fn feed(s: *Store, bytes: Text) void {
        for (bytes) |ch| {
            if (ch == '\n') {
                const record_text = std.mem.trim(u8, s.pending[0..s.pending_len], " \r\t");
                if (s.overflow or (record_text.len > 0 and !s.record(record_text))) s.rejected +|= 1;
                s.overflow = false;
                s.pending_len = 0;
            } else if (s.pending_len < s.pending.len) {
                s.pending[s.pending_len] = ch;
                s.pending_len += 1;
            } else s.overflow = true;
        }
    }
};

const Tail = struct {
    cursor: u64 = 0,
    inode: ?std.fs.File.INode = null,
    anchor: [48]u8 = undefined,
    anchor_len: usize = 0,
    backlog: bool = false,

    /// Reopen to observe rotation. Recheck the end of the consumed prefix
    /// to catch a truncate/rewrite that already grew beyond the old size.
    fn poll(t: *Tail, path: Text, s: *Store) !bool {
        const dir = std.fs.cwd();
        if ((try dir.statFile(path)).kind != .file) return error.ExpectedRegularFile;
        const handle = try dir.openFile(path, .{});
        defer handle.close();
        const info = try handle.stat();
        if (info.kind != .file) return error.ExpectedRegularFile;
        var replaced = info.size < t.cursor or (t.inode != null and t.inode.? != info.inode);
        if (!replaced and t.anchor_len != 0) {
            var old: [48]u8 = undefined;
            const n = try handle.preadAll(old[0..t.anchor_len], t.cursor - t.anchor_len);
            replaced = n != t.anchor_len or !std.mem.eql(u8, old[0..n], t.anchor[0..n]);
        }
        if (replaced) {
            t.* = .{};
            s.reset();
        }
        t.inode = info.inode;
        const amount: usize = @intCast(@min(info.size - t.cursor, budget));
        if (amount == 0) {
            t.backlog = false;
            return replaced;
        }
        var buf: [budget]u8 = undefined;
        const n = try handle.preadAll(buf[0..amount], t.cursor);
        s.feed(buf[0..n]);
        t.cursor += n;
        const keep = @min(t.anchor.len -| n, t.anchor_len);
        std.mem.copyForwards(u8, t.anchor[0..keep], t.anchor[t.anchor_len - keep .. t.anchor_len]);
        t.anchor_len = keep + @min(n, t.anchor.len);
        @memcpy(t.anchor[keep..t.anchor_len], buf[n - (t.anchor_len - keep) .. n]);
        t.backlog = t.cursor < info.size;
        return replaced;
    }
};

fn rawRows(view: ?Canvas, columns: usize, source: Text, first: usize) usize {
    if (columns == 0 or source.len == 0) return 0;
    var x: usize = 0;
    var y: usize = 0;
    var bytes = source;
    while (ui.unicode.next(bytes)) |glyph| {
        const str = bytes[0..glyph.len];
        bytes = bytes[glyph.len..];
        if (str[0] == '\n') {
            y += 1;
            x = 0;
            continue;
        }
        if (str[0] == '\r' and bytes.len > 0 and bytes[0] == '\n') continue;
        const width: usize = if (str[0] == '\t') @min(4 - x % 4, columns) else glyph.width;
        if (x + width > columns) {
            y += 1;
            x = 0;
        }
        if (view) |v| {
            if (y >= first + v.h) break;
            if (y >= first and str[0] != '\t') _ = v.text(x, y - first, str, style(ink, paper));
        }
        x += width;
    }
    return y + 1;
}

const Box = struct {
    x: usize = 0,
    y: usize = 0,
    width: usize = 0,
    height: usize = 0,
    fn from(c: Canvas) Box {
        return .{ .x = c.ox, .y = c.oy, .width = c.w, .height = c.h };
    }
    fn hit(b: Box, m: ui.input.Mouse) ?usize {
        if (m.x < b.x or m.y < b.y or m.x >= b.x + b.width or m.y >= b.y + b.height) return null;
        return m.y - b.y;
    }
};

const Dashboard = struct {
    store: *Store,
    path: ?Text = null,
    tail: Tail = .{},
    replay_pos: usize = 0,
    due: f64 = 0,
    status: ?anyerror = null,
    selected: usize = 0,
    paused: bool = false,
    raw: bool = false,
    history: bool = false,
    agent_area: Box = .{},
    output_area: Box = .{},
    timeline_area: Box = .{},
    first: usize = 0,
    card_size: usize = 1,
    total_rows: usize = 0,
    event_first: usize = 0,
    frame_no: usize = 0,
    repaint: bool = true,
    width: usize = 0,
    height: usize = 0,
    reduce: bool = false,

    fn reset(d: *Dashboard) void {
        d.store.reset();
        d.replay_pos = 0;
        d.due = 0;
        d.tail = .{};
        d.selected = 0;
        d.first = 0;
        d.paused = false;
        d.status = null;
    }
    fn replayLine(d: *Dashboard) void {
        if (d.replay_pos >= demo.len) return;
        const end = std.mem.indexOfScalarPos(u8, demo, d.replay_pos, '\n') orelse demo.len;
        if (!d.store.record(demo[d.replay_pos..end])) d.store.rejected +|= 1;
        d.replay_pos = @min(demo.len, end + 1);
    }
    fn update(d: *Dashboard, seconds: f64) void {
        if (d.paused or seconds < d.due) return;
        if (d.path) |path| {
            d.due = seconds + 0.2;
            const cursor = d.tail.cursor;
            const catchup = d.tail.backlog;
            const rotated = d.tail.poll(path, d.store) catch |err| {
                if (d.status == null or d.status.? != err) d.repaint = true;
                d.status = err;
                d.due = seconds + 0.8;
                return;
            };
            if (rotated or cursor != d.tail.cursor or catchup != d.tail.backlog or d.status != null) d.repaint = true;
            d.status = null;
            if (rotated) {
                d.selected = 0;
                d.first = 0;
            }
        } else {
            d.repaint = true;
            if (d.replay_pos == 0) {
                for (0..5) |_| d.replayLine();
            } else d.replayLine();
            d.due = seconds + 0.75;
        }
    }
    fn pick(d: *Dashboard, i: usize) void {
        if (i >= d.store.count) return;
        d.selected = i;
        d.history = false;
    }
    fn change(d: *Dashboard, back: bool) void {
        const n = d.store.count;
        if (n != 0) d.pick((d.selected + if (back) n - 1 else @as(usize, 1)) % n);
    }
    pub fn animating(d: *Dashboard) bool {
        return !d.paused and (d.path != null or d.replay_pos < demo.len);
    }
    pub fn event(d: *Dashboard, ev: ui.input.Event) ui.app.Action {
        const s = d.store;
        d.repaint = true;
        switch (ev) {
            .key => |k| switch (k.code) {
                .escape => {
                    if (d.history) d.history = false else return .quit;
                },
                .tab => d.change(k.mods.shift),
                .left => d.change(true),
                .right => d.change(false),
                .char => switch (k.cp) {
                    'q', 'Q' => return .quit,
                    ' ' => {
                        d.paused = !d.paused;
                        d.due = 0;
                    },
                    'r', 'R' => d.reset(),
                    't', 'T' => d.history = !d.history,
                    'm', 'M' => {
                        d.raw = !d.raw;
                        d.history = false;
                    },
                    '1'...'9' => d.pick(k.cp - '1'),
                    else => return .ignore,
                },
                else => {},
            },
            .mouse => |m| {
                if (m.kind != .press) return .ignore;
                if (d.agent_area.hit(m)) |line| {
                    if (m.button == .left) d.pick(d.first + line / d.card_size) else if (m.button == .wheel_up or m.button == .wheel_down) d.change(m.button == .wheel_up);
                    return .redraw;
                }
                if (d.timeline_area.hit(m)) |line| {
                    if (m.button == .left) {
                        const i = d.event_first + line;
                        if (i < s.retained) d.pick(s.item(i).agent);
                    } else if (m.button == .wheel_up or m.button == .wheel_down) {
                        _ = s.view.handle(ev, s.retained, d.timeline_area.height);
                    }
                    return .redraw;
                }
                if (d.output_area.hit(m) == null) return .ignore;
            },
            else => return .ignore,
        }
        if (d.history) {
            _ = s.view.handle(ev, s.retained, d.timeline_area.height);
        } else if (s.count != 0) {
            _ = s.agents[d.selected].view.handle(ev, d.total_rows, d.output_area.height);
        }
        return .redraw;
    }
    fn header(d: *Dashboard, c: Canvas) void {
        const s = d.store;
        _ = c.text(0, 0, "///", strong(mint, bg));
        _ = c.text(5, 0, "MOMUS", strong(ink, bg));
        if (c.w >= 76) _ = c.text(12, 0, "/  agent console", style(muted, bg));
        const source: Text = if (d.path == null) "SAMPLE" else "JSONL";
        const mode: Text = if (d.paused) "PAUSED" else if (d.status != null) "RETRY" else if (d.tail.backlog) "SYNC" else if (d.path != null) "LIVE" else if (d.replay_pos < demo.len) "REPLAY" else "END";
        const tone: u32 = if (d.status != null) coral else if (d.paused) amber else mint;
        fmtEnd(row(c, 0), strong(tone, bg), "{s}  •  {s}", .{ source, mode });
        if (c.w >= 76) {
            var done: usize = 0;
            var running: usize = 0;
            for (s.agents[0..s.count]) |*a| {
                if (a.state == .done) done += 1;
                if (a.state == .running) running += 1;
            }
            _ = c.print((c.w - 18) / 2, 0, "{d} active   {d} / {d} done", .{ running, done, s.count }, style(muted, bg));
        }
    }
    fn sidebar(d: *Dashboard, c: Canvas) void {
        const s = d.store;
        const v = w.panel(c, "Agents", .{ .bg = paper, .edge = edge, .accent = ink });
        const cap = v.h - 3;
        const stride: usize = if (cap >= s.count * 4) 4 else if (cap >= s.count * 3) 3 else if (cap >= s.count * 2) 2 else 1;
        d.card_size = stride;
        const visible = @min(s.count, cap / stride);
        d.first = @max(@min(d.first, d.selected, s.count - visible), d.selected + 1 -| visible);
        d.agent_area = Box.from(v.view(.{ .y = 1, .h = visible * stride, .w = v.w }));
        for (0..visible) |idx| {
            const i = idx + d.first;
            const a = &s.agents[i];
            const tint = color(i);
            const focus = d.selected == i;
            const back = if (focus) ui.mix(paper, tint, 0.14) else paper;
            const tile = v.view(.{ .y = idx * stride + 1, .h = stride, .w = v.w });
            tile.fill(.{ .w = v.w, .h = if (stride >= 3) stride - 1 else stride }, ' ', style(ink, back));
            if (focus) tile.fill(.{ .w = 1, .h = if (stride >= 3) stride - 1 else stride }, '▌', style(tint, back));
            _ = tile.print(2, 0, "{d:0>2}", .{i + 1}, style(tint, back));
            w.label(at(tile, 5, 0, v.w - 9), a.title(), .left, if (focus) strong(ink, back) else style(ink, back));
            if (a.state == .running and !d.paused and !d.reduce) w.spinner(at(tile, v.w - 2, 0, 1), d.frame_no, style(tint, back)) else tile.put(v.w - 2, 0, a.state.mark(), style(a.state.tint(), back));
            if (stride >= 2) {
                _ = tile.text(5, 1, @tagName(a.state), style(a.state.tint(), back));
                if (a.tokens) |tokens| {
                    fmtEnd(at(tile, 13, 1, v.w - 14), style(muted, back), "{d} tk", .{tokens});
                } else fmtEnd(at(tile, 13, 1, v.w - 14), style(muted, back), "— tk", .{});
            }
            if (stride >= 4) {
                if (a.cost) |amount| {
                    _ = at(tile, 5, 2, 10).print(0, 0, "${d:.5}", .{amount}, style(muted, back));
                } else _ = tile.text(5, 2, "$—", style(muted, back));
                fmtEnd(at(tile, 15, 2, v.w - 16), style(muted, back), "{d} B", .{a.len});
            }
        }
        _ = v.print(2, v.h - 1, "{d} total", .{s.count}, style(muted, paper));
        fmtEnd(at(v, 11, v.h - 1, v.w - 12), style(muted, paper), "{d} {s}", .{ s.accepted, if (s.accepted == 1) @as(Text, "event") else "events" });
    }
    fn stream(d: *Dashboard, c: Canvas) void {
        const s = d.store;
        const accent = color(d.selected);
        const box = w.panel(c, if (d.raw) "Source" else "Markdown", .{ .bg = paper, .accent = accent, .edge = edge });
        const v = box.view(box.bounds().inset(1, 0));
        if (s.count == 0) {
            w.label(row(v, v.h / 2 - 1), "Waiting for the first complete line", .center, strong(ink, paper));
            w.label(row(v, v.h / 2 + 1), "Append a UTF-8 JSON object followed by LF.", .center, style(muted, paper));
            return;
        }
        const a = &s.agents[d.selected];
        _ = v.print(0, 0, "{d:0>2}", .{d.selected + 1}, style(accent, paper));
        w.label(at(v, 3, 0, v.w - 14), a.title(), .left, strong(ink, paper));
        fmtEnd(row(v, 0), style(a.state.tint(), paper), "{u} {s}", .{ a.state.mark(), @tagName(a.state) });
        const body = v.view(.{ .y = 2, .w = v.w - 1, .h = v.h - 3 });
        d.output_area = Box.from(body);
        const src = a.output();
        d.total_rows = if (d.raw) rawRows(null, body.w, src, 0) else ui.richtext.markdownHeight(body.w, src);
        const range = a.view.visible(d.total_rows, body.h);
        if (src.len == 0) {
            w.label(row(body, body.h / 2), "No output yet", .center, style(muted, paper));
        } else if (d.raw) {
            _ = rawRows(body, body.w, src, range.start);
        } else {
            _ = ui.richtext.markdownAt(body, src, range.start, .{ .bg = paper, .fg = ink, .accent = accent, .code_bg = surface });
        }
        w.scrollbar(v.view(.{ .x = v.w - 1, .y = 2, .w = 1, .h = body.h }), d.total_rows, range.start, .{ .accent = accent, .edge = edge, .bg = paper });
        const foot = at(v, 0, v.h - 1, v.w - 17);
        var x: usize = 0;
        if (a.clipped) x += foot.text(0, 0, "trimmed  ", style(amber, paper));
        if (v.w >= 40) {
            if (a.tokens) |tokens| {
                x += foot.print(x, 0, "{d} tokens   ", .{tokens}, style(muted, paper));
            } else x += foot.text(x, 0, "— tokens   ", style(muted, paper));
            if (a.cost) |cost| {
                _ = foot.print(x, 0, "${d:.5}", .{cost}, style(muted, paper));
            } else _ = foot.text(x, 0, "$—", style(muted, paper));
        }
        fmtEnd(row(v, v.h - 1), style(if (a.view.follow) accent else amber, paper), "{s}  {d}/{d}", .{ if (a.view.follow) @as(Text, "TAIL") else "READ", range.end, d.total_rows });
    }
    fn timeline(d: *Dashboard, c: Canvas) void {
        const s = d.store;
        const box = w.panel(c, "Activity", .{ .bg = paper, .edge = edge, .accent = ink });
        const v = box.view(box.bounds().inset(1, 0));
        const live = s.view.follow;
        const right_edge = c.w - 2;
        const tail = if (live) @as(Text, "FOLLOW") else "SCROLL";
        fmtEnd(at(c, 15, 0, right_edge - 15), style(if (live) mint else amber, paper), " {s} · {d} {s} ", .{ tail, s.accepted, if (s.accepted == 1) @as(Text, "event") else "events" });
        d.timeline_area = Box.from(v);
        const range = s.view.visible(s.retained, v.h);
        d.event_first = range.start;
        const name_len: usize = if (v.w >= 70) 17 else 10;
        for (range.start..range.end, 0..) |idx, y| {
            const e = s.item(idx);
            const active = e.agent == d.selected;
            const back: u32 = if (active) surface else paper;
            const r = row(v, y);
            r.clear(style(ink, back));
            _ = r.print(0, 0, "{d:0>4}", .{e.sequence % 10000}, style(muted, back));
            r.put(6, 0, e.state.mark(), style(e.state.tint(), back));
            w.label(at(r, 9, 0, name_len), s.agents[e.agent].title(), .left, style(color(e.agent), back));
            const x = 10 + name_len;
            const start = if (v.w >= 70) x + 10 else x;
            if (v.w >= 70) _ = r.text(x, 0, @tagName(e.state), style(e.state.tint(), back));
            w.label(at(r, start, 0, r.w - start - 2), e.preview(), .left, style(if (active) ink else muted, back));
        }
        w.scrollbar(v, s.retained, range.start, .{ .bg = paper, .edge = edge, .accent = blue });
    }
    fn footer(d: *Dashboard, c: Canvas) void {
        const s = d.store;
        if (d.status) |err| {
            _ = c.print(0, 0, "File  {s}    Retrying…   q quit", .{@errorName(err)}, style(coral, bg));
            return;
        }
        if (s.rejected != 0 or s.pending_len != 0) {
            _ = c.print(0, 0, "{d} skipped   {d} B pending    q quit", .{ s.rejected, s.pending_len }, style(amber, bg));
            return;
        }
        const help: Text = if (c.w >= 98) "tab agent    ↑↓ scroll    end follow    t timeline    m source    space pause    r reload    q quit" else if (c.w >= 64) "tab agent   ↑↓ scroll   t events   m source   space hold   q quit" else "tab agent   t events   m source   q quit";
        w.label(c, help, .center, style(muted, bg));
    }
    fn render(d: *Dashboard, screen: Canvas) void {
        screen.clear(style(ink, bg));
        d.agent_area = .{};
        d.output_area = .{};
        d.timeline_area = .{};
        if (screen.w < 44 or screen.h < 14) {
            _ = screen.text(1, 0, "MOMUS", strong(mint, bg));
            _ = screen.text(1, 2, "Resize to 44 × 14  ·  q quit", style(muted, bg));
            return;
        }
        const c = ui.layout.center(screen, @min(156, screen.w - 2), @min(50, screen.h - (if (screen.h >= 23) @as(usize, 2) else 0)));
        d.selected = @min(d.selected, d.store.count -| 1);
        d.header(row(c, 0));
        const gap: usize = if (c.h >= 21) 1 else 0;
        const v = c.view(.{ .y = 1 + gap, .w = c.w, .h = c.h - 2 - 2 * gap });
        if (d.history) {
            d.timeline(v);
        } else {
            const activity_h = if (v.h >= 18) @min(10, v.h / 4) else 0;
            const body = v.view(.{ .w = v.w, .h = v.h - activity_h });
            if (body.w >= 75) {
                const side_w = @min(33, @max(28, body.w / 4));
                d.sidebar(body.view(.{ .w = side_w, .h = body.h }));
                d.stream(body.view(.{ .x = side_w + 1, .w = body.w - side_w - 1, .h = body.h }));
            } else d.stream(body);
            if (activity_h != 0) d.timeline(v.view(.{ .y = body.h, .w = v.w, .h = activity_h }));
        }
        d.footer(row(c, c.h - 1));
    }
    pub fn draw(d: *Dashboard, screen: Canvas, frame: ui.app.Frame) void {
        if (frame.focused) d.update(frame.seconds);
        d.frame_no +%= 1;
        if (!d.repaint and screen.w == d.width and screen.h == d.height) {
            // Update only the visible spinners while following a quiet log.
            if (d.agent_area.height != 0 and !d.paused and !d.reduce and frame.focused) {
                const area = d.agent_area;
                const sidebar_view = screen.view(.{ .x = area.x, .y = area.y, .w = area.width, .h = area.height });
                for (0..area.height / d.card_size) |i| {
                    const idx = d.first + i;
                    if (d.store.agents[idx].state != .running) continue;
                    const tile = at(sidebar_view, area.width - 2, i * d.card_size, 1);
                    w.spinner(tile, d.frame_no, tile.get(0, 0).style);
                }
            }
            return;
        }
        d.repaint = false;
        d.width = screen.w;
        d.height = screen.h;
        d.render(screen);
    }
};

fn snapshot(d: *Dashboard) !void {
    const s = d.store;
    if (d.path) |path| {
        // Keep snapshots finite even if another process is continuously appending.
        for (0..64) |_| {
            _ = try d.tail.poll(path, s);
            if (!d.tail.backlog) break;
        }
    } else while (d.replay_pos < demo.len) d.replayLine();
    const out = std.io.getStdOut().writer();
    try out.print("source={s}\nagents={d}\nevents={d}\nskipped={d}\npending={d}\nbacklog={}\n", .{ if (d.path == null) @as(Text, "sample") else "jsonl", s.count, s.accepted, s.rejected, s.pending_len, d.tail.backlog });
    for (s.agents[0..s.count], 0..) |*a, i| {
        try out.print("agent[{d}] state={s} retained_bytes={d} clipped={}", .{ i + 1, @tagName(a.state), a.len, a.clipped });
        if (a.tokens) |n| try out.print(" tokens={d}", .{n});
        if (a.cost) |cost| try out.print(" cost_usd={d:.6}", .{cost});
        try out.writeByte('\n');
    }
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(alloc);
    defer args.deinit();
    _ = args.skip();
    const s = try Store.create(alloc);
    defer alloc.destroy(s);
    var d = Dashboard{ .store = s, .reduce = ui.app.Capabilities.detect().reduced_motion };
    var once = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--once")) {
            once = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--help")) return std.io.getStdOut().writeAll("momus [--once] [path.jsonl]\nNo path plays the embedded sample. Supply a local, regular UTF-8 JSONL file to follow.\nTab agent  ↑↓ scroll  End follow  T activity  M source  Space pause  R reload  Q quit\n");
        if (d.path != null or std.mem.startsWith(u8, arg, "-")) return error.InvalidArgument;
        d.path = arg;
    }
    if (once or !std.io.getStdIn().isTty() or !std.io.getStdOut().isTty()) return snapshot(&d);
    try ui.run(alloc, &d, .{ .fps = 5, .terminal = .{ .standalone = true, .mouse = true, .focus = true }, .reduced_motion = false });
}

test "feed preserves split UTF-8, newlines, cumulative counters and rejection recovery" {
    const a = std.testing.allocator;
    const s = try Store.create(a);
    defer a.destroy(s);
    const msg = "{\"agent\":\"Builder\",\"state\":\"running\",\"text\":\"大阪\\n\",\"tokens\":5,\"cost_usd\":0.05}";
    for (msg) |b| s.feed(&.{b});
    try std.testing.expectEqual(0, s.accepted);
    s.feed("\r\n{\"agent\":\"Builder\",\"text\":\"one\",\"tokens\":9}\n{\"agent\":\"Builder\",\"text\":\" two\\n\",\"state\":\"done\"}\n");
    s.feed("{broken}\n{\"agent\":\"A\",\"cost_usd\":-1}\n{\"agent\":\"\\u001b\"}\n");
    s.feed("x" ** (max_line + 1));
    s.feed("\n{\"agent\":\"Else\"}\n");
    try std.testing.expectEqual(4, s.rejected);
    try std.testing.expectEqual(4, s.accepted);
    try std.testing.expectEqual(2, s.count);
    try std.testing.expectEqualStrings("大阪\none two\n", s.agents[0].output());
    try std.testing.expect(s.agents[0].state == .done and s.agents[0].tokens.? == 9 and s.agents[0].cost.? == 0.05);
    try std.testing.expect(s.agents[1].tokens == null and s.agents[1].cost == null);
}
test "ring retention, UTF-8 output compaction, agent capacity" {
    const a = std.testing.allocator;
    const s = try Store.create(a);
    defer a.destroy(s);
    for (0..max_events + 1) |_| s.feed("{\"agent\":\"Review\",\"text\":\"a\"}\n");
    try std.testing.expectEqual(2, s.item(0).sequence);
    try std.testing.expectEqual(max_events + 1, s.item(max_events - 1).sequence);
    for (0..3) |_| s.agents[0].append("あ" ** 10000);
    try std.testing.expect(s.agents[0].clipped and std.unicode.utf8ValidateSlice(s.agents[0].output()));
    for (1..max_agents + 1) |i| {
        var buf: [96]u8 = undefined;
        s.feed(try std.fmt.bufPrint(&buf, "{{\"agent\":\"Agent {d}\"}}\n", .{i}));
    }
    try std.testing.expectEqual(1, s.rejected);
}
test "sample replay, viewport scrolling, click and narrow layouts" {
    const a = std.testing.allocator;
    const s = try Store.create(a);
    defer a.destroy(s);
    var d = Dashboard{ .store = s };
    var grid = try ui.Grid.init(a, 160, 50);
    defer grid.deinit();
    d.render(grid.canvas());
    while (d.replay_pos < demo.len) d.replayLine();
    try std.testing.expect(s.accepted >= 16 and s.count == 4 and s.rejected == 0);
    for (0..3) |mode| {
        d.raw = mode == 1;
        d.history = mode == 2;
        for (0..160) |i| d.render(grid.canvas().view(.{ .w = i, .h = i % 50 }));
    }
    d.history = false;
    d.render(grid.canvas());
    _ = d.event(.{ .mouse = .{ .button = .left, .kind = .press, .x = d.agent_area.x, .y = d.agent_area.y + d.card_size } });
    try std.testing.expectEqual(1, d.selected);
    _ = d.event(.{ .key = .{ .code = .home } });
    try std.testing.expect(!s.agents[1].view.follow);
    _ = d.event(.{ .key = .{ .code = .end } });
    try std.testing.expect(s.agents[1].view.follow);
    d.reset();
    try std.testing.expect(s.accepted == 0 and d.replay_pos == 0);
}
test "real regular file tail handles growth, partial lines, truncate and replacement" {
    const a = std.testing.allocator;
    const s = try Store.create(a);
    defer a.destroy(s);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "stream", .data = "{\"agent\":\"A\"}\n{\"agent\":" });
    const path = try tmp.dir.realpathAlloc(a, "stream");
    defer a.free(path);
    var t = Tail{};
    try std.testing.expect(!try t.poll(path, s));
    try std.testing.expectEqual(1, s.accepted);
    {
        const handle = try tmp.dir.openFile("stream", .{ .mode = .write_only });
        defer handle.close();
        try handle.seekFromEnd(0);
        try handle.writeAll("\"B\"}\n");
    }
    try std.testing.expect(!try t.poll(path, s));
    try std.testing.expectEqual(2, s.accepted);
    try tmp.dir.writeFile(.{ .sub_path = "stream", .data = "{\"agent\":\"C\"}\n" });
    try std.testing.expect(try t.poll(path, s));
    try std.testing.expectEqualStrings("C", s.agents[0].title());
    try tmp.dir.writeFile(.{ .sub_path = "stream", .data = "{\"agent\":\"D\"}\n" });
    try std.testing.expect(try t.poll(path, s));
    try std.testing.expectEqualStrings("D", s.agents[0].title());
}

test "wrong JSON types do not change the running agent" {
    const a = std.testing.allocator;
    const s = try Store.create(a);
    defer a.destroy(s);
    s.feed(
        \\{"agent":"A","state":"running","tokens":55,"extra":{"items":[1,2]}}
        \\{"agent":"A","state":0}
        \\{"agent":"A","text":[255]}
        \\{"agent":"A","tokens":"42"}
        \\{"agent":"A","tokens":2.1}
        \\{"agent":"A","cost_usd":1e99}
        \\{"agent":"A","state":"2"}
        \\
    );
    try std.testing.expectEqual(1, s.accepted);
    try std.testing.expectEqual(6, s.rejected);
    try std.testing.expect(s.agents[0].state == .running and s.agents[0].tokens.? == 55);
}

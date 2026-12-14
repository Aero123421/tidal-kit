//! Input and asynchronous selection for the log browser. Coordinates always
//! refer to the last painted layout, even if input arrives in a batch.
const std = @import("std");
const ui = @import("tidal");
const data = @import("log_source.zig");
const paint = @import("log_paint.zig");
const View = @This();
const Hits = @import("log_search.zig");
const Event = ui.input.Event;
const Action = ui.app.Action;

pub const Focus = enum { files, lines, divider };
pub const Level = enum { errors, warnings };
pub const Storage = struct {
    files: ui.Picker.Storage(data.limit, 256) = .{},
    query: [Hits.capacity * 2]u8 = undefined,
};

picker: ui.Picker,
reader: ?*data.Reader,
reports: [data.limit]?data.Report = @splat(null),
bookmarks: [data.limit]?usize = @splat(null),
loaded: usize = 0,
choice: ?usize = null,
selected: ?usize = null,
generation: u64 = 0,
pending: bool = false,
document: ?*data.Document = null,
field: ui.Field,
finding: bool = false,
query: Hits.Term = .{},
search_id: u64 = 0,
searching: bool = false,
search_error: ?anyerror = null,
hits: ?Hits = null,
reveal_match: bool = false,
text_width: usize = 0,
list: ui.VirtualList = .{},
level: Level = .errors,
scroll: usize = 0,
center: bool = false,
focus: Focus = .files,
help: bool = false,
help_top: usize = 0,
before_divider: Focus = .files,
split: ui.Split = .{},
plot: ui.charts.Plot = .{},
files_area: ui.Rect = .{},
detail_area: ui.Rect = .{},
file_version: ?u64 = null,
has_divider: bool = false,
mono: bool = false,
ansi: bool = false,

pub fn init(storage: *Storage, source: data.Source, reader: ?*data.Reader) !View {
    var view = View{ .picker = try storage.files.init(source.names), .field = ui.Field.init(&storage.query), .reader = reader };
    view.request();
    return view;
}

pub fn deinit(self: *View) void {
    self.clearSearch();
    if (self.document) |doc| doc.release();
    self.document = null;
}

fn request(self: *View) void {
    if (self.selected) |old| {
        if (self.list.selected()) |i| self.bookmarks[old] = i;
    }
    self.deinit();
    self.list = .{};
    self.scroll = 0;
    self.plot = .{};
    self.file_version = null;
    self.selected = self.picker.selected();
    self.generation +%= 1;
    self.pending = self.selected != null;
    const index = self.selected orelse return;
    if (self.reader) |reader| reader.request(.{ .index = index, .generation = self.generation });
}

pub fn receive(self: *View, msg: data.Message) void {
    if (msg.result) |result| {
        if (msg.generation != self.generation or msg.index != self.selected or
            !self.searching or self.search_id != result.id)
            return data.Message.dispose({}, msg);
        self.searching = false;
        self.search_error = result.failure;
        self.hits = result.hits;
        if (self.hits) |*hits| {
            const row = self.list.selected() orelse return;
            const marks_ = &hits.marks;
            if (marks_.select(marks_.rank(row)) orelse marks_.select(0)) |i| self.gotoMatch(i);
        }
        return;
    }
    if (self.reports[msg.index] == null) self.loaded += 1;
    self.reports[msg.index] = msg.report;
    if (msg.generation != self.generation or msg.index != self.selected or !self.pending) {
        data.Message.dispose({}, msg);
        return;
    }
    self.pending = false;
    self.document = msg.document;
    const doc = self.document orelse return;
    self.level = if (doc.errors.count() == 0 and doc.warnings.count() != 0) .warnings else .errors;
    self.list = ui.VirtualList.init(doc.lines.len);
    self.goto(self.bookmarks[msg.index] orelse self.marks().select(0) orelse 0);
}

pub fn onWake(self: *View) Action {
    const reader = self.reader orelse return .ignore;
    var batch: [1]data.Message = undefined;
    const result = reader.job.drain(&batch);
    if (result.count == 0) return .ignore;
    self.receive(batch[0]);
    return .redraw;
}

pub fn marks(self: *const View) *const ui.data.Marks {
    const doc = self.document.?;
    return if (self.level == .errors) &doc.errors else &doc.warnings;
}

fn goto(self: *View, i: usize) void {
    _ = self.list.select(i);
    self.center = true;
    self.scroll = 0;
    self.reveal_match = false;
}

fn jump(self: *View, backwards: bool) void {
    if (self.document == null) return;
    self.jumpIn(self.marks(), backwards, false);
}

fn jumpIn(self: *View, hits: *const ui.data.Marks, backwards: bool, found: bool) void {
    const i = self.list.selected() orelse return;
    if (hits.count() == 0) return;
    const ordinal = if (backwards)
        (hits.rank(i) + hits.count() - 1) % hits.count()
    else
        hits.rank(i + 1) % hits.count();
    const next = hits.select(ordinal).?;
    if (found) self.gotoMatch(next) else self.goto(next);
}

fn clearSearch(self: *View) void {
    self.search_id +%= 1;
    self.searching = false;
    self.search_error = null;
    self.finding = false;
    self.reveal_match = false;
    self.query.len = 0;
    if (self.hits) |*hits| hits.deinit();
    self.hits = null;
}

fn openFind(self: *View) void {
    if (self.document == null) return;
    self.focus = .lines;
    self.finding = true;
    if (!self.field.set(self.query.value())) unreachable;
    self.field.editor.moveTo(0, true);
}

fn searchEvent(self: *View, ev: Event) Action {
    switch (self.field.handle(ev)) {
        .ignored => return .ignore,
        .cancelled => self.finding = false,
        .submitted => {
            self.clearSearch();
            const term = self.field.value();
            if (term.len == 0) return .redraw;
            self.searching = true;
            self.query = Hits.Term.init(term);
            const req = data.Request{
                .index = self.selected.?,
                .generation = self.generation,
                .search = .{ .doc = self.document.?, .term = self.query, .id = self.search_id },
            };
            if (self.reader) |reader| {
                reader.request(req);
            } else {
                // In a headless test the host supplies documents directly.
                const lines = &self.document.?.lines;
                var queue = ui.stream.Latest(u8){};
                var result = data.Result{ .id = self.search_id };
                result.hits = Hits.scan(lines.allocator, lines, term, &queue) catch |err| blk: {
                    result.failure = err;
                    break :blk null;
                };
                self.receive(.{ .index = req.index, .generation = req.generation, .result = result });
            }
        },
        else => {},
    }
    return .redraw;
}

fn gotoMatch(self: *View, row: usize) void {
    self.goto(row);
    self.reveal_match = true;
}

/// Reveal the beginning of a match even if the user changes pane size.
pub fn fitSearch(self: *View, width: usize) void {
    if (width == 0) return;
    defer self.text_width = width;
    if (!self.reveal_match and self.text_width == width) return;
    const hits = if (self.hits) |*hits| hits else return;
    const i = self.list.selected() orelse return;
    const line = self.document.?.lines.line(i).?;
    const hit = hits.range(i, line) orelse return;
    self.reveal_match = false;
    // A resize must give the same context as finding this row at the
    // new width. Leave the start visible whenever the match fits there.
    const margin = @min(8, (width -| (hit.end - hit.start)) / 2);
    const offset = if (hit.end <= width) 0 else hit.start -| margin;
    self.scroll = if (offset == 0) 0 else ui.ansi.widthAtMost(line, 4, offset + width) -| width;
}

fn navigated(self: *View) void {
    self.center = false;
    self.reveal_match = false;
    self.scroll = 0;
}

fn toggleLevel(self: *View) void {
    self.level = if (self.level == .errors) .warnings else .errors;
    if (self.document != null) {
        const hits = self.marks();
        const current = self.list.selected() orelse return;
        if (!hits.has(current)) self.jump(false);
    }
}

fn visitColumn(self: *View, r: ui.charts.Range, y: usize) void {
    const doc = self.document.?;
    self.level = if (y < self.plot.axis) .errors else if (y > self.plot.axis) .warnings else self.level;
    const hit = self.marks();
    if (hit.select(hit.rank(r.first))) |i| {
        if (i < r.end) return self.goto(i);
    }
    const other = if (self.level == .errors) &doc.warnings else &doc.errors;
    if (other.select(other.rank(r.first))) |i| {
        if (i < r.end) {
            self.level = if (self.level == .errors) .warnings else .errors;
            return self.goto(i);
        }
    }
    self.goto(r.first);
}

fn in(r: ui.Rect, m: ui.input.Mouse) bool {
    return m.x >= r.x and m.y >= r.y and m.x - r.x < r.w and m.y - r.y < r.h;
}

fn fileEvent(self: *View, ev: Event) Action {
    switch (self.picker.handle(ev)) {
        .cancelled => return .quit,
        .chosen => |i| {
            if (self.pending or self.selected != i or self.reports[i] == null) return .ignore;
            self.choice = i;
            return .quit;
        },
        .changed => if (self.picker.selected() != self.selected) {
            self.request();
        },
        .rejected => {},
        .ignored => return .ignore,
    }
    return .redraw;
}

pub fn event(self: *View, ev: Event) Action {
    // A key can open help or Find before the pointer is released. Roll
    // back the preview now so a release under an overlay cannot strand it.
    const dragging = self.split.dragging();
    if (dragging and ev == .key and ev.key.code != .escape) {
        self.split.cancel();
        // Only the focused divider gets Enter (reset), never the file.
        if (ev.key.code == .enter and self.focus != .divider) return .redraw;
    }
    const action = self.route(ev);
    return if (dragging and !self.split.dragging() and action == .ignore) .redraw else action;
}

fn route(self: *View, ev: Event) Action {
    if (self.finding) return self.searchEvent(ev);
    if (self.help) {
        if (ev == .key or (ev == .mouse and ev.mouse.kind == .press)) {
            if (ev == .key and ev.key.code == .down or ev == .mouse and ev.mouse.button == .wheel_down) {
                self.help_top +|= 1;
            } else if (ev == .key and ev.key.code == .up or ev == .mouse and ev.mouse.button == .wheel_up) {
                self.help_top -|= 1;
            } else {
                self.help = false;
                self.help_top = 0;
            }
            return .redraw;
        }
        return .ignore;
    }
    if (self.split.handle(ev, self.focus == .divider)) return .redraw;
    if (ev == .key and ev.key.isCtrl('u') and self.selected == null) {
        self.focus = .files;
        return self.fileEvent(ev);
    }
    if (ev == .key and ev.key.isCtrl('f')) {
        self.openFind();
        return .redraw;
    }
    if (ev == .mouse) {
        const m = ev.mouse;
        // Finish a drag in the file filter even outside the file pane.
        if (m.kind != .press) return if (self.focus == .files) self.fileEvent(ev) else .ignore;
        if (in(self.files_area, m)) {
            self.focus = .files;
            _ = self.fileEvent(ev);
            return .redraw;
        }
        if (!in(self.detail_area, m)) return .ignore;
        self.focus = .lines;
        if (self.file_version == self.generation and self.document != null) {
            if (m.button == .left) {
                if (self.plot.at(m.x, m.y)) |r| self.visitColumn(r, m.y);
            }
            if (self.list.handle(ev)) self.navigated();
        }
        return .redraw;
    }
    if (ev == .key and !ev.key.mods.ctrl and !ev.key.mods.alt) {
        const k = ev.key;
        switch (k.code) {
            .escape => if (self.focus == .divider) {
                self.focus = self.before_divider;
            } else if (self.query.len > 0) {
                self.clearSearch();
                self.scroll = 0;
            } else return .quit,
            .tab => self.focus = if (self.focus == .files) .lines else .files,
            .f1 => self.help = true,
            .f2, .f3 => if (self.document != null) {
                self.focus = .lines;
                if (k.code == .f2) self.toggleLevel() else self.jump(k.mods.shift);
            },
            .f4 => if (self.has_divider) {
                if (self.focus == .divider) {
                    self.focus = self.before_divider;
                } else {
                    self.before_divider = self.focus;
                    self.focus = .divider;
                }
            },
            .f5 => self.request(),
            .enter => return self.fileEvent(ev),
            else => {
                if (self.focus == .files) return self.fileEvent(ev);
                if (self.focus == .divider) return .ignore;
                if (self.list.handle(ev)) {
                    self.navigated();
                    return .redraw;
                }
                const doc = self.document orelse return .ignore;
                switch (k.code) {
                    .left => self.scroll -|= 8,
                    .right => {
                        const line = doc.lines.line(self.list.selected() orelse return .ignore).?;
                        const w = @max(1, self.text_width);
                        self.scroll = ui.ansi.widthAtMost(line, 4, self.scroll + w + 8) -| w;
                    },
                    .char => switch (k.cp) {
                        '0' => self.scroll = 0,
                        '/' => self.openFind(),
                        'n', 'N' => if (self.hits) |*hits| self.jumpIn(&hits.marks, k.cp == 'N' or k.mods.shift, true),
                        ']' => self.jump(false),
                        '[' => self.jump(true),
                        'w', 'e' => if ((k.cp == 'w') == (self.level == .errors)) {
                            self.toggleLevel();
                        },
                        '?' => self.help = true,
                        else => return .ignore,
                    },
                    else => return .ignore,
                }
            },
        }
        return .redraw;
    }
    if (self.focus == .files) return self.fileEvent(ev);
    return .ignore;
}

pub fn draw(self: *View, c: ui.Canvas, frame: ui.app.Frame) void {
    self.mono = frame.mode == .mono;
    paint.screen(self, c);
}

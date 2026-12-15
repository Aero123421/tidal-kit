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
pub const Command = enum {
    tab,
    find,
    clear_filter,
    next,
    previous,
    edit,
    help,
    resize,
    reload,
    enter,
    escape,

    // Share the actual input handlers, including modal Enter and Esc semantics.
    fn key(cmd: Command) ui.input.Key {
        return switch (cmd) {
            .tab => .{ .code = .tab },
            .find, .clear_filter => .{ .code = .char, .cp = if (cmd == .find) 'f' else 'u', .mods = .{ .ctrl = true } },
            .next, .previous, .edit => .{ .code = .char, .cp = switch (cmd) {
                .next => 'n',
                .previous => 'N',
                else => '/',
            } },
            .help => .{ .code = .f1 },
            .resize => .{ .code = .f4 },
            .reload => .{ .code = .f5 },
            .enter => .{ .code = .enter },
            .escape => .{ .code = .escape },
        };
    }
};
pub const Footer = ui.hints.Controller(Command);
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
pick: ?struct { ready: ?usize = null, accepted: ?usize = null } = null,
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
other_position: u16 = 0,
footer: Footer = .{},
active: bool = true,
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
    self.releaseDocument();
    self.query.len = 0;
}

// A term belongs to the session. A search result belongs to one document.
fn releaseDocument(self: *View) void {
    self.discardResults();
    if (self.document) |doc| doc.release();
    self.document = null;
}

fn request(self: *View) void {
    self.footer.invalidate();
    if (self.pick) |*p| p.ready = null;
    if (self.selected) |old| {
        if (self.list.selected()) |i| self.bookmarks[old] = i;
    }
    self.releaseDocument();
    self.list = .{};
    self.scroll = 0;
    self.plot = .{};
    self.file_version = null;
    self.selected = self.picker.selected();
    self.generation +%= 1;
    self.pending = self.selected != null;
    self.searching = self.pending and self.query.len > 0;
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
    if (self.document) |doc| {
        self.level = if (doc.errors.count() == 0 and doc.warnings.count() != 0) .warnings else .errors;
        self.list = ui.VirtualList.init(doc.lines.len);
        self.goto(self.bookmarks[msg.index] orelse self.marks().select(0) orelse 0);
    }
    if (self.searching) self.startSearch();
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
    self.discardResults();
    self.query.len = 0;
}

fn discardResults(self: *View) void {
    self.search_id +%= 1;
    self.searching = false;
    self.search_error = null;
    self.finding = false;
    self.reveal_match = false;
    if (self.hits) |*hits| hits.deinit();
    self.hits = null;
}

fn openFind(self: *View) void {
    if (!self.pending and self.document == null) return;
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
            if (term.len == 0) {
                self.scroll = 0;
                return .redraw;
            }
            self.searching = true;
            self.query = Hits.Term.init(term);
            if (!self.pending) self.startSearch();
        },
        else => {},
    }
    return .redraw;
}

/// Find may be submitted while a read is pending or carried across a
/// file change. Wait for this generation's document before queuing work.
/// Escape can clear the saved term at any point in that sequence.
fn startSearch(self: *View) void {
    const doc = self.document orelse {
        self.searching = false;
        self.search_error = self.reports[self.selected.?].?.failure orelse error.Unreadable;
        return;
    };
    const req = data.Request{
        .index = self.selected.?,
        .generation = self.generation,
        .search = .{ .doc = doc, .term = self.query, .id = self.search_id },
    };
    if (self.reader) |reader| {
        reader.request(req);
    } else {
        // In a headless test the host supplies documents directly.
        const lines = &doc.lines;
        var queue = ui.stream.Latest(u8){};
        var result = data.Result{ .id = self.search_id };
        result.hits = Hits.scan(lines.allocator, lines, self.query.value(), &queue) catch |err| blk: {
            result.failure = err;
            break :blk null;
        };
        self.receive(.{ .index = req.index, .generation = req.generation, .result = result });
    }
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
    if (self.hits == null and self.scroll == 0) return;
    const i = self.list.selected() orelse return;
    const doc = self.document.?;
    const line = doc.line(i).?;
    const match = if (self.hits) |*hits| hits.range(i, line.bytes) else null;
    const hit = match orelse {
        if (self.scroll != 0) self.scroll = line.widthAtMost(self.scroll + width) -| width;
        return;
    };
    self.reveal_match = false;
    // A resize must give the same context as finding this row at the
    // new width. Leave the start visible whenever the match fits there.
    const margin = @min(8, (width -| (hit.end - hit.start)) / 2);
    const offset = if (hit.end <= width) 0 else hit.start -| margin;
    self.scroll = if (offset == 0) 0 else line.widthAtMost(offset + width) -| width;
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
    const revision = self.picker.editor.revision;
    switch (self.picker.handle(ev)) {
        .cancelled => return .quit,
        .chosen => |i| {
            if (self.selected != i) return .ignore;
            if (self.pick != null and self.focus == .files) {
                // Open Lines even if the selected file is still loading.
                self.focus = .lines;
                return .redraw;
            }
            if (self.pending or self.reports[i] == null) return .ignore;
            if (self.pick) |*p| {
                const row = p.ready orelse return .ignore;
                if (self.focus != .lines or row != self.list.selected()) return .redraw;
                p.accepted = row;
            }
            self.choice = i;
            return .quit;
        },
        .changed => {
            // Picker resets to the first match on edits. Keep the open
            // document and its search if the file is still in the list.
            const filtered = revision != self.picker.editor.revision or (ev == .key and ev.key.isCtrl('u'));
            if (filtered) {
                if (self.selected) |i| {
                    const matches = self.picker.matches[0..self.picker.count];
                    if (std.mem.indexOfScalar(usize, matches, i)) |row| self.picker.selection.index = row;
                }
            }
            if (self.picker.selected() != self.selected) self.request();
        },
        .rejected => {},
        .ignored => return .ignore,
    }
    return .redraw;
}

pub fn event(self: *View, raw: Event) Action {
    const hint = self.footer.handle(raw);
    if (raw == .focus) {
        if (self.pick) |*p| p.ready = null;
        self.active = raw.focus;
        if (!self.active) {
            self.footer.invalidate();
            self.split.cancel();
            _ = self.picker.handle(raw);
            _ = self.field.handle(raw);
        }
        return .redraw;
    }
    if (!self.active) return .ignore;
    const ev: Event = if (hint.activated) |cmd|
        .{ .key = cmd.key() }
    else if (hint.consumed)
        return .redraw
    else
        raw;

    // A key can open help or Find before the pointer is released. Roll
    // back the preview now so a release under an overlay cannot strand it.
    const dragging = self.split.dragging();
    if (dragging and ev == .key and ev.key.code != .escape) {
        self.split.cancel();
        // Only the focused divider gets Enter (reset), never the file.
        if (ev.key.code == .enter and self.focus != .divider) return .redraw;
    }
    const action = self.route(ev);
    // Discard old click targets immediately on a change of mode, even if
    // several input events arrive between paints.
    if (action == .redraw and (ev == .key or ev == .paste_end or (ev == .mouse and ev.mouse.kind == .press))) {
        self.footer.invalidate();
        if (self.pick) |*p| p.ready = null;
    }
    if (action == .ignore and (hint.redraw or (dragging and !self.split.dragging()))) return .redraw;
    return action;
}

fn route(self: *View, ev: Event) Action {
    if (self.finding) return self.searchEvent(ev);
    if (self.help) {
        if (ev == .key or (ev == .mouse and ev.mouse.kind == .press)) {
            if (ev == .key and ev.key.code == .down or ev == .mouse and ev.mouse.button == .wheel_down) {
                self.help_top +|= 1;
            } else if (ev == .key and ev.key.code == .up or ev == .mouse and ev.mouse.button == .wheel_up) {
                self.help_top -|= 1;
            } else if (ev == .key) {
                self.help = false;
                self.help_top = 0;
            }
            return .redraw;
        }
        return .ignore;
    }
    if (self.has_divider and self.split.handle(ev, self.focus == .divider)) return .redraw;
    if (ev == .key and ev.key.isCtrl('u') and (self.selected == null or self.picker.rejected)) {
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
        if (m.button != .left and m.button != .wheel_down and m.button != .wheel_up) return .ignore;
        if (in(self.files_area, m)) {
            if (m.button == .left) self.focus = .files;
            _ = self.fileEvent(ev);
            return .redraw;
        }
        if (!in(self.detail_area, m)) return .ignore;
        if (m.button == .left) self.focus = .lines;
        if (self.file_version == self.generation and self.document != null) {
            if (m.button == .left) {
                if (self.plot.at(m.x, m.y)) |r| self.visitColumn(r, m.y);
            }
            // The chart and scrollbar belong to the same document.
            var pointer = m;
            if (m.button != .left) {
                pointer.x = self.list.area.x;
                pointer.y = self.list.area.y;
            }
            if (self.list.handle(.{ .mouse = pointer })) self.navigated();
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
                if (k.cp == '/') {
                    self.openFind();
                    return .redraw;
                }
                const doc = self.document orelse return .ignore;
                switch (k.code) {
                    .left => self.scroll -|= 8,
                    .right => {
                        const row = self.list.selected() orelse return .ignore;
                        const line = doc.line(row).?;
                        const w = @max(1, self.text_width);
                        self.scroll = line.widthAtMost(self.scroll + w + 8) -| w;
                    },
                    .char => switch (k.cp) {
                        '0' => self.scroll = 0,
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
    self.active = frame.focused;
    self.mono = frame.mode == .mono;
    paint.screen(self, c);
}

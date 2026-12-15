//! Interactive state. Git runs off the UI thread after the first frame.
const std = @import("std");
const ui = @import("tidal");
const git = @import("git.zig");
const store = @import("store.zig");
const render = @import("render.zig");
const Model = @This();
const FileMap = @import("map.zig");
const Text = []const u8;
const Action = ui.app.Action;
const Event = ui.input.Event;
const Job = store.Load.Job;

allocator: std.mem.Allocator,
repo: git.Repo,
source: git.Source,
base: ?Text = null,
list: *store.Listing,
selection: ui.widgets.Selection = .{},
preview: ?*store.Preview = null,
failure: ?anyerror = null,
notice: Text = "",
split: bool = true,
zoom: bool = false,
art: bool = false,
footer: @import("legend.zig").Controller = .{},
files_focused: bool = false,
overlay: enum { none, help, files, search, map } = .none,
map: FileMap = undefined,
map_size: ui.Rect = .{ .w = 80, .h = 23 },
help_first: usize = 0,
files_rect: ui.Rect = .{},
patch_rect: ui.Rect = .{},
query: ui.widgets.Editor = undefined,
committed: [512]u8 = undefined,
query_len: usize = 0,
search_on_load: ?bool = null,
paste: ui.interaction.Paste = undefined,
query_bytes: [512]u8 = undefined,
paste_bytes: [512]u8 = undefined,
rejected: bool = false,

waker: ?*ui.Waker = null,
worker: ?Job = null,
load: store.Load = undefined,
pending: ?Request = null,
const Request = union(enum) { list: git.Source, file };

pub fn deinit(self: *Model) void {
    if (self.worker) |*job| {
        job.deinit();
        self.load.discard();
    }
    if (self.preview) |p| p.destroy();
    self.list.destroy();
}

pub fn attach(self: *Model, preview: *store.Preview) void {
    self.list.restore(self.selection.index, preview);
    if (self.overlay == .map) self.map.cached = false;
    self.footer.invalidate();
    self.preview = preview;
    self.failure = null;
    if (self.search_on_load) |backwards| self.find(backwards);
}

fn detach(self: *Model) void {
    if (self.preview) |p| {
        if (p.view) |*v| self.list.visits[self.selection.index].row = v.selectedRow() orelse 0;
        p.destroy();
        self.preview = null;
    }
    self.failure = null;
}

fn request(self: *Model, change: Request) void {
    if (self.worker != null) {
        self.pending = change;
        return;
    }
    self.footer.invalidate();
    self.load = .{
        .allocator = self.allocator,
        .repo = self.repo,
        .source = if (change == .list) change.list else self.source,
        .request = if (change == .list) .list else .{ .file = self.list.files[self.selection.index] },
    };
    self.worker = Job.initWithWaker(self.waker.?);
    self.worker.?.start(&self.load, store.Load.run) catch |err| {
        self.worker = null;
        self.failed(err);
    };
}

fn failed(self: *Model, err: anyerror) void {
    self.search_on_load = null;
    if (self.load.request == .list) {
        // A queued refresh can supersede the file we were opening. Don't
        // leave an empty pane in a perpetual loading state if both fail.
        if (self.preview == null and self.list.files.len != 0) {
            self.failure = err;
        } else if (err == error.InvalidRevision and self.load.source == .branch and
            std.mem.eql(u8, self.load.source.branch, "HEAD~1"))
        {
            self.notice = "Reviewing the last commit needs its parent in this clone.";
        } else self.notice = store.describe(err);
    } else self.failure = err;
}

pub fn onWake(self: *Model) Action {
    const job = if (self.worker) |*j| j else return .ignore;
    var scratch: [1]void = undefined;
    const batch = job.drain(&scratch);
    if (!batch.done) return .ignore;
    job.deinit();
    self.worker = null;
    self.footer.invalidate();
    if (self.pending) |latest| {
        self.load.discard();
        self.pending = null;
        self.request(latest);
    } else if (batch.failure) |err| {
        self.failed(err);
    } else switch (self.load.result) {
        .file => |preview| self.attach(preview),
        .list => |fresh| {
            const old = self.list;
            self.detach();
            const index = if (old.files.len != 0) fresh.locate(old.files[self.selection.index].path) else null;
            if (index) |i| {
                const before = old.visits[self.selection.index];
                fresh.visits[i] = .{ .fingerprint = before.fingerprint, .row = before.row };
            }
            // Keep an in-progress file query alive across list replacement.
            if (self.overlay == .files) {
                const picker = &fresh.picker;
                _ = picker.handle(.paste_begin);
                for (old.picker.query()) |byte| _ = picker.handle(.{ .paste_byte = byte });
                _ = picker.handle(.paste_end);
                if (old.picker.paste.active or old.picker.rejected) picker.rejected = true;
            }
            self.selection = .{ .index = index orelse 0 };
            self.source = self.load.source;
            self.list = fresh;
            self.notice = if (old.viewed != 0) "Comparison reloaded. Review marks cleared." else "";
            old.destroy();
            if (fresh.files.len > 0) {
                self.request(.file);
            } else {
                self.search_on_load = null;
                self.files_focused = false;
            }
        },
        .empty => unreachable,
    }
    return .redraw;
}

fn refreshing(self: *const Model) bool {
    if (self.pending) |change| return change == .list;
    return self.worker != null and self.load.request == .list;
}

fn open(self: *Model, index: usize) void {
    if (index >= self.list.files.len or self.refreshing()) return;
    if (self.selection.index == index and self.failure == null and (self.preview != null or self.worker != null)) return;
    self.detach();
    self.selection.index = index;
    self.request(.file);
}

fn move(self: *Model, delta: isize) void {
    var sel = self.selection;
    sel.move(delta, self.list.files.len);
    self.open(sel.index);
}

fn mark(self: *Model) void {
    if (self.preview == null or self.worker != null) return;
    const i = self.selection.index;
    self.list.toggle(i);
    if (!self.list.visits[i].viewed) return;
    if (self.list.viewed == self.list.files.len) {
        self.notice = "All files viewed. Space to reopen this file.";
        return;
    }
    var next = i;
    while (self.list.visits[next].viewed) next = (next + 1) % self.list.files.len;
    self.open(next);
}

pub fn view(self: *Model) ?*ui.diff.View {
    const p = self.preview orelse return null;
    return if (p.view) |*v| v else null;
}

pub fn pairedSide(self: *Model) ?ui.diff.View.Side {
    if (self.overlay != .none or self.files_focused or self.worker != null or !self.split) return null;
    const v = self.view() orelse return null;
    return v.pairedSide();
}

fn find(self: *Model, backwards: bool) void {
    if (self.query_len == 0) return self.startSearch();
    self.files_focused = false;
    self.search_on_load = null;
    if (self.worker != null) {
        self.search_on_load = backwards;
    } else if (self.view()) |v| {
        const matched = v.find(self.committed[0..self.query_len], backwards);
        self.notice = if (matched) "Match    . next   , previous   Esc clear" else "No match in this file";
    } else self.notice = "No text to search in this file";
}

fn startSearch(self: *Model) void {
    // Always capture the prompt. A filename or query typed during a load
    // may itself contain shortcut keys, including q.
    self.search_on_load = null;
    self.files_focused = false;
    self.overlay = .search;
    self.query = ui.widgets.Editor.init(&self.query_bytes);
    self.paste = .{ .storage = &self.paste_bytes };
    self.rejected = false;
}

fn edit(self: *Model, ev: Event) Action {
    const editor = &self.query;
    switch (self.paste.feed(ev)) {
        .pending => return .ignore,
        .complete => |bytes| self.rejected = !editor.insert(bytes),
        .rejected => self.rejected = true,
        .other => {
            if (ev != .key) return .ignore;
            const key = ev.key;
            switch (key.code) {
                .escape => self.overlay = .none,
                .enter => {
                    if (self.rejected or self.paste.active) return .ignore;
                    self.overlay = .none;
                    if (editor.text().len != 0) {
                        self.query_len = editor.text().len;
                        @memcpy(self.committed[0..self.query_len], editor.text());
                        self.find(false);
                    }
                },
                else => {
                    if (key.code == .char and !key.mods.ctrl and !key.mods.alt) {
                        var buf: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(key.cp, &buf) catch return .ignore;
                        self.rejected = !editor.insert(buf[0..n]);
                    } else if (editor.handle(key)) self.rejected = false;
                },
            }
        },
    }
    return .redraw;
}

fn filter(self: *Model, ev: Event) Action {
    switch (self.list.picker.handle(ev)) {
        .ignored => return .ignore,
        .cancelled => self.overlay = .none,
        .chosen => |index| {
            if (self.refreshing()) return .ignore;
            self.overlay = .none;
            self.files_focused = false;
            self.open(index);
        },
        .changed, .rejected => {},
    }
    return .redraw;
}

fn mouse(self: *Model, m: ui.input.Mouse) Action {
    if (m.kind != .press) return .ignore;
    const r = self.files_rect;
    const dy: isize = switch (m.button) {
        .wheel_up => -3,
        .wheel_down => 3,
        .left => 0,
        else => return .ignore,
    };
    if (m.x >= r.x and m.x - r.x < r.w and m.y >= r.y and m.y - r.y < r.h) {
        if (dy != 0) {
            self.move(dy);
        } else {
            const index = self.selection.first + (m.y - r.y);
            if (index >= self.list.files.len) return .ignore;
            self.open(index);
            self.files_focused = false;
        }
        self.notice = "";
        return .redraw;
    }
    const p = self.patch_rect;
    if (m.x < p.x or m.x - p.x >= p.w or m.y < p.y or m.y - p.y >= p.h) return .ignore;
    self.files_focused = false;
    if (self.view()) |v| {
        if (dy == 0 and v.selectAt(m.x, m.y)) self.notice = "";
        for (0..@abs(dy)) |_| {
            if (v.handle(.{ .key = .{ .code = if (dy < 0) .up else .down } })) self.notice = "";
        }
    }
    return .redraw;
}

pub fn showMap(self: *Model) void {
    if (self.list.files.len == 0 or self.refreshing()) return;
    self.map = FileMap.init(self.list, self.selection.index, self.map_size);
    self.overlay = .map;
}

fn navigateMap(self: *Model, ev: Event) Action {
    switch (self.map.handle(ev)) {
        .ignore => return .ignore,
        .redraw => {},
        .quit => return .quit,
        .cancel => {
            self.overlay = .none;
            // --map starts without loading any patch.
            if (self.preview == null and self.failure == null) self.open(self.selection.index);
        },
        .open => |i| {
            self.overlay = .none;
            self.notice = "";
            self.files_focused = false;
            self.open(i);
        },
    }
    return .redraw;
}

pub fn event(self: *Model, ev: Event) Action {
    const hints = self.footer.handle(ev);
    if (hints.activated) |command| {
        self.footer.invalidate();
        return self.route(command.event());
    }
    if (hints.consumed) return if (hints.redraw) .redraw else .ignore;
    const result = self.route(ev);
    if (result == .redraw) self.footer.invalidate();
    return if (result == .ignore and hints.redraw) .redraw else result;
}

fn route(self: *Model, ev: Event) Action {
    if (self.overlay == .map) return self.navigateMap(ev);
    if (self.overlay == .files) return self.filter(ev);
    if (self.overlay == .search) return self.edit(ev);
    if (ev == .key and ev.key.code == .char and ev.key.cp == 't') {
        if (self.pairedSide() == null or !self.view().?.handle(ev)) return .ignore;
        self.notice = "";
        return .redraw;
    }
    if (self.overlay == .help) {
        if (ev != .key) return .ignore;
        const k = ev.key;
        if (k.code == .down or k.cp == 'j') {
            self.help_first = @min(self.help_first + 1, render.help_lines.len - 1);
        } else if (k.code == .up or k.cp == 'k') {
            self.help_first -|= 1;
        } else self.overlay = .none;
        return .redraw;
    }
    if (ev == .mouse) return self.mouse(ev.mouse);
    if (ev != .key or ev.key.mods.alt) return .ignore;
    const k = ev.key;
    self.notice = "";
    if (k.code == .char and (k.cp == 'q' or k.cp == 'Q') and !k.mods.ctrl) return .quit;
    if (k.code == .escape) {
        self.search_on_load = null;
        if (self.view()) |v| v.clearMatch();
        self.files_focused = false;
        return .redraw;
    }
    if (k.code == .char and !k.mods.ctrl and k.cp == '?') {
        self.help_first = 0;
        self.overlay = .help;
        return .redraw;
    }
    if (k.code == .char and !k.mods.ctrl and k.cp == '/') {
        self.startSearch();
        return .redraw;
    }
    if (k.code == .tab) {
        if (self.list.files.len == 0) return .ignore;
        self.files_focused = !self.files_focused;
        return .redraw;
    }
    if (k.isCtrl('p') or (k.code == .char and !k.mods.ctrl and k.cp == 'f')) {
        self.list.picker.reset();
        self.list.picker.selection.index = self.selection.index;
        self.overlay = .files;
        return .redraw;
    }
    if (k.mods.ctrl or self.refreshing()) return .ignore;
    if (self.files_focused) {
        const page: isize = @intCast(@max(1, self.files_rect.h));
        switch (k.code) {
            .enter, .right => self.files_focused = false,
            .up => self.move(-1),
            .down => self.move(1),
            .page_up => self.move(-page),
            .page_down => self.move(page),
            .home => self.open(0),
            .end => self.open(self.list.files.len -| 1),
            .char => switch (k.cp) {
                'j' => self.move(1),
                'k' => self.move(-1),
                'g' => self.open(0),
                'G' => self.open(self.list.files.len -| 1),
                else => return self.shortcut(ev),
            },
            else => return .ignore,
        }
        return .redraw;
    }
    return self.shortcut(ev);
}

fn shortcut(self: *Model, ev: Event) Action {
    const cp = ev.key.cp;
    switch (cp) {
        '[' => self.move(-1),
        ']' => self.move(1),
        ' ' => self.mark(),
        's' => {
            self.split = !self.split;
            if (self.view()) |v| {
                if (self.patch_rect.w < render.splitWidth(v)) {
                    self.notice = if (self.split) "Auto split" else "Unified only";
                }
            }
        },
        'z' => {
            self.files_focused = false;
            self.zoom = !self.zoom;
        },
        'm' => self.showMap(),
        'v' => self.art = !self.art,
        'l' => self.request(.{ .list = .{ .branch = "HEAD~1" } }),
        'r' => self.request(.{ .list = self.source }),
        'a' => self.request(.{ .list = .worktree }),
        'i' => self.request(.{ .list = .staged }),
        'u' => self.request(.{ .list = .unstaged }),
        'b' => if (self.base) |ref| {
            self.request(.{ .list = .{ .branch = ref } });
        } else {
            self.notice = "Start with --base REF to review a branch.";
        },
        '.', ',' => self.find(cp == ','),
        else => {
            if (self.view()) |v| {
                v.layout = if (render.canSplit(self, v.viewport_width)) .split else .unified;
                _ = v.handle(ev);
            }
        },
    }
    return .redraw;
}

pub fn draw(self: *Model, c: ui.Canvas, frame: ui.app.Frame) void {
    render.draw(self, c, frame);
}

test "narrow reflow, mouse, query cancellation, paste and per-file progress" {
    const t = std.testing;
    var state = [_]store.Visit{.{}};
    var labels = [_]Text{"lib/海.zig"};
    var storage: ui.Picker.Storage(1, 512) = undefined;
    var listing = store.Listing{
        .arena = std.heap.ArenaAllocator.init(t.allocator),
        .files = &.{.{ .path = labels[0], .added = 1, .removed = 1 }},
        .labels = &labels,
        .visits = &state,
        .added = 1,
        .removed = 1,
        .picker = try storage.init(&labels),
    };
    defer listing.arena.deinit();
    var p = store.Preview{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
    defer p.arena.deinit();
    p.patch = try ui.diff.Patch.parse(p.arena.allocator(), "--- a/lib/海.zig\n+++ b/lib/海.zig\n@@ -1,2 +1,2 @@\n-old\n+Québec\n Québec", .{});
    p.view = try p.patch.splitView();
    var m = Model{
        .allocator = t.allocator,
        .repo = .{ .root = "/work/project" },
        .list = &listing,
        .source = .worktree,
    };
    m.attach(&p);
    var screen = try ui.testing.init(t.allocator, &m, 120, 13, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("Files   1");
    screen.feed("/");
    screen.paste("QUÉ");
    _ = screen.press(.enter);
    _ = screen.step(0);
    try t.expectEqual(2, m.view().?.selectedRow().?);
    screen.feed("/quit");
    _ = screen.press(.escape);
    screen.feed(".");
    try t.expectEqual(3, m.view().?.selectedRow().?);
    screen.feed(",");
    try t.expectEqual(2, m.view().?.selectedRow().?);
    screen.feed("/");
    screen.paste("a" ** 513);
    _ = screen.press(.enter);
    try t.expect(m.rejected and m.overlay == .search);
    _ = screen.press(.escape);
    screen.feed(" ");
    try t.expectEqual(1, m.list.viewed);
    screen.feed("z");
    _ = screen.step(0);
    try t.expect(m.files_rect.w == 0 and m.patch_rect.w == 120);
    screen.feed("\t");
    _ = screen.step(0);
    screen.click(1, 2);
    try t.expect(!m.files_focused);
    screen.feed("z");
    for (1..161) |width| {
        try screen.resize(width, 12);
        _ = screen.step(0);
        try t.expectEqual(width >= 77, m.view().?.split_active);
        try t.expectEqual(width >= 100, m.files_rect.w != 0);
        try t.expectEqual(2, m.view().?.selectedRow().?);
    }
    try screen.resize(16, 4);
    _ = screen.step(0);
    try screen.expectContains("Québec");
    try screen.expectContains("Tab Files");
    screen.feed("?");
    _ = screen.step(0);
    try screen.expectContains("Esc Close");
    _ = screen.press(.escape);
    screen.feed("\t");
    try screen.resize(16, 2);
    _ = screen.step(0);
    try screen.expectContains("海.zig");
    try screen.expectContains("Enter Open");
    _ = screen.press(.escape);
    for ([_][]const u8{ "?", "f海", "/", "\t" }) |keys| {
        screen.feed(keys);
        for (1..14) |height| {
            try screen.resize(height * 3 - 2, height);
            _ = screen.step(0);
        }
        _ = screen.press(.escape);
    }
    try t.expect(!screen.finished());
    try screen.resize(120, 24);
    _ = screen.step(0);
    const first_file = m.files_rect.y;
    screen.feed("v");
    _ = screen.step(0);
    try t.expect(m.files_rect.y > first_file);
    screen.feed("vm");
    _ = screen.step(0);
    try screen.expectContains("File map");
    try t.expectEqual(0, m.patch_rect.w);
    try t.expectEqual(0, m.files_rect.w);
    screen.feed("s");
    _ = screen.step(0);
    try screen.expectContains("linear");
    const band = m.map.plot.band(0).?;
    screen.click(band.x, band.y);
    try t.expect(m.overlay == .none and m.preview == &p);
    _ = screen.step(0);
    try t.expectEqual(first_file, m.files_rect.y);
    screen.feed("m");
    for (1..162) |width| {
        try screen.resize(width, 1 + width % 28);
        _ = screen.step(0);
        try t.expectEqual(0, m.map.anchor);
    }
    _ = screen.press(.escape);
    try t.expect(m.overlay == .none and m.preview == &p);
    // A changed patch invalidates both the mark and the saved cursor.
    p.fingerprint = 1;
    listing.restore(0, &p);
    try t.expectEqual(0, listing.viewed);
    m.preview = null;
    m.load = .{ .allocator = t.allocator, .repo = m.repo, .request = .list, .source = .worktree };
    m.failed(error.NoMergeBase);
    try t.expectEqual(error.NoMergeBase, m.failure.?);
}

fn footerX(screen: *ui.testing.Screen(*Model), label: Text) !usize {
    const text = try screen.text(std.testing.allocator);
    defer std.testing.allocator.free(text);
    var lines = std.mem.splitBackwardsScalar(u8, text, '\n');
    const footer = lines.first();
    const start = std.mem.indexOf(u8, footer, label) orelse return error.MissingFooterAction;
    return ui.width(footer[0..start]);
}

test "the same addition survives automatic reflow, layout preference and pointer navigation" {
    const t = std.testing;
    var state = [_]store.Visit{.{}};
    var labels = [_]Text{"src/main.zig"};
    var storage: ui.Picker.Storage(1, 512) = undefined;
    var listing = store.Listing{
        .arena = std.heap.ArenaAllocator.init(t.allocator),
        .files = &.{.{ .path = labels[0], .added = 2, .removed = 2 }},
        .labels = &labels,
        .visits = &state,
        .picker = try storage.init(&labels),
    };
    defer listing.arena.deinit();
    var p = store.Preview{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
    defer p.arena.deinit();
    p.patch = try ui.diff.Patch.parse(p.arena.allocator(), "--- a/src/main.zig\n+++ b/src/main.zig\n@@ -1 +1 @@\n-old\n+new\n@@ -42 +42 @@\n-tail\n+target\n", .{});
    p.view = try p.patch.splitView();
    var m = Model{ .allocator = t.allocator, .repo = .{ .root = "/work/project" }, .list = &listing, .source = .worktree };
    m.attach(&p);
    var screen = try ui.testing.init(t.allocator, &m, 120, 24, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try t.expect(m.view().?.overview_rect.w > 0);
    try screen.expectContains("Tab Files  / Find  f Filter  Space Viewed");
    try t.expectError(error.MissingFooterAction, footerX(&screen, "v Art"));
    // A header has no counterpart. On split replacements the shortcut
    // names the destination, and changing rows cancels a held press.
    const v = m.view().?;
    screen.feed("t");
    try t.expectEqual(0, v.selectedRow().?);
    for ([_]usize{ 79, 96, 100, 120, 121, 122, 140 }) |width| {
        try screen.resize(width, 24);
        _ = screen.step(0);
        const map = try footerX(&screen, "m Map");
        const help = try footerX(&screen, "? Help");
        try t.expectError(error.MissingFooterAction, footerX(&screen, "t New"));
        screen.feed("j");
        _ = screen.step(0);
        const side = try footerX(&screen, "t New");
        if (width < 122) try t.expectEqual(map, side) else try t.expectEqual(map, try footerX(&screen, "m Map"));
        try t.expectEqual(help, try footerX(&screen, "? Help"));
        screen.feed("t");
        _ = screen.step(0);
        try t.expectEqual(2, v.selectedRow().?);
        try t.expectEqual(side, try footerX(&screen, "t Old"));
        screen.click(side, 23);
        _ = screen.step(0);
        try t.expectEqual(1, v.selectedRow().?);
        screen.feed("g");
    }
    try screen.resize(120, 24);
    screen.feed("j");
    _ = screen.step(0);
    const side_x = try footerX(&screen, "t New");
    _ = screen.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = side_x, .y = 23 } });
    screen.feed("nj");
    _ = screen.step(0);
    try t.expectEqual(4, v.selectedRow().?);
    _ = screen.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = side_x, .y = 23 } });
    try t.expectEqual(4, v.selectedRow().?);
    screen.feed("\tt");
    _ = screen.step(0);
    try t.expect(m.files_focused and v.selectedRow().? == 4);
    try t.expectError(error.MissingFooterAction, footerX(&screen, "t New"));
    screen.feed("\tg");
    _ = screen.step(0);
    screen.click(try footerX(&screen, "Filter"), 23);
    _ = screen.step(0);
    try t.expect(m.overlay == .files);
    _ = screen.press(.escape);
    _ = screen.step(0);
    screen.feed("n");
    _ = screen.step(0);
    try screen.resize(36, 6);
    _ = screen.step(0);
    try screen.expectContains("Hunk 2/2");
    try screen.expectContains("project / Working tree");
    try screen.expectContains("n/p Hunk  Tab Files  / Find");
    try screen.expectContains("- tail");
    try screen.expectContains("+ target");
    try screen.resize(120, 24);
    _ = screen.step(0);
    screen.feed("/target");
    _ = screen.press(.enter);
    _ = screen.step(0);
    try t.expectEqual(5, v.selectedRow().?);
    for ([_]usize{ 96, 79, 78, 56, 36, 16, 100, 120, 36 }) |w| {
        try screen.resize(w, @min(w / 4, 24));
        _ = screen.step(0);
        try t.expectEqual(w >= 79, v.split_active);
        if (v.split_active) try t.expect(v.available >= 32);
        try t.expectEqual(5, v.selectedRow().?);
        try screen.expectContains(if (w >= 36) "Hunk 2/2" else "2/2");
        try screen.expectContains("target");
    }
    screen.feed("t");
    try t.expectEqual(5, v.selectedRow().?);
    screen.feed("s");
    _ = screen.step(0);
    try screen.expectContains("Unified only");
    try screen.resize(120, 24);
    _ = screen.step(0);
    try t.expect(!v.split_active);
    try screen.resize(36, 8);
    _ = screen.step(0);
    screen.feed("s");
    _ = screen.step(0);
    try screen.expectContains("Auto split");

    // A combined hint has no single command. A click on the Tab label
    // switches to the list on release, and Enter returns to the same row.
    screen.click(try footerX(&screen, "n/p"), 7);
    try t.expectEqual(5, v.selectedRow().?);
    const files = try footerX(&screen, "Files");
    const press: Event = .{ .mouse = .{ .kind = .press, .button = .left, .x = files, .y = 7 } };
    const release: Event = .{ .mouse = .{ .kind = .release, .button = .left, .x = files, .y = 7 } };
    _ = screen.dispatch(press);
    _ = screen.step(0);
    try t.expect(!m.files_focused);
    _ = screen.dispatch(release);
    _ = screen.step(0);
    try t.expect(m.files_focused);
    try screen.expectContains("src/main.zig");
    screen.click(try footerX(&screen, "Enter Open"), 7);
    _ = screen.step(0);
    try t.expect(!m.files_focused);

    _ = screen.dispatch(press);
    _ = screen.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = 0, .y = 6 } });
    try t.expect(!m.files_focused);
    _ = screen.dispatch(press);
    _ = screen.dispatch(.{ .focus = false });
    _ = screen.dispatch(.{ .focus = true });
    _ = screen.dispatch(release);
    try t.expect(!m.files_focused);
    _ = screen.dispatch(press);
    screen.feed("?");
    _ = screen.step(0);
    _ = screen.dispatch(release);
    try t.expect(m.overlay == .help and !m.files_focused);
    screen.click(try footerX(&screen, "Esc Close"), 7);
    _ = screen.step(0);
    try t.expect(m.overlay == .none);
    _ = screen.dispatch(press);
    try screen.resize(120, 24);
    _ = screen.step(0);
    _ = screen.dispatch(release);
    try t.expect(!m.files_focused and v.split_active);
    try t.expectEqual(5, v.selectedRow().?);
    screen.click(try footerX(&screen, "q Quit"), 23);
    try t.expect(screen.finished());

    // A chart with indistinguishable series would also leave invisible
    // mouse targets. Signed counts remain usable without color.
    var mono = try ui.testing.init(t.allocator, &m, 78, 16, .{ .mode = .mono });
    defer mono.deinit();
    _ = mono.step(0);
    try t.expectEqual(0, v.overview_rect.w);
    try mono.expectContains("Hunk 2/2");
    try mono.expectContains("+1 -1");
    try mono.expectContains("Tab Files  / Find  f Filter  Space Viewed");
    m.notice = store.describe(error.GitFailed);
    for ([_]usize{ 79, 80 }) |width| {
        try mono.resize(width, 16);
        _ = mono.step(0);
        try mono.expectContains(m.notice);
        try mono.expectContains("t Old");
        try mono.expectContains("Tab Files");
    }
}

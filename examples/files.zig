//! A file picker that keeps the terminal on its controlling device.
//! The renderer never owns a path and stdout receives only confirmed records.
const std = @import("std");
const ui = @import("tidal");
const cli = @import("files_cli.zig");
const src = @import("files_source.zig");
const view = @import("files_view.zig");
const preview = @import("files_preview.zig");
const layout = @import("files_layout.zig");
const Text = []const u8;
const Action = ui.app.Action;
const path = std.fs.path;

pub const Command = enum { review, remove, send, accept, parent, hidden, filter, back, tab, inspect, help, quit, refresh, freeze };
pub const Footer = ui.hints.Controller(Command);

const Detail = struct {
    data: ?src.Preview = null,
    message: Text = "",
    first: usize = 0,
    column: usize = 0,
    width: usize = 0,

    fn reset(self: *Detail) void {
        if (self.data) |*data| data.deinit();
        self.* = .{};
    }

    pub fn lines(self: *const Detail) []const Text {
        return if (self.data) |p| p.lines else &.{};
    }

    pub fn fit(self: *Detail, w: usize, h: usize) void {
        const rows = self.lines().len;
        self.first = @min(self.first, rows -| @max(1, h));
        self.column = @min(self.column, self.width -| @max(1, preview.contentWidth(rows, w)));
    }
};

fn inside(r: ui.Rect, m: ui.input.Mouse) bool {
    return m.x >= r.x and m.x - r.x < r.w and m.y >= r.y and m.y - r.y < r.h;
}

/// The inspected string belongs to this selection. Both offsets are UTF-8
/// byte indices at grapheme boundaries.
pub const Inspection = struct {
    text: Text,
    cells: usize,
    basename: usize,
    start: usize,

    pub fn init(a: std.mem.Allocator, dest: Text, entry: src.Entry) !Inspection {
        const parent = try src.label(a, dest[0 .. dest.len - entry.name.len]);
        defer a.free(parent);
        const text = try std.fmt.allocPrint(a, "\"{s}{s}\"", .{ parent, entry.display });
        return .{ .text = text, .cells = ui.width(text), .basename = parent.len + 1, .start = parent.len + 1 };
    }

    fn pan(self: *Inspection, forward: bool, step: usize) void {
        var moved: usize = 0;
        while (moved < step) {
            const before = self.start;
            if (forward) {
                self.start += ui.grapheme.next(self.text[before..]) orelse break;
                moved += ui.width(self.text[before..self.start]);
            } else {
                if (before == 0) break;
                self.start = ui.grapheme.previous(self.text[0..before]);
                moved += ui.width(self.text[self.start..before]);
            }
        }
    }
};

pub const Model = struct {
    a: std.mem.Allocator,
    dir: src.Directory,
    display: Text,
    system: ui.design.System,
    multi: bool,
    marks: @import("files_marks.zig").Marks = .{},
    print0: bool,
    hidden: bool,
    editing: bool,
    query: ui.widgets.Editor,
    paste: [cli.max_filter]u8 = undefined,
    bytes: usize = 0,
    indices: [src.max_entries]usize = undefined,
    count: usize = 0,
    selection: ui.widgets.Selection = .{},
    list: ui.Rect = .{},
    pane: ui.Rect = .{},
    detail: Detail = .{},
    reading: bool = false,
    help: bool = false,
    help_options: ui.hints.GuideOptions = .{},
    help_scrollable: bool = false,
    resuming: bool = false,
    focus: bool = true,
    height: usize = 0,
    width: usize = 0,
    inspection: ?Inspection = null,
    debug: ?*layout.Mode = null,
    trace: ?*layout.Trace = null,
    path_hint: bool = false,
    rejected: bool = false,
    hover: ?usize = null,
    pressed: ?usize = null,
    check_press: ?usize = null,
    notice: ?enum {
        mark_limit,
        check_filter,
        see_name,
        resize,
        raw,
        denied,
        gone,
        changed,
        open,
        filter,
        paste,
        capture,
    } = null,
    footer: Footer = .{},
    chosen: ?Text = null,

    fn init(a: std.mem.Allocator, opts: cli.Options, storage: *[cli.max_filter]u8) !Model {
        var dir = try src.Directory.open(a, opts.path);
        errdefer dir.deinit();
        var editor = ui.widgets.Editor.init(storage);
        if (!editor.set(opts.filter)) return error.InvalidFilter;
        var self = Model{
            .a = a,
            .dir = dir,
            .display = try src.sanitize(a, dir.path),
            .system = opts.system,
            .multi = opts.multi,
            .print0 = opts.print0,
            .hidden = opts.hidden,
            .editing = opts.filter.len > 0,
            .query = editor,
        };
        self.rebuild(null);
        return self;
    }

    fn closePath(self: *Model) void {
        if (self.inspection) |i| self.a.free(i.text);
        self.inspection = null;
    }

    fn deinit(self: *Model) void {
        self.closePath();
        self.detail.reset();
        self.dir.deinit();
        self.a.free(self.display);
        self.marks.deinit(self.a);
        if (self.chosen) |p| self.a.free(p);
    }

    pub fn parent(self: *const Model) ?Text {
        const up = path.dirname(self.dir.path) orelse return null;
        // A UNC share root with a trailing separator has no browsable parent.
        if (up.len < path.diskDesignator(self.dir.path).len) return null;
        return up;
    }

    pub fn selected(self: *const Model) ?src.Entry {
        return if (self.selection.index < self.count) self.dir.entries[self.indices[self.selection.index]] else null;
    }

    fn rebuild(self: *Model, keep: ?Text) void {
        self.closePath();
        self.rejected = false;
        self.detail.reset();
        self.selection = .{};
        self.count = 0;
        self.hover = null;
        self.cancelPress();
        const q = ui.search.Query.init(self.query.text());
        for (self.dir.entries, 0..) |e, i| {
            if (!self.hidden and e.name[0] == '.') continue;
            if (q.indexOf(e.display) == null) continue;
            if (keep) |name| {
                if (std.mem.eql(u8, name, e.name)) self.selection.index = self.count;
            }
            self.indices[self.count] = i;
            self.count += 1;
        }
        if (self.count == 0) self.reading = false;
        self.footer.invalidate();
    }

    fn listingChanged(self: *Model, previous: ?src.Entry) void {
        // A reload can reorder rows even if it preserves the selected path.
        // Retire pointer targets but keep page heights for keyboard navigation.
        self.list.w = 0;
        self.pane.w = 0;
        const current = self.selected() orelse return;
        if (previous) |old| {
            if (old.kind == current.kind and std.mem.eql(u8, old.name, current.name)) return;
        }
        // Never apply buffered Enter to a fallback row or a new directory.
        self.resuming = true;
    }

    // Keep both the old listing and the original name alive until the new
    // directory has opened successfully and selection has been restored.
    fn change(self: *Model, dest: Text, keep: ?Text, refresh: bool) !void {
        var next = try src.Directory.openAbsolute(self.a, dest);
        errdefer next.deinit();
        const display = try src.sanitize(self.a, next.path);
        const selected_before = if (refresh) self.selected() else null;
        var previous = self.dir;
        defer previous.deinit();
        self.dir = next;
        self.a.free(self.display);
        self.display = display;
        if (!refresh) {
            self.editing = false;
            self.reading = false;
            self.query.clear();
        }
        self.rebuild(keep);
        self.listingChanged(selected_before);
    }

    fn load(self: *Model, e: src.Entry) !src.Preview {
        const dest = try path.join(self.a, &.{ self.dir.path, e.name });
        defer self.a.free(dest);
        return switch (e.kind) {
            .directory => src.sample(self.a, dest, self.hidden),
            .file => src.Preview.read(self.a, dest),
            else => error.NotRegularFile,
        };
    }

    pub fn ensureDetail(self: *Model) void {
        const d = &self.detail;
        if (d.data != null or d.message.len != 0) return;
        const entry = self.selected() orelse return;
        d.data = self.load(entry) catch |err| {
            d.message = switch (err) {
                error.BinaryFile => "Binary file",
                error.AccessDenied => "Permission denied",
                error.FileNotFound => "No longer available",
                error.NotRegularFile => if (entry.kind == .sym_link) "Symbolic link" else "Special file",
                else => "Preview unavailable",
            };
            return;
        };
        for (d.lines()) |line| d.width = @max(d.width, ui.width(line));
        if (d.lines().len == 0) d.message = if (entry.kind != .directory)
            "Empty file"
        else if (d.data.?.truncated)
            "No visible entries in sample"
        else if (self.hidden)
            "Empty directory"
        else
            "No visible entries";
    }

    fn accept(self: *Model) !Action {
        if (self.resuming) return .redraw;
        const e = self.selected() orelse return .redraw;
        if (self.rejected) {
            self.notice = .check_filter;
            return .redraw;
        }
        if (!view.canIdentify(self, e.display)) {
            self.notice = if (self.inspection != null) .see_name else .resize;
            return .redraw;
        }
        if (self.multi and e.kind != .directory) {
            if (self.marks.find(self.dir.path, e.name)) |i| {
                self.marks.remove(self.a, i);
                return .redraw;
            }
        }
        const dest = try path.join(self.a, &.{ self.dir.path, e.name });
        errdefer self.a.free(dest);
        src.checkKind(dest, e.kind) catch |err| {
            self.detail.reset();
            return err;
        };
        if (e.kind == .directory) {
            try self.change(dest, null, false);
            self.a.free(dest);
            return .redraw;
        }
        if (!self.print0 and !cli.safeText(dest)) {
            self.a.free(dest);
            self.notice = .raw;
            return .redraw;
        }
        if (self.multi) {
            try self.marks.add(self.a, dest, e);
            return .redraw;
        }
        self.chosen = dest;
        return .quit;
    }

    fn dispatch(self: *Model, cmd: Command) !Action {
        self.footer.invalidate();
        self.hover = null;
        self.cancelPress();
        const current = if (self.selected()) |e| e.name else null;
        switch (cmd) {
            .review => {
                if (self.marks.count() == 0) return .redraw;
                self.marks.reviewing = true;
                self.marks.painted_index = null;
                self.list = .{};
                _ = self.marks.validate();
            },
            .remove => if (self.marks.painted_index == self.marks.selection.index) {
                self.marks.remove(self.a, self.marks.selection.index);
                self.list = .{};
                if (!self.marks.reviewing) self.resuming = true;
            },
            .send => if (self.marks.painted_index != null and self.marks.validate()) {
                self.marks.confirmed = true;
                return .quit;
            },
            .accept => return self.accept(),
            .parent => if (self.parent()) |up| {
                try self.change(up, path.basename(self.dir.path), false);
            },
            .refresh => try self.change(self.dir.path, current, true),
            .hidden => {
                const selected_before = self.selected();
                self.hidden = !self.hidden;
                self.rebuild(current);
                self.listingChanged(selected_before);
            },
            .filter => self.editing = true,
            .tab => if (self.count > 0) {
                self.reading = !self.reading;
            },
            .inspect => if (self.selected()) |e| {
                const dest = try path.join(self.a, &.{ self.dir.path, e.name });
                defer self.a.free(dest);
                self.inspection = try Inspection.init(self.a, dest, e);
            },
            .help => {
                self.help = true;
                self.help_options = .{};
                self.pane = .{};
            },
            .back => if (self.marks.reviewing) {
                self.marks.reviewing = false;
                self.marks.painted_index = null;
                self.resuming = true;
                self.list = .{};
            } else if (self.inspection != null) {
                self.closePath();
            } else if (self.help) {
                self.help = false;
                self.pane = .{};
                // Wait for the selected name to be visible again before
                // accepting Enter from a burst of buffered input.
                self.resuming = true;
            } else if (self.reading) {
                self.reading = false;
            } else if (self.editing) {
                self.query.clear();
                self.editing = false;
                self.rebuild(current);
            } else return .quit,
            .freeze => if (self.debug) |dev| {
                dev.requested = true;
            },
            .quit => return .quit,
        }
        return .redraw;
    }

    fn command(self: *Model, cmd: Command) Action {
        self.notice = null;
        return self.dispatch(cmd) catch |err| {
            self.notice = switch (err) {
                error.MarkLimit => .mark_limit,
                error.AccessDenied => .denied,
                error.FileNotFound => .gone,
                error.EntryChanged, error.NotDir => .changed,
                else => .open,
            };
            return .redraw;
        };
    }

    fn move(self: *Model, delta: isize) void {
        const prev = self.selection.index;
        self.selection.move(delta, self.count);
        if (prev != self.selection.index) {
            self.detail.reset();
            self.footer.invalidate();
            self.hover = null;
            self.cancelPress();
            self.notice = null;
        }
    }

    fn scroll(self: *Model, delta: isize) void {
        const row = &self.detail.first;
        row.* = if (delta >= 0) row.* +| @as(usize, @intCast(delta)) else row.* -| @as(usize, @intCast(-delta));
    }

    fn key(self: *Model, k: ui.input.Key) Action {
        self.notice = null;
        self.cancelPress();
        if (k.code == .escape) return self.command(.back);
        if (k.code == .enter and !k.activates()) return .redraw;
        if (self.marks.reviewing) {
            const marks = &self.marks;
            const page: isize = @intCast(self.list.h);
            switch (k.code) {
                .enter => return self.command(.send),
                .up => marks.selection.move(-1, marks.count()),
                .down => marks.selection.move(1, marks.count()),
                .page_up => marks.selection.move(-page, marks.count()),
                .page_down => marks.selection.move(page, marks.count()),
                .left, .right => marks.current().pan(k.code == .right, 8),
                .home => marks.current().start = 0,
                .end => marks.current().start = marks.current().text.len,
                .f3 => return self.command(.back),
                .char => if (!k.mods.alt and !k.mods.ctrl) switch (k.cp) {
                    ' ' => return self.command(.remove),
                    'q' => return .quit,
                    else => {},
                } else if (k.isCtrl('r')) return self.command(.review),
                else => {},
            }
            return .redraw;
        }
        if (self.multi and !self.help and !k.mods.alt and !k.mods.ctrl) {
            if (k.code == .f3) return self.command(.review);
            if (k.code == .char and k.cp == ' ' and (!self.editing or self.reading or self.inspection != null)) {
                if (self.selected()) |e| if (e.kind != .directory) return self.command(.accept);
            }
        }
        if (self.inspection) |*i| {
            const content = self.width -| (2 * self.system.inset(self.width) + 2);
            const step = @min(8, @max(1, content / 2));
            switch (k.code) {
                .f2 => return self.command(.back),
                .enter => return self.command(.accept),
                .left, .right => i.pan(k.code == .right, step),
                .home => i.start = 0,
                .end => i.start = i.text.len,
                else => if (k.isCtrl('r')) return self.command(.refresh),
            }
            return .redraw;
        }
        if (k.code == .f1 and !k.mods.ctrl and !k.mods.alt and !k.mods.shift)
            return self.command(if (self.help) .back else .help);
        if (self.help) {
            if (k.code == .char and !k.mods.ctrl and !k.mods.alt) {
                if (k.cp == 'q') return .quit;
                if (k.cp == '?') return self.command(.back);
            }
            return if (view.scrollHelp(self, .{ .key = k })) .redraw else .ignore;
        }
        const reading = self.reading;
        const rows: isize = @intCast(@max(1, if (reading) self.pane.h else self.list.h));
        const delta: isize = switch (k.code) {
            .up => -1,
            .down => 1,
            .page_up => -rows,
            .page_down => rows,
            .home => if (!reading and self.editing) 0 else -src.max_entries,
            .end => if (!reading and self.editing) 0 else src.max_entries,
            else => 0,
        };
        if (delta != 0) {
            if (reading) self.scroll(delta) else self.move(delta);
            return .redraw;
        }
        if (k.code == .f2) return self.command(.inspect);
        if (k.code == .tab) return self.command(.tab);
        if (k.code == .enter) return self.command(.accept);
        if (k.isCtrl('r')) return self.command(.refresh);
        if (self.editing and !self.reading) {
            const revision = self.query.revision;
            _ = self.query.handle(k);
            if (revision != self.query.revision) {
                self.rebuild(null);
            } else if (k.code == .char and !k.mods.ctrl and !k.mods.alt) {
                self.rejected = true;
                self.notice = .filter;
            }
            return .redraw;
        }
        switch (k.code) {
            .left => if (self.reading) {
                self.detail.column -|= 4;
            } else return self.command(.parent),
            .right => if (self.reading) {
                self.detail.column +|= 4;
            },
            .backspace => if (!self.reading) return self.command(.parent),
            .char => if (!k.mods.alt and !k.mods.ctrl) switch (k.cp) {
                'q' => return .quit,
                '?' => return self.command(.help),
                '.' => if (!self.reading) return self.command(.hidden),
                '/' => if (!self.reading) return self.command(.filter),
                else => {},
            },
            else => {},
        }
        return .redraw;
    }

    fn cancelPress(self: *Model) void {
        self.pressed = null;
        self.check_press = null;
    }

    fn mouse(self: *Model, m: ui.input.Mouse) Action {
        if (self.marks.reviewing) {
            if (m.kind != .press or !inside(self.list, m)) return .ignore;
            const marks = &self.marks;
            switch (m.button) {
                .wheel_down, .wheel_up => marks.selection.move(if (m.button == .wheel_down) 3 else -3, marks.count()),
                .left => {
                    const i = marks.selection.first + m.y - self.list.y;
                    if (i < marks.count()) marks.selection.index = i;
                },
                else => return .ignore,
            }
            return .redraw;
        }
        if (self.inspection != null) return .ignore;
        if (self.help) return if (view.scrollHelp(self, .{ .mouse = m })) .redraw else .ignore;
        if (m.button == .right or m.button == .middle) return .ignore;
        const in_list = inside(self.list, m);
        const in_detail = inside(self.pane, m);
        const target = if (in_list) self.selection.first + m.y - self.list.y else self.count;
        const old = self.hover;
        self.hover = if (target < self.count) target else null;
        const checkbox = self.multi and self.list.w >= 9 and in_list and m.x - self.list.x < 3;
        if (m.kind == .move and m.button == .none and self.pressed != null) {
            self.cancelPress();
            return .redraw;
        }
        if (m.kind == .release) {
            if (m.button != .left and m.button != .none) return .ignore;
            const toggle = checkbox and self.check_press == target and self.pressed == target and self.selection.index == target;
            self.cancelPress();
            if (toggle) return self.command(.accept);
        }
        if (m.kind == .move and self.hover == old) return .ignore;
        if (m.kind != .press) return .redraw;
        self.check_press = null;
        switch (m.button) {
            .wheel_down, .wheel_up => {
                const delta: isize = if (m.button == .wheel_down) 3 else -3;
                if (in_list) self.move(delta) else if (in_detail) self.scroll(delta);
            },
            .left => if (target < self.count) {
                self.move(@as(isize, @intCast(target)) - @as(isize, @intCast(self.selection.index)));
                self.reading = false;
                self.pressed = target;
                if (checkbox and self.selected().?.kind != .directory) self.check_press = target;
                self.footer.invalidate();
            } else if (in_detail and !self.help and !self.reading) return self.command(.tab),
            else => {},
        }
        return .redraw;
    }

    pub fn event(self: *Model, ev: ui.input.Event) Action {
        if (self.debug) |dev| {
            if (!self.focus and ev != .focus) return .ignore;
            if (dev.event(ev)) |response| {
                if (ev == .focus) {
                    self.focus = ev.focus;
                    _ = self.footer.handle(ev);
                }
                self.cancelPress();
                self.hover = null;
                self.bytes = 0;
                return response;
            }
        }
        const hints = self.footer.handle(ev);
        if (ev == .focus) {
            self.focus = ev.focus;
            if (!ev.focus) self.marks.painted_index = null;
            self.hover = null;
            self.cancelPress();
            self.bytes = 0;
            return .redraw;
        }
        if (!self.focus) return .ignore;
        if (hints.activated) |cmd| return self.command(cmd);
        if (hints.consumed) {
            self.hover = null;
            self.cancelPress();
            return .redraw;
        }
        switch (ev) {
            .key => |k| return self.key(k),
            .mouse => |m| {
                const result = self.mouse(m);
                return if (result == .ignore and hints.redraw) .redraw else result;
            },
            .paste_begin => self.bytes = 0,
            .paste_byte => |b| {
                if (self.bytes < self.paste.len) self.paste[self.bytes] = b;
                self.bytes +|= 1;
            },
            .paste_end => if (self.bytes != 0 and !self.marks.reviewing and self.editing and !self.reading and !self.help and self.inspection == null) {
                if (self.bytes > self.paste.len or !self.query.insert(self.paste[0..self.bytes])) {
                    self.notice = .paste;
                    self.rejected = true;
                } else {
                    self.notice = null;
                    self.rebuild(null);
                }
                return .redraw;
            },
            else => {},
        }
        return if (hints.redraw) .redraw else .ignore;
    }

    pub fn draw(self: *Model, c: ui.Canvas, frame: ui.app.Frame) void {
        if (self.debug) |dev| {
            if (dev.requested) dev.capture(self, frame.focused) catch {
                self.notice = .capture;
            };
            if (dev.viewer) |*v| return v.draw(c);
            dev.resuming = false;
        }
        self.drawApp(c, frame.focused);
    }

    pub fn drawApp(self: *Model, c: ui.Canvas, focused: bool) void {
        if (self.height == 1 and c.h > 1) self.notice = null;
        if (self.width != c.w or self.height != c.h) {
            self.cancelPress();
            self.hover = null;
        }
        self.height = c.h;
        self.width = c.w;
        view.draw(self, c, focused);
        if (self.resuming and !self.help and focused and c.w > 0 and c.h > 0) {
            self.resuming = if (self.selected()) |e| !view.canIdentify(self, e.display) else false;
        }
    }
};

fn run(a: std.mem.Allocator, opts: cli.Options) !void {
    var filter_storage: [cli.max_filter]u8 = undefined;
    var model = try Model.init(a, opts, &filter_storage);
    defer model.deinit();
    var dev: layout.Mode = undefined;
    if (opts.inspect_layout) |size| {
        dev = .{ .size = size };
        model.debug = &dev;
    }
    defer if (model.debug) |mode| mode.deinit();
    const stdout = std.io.getStdOut();
    if (opts.snapshot) |size| {
        var screen = try ui.testing.init(a, &model, size.w, size.h, .{});
        defer screen.deinit();
        _ = screen.step(0);
        if (@import("builtin").os.tag == .windows and stdout.isTty()) {
            // writeLines emits complete UTF-8 chunks. Keep its trimming and
            // final LF while bypassing the console's legacy code page.
            const Console = struct {
                file: std.fs.File,

                pub fn writeAll(self: @This(), bytes: Text) !void {
                    return ui.terminal.writeUtf8(self.file, bytes);
                }
            };
            return ui.snapshot.writeLines(&screen.renderer.grid, Console{ .file = stdout });
        }
        var writer = std.io.bufferedWriter(stdout.writer());
        try ui.snapshot.writeLines(&screen.renderer.grid, writer.writer());
        return writer.flush();
    }
    var out = try ui.records.Output.init(stdout, if (opts.print0) .nul else .lines);
    try ui.run(a, &model, .{ .focused_input = true, .terminal = .{
        .controlling_tty = true,
        .focus = true,
        .standalone = true,
        .mouse = true,
        .hover = true,
    } });
    if (model.marks.confirmed) {
        for (model.marks.entries.items) |item| try out.write(item.raw);
        try out.flush();
    } else if (model.chosen) |p| {
        try out.write(p);
        try out.flush();
    }
}

pub fn main() u8 {
    const a = std.heap.page_allocator;
    const args = std.process.argsAlloc(a) catch return 1;
    defer std.process.argsFree(a, args);
    const opts = cli.parse(args[1..]) catch {
        std.debug.print("{s}", .{cli.usage});
        return 2;
    };
    if (opts.help) {
        std.io.getStdOut().writeAll(cli.usage) catch return 1;
        return 0;
    }
    run(a, opts) catch |err| {
        std.debug.print("files: {s}\n", .{switch (@as(anyerror, err)) {
            error.RawTerminalOutput => "redirect stdout to use --print0",
            error.NotATerminal, error.NotForeground => "a foreground terminal is required",
            error.FileNotFound => "directory not found",
            error.NotDir => "not a directory",
            error.AccessDenied => "permission denied",
            else => @errorName(err),
        }});
        return 1;
    };
    return 0;
}

const t = std.testing;

test "Files checkboxes match left releases and forget interrupted presses" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "item", .data = "" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base, .multi = true }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 96, 16, .{ .focused_input = true });
    defer s.deinit();
    _ = s.step(0);
    const down = "\x1b[<0;2;2M";
    const up = "\x1b[<0;2;2m";
    // Press both buttons so the foreground input filter admits both releases.
    s.feed("\x1b[<2;2;2M" ++ down ++ "\x1b[<2;2;2m");
    try t.expectEqual(0, m.marks.count());
    s.feed(up);
    try t.expectEqual(1, m.marks.count());
    s.feed(down ++ "\x1b[<35;2;2M");
    try t.expect(m.pressed == null and m.check_press == null);
    s.feed(down);
    _ = s.step(0);
    try s.resize(97, 16);
    _ = s.step(0);
    s.feed(up);
    try t.expectEqual(1, m.marks.count());
    s.feed(down ++ "\x1b[<3;2;2m");
    try t.expectEqual(0, m.marks.count());
}

test "Files keeps list and preview navigation separate through resize, refresh and parent" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makeDir("a");
    try tmp.dir.makeDir("z");
    try tmp.dir.writeFile(.{ .sub_path = "z/海辺.txt", .data = "abcdefgh" ** 16 ++ "\nline\n" ** 20 });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 96, 8, .{});
    defer s.deinit();
    _ = s.step(0);
    s.feed("\x1b[B\r\r");
    try t.expect(m.chosen == null);
    _ = s.step(0);
    try t.expectEqualStrings("海辺.txt", m.selected().?.name);
    s.feed("\t\x1b[B\x1b[C");
    _ = s.step(0);
    try t.expect(m.reading and m.detail.first == 1 and m.detail.column == 4);
    try s.resize(45, 5);
    _ = s.step(0);
    try t.expect(m.list.w == 0 and m.pane.w == 45);
    s.feed("\t\x7f");
    _ = s.step(0);
    try t.expectEqualStrings("z", m.selected().?.name);
    try t.expect(m.detail.data == null and m.detail.first == 0);
    try tmp.dir.deleteTree("z");
    s.feed("\r");
    _ = s.step(0);
    try t.expectEqualStrings(base, m.dir.path);
    try t.expect(m.notice != null);
    s.feed("\x12");
    _ = s.step(0);
    try t.expectEqualStrings("a", m.selected().?.name);
    try t.expectEqual(@as(usize, 1), m.count);
}

test "Files lets readers choose the visible preview or open a directory without returning to the list" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makeDir("folder");
    try tmp.dir.writeFile(.{ .sub_path = "folder/readme", .data = ("word " ** 19 ++ "\n") ** 22 });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    const file = try tmp.dir.realpathAlloc(t.allocator, "folder/readme");
    defer t.allocator.free(file);

    const Size = struct { width: usize, density: ui.design.Density = .regular };
    for ([_]Size{ .{ .width = 56 }, .{ .width = 56, .density = .spacious }, .{ .width = 80 } }) |size| {
        var storage: [cli.max_filter]u8 = undefined;
        var m = try Model.init(t.allocator, .{ .path = base, .system = .{ .density = size.density } }, &storage);
        defer m.deinit();
        var s = try ui.testing.init(t.allocator, &m, size.width, 12, .{});
        defer s.deinit();
        _ = s.step(0);
        _ = s.press(.tab);
        _ = s.step(0);
        try s.expectContains("Enter Open");
        try s.clickId(&m.footer, .accept);
        _ = s.step(0);
        try t.expect(!m.reading and m.chosen == null);
        s.feed("/read\t");
        _ = s.step(0);
        try s.expectContains("Esc Filter");
        try s.expectContains("Enter Choose");
        try s.expectContains("Scroll");
        try s.expectContains("Pan");
        try t.expect(m.footer.bounds(.help) != null and m.footer.bounds(.quit) != null);
        const confirm = m.footer.bounds(.accept) orelse return error.MissingCommand;
        _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = confirm.x, .y = confirm.y } });
        _ = s.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = confirm.x, .y = confirm.y - 1 } });
        _ = s.step(0);
        try t.expect(!s.finished() and m.chosen == null);
        _ = s.press(.f1);
        _ = s.step(0);
        try t.expect(m.footer.bounds(.accept) == null);
        _ = s.press(.escape);
        _ = s.step(0);
        s.click(confirm.x + confirm.w - 1, confirm.y);
        try t.expect(s.finished());
        try t.expectEqualStrings(file, m.chosen.?);
    }
}

test "Files waits for the new selection after a reload or hiding the current row" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "b", .data = "" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 96, 8, .{});
    defer s.deinit();
    _ = s.step(0);
    try s.expectContains("Enter Choose");
    try tmp.dir.writeFile(.{ .sub_path = "a", .data = "" });
    s.feed("\x12");
    s.click(2, 1);
    try t.expectEqualStrings("b", m.selected().?.name);
    _ = s.step(0);
    s.click(2, 1);
    _ = s.step(0);
    try t.expectEqualStrings("a", m.selected().?.name);

    try tmp.dir.deleteFile("a");
    s.feed("\x1b[<0;3;8M\x12\x1b[<0;3;8m\r");
    try t.expect(m.chosen == null and m.resuming);
    _ = s.step(0);
    try tmp.dir.writeFile(.{ .sub_path = ".hidden", .data = "" });
    s.feed("\x12.");
    _ = s.step(0);
    _ = s.press(.home);
    _ = s.step(0);
    try t.expectEqualStrings(".hidden", m.selected().?.name);
    s.feed(".\r");
    try t.expect(m.chosen == null);
    _ = s.step(0);
    s.click(2, 7);
    try t.expect(std.mem.endsWith(u8, m.chosen.?, "b"));
}

test "Files isolates paste, clears stale contents and paints every small layout" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a.txt", .data = "old detail\n" });
    try tmp.dir.writeFile(.{ .sub_path = "b.bin", .data = "\x00" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 80, 12, .{});
    defer s.deinit();
    _ = s.step(0);
    try t.expectEqualStrings("old detail", m.detail.lines()[0]);
    s.feed("\x1b[<0;2;3M\x1b[<0;2;3m");
    _ = s.step(0);
    try t.expectEqualStrings("Binary file", m.detail.message);
    try t.expect(m.detail.lines().len == 0 and m.chosen == null);
    s.feed("/\x1b[200~x\rq\x1b[201~");
    _ = s.step(0);
    try t.expect(m.query.text().len == 0 and m.notice != null);
    s.feed("\x1b[200~q\x1b[201~");
    _ = s.step(0);
    try t.expect(m.notice == null);
    s.feed(".?");
    _ = s.step(0);
    try t.expect(m.editing and m.count == 0 and !m.help);
    try t.expectEqualStrings("q.?", m.query.text());
    try t.expect(m.detail.message.len == 0);
    for ([_]Text{ "", "\x1b", "\t", "?" }) |keys| {
        s.feed(keys);
        s.timeout();
        _ = s.step(100);
        for ([_]usize{ 1, 2, 3, 4, 6, 12 }) |h| {
            for ([_]usize{ 1, 2, 3, 4, 5, 7, 10, 12, 16, 20, 24, 35, 36, 44, 56, 60, 61, 79, 80, 96 }) |w| {
                try s.resize(w, h);
                _ = s.step(0);
                try t.expect(m.list.w + m.pane.w <= w);
                try t.expect(m.list.h <= h and m.pane.h <= h);
            }
        }
    }
    try t.expect(m.help);
}

test "Files never confirms an invisible filtered result in a single row" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "cat.txt", .data = "hello" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base, .filter = "cat" }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 36, 1, .{});
    defer s.deinit();
    _ = s.step(0);
    s.feed("\r");
    _ = s.step(0);
    try t.expect(m.chosen == null and m.notice != null);
    try s.resize(36, 2);
    _ = s.step(0);
    try t.expect(m.list.h == 1);
    const c = s.renderer.grid.canvas();
    try t.expect(c.get(1, 1).style.attrs.reverse);
    try t.expect(!c.get(4, 1).style.attrs.reverse);
    s.feed("\r");
    try t.expect(std.mem.endsWith(u8, m.chosen.?, "cat.txt"));
}

test "F2 scrolls an escaped path from a filter and restores its selection" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const name = "foo-" ++ "海" ** 16 ++ "👩🏽‍💻.txt";
    try tmp.dir.writeFile(.{ .sub_path = "foo-a", .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = name, .data = "text" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base, .filter = "foo" }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 16, 5, .{});
    defer s.deinit();
    _ = s.step(0);
    s.feed("\x1b[B\x1b[200~\x1b[201~\x1bOQ");
    _ = s.step(0);
    try t.expectEqualStrings(name, m.selected().?.name);
    try t.expect(std.mem.endsWith(u8, m.inspection.?.text, name ++ "\""));
    const start = m.inspection.?.start;
    s.feed("\x1b[C");
    _ = s.step(0);
    try t.expect(m.inspection.?.start > start);
    try t.expect(std.unicode.utf8ValidateSlice(m.inspection.?.text[m.inspection.?.start..]));
    s.feed("\x1b[H\r");
    _ = s.step(0);
    try t.expect(m.chosen == null and m.inspection.?.start == 0);
    s.feed("\x1b[F");
    _ = s.step(0);
    try t.expect(m.inspection.?.start > start);
    for ([_]usize{ 1, 2, 3, 4, 5, 7, 8, 10, 16, 35, 36, 56, 61, 80, 96 }) |w| {
        for ([_]usize{ 1, 2, 3, 5 }) |h| {
            try s.resize(w, h);
            _ = s.step(0);
            s.feed("\x1b[D\x1b[C");
            _ = s.step(0);
            try t.expect(std.unicode.utf8ValidateSlice(m.inspection.?.text[m.inspection.?.start..]));
        }
    }
    s.feed("\x1bOQ");
    _ = s.step(0);
    try t.expect(m.inspection == null and m.editing);
    try t.expectEqualStrings("foo", m.query.text());
    try t.expectEqualStrings(name, m.selected().?.name);
    s.feed("\x1b[200~a\r\x1b[201~\r");
    _ = s.step(0);
    try t.expect(m.chosen == null and m.rejected);
}

test "a one-row preview, a clipping mark or a stale entry cannot confirm a choice" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "cat.txt", .data = "hello" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base, .filter = "cat" }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 36, 1, .{});
    defer s.deinit();
    _ = s.step(0);
    s.feed("\t\r");
    _ = s.step(0);
    try t.expect(m.reading and m.chosen == null);
    try s.resize(3, 5);
    _ = s.step(0);
    s.feed("\t\r");
    _ = s.step(0);
    try t.expect(!m.reading and m.chosen == null);
    try s.resize(96, 6);
    _ = s.step(0);
    try tmp.dir.deleteFile("cat.txt");
    s.feed("\r");
    _ = s.step(0);
    try t.expect(m.chosen == null and m.detail.lines().len == 0);
    try tmp.dir.makeDir("cat.txt");
    s.feed("\r");
    _ = s.step(0);
    try t.expect(m.chosen == null and m.notice != null);
    try t.expectEqualStrings(base, m.dir.path);
    s.feed("\x12\r");
    _ = s.step(0);
    try t.expectEqualStrings(base, m.dir.path);
    try t.expectEqual(.directory, m.selected().?.kind);
    _ = s.press(.enter);
    _ = s.step(0);
    try t.expectEqualStrings("cat.txt", path.basename(m.dir.path));
}

test "a simulated resize leaves the live query, path, details and action targets intact" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const prefix = "record-of-individual-captures-";
    const name = prefix ++ "海" ** 12 ++ ".txt";
    try tmp.dir.writeFile(.{ .sub_path = name, .data = ("abcdefgh" ** 20 ++ "\n") ** 30 });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base, .filter = prefix }, &storage);
    defer m.deinit();
    var dev = layout.Mode{ .requested = false, .size = .{ .w = 160, .h = 48 } };
    defer dev.deinit();
    m.debug = &dev;
    var s = try ui.testing.init(t.allocator, &m, 18, 7, .{});
    defer s.deinit();
    _ = s.step(0);
    const start = m.query.first;
    try t.expect(start > 0 and m.detail.data == null);

    _ = s.press(.f12);
    _ = s.press(.enter);
    _ = s.step(0);
    try t.expect(dev.viewer != null and m.detail.data == null and m.chosen == null);
    try t.expectEqual(start, m.query.first);
    try t.expectEqual(18, m.width);
    try t.expectEqual(160, dev.viewer.?.bounds.w);
    _ = s.press(.escape);
    _ = s.press(.enter);
    _ = s.step(0);
    try t.expect(m.chosen == null and m.editing);
    try t.expectEqual(start, m.query.first);
    _ = s.press(.f2);
    _ = s.press(.end);
    _ = s.step(0);
    const offset = m.inspection.?.start;
    try t.expect(offset > m.inspection.?.basename);
    _ = s.press(.f12);
    _ = s.step(0);
    try t.expectEqualStrings("path", dev.viewer.?.selection().?.id.?);
    try t.expectEqual(offset, m.inspection.?.start);
    _ = s.press(.f12);
    _ = s.step(0);
    try t.expectEqual(offset, m.inspection.?.start);
    _ = s.press(.escape);
    _ = s.press(.tab);
    _ = s.step(0);
    s.feed("\x1b[F\x1b[C");
    _ = s.step(0);
    const row = m.detail.first;
    const col = m.detail.column;
    try t.expect(row > 0 and col > 0);
    _ = s.press(.f12);
    _ = s.step(0);
    try t.expectEqual(row, m.detail.first);
    try t.expectEqual(col, m.detail.column);
    try t.expectEqualStrings("preview", dev.viewer.?.selection().?.id.?);
    _ = s.press(.escape);
    _ = s.step(0);
    try t.expect(m.reading and m.chosen == null);
    try t.expectEqual(row, m.detail.first);
    try t.expectEqual(col, m.detail.column);
}

test "Files recovery notices only activate their own displayed actions on release" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "cat.txt", .data = "ok" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base, .filter = "cat" }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 48, 8, .{});
    defer s.deinit();
    _ = s.step(0);
    _ = m.event(.{ .key = .{ .code = .enter, .mods = .{ .shift = true } } });
    try t.expect(m.chosen == null);
    try tmp.dir.deleteFile("cat.txt");
    _ = s.press(.enter);
    _ = s.step(0);
    try s.expectContains("Entry gone");
    try s.expectContains("Ctrl+R Reload");
    s.feed("\x1b[<0;44;8M");
    _ = s.step(0);
    try t.expect(m.count == 1 and m.notice == .gone);
    s.feed("\x1b[<0;1;8m");
    _ = s.step(0);
    try t.expect(m.count == 1 and m.notice == .gone);
    s.click(43, 7);
    _ = s.step(0);
    try t.expect(m.count == 0 and m.notice == null and m.editing);
    s.paste("x\nq");
    _ = s.step(0);
    try s.expectContains("Paste rejected");
    try s.expectContains("Esc Clear");
    s.click(43, 7);
    _ = s.step(0);
    try t.expect(m.notice == null and !m.editing and m.query.text().len == 0);
}

test "Files help follows the current view, keeps a literal question mark and never chooses a hidden row" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "notes.txt", .data = "first\nsecond\nthird\nfourth\nfifth\n" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 24, 6, .{ .mode = .mono });
    defer s.deinit();
    _ = s.step(0);
    s.feed("?");
    _ = s.step(0);
    try s.expectContains("Files help");
    try s.expectContains("choose path");
    _ = s.press(.end);
    _ = s.step(0);
    try s.expectContains("Wheel");
    _ = s.press(.escape);
    _ = s.press(.enter);
    try t.expect(!s.finished() and m.chosen == null);
    _ = s.step(0);
    s.feed("/note?");
    _ = s.step(0);
    try t.expectEqualStrings("note?", m.query.text());
    try t.expect(!m.help);
    _ = s.press(.f1);
    _ = s.step(0);
    try s.expectContains("Filter keys");
    s.feed("\r");
    try t.expect(m.help and m.editing and !s.finished());
    _ = s.press(.f1);
    _ = s.step(0);
    try t.expect(!m.help and m.editing);
    try t.expectEqualStrings("note?", m.query.text());
    _ = s.press(.backspace);
    _ = s.press(.tab);
    _ = s.step(0);
    try t.expect(m.reading and m.editing);
    _ = s.press(.down);
    _ = s.step(0);
    const first = m.detail.first;
    _ = s.press(.f1);
    _ = s.step(0);
    try s.expectContains("Preview keys");
    _ = s.press(.end);
    _ = s.step(0);
    _ = s.press(.escape);
    _ = s.step(0);
    try t.expect(m.reading and m.editing);
    try t.expectEqual(first, m.detail.first);
    try t.expectEqualStrings("note", m.query.text());
}

test "Files multi uses live targets and requires a fresh review after removing a mark" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]Text{ "alpha", "beta" }) |name| try tmp.dir.writeFile(.{ .sub_path = name, .data = "" });
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    var storage: [cli.max_filter]u8 = undefined;
    var m = try Model.init(t.allocator, .{ .path = base, .multi = true }, &storage);
    defer m.deinit();
    var s = try ui.testing.init(t.allocator, &m, 48, 9, .{});
    defer s.deinit();
    _ = s.step(0);
    s.click(1, 1);
    _ = s.step(0);
    try s.expectContains("[x]");
    s.click(1, 2);
    _ = s.step(0);
    try s.expectContains("Review 2");
    try s.clickId(&m.footer, .review);
    _ = s.press(.enter);
    try t.expect(!m.marks.confirmed);
    _ = s.step(0);
    try s.expectContains("Review paths");
    s.click(2, 1);
    _ = s.step(0);
    try s.clickId(&m.footer, .remove);
    _ = s.press(.enter);
    try t.expect(!m.marks.confirmed);
    _ = s.step(0);
    try t.expectEqual(@as(usize, 1), m.marks.count());
    try t.expectEqualStrings("beta", path.basename(m.marks.entries.items[0].raw));
    try s.clickId(&m.footer, .send);
    try t.expect(m.marks.confirmed);
}

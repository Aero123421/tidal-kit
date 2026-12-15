//! Table interaction is independent of the terminal and the CSV reader.
const std = @import("std");
const ui = @import("tidal");
const Table = @import("sheet_table.zig");
const Worker = @import("sheet_worker.zig");
const Find = @import("sheet_find.zig");
const Search = @import("sheet_search.zig");
const sun = @import("sheet_sun.zig");
const paint = @import("sheet_paint.zig");

const View = @This();
const Grid = ui.DataGrid;
const Event = ui.input.Event;
const Action = ui.app.Action;
const Text = []const u8;

pub const Command = enum {
    enter,
    inspect,
    match,
    go,
    find,
    next,
    previous,
    sort,
    restore,
    freeze,
    help,
    quit,
    back,
    toggle,

    // Use the same guards and actions for a released hint and its key.
    fn event(self: Command) Event {
        return .{ .key = switch (self) {
            .enter => .{ .code = .enter },
            .back => .{ .code = .escape },
            .toggle => .{ .code = .tab },
            else => .{ .code = .char, .cp = switch (self) {
                .inspect => ' ',
                .match => 'm',
                .go => 'g',
                .find => '/',
                .next => 'n',
                .previous => 'N',
                .sort => 's',
                .restore => 'r',
                .freeze => 'f',
                .help => '?',
                .quit => 'q',
                else => unreachable,
            } },
        } };
    }
};
pub const Footer = ui.hints.Controller(Command);

pub const Storage = struct {
    cell: [Table.field_limit]u8 = undefined,
    // One preview row plus odd-width centering and ellipsis detection.
    preview: [(paint.max_width + 2) * ui.unicode.max_glyph_bytes]u8 = undefined,
    address: [128]u8 = undefined,
    query: [2 * Find.Query.capacity]u8 = undefined,
    prompt_error: [48]u8 = undefined,
    // More than 64 columns cannot all fit in the 172-cell working area.
    tracks: [64]ui.layout.TrackSpec = undefined,
};
pub const Options = struct {
    sample: bool = false,
    emit: bool = false,
    name: Text = "",
    sort: ?Grid.Sort = null,
    area: ?Table.Area = null,
};

grid: Grid,
table: *Table,
storage: *Storage,
worker: ?*Worker,
sky: sun.Sky,
options: Options,
prompt: ui.Field,
search: Search,
preview: @import("sheet_preview.zig") = .{},
mode: enum { grid, location, help, details, find, searching, results } = .grid,
scroll: ui.virtual.Viewport = .{},
line_count: usize = 0,
screen_rows: usize = 0,
raw: bool = false,
notice: Text = "",
generation: u64 = 0,
pending: ?Worker.Request = null,
unseen: bool = false,
manual: bool = false,
fitted: usize = 0,
accepted: bool = false,
export_visible: bool = false,
footer: Footer = .{},
alignments: [Grid.max_columns]ui.widgets.Align,
viewport: ui.Rect = .{},
detail_bounds: ui.Rect = .{},

pub fn init(a: std.mem.Allocator, table: *Table, storage: *Storage, worker: ?*Worker, options: Options) !View {
    const n = table.data.column_count;
    var widths: [Grid.max_columns]u32 = @splat(5);
    var alignments: [Grid.max_columns]ui.widgets.Align = @splat(.left);
    if (options.sample) {
        widths[0] = 15;
    } else {
        // Measure once. Sorting and resizing must not undo a manual width.
        for (widths[0..n], 0..) |*w, j| {
            const name = table.heading(j, &storage.cell);
            const head = visibleWidth(name) + 1;
            var numeric = !identifier(name);
            var seen = false;
            var largest: u32 = 0;
            var second: u32 = 0;
            for (0..@min(64, table.order.len())) |i| {
                const text = table.value(i, j, &storage.cell) orelse continue;
                const width = visibleWidth(text);
                second = @max(second, @min(largest, width));
                largest = @max(largest, width);
                if (!numeric) continue;
                const value = std.mem.trim(u8, text, &std.ascii.whitespace);
                if (value.len == 0) continue;
                seen = true;
                // Preserve leading zeros on identifiers. Width sampling never
                // affects the full-column sort or the numeric range summary.
                numeric = value.len <= 128 and !(value.len > 1 and value[0] == '0' and std.ascii.isDigit(value[1])) and
                    Table.Order.number(value) != null;
            }
            if (numeric and seen) alignments[j] = .right;
            // A single long note gets a preview, not the entire viewport.
            const limit = @min(24, @max(10, second + 3));
            w.* = @max(4, @min(16, head), @min(largest, limit));
            if (n <= storage.tracks.len) storage.tracks[j] = .{
                .min = w.*,
                .max = @max(w.*, head, largest),
            };
        }
    }
    var grid = try Grid.init(table.order.len(), widths[0..n], @intFromBool(n > 1));
    _ = grid.setSort(options.sort);
    if (options.area) |area| {
        try area.apply(&grid);
    } else if (options.sample and options.sort == null) {
        _ = grid.select(.{ .row = 2, .column = 4 }, false);
    }
    return .{
        .grid = grid,
        .alignments = alignments,
        .storage = storage,
        .table = table,
        .options = options,
        .worker = worker,
        .sky = sun.Sky.init(a),
        .prompt = ui.Field.init(&storage.address),
        .search = .{ .field = ui.Field.init(&storage.query) },
    };
}

fn identifier(name: Text) bool {
    const field = std.mem.trim(u8, name, &std.ascii.whitespace);
    const start = if (std.mem.lastIndexOfAny(u8, field, " _-")) |i| i + 1 else 0;
    for ([_]Text{ "id", "code", "zip", "sku" }) |suffix| {
        if (std.ascii.eqlIgnoreCase(field[start..], suffix)) return true;
    }
    return false;
}

fn visibleWidth(text: Text) u32 {
    var tail = text;
    var cells: u32 = 0;
    while (ui.unicode.next(tail)) |glyph| {
        cells += glyph.width;
        if (cells >= paint.max_width) return paint.max_width;
        tail = tail[glyph.len..];
    }
    return cells;
}

pub fn deinit(self: *View) void {
    self.preview.clear();
    self.search.accept();
    self.sky.deinit();
}

fn never(_: void) bool {
    return false;
}

fn request(self: *View, operation: Worker.Request) void {
    self.generation +%= 1;
    var req = operation;
    req.id = self.generation;
    self.footer.invalidate();
    self.pending = req;
    self.notice = "";
    if (self.worker) |worker| return worker.submit(req);
    const table = self.table;
    const result = req.run(table.data.allocator, &table.data, table.header, {}, never) catch |err| {
        self.receive(.{ .request = req, .failure = err });
        return;
    };
    self.receive(result);
}

pub fn receive(self: *View, result: Worker.Result) void {
    if (self.pending == null or self.pending.?.id != result.request.id) {
        Worker.Result.dispose({}, result);
        return;
    }
    self.footer.invalidate();
    self.pending = null;
    self.unseen = true;
    if (result.request.search != null) {
        if (result.hits) |hits| {
            if (hits.count != 0) {
                self.search.show(&self.grid, hits);
                self.mode = .results;
                return;
            }
            hits.deinit();
        }
        self.search.restore(&self.grid);
        self.mode = .find;
        self.search.feedback = if (result.failure != null) .failed else .missing;
        return;
    }
    const next = result.order orelse {
        self.notice = "Sort failed. Original view retained";
        return;
    };
    // A selection is a rectangle in the displayed order. Across a sort
    // follow the active source record and start a fresh range there.
    _ = self.grid.setSort(result.request.sort);
    if (self.grid.selected()) |at| {
        const row = next.index(self.table.order.source(at.row)).?;
        _ = self.grid.select(.{ .row = row, .column = at.column }, false);
    }
    self.table.order.deinit();
    self.table.order = next;
}

pub fn onWake(self: *View) Action {
    const worker = self.worker orelse return .ignore;
    const msg = worker.take() orelse return .ignore;
    self.receive(msg);
    return .redraw;
}

fn unknownColumn(self: *View) ?Text {
    // Keep the editor intact so the user can repair either endpoint.
    var parts = std.mem.splitScalar(u8, std.mem.trim(u8, self.prompt.value(), " \t"), ':');
    while (parts.next()) |part| {
        var n: usize = 0;
        while (n < part.len and std.ascii.isAlphabetic(part[n])) n += 1;
        if (n == 0 or n > 2) continue;
        const column = Table.parseColumn(part[0..n]) catch Grid.max_columns;
        if (column >= self.grid.columns)
            return std.fmt.bufPrint(&self.storage.prompt_error, "Unknown column {s}", .{part[0..n]}) catch unreachable;
    }
    return null;
}

fn promptEvent(self: *View, ev: Event) Action {
    switch (self.prompt.handle(ev)) {
        .ignored => return .ignore,
        .rejected => self.notice = "Invalid input",
        .submitted => {
            const area = Table.parseArea(self.prompt.value()) catch {
                self.notice = self.unknownColumn() orelse "Use B2 or B2:D8";
                return .redraw;
            };
            area.apply(&self.grid) catch {
                self.notice = self.unknownColumn() orelse std.fmt.bufPrint(&self.storage.prompt_error, "Use rows 1 to {d}", .{self.grid.rows}) catch unreachable;
                return .redraw;
            };
            self.close();
        },
        .cancelled => self.close(),
        .edited => self.notice = "",
        .moved => {},
    }
    return .redraw;
}

fn isFind(key: ui.input.Key) bool {
    if (key.code != .char or key.mods.alt) return false;
    return if (key.mods.ctrl) key.cp == 'f' else key.cp == '/';
}

fn beginFind(self: *View) void {
    self.search.begin(&self.grid);
    self.mode = .find;
    self.notice = "";
    self.unseen = true;
}

fn cancelFind(self: *View) Action {
    if (self.pending != null) {
        self.pending = null;
        if (self.worker) |w| w.cancel();
    }
    self.search.restore(&self.grid);
    self.search.accept();
    self.close();
    return .redraw;
}

fn findEvent(self: *View, ev: Event) Action {
    if (self.mode == .searching) {
        if (ev != .key) return .ignore;
        if (ev.key.code == .escape) return self.cancelFind();
        if (ev.key.code == .char and ev.key.cp == 'q' and !ev.key.mods.ctrl and !ev.key.mods.alt) return .quit;
        return .ignore;
    }
    const field = &self.search.field;
    switch (field.handle(ev)) {
        .ignored => return .ignore,
        .rejected, .edited => self.search.feedback = .none,
        .submitted => {
            const query = Find.Query.init(field.value()) catch {
                self.search.feedback = .empty;
                return .redraw;
            };
            self.mode = .searching;
            self.request(.{ .search = .{ .order = self.table.order, .query = query } });
        },
        .cancelled => return self.cancelFind(),
        .moved => {},
    }
    return .redraw;
}

/// Only ordinary grid navigation falls through. A result needs an actual
/// paint before selection. Selection itself can never submit to stdout.
fn resultEvent(self: *View, ev: Event) ?Action {
    if (ev == .key) {
        const k = ev.key;
        if (k.code == .escape) return self.cancelFind();
        if (isFind(k)) {
            self.beginFind();
            return .redraw;
        }
        if (k.code == .char and !k.mods.alt and !k.mods.ctrl) {
            switch (k.cp) {
                'q' => return .quit,
                'n', 'N' => {
                    self.search.step(&self.grid, k.cp == 'N' or k.mods.shift);
                    self.footer.invalidate();
                    return .redraw;
                },
                '?' => {
                    self.mode = .help;
                    return .redraw;
                },
                'g', 's', 'f', 'r', '+', '-', ' ' => {},
                else => return .ignore,
            }
        } else if (k.code == .f1) {
            self.mode = .help;
            return .redraw;
        } else switch (k.code) {
            .enter, .up, .down, .left, .right, .home, .end, .page_up, .page_down => {},
            else => return .ignore,
        }
    } else if (ev != .mouse or ev.mouse.kind != .press) return .ignore;
    if (!self.search.shown or self.unseen) return .ignore;
    if (ev == .key and ev.key.code == .char and ev.key.cp == ' ') {
        if (!ev.key.activates()) return .ignore;
        self.showDetails();
        return .redraw;
    }
    if (ev == .key and ev.key.code == .enter) {
        if (!ev.key.activates()) return .ignore;
        self.search.accept();
        self.close();
        return .redraw;
    }
    // Let DataGrid decide whether the event actually moves the cursor,
    // starts a drag or requests a sort before leaving the preview.
    return null;
}

fn close(self: *View) void {
    self.preview.clear();
    self.mode = if (self.search.hits != null) .results else .grid;
    self.scroll = .{};
    self.notice = "";
    self.raw = false;
    self.unseen = true;
}

fn modalEvent(self: *View, ev: Event) Action {
    if (ev == .mouse) {
        const m = ev.mouse;
        const pane = self.detail_bounds;
        if (m.x < pane.x or m.x >= pane.x + pane.w or m.y < pane.y or m.y >= pane.y + pane.h) return .ignore;
    }
    const old_first = self.scroll.first;
    if (self.scroll.handle(ev, self.line_count, self.screen_rows)) {
        if (old_first != self.scroll.first) self.preview.scrolled(self.scroll.first);
        return .redraw;
    }
    if (ev != .key) return .ignore;
    if (self.mode == .details and self.preview.hit != null and ev.key.code == .char and
        ev.key.cp == 'm' and !ev.key.mods.ctrl and !ev.key.mods.alt)
    {
        // Resume following the match on this draw and future reflows.
        self.preview.top_byte = null;
        return .redraw;
    }
    if (self.mode == .details and ev.key.code == .tab) {
        self.raw = !self.raw;
        self.preview.clear();
        self.scroll = .{};
    } else self.close();
    return .redraw;
}

fn showDetails(self: *View) void {
    if (self.grid.rows == 0) return;
    self.mode = .details;
    self.scroll = .{};
}

pub fn event(self: *View, ev: Event) Action {
    // A drag that began in the grid belongs there, even over a footer key.
    const before = self.mode;
    defer if (self.mode != before) {
        self.footer.invalidate();
        // A press that accepts a match may also start a new grid selection.
        if (!(before == .results and self.mode == .grid)) _ = self.grid.cancelDrag();
    };
    if (ev == .mouse and !self.footer.focused) return .ignore;
    if (ev == .mouse and self.grid.dragging()) return self.dispatch(ev);
    if (ev == .mouse and self.mode == .find and self.search.field.dragging()) return self.dispatch(ev);
    const result = self.footer.handle(ev);
    if (result.activated) |id| {
        const action = self.dispatch(id.event());
        return if (action == .quit) .quit else .redraw;
    }
    if (result.consumed) return if (result.redraw) .redraw else .ignore;
    const action = self.dispatch(ev);
    return if (action == .ignore and result.redraw) .redraw else action;
}

fn dispatch(self: *View, ev: Event) Action {
    switch (self.mode) {
        .location => return self.promptEvent(ev),
        .find, .searching => return self.findEvent(ev),
        .results => if (self.resultEvent(ev)) |action| return action,
        .help, .details => return self.modalEvent(ev),
        .grid => {},
    }
    if (ev == .key and ev.key.code == .char and ev.key.cp == 'q' and !ev.key.mods.alt and !ev.key.mods.ctrl) return .quit;
    if (self.unseen and ev == .mouse and !self.grid.dragging()) return .ignore;
    if (ev == .key and isFind(ev.key)) {
        if (self.pending != null or self.grid.rows == 0) return .ignore;
        self.beginFind();
        return .redraw;
    }
    if (ev == .key and self.grid.dragging() and
        (ev.key.code == .f1 or ev.key.code == .enter or
            (ev.key.code == .char and (ev.key.cp == '?' or ev.key.cp == 'g' or ev.key.cp == ' '))))
    {
        _ = self.grid.cancelDrag();
        if (ev.key.code == .enter) return .redraw;
    }
    // A pending sort owns Esc even if the user extended a selection.
    if (ev == .key and ev.key.code == .escape and self.pending != null and !self.grid.dragging()) {
        self.footer.invalidate();
        self.pending = null;
        if (self.worker) |w| w.cancel();
        self.notice = "Sort cancelled";
        return .redraw;
    }
    if (ev == .key or (ev == .mouse and ev.mouse.kind == .press)) self.notice = "";
    const result = self.grid.handle(ev);
    if (self.mode == .results) {
        switch (result) {
            .ignored => {
                if (ev != .key or ev.key.code != .char) return .ignore;
                switch (ev.key.cp) {
                    'g', 'f', 'r', '+', '-' => {},
                    else => return .ignore,
                }
            },
            .handled, .activate => return .ignore,
            .changed, .sort, .resized => {},
        }
        self.search.accept();
        self.close();
    }
    switch (result) {
        .handled => return .ignore,
        .changed => return .redraw,
        .sort => |sort| self.request(.{ .sort = sort }),
        .resized => self.manual = true,
        .activate => {
            if (self.pending != null or self.unseen) return .ignore;
            if (self.options.emit) {
                if (!self.export_visible) {
                    self.notice = "Resize to export";
                    return .redraw;
                }
                // An End/Enter burst may cross the edge of the painted table.
                // Show the new record before sending it down the pipe.
                if (self.grid.cursorBounds() == null) {
                    self.notice = "Review, then Enter";
                    return .redraw;
                }
                self.accepted = true;
                return .quit;
            }
            self.showDetails();
        },
        .ignored => {
            if (ev != .key or ev.key.mods.alt or ev.key.mods.ctrl) return .ignore;
            switch (ev.key.code) {
                .escape => return .quit,
                .f1 => self.mode = .help,
                .char => switch (ev.key.cp) {
                    '?' => self.mode = .help,
                    ' ' => self.showDetails(),
                    'g' => {
                        if (self.pending != null or self.grid.rows == 0) return .ignore;
                        _ = self.prompt.set("");
                        self.mode = .location;
                    },
                    'f' => _ = self.grid.freeze(if (self.grid.frozen == 0) 1 else 0),
                    'r' => self.request(.{}),
                    '-', '+' => {
                        const code: ui.input.Code = if (ev.key.cp == '-') .left else .right;
                        if (self.grid.handle(.{ .key = .{ .code = code, .mods = .{ .alt = true } } }) == .resized) self.manual = true;
                    },
                    else => return .ignore,
                },
                else => return .ignore,
            }
        },
    }
    return .redraw;
}

pub fn draw(self: *View, c: ui.Canvas, frame: ui.app.Frame) void {
    const bounds = ui.data.area(c);
    if (!std.meta.eql(self.viewport, bounds)) {
        self.footer.invalidate();
        _ = self.grid.cancelDrag();
        self.viewport = bounds;
    }
    self.export_visible = false;
    self.search.shown = false;
    paint.draw(self, c, frame);
    if (self.mode == .grid or self.mode == .results) self.unseen = false;
}

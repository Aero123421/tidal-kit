//! Table interaction is independent of the terminal and the CSV reader.
const std = @import("std");
const ui = @import("tidal");
const Table = @import("sheet_table.zig");
const Worker = @import("sheet_worker.zig");
const sun = @import("sheet_sun.zig");
const paint = @import("sheet_paint.zig");

const View = @This();
const Grid = ui.DataGrid;
const Event = ui.input.Event;
const Action = ui.app.Action;
const Text = []const u8;

pub const Storage = struct {
    cell: [Table.field_limit]u8 = undefined,
    // One preview row plus odd-width centering and ellipsis detection.
    preview: [(paint.max_width + 2) * ui.unicode.max_glyph_bytes]u8 = undefined,
    address: [128]u8 = undefined,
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
mode: enum { grid, location, help, details } = .grid,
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

pub fn init(a: std.mem.Allocator, table: *Table, storage: *Storage, worker: ?*Worker, options: Options) !View {
    const n = table.data.column_count;
    var widths: [Grid.max_columns]u32 = @splat(5);
    if (!options.sample) {
        // Sample only a bounded prefix. Long fields stay available through
        // Space, with their actual decoded and quoted representations.
        for (widths[0..n], 0..) |*w, j| {
            w.* = @max(5, visibleWidth(table.heading(j, &storage.cell)) + 2);
            for (0..@min(32, table.order.len())) |i| {
                const text = table.value(i, j, &storage.cell) orelse continue;
                w.* = @max(w.*, visibleWidth(text));
            }
        }
    } else widths[0] = 15;
    var grid = try Grid.init(table.order.len(), widths[0..n], @intFromBool(n > 1));
    _ = grid.setSort(options.sort);
    if (options.area) |area| {
        try area.apply(&grid);
    } else if (options.sample and options.sort == null) {
        _ = grid.select(.{ .row = 2, .column = 4 }, false);
    }
    return .{
        .grid = grid,
        .storage = storage,
        .table = table,
        .options = options,
        .worker = worker,
        .sky = sun.Sky.init(a),
        .prompt = ui.Field.init(&storage.address),
    };
}

fn visibleWidth(text: Text) u32 {
    var tail = text;
    var cells: u32 = 0;
    while (ui.unicode.next(tail)) |glyph| {
        cells += glyph.width;
        if (cells >= 26) return 26;
        tail = tail[glyph.len..];
    }
    return cells;
}

pub fn deinit(self: *View) void {
    self.sky.deinit();
}

fn never(_: void) bool {
    return false;
}

fn request(self: *View, sort: ?Grid.Sort) void {
    self.generation +%= 1;
    const req = Worker.Request{ .sort = sort, .id = self.generation };
    self.pending = req;
    self.notice = "";
    if (self.worker) |worker| return worker.submit(req);
    const table = self.table;
    const order = Table.Order.build(table.data.allocator, &table.data, table.header, sort, {}, never) catch |err| {
        self.receive(.{ .request = req, .failure = err });
        return;
    };
    self.receive(.{ .request = req, .order = order });
}

pub fn receive(self: *View, result: Worker.Result) void {
    if (self.pending == null or self.pending.?.id != result.request.id) {
        Worker.Result.dispose({}, result);
        return;
    }
    self.pending = null;
    self.unseen = true;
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

fn promptEvent(self: *View, ev: Event) Action {
    switch (self.prompt.handle(ev)) {
        .ignored => return .ignore,
        .rejected => self.notice = "Invalid input",
        .submitted => {
            const area = Table.parseArea(self.prompt.value()) catch {
                self.notice = "Use B2 or B2:D8";
                return .redraw;
            };
            area.apply(&self.grid) catch {
                self.notice = "Outside this table";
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

fn close(self: *View) void {
    self.mode = .grid;
    self.scroll = .{};
    self.notice = "";
    self.raw = false;
    self.unseen = true;
}

fn modalEvent(self: *View, ev: Event) Action {
    if (self.scroll.handle(ev, self.line_count, self.screen_rows)) return .redraw;
    if (ev != .key and !(ev == .mouse and ev.mouse.kind == .press)) return .ignore;
    if (self.mode == .details and ev == .key and ev.key.code == .tab) {
        self.raw = !self.raw;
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
    switch (self.mode) {
        .location => return self.promptEvent(ev),
        .help, .details => return self.modalEvent(ev),
        .grid => {},
    }
    if (ev == .key and ev.key.code == .char and ev.key.cp == 'q' and !ev.key.mods.alt and !ev.key.mods.ctrl) return .quit;
    if (self.unseen and ev == .mouse) return .ignore;
    if (ev == .key or (ev == .mouse and ev.mouse.kind == .press)) self.notice = "";
    switch (self.grid.handle(ev)) {
        .handled => return .ignore,
        .changed => return .redraw,
        .sort => |sort| self.request(sort),
        .resized => self.manual = true,
        .activate => {
            if (self.pending != null or self.unseen) return .ignore;
            if (self.options.emit) {
                self.accepted = true;
                return .quit;
            }
            self.showDetails();
        },
        .ignored => {
            if (ev != .key or ev.key.mods.alt or ev.key.mods.ctrl) return .ignore;
            switch (ev.key.code) {
                .escape => {
                    if (self.pending != null) {
                        self.pending = null;
                        if (self.worker) |w| w.submit(.{ .id = self.generation, .sort = null });
                        self.notice = "Sort cancelled";
                    } else return .quit;
                },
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
                    'r' => self.request(null),
                    '-', '+' => {
                        const code: ui.input.Code = if (ev.key.cp == '-') .left else .right;
                        const result = self.grid.handle(.{ .key = .{ .code = code, .mods = .{ .alt = true } } });
                        if (result == .resized) self.manual = true;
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
    paint.draw(self, c, frame);
    if (self.mode == .grid) self.unseen = false;
}

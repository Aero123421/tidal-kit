const std = @import("std");
const t = @import("tidal");
const c = t.c;

const has_workspace = @hasDecl(c, "tidal_workspace_split");

const Jobs = struct {
    workspace: bool = false,
    list: t.VirtualList = .init(100_000),
    choice: ?usize = null,

    pub fn update(self: *Jobs, input: t.App.Input) !t.App.Action {
        const e = switch (input) {
            .tick => return .keep,
            .event => |event| event,
        };
        if (e.kind == c.TIDAL_KEY and e.mods == 0) switch (e.code) {
            c.TIDAL_KEY_ESCAPE => return .quit,
            c.TIDAL_KEY_ENTER => {
                self.choice = self.list.selected();
                return .quit;
            },
            else => {},
        };
        return if (self.list.update(e)) .redraw else .keep;
    }

    pub fn draw(self: *Jobs, canvas: t.Canvas) !void {
        if (self.workspace) return self.drawWorkspace(canvas);
        canvas.clear(0);
        const top: u32 = @intFromBool(canvas.h > 1);
        if (top != 0) {
            var buf: [96]u8 = undefined;
            const title = try std.fmt.bufPrint(&buf, "Jobs   {d} / {d}   Enter print   Esc cancel", .{ self.list.selected().? + 1, self.list.len });
            _ = try canvas.text(0, 0, title, .{ .attrs = c.TIDAL_BOLD });
        }
        try self.list.draw(canvas, .{ .x = 0, .y = top, .w = canvas.w, .h = canvas.h - top }, {}, paint);
    }

    // The same VirtualList owns navigation and hit testing in both layouts.
    fn drawWorkspace(self: *Jobs, canvas: t.Canvas) !void {
        if (!has_workspace) return error.WorkspaceUnavailable;
        var system = c.tidal_system{ .density = c.TIDAL_SPACIOUS, .flags = c.TIDAL_USE_THEME | c.TIDAL_USE_GAP, .gap_cells = 4 };
        if (c.tidal_theme_preset(c.TIDAL_PRESET_PAPER, &system.theme) != 1) return error.InvalidTheme;
        canvas.clear(@intCast(system.theme.bg));
        const area = c.tidal_rect{ .w = canvas.w, .h = canvas.h };
        var panes: c.tidal_workspace = undefined;
        if (c.tidal_workspace_split(&area, &system, null, &panes) != 1) return error.InvalidLayout;
        try self.list.draw(canvas, panes.list, &system, paintJob);
        if (panes.has_detail != 0) {
            var inside: c.tidal_rect = undefined;
            if (c.tidal_workspace_panel(canvas.ctx, &panes.detail, &system, "Preview", 7, &inside) != 1) return error.InvalidLayout;
            var buf: [64]u8 = undefined;
            const label = try jobName(&buf, self.list.selected().?);
            const title = c.tidal_heading{ .title = label.ptr, .title_len = @intCast(label.len), .inset = 0 };
            if (c.tidal_workspace_heading(canvas.ctx, &inside, &system, &title) != 1) return error.InvalidLayout;
            if (inside.h >= 2) {
                var footer: c.tidal_style = undefined;
                if (c.tidal_system_style(&system, c.TIDAL_PART_FOOTER, 0, &footer) != 1) return error.InvalidTheme;
                _ = try canvas.text(inside.x, inside.y + inside.h - 1, "Enter print ID   Esc cancel", .{
                    .fg = @intCast(footer.fg),
                    .bg = @intCast(footer.bg),
                    .attrs = footer.attrs,
                });
            }
        }
    }

    fn jobName(buf: []u8, index: usize) ![]const u8 {
        return std.fmt.bufPrint(buf, "notes-東京テ\u{3099}モ-{d}.txt", .{index + 1});
    }

    fn paintJob(system: *const c.tidal_system, row: t.VirtualList.Row, index: usize, selected: bool) !void {
        var buf: [64]u8 = undefined;
        const label = try jobName(&buf, index);
        const status: []const u8 = if (index % 3 == 0) "running" else "queued";
        const item = c.tidal_row{
            .label = label.ptr,
            .label_len = @intCast(label.len),
            .meta = status.ptr,
            .meta_len = @intCast(status.len),
            .minimum = 12,
            .state = if (selected) c.TIDAL_STATE_SELECTED | c.TIDAL_STATE_FOCUSED else 0,
            // End just before the combining dakuten. The painter keeps it with テ.
            .match_start = "notes-東".len,
            .match_end = "notes-東京テ".len,
        };
        var layout: c.tidal_row_layout = undefined;
        if (c.tidal_workspace_row(row.canvas.ctx, &row.area, system, &item, &layout) != 1) return error.InvalidLayout;
    }

    fn paint(_: void, row: t.VirtualList.Row, index: usize, selected: bool) !void {
        var buf: [64]u8 = undefined;
        const label = try std.fmt.bufPrint(&buf, "{s} #{d}   {s}", .{ if (selected) ">" else " ", index + 1, if (index % 3 == 0) "running" else "queued" });
        _ = try row.text(label, .{ .fg = if (selected) 0x80ffff else 0xbbccdd });
    }
};

pub fn main(init: std.process.Init) !void {
    var model = Jobs{};
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.skip();
    if (args.next()) |arg| {
        if (!std.mem.eql(u8, arg, "--workspace")) return error.Usage;
        if (!has_workspace) {
            std.process.fatal("Jobs --workspace needs a newer Tidal SDK. Pass -Dsdk with matching headers and library.", .{});
        }
        model.workspace = true;
        if (args.next()) |option| {
            if (!std.mem.eql(u8, option, "--snapshot") or args.next() != null) return error.Usage;
            const canvas = try t.Canvas.init(80, 6);
            defer canvas.deinit();
            try model.draw(canvas);
            var buf: [4096]u8 = undefined;
            return std.Io.File.stdout().writeStreamingAll(init.io, try canvas.snapshot(&buf));
        }
    }
    try t.App.run(.{ .standalone = true, .controlling_tty = true, .mouse = true }, &model);
    if (model.choice) |index| {
        var buf: [32]u8 = undefined;
        const id = try std.fmt.bufPrint(&buf, "#{d}\n", .{index + 1});
        try std.Io.File.stdout().writeStreamingAll(init.io, id);
    }
}

test "page movement, click before redraw, resizing and selection" {
    var model = Jobs{};
    var screen = try t.TestScreen(Jobs).init(&model, 40, 5);
    defer screen.deinit();
    try std.testing.expect(try screen.step());
    try screen.feed("\x1b[6~");
    try std.testing.expectEqual(4, model.list.selected().?);
    try screen.feed("\x1b[<0;1;3M");
    try std.testing.expectEqual(1, model.list.selected().?);
    try screen.feed("\x1b[F");
    try screen.resize(20, 3);
    try std.testing.expect(try screen.step());
    var buf: [128]u8 = undefined;
    try std.testing.expect(std.mem.find(u8, try screen.snapshot(&buf), "> #100000") != null);
    try screen.feed("\x1b[200~\r\x1b[201~");
    try std.testing.expect(!screen.finished);
    try screen.feed("\r");
    try std.testing.expectEqual(99_999, model.choice.?);
}

test "huge collections, clipping, empty ranges and callback failures" {
    const Recorder = struct {
        count: usize = 0,
        fail: bool = false,

        fn paint(self: *@This(), row: t.VirtualList.Row, _: usize, selected: bool) !void {
            self.count += 1;
            if (self.fail) return error.RowFailed;
            _ = try row.text(if (selected) "海!" else "123", .{});
        }
    };
    const canvas = try t.Canvas.init(5, 3);
    defer canvas.deinit();
    const area = c.tidal_rect{ .x = 1, .y = 1, .w = 2, .h = 100 };
    const click = t.Event{ .kind = c.TIDAL_MOUSE, .code = c.TIDAL_MOUSE_LEFT, .cp = c.TIDAL_MOUSE_PRESS, .x = 1, .y = 1 };
    const max = std.math.maxInt(usize);
    var list = t.VirtualList.init(max);
    var recorder = Recorder{};
    try std.testing.expect(list.select(max));
    try list.draw(canvas, area, &recorder, Recorder.paint);
    try std.testing.expectEqual(2, recorder.count);
    try std.testing.expectEqual(max - 2, list.visible().start);
    try std.testing.expectEqual(max, list.visible().end);
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("     \n 12  \n 海  ", try canvas.snapshot(&buf));
    try std.testing.expect(list.update(click));
    try std.testing.expectEqual(max - 2, list.selected().?);
    list.setLen(3);
    try std.testing.expectEqual(2, list.selected().?);
    try std.testing.expect(!list.update(click));
    try list.draw(canvas, area, &recorder, Recorder.paint);
    recorder.fail = true;
    try std.testing.expectError(error.RowFailed, list.draw(canvas, area, &recorder, Recorder.paint));
    try std.testing.expect(!list.update(click));
    list.setLen(0);
    try list.draw(canvas, area, &recorder, Recorder.paint);
    try std.testing.expect(list.selected() == null);
    list.setLen(10);
    try list.draw(canvas, .{ .x = std.math.maxInt(u32), .y = 1, .w = 10, .h = 3 }, &recorder, Recorder.paint);
    try std.testing.expectEqual(0, list.visible().end);
}

test "workspace adds a preview at 80 columns and preserves the clipped Japanese match" {
    var model = Jobs{ .workspace = true };
    var canvas = try t.Canvas.init(79, 5);
    defer canvas.deinit();
    if (!has_workspace) {
        try std.testing.expectError(error.WorkspaceUnavailable, model.draw(canvas));
        return;
    }
    try model.draw(canvas);
    try std.testing.expectEqual(79, model.list.area.w);
    try canvas.resize(80, 5);
    try model.draw(canvas);
    try std.testing.expectEqual(32, model.list.area.w);
    var cell: [14]u32 = undefined;
    // The preview follows the 32-cell list and four-cell gap.
    try std.testing.expect(c.tidal_cell_at(canvas.ctx, 36, 0, &cell) == 1);
    try std.testing.expectEqual('╭', std.mem.littleToNative(u32, cell[0]));
    try std.testing.expect(c.tidal_cell_at(canvas.ctx, 37, 1, &cell) == 1);
    try std.testing.expectEqual('n', std.mem.littleToNative(u32, cell[0]));
    try canvas.resize(13, 5);
    try model.draw(canvas);
    try std.testing.expect(c.tidal_cell_at(canvas.ctx, 7, 0, &cell) == 1);
    try std.testing.expectEqual('テ', std.mem.littleToNative(u32, cell[0]));
    try std.testing.expectEqual(0x3099, std.mem.littleToNative(u32, cell[1]));
    try std.testing.expectEqual(2, std.mem.littleToNative(u32, cell[10]));
    try std.testing.expect(std.mem.littleToNative(u32, cell[13]) & c.TIDAL_REVERSE != 0);
}

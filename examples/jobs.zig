//! Pick a job from a generated queue or a finite UTF-8 TSV on stdin.
const std = @import("std");
const ui = @import("tidal");
const label = ui.widgets.label;
const theme = ui.widgets.Theme{};

const Job = struct {
    id: []const u8,
    name: []const u8,
    status: []const u8,

    // The sample only formats IDs for the visible rows and the final choice.
    fn sample(index: usize, scratch: *[7]u8) Job {
        const names = [_][]const u8{ "Build API", "Test 日本語", "Publish docs", "Sync cache" };
        const states = [_][]const u8{ "running", "queued", "done" };
        return .{
            .id = std.fmt.bufPrint(scratch, "#{d:0>6}", .{index + 1}) catch unreachable,
            .name = names[index % names.len],
            .status = states[index % states.len],
        };
    }
};

const Jobs = struct {
    records: ?[]const Job = null,
    id_width: usize = 10,
    screen: ui.Rect = .{},
    list: ui.VirtualList = .{ .len = 100_000 },
    choice: ?usize = null,

    pub fn event(self: *Jobs, ev: ui.input.Event) ui.app.Action {
        if (ev == .key and std.meta.eql(ev.key.mods, ui.input.Mods{})) {
            switch (ev.key.code) {
                .escape => return .quit,
                .enter => {
                    // Down and Enter may precede the next paint. Check the
                    // candidate, not a cached flag for the previous row.
                    const i = self.list.activationIndex() orelse return .ignore;
                    if (!self.fits(i)) return .ignore;
                    self.choice = i;
                    return .quit;
                },
                else => {},
            }
        }
        return if (self.list.handle(ev)) .redraw else .ignore;
    }

    fn fits(self: *const Jobs, i: usize) bool {
        // Validated IDs are ASCII. A sample ID always uses seven cells.
        return self.screen.w >= if (self.records) |records| records[i].id.len else @as(usize, 7);
    }

    pub fn draw(self: *Jobs, canvas: ui.Canvas, _: ui.app.Frame) void {
        self.screen = canvas.bounds();
        canvas.clear(theme.normal());
        const body = if (canvas.h >= 3) blk: {
            const rows = ui.layout.split(canvas, .vertical, 0, &.{ .{ .fixed = 1 }, .{ .flex = 1 }, .{ .fixed = 1 } });
            const current = if (self.list.selected()) |i| i + 1 else 0;
            var buf: [80]u8 = undefined;
            const title = std.fmt.bufPrint(&buf, "Job queue   {d} / {d}", .{ current, self.list.len }) catch unreachable;
            var heading = rows[0];
            if (self.records) |records| {
                const id = records[current - 1].id;
                if (id.len > 7) {
                    // Long IDs can have identical prefixes in a narrow column.
                    heading.w -|= id.len + 1;
                    label(rows[0], id, .right, theme.normal());
                }
            }
            label(heading, title, .left, .{ .fg = theme.accent, .bg = theme.bg });
            const muted = ui.Style{ .fg = theme.muted, .bg = theme.bg };
            _ = ui.hints.draw(rows[2], &.{
                .{ .key = "↑↓", .label = "Move", .compact = "", .priority = 1 },
                .{ .key = "PgUp/PgDn", .label = "Page" },
                .{ .key = "Home/End", .label = "Jump" },
                .{ .key = if (self.fits(current - 1)) "Enter" else "", .label = "Print", .compact = "", .priority = 2 },
                .{ .key = "Esc", .label = "Quit", .compact = "", .priority = 3 },
            }, .{ .alignment = .center, .gap = 3, .key = muted, .label = muted }) catch unreachable;
            break :blk rows[1];
        } else canvas;
        self.list.draw(body, self, paintJob);
    }

    fn get(self: *const Jobs, index: usize, scratch: *[7]u8) Job {
        return if (self.records) |records| records[index] else Job.sample(index, scratch);
    }

    fn paintJob(self: *const Jobs, row: ui.Canvas, index: usize, selected: bool) void {
        const style = if (selected) ui.Style{ .fg = theme.accent, .bg = theme.selected } else theme.normal();
        if (selected) row.clear(style);
        var scratch: [7]u8 = undefined;
        const job = self.get(index, &scratch);
        var buf: [67]u8 = undefined;
        // At the exact width, reverse video replaces the selection marker
        // even in monochrome. Give the whole row to the ID or resize hint.
        if (row.w < job.id.len + 2) {
            const text = if (!selected or self.fits(index)) job.id else if (row.w >= 17)
                std.fmt.bufPrint(&buf, "Resize to {d} cols", .{job.id.len}) catch unreachable
            else if (row.w >= 6) "Resize" else if (row.w >= 4) "Grow" else "↔";
            var compact = style;
            compact.attrs.reverse = selected;
            return label(row, text, .left, compact);
        }
        const mark: u8 = if (selected) '>' else ' ';
        const id = std.fmt.bufPrint(&buf, "{c} {s}", .{ mark, job.id }) catch unreachable;
        // Without the header, the row itself must fit the complete ID.
        const width = if (self.screen.h < 3) self.id_width else @max(10, @min(self.id_width, row.w / 3));
        if (width >= row.w) return label(row, id, .left, style);
        var layout: [3]ui.Canvas = undefined;
        _ = ui.layout.splitInto(row, .horizontal, 0, &.{
            .{ .fixed = width }, .{ .flex = 1 }, .{ .fixed = if (row.w >= 32 and row.w >= width + 20) 10 else 0 },
        }, &layout) catch unreachable;
        layout[0].w -= 1;
        label(layout[0], id, .left, style);
        label(layout[1], job.name, .left, style);
        label(layout[2], job.status, .right, style);
    }
};

const max_bytes = 16 * 1024 * 1024;

fn validCell(field: []const u8) bool {
    if (field.len == 0 or field.len > 4096) return false;
    var it = (std.unicode.Utf8View.init(field) catch return false).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 32 or (cp >= 127 and cp <= 159)) return false;
    }
    return true;
}

// Each record borrows its three slices from the input buffer. Validate every
// row before opening the terminal so a malformed file never gives a partial UI.
fn parse(allocator: std.mem.Allocator, bytes: []const u8, bad_row: *usize) ![]Job {
    bad_row.* = 0;
    if (bytes.len == 0 or bytes.len > max_bytes) return error.InvalidInputSize;
    const count = std.mem.count(u8, bytes, "\n") + @as(usize, @intFromBool(bytes[bytes.len - 1] != '\n'));
    if (count > 100_000) return error.TooManyJobs;
    const jobs = try allocator.alloc(Job, count);
    errdefer allocator.free(jobs);
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    for (jobs, 1..) |*job, row| {
        errdefer bad_row.* = row;
        const raw = lines.next().?;
        const line = if (lines.peek() != null and std.mem.endsWith(u8, raw, "\r")) raw[0 .. raw.len - 1] else raw;
        var fields = std.mem.splitScalar(u8, line, '\t');
        const id = fields.next().?;
        const name = fields.next() orelse return error.InvalidFields;
        const status = fields.next() orelse return error.InvalidFields;
        if (fields.next() != null) return error.InvalidFields;
        if (id.len == 0 or id.len > 64) return error.InvalidId;
        for (id) |b| if (!std.ascii.isAlphanumeric(b) and std.mem.indexOfScalar(u8, "#._:/-", b) == null) return error.InvalidId;
        if (!validCell(name)) return error.InvalidName;
        if (!validCell(status)) return error.InvalidStatus;
        job.* = .{ .id = id, .name = name, .status = status };
    }
    return jobs;
}

const usage =
    \\usage: {s} [--snapshot [COLS ROWS]] [--tsv]
    \\  --tsv       Read ID<TAB>name<TAB>status lines from stdin
    \\  --snapshot  Print the first page without opening a terminal
    \\
;

fn run(args: *std.process.ArgIterator, command: []const u8, bad_row: *usize) !void {
    const allocator = std.heap.page_allocator;
    const out = std.io.getStdOut();
    var preview = false;
    var size: ?ui.terminal.Size = null;
    var tsv = false;
    while (args.next()) |flag| {
        if (!preview and std.mem.eql(u8, flag, "--snapshot")) {
            preview = true;
        } else if (!tsv and std.mem.eql(u8, flag, "--tsv")) {
            tsv = true;
        } else if (std.mem.eql(u8, flag, "--help") or std.mem.eql(u8, flag, "-h")) {
            return ui.terminal.printUtf8(out, usage, .{command});
        } else if (preview and size == null) {
            size = ui.snapshot.parseSize(flag, args.next()) orelse return error.InvalidOption;
        } else return error.InvalidOption;
    }

    const stdin = std.io.getStdIn();
    if (tsv and stdin.isTty()) return error.PipeOrRedirectInput;
    const bytes = if (tsv) try stdin.reader().readAllAlloc(allocator, max_bytes) else null;
    defer if (bytes) |b| allocator.free(b);
    var app = Jobs{};
    if (bytes) |b| {
        const jobs = try parse(allocator, b, bad_row);
        app.records = jobs;
        app.list.setLen(jobs.len);
        for (jobs) |job| app.id_width = @max(app.id_width, job.id.len + 3);
    }
    defer if (app.records) |records| allocator.free(records);
    if (preview) {
        const frame = size orelse ui.terminal.Size{ .w = 80, .h = 12 };
        var screen = try ui.testing.init(allocator, &app, frame.w, frame.h, .{});
        defer screen.deinit();
        _ = screen.step(0);
        const snapshot = try screen.text(allocator);
        defer allocator.free(snapshot);
        return ui.terminal.writeUtf8(out, snapshot);
    }

    try ui.run(allocator, &app, .{
        .focused_input = true,
        .terminal = .{
            .controlling_tty = true,
            .standalone = true,
            .mouse = true,
            .focus = true,
        },
    });
    if (app.choice) |i| {
        var scratch: [7]u8 = undefined;
        try out.writer().print("{s}\n", .{app.get(i, &scratch).id});
    }
}

pub fn main() !u8 {
    var args = try std.process.argsWithAllocator(std.heap.page_allocator);
    defer args.deinit();
    const command = ui.terminal.commandName(args.next(), "jobs");
    const stderr = std.io.getStdErr();
    var bad_row: usize = 0;
    run(&args, command, &bad_row) catch |err| {
        const message = switch (@as(anyerror, err)) {
            error.InvalidOption => {
                try ui.terminal.printUtf8(stderr, "{s}: " ++ usage ++ "\n", .{ command, command });
                return 1;
            },
            error.PipeOrRedirectInput => "pipe or redirect tab-separated jobs into stdin",
            error.StreamTooLong, error.InvalidInputSize => "expected 1 byte to 16 MiB of job data",
            error.TooManyJobs => "expected at most 100,000 jobs",
            error.InvalidFields => "expected ID, name and status separated by tabs",
            error.InvalidId => "expected ID of 1-64 ASCII letters, digits or #._:/-",
            error.InvalidName => "expected name of 1-4096 UTF-8 bytes without controls",
            error.InvalidStatus => "expected status of 1-4096 UTF-8 bytes without controls",
            error.NotATerminal, error.NotForeground => "a foreground terminal is required",
            else => @errorName(err),
        };
        if (bad_row != 0) {
            try ui.terminal.printUtf8(stderr, "{s}: TSV row {d}: {s}\n", .{ command, bad_row, message });
        } else {
            try ui.terminal.printUtf8(stderr, "{s}: {s}\n", .{ command, message });
        }
        return 1;
    };
    return 0;
}

test "job input preserves order, spacing and IDs while rejecting malformed rows" {
    const t = std.testing;
    var bad_row: usize = 0;
    const records = try parse(t.allocator, "job/42\t  東京 \tdone\r\n#x\tReview\tqueued", &bad_row);
    defer t.allocator.free(records);
    try t.expectEqual(0, bad_row);
    try t.expectEqualStrings("  東京 ", records[0].name);
    try t.expectEqualStrings("done", records[0].status);
    try t.expectEqualStrings("#x", records[1].id);
    try t.expectError(error.InvalidId, parse(t.allocator, "bad id\tX\ty", &bad_row));
    try t.expectEqual(1, bad_row);
    try t.expectError(error.InvalidStatus, parse(t.allocator, "x\tY\tz\r", &bad_row));
    try t.expectError(error.InvalidStatus, parse(t.allocator, "x\tY\t\xff", &bad_row));
    try t.expectError(error.InvalidName, parse(t.allocator, "x\tY\tz\r\nx\t\x1b\tz\n", &bad_row));
    try t.expectEqual(2, bad_row);
    try t.expectError(error.InvalidFields, parse(t.allocator, "x\tY\tz\nx\tY\tz\nno tabs", &bad_row));
    try t.expectEqual(3, bad_row);
}

test "page, resize and select an ID from the last three jobs" {
    const t = std.testing;
    var app = Jobs{};
    var screen = try ui.testing.init(t.allocator, &app, 80, 12, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("> #000001 Build API");
    screen.feed("\x1b[O\x1b[<65;3;3M\x1b[B\r\x1b[I");
    _ = screen.step(0);
    try t.expect(!screen.finished() and app.list.selected() == 0);
    screen.paste("\r\x1b[F");
    try t.expect(screen.step(0) == null);
    try screen.resize(1, 1);
    _ = screen.step(0);
    try screen.expectText("↔");
    _ = screen.press(.enter);
    try t.expect(!screen.finished() and app.choice == null);
    try screen.resize(80, 12);
    _ = screen.step(0);
    _ = screen.press(.page_down);
    try t.expectEqual(@as(?usize, 10), app.list.selected());
    _ = screen.press(.end);
    try screen.resize(22, 5);
    _ = screen.step(0);
    try t.expectEqual(ui.virtual.Range{ .start = 99_997, .end = 100_000 }, app.list.visible());
    try screen.expectContains("Test 日本語");
    try screen.expectContains("> #100000 Sync cache");
    _ = screen.dispatch(.{ .mouse = .{ .x = 0, .y = 1, .button = .left, .kind = .press } });
    _ = screen.press(.enter);
    try t.expect(screen.finished());
    try t.expectEqual(@as(?usize, 99_997), app.choice);
}

test "same-prefix IDs stay identifiable with or without a header" {
    const t = std.testing;
    const records = [_]Job{
        .{ .id = "deploy-production-A", .name = "Restart", .status = "ready" },
        .{ .id = "deploy-production-B", .name = "Restart", .status = "ready" },
    };
    const id = records[1].id;
    var app = Jobs{ .records = &records, .id_width = id.len + 3, .list = .{ .len = records.len } };
    var screen = try ui.testing.init(t.allocator, &app, 49, 2, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("> deploy-production-A Restart");
    try screen.expectContains("deploy-production-B Restart");
    _ = screen.press(.down);
    for ([_]usize{ 1, 2, 3, 12 }) |h| {
        for ([_]usize{ 1, 4, id.len - 1, id.len, id.len + 1, 49, 80 }) |w| {
            try screen.resize(w, h);
            _ = screen.step(0);
            if (w < id.len) {
                try t.expect(screen.press(.enter) == .ignore and !screen.finished());
                const text = try screen.text(t.allocator);
                defer t.allocator.free(text);
                try t.expect(std.mem.indexOf(u8, text, "Enter") == null);
                try screen.expectContains(if (w == 1) "↔" else if (w == 4) "Grow" else "Resize to 19 cols");
            } else {
                try screen.expectContains(id);
                if (w == id.len and h == 1) try t.expect(screen.renderer.grid.canvas().get(0, 0).style.attrs.reverse);
            }
        }
    }
    _ = screen.press(.enter);
    try t.expect(screen.finished() and app.choice == 1);
}

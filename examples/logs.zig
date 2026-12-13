//! Read-only triage of local CI and agent logs. Workers never touch the TTY.
const std = @import("std");
const ui = @import("tidal");
const Text = []const u8;
const limit = 64;
const sample_names = [_]Text{ "build.log", "review.log", "テスト.log" };
const samples = [_]Text{
    "Compiling\nPassed 118 tests\n",
    "Reviewing docs\nWARN missing reference\nERROR broken link: guide.md\n",
    "テスト開始\nError: 期待した値と異なります\n",
};

const Report = struct {
    lines: usize = 0,
    errors: usize = 0,
    warnings: usize = 0,
    first_error: usize = 0,
    preview: [256]u8 = undefined,
    used: usize = 0,
    failure: ?anyerror = null,

    fn scan(bytes: Text) Report {
        var result = Report{};
        if (bytes.len == 0) return result;
        const body = if (bytes[bytes.len - 1] == '\n') bytes[0 .. bytes.len - 1] else bytes;
        var it = std.mem.splitScalar(u8, body, '\n');
        while (it.next()) |raw| {
            const line = std.mem.trimRight(u8, raw, "\r");
            result.lines += 1;
            if (std.ascii.indexOfIgnoreCase(line, "warn") != null) result.warnings += 1;
            if (std.ascii.indexOfIgnoreCase(line, "error") == null) continue;
            result.errors += 1;
            if (result.first_error != 0) continue;
            result.first_error = result.lines;
            result.used = @min(line.len, result.preview.len);
            @memcpy(result.preview[0..result.used], line[0..result.used]);
        }
        return result;
    }

    // No raw file names, log contents or terminal control bytes on stdout.
    fn write(self: *const Report, index: usize, out: anytype) !void {
        if (self.failure) |err| return out.print("file={d} failure={s}\n", .{ index + 1, @errorName(err) });
        try out.print("file={d} lines={d} error_lines={d} warn_lines={d} first_error={d}\n", .{ index + 1, self.lines, self.errors, self.warnings, self.first_error });
    }
};

const Inbox = ui.Mailbox(Report, 4);
const Source = struct {
    names: []const Text,
    sample: bool,

    fn read(self: Source, i: usize) !Report {
        if (self.sample) return Report.scan(samples[i]);
        const path = self.names[i];
        const dir = std.fs.cwd();
        if ((try dir.statFile(path)).kind != .file) return error.ExpectedRegularFile;
        const allocator = std.heap.page_allocator;
        const bytes = try dir.readFileAlloc(allocator, path, 4 * 1024 * 1024);
        defer allocator.free(bytes);
        return Report.scan(bytes);
    }

    fn report(self: Source, i: usize) Report {
        return self.read(i) catch |err| .{ .failure = err };
    }

    fn worker(self: Source, inbox: *Inbox) void {
        defer inbox.close();
        for (0..self.names.len) |i| inbox.send(self.report(i)) catch return;
    }
};

const Model = struct {
    picker: ui.Picker,
    inbox: *Inbox,
    reports: [limit]Report = undefined,
    count: usize = 0,
    done: bool = false,
    choice: ?usize = null,
    rejected: bool = false,

    pub fn tickIntervalMs(self: *const Model) ?u32 {
        return if (self.done) null else 33;
    }

    pub fn onTick(self: *Model, _: ui.app.Frame) ui.app.Action {
        const before = self.count;
        // Bound work per turn so a producer cannot starve keyboard input.
        for (0..4) |_| {
            const result = self.inbox.tryReceive() catch {
                self.done = true;
                return .redraw;
            };
            const value = result orelse break;
            self.reports[self.count] = value;
            self.count += 1;
        }
        return if (before == self.count) .ignore else .redraw;
    }

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
        switch (self.picker.handle(ev)) {
            .cancelled => return .quit,
            .chosen => |i| {
                if (i >= self.count or self.rejected) return .ignore;
                self.choice = i;
                return .quit;
            },
            .rejected => self.rejected = true,
            .changed => self.rejected = false,
            .ignored => return .ignore,
        }
        return .redraw;
    }

    pub fn draw(self: *Model, c: ui.Canvas, _: ui.app.Frame) void {
        const theme = ui.widgets.Theme{};
        const normal = theme.normal();
        const accent = ui.Style{ .fg = theme.accent, .bg = theme.bg, .attrs = .{ .bold = true } };
        c.clear(normal);
        const bands = ui.layout.split(c, .vertical, 0, &.{ .{ .fixed = 1 }, .{ .flex = 1 }, .{ .fixed = 1 } });
        _ = bands[0].print(1, 0, "LOGS   {s}  {d}/{d}", .{ if (self.done) @as(Text, "Ready") else "Reading", self.count, self.picker.labels.len }, accent);
        const panes = ui.layout.split(bands[1], if (c.w < 72) .vertical else .horizontal, 0, &.{ .{ .percent = 40 }, .{ .flex = 1 } });
        self.picker.draw(ui.widgets.panel(panes[0], "Files", theme), theme);
        const body = ui.widgets.panel(panes[1], "Summary", theme);
        const help: Text = if (self.rejected) "Invalid or long input   Ctrl+U clear" else "Type to filter   ↑↓ select   Enter print   Esc exit";
        ui.widgets.label(bands[2], help, .center, normal);
        const i = self.picker.selected() orelse return;
        ui.widgets.label(body, self.picker.labels[i], .left, accent);
        if (i >= self.count) {
            _ = body.text(0, 1, "Reading…", normal);
            return;
        }
        const r = &self.reports[i];
        if (r.failure) |err| {
            _ = body.text(0, 1, @errorName(err), normal);
            return;
        }
        _ = body.print(0, 1, "{d} lines   ERROR {d}   WARN {d}", .{ r.lines, r.errors, r.warnings }, normal);
        if (r.first_error != 0) {
            _ = body.print(0, 3, "First ERROR at line {d}", .{r.first_error}, accent);
            _ = ui.widgets.paragraph(body.view(.{ .y = 4, .w = body.w, .h = body.h -| 4 }), r.preview[0..r.used], normal);
        }
    }
};

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const args = try std.process.argsAlloc(alloc);
    defer std.process.argsFree(alloc, args);
    var paths: [limit]Text = undefined;
    var n: usize = 0;
    var once = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--once")) {
            once = true;
        } else if (std.mem.eql(u8, arg, "--help")) {
            return std.io.getStdOut().writeAll("logs [--once] [path ...]   Up to 64 regular files of 4 MiB each. No paths: sample. Counts lines containing ERROR and WARN.\n");
        } else {
            if (std.mem.startsWith(u8, arg, "-")) return error.UnknownOption;
            if (n == limit) return error.TooManyFiles;
            paths[n] = arg;
            n += 1;
        }
    }
    const source = Source{ .names = if (n == 0) &sample_names else paths[0..n], .sample = n == 0 };
    const out = std.io.getStdOut();
    if (once or !out.isTty() or !std.io.getStdIn().isTty()) {
        for (0..source.names.len) |i| try source.report(i).write(i, out.writer());
        return;
    }
    var inbox = Inbox{};
    var storage = ui.Picker.Storage(limit, 128){};
    var model = Model{ .inbox = &inbox, .picker = try storage.init(source.names) };
    const thread = try std.Thread.spawn(.{}, Source.worker, .{ source, &inbox });
    defer thread.join();
    defer inbox.close();
    try ui.run(alloc, &model, .{ .terminal = .{ .standalone = true, .focus = true, .mouse = true } });
    if (model.choice) |i| try model.reports[i].write(i, out.writer());
}

test "normalize CRLF, count matching lines once, keep stdout free of log text" {
    const t = std.testing;
    const report = Report.scan("\nWarn\r\n\x1b[31mERROR error WARN\r\nend");
    var buf: [128]u8 = undefined;
    var out = std.io.fixedBufferStream(&buf);
    try report.write(1, out.writer());
    try t.expectEqualStrings("file=2 lines=4 error_lines=1 warn_lines=2 first_error=3\n", out.getWritten());
    try t.expectEqual(0, Report.scan("").lines);
}

test "filter while reading, select the original report after resize, stop polling" {
    const t = std.testing;
    var inbox = Inbox{};
    var scratch: [128]u8 = undefined;
    var indices: [3]usize = undefined;
    var model = Model{ .inbox = &inbox, .picker = try ui.Picker.init(&sample_names, &indices, &scratch) };
    var screen = try ui.testing.init(t.allocator, &model, 80, 18, .{ .mode = .mono, .reduced_motion = true });
    defer screen.deinit();
    _ = screen.step(0);
    screen.paste("テスト");
    try t.expect(screen.press(.enter) == .ignore);
    (Source{ .names = &sample_names, .sample = true }).worker(&inbox);
    _ = screen.step(33);
    try screen.expectContains("期待した値");
    try t.expect(screen.step(1000) == null);
    for (1..90) |width| {
        try screen.resize(width, 1 + width % 22);
        _ = screen.step(0);
    }
    try t.expect(screen.press(.enter) == .quit and model.choice == 2);
}

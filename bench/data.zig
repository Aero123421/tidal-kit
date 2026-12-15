//! zig build bench-data -Doptimize=ReleaseSafe
//! Tables and trees measure input and painting. Editors also diff each
//! frame. No terminal I/O is timed.
const std = @import("std");
const ui = @import("tidal");
const data = ui.data;
const count = 100_000;
const frames = 1_000;
const width = 100;
const height = 31;
const services = [_][]const u8{ "database", "cache", "websocket", "代理", "ingest" };
const Job = struct { id: usize, service: []const u8, backlog: usize };

const Reader = struct {
    jobs: []const Job,
    next: usize = 0,
    calls: usize = 0,
    invalid: bool = false,

    fn fetch(self: *Reader, id: usize) Job {
        self.calls += 1;
        if (id != self.next) self.invalid = true;
        self.next += 1;
        return self.jobs[id];
    }

    fn paint(self: *Reader, row: *data.Table.Row, id: usize) void {
        const job = self.fetch(id);
        if (row.next()) |cell| _ = cell.print(0, 0, "#{d}", .{job.id}, row.style);
        row.write(job.service);
        row.write(if (job.backlog > 900) "busy" else "ready");
        var buf: [16]u8 = undefined;
        row.write(std.fmt.bufPrint(&buf, "{d}", .{job.backlog}) catch unreachable);
    }

    fn label(self: *Reader, id: usize) []const u8 {
        return self.fetch(id).service;
    }

    fn check(self: *const Reader, frame: usize, expected: usize, painted: usize) !void {
        if (self.invalid or self.calls != (frame + 1) * expected or painted != expected)
            return error.UnexpectedFetch;
    }
};

pub fn main() !void {
    const a = std.heap.page_allocator;
    const jobs = try a.alloc(Job, count);
    defer a.free(jobs);
    const nodes = try a.alloc(data.Tree.Item, count);
    defer a.free(nodes);
    for (jobs, nodes, 0..) |*job, *node, i| {
        job.* = .{ .id = i, .service = services[i % services.len], .backlog = i * 73 % 1000 };
        node.* = .{ .depth = if (i == 0) 0 else if (i % 100 == 1) 1 else 2, .expanded = true };
    }
    var grid = try ui.Grid.init(a, width, height);
    defer grid.deinit();
    const c = grid.canvas();
    const r = data.area(c);
    var table = data.Table{ .columns = &.{
        .{ .title = "ID", .width = 10 },
        .{ .title = "Service" },
        .{ .title = "State", .width = 12 },
        .{ .title = "Queued", .width = 8, .alignment = .right },
    } };
    var reader = Reader{ .jobs = jobs };
    var timer = try std.time.Timer.start();
    var tree = try data.Tree.init(a, nodes);
    defer tree.deinit();
    const setup = timer.lap();
    for (0..frames) |frame| {
        table.selection.index = (frame * 7919) % count;
        _ = table.handle(.{ .key = .{ .code = .down } }, r, count);
        reader.next = table.selection.first;
        const painted = table.draw(c, count, .{}, &reader, Reader.paint);
        try reader.check(frame, height - 1, painted);
        std.mem.doNotOptimizeAway(grid.cells.ptr);
    }
    const table_ns = timer.lap();
    const table_calls = reader.calls;
    reader = .{ .jobs = jobs };
    for (0..frames) |frame| {
        if (!tree.setExpanded(0, false) or tree.count() != 1 or !tree.setExpanded(0, true) or tree.count() != count)
            return error.UnexpectedTreeSize;
        if (!tree.reveal((frame * 7919) % count)) return error.MissingNode;
        _ = tree.handle(.{ .key = .{ .code = .down } }, r);
        reader.next = tree.cursor.first;
        const painted = tree.draw(c, .{}, &reader, Reader.label);
        try reader.check(frame, height, painted);
        std.mem.doNotOptimizeAway(grid.cells.ptr);
    }
    const tree_ns = timer.read();
    try std.io.getStdOut().writer().print(
        \\{s} | {d} jobs | {d}x{d} | {d} frames | canvas only
        \\table    {d} ns/frame  {d} fetches/frame  {d} total
        \\tree     {d} ns/frame  {d} fetches/frame  {d} total (includes root close/open)
        \\tree setup {d} ns
        \\
    , .{ @tagName(@import("builtin").mode), count, width, height, frames, table_ns / frames, table_calls / frames, table_calls, tree_ns / frames, reader.calls / frames, reader.calls, setup });
    try measureSearch(a);
    try measureEditor(a);
    try measureReflow(a);
    try measureProse(a);
    try measureLog(a);
    try measureShortcuts(a);
}

// Resize a one-row guide across the breakpoints where full captions,
// compact captions and whole actions fit. Include pointer registration.
fn measureShortcuts(a: std.mem.Allocator) !void {
    const Bar = ui.hints.Controller(enum { open, find, help, quit });
    const actions = [_]Bar.Action{
        .{ .id = .open, .key = "Enter", .label = "Open", .priority = 3 },
        .{ .id = .find, .key = "Ctrl+F", .label = "Search", .compact = "Find" },
        .{ .id = .help, .key = "?", .label = "Help", .compact = "", .priority = 1 },
        .{ .id = .quit, .key = "Esc", .label = "Quit", .priority = 2 },
    };
    const options = ui.hints.BarOptions{ .trailing = 2, .keep_gap = true };
    const min_cols = 24;
    const max_cols = 120;
    var grid = try ui.Grid.init(a, max_cols, 1);
    defer grid.deinit();
    var bar = Bar{};
    for (min_cols..max_cols + 1) |cols| {
        const c = grid.canvas().view(.{ .w = cols, .h = 1 });
        const plan = try bar.draw(c, &actions, options);
        for (actions, plan.placements(), 0..) |action, *slot, i| {
            const target = bar.bounds(action.id.?);
            if (slot.bounds.w == 0) {
                if (target != null) return error.HiddenShortcut;
            } else if (!std.meta.eql(target orelse return error.MissingShortcut, slot.bounds) or
                plan.hit(slot.bounds.x, slot.bounds.y) != i) return error.MisplacedShortcut;
        }
    }
    var samples: [17]u64 = undefined;
    var timer = try std.time.Timer.start();
    for (&samples) |*ns| {
        timer.reset();
        for (min_cols..max_cols + 1) |cols| {
            const c = grid.canvas().view(.{ .w = cols, .h = 1 });
            _ = try bar.draw(c, &actions, options);
        }
        ns.* = timer.read() / (max_cols - min_cols + 1);
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    try std.io.getStdOut().writer().print(
        "hints   {d} shortcuts  {d}..{d} columns  median of {d} sweeps  {d} ns/bar with pointer targets\n",
        .{ actions.len, min_cols, max_cols, samples.len, samples[samples.len / 2] },
    );
}

// The caret is at the right edge. Unchanged frames still draw all visible
// rows, including those far from the caret. Time warm scroll positions.
fn measureEditor(a: std.mem.Allocator) !void {
    const columns = 25_000;
    const lines = 32;
    const bytes = try a.alloc(u8, lines * (columns + 1) - 1);
    defer a.free(bytes);
    @memset(bytes, 'x');
    for (1..lines) |line| bytes[line * (columns + 1) - 1] = '\n';
    var area = try ui.TextArea.init(a, bytes, bytes.len);
    defer area.deinit();
    var renderer = try ui.Renderer.init(a, 120, 36);
    defer renderer.deinit();
    area.draw(renderer.canvas(), true, .{});
    _ = try renderer.present(std.io.null_writer);
    const batch = 100;
    var samples: [7]u64 = undefined;
    var timer = try std.time.Timer.start();
    for (&samples) |*sample| {
        timer.reset();
        for (0..batch) |_| {
            area.draw(renderer.canvas(), true, .{});
            if ((try renderer.present(std.io.null_writer)).bytes != 0) return error.UnexpectedChanges;
            std.mem.doNotOptimizeAway(&renderer);
        }
        sample.* = timer.read() / batch;
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    try std.io.getStdOut().writer().print(
        "editor  {d} ns/frame median of {d} batches x {d} warm draws  {d} lines x {d} ASCII  120x36  0 output bytes\n",
        .{ samples[samples.len / 2], samples.len, batch, lines, columns },
    );
}

// A single, valid minified JSON line. A visual row must not restart a
// lexer at byte zero. Include the diff pass, but exclude the first layout.
fn measureReflow(a: std.mem.Allocator) !void {
    const bytes = try a.alloc(u8, 1024 * 1024);
    defer a.free(bytes);
    bytes[0] = '[';
    var i: usize = 1;
    while (i < bytes.len - 7) : (i += 8) @memcpy(bytes[i..][0..8], "1,23,42,");
    @memcpy(bytes[i..], "false] ");
    var editor = try ui.editor.Editor.init(a, bytes, .{ .wrap = .word });
    defer editor.deinit();
    editor.moveTo(.{ .row = 0, .column = bytes.len }, false);
    var renderer = try ui.Renderer.init(a, 60, 40);
    defer renderer.deinit();
    const view = ui.editor.View{ .language = .json, .numbers = false };
    editor.draw(renderer.canvas(), view);
    _ = try renderer.present(std.io.null_writer);
    const batch = 50;
    var samples: [7]u64 = undefined;
    var timer = try std.time.Timer.start();
    for (&samples) |*sample| {
        timer.reset();
        for (0..batch) |_| {
            editor.draw(renderer.canvas(), view);
            if ((try renderer.present(std.io.null_writer)).bytes != 0) return error.UnexpectedChanges;
            std.mem.doNotOptimizeAway(&renderer);
        }
        sample.* = timer.read() / batch;
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    try std.io.getStdOut().writer().print(
        "wrapped {d} ns/frame median of {d} batches x {d} warm draws  1 MiB JSON  60x40  0 output bytes\n",
        .{ samples[samples.len / 2], samples.len, batch },
    );
}

// A failed search whose prefix matches at every scalar on a long line.
// Build and index the patch once, then time only Patch.find.
fn measureSearch(a: std.mem.Allocator) !void {
    const header = "@@ -0,0 +1 @@\n+";
    const size = 2 * 1024 * 1024;
    const bytes = try a.alloc(u8, header.len + size);
    defer a.free(bytes);
    @memcpy(bytes[0..header.len], header);
    for (0..size / 2) |i| @memcpy(bytes[header.len + 2 * i ..][0..2], "Π");
    var patch = try ui.diff.Patch.parse(a, bytes, .{});
    defer patch.deinit();

    const query = "π" ** 249 ++ "x";
    var samples: [5]u64 = undefined;
    var timer = try std.time.Timer.start();
    for (&samples) |*sample| {
        std.mem.doNotOptimizeAway(bytes.ptr);
        timer.reset();
        if (patch.find(query, null, false) != null) return error.UnexpectedMatch;
        sample.* = timer.read();
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    try std.io.getStdOut().writer().print(
        "patch search  {d} ns median of {d} misses  {d} source bytes  {d} query bytes\n",
        .{ samples[samples.len / 2], samples.len, size, query.len },
    );
}

// A resize rebuilds the index for the entire document. Typing at its
// tail should require only a local layout update and a visible frame.
fn measureProse(a: std.mem.Allocator) !void {
    const unit = "Press Enter を押すと記事を表示します。Tidal Kit の「ガイド」を開いてください。";
    const bytes = try a.alloc(u8, @divFloor(1024 * 1024 - 4096, unit.len) * unit.len);
    defer a.free(bytes);
    var offset: usize = 0;
    while (offset < bytes.len) : (offset += unit.len) @memcpy(bytes[offset..][0..unit.len], unit);

    var doc = try ui.Document.initBorrowed(a, bytes, 80, .prose);
    defer doc.deinit();
    const rows = [2]usize{ doc.rows(), try doc.reflow(81, .prose) };
    var times: [13]u64 = undefined;
    var timer = try std.time.Timer.start();
    for (&times, 0..) |*sample, i| {
        const size = i % 2;
        timer.reset();
        const actual = try doc.reflow(80 + size, .prose);
        sample.* = timer.read();
        if (actual != rows[size]) return error.UnexpectedRows;
        std.mem.doNotOptimizeAway(&doc);
    }
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    const reflow = times[times.len / 2];

    var editor = try ui.editor.Editor.init(a, bytes, .{ .wrap = .prose });
    defer editor.deinit();
    editor.moveTo(.{ .row = 0, .column = bytes.len }, false);
    var renderer = try ui.Renderer.init(a, 80, 24);
    defer renderer.deinit();
    const view = ui.editor.View{ .numbers = false };
    editor.draw(renderer.canvas(), view);
    _ = try renderer.present(std.io.null_writer);
    for (&times) |*sample| {
        timer.reset();
        try editor.insert("あ");
        editor.draw(renderer.canvas(), view);
        if ((try renderer.present(std.io.null_writer)).bytes == 0) return error.MissingUpdate;
        sample.* = timer.read();
    }
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    try std.io.getStdOut().writer().print(
        "prose   {d} bytes mixed Japanese and ASCII  median of {d}  {d} ns/reflow 80/81 columns  {d} ns/append and draw 80x24\n",
        .{ bytes.len, times.len, reflow, times[times.len / 2] },
    );
}

// Pair the same horizontal pans, including a foreground color inherited
// from the start of the row. Report index construction separately.
fn measureLog(a: std.mem.Allocator) !void {
    const text = "\x1b[33m" ++ "東京,data," ** 65536;
    var direct = try ui.Grid.init(a, 80, 1);
    defer direct.deinit();
    var cached = try ui.Grid.init(a, 80, 1);
    defer cached.deinit();
    var timer = try std.time.Timer.start();
    var line = try ui.ansi.IndexedLine.init(a, text, 4);
    defer line.deinit(a);
    const build_ns = timer.read();
    const trials = 17;
    var scan_ns: [trials]u64 = undefined;
    var index_ns: [trials]u64 = undefined;
    for (0..trials) |i| {
        const offset = line.columns - 80 - ((i * 7919) % (line.columns / 2));
        const options = ui.ansi.Options{ .scroll = offset, .colors = .foreground };
        timer.reset();
        _ = ui.ansi.drawLine(direct.canvas(), text, options);
        scan_ns[i] = timer.read();
        timer.reset();
        _ = line.draw(cached.canvas(), options);
        index_ns[i] = timer.read();
        for (direct.cells, cached.cells) |before, after| {
            if (!before.eql(after)) return error.PanMismatch;
        }
    }
    std.mem.sort(u64, &scan_ns, {}, std.sort.asc(u64));
    std.mem.sort(u64, &index_ns, {}, std.sort.asc(u64));
    try std.io.getStdOut().writer().print(
        "log     {d} bytes  {d} ns/index  median of {d} pans  {d} ns/direct  {d} ns/indexed\n",
        .{ text.len, build_ns, trials, scan_ns[trials / 2], index_ns[trials / 2] },
    );
}

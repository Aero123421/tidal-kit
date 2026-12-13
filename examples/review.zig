//! A read-only Git reviewer. Run `zig build review -- --help`.
const std = @import("std");
const ui = @import("tidal");
const git = @import("review/git.zig");
const store = @import("review/store.zig");
const Model = @import("review/model.zig");
const Text = []const u8;

const usage =
    \\usage: tidal-review [--repo DIR] [--staged | --unstaged | --base REF]
    \\                    [--file PATH] [--unified] [--map]
    \\                    [--list [-z] | --snapshot | --svg]
    \\                    [--width COLS] [--height ROWS]
    \\
    \\Review tracked changes in a local Git worktree. No staging or editing.
    \\  --repo DIR     Open a trusted repository (default current directory)
    \\  --staged       Compare HEAD with the index
    \\  --unstaged     Compare the index with the working tree
    \\  --base REF     Compare the merge base of REF and HEAD with HEAD
    \\  --file PATH    Start at this exact repository-relative path
    \\  --unified      Start with a single column instead of automatic split
    \\  --map          Explore additions and deletions by file
    \\  --list         Print escaped paths. -z writes NUL records to a pipe or file.
    \\  --snapshot     Print a plain text screen (default 120 by 24)
    \\  --svg          Export the same screen as a standalone SVG
    \\  --width / --height   Set the preview size in cells
    \\
    \\The default compares HEAD with tracked files on disk. Untracked files are
    \\excluded. Redirection selects --list. Press ? for keys and q to quit.
    \\
;

const Options = struct {
    repo: ?Text = null,
    source: git.Source = .worktree,
    file: ?Text = null,
    output: enum { auto, list, snapshot, svg, help } = .auto,
    width: ?usize = null,
    height: ?usize = null,
    nul: bool = false,
    unified: bool = false,
    map: bool = false,

    fn parse(args: []const Text) !Options {
        const eq = std.mem.eql;
        var opts = Options{};
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) return .{ .output = .help };
            if (eq(u8, arg, "--staged") and opts.source == .worktree) {
                opts.source = .staged;
            } else if (eq(u8, arg, "--unstaged") and opts.source == .worktree) {
                opts.source = .unstaged;
            } else if (eq(u8, arg, "--unified") and !opts.unified) {
                opts.unified = true;
            } else if (eq(u8, arg, "--map") and !opts.map) {
                opts.map = true;
            } else if (eq(u8, arg, "-z") and !opts.nul) {
                opts.nul = true;
            } else if (eq(u8, arg, "--list") and opts.output == .auto) {
                opts.output = .list;
            } else if (eq(u8, arg, "--snapshot") and opts.output == .auto) {
                opts.output = .snapshot;
            } else if (eq(u8, arg, "--svg") and opts.output == .auto) {
                opts.output = .svg;
            } else {
                i += 1;
                if (i >= args.len or args[i].len == 0) return error.Usage;
                const value = args[i];
                if (eq(u8, arg, "--repo") and opts.repo == null) {
                    opts.repo = value;
                } else if (eq(u8, arg, "--base") and opts.source == .worktree) {
                    opts.source = .{ .branch = value };
                } else if (eq(u8, arg, "--file") and opts.file == null) {
                    opts.file = value;
                } else if (eq(u8, arg, "--width") and opts.width == null) {
                    opts.width = try dimension(value);
                } else if (eq(u8, arg, "--height") and opts.height == null) {
                    opts.height = try dimension(value);
                } else return error.Usage;
            }
        }
        if ((opts.width != null or opts.height != null) and opts.output != .snapshot and opts.output != .svg) return error.Usage;
        if ((opts.width orelse 120) > ui.Grid.max_cells / (opts.height orelse 24)) return error.Usage;
        if (opts.nul and opts.output != .list) return error.Usage;
        if (opts.output == .list and (opts.file != null or opts.unified or opts.map)) return error.Usage;
        return opts;
    }

    fn dimension(value: Text) !usize {
        const n = std.fmt.parseUnsigned(usize, value, 10) catch return error.Usage;
        if (n == 0 or n > ui.Grid.max_axis) return error.Usage;
        return n;
    }
};

fn review() !void {
    const a = std.heap.page_allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const args = try std.process.argsAlloc(arena.allocator());
    const opts = try Options.parse(args[1..]);
    const stdout = std.io.getStdOut();
    if (opts.output == .help) return stdout.writeAll(usage);
    const repo = try git.Repo.open(arena.allocator(), opts.repo orelse ".");
    const list = try store.Listing.load(a, repo, opts.source);
    const initial = if (opts.file) |path| list.locate(path) orelse {
        list.destroy();
        return error.FileNotChanged;
    } else 0;
    if (opts.output == .list or (opts.output == .auto and !stdout.isTty())) {
        defer list.destroy();
        if (opts.file != null or opts.unified or opts.map) return error.Usage;
        var out = try ui.records.Output.init(stdout, if (opts.nul) .nul else .lines);
        for (list.files, 0..) |file, i| {
            try out.write(if (opts.nul) file.path else list.labels[i]);
        }
        return out.flush();
    }
    var waker: ?ui.Waker = null;
    defer if (waker) |*w| w.deinit();
    var model = Model{
        .allocator = a,
        .repo = repo,
        .list = list,
        .source = opts.source,
        .base = if (opts.source == .branch) opts.source.branch else null,
        .selection = .{ .index = initial },
        .split = !opts.unified,
    };
    defer model.deinit();
    const interactive = opts.output == .auto;
    if (opts.map) {
        model.showMap();
    } else if (list.files.len != 0) {
        if (store.Preview.load(a, repo, opts.source, list.files[initial])) |preview| {
            model.attach(preview);
        } else |err| {
            if (!interactive) return err;
            model.failure = err;
        }
    }
    if (interactive) {
        waker = try ui.Waker.init();
        model.waker = &waker.?;
        return ui.run(a, &model, .{
            .terminal = .{ .standalone = true, .mouse = true, .focus = true },
            .waker = model.waker,
            .max_redraw_fps = 60,
        });
    }
    var screen = try ui.testing.init(a, &model, opts.width orelse 120, opts.height orelse 24, .{
        .mode = if (opts.output == .svg) .rgb else .mono,
    });
    defer screen.deinit();
    _ = screen.step(0);
    if (opts.output == .svg) {
        var out = std.io.bufferedWriter(stdout.writer());
        try screen.writeSvg(out.writer());
        return out.flush();
    }
    const plain = try screen.text(a);
    defer a.free(plain);
    try ui.terminal.writeUtf8(stdout, plain);
}

pub fn main() u8 {
    review() catch |err| {
        if (err == error.Usage) {
            std.debug.print("{s}", .{usage});
        } else if (err == error.RawTerminalOutput) {
            std.debug.print("tidal-review: --list -z requires redirected stdout\n", .{});
        } else std.debug.print("tidal-review: {s}\n", .{store.describe(err)});
        return 1;
    };
    return 0;
}

test "preview flags stay explicit and use grid limits" {
    const t = std.testing;
    const opts = try Options.parse(&.{ "--base", "main", "--width", "48", "--svg" });
    try t.expectEqualStrings("main", opts.source.branch);
    try t.expectEqual(48, opts.width.?);
    try t.expectError(error.Usage, Options.parse(&.{ "--snapshot", "--width", "8192", "--height", "129" }));
    try t.expectError(error.Usage, Options.parse(&.{ "--staged", "--unstaged" }));
    try t.expectError(error.Usage, Options.parse(&.{ "--list", "--file", "example.txt" }));
    try t.expectError(error.Usage, Options.parse(&.{"-z"}));
}

test {
    _ = Model;
    _ = store;
    _ = git;
}

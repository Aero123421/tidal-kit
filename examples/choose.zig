//! Select from piped lines or NUL-separated paths. See docs/CHOOSE.md.
const std = @import("std");
const ui = @import("tidal");

const Model = struct {
    picker: union(enum) { single: ui.Picker, multi: ui.MultiPicker },
    accepted: bool = false,

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
        switch (self.picker) {
            inline else => |*p| switch (p.handle(ev)) {
                .cancelled => return .quit,
                .changed, .rejected => return .redraw,
                .ignored => return .ignore,
                else => self.accepted = true,
            },
        }
        return .quit;
    }

    pub fn draw(self: *Model, canvas: ui.Canvas, _: ui.app.Frame) void {
        switch (self.picker) {
            .single => |*p| p.drawPrompt(canvas, .{}),
            .multi => |*p| p.draw(canvas, .{}),
        }
    }
};

const usage =
    \\Usage: choose [--read0] [--print0] [--multi | --filter QUERY]
    \\
    \\Read a pipe or file. Search in the terminal, then press Enter to select
    \\or Esc to cancel. Default input and output are UTF-8 lines.
    \\
    \\  --read0         Read NUL-separated bytes. Escape names for display.
    \\  --print0        Write original records with NUL to a pipe or file only.
    \\  --multi         Tab checks and advances. Shift+Tab checks and goes back.
    \\                  F3 reviews all checks. F2 removes or restores. Esc goes back.
    \\                  Ctrl+T toggles all matches. Enter writes checked records
    \\                  in input order, or the current record if none are checked.
    \\  --filter QUERY  Print matching records in order without a terminal.
    \\                  Match a case-insensitive substring of the display label.
    \\  -h, --help      Show this help.
    \\
    \\Supply 1 to 4096 nonempty records up to 4096 bytes each, 256 KiB
    \\total. The query can contain up to 4096 UTF-8 bytes.
    \\Interactive selection or cancellation exits 0, errors exit 1.
    \\Filtering exits 0 for a match, 1 for no match and 2 on error.
    \\Invalid arguments exit 2.
    \\
;

const Options = struct {
    format: ui.records.Format = .lines,
    print0: bool = false,
    multi: bool = false,
    filter: ?[]const u8 = null,
    help: bool = false,

    fn parse(args: []const []const u8) !Options {
        var opts = Options{};
        const eq = std.mem.eql;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (eq(u8, arg, "--read0") and opts.format == .lines) {
                opts.format = .nul;
            } else if (eq(u8, arg, "--print0") and !opts.print0) {
                opts.print0 = true;
            } else if (eq(u8, arg, "--multi") and !opts.multi) {
                opts.multi = true;
            } else if (eq(u8, arg, "--filter") and opts.filter == null) {
                i += 1;
                if (i == args.len) return error.Usage;
                opts.filter = args[i];
            } else if (std.mem.startsWith(u8, arg, "--filter=") and opts.filter == null) {
                opts.filter = arg["--filter=".len..];
            } else if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) {
                opts.help = true;
            } else return error.Usage;
        }
        if (opts.multi and opts.filter != null) return error.Usage;
        return opts;
    }
};

fn choose(opts: Options) !u8 {
    const allocator = std.heap.page_allocator;
    const stdout = std.io.getStdOut();
    if (opts.help) {
        try stdout.writeAll(usage);
        return 0;
    }
    // Reject before touching stdin or opening the picker. The raw bytes
    // could contain terminal commands even when the label looks harmless.
    var out = try ui.records.Output.init(stdout, if (opts.print0) .nul else .lines);
    const stdin = std.io.getStdIn();
    if (stdin.isTty()) return error.PipeOrRedirectInput;
    const data = try allocator.alloc(u8, ui.records.max_bytes + 1);
    defer allocator.free(data);
    const n = try stdin.readAll(data);
    var list = try ui.records.parse(allocator, data[0..n], opts.format);
    defer list.deinit();

    var indices: [ui.records.max_records]usize = undefined;
    const selected = if (opts.filter) |query| try list.matching(query, &indices) else interactive: {
        var scratch: ui.Picker.LineBuffer = undefined;
        var checks: [ui.MultiPicker.bytesFor(ui.records.max_records)]u8 = undefined;
        const base = try ui.Picker.initLinePrompt(list.labels, &indices, &scratch);
        var model = Model{ .picker = if (opts.multi)
            .{ .multi = try ui.MultiPicker.fromPicker(base, &checks) }
        else
            .{ .single = base } };
        if (opts.multi) {
            model.picker.multi.tab_hint = true;
            model.picker.multi.review_enabled = true;
        }
        try ui.run(allocator, &model, .{
            .focused_input = true,
            .terminal = .{
                .controlling_tty = true,
                .inline_rows = if (@import("builtin").os.tag == .windows) 0 else 6,
                .focus = true,
                .standalone = true,
            },
        });
        if (!model.accepted) return 0;
        if (opts.multi) break :interactive try model.picker.multi.collect(&indices);
        indices[0] = model.picker.single.selected().?;
        break :interactive indices[0..1];
    };
    if (selected.len == 0) return 1;
    for (selected) |index| {
        try out.write(if (opts.print0) list.values[index] else list.labels[index]);
    }
    try out.flush();
    return 0;
}

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const args = std.process.argsAlloc(allocator) catch {
        std.debug.print("choose: cannot read arguments\n", .{});
        return 2;
    };
    defer std.process.argsFree(allocator, args);
    const opts = Options.parse(args[1..]) catch {
        std.debug.print("choose: invalid arguments, see --help\n", .{});
        return 2;
    };
    return choose(opts) catch |err| {
        const message = switch (@as(anyerror, err)) {
            error.RawTerminalOutput => "--print0 requires redirected stdout",
            error.PipeOrRedirectInput => "pipe or redirect records into choose",
            error.InvalidInputSize => "expected 1 byte to 256 KiB of input",
            error.TooManyLabels => "too many records (maximum 4096)",
            error.InvalidLabelLength => "expected 1–4096 bytes per record",
            error.QueryTooLong => "expected at most 4096 bytes in the filter",
            error.InvalidUtf8, error.ControlCharacterInLabel => "expected UTF-8 lines and queries without control characters",
            error.NotATerminal, error.NotForeground => "a foreground terminal is required",
            else => @errorName(err),
        };
        std.debug.print("choose: {s}\n", .{message});
        return if (opts.filter != null) 2 else 1;
    };
}

test "a background paste or check-all cannot change the accepted records" {
    const t = std.testing;
    const labels = &.{ "apple", "banana", "cherry" };
    for ([_]bool{ false, true }) |multi| {
        var storage = ui.MultiPicker.Storage(3, 32){};
        var model = Model{ .picker = if (multi)
            .{ .multi = try storage.init(labels) }
        else
            .{ .single = try storage.base.init(labels) } };
        var s = try ui.testing.init(t.allocator, &model, 50, 6, .{ .focused_input = true });
        defer s.deinit();
        _ = s.step(0);
        try t.expect(s.textCursor() != null);
        s.feed("\x1b[O");
        s.paste("cherry");
        s.feed("\x14\t\r");
        try t.expect(!s.finished() and !model.accepted);
        try s.resize(24, 4);
        _ = s.step(0);
        try t.expect(s.textCursor() == null);
        s.feed("\x1b[I");
        _ = s.step(0);
        try t.expect(s.textCursor() != null);
        s.feed("\x1b[B\r");
        try t.expect(s.finished() and model.accepted);
        switch (model.picker) {
            .single => |*p| try t.expectEqual(1, p.selected().?),
            .multi => |*p| {
                var indices: [3]usize = undefined;
                try t.expectEqualSlices(usize, &.{1}, try p.collect(&indices));
            },
        }
    }
}

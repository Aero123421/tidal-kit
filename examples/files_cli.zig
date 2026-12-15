//! Files command line. All strings borrow the caller's argument storage.
const std = @import("std");
const ui = @import("tidal");
const Text = []const u8;
const eq = std.mem.eql;

pub const usage =
    \\Usage: files [options] [--] [DIRECTORY]
    \\
    \\Browse the current directory or DIRECTORY. Use arrows to move, Enter to
    \\open a directory or print an absolute file path, and Backspace to go up.
    \\Press / to filter, . to toggle hidden entries, Tab for preview, F2 for path,
    \\F1 for the current keys or q to cancel. In a filter, ? and q are text.
    \\
    \\  --theme NAME            harbor (default), paper, dark or light
    \\  --density NAME          compact, regular (default) or spacious
    \\  --hidden                Include names starting with a dot
    \\  --filter QUERY          Start with a single-line UTF-8 filter (256 bytes max)
    \\  --multi                 Space marks files, F3 reviews, Enter sends the list
    \\                        In the filter, Enter marks and Space types a space
    \\  --print0                Write the original path and a NUL to redirected stdout
    \\  --snapshot WIDTH HEIGHT Print a plain view without opening a terminal
    \\  --inspect-layout W H    Freeze a W by H view. Tab details, Esc back, F12 again
    \\  -h, --help              Print this help
    \\
    \\Selection normally prints one path followed by a newline. Use --print0
    \\for names containing control bytes or invalid UTF-8.
    \\
;

pub const max_filter = 256;
pub const Size = struct { w: usize, h: usize };
pub const Options = struct {
    path: Text = ".",
    hidden: bool = false,
    filter: Text = "",
    multi: bool = false,
    print0: bool = false,
    system: ui.design.System = .{},
    snapshot: ?Size = null,
    inspect_layout: ?Size = null,
    help: bool = false,
};

/// Reject controls, line breaks and directional overrides in single-line text.
pub fn safeText(text: Text) bool {
    const view = std.unicode.Utf8View.init(text) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| switch (cp) {
        0...31, 127...159, 0x061c, 0x200e, 0x200f, 0x2028...0x202e, 0x2066...0x2069 => return false,
        else => {},
    };
    return true;
}

fn axis(text: Text) !usize {
    if (text.len == 0 or std.mem.indexOfNone(u8, text, "0123456789") != null) return error.Usage;
    const n = std.fmt.parseInt(usize, text, 10) catch return error.Usage;
    if (n == 0 or n > ui.Grid.max_axis) return error.Usage;
    return n;
}

fn theme(name: Text) !ui.design.Preset {
    if (eq(u8, name, "harbor")) return .harbor;
    if (eq(u8, name, "paper")) return .paper;
    if (eq(u8, name, "dark")) return .high_contrast_dark;
    if (eq(u8, name, "light")) return .high_contrast_light;
    return error.Usage;
}

pub fn parse(args: []const Text) !Options {
    var opts = Options{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (eq(u8, arg, "--")) {
            i += 1;
            break;
        }
        if (!std.mem.startsWith(u8, arg, "-")) break;
        if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) return .{ .help = true };
        if (eq(u8, arg, "--hidden")) {
            opts.hidden = true;
        } else if (eq(u8, arg, "--multi")) {
            opts.multi = true;
        } else if (eq(u8, arg, "--print0")) {
            opts.print0 = true;
        } else if ((eq(u8, arg, "--snapshot") or eq(u8, arg, "--inspect-layout")) and i + 2 < args.len) {
            const w = try axis(args[i + 1]);
            const h = try axis(args[i + 2]);
            const field = if (eq(u8, arg, "--snapshot")) &opts.snapshot else &opts.inspect_layout;
            if (w > ui.Grid.max_cells / h or field.* != null) return error.Usage;
            field.* = .{ .w = w, .h = h };
            i += 2;
        } else if (eq(u8, arg, "--theme") and i + 1 < args.len) {
            i += 1;
            opts.system.theme = ui.design.preset(try theme(args[i]));
        } else if (eq(u8, arg, "--density") and i + 1 < args.len) {
            i += 1;
            opts.system.density = std.meta.stringToEnum(ui.design.Density, args[i]) orelse return error.Usage;
        } else if (eq(u8, arg, "--filter") and i + 1 < args.len) {
            i += 1;
            opts.filter = args[i];
            var buffer: [max_filter]u8 = undefined;
            var editor = ui.widgets.Editor.init(&buffer);
            if (!editor.set(opts.filter)) return error.Usage;
        } else return error.Usage;
    }
    if (opts.snapshot != null and opts.print0) return error.Usage;
    if (i < args.len) {
        if (i + 1 != args.len or args[i].len == 0) return error.Usage;
        opts.path = args[i];
    }
    return opts;
}

test "Files defaults, help and literal directory names" {
    const t = std.testing;
    try t.expectEqualDeep(Options{}, try parse(&.{}));
    try t.expect((try parse(&.{"-h"})).help);
    try t.expect((try parse(&.{"--help"})).help);
    const opts = try parse(&.{ "--print0", "--hidden", "--filter", "東京", "--", "--help" });
    try t.expect(opts.print0 and opts.hidden and !opts.help);
    try t.expectEqualStrings("--help", opts.path);
    try t.expectEqualStrings("東京", opts.filter);
}

test "Files appearance and snapshot limits" {
    const t = std.testing;
    const opts = try parse(&.{ "--theme", "paper", "--density", "compact", "--snapshot", "8192", "128", "a b" });
    try t.expectEqual(ui.design.preset(.paper), opts.system.theme);
    try t.expectEqual(ui.design.Density.compact, opts.system.density);
    try t.expect(opts.snapshot.?.w == 8192 and opts.snapshot.?.h == 128);
    try t.expectEqualStrings("a b", opts.path);
    try t.expectEqual(.high_contrast_dark, try theme("dark"));
    try t.expectEqual(.high_contrast_light, try theme("light"));
}

test "Files rejects unsafe filters, malformed dimensions and conflicting outputs" {
    const t = std.testing;
    _ = try parse(&.{ "--filter", "é" ** 128 });
    for ([_]Text{ "é" ** 129, "a\nb", "\x1b", "\xff", "\u{9b}", "\u{202e}", "\u{200b}", "\u{feff}" }) |bad| {
        try t.expectError(error.Usage, parse(&.{ "--filter", bad }));
    }
    for ([_][]const Text{
        &.{"--unknown"},               &.{ "one", "two" },              &.{""},                            &.{"--filter"},
        &.{ "--theme", "red" },        &.{ "--density", "wide" },       &.{ "--snapshot", "5" },           &.{ "--snapshot", "1", "0" },
        &.{ "--snapshot", "-1", "8" }, &.{ "--snapshot", "8193", "1" }, &.{ "--snapshot", "8192", "129" }, &.{ "--snapshot", "80", "12", "--print0" },
    }) |args| try t.expectError(error.Usage, parse(args));
}

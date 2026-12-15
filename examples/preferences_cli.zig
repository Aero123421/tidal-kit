//! Inputs and stream policy for the notification preferences example.
const std = @import("std");
const ui = @import("tidal");
const Text = []const u8;
const eq = std.mem.eql;

pub const usage =
    \\Usage: preferences [--from FILE|-] [--ja] [--mono]
    \\                   [--snapshot | --svg] [--width N --height N]
    \\
    \\Edit a notification profile. F1 lists keys. Ctrl+S reviews. Esc goes back.
    \\Print writes one JSON record to stdout. Cancelling writes nothing.
    \\  --from PATH    Start with {"name":"Ari","daily_digest":false} from a
    \\                 UTF-8 file or pipe (-), up to 16 KiB. Default is a sample.
    \\  --ja           Use Japanese labels
    \\  --mono         Disable color
    \\  --snapshot     Export the initial screen as text without opening a terminal
    \\  --svg          Export the same screen as SVG
    \\  --width N --height N   Set the export size (default 60 by 14)
    \\  -h, --help     Print this help
    \\
;

pub const Settings = struct { name: Text, daily_digest: bool };
pub const sample = Settings{ .name = "佐藤 美咲", .daily_digest = true };
pub const Options = struct {
    ja: bool = false,
    color: ?ui.renderer.Mode = null,
    mode: enum { edit, snapshot, svg, help } = .edit,
    width: usize = 60,
    height: usize = 14,
    path: ?Text = null,

    pub fn parse(args: []const Text) !Options {
        var o = Options{};
        var sized = false;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) return .{ .mode = .help };
            if (eq(u8, arg, "--ja")) {
                o.ja = true;
            } else if (eq(u8, arg, "--mono")) {
                o.color = .mono;
            } else if (eq(u8, arg, "--from")) {
                if (o.path != null) return error.DuplicateInput;
                i += 1;
                if (i == args.len or args[i].len == 0) return error.ExpectedPath;
                o.path = args[i];
            } else if (eq(u8, arg, "--width") or eq(u8, arg, "--height")) {
                i += 1;
                if (i == args.len) return error.ExpectedSize;
                const size = std.fmt.parseUnsigned(usize, args[i], 10) catch return error.InvalidSize;
                if (size == 0 or size > ui.Grid.max_axis) return error.InvalidSize;
                if (eq(u8, arg, "--width")) o.width = size else o.height = size;
                sized = true;
            } else if (eq(u8, arg, "--snapshot") or eq(u8, arg, "--svg")) {
                if (o.mode != .edit) return error.ConflictingOutputs;
                o.mode = if (eq(u8, arg, "--snapshot")) .snapshot else .svg;
            } else return error.UnknownOption;
        }
        if (o.width > ui.Grid.max_cells / o.height) return error.InvalidSize;
        if (sized and o.mode == .edit) return error.ExpectedExport;
        return o;
    }
};

/// The caller owns the returned name.
pub fn read(a: std.mem.Allocator, path: Text) !Settings {
    const pipe = eq(u8, path, "-");
    const file = if (pipe) std.io.getStdIn() else try std.fs.cwd().openFile(path, .{});
    defer if (!pipe) file.close();
    if (pipe) {
        if (file.isTty()) return error.PipeInputExpected;
    } else if ((try file.stat()).kind != .file) return error.ExpectedRegularFile;
    const bytes = try file.readToEndAlloc(a, 16 * 1024);
    defer a.free(bytes);
    return decode(a, bytes);
}

fn decode(a: std.mem.Allocator, bytes: Text) !Settings {
    // Zig also accepts an array of byte values for []const u8. Require a JSON string.
    const Input = struct { name: std.json.Value, daily_digest: bool };
    const parsed = std.json.parseFromSlice(Input, a, bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidProfile,
    };
    defer parsed.deinit();
    if (parsed.value.name != .string) return error.InvalidProfile;
    return .{ .name = try a.dupe(u8, parsed.value.name.string), .daily_digest = parsed.value.daily_digest };
}

pub fn write(a: std.mem.Allocator, out: std.fs.File, value: Settings) !void {
    var buf = std.ArrayList(u8).init(a);
    defer buf.deinit();
    try std.json.stringify(value, .{}, buf.writer());
    try buf.append('\n');
    try ui.terminal.writeUtf8(out, buf.items);
}

test "limits, conflicting outputs and input errors are reported before opening a terminal" {
    const t = std.testing;
    try t.expectError(error.ExpectedExport, Options.parse(&.{ "--height", "6" }));
    try t.expectError(error.InvalidSize, Options.parse(&.{ "--snapshot", "--height", "0" }));
    try t.expectError(error.InvalidSize, Options.parse(&.{ "--snapshot", "--width", "8192", "--height", "8192" }));
    try t.expectError(error.ExpectedPath, Options.parse(&.{"--from"}));
    try t.expectError(error.DuplicateInput, Options.parse(&.{ "--from", "a", "--from", "-" }));
    try t.expectError(error.ConflictingOutputs, Options.parse(&.{ "--snapshot", "--svg" }));
    try t.expectError(error.UnknownOption, Options.parse(&.{"--save"}));
    try t.expect((try Options.parse(&.{"-h"})).mode == .help);
}

test "profile schema is strict even when the JSON reader accepts an array of bytes" {
    const t = std.testing;
    const decoded = try decode(t.allocator, "{\"name\":\"\\u4eac子\",\"daily_digest\":false}");
    defer t.allocator.free(decoded.name);
    try t.expectEqualStrings("京子", decoded.name);
    try t.expect(!decoded.daily_digest);
    for ([_]Text{
        "{\"name\":[65],\"daily_digest\":true}",
        "{\"name\":\"Lee\",\"daily_digest\":1}",
        "{\"name\":\"Lee\",\"daily_digest\":false,\"extra\":true}",
        "{\"name\":\"Lee\",\"name\":\"Mia\",\"daily_digest\":false}",
        "{\"name\":\"Lee\"}",
        "{\"name\":\"Lee\",\"daily_digest\":false}[]",
        "{}",
    }) |invalid| try t.expectError(error.InvalidProfile, decode(t.allocator, invalid));
}

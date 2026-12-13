//! Pipe UTF-8 lines in, search on /dev/tty, print one selected line.
const std = @import("std");
const ui = @import("tidal");

const Model = struct {
    picker: ui.Picker,
    chosen: ?usize = null,

    pub fn event(self: *Model, ev: ui.input.Event) ui.app.Action {
        switch (self.picker.handle(ev)) {
            .chosen => |i| {
                self.chosen = i;
                return .quit;
            },
            .cancelled => return .quit,
            .changed, .rejected => return .redraw,
            .ignored => return .ignore,
        }
    }

    pub fn draw(self: *Model, canvas: ui.Canvas, _: ui.app.Frame) void {
        self.picker.draw(canvas, .{});
    }
};

fn choose() !void {
    const allocator = std.heap.page_allocator;
    const stdin = std.io.getStdIn();
    if (stdin.isTty()) return error.PipeOrRedirectInput;
    const max_bytes = 256 * 1024;
    const data = try allocator.alloc(u8, max_bytes + 1);
    defer allocator.free(data);
    const n = try stdin.readAll(data);
    if (n == 0 or n > max_bytes) return error.InvalidInputSize;

    var labels: [4096][]const u8 = undefined;
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, data[0..n], '\n');
    while (lines.next()) |raw| {
        const newline = lines.peek() != null;
        if (!newline and raw.len == 0) break;
        if (count == labels.len) return error.TooManyLabels;
        const label = if (newline and std.mem.endsWith(u8, raw, "\r")) raw[0 .. raw.len - 1] else raw;
        if (label.len == 0 or label.len > 4096) return error.InvalidLabelLength;
        // Keep stdout safe to print, even if it goes directly to a terminal.
        var it = (try std.unicode.Utf8View.init(label)).iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp < 32 or (cp >= 127 and cp <= 159)) return error.ControlCharacterInLabel;
        }
        labels[count] = label;
        count += 1;
    }

    var indices: [labels.len]usize = undefined;
    var scratch: ui.Picker.LineBuffer = undefined;
    var model = Model{ .picker = try ui.Picker.initLinePrompt(labels[0..count], &indices, &scratch) };
    try ui.run(allocator, &model, .{
        .terminal = .{ .controlling_tty = true, .inline_rows = 6, .focus = true, .standalone = true },
    });
    if (model.chosen) |i| try std.io.getStdOut().writer().print("{s}\n", .{labels[i]});
}

pub fn main() u8 {
    choose() catch |err| {
        const message = switch (@as(anyerror, err)) {
            error.PipeOrRedirectInput => "pipe or redirect UTF-8 lines into choose",
            error.InvalidInputSize => "expected 1 byte to 256 KiB of input",
            error.TooManyLabels => "too many labels (maximum 4096)",
            error.InvalidLabelLength => "expected 1–4096 bytes per label",
            error.InvalidUtf8, error.ControlCharacterInLabel => "expected UTF-8 labels without control characters",
            error.NotATerminal, error.NotForeground => "a foreground terminal is required",
            else => @errorName(err),
        };
        std.debug.print("choose: {s}\n", .{message});
        return 1;
    };
    return 0;
}

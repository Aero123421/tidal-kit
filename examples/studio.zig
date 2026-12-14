//! Tidal Studio. Bare terminals get a cell-native layout of the same model.
const std = @import("std");
const ui = @import("tidal");
const Studio = @import("studio_model.zig").Studio;
const help =
    \\Tidal Studio   [--auto | --kitty | --cells] [--still] [--eco] [--compress] [--budget BPS] [--scene 1..3] [--fps 1..60]
    \\               [--frame WIDTH HEIGHT SECONDS > image.ppm]
    \\Space play or pause, Left / Right scene, Up / Down speed, Tab focus, Enter activate
    \\A settings, I / K intensity, B / N brightness, R reset, H hide UI, M switch view, Q quit
    \\Auto uses pixels in supported local terminals. Choose --cells to force text.
    \\
;
pub fn main() !void {
    const a = std.heap.page_allocator;
    var args = try std.process.argsWithAllocator(a);
    defer args.deinit();
    _ = args.next();
    var options = ui.hybrid.Options{ .toggle_key = 'm', .app = .{ .fps = 20, .terminal = .{ .standalone = true, .quit_during_output = true, .mouse = true, .focus = true } } };
    var m = Studio{};
    var eco = false;
    var capture: ?ui.terminal.Size = null;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return std.io.getStdOut().writeAll(help);
        if (std.mem.eql(u8, arg, "--compress")) {
            options.compress = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--budget")) {
            options.bytes_per_second = try std.fmt.parseInt(u32, args.next() orelse return error.MissingBudget, 10);
            continue;
        }
        if (std.mem.eql(u8, arg, "--eco")) {
            eco = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--auto")) options.mode = .auto else if (std.mem.eql(u8, arg, "--cells")) options.mode = .cells else if (std.mem.eql(u8, arg, "--kitty")) options.mode = .kitty else if (std.mem.eql(u8, arg, "--still")) options.app.reduced_motion = true else if (std.mem.eql(u8, arg, "--scene")) {
            const scene = try std.fmt.parseInt(u8, args.next() orelse return error.MissingScene, 10);
            if (scene < 1 or scene > 3) return error.UnknownScene;
            m.scene = scene - 1;
        } else if (std.mem.eql(u8, arg, "--fps")) {
            const hz = try std.fmt.parseInt(u16, args.next() orelse return error.MissingRate, 10);
            if (hz == 0 or hz > 60) return error.InvalidRate;
            options.app.fps = hz;
            options.max_pixel_fps = hz;
        } else if (std.mem.eql(u8, arg, "--frame")) {
            const w = try std.fmt.parseInt(usize, args.next() orelse return error.MissingWidth, 10);
            const h = try std.fmt.parseInt(usize, args.next() orelse return error.MissingHeight, 10);
            m.time = try std.fmt.parseFloat(f32, args.next() orelse return error.MissingTime);
            if (!std.math.isFinite(m.time) or m.time < 0 or m.time > 3600) return error.InvalidTime;
            capture = .{ .w = w, .h = h };
        } else return error.UnknownOption;
    }
    if (capture) |sz| {
        const file = std.io.getStdOut();
        if (file.isTty()) return error.RedirectFrameToFile;
        var buffers = ui.hybrid.Buffers{};
        defer buffers.deinit(a);
        _ = try buffers.resize(a, sz.w, sz.h);
        const surface = buffers.surface();
        try m.drawPixels(surface.canvas(), .{ .clock = .{ .seconds = 0, .focused = true, .last = .{} }, .cells = sz, .scratch = buffers.scratch() });
        try file.writer().print("P6\n{d} {d}\n255\n", .{ sz.w, sz.h });
        return file.writeAll(surface.bytes);
    }
    if (eco) {
        options.app.fps = @min(options.app.fps, 12);
        options.limit = .{ .w = 640, .h = 400 };
    }
    try ui.hybrid.run(a, &m, options);
}
test {
    _ = Studio;
}

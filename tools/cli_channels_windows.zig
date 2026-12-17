// WinGet links tidal.exe from dist/windows-x64/bin on PATH. Follow the
// link before locating the SDK, and leave the caller's working directory alone.
const std = @import("std");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const exe = std.fs.selfExePathAlloc(allocator) catch |err| blk: {
        // Some Wine versions cannot resolve the image path by file handle.
        var buf: [32768]u16 = undefined;
        const len = std.os.windows.kernel32.GetModuleFileNameW(null, &buf, buf.len);
        if (len == 0 or len == buf.len) return err;
        break :blk try std.unicode.wtf16LeToWtf8Alloc(allocator, buf[0..len]);
    };
    const script = try std.fs.path.resolve(allocator, &.{ exe, "..", "..", "..", "..", "tidal" });
    std.fs.accessAbsolute(script, .{}) catch {
        std.debug.print("Cannot find {s}. Keep tidal.exe in the complete SDK.\n", .{script});
        return 1;
    };

    var env = try std.process.getEnvMap(allocator);
    try env.put("TIDAL_SDK_LAUNCHER", "tidal");
    // Search explicit PATH directories only. A project may have its own python.exe.
    var dirs = std.mem.tokenizeScalar(u8, env.get("PATH") orelse "", ';');
    const python = while (dirs.next()) |raw| {
        const dir = std.mem.trim(u8, raw, "\"");
        if (!std.fs.path.isAbsolute(dir)) continue;
        const candidate = try std.fs.path.join(allocator, &.{ dir, "python.exe" });
        std.fs.accessAbsolute(candidate, .{}) catch continue;
        break candidate;
    } else {
        std.debug.print("Install Python 3.9+ and add python.exe to PATH.\n", .{});
        return 1;
    };
    const args = try std.process.argsAlloc(allocator);
    var argv = std.ArrayList([]const u8).init(allocator);
    try argv.appendSlice(&.{ python, "-I", "-B", script });
    try argv.appendSlice(args[1..]);
    var child = std.process.Child.init(argv.items, allocator);
    child.env_map = &env;
    const term = child.spawnAndWait() catch |err| {
        std.debug.print("Cannot start {s} ({s}). Check Python 3.9+ on PATH.\n", .{ python, @errorName(err) });
        return 1;
    };
    return switch (term) {
        .Exited => |code| code,
        else => 1,
    };
}

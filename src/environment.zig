//! Read terminal hints in both standalone programs and foreign hosts.
const std = @import("std");
const builtin = @import("builtin");

// In a library the host owns the entry point. On Linux without a libc
// dependency Zig's standalone std.os.environ slice is not initialized.
// Query the host C runtime without changing the link mode of executables.
const host_environment = builtin.os.tag == .linux and builtin.output_mode == .Lib and !builtin.link_libc;
const Host = struct {
    extern fn getenv(name: [*:0]const u8) ?[*:0]const u8;
};

pub fn has(comptime key: [:0]const u8) bool {
    if (host_environment) return if (Host.getenv(key.ptr)) |v| v[0] != 0 else false;
    return std.process.hasNonEmptyEnvVarConstant(key);
}

/// Bound the length on all systems. The conversion buffer is used only on
/// Windows. Consume the result before the next environment change.
pub fn get(comptime key: [:0]const u8, buf: []u8) []const u8 {
    if (builtin.os.tag == .windows) {
        const name = comptime std.unicode.utf8ToUtf16LeStringLiteral(key);
        const value = std.process.getenvW(name) orelse return "";
        if (value.len > buf.len) return "";
        for (value, 0..) |c, i| buf[i] = if (c <= 127) @intCast(c) else return "";
        return buf[0..value.len];
    }
    const value = if (host_environment)
        std.mem.span(Host.getenv(key.ptr) orelse return "")
    else
        std.posix.getenv(key) orelse return "";
    return if (value.len > buf.len) "" else value;
}

pub fn remote() bool {
    return has("SSH_TTY") or has("SSH_CONNECTION") or has("SSH_CLIENT");
}

pub fn multiplexer() bool {
    return has("TMUX") or has("STY") or has("ZELLIJ");
}

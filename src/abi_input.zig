//! Wire format shared by native and WebAssembly controls. Event words
//! always use the little-endian encoding emitted by tidal_parser_step.
const std = @import("std");
const input = @import("input.zig");

fn decode(raw: *const [6]u32) ?input.Event {
    const tag, const code, const cp, const mask, const x, const y = raw.*;
    if (mask > 7) return null;
    const mods = input.Mods{ .ctrl = mask & 1 != 0, .alt = mask & 2 != 0, .shift = mask & 4 != 0 };
    return switch (tag) {
        1 => if (code > @intFromEnum(input.Code.f12) or cp > 0x10ffff or (cp >= 0xd800 and cp <= 0xdfff)) null else .{
            .key = .{ .code = @enumFromInt(code), .cp = @intCast(cp), .mods = mods },
        },
        2 => if (code > @intFromEnum(input.MouseButton.wheel_right) or cp > @intFromEnum(input.MouseKind.move)) null else .{
            .mouse = .{ .button = @enumFromInt(code), .kind = @enumFromInt(cp), .mods = mods, .x = x, .y = y },
        },
        3 => if (cp <= 1) .{ .focus = cp == 1 } else null,
        4 => .paste_begin,
        5 => if (cp <= 255) .{ .paste_byte = @intCast(cp) } else null,
        6 => .paste_end,
        else => null,
    };
}

/// Host-endian scalar fields, as in enum tidal_key_code and tidal_mod.
pub fn keyFromCodes(code: u32, cp: u32, mods: u32) ?input.Key {
    const event = decode(&.{ 1, code, cp, mods, 0, 0 }) orelse return null;
    return event.key;
}

pub fn eventFromWords(in: ?*const [6]u32) ?input.Event {
    const raw = in orelse return null;
    var words: [6]u32 = undefined;
    for (raw, 0..) |word, i| words[i] = std.mem.littleToNative(u32, word);
    return decode(&words);
}

/// The optional native-endian pixel record must belong to the same cell.
pub fn eventWithPixels(words: ?*const [6]u32, pixel: ?*const [4]u32) ?input.Event {
    var ev = eventFromWords(words) orelse return null;
    if (pixel) |px| {
        const x, const y, const w, const h = px.*;
        if (ev != .mouse or (x | y | w | h) > 65535 or w == 0 or h == 0 or
            x / w != ev.mouse.x or y / h != ev.mouse.y) return null;
        ev.mouse.pixel = .{ .x = @intCast(x), .y = @intCast(y), .cell_w = @intCast(w), .cell_h = @intCast(h) };
    }
    return ev;
}

//! Bounded streaming decoder for a UTF-8 terminal using 7-bit VT escapes.
//! Feed one byte, deliver its event if any, then drain until null. Before
//! each subsequent byte the caller must have delivered pending events.
//! All returned events own their data. No storage scales with paste size.
//!
//! Bracketed paste is forwarded as opaque bytes until the first exact end
//! delimiter. Pasted bytes may include controls and invalid UTF-8. Never
//! dispatch paste events as shortcuts or write their contents to a raw TTY.
//! A sender can forge a delimiter. This protocol does not authenticate input.
const std = @import("std");

pub const Mods = struct {
    ctrl: bool = false,
    alt: bool = false,
    shift: bool = false,
};

pub const Code = enum {
    char,
    enter,
    tab,
    escape,
    backspace,
    up,
    down,
    left,
    right,
    home,
    end,
    page_up,
    page_down,
    insert,
    delete,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
};

pub const Key = struct {
    code: Code,
    /// Unicode scalar for .char only. Raw text retains its case. An ASCII
    /// capital does not imply Shift unless the protocol reports Shift.
    cp: u21 = 0,
    mods: Mods = .{},

    pub fn isCtrl(self: Key, cp: u21) bool {
        return self.code == .char and self.cp == cp and self.mods.ctrl and !self.mods.shift and !self.mods.alt;
    }

    /// Standard button activation. Leave modified keys to the host.
    pub fn activates(self: Key) bool {
        return !self.mods.ctrl and !self.mods.alt and !self.mods.shift and
            (self.code == .enter or (self.code == .char and self.cp == ' '));
    }
};

pub const MouseKind = enum { press, release, move };
pub const MouseButton = enum { left, middle, right, none, wheel_up, wheel_down, wheel_left, wheel_right };
pub const Mouse = struct {
    /// Coordinates are zero-based and may be outside the current view.
    x: usize,
    y: usize,
    /// Present only when the host knows the pixel origin and cell size.
    /// Top-left pixel is (0,0), regardless of the wire convention.
    pixel: ?Pixel = null,
    button: MouseButton,
    kind: MouseKind,
    mods: Mods = .{},

    pub const Pixel = struct { x: u16, y: u16, cell_w: u16, cell_h: u16 };
    pub const Position = struct { x: f64, y: f64 };

    /// Fractional terminal cells at the center of the reported pixel. On
    /// ordinary cell terminals this is the center of the cell instead.
    pub fn position(m: Mouse) Position {
        if (m.pixel) |p| {
            if (p.cell_w != 0 and p.cell_h != 0) return .{
                .x = (@as(f64, @floatFromInt(p.x)) + 0.5) / @as(f64, @floatFromInt(p.cell_w)),
                .y = (@as(f64, @floatFromInt(p.y)) + 0.5) / @as(f64, @floatFromInt(p.cell_h)),
            };
        }
        return .{ .x = @as(f64, @floatFromInt(m.x)) + 0.5, .y = @as(f64, @floatFromInt(m.y)) + 0.5 };
    }
};

pub const Event = union(enum) {
    key: Key,
    mouse: Mouse,
    focus: bool,
    paste_begin,
    paste_byte: u8,
    paste_end,
};

fn key(code: Code, mods: Mods) Event {
    return .{ .key = .{ .code = code, .mods = mods } };
}

fn character(cp: u21, mods: Mods) Event {
    return .{ .key = .{ .code = .char, .cp = cp, .mods = mods } };
}

/// Legacy C0 keys are ambiguous. Prefer the terminal's editing key for
/// BS, HT, LF, CR and DEL. CSI-u can encode Ctrl+I and friends distinctly.
fn plain(cp: u21, mods: Mods) Event {
    const code: Code = switch (cp) {
        8, 127 => .backspace,
        9 => .tab,
        10, 13 => .enter,
        27 => .escape,
        else => {
            if (cp >= 32) return character(cp, mods);
            var m = mods;
            m.ctrl = true;
            return character(switch (cp) {
                0 => ' ',
                1...26 => cp + 'a' - 1,
                else => cp + 64,
            }, m);
        },
    };
    return key(code, mods);
}

fn modifiers(n: u32) ?Mods {
    if (n == 0 or n > 8) return null;
    const v = n - 1;
    return .{ .shift = v & 1 != 0, .alt = v & 2 != 0, .ctrl = v & 4 != 0 };
}

fn number(s: []const u8) ?u32 {
    if (s.len == 0 or s.len > 7) return null;
    var n: u32 = 0;
    for (s) |b| {
        if (!std.ascii.isDigit(b)) return null;
        n = n * 10 + (b - '0');
    }
    return n;
}

/// Untranslated SGR coordinates, including a possible signed margin.
/// The ordinary parser only accepts one-based cell reports. Hosts that
/// negotiate pixel input can opt into these wire values via feedReport.
pub const SgrMouse = struct {
    x: i32,
    y: i32,
    button: MouseButton,
    kind: MouseKind,
    mods: Mods,

    pub fn cells(m: SgrMouse) ?Event {
        if (m.x <= 0 or m.y <= 0) return null;
        return m.at(@intCast(m.x - 1), @intCast(m.y - 1), null);
    }

    pub fn at(m: SgrMouse, x: usize, y: usize, pixel: ?Mouse.Pixel) Event {
        return .{ .mouse = .{ .button = m.button, .kind = m.kind, .x = x, .y = y, .pixel = pixel, .mods = m.mods } };
    }

    fn coordinate(s: []const u8) ?i32 {
        const negative = s.len > 0 and s[0] == '-';
        const n = number(if (negative) s[1..] else s) orelse return null;
        if (n > 65535 or (negative and n == 0)) return null;
        const value: i32 = @intCast(n);
        return if (negative) -value else value;
    }

    fn parse(args: []const u8, release: bool) ?SgrMouse {
        var it = std.mem.splitScalar(u8, args, ';');
        const bits = number(it.next() orelse return null) orelse return null;
        const x = coordinate(it.next() orelse return null) orelse return null;
        const y = coordinate(it.next() orelse return null) orelse return null;
        if (it.next() != null or bits >= 128) return null;
        const button: MouseButton = switch (bits & 67) {
            0 => .left,
            1 => .middle,
            2 => .right,
            3 => .none,
            64 => .wheel_up,
            65 => .wheel_down,
            66 => .wheel_left,
            else => .wheel_right,
        };
        return .{
            .button = button,
            .kind = if (release) .release else if (bits & 32 != 0) .move else .press,
            .x = x,
            .y = y,
            .mods = .{ .shift = bits & 4 != 0, .alt = bits & 8 != 0, .ctrl = bits & 16 != 0 },
        };
    }
};

/// Out-of-band control replies for terminal hosts. Paste data never
/// produces a report. No extra state is kept on the parser.
pub const Report = union(enum) { pointer: SgrMouse, mode_1016: u8 };

/// CSI 16 t returns CSI 6 ; height ; width t. Keep this reply separate
/// from mouse reports so existing hosts never interpret it as input.
pub const CellSize = struct {
    w: u16,
    h: u16,

    fn parse(args: []const u8) ?CellSize {
        var it = std.mem.splitScalar(u8, args, ';');
        if (!std.mem.eql(u8, it.next().?, "6")) return null;
        const h = number(it.next() orelse return null) orelse return null;
        const w = number(it.next() orelse return null) orelse return null;
        if (it.next() != null or w == 0 or h == 0 or w > 65535 or h > 65535) return null;
        return .{ .w = @intCast(w), .h = @intCast(h) };
    }
};

fn tilde(n: u32) ?Code {
    return switch (n) {
        1, 7 => .home,
        2 => .insert,
        3 => .delete,
        4, 8 => .end,
        5 => .page_up,
        6 => .page_down,
        11 => .f1,
        12 => .f2,
        13 => .f3,
        14 => .f4,
        15 => .f5,
        17 => .f6,
        18 => .f7,
        19 => .f8,
        20 => .f9,
        21 => .f10,
        23 => .f11,
        24 => .f12,
        else => null,
    };
}

fn encodedKey(cp: u32, mods: Mods) ?Event {
    if (cp > 0x10ffff or (cp >= 0xd800 and cp <= 0xdfff)) return null;
    return plain(@intCast(cp), mods);
}

fn control(args: []const u8, final: u8, ss3: bool, report: ?*?Report) ?Event {
    if (!ss3) {
        if (args.len == 0 and (final == 'I' or final == 'O')) return .{ .focus = final == 'I' };
        if (args.len > 0 and args[0] == '<' and (final == 'M' or final == 'm')) {
            const mouse = SgrMouse.parse(args[1..], final == 'm') orelse return null;
            const answer = report orelse return mouse.cells();
            answer.* = .{ .pointer = mouse };
            return null;
        }
        if (report) |answer| {
            if (final == 'y' and args.len == 8 and std.mem.startsWith(u8, args, "?1016;") and
                args[6] >= '0' and args[6] <= '4' and args[7] == '$')
            {
                answer.* = .{ .mode_1016 = args[6] - '0' };
                return null;
            }
        }
    }
    var it = std.mem.splitScalar(u8, args, ';');
    const first = it.next().?;
    const a = if (first.len == 0) 1 else number(first) orelse return null;
    const second = it.next();
    const b = if (second) |s| number(s) orelse return null else if (ss3) a else 1;
    var mods = modifiers(b) orelse return null;
    if (it.next()) |third| {
        // xterm modifyOtherKeys
        if (ss3 or final != '~' or a != 27 or it.next() != null) return null;
        return encodedKey(number(third) orelse return null, mods);
    }
    if (!ss3 and first.len != 0) {
        if (final == 'u') return encodedKey(a, mods);
        if (final == '~') return key(tilde(a) orelse return null, mods);
    }
    if (a != 1 and (!ss3 or second != null)) return null;
    const code: Code = switch (final) {
        'A' => .up,
        'B' => .down,
        'C' => .right,
        'D' => .left,
        'H' => .home,
        'F' => .end,
        'M' => if (ss3) .enter else return null, // Application keypad Enter
        'P' => .f1,
        'Q' => .f2,
        'R' => .f3,
        'S' => .f4,
        'Z' => blk: {
            mods.shift = true;
            break :blk .tab;
        },
        else => return null,
    };
    return key(code, mods);
}

pub const Parser = struct {
    const State = enum { ground, esc, utf8, csi, ss3, linux_fn, discard, paste };
    const terminator = "\x1b[201~";

    state: State = .ground,
    buf: [40]u8 = undefined,
    len: u8 = 0,
    alt: bool = false,
    // A false terminator prefix may produce several paste bytes on a
    // single input byte. Replay the prefix from the literal above.
    pending: u8 = 0,
    at: u8 = 0,
    retry: ?u8 = null,

    pub fn reset(self: *Parser) void {
        self.* = .{};
    }

    /// Hosts can inspect framing without interpreting pasted control bytes.
    /// An idle gap alone is never a reason to switch to key input.
    pub fn inPaste(self: *const Parser) bool {
        return self.state == .paste;
    }

    /// Drop an incomplete delimiter but keep the rest of this paste inert.
    pub fn restartPaste(self: *Parser) void {
        std.debug.assert(self.inPaste());
        self.* = .{ .state = .paste };
    }

    /// Start or restart a short inter-byte timer while true. Bracketed
    /// paste deliberately has no idle timeout. Use reset on stream close.
    pub fn needsTimeout(self: *const Parser) bool {
        return self.state != .ground and self.state != .paste;
    }

    /// Unicode input can span several reads on a remote session. Hosts can
    /// wait longer for a complete scalar without delaying a standalone Esc.
    pub fn pendingUtf8(self: *const Parser) bool {
        return self.state == .utf8;
    }

    /// Unlike a partial CSI, SS3 or UTF-8 scalar, Escape can be a complete
    /// key by itself. Hosts must resolve it before reading later input.
    pub fn loneEscape(self: *const Parser) bool {
        return self.state == .esc;
    }

    /// Expire an incomplete escape or text sequence after an idle gap.
    pub fn timeout(self: *Parser) ?Event {
        if (!self.needsTimeout()) return null;
        const state = self.state;
        self.state = .ground;
        self.len = 0;
        return switch (state) {
            .esc => key(.escape, .{}),
            .utf8 => character(0xfffd, .{ .alt = self.alt }),
            else => null,
        };
    }

    /// Call until null after each feed. Handles false paste terminators
    /// and resynchronization after malformed UTF-8 without losing bytes.
    pub fn drain(self: *Parser) ?Event {
        if (self.at < self.pending) {
            const i = self.at;
            self.at += 1;
            return .{ .paste_byte = terminator[i] };
        }
        if (self.retry) |b| {
            self.retry = null;
            return self.feed(b);
        }
        return null;
    }

    fn paste(self: *Parser, b: u8) ?Event {
        if (b == terminator[self.len]) {
            self.len += 1;
            if (self.len != terminator.len) return null;
            self.len = 0;
            self.state = .ground;
            return .paste_end;
        }
        if (self.len == 0) return .{ .paste_byte = b };
        self.pending = self.len;
        self.len = 0;
        self.retry = b;
        return self.drain();
    }

    fn begin(self: *Parser, b: u8, alt: bool) ?Event {
        self.len = 0;
        if (b == 27) {
            self.state = .esc;
            return if (alt) key(.escape, .{}) else null;
        }
        self.state = .ground;
        if (b < 128) return plain(b, .{ .alt = alt });
        if (b < 0xc2 or b > 0xf4) return character(0xfffd, .{ .alt = alt });
        self.state = .utf8;
        self.alt = alt;
        self.buf[0] = b;
        self.len = 1;
        return null;
    }

    /// Supply exactly one byte. Then call drain until null before proceeding.
    pub fn feed(self: *Parser, b: u8) ?Event {
        return self.feedReport(b, null);
    }

    /// Like feed, but return SGR pointer packets and mode 1016 status
    /// separately so the host can decide which coordinate space is active.
    /// A byte produces at most one event or report. Drain as usual.
    pub fn feedReport(self: *Parser, b: u8, report: ?*?Report) ?Event {
        return self.feedMeasured(b, report, null);
    }

    /// Like feedReport, with a separate output for cell-size replies.
    /// Bracketed paste contents stay literal, including terminal replies.
    pub fn feedMeasured(self: *Parser, b: u8, report: ?*?Report, size: ?*?CellSize) ?Event {
        if (report) |r| r.* = null;
        if (size) |s| s.* = null;
        self.pending = 0;
        self.at = 0;
        self.retry = null;
        switch (self.state) {
            .ground => return self.begin(b, false),
            .esc => {
                if (b != '[' and b != 'O') return self.begin(b, true);
                self.state = if (b == '[') .csi else .ss3;
            },
            .utf8 => {
                if (b & 0xc0 != 0x80) {
                    const invalid = self.timeout();
                    // Arm the new sequence before returning so callers
                    // computing their deadline after feed see it immediately.
                    if (b == 27 or (b >= 0xc2 and b <= 0xf4)) {
                        _ = self.begin(b, false);
                    } else {
                        self.retry = b;
                    }
                    return invalid;
                }
                self.buf[self.len] = b;
                self.len += 1;
                const n = std.unicode.utf8ByteSequenceLength(self.buf[0]) catch unreachable;
                if (self.len < n) return null;
                const cp = std.unicode.utf8Decode(self.buf[0..n]) catch 0xfffd;
                self.len = 0;
                self.state = .ground;
                return character(cp, .{ .alt = self.alt });
            },
            .paste => return self.paste(b),
            .linux_fn => {
                self.state = .ground;
                return switch (b) {
                    'A'...'E' => key(@enumFromInt(@intFromEnum(Code.f1) + (b - 'A')), .{}),
                    0...0x1f, 0x7f...0xff => self.begin(b, false),
                    else => null,
                };
            },
            .ss3, .csi, .discard => {
                if (b < 0x20 or b >= 0x7f) return self.begin(b, false);
                if (b < 0x40) {
                    if (self.len == self.buf.len) {
                        self.state = .discard;
                    } else {
                        self.buf[self.len] = b;
                        self.len += 1;
                    }
                    return null;
                }
                const kind = self.state;
                const args = self.buf[0..self.len];
                self.state = .ground;
                self.len = 0;
                if (kind == .discard) return null;
                // The Linux console sends ESC [[ A through ESC [[ E for
                // F1–F5. The second '[' is not the end of this sequence.
                if (kind == .csi and b == '[' and args.len == 0) {
                    self.state = .linux_fn;
                    return null;
                }
                if (kind == .csi and b == '~' and std.mem.eql(u8, args, "200")) {
                    self.state = .paste;
                    return .paste_begin;
                }
                if (kind == .csi and b == 't') {
                    if (size) |s| s.* = CellSize.parse(args);
                    return null;
                }
                return control(args, b, kind == .ss3, report);
            },
        }
        return null;
    }
};

fn expectEvents(bytes: []const u8, expected: []const Event) !void {
    var p: Parser = .{};
    var i: usize = 0;
    for (bytes) |b| {
        var current = p.feed(b);
        while (current) |event| : (current = p.drain()) {
            try std.testing.expect(i < expected.len);
            try std.testing.expectEqualDeep(expected[i], event);
            i += 1;
        }
    }
    try std.testing.expectEqual(expected.len, i);
    try std.testing.expect(!p.needsTimeout());
}

test "raw, UTF-8, Alt and Ctrl keys are distinct" {
    try expectEvents("Z海🌀\x1bあ\x1ba\x03\r\x7f\t", &.{
        character('Z', .{}),                character('海', .{}),            character('🌀', .{}),
        character('あ', .{ .alt = true }), character('a', .{ .alt = true }), character('c', .{ .ctrl = true }),
        key(.enter, .{}),                   key(.backspace, .{}),             key(.tab, .{}),
    });
    try std.testing.expect(plain(3, .{}).key.isCtrl('c'));
    try std.testing.expect(!plain(3, .{ .alt = true }).key.isCtrl('c'));
}

test "CSI, SS3, modifiers, basic CSI-u and modifyOtherKeys" {
    try expectEvents("\x1b[A\x1bOF\x1bOP\x1b[1;5D\x1b[6;3~\x1b[24~\x1b[Z\x1b[13;2u\x1b[27;7;97~", &.{
        key(.up, .{}),                                  key(.end, .{}), key(.f1, .{}),                 key(.left, .{ .ctrl = true }),
        key(.page_down, .{ .alt = true }),              key(.f12, .{}), key(.tab, .{ .shift = true }), key(.enter, .{ .shift = true }),
        character('a', .{ .ctrl = true, .alt = true }),
    });
}

test "Linux console F1 through F5 consume the final byte exactly once" {
    try expectEvents("\x1b[[A\x1b[[B\x1b[[C\x1b[[D\x1b[[E\x1b[17~a", &.{
        key(.f1, .{}), key(.f2, .{}), key(.f3, .{}), key(.f4, .{}), key(.f5, .{}), key(.f6, .{}), character('a', .{}),
    });
    try expectEvents("\x1b[[X\x1b[[\x1b[B", &.{key(.down, .{})});
    var parser = Parser{};
    try std.testing.expect(parser.feed(27) == null and parser.loneEscape());
    for ("[[") |b| try std.testing.expect(parser.feed(b) == null and !parser.loneEscape());
    try std.testing.expect(parser.needsTimeout() and parser.timeout() == null);
    try std.testing.expectEqualDeep(character('A', .{}), parser.feed('A').?);
}

test "word motion and erase keys preserve reported modifiers across terminal encodings" {
    try expectEvents("\x1b[1;6D\x1b[1;4C\x1b[3;5~\x1b[127;5u\x1b[27;5;127~\x1b\x7f\x08\x7f", &.{
        key(.left, .{ .ctrl = true, .shift = true }), key(.right, .{ .alt = true, .shift = true }),
        key(.delete, .{ .ctrl = true }),              key(.backspace, .{ .ctrl = true }),
        key(.backspace, .{ .ctrl = true }),           key(.backspace, .{ .alt = true }),
        key(.backspace, .{}),                         key(.backspace, .{}),
    });
}

test "application keypad Enter uses SS3, never CSI or pasted bytes" {
    try expectEvents("\x1bOM\x1bO1;5M\x1b[M\x1b[1;5M", &.{
        key(.enter, .{}), key(.enter, .{ .ctrl = true }),
    });
    try expectEvents("\x1b[200~\x1bOM\x1b[201~", &.{
        .paste_begin, .{ .paste_byte = 27 }, .{ .paste_byte = 'O' }, .{ .paste_byte = 'M' }, .paste_end,
    });
}

test "SGR mouse coordinates, modifiers, drag, wheel and focus" {
    try expectEvents("\x1b[I\x1b[<28;1;20M\x1b[<34;1;20M\x1b[<0;2;1m\x1b[<65;10;9M\x1b[O", &.{
        .{ .focus = true },
        .{ .mouse = .{ .x = 0, .y = 19, .kind = .press, .button = .left, .mods = .{ .ctrl = true, .shift = true, .alt = true } } },
        .{ .mouse = .{ .x = 0, .y = 19, .kind = .move, .button = .right } },
        .{ .mouse = .{ .x = 1, .y = 0, .kind = .release, .button = .left } },
        .{ .mouse = .{ .x = 9, .y = 8, .kind = .press, .button = .wheel_down } },
        .{ .focus = false },
    });
}

test "paste isolates controls and preserves overlapping delimiter prefixes" {
    const data = "\x00\x03\r\n\x1b[A\x1b[200~\x1b[201!\x1b\x1b[2\x1b[20\x1b[201\x1b[201\xff海\x1b";
    var expected: [data.len + 3]Event = undefined;
    expected[0] = .paste_begin;
    for (data, 0..) |b, i| expected[i + 1] = .{ .paste_byte = b };
    expected[data.len + 1] = .paste_end;
    expected[data.len + 2] = character('c', .{ .ctrl = true });
    try expectEvents("\x1b[200~" ++ data ++ "\x1b[201~\x03", &expected);
}

test "timeout expires lone Esc, malformed CSI and truncated UTF-8, never paste" {
    var p: Parser = .{};
    try std.testing.expect(p.feed(27) == null and p.needsTimeout());
    try std.testing.expectEqualDeep(key(.escape, .{}), p.timeout().?);
    try std.testing.expect(!p.needsTimeout());
    for ("\x1b[12;") |b| try std.testing.expect(p.feed(b) == null);
    try std.testing.expect(p.needsTimeout() and p.timeout() == null);
    try std.testing.expect(p.feed(0xe0) == null);
    try std.testing.expectEqualDeep(character(0xfffd, .{}), p.timeout().?);
    try std.testing.expect(p.feed(0xe0) == null);
    try std.testing.expectEqualDeep(character(0xfffd, .{}), p.feed(27).?);
    try std.testing.expect(p.needsTimeout());
    try std.testing.expectEqualDeep(key(.escape, .{}), p.timeout().?);
    for ("\x1b[200~\x1b[") |b| _ = p.feed(b);
    try std.testing.expect(!p.needsTimeout() and p.timeout() == null);
    for ("201") |b| try std.testing.expect(p.feed(b) == null);
    try std.testing.expect(p.feed('~').? == .paste_end);
}

test "Unicode framing distinguishes a UTF-8 split from a standalone Escape" {
    var p: Parser = .{};
    try std.testing.expect(!p.pendingUtf8());
    try std.testing.expect(p.feed(27) == null and p.needsTimeout() and !p.pendingUtf8());
    for ("🦊"[0..3]) |b| {
        try std.testing.expect(p.feed(b) == null and p.needsTimeout() and p.pendingUtf8());
    }
    try std.testing.expectEqualDeep(character('🦊', .{ .alt = true }), p.feed("🦊"[3]).?);
    try std.testing.expect(!p.needsTimeout() and !p.pendingUtf8());
    for ("\x1b[200~") |b| _ = p.feed(b);
    try std.testing.expectEqual("海"[0], p.feed("海"[0]).?.paste_byte);
    try std.testing.expect(!p.needsTimeout() and !p.pendingUtf8());
}

test "invalid or oversized sequences are discarded through their final byte" {
    try expectEvents("\x1b[" ++ ("3" ** 2048) ++ "~\x1b[<5;0;0M\x1b[<1;1;65536M\x1b[1114112u\x1b[55296u\x1b[1;9D\x1b[2;1;2;3~\x1b[99999999~Z", &.{character('Z', .{})});
    const bad = character(0xfffd, .{});
    try expectEvents("\xff\xc1\xe2\x82A\xf4\x90\x80\x80\xe0\x1b[B", &.{ bad, bad, bad, character('A', .{}), bad, bad, key(.down, .{}) });
}

test "bounded progress across arbitrary bytes and idle gaps" {
    var prng = std.Random.DefaultPrng.init(0x725561);
    const rand = prng.random();
    var p: Parser = .{};
    for (0..65536) |i| {
        const b = rand.int(u8);
        _ = p.feed(b);
        var count: usize = 0;
        while (p.drain() != null) {
            count += 1;
            try std.testing.expect(count < 6);
        }
        if (i % 23 == 0) _ = p.timeout();
        if (i % 509 == 0) p.reset();
    }
}

test "paste quarantine forgets split terminators and keeps residual shortcuts inert" {
    var p: Parser = .{};
    for ("\x1b[200~abc\x1b[20") |b| _ = p.feed(b);
    try std.testing.expect(p.inPaste());
    p.restartPaste();
    for ("1~q\x03\x13") |b| try std.testing.expectEqual(b, p.feed(b).?.paste_byte);
    for ("\x1b[201") |b| try std.testing.expect(p.feed(b) == null);
    try std.testing.expect(p.feed('~').? == .paste_end);
    try std.testing.expect(!p.inPaste());
    try std.testing.expect(p.feed(3).?.key.isCtrl('c'));
}

test "pixel report framing retains signed margins and rejects unrelated sequences" {
    var parser: Parser = .{};
    var answer: ?Report = null;
    const t = std.testing;
    for ("\x1b[?1016;2$") |b| {
        try t.expect(parser.feedReport(b, &answer) == null and answer == null);
        try t.expect(parser.drain() == null);
    }
    try t.expect(parser.feedReport('y', &answer) == null and answer.?.mode_1016 == 2);
    for ("\x1b[<0;-4;0") |b| try t.expect(parser.feedReport(b, &answer) == null and answer == null);
    try t.expect(parser.feedReport('m', &answer) == null);
    const mouse = answer.?.pointer;
    try t.expect(mouse.x == -4 and mouse.y == 0 and mouse.kind == .release and mouse.cells() == null);
    const bad = "\x1b[?1016;1y\x1b[?1016;5$y\x1bO?1016;1$y\x1b[?1016;1;2$y\x1b[?1015;2$y" ++
        "\x1b[<35;4;-0M\x1b[<35;1;-65536m\x1b[<35;1;-M\x1b[<35;3;65536M\x1b[<35;3;4;5M";
    for (bad) |b| try t.expect(parser.feedReport(b, &answer) == null and answer == null);
    try t.expectEqualDeep(character('q', .{}), parser.feedReport('q', &answer).?);
    try expectEvents("\x1b[?1016;2$y\x1b[<0;-4;0m", &.{});
}

test "pixel replies and reports in a paste remain exact literal bytes" {
    const data = "\x1b[?1016;2$y\x1b[<35;39;0M\x1b[<0;12;3m\x1b[?1016;1$y\x1b[20";
    var bytes: [data.len]u8 = undefined;
    var n: usize = 0;
    var parser: Parser = .{};
    var report: ?Report = null;
    for ("\x1b[200~" ++ data ++ "\x1b[201~") |b| {
        var event = parser.feedReport(b, &report);
        try std.testing.expect(report == null);
        while (event) |e| : (event = parser.drain()) switch (e) {
            .paste_begin, .paste_end => {},
            .paste_byte => |byte| {
                bytes[n] = byte;
                n += 1;
            },
            else => return error.ExpectedPaste,
        };
    }
    try std.testing.expect(!parser.inPaste());
    try std.testing.expectEqualStrings(data, bytes[0..n]);
}

//! Windows console backend. Input is consumed as UTF-16 console records.
//! Only the output code page changes. A Terminal must own its console until
//! restore(). Do not share or copy an active Terminal.
const std = @import("std");
const win = std.os.windows;
const k32 = win.kernel32;
const io = @import("terminal.zig");
const Waker = @import("waker.zig");
const input = @import("input.zig");
const Options = io.Options;
const Event = input.Event;
const ms = std.time.ns_per_ms;
const forever = std.math.maxInt(u64);
const utf8 = 65001;

const Flag = struct {
    const processed: u32 = 0x01;
    const line: u32 = 0x02;
    const echo: u32 = 0x04;
    const window: u32 = 0x08;
    const mouse: u32 = 0x10;
    const quick_edit: u32 = 0x40;
    const extended: u32 = 0x80;
    const vt_input: u32 = 0x200;
};

fn inputMode(saved: u32, mouse: bool) u32 {
    const raw = saved & ~(Flag.processed | Flag.line | Flag.echo | Flag.quick_edit | Flag.mouse | Flag.vt_input);
    return raw | Flag.extended | Flag.window | (if (mouse) Flag.mouse else 0);
}

// Win32 INPUT_RECORD and associated types. Verify the ABI even in the
// host-independent input tests. All union members are 32-bit aligned.
const KeyRecord = extern struct {
    down: i32,
    repeats: u16,
    vk: u16,
    scan: u16,
    unit: u16,
    state: u32,
};
const MouseRecord = extern struct {
    position: win.COORD,
    buttons: u32,
    state: u32,
    flags: u32,
};
const Record = extern struct {
    tag: u16,
    data: extern union {
        key: KeyRecord,
        mouse: MouseRecord,
        focused: i32,
        size: win.COORD,
    },
};
const Cursor = extern struct { size: u32, visible: i32 };
comptime {
    if (@sizeOf(Record) != 20 or @offsetOf(Record, "data") != 4 or
        @sizeOf(KeyRecord) != 16 or @sizeOf(MouseRecord) != 16 or
        @offsetOf(KeyRecord, "unit") != 10 or @sizeOf(Cursor) != 8)
        @compileError("Unexpected Windows console record layout");
}
extern "kernel32" fn ReadConsoleInputW(console: win.HANDLE, records: [*]Record, capacity: u32, read: *u32) callconv(.winapi) win.BOOL;
extern "kernel32" fn PeekConsoleInputW(console: win.HANDLE, records: [*]Record, capacity: u32, read: *u32) callconv(.winapi) win.BOOL;
extern "kernel32" fn GetNumberOfConsoleInputEvents(console: win.HANDLE, count: *u32) callconv(.winapi) win.BOOL;
extern "kernel32" fn GetConsoleCursorInfo(console: win.HANDLE, cursor: *Cursor) callconv(.winapi) win.BOOL;
extern "kernel32" fn SetConsoleCursorInfo(console: win.HANDLE, cursor: *const Cursor) callconv(.winapi) win.BOOL;

// A UTF-8 chunk fits in the same number of UTF-16 units. Start each
// conversion at a scalar boundary so a pair never straddles two chunks.
fn consoleChunk(bytes: []const u8, dest: *[1024]u16) !struct { bytes: usize, units: usize } {
    var end = @min(bytes.len, dest.len);
    if (end < bytes.len) {
        while (end != 0 and bytes[end] & 0xc0 == 0x80) end -= 1;
        if (end == 0) return error.InvalidUtf8;
    }
    return .{ .bytes = end, .units = try std.unicode.utf8ToUtf16Le(dest, bytes[0..end]) };
}

/// Status output must work without changing another program's console mode.
pub fn outputSize(file: std.fs.File) ?io.Size {
    var mode: u32 = undefined;
    const required = Flag.processed | win.ENABLE_VIRTUAL_TERMINAL_PROCESSING;
    if (k32.GetConsoleMode(file.handle, &mode) == 0 or mode & required != required) return null;
    var screen: win.CONSOLE_SCREEN_BUFFER_INFO = undefined;
    if (k32.GetConsoleScreenBufferInfo(file.handle, &screen) == 0) return null;
    return windowSize(screen.srWindow);
}

/// Print a result without depending on the caller's console code page.
pub fn writeUtf8(file: std.fs.File, text: []const u8) !void {
    var mode: u32 = undefined;
    if (k32.GetConsoleMode(file.handle, &mode) == 0) return file.writeAll(text);
    var buf: [1024]u16 = undefined;
    var rest = text;
    while (rest.len != 0) {
        const chunk = try consoleChunk(rest, &buf);
        var offset: usize = 0;
        while (offset < chunk.units) {
            var written: u32 = undefined;
            if (k32.WriteConsoleW(file.handle, buf[offset..].ptr, @intCast(chunk.units - offset), &written, null) == 0 or written == 0)
                return error.ConsoleWriteFailed;
            offset += written;
        }
        rest = rest[chunk.bytes..];
    }
}

test "complete UTF-16 console chunks even at a split supplementary character" {
    var buf: [1024]u16 = undefined;
    const sample = "A" ** 1023 ++ "🌊音";
    const first = try consoleChunk(sample, &buf);
    try std.testing.expectEqual(@as(usize, 1023), first.bytes);
    try std.testing.expectEqual(first.bytes, first.units);
    const last = try consoleChunk(sample[first.bytes..], &buf);
    try std.testing.expectEqual(sample.len - first.bytes, last.bytes);
    try std.testing.expectEqualSlices(u16, &.{ 0xd83c, 0xdf0a, 0x97f3 }, buf[0..last.units]);
    try std.testing.expectError(error.InvalidUtf8, consoleChunk("\xf0\x9f", &buf));
}

// CONIN$ and CONOUT$ resolve only against the caller's attached console.
// Do not attach, allocate a console, or redirect the host's standard handles.
fn consoleHandle(comptime input_side: bool, private: bool) !win.HANDLE {
    if (!private)
        return win.GetStdHandle(if (input_side) win.STD_INPUT_HANDLE else win.STD_OUTPUT_HANDLE) catch error.NotATerminal;
    const name = std.unicode.utf8ToUtf16LeStringLiteral(if (input_side) "CONIN$" else "CONOUT$");
    const handle = k32.CreateFileW(name, win.GENERIC_READ | win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE, null, win.OPEN_EXISTING, 0, null);
    if (handle == win.INVALID_HANDLE_VALUE) return error.NotATerminal;
    return handle;
}

pub const Terminal = struct {
    options: Options,
    external_stop: std.atomic.Value(bool) = .init(false),
    in: win.HANDLE,
    out: win.HANDLE,
    owns_handles: bool = false,
    saved_in: u32,
    saved_out: u32,
    saved_cp: u32,
    saved_cursor: Cursor,
    saved_attr: u16,
    clock: std.time.Timer,
    decoder: Decoder = .{},
    records: [64]Record = undefined,
    input_generation: usize = 0,
    cursor: usize = 0,
    used: usize = 0,
    queued_tail: u32 = 0,
    last_input: u64 = 0,
    active: bool = true,
    repaint: bool = false,

    /// Open attached Win32 console handles. Roll back setup if any later
    /// step fails, including a partially written VT mode sequence.
    pub fn init(options: Options) !Terminal {
        if (options.inline_rows != 0) return error.UnsupportedTerminalOptions;
        const private = options.controlling_tty;
        const in = try consoleHandle(true, private);
        errdefer if (private) win.CloseHandle(in);
        const out = try consoleHandle(false, private);
        errdefer if (private) win.CloseHandle(out);
        var in_mode: u32 = undefined;
        var out_mode: u32 = undefined;
        var screen: win.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        var cursor: Cursor = undefined;
        if (k32.GetConsoleMode(in, &in_mode) == 0 or k32.GetConsoleMode(out, &out_mode) == 0 or
            k32.GetConsoleScreenBufferInfo(out, &screen) == 0 or GetConsoleCursorInfo(out, &cursor) == 0)
            return error.NotATerminal;
        const cp = k32.GetConsoleOutputCP();
        if (cp == 0) return error.ConsoleEncodingUnavailable;
        var self = Terminal{
            .options = options,
            .in = in,
            .out = out,
            .owns_handles = private,
            .saved_in = in_mode,
            .saved_out = out_mode,
            .saved_cp = cp,
            .saved_cursor = cursor,
            .saved_attr = screen.wAttributes,
            .clock = try std.time.Timer.start(),
        };
        if (k32.SetConsoleMode(out, out_mode | Flag.processed | win.ENABLE_VIRTUAL_TERMINAL_PROCESSING) == 0)
            return error.VirtualTerminalUnavailable;
        errdefer _ = k32.SetConsoleMode(out, out_mode);
        if (cp != utf8 and k32.SetConsoleOutputCP(utf8) == 0) return error.ConsoleEncodingUnavailable;
        errdefer if (cp != utf8) {
            _ = k32.SetConsoleOutputCP(cp);
        };
        if (k32.SetConsoleMode(in, inputMode(in_mode, options.mouse)) == 0) return error.ConsoleInputMode;
        errdefer {
            self.setModes(false) catch {};
            _ = SetConsoleCursorInfo(out, &cursor);
            _ = k32.SetConsoleTextAttribute(out, screen.wAttributes);
            _ = self.restoreInput();
        }
        try self.setModes(true);
        return self;
    }

    fn restoreInput(self: *Terminal) bool {
        // Quick Edit can only be changed with ENABLE_EXTENDED_FLAGS set.
        const ext = k32.SetConsoleMode(self.in, self.saved_in | Flag.extended);
        return k32.SetConsoleMode(self.in, self.saved_in) != 0 and ext != 0;
    }

    /// Restore the original modes, output code page, cursor and attributes.
    /// Does not close the standard handles, which belong to the host process.
    pub fn restore(self: *Terminal) !void {
        if (!self.active) return;
        defer if (self.owns_handles) {
            win.CloseHandle(self.out);
            win.CloseHandle(self.in);
        };
        // Attempt every restoration step, including when the output pipe fails.
        const output = self.setModes(false);
        const cursor = SetConsoleCursorInfo(self.out, &self.saved_cursor);
        const attrs = k32.SetConsoleTextAttribute(self.out, self.saved_attr);
        const restored_in = self.restoreInput();
        const cp = self.saved_cp == utf8 or k32.SetConsoleOutputCP(self.saved_cp) != 0;
        const restored_out = k32.SetConsoleMode(self.out, self.saved_out);
        self.active = false;
        try output;
        if (!restored_in or !cp or restored_out == 0 or cursor == 0 or attrs == 0) return error.ConsoleRestoreFailed;
    }

    pub fn deinit(self: *Terminal) void {
        self.restore() catch {};
    }

    /// Raw byte sink for rendering only. Draw external text via Canvas.text.
    pub fn writer(self: *const Terminal) std.fs.File.Writer {
        return (std.fs.File{ .handle = self.out }).writer();
    }

    fn setModes(self: *const Terminal, enable: bool) !void {
        var buf: [96]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buf);
        try io.writeModes(stream.writer(), self.options, enable);
        try self.writer().writeAll(stream.getWritten());
    }

    pub fn size(self: *const Terminal) !io.Size {
        if (!self.active) return error.TerminalClosed;
        const rect = try self.window();
        return windowSize(rect);
    }

    fn window(self: *const Terminal) !win.SMALL_RECT {
        var screen: win.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (k32.GetConsoleScreenBufferInfo(self.out, &screen) == 0) return error.WindowSizeUnavailable;
        return screen.srWindow;
    }

    // The payload is the backing buffer, which can exceed the visible
    // window. Even if a burst ends at the old size, cells may have been lost.
    fn resizeBurst(self: *Terminal) void {
        self.repaint = true;
        self.decoder.wheel = .{};
        while (self.cursor < self.used and self.records[self.cursor].tag == 4)
            self.cursor += 1;
    }

    pub fn takeResize(self: *Terminal) bool {
        defer self.repaint = false;
        return self.repaint;
    }

    /// Return one event. A finite wait also returns null on a resize, so the
    /// host can re-query the visible window. A negative wait requires an event.
    pub fn next(self: *Terminal, timeout_ms: i32) !?Event {
        return self.nextWithWaker(timeout_ms, null);
    }

    /// A pending notification also ends the wait. Consume it with waker.take().
    pub fn nextWithWaker(self: *Terminal, timeout_ms: i32, waker: ?*const Waker) !?Event {
        if (!self.active) return error.TerminalClosed;
        const deadline = if (timeout_ms < 0) forever else self.clock.read() +| (@as(u64, @intCast(timeout_ms)) * ms);
        var polled = false;
        while (try self.readEvent(deadline, &polled, waker)) |ev| {
            const guarding = self.decoder.boundary.skip_enter;
            const deliver = try self.decoder.deliver(ev);
            // A private reader takes only one record per syscall. Snapshot
            // the pending suffix when a stale gesture ends, before invoking
            // user code. Never peek past this snapshot or drain typeahead.
            if (self.owns_handles and !guarding and self.decoder.boundary.skip_enter) {
                if (GetNumberOfConsoleInputEvents(self.in, &self.queued_tail) == 0)
                    self.queued_tail = 0;
            }
            if (deliver) return ev;
        }
        return null;
    }

    // Check the remainder of this read and a bounded peek. A private
    // session reads one record at a time, including modifier and key releases.
    // Never consume the next console reader's keys to detect a gesture.
    fn isolated(self: *Terminal) bool {
        if (hasKeyDown(self.records[self.cursor + 1 .. self.used])) return false;
        var ahead: [8]Record = undefined;
        var count: u32 = 0;
        if (PeekConsoleInputW(self.in, &ahead, ahead.len, &count) == 0 or count == ahead.len) return false;
        return !hasKeyDown(ahead[0..count]);
    }

    fn readEvent(self: *Terminal, deadline: u64, polled: *bool, waker: ?*const Waker) !?Event {
        while (true) {
            if (self.decoder.drain()) |ev| return ev;
            if (self.cursor < self.used) {
                const rec = &self.records[self.cursor];
                switch (rec.tag) {
                    1 => {
                        const k = &rec.data.key;
                        if (self.options.canInterruptPaste() and self.decoder.paste and
                            recoveryKey(k.*, self.clock.read() -| self.last_input) and self.isolated())
                        {
                            self.cursor += 1;
                            self.last_input = self.clock.read();
                            return self.decoder.interrupt();
                        }
                        const event = self.decoder.readKey(k);
                        if (k.repeats == 0) self.cursor += 1;
                        if (self.decoder.needsTimeout() or self.decoder.retry != null or
                            (self.decoder.paste and k.down != 0 and (k.unit != 0 or event != null)))
                            self.last_input = self.clock.read();
                        if (event) |ev| return ev;
                    },
                    2 => {
                        self.cursor += 1;
                        if (self.options.mouse) {
                            if (self.decoder.mouse(rec.data.mouse, try self.window(), self.options.hover)) |ev| return ev;
                        }
                    },
                    4 => {
                        self.resizeBurst();
                        if (deadline != forever) return null;
                    },
                    16 => {
                        self.cursor += 1;
                        if (rec.data.focused == 0) {
                            self.decoder.buttons = 0;
                            self.decoder.wheel = .{};
                        }
                        if (self.options.focus) return .{ .focus = rec.data.focused != 0 };
                    },
                    else => self.cursor += 1,
                }
                continue;
            }
            const now = self.clock.read();
            var expire = self.decoder.deadline(self.options, self.last_input);
            // Match POSIX: an already queued low surrogate or VT suffix
            // gets one zero-time wait after a slow host callback.
            const lone_esc = self.decoder.high == null and self.decoder.parser.loneEscape();
            if (now >= expire and (polled.* or lone_esc)) {
                expire = forever;
                if (self.decoder.timeout()) |ev| return ev;
            }
            if (polled.* and now >= deadline) return null;
            const delay = io.pollDelay(now, @min(deadline, expire));
            polled.* = true;
            const wait: win.DWORD = if (delay < 0) win.INFINITE else @intCast(delay);
            const ready = if (waker) |w|
                k32.WaitForMultipleObjects(2, &.{ self.in, w.handle }, 0, wait)
            else
                k32.WaitForSingleObject(self.in, wait);
            switch (ready) {
                win.WAIT_OBJECT_0 => {},
                win.WAIT_OBJECT_0 + 1 => return if (now >= expire) self.decoder.timeout() else null,
                win.WAIT_TIMEOUT => continue,
                else => return error.ConsoleWaitFailed,
            }
            var n: u32 = 0;
            // In a pipeline, leave typeahead following the selection in
            // the console for its next reader. Never flush the input queue.
            const capacity: u32 = if (self.owns_handles) 1 else self.records.len;
            if (ReadConsoleInputW(self.in, &self.records, capacity, &n) == 0 or n == 0) return error.EndOfStream;
            self.used = n;
            self.cursor = 0;
            const adjacent = self.decoder.boundary.skip_enter and self.queued_tail != 0;
            self.queued_tail -|= n;
            self.decoder.boundary.beginRead();
            self.decoder.boundary.skip_enter = adjacent;
            self.input_generation +%= 1;
        }
    }
};

fn windowSize(r: win.SMALL_RECT) io.Size {
    return .{
        .w = @intCast(@max(0, @as(i32, r.Right) - r.Left + 1)),
        .h = @intCast(@max(0, @as(i32, r.Bottom) - r.Top + 1)),
    };
}
fn isHigh(unit: u16) bool {
    return unit >= 0xd800 and unit <= 0xdbff;
}
fn isLow(unit: u16) bool {
    return unit >= 0xdc00 and unit <= 0xdfff;
}
fn modifiers(state: u32) input.Mods {
    return .{ .alt = state & 3 != 0, .ctrl = state & 12 != 0, .shift = state & 16 != 0 };
}

fn hasKeyDown(records: []const Record) bool {
    for (records) |rec| if (rec.tag == 1 and rec.data.key.down != 0) return true;
    return false;
}

fn recoveryKey(k: KeyRecord, idle_ns: u64) bool {
    const mods = modifiers(k.state);
    return idle_ns >= 500 * ms and k.down != 0 and k.repeats == 1 and
        k.vk == 'C' and k.unit == 3 and mods.ctrl and !mods.shift and !mods.alt;
}

// Native console records carry a signed delta in the high word. Conhost
// forwards WM_MOUSE[H]WHEEL (120 per detent), while Microsoft's SGR input
// parser synthesizes exactly +/-128 per step. VT bytes bypass this entirely.
const Wheel = struct {
    const max_steps = 16;

    horizontal: i16 = 0,
    vertical: i16 = 0,
    last: input.Mouse = .{ .x = 0, .y = 0, .kind = .press, .button = .none },
    remaining: u8 = 0,

    fn add(self: *Wheel, raw: i16, horizontal: bool) ?Event {
        const delta: i32 = switch (raw) {
            -128 => -120,
            128 => 120,
            else => raw,
        };
        const pending = if (horizontal) &self.horizontal else &self.vertical;
        const total = delta + pending.*;
        const steps = @divTrunc(total, 120);
        // Bound the work ahead of the next record even for extreme deltas.
        pending.* = if (@abs(steps) > max_steps) 0 else @intCast(@rem(total, 120));
        if (steps == 0) return null;
        self.remaining = @intCast(@min(@abs(steps), max_steps) - 1);
        self.last.button = if (horizontal)
            (if (steps < 0) .wheel_left else .wheel_right)
        else
            (if (steps < 0) .wheel_down else .wheel_up);
        return .{ .mouse = self.last };
    }
};

/// Consume raw key events as native keys and preserve unassociated VT input
/// (e.g. bracketed paste boundaries relayed by a host) via the common parser.
/// A forwarded Escape uses the same short deadline as the POSIX backend.
const Decoder = struct {
    parser: input.Parser = .{},
    boundary: @import("input_boundary.zig").Boundary = .{},
    wire_mouse: bool = false,
    paste: bool = false,
    discarding: bool = false,
    high: ?u16 = null,
    high_repeats: u16 = 1,
    retry: ?KeyRecord = null,
    utf8_buf: [4]u8 = undefined,
    pos: usize = 0,
    len: usize = 0,
    buttons: u32 = 0,
    wheel: Wheel = .{},

    // Do not let a split end marker or half a surrogate escape quarantine.
    fn interrupt(self: *Decoder) error{ PasteInterrupted, PasteResumed } {
        self.high = null;
        if (self.discarding) {
            self.parser.reset();
            self.paste = false;
            self.discarding = false;
            _ = self.boundary.finishPaste(.gesture);
            return error.PasteResumed;
        }
        self.parser.restartPaste();
        self.discarding = true;
        return error.PasteInterrupted;
    }

    fn deliver(self: *Decoder, ev: Event) error{PasteResumed}!bool {
        // Complete Win32 mouse records are independent of any partial VT
        // packet still in the parser. Only forwarded SGR uses that prefix.
        defer self.wire_mouse = false;
        // Native FOCUS_EVENT records are independent of the paste stream.
        // Losing one here leaves the host with stale focus after recovery.
        if (!self.discarding or ev == .focus) {
            if (ev == .mouse and !self.wire_mouse)
                return self.boundary.pointer(ev.mouse, self.boundary.buffered != .current and ev.mouse.kind == .press);
            return self.boundary.deliver(ev);
        }
        if (ev == .paste_end) {
            self.discarding = false;
            _ = self.boundary.finishPaste(.delimiter);
            return error.PasteResumed;
        }
        return false;
    }

    fn track(self: *Decoder, event: Event) Event {
        switch (event) {
            .mouse => self.wire_mouse = true,
            .paste_begin => self.paste = true,
            .paste_end => self.paste = false,
            else => {},
        }
        return event;
    }

    fn drain(self: *Decoder) ?Event {
        if (self.wheel.remaining != 0) {
            self.wheel.remaining -= 1;
            return .{ .mouse = self.wheel.last };
        }
        while (true) {
            if (self.parser.drain()) |e| return self.track(e);
            if (self.pos == self.len) break;
            const b = self.utf8_buf[self.pos];
            self.pos += 1;
            self.boundary.byte(b);
            if (self.parser.feed(b)) |e| return self.track(e);
        }
        if (self.retry) |k| {
            self.retry = null;
            return self.key(k);
        }
        return null;
    }

    fn byteStream(self: *Decoder, cp: u21) ?Event {
        self.len = std.unicode.utf8Encode(cp, &self.utf8_buf) catch unreachable;
        self.pos = 0;
        return self.drain();
    }

    // Keep malformed UTF-16 distinct from literal U+FFFD inside a paste.
    // An invalid UTF-8 byte lets the editor reject the whole transaction.
    // Feed the parser so a partial end delimiter still drains in order.
    fn malformedUnit(self: *Decoder) ?Event {
        return if (self.paste) self.parser.feed(0xff) else self.byteStream(0xfffd);
    }

    fn needsTimeout(self: *const Decoder) bool {
        return self.high != null or self.parser.needsTimeout();
    }

    fn deadline(self: *const Decoder, options: Options, since: u64) u64 {
        if (!self.needsTimeout()) return forever;
        const gap: u64 = if (self.high != null or self.parser.pendingUtf8()) options.unicode_ms else options.escape_ms;
        return since +| (gap * ms);
    }

    fn timeout(self: *Decoder) ?Event {
        if (self.parser.timeout()) |ev| return ev;
        if (self.high != null) {
            self.high = null;
            return self.malformedUnit();
        }
        return null;
    }

    // A UTF-16 surrogate pair can have repeat counts on both records.
    // Replay the complete scalar from the low record, restoring the high
    // unit for each repetition. No expanded queue or per-repeat allocation.
    fn readKey(self: *Decoder, k: *KeyRecord) ?Event {
        const pair: u16 = if (isLow(k.unit)) self.high orelse 0 else 0;
        if (pair != 0) k.repeats = @max(k.repeats, self.high_repeats);
        const event = self.key(k.*);
        if (k.down != 0 and k.repeats > 1 and !isHigh(k.unit)) {
            k.repeats -= 1;
            if (pair != 0) {
                self.high = pair;
                self.high_repeats = 1;
            }
        } else k.repeats = 0;
        return event;
    }

    fn key(self: *Decoder, k: KeyRecord) ?Event {
        // A keyboard action can change the target or its modifiers.
        self.wheel = .{};
        // Alt-numpad composition can deliver a scalar on Alt key release.
        if (k.down == 0 and !(k.vk == 0x12 and k.unit != 0)) return null;
        if (k.unit == 0 and (k.vk == 0x10 or k.vk == 0x11 or k.vk == 0x12 or k.vk == 0x14)) return null;
        var cp: u21 = k.unit;
        if (self.high) |hi| {
            self.high = null;
            if (!isLow(k.unit)) {
                self.retry = k;
                return self.malformedUnit();
            }
            cp = 0x10000 + (@as(u21, hi - 0xd800) << 10) + (k.unit - 0xdc00);
        } else if (isHigh(k.unit)) {
            self.high = k.unit;
            self.high_repeats = k.repeats;
            return null;
        } else if (isLow(k.unit)) {
            if (self.paste) return self.malformedUnit();
            cp = 0xfffd;
        }

        // A physical Escape is a complete key. A forwarded ESC without
        // a scan code can still introduce CSI, SS3 or a paste delimiter.
        if (k.vk == 27 and k.scan == 1 and !self.paste and !self.parser.needsTimeout())
            return .{ .key = .{ .code = .escape, .mods = modifiers(k.state) } };
        if (self.paste or cp == 27 or self.parser.needsTimeout() or (cp != 0 and (k.vk == 0 or k.vk == 0xe7))) {
            if (cp != 0 or (self.paste and (k.vk == 0 or k.vk == 0xe7 or k.vk == 0x20))) return self.byteStream(cp);
            if (self.paste) return null;
            if (self.parser.timeout()) |ev| {
                self.retry = k;
                return ev;
            }
        }
        var mods = modifiers(k.state);
        const code: input.Code = switch (k.vk) {
            8 => .backspace,
            9 => .tab,
            13 => .enter,
            27 => .escape,
            0x21 => .page_up,
            0x22 => .page_down,
            0x23 => .end,
            0x24 => .home,
            0x25 => .left,
            0x26 => .up,
            0x27 => .right,
            0x28 => .down,
            0x2d => .insert,
            0x2e => .delete,
            0x70...0x7b => @enumFromInt(@intFromEnum(input.Code.f1) + k.vk - 0x70),
            else => .char,
        };
        if (code != .char) return .{ .key = .{ .code = code, .mods = mods } };
        if (cp >= 32 and mods.ctrl and k.state & 1 != 0) {
            // AltGr text commonly sets RIGHT_ALT and LEFT_CTRL together.
            mods.ctrl = false;
            mods.alt = false;
        } else if (mods.ctrl and k.vk >= 'A' and k.vk <= 'Z') {
            cp = k.vk - 'A' + 'a';
        } else if (cp == 0 and mods.ctrl and k.vk == 0x20) {
            cp = ' ';
        } else if (cp == 0) {
            return null;
        } else if (cp < 32 or cp == 127) {
            return self.byteStream(cp);
        }
        return .{ .key = .{ .code = .char, .cp = cp, .mods = mods } };
    }

    fn mouse(self: *Decoder, m: MouseRecord, r: win.SMALL_RECT, hover: bool) ?Event {
        const wheel = m.flags & 0x0c != 0;
        const delta: i16 = @bitCast(@as(u16, @truncate(m.buttons >> 16)));
        if (wheel and delta == 0) return null;
        const old = self.buttons;
        const current = m.buttons & 7;
        self.buttons = current;
        const outside_x = m.position.X < r.Left or m.position.X > r.Right;
        const outside_y = m.position.Y < r.Top or m.position.Y > r.Bottom;
        // Preserve each visible coordinate for captured drags. Unsigned
        // coordinates cannot represent above/left, so either end of an
        // outside axis uses its extent to keep the release out of hit tests.
        const x: usize = if (outside_x) windowSize(r).w else @intCast(@as(i32, m.position.X) - r.Left);
        const y: usize = if (outside_y) windowSize(r).h else @intCast(@as(i32, m.position.Y) - r.Top);
        const mods = modifiers(m.state);
        // Observe motion even when hover reporting is disabled.
        const last = self.wheel.last;
        if (outside_x or outside_y or old != current or last.x != x or last.y != y or !std.meta.eql(last.mods, mods)) {
            self.wheel = .{ .last = .{ .x = x, .y = y, .mods = mods, .button = .none, .kind = .press } };
        }
        if (wheel) {
            if (outside_x or outside_y) return null;
            return self.wheel.add(delta, m.flags & 8 != 0);
        }
        const released = (old & ~current);
        const pressed = (current & ~old);
        const kind: input.MouseKind = if (released != 0) .release else if (pressed != 0 or m.flags & 2 != 0) .press else .move;
        const bits = if (released != 0) released else if (pressed != 0) pressed else current;
        const button: input.MouseButton = if (bits & 1 != 0)
            .left
        else if (bits & 2 != 0)
            .right
        else if (bits & 4 != 0)
            .middle
        else if (hover and m.flags == 1 and m.buttons == 0)
            .none
        else
            return null;
        if ((outside_x or outside_y) and kind != .release) return null;
        return .{ .mouse = .{ .x = x, .y = y, .kind = kind, .button = button, .mods = mods } };
    }
};

fn keyRecord(vk: u16, unit: u16, state: u32) KeyRecord {
    return .{ .down = 1, .repeats = 1, .vk = vk, .scan = 0, .unit = unit, .state = state };
}

test "Windows raw mode mask preserves unrelated flags" {
    const unknown: u32 = 0x1020;
    const saved = unknown | Flag.processed | Flag.echo | Flag.line | Flag.mouse | Flag.quick_edit | Flag.vt_input;
    try std.testing.expectEqual(unknown | Flag.window | Flag.extended, inputMode(saved, false));
    try std.testing.expectEqual(unknown | Flag.window | Flag.extended | Flag.mouse, inputMode(saved, true));
}

test "Windows character and noncharacter keys preserve modifiers and ignore keyup" {
    var d: Decoder = .{};
    try std.testing.expect(d.key(keyRecord('C', 3, 8)).?.key.isCtrl('c'));
    try std.testing.expect(d.key(keyRecord('C', 0, 4)).?.key.isCtrl('c'));
    try std.testing.expectEqual(input.Code.f12, d.key(keyRecord(0x7b, 0, 0)).?.key.code);
    const k = d.key(keyRecord(0x25, 0, 0x1a)).?.key;
    try std.testing.expect(k.code == .left and k.mods.ctrl and k.mods.shift and k.mods.alt);
    const back = d.key(keyRecord(8, 127, 8)).?.key;
    try std.testing.expect(back.code == .backspace and back.mods.ctrl);
    const del = d.key(keyRecord(0x2e, 0, 2)).?.key;
    try std.testing.expect(del.code == .delete and del.mods.alt);
    const tab = d.key(keyRecord(9, 9, 16)).?.key;
    try std.testing.expect(tab.code == .tab and tab.mods.shift);
    const altgr = d.key(keyRecord('Q', '@', 9)).?.key;
    try std.testing.expect(altgr.code == .char and altgr.cp == '@' and !altgr.mods.ctrl and !altgr.mods.alt);
    var rec = keyRecord('I', 'i', 0);
    rec.down = 0;
    try std.testing.expect(d.key(rec) == null);
}

test "Windows UTF-16 surrogates, invalid pairs, ESC timeout and VT packets" {
    var d: Decoder = .{};
    try std.testing.expect(d.key(keyRecord(0, 0xd83c, 0)) == null);
    try std.testing.expectEqual('🌊', d.key(keyRecord(0, 0xdf0a, 0)).?.key.cp);
    try std.testing.expect(d.key(keyRecord(0, 0xd800, 0)) == null and d.needsTimeout());
    try std.testing.expectEqual(0xfffd, d.timeout().?.key.cp);
    try std.testing.expectEqual(0xfffd, d.key(keyRecord(0, 0xdc00, 0)).?.key.cp);
    try std.testing.expect(d.key(keyRecord(0, 0xd800, 0)) == null);
    try std.testing.expectEqual(0xfffd, d.key(keyRecord(0, '海', 0)).?.key.cp);
    try std.testing.expectEqual('海', d.drain().?.key.cp);
    try std.testing.expect(d.key(keyRecord(27, 27, 0)) == null);
    try std.testing.expectEqual(input.Code.escape, d.timeout().?.key.code);
    for ("\x1b[1;5") |c| try std.testing.expect(d.key(keyRecord(0, c, 0)) == null);
    const k = d.key(keyRecord(0, 'A', 0)).?.key;
    try std.testing.expect(k.code == .up and k.mods.ctrl);
}

test "Windows malformed UTF-16 rejects the whole pasted field and blocks Enter" {
    const t = std.testing;
    const Field = @import("field.zig");
    const Harness = struct {
        decoder: Decoder = .{},
        field: Field,

        fn send(self: *@This(), unit: ?u16) Field.Result {
            const d = &self.decoder;
            var event = if (unit) |u| d.key(keyRecord(0xe7, u, 0)) else d.timeout();
            var result: Field.Result = .ignored;
            while (event) |ev| : (event = d.drain()) result = self.field.handle(ev);
            return result;
        }

        fn ascii(self: *@This(), s: []const u8) Field.Result {
            var result: Field.Result = .ignored;
            for (s) |c| result = self.send(c);
            return result;
        }
    };
    var storage: [64]u8 = undefined;
    var h = Harness{ .field = Field.init(&storage) };
    try t.expect(h.field.set("old"));
    for ([_][]const ?u16{
        &.{0xdc00}, // lone low
        &.{0xd800}, // end delimiter follows the high
        &.{ 0xd800, null }, // timed out
        &.{ 0xd800, 'x' },
        &.{ 0xd800, 0xd83c, 0xdf0a },
    }) |units| {
        _ = h.ascii("\x1b[200~new");
        for (units) |u| _ = h.send(u);
        try t.expectEqual(Field.Result.rejected, h.ascii("\x1b[201~"));
        try t.expectEqual(Field.Result.rejected, h.send('\r'));
        try t.expectEqualStrings("old", h.field.value());
    }
    // A real replacement character and a supplementary scalar remain valid.
    _ = h.ascii("\x1b[200~");
    for ([_]u16{ 0xfffd, 0xd83c, 0xdf0a }) |u| _ = h.send(u);
    try t.expectEqual(Field.Result.edited, h.ascii("\x1b[201~"));
    try t.expectEqual(Field.Result.submitted, h.send('\r'));
    try t.expectEqualStrings("old�🌊", h.field.submission().?);
}

test "Windows malformed paste preserves a false delimiter and retries the real one" {
    const t = std.testing;
    var d = Decoder{};
    for ("\x1b[200~\x1b[201") |c| _ = d.key(keyRecord(0xe7, c, 0));
    try t.expect(d.key(keyRecord(0xe7, 0xd800, 0)) == null);
    try t.expectEqual(27, d.key(keyRecord(0xe7, 27, 0)).?.paste_byte);
    for ("[201\xff") |b| try t.expectEqual(b, d.drain().?.paste_byte);
    try t.expect(d.drain() == null);
    for ("[201") |c| try t.expect(d.key(keyRecord(0xe7, c, 0)) == null);
    try t.expect(d.key(keyRecord(0xe7, '~', 0)).? == .paste_end);
}

test "Windows physical Escape is independent of the next native key and keeps modifiers" {
    const t = std.testing;
    var d = Decoder{};
    var esc = keyRecord(27, 27, 0);
    esc.scan = 1;
    try t.expect(d.readKey(&esc).?.key.code == .escape and !d.needsTimeout());
    var letter = keyRecord('X', 'x', 0);
    const x = d.readKey(&letter).?.key;
    try t.expect(x.cp == 'x' and !x.mods.alt);
    esc.state = 16;
    const shifted = d.key(esc).?.key;
    try t.expect(shifted.code == .escape and shifted.mods.shift);
    const enter = d.key(keyRecord(13, 13, 0)).?.key;
    try t.expect(enter.code == .enter and !enter.mods.alt);

    // Keep forwarding a complete sequence when a host supplies VT bytes.
    for ("\x1b[200~") |c| _ = d.key(keyRecord(0xe7, c, 0));
    try t.expect(d.key(esc) == null);
    try t.expect(d.key(keyRecord('X', 'x', 0)).?.paste_byte == 27);
    try t.expect(d.drain().?.paste_byte == 'x');
}

test "Windows recovery requires an isolated native Ctrl+C after paste silence" {
    const t = std.testing;
    const ctrl_c = keyRecord('C', 3, 8);
    try t.expect(!recoveryKey(ctrl_c, 500 * ms - 1));
    try t.expect(recoveryKey(ctrl_c, 500 * ms));
    try t.expect(recoveryKey(keyRecord('C', 3, 4), 500 * ms));
    try t.expect(!recoveryKey(keyRecord(0xe7, 3, 8), 500 * ms));
    try t.expect(!recoveryKey(keyRecord('C', 3, 8 | 16), 500 * ms));
    try t.expect(!recoveryKey(keyRecord('C', 3, 8 | 2), 500 * ms));
    var other = ctrl_c;
    other.repeats = 2;
    try t.expect(!recoveryKey(other, 500 * ms));
    other.repeats = 1;
    other.down = 0;
    try t.expect(!recoveryKey(other, 500 * ms));
    const next = [_]Record{
        .{ .tag = 1, .data = .{ .key = other } },
        .{ .tag = 16, .data = .{ .focused = 1 } },
        .{ .tag = 1, .data = .{ .key = keyRecord('Q', 17, 8) } },
    };
    try t.expect(!hasKeyDown(next[0..2]) and hasKeyDown(&next));
}

test "Windows interrupted paste quarantines shortcuts and permits either recovery exit" {
    const t = std.testing;
    for ([_]bool{ false, true }) |gesture| {
        var d = Decoder{};
        for ("\x1b[200~partial\x1b[20") |c| _ = d.key(keyRecord(0xe7, c, 0));
        try t.expect(d.key(keyRecord(0xe7, 0xd83c, 0)) == null);
        try t.expect(d.interrupt() == error.PasteInterrupted);
        try t.expect(!d.needsTimeout());
        try t.expect(try d.deliver(.{ .focus = false }));
        try t.expect(try d.deliver(.{ .focus = true }));
        for ("1~\x11\x13q") |c| {
            const e = d.key(keyRecord(0xe7, c, 0)).?;
            try t.expect(e.paste_byte == c and !try d.deliver(e));
        }
        if (gesture) {
            try t.expect(d.interrupt() == error.PasteResumed);
        } else {
            for ("\x1b[201") |c| try t.expect(d.key(keyRecord(0xe7, c, 0)) == null);
            try t.expectError(error.PasteResumed, d.deliver(d.key(keyRecord(0xe7, '~', 0)).?));
        }
        const save = d.key(keyRecord('S', 19, 8)).?;
        try t.expect(save.key.isCtrl('s') and try d.deliver(save));
    }
}

test "Windows recovery after a paste loses its owner ignores adjacent submit" {
    const t = std.testing;
    const boundary = @import("input_boundary.zig");
    for ([_]bool{ true, false }) |gesture| {
        var d: Decoder = .{};
        boundary.resized(&d);
        boundary.observe(&d, .{ .owner = 2 });
        boundary.finishResize(&d);
        for ("\x1b[200~x") |c| {
            if (d.key(keyRecord(0xe7, c, 0))) |ev| try t.expect(!try d.deliver(ev));
        }
        try t.expect(d.boundary.dropping);
        try t.expect(d.interrupt() == error.PasteInterrupted);
        d.boundary.beginRead();
        if (gesture) {
            try t.expect(d.interrupt() == error.PasteResumed);
            try t.expect(!d.boundary.dropping);
            try t.expect(try d.deliver(d.key(keyRecord(13, 13, 0)).?));
        } else {
            for ("\x1b[201") |c| try t.expect(d.key(keyRecord(0xe7, c, 0)) == null);
            try t.expectError(error.PasteResumed, d.deliver(d.key(keyRecord(0xe7, '~', 0)).?));
            try t.expect(!try d.deliver(d.key(keyRecord(13, 13, 0)).?));
        }
        try t.expect(try d.deliver(d.key(keyRecord('S', 19, 8)).?));
    }
}

test "Windows forwarded bracketed paste keeps controls and multi-byte UTF-8 opaque" {
    var d: Decoder = .{};
    for ("\x1b[200") |c| try std.testing.expect(d.key(keyRecord(0, c, 0)) == null);
    try std.testing.expect(d.key(keyRecord(0, '~', 0)).? == .paste_begin);
    try std.testing.expectEqual(3, d.key(keyRecord('C', 3, 8)).?.paste_byte);
    try std.testing.expectEqual(0, d.key(keyRecord(0, 0, 0)).?.paste_byte);
    try std.testing.expectEqual("海"[0], d.key(keyRecord(0, '海', 0)).?.paste_byte);
    for ("海"[1..]) |b| try std.testing.expectEqual(b, d.drain().?.paste_byte);
    try std.testing.expect(d.drain() == null);
    for ("\x1b[201") |c| try std.testing.expect(d.key(keyRecord(0, c, 0)) == null);
    try std.testing.expect(d.key(keyRecord(0, '~', 0)).? == .paste_end);
    try std.testing.expect(!d.paste and d.key(keyRecord('C', 3, 8)).?.key.isCtrl('c'));
}

test "Windows windows are inclusive and pointer records are viewport-relative" {
    var d: Decoder = .{};
    const rect = win.SMALL_RECT{ .Left = 5, .Top = 120, .Right = 84, .Bottom = 143 };
    try std.testing.expectEqualDeep(io.Size{ .w = 80, .h = 24 }, windowSize(rect));
    var rec = MouseRecord{ .position = .{ .X = 14, .Y = 121 }, .buttons = 1, .state = 0x10, .flags = 0 };
    const k = d.mouse(rec, rect, false).?.mouse;
    try std.testing.expect(k.x == 9 and k.y == 1 and k.kind == .press and k.button == .left and k.mods.shift);
    rec.flags = 1;
    try std.testing.expect(d.mouse(rec, rect, false).?.mouse.kind == .move);
    rec.flags = 0;
    rec.buttons = 0;
    const up = d.mouse(rec, rect, false).?.mouse;
    try std.testing.expect(up.kind == .release and up.button == .left);
    rec.flags = 1;
    try std.testing.expect(d.mouse(rec, rect, false) == null);
    rec.flags = 4;
    rec.buttons = 0xff880000;
    try std.testing.expect(d.mouse(rec, rect, false).?.mouse.button == .wheel_down);
    rec.flags = 8;
    rec.buttons = 0x00780000;
    try std.testing.expect(d.mouse(rec, rect, false).?.mouse.button == .wheel_right);
    rec.position.Y = 119;
    try std.testing.expect(d.mouse(rec, rect, false) == null);
}

fn wheelRecord(delta: i16, flags: u32) MouseRecord {
    return .{
        .position = .{ .X = 14, .Y = 121 },
        .buttons = @as(u32, @as(u16, @bitCast(delta))) << 16,
        .state = 16,
        .flags = flags,
    };
}

test "Windows wheel accumulates signed fractions independently per axis and preserves SGR steps" {
    const t = std.testing;
    var d = Decoder{};
    const rect = win.SMALL_RECT{ .Left = 5, .Top = 120, .Right = 84, .Bottom = 143 };
    for ([_]i16{ -60, 0, 30, -60 }) |delta|
        try t.expect(d.mouse(wheelRecord(delta, 4), rect, false) == null);
    for (0..119) |_|
        try t.expect(d.mouse(wheelRecord(1, 8), rect, false) == null);
    try t.expectEqual(input.MouseButton.wheel_down, d.mouse(wheelRecord(-30, 4), rect, false).?.mouse.button);
    try t.expectEqual(input.MouseButton.wheel_right, d.mouse(wheelRecord(1, 8), rect, false).?.mouse.button);
    try t.expect(d.drain() == null);
    for (0..32) |_| {
        try t.expectEqual(input.MouseButton.wheel_left, d.mouse(wheelRecord(-128, 8), rect, false).?.mouse.button);
        try t.expect(d.drain() == null);
        try t.expectEqual(input.MouseButton.wheel_up, d.mouse(wheelRecord(128, 4), rect, false).?.mouse.button);
        try t.expect(d.drain() == null);
    }
    // Untranslated VT goes through the common parser, never the accumulator.
    for ("\x1b[<65;3;5") |c| try t.expect(d.key(keyRecord(0xe7, c, 0)) == null);
    try t.expectEqual(input.MouseButton.wheel_down, d.key(keyRecord(0xe7, 'M', 0)).?.mouse.button);
    try t.expect(d.drain() == null);
}

test "Windows wheel drains bounded bursts at the original target" {
    const t = std.testing;
    var d = Decoder{};
    const rect = win.SMALL_RECT{ .Left = 5, .Top = 120, .Right = 84, .Bottom = 143 };
    for ([_]i16{ -270, -90, -32768, 32767 }, [_]usize{ 2, 1, 16, 16 }) |delta, count| {
        const first = d.mouse(wheelRecord(delta, 4), rect, false).?.mouse;
        try t.expect(first.mods.shift and first.x == 9 and first.y == 1 and first.kind == .press);
        try t.expectEqual(@as(input.MouseButton, if (delta > 0) .wheel_up else .wheel_down), first.button);
        for (1..count) |_| try t.expectEqualDeep(first, d.drain().?.mouse);
        try t.expect(d.drain() == null);
    }
}

test "Windows fractional wheel movement cannot follow focus to a different target" {
    const t = std.testing;
    var d = Decoder{};
    const rect = win.SMALL_RECT{ .Left = 5, .Top = 120, .Right = 84, .Bottom = 143 };
    const half = wheelRecord(60, 4);
    try t.expect(d.mouse(half, rect, false) == null);
    var motion = wheelRecord(0, 1);
    motion.position.X += 1;
    try t.expect(d.mouse(motion, rect, false) == null); // hover disabled
    try t.expect(d.mouse(half, rect, false) == null);
    var plain = half;
    plain.state = 0;
    try t.expect(d.mouse(plain, rect, false) == null);
    try t.expect(d.mouse(half, rect, false) == null);
    try t.expect(d.key(keyRecord(0x10, 0, 0)) == null);
    try t.expect(d.mouse(half, rect, false) == null);
    motion.position = half.position;
    try t.expect(d.mouse(motion, rect, false) == null);
    try t.expectEqual(input.MouseButton.wheel_up, d.mouse(half, rect, false).?.mouse.button);
}

test "Windows hover is opt-in and preserves button transitions and viewport bounds" {
    const t = std.testing;
    var d = Decoder{};
    const rect = win.SMALL_RECT{ .Left = 5, .Top = 120, .Right = 84, .Bottom = 143 };
    var rec = MouseRecord{ .position = .{ .X = 14, .Y = 121 }, .buttons = 0, .state = 0x10, .flags = 1 };
    try t.expect(d.mouse(rec, rect, false) == null);
    const hover = d.mouse(rec, rect, true).?.mouse;
    try t.expect(hover.kind == .move and hover.button == .none and hover.mods.shift);
    try t.expect(hover.x == 9 and hover.y == 1 and hover.pixel == null);
    try t.expectEqual(input.Mouse.Position{ .x = 9.5, .y = 1.5 }, hover.position());
    rec.buttons = 1;
    try t.expect(d.mouse(rec, rect, true).?.mouse.kind == .press);
    const drag = d.mouse(rec, rect, true).?.mouse;
    try t.expect(drag.kind == .move and drag.button == .left);
    rec.buttons = 0;
    const release = d.mouse(rec, rect, true).?.mouse;
    try t.expect(release.kind == .release and release.button == .left);
    rec.flags = 0;
    try t.expect(d.mouse(rec, rect, true) == null);
    rec.flags = 1;
    rec.buttons = 8; // An unsupported button is not a hover.
    try t.expect(d.mouse(rec, rect, true) == null);
    rec.buttons = 0;
    rec.position.X = 4;
    try t.expect(d.mouse(rec, rect, true) == null);
}

test "Windows repeated packet scalars survive surrogate splits and keep ordinary repeats" {
    const t = std.testing;
    var d = Decoder{};
    const opts = Options{ .escape_ms = 25, .unicode_ms = 500 };
    for ([_][2]u16{ .{ 2, 2 }, .{ 1, 2 }, .{ 2, 1 } }) |count| {
        var high = keyRecord(0xe7, 0xd83c, 0);
        high.repeats = count[0];
        try t.expect(d.readKey(&high) == null and high.repeats == 0);
        try t.expectEqual(502 * ms, d.deadline(opts, 2 * ms));
        var low = keyRecord(0xe7, 0xdf0a, 0);
        low.repeats = count[1];
        for (0..2) |i| {
            try t.expectEqual('🌊', d.readKey(&low).?.key.cp);
            try t.expectEqual(1 - i, low.repeats);
            try t.expect(d.drain() == null);
        }
        try t.expectEqual(forever, d.deadline(opts, 0));
    }
    var native = keyRecord(0, '海', 0);
    native.repeats = 3;
    for (0..3) |_| try t.expectEqual('海', d.readKey(&native).?.key.cp);
    try t.expectEqual(0, native.repeats);
    var esc = keyRecord(27, 27, 0);
    try t.expect(d.readKey(&esc) == null);
    try t.expectEqual(27 * ms, d.deadline(opts, 2 * ms));
}

test "Windows repeated surrogate pair in paste drains all UTF-8 before the next record" {
    const t = std.testing;
    var d = Decoder{};
    for ("\x1b[200~") |c| _ = d.key(keyRecord(0, c, 0));
    var high = keyRecord(0xe7, 0xd83c, 0);
    var low = keyRecord(0xe7, 0xdf0a, 0);
    high.repeats = 2;
    low.repeats = 2;
    try t.expect(d.readKey(&high) == null);
    for (0..2) |_| {
        try t.expectEqual("🌊"[0], d.readKey(&low).?.paste_byte);
        for ("🌊"[1..]) |b| try t.expectEqual(b, d.drain().?.paste_byte);
        try t.expect(d.drain() == null);
    }
    try t.expect(!d.needsTimeout() and d.paste);
}

test "Windows mouse release beyond the viewport ends capture and preserves each visible axis" {
    const t = std.testing;
    var d = Decoder{};
    const rect = win.SMALL_RECT{ .Left = 5, .Top = 120, .Right = 84, .Bottom = 143 };
    const cases = [_]struct { x: i16, y: i16, expected_x: usize, expected_y: usize }{
        .{ .x = 12, .y = 119, .expected_x = 7, .expected_y = 24 },
        .{ .x = 84, .y = 144, .expected_x = 79, .expected_y = 24 },
        .{ .x = 4, .y = 125, .expected_x = 80, .expected_y = 5 },
        .{ .x = 85, .y = 120, .expected_x = 80, .expected_y = 0 },
        .{ .x = 4, .y = 144, .expected_x = 80, .expected_y = 24 },
    };
    for (cases) |case| {
        var rec = MouseRecord{ .position = .{ .X = 12, .Y = 125 }, .buttons = 1, .state = 0, .flags = 0 };
        try t.expectEqual(input.MouseKind.press, d.mouse(rec, rect, false).?.mouse.kind);
        rec.position = .{ .X = case.x, .Y = case.y };
        try t.expect(d.mouse(rec, rect, false) == null);
        rec.buttons = 0;
        const release = d.mouse(rec, rect, false).?.mouse;
        try t.expect(release.kind == .release and release.button == .left);
        try t.expectEqual(case.expected_x, release.x);
        try t.expectEqual(case.expected_y, release.y);
        try t.expect(d.mouse(rec, rect, false) == null);
    }
}

test "Windows shrink and restore requests one repaint without consuming the next key" {
    var tty: Terminal = undefined;
    tty.cursor = 0;
    tty.used = 3;
    tty.repaint = false;
    tty.records[0] = .{ .tag = 4, .data = .{ .size = .{ .X = 12, .Y = 5 } } };
    tty.records[1] = .{ .tag = 4, .data = .{ .size = .{ .X = 80, .Y = 24 } } };
    tty.records[2] = .{ .tag = 1, .data = .{ .key = keyRecord('X', 'x', 0) } };
    tty.decoder.wheel = .{ .horizontal = 60, .vertical = -30 };
    tty.resizeBurst();
    try std.testing.expectEqualDeep(Wheel{}, tty.decoder.wheel);
    try std.testing.expectEqual(2, tty.cursor);
    try std.testing.expect(tty.takeResize());
    try std.testing.expect(!tty.takeResize());
}

test "Windows resize retires buffered presses and stale forwarded pastes" {
    const t = std.testing;
    const input_boundary = @import("input_boundary.zig");
    var d: Decoder = .{};
    input_boundary.resized(&d);
    input_boundary.observe(&d, .{ .owner = 2 });
    input_boundary.finishResize(&d);
    const press: Event = .{ .mouse = .{ .kind = .press, .button = .left, .x = 0, .y = 0 } };
    const release: Event = .{ .mouse = .{ .kind = .release, .button = .left, .x = 0, .y = 0 } };
    try t.expect(try d.deliver(release));
    try t.expect(!try d.deliver(press));
    const return_key = d.key(keyRecord(13, 13, 0)).?;
    try t.expect(!try d.deliver(return_key));
    try t.expect(!try d.deliver(release));
    try t.expect(!try d.deliver(return_key));
    for ("\x1b[200~NO\x03\x1b[201~\r\n") |b| {
        var ev = d.key(keyRecord(0xe7, b, 0));
        while (ev) |event| : (ev = d.drain()) try t.expect(!try d.deliver(event));
    }
    d.boundary.beginRead();
    try t.expect(try d.deliver(d.key(keyRecord(13, 13, 0)).?));
    try t.expect(try d.deliver(press));
}

test "Windows split VT reports retire independently of complete console records" {
    const t = std.testing;
    const input_boundary = @import("input_boundary.zig");
    var d: Decoder = .{};
    for ("\x1b[<0;1;1") |b| try t.expect(d.key(keyRecord(0xe7, b, 0)) == null);
    input_boundary.retire(&d, true, true);
    const native: Event = .{ .mouse = .{ .kind = .press, .button = .left, .x = 0, .y = 0 } };
    try t.expect(try d.deliver(native));
    try t.expect(!try d.deliver(d.key(keyRecord(0xe7, 'M', 0)).?));
    try t.expect(try d.deliver(native));
    for ("\x1b[200") |b| try t.expect(d.key(keyRecord(0xe7, b, 0)) == null);
    input_boundary.retire(&d, false, true);
    for ("~OLD\x03\x1b[201~") |b| {
        var ev = d.key(keyRecord(0xe7, b, 0));
        while (ev) |event| : (ev = d.drain()) try t.expect(!try d.deliver(event));
    }
    try t.expect(!d.paste);
    try t.expect(try d.deliver(d.key(keyRecord('C', 3, 8)).?));
}

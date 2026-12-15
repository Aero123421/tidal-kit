//! A VT mouse report or paste opener can span reads and repaints. A resize
//! can also invalidate more than one report in the same buffered read.
//! Never reset the parser: its suffix and any paste controls remain inert.
const std = @import("std");
const input = @import("input.zig");

pub const Targets = struct {
    pointer: u64 = 0,
    owner: u64 = 0,
    // A typed view may have moved focus while routing an earlier event.
    // Keep the pre-event identity separate from the eventual layout.
    before_routing: ?u64 = null,

    pub fn addOwner(self: *Targets, current: u64, previous: u64) void {
        const hash = std.hash.Wyhash.hash;
        const bytes = std.mem.asBytes;
        if (previous != current or self.before_routing != null)
            self.before_routing = hash(self.before_routing orelse self.owner, bytes(&previous));
        self.owner = hash(self.owner, bytes(&current));
    }
};

/// Shared by the terminal reader and foreign hosts that drive a byte parser.
/// A discarded press also retires its drag and release across later reads.
/// The caller distinguishes partial VT reports from complete native records.
pub const PointerButtons = struct {
    buttons: u3 = 0,

    pub fn accept(self: *PointerButtons, m: input.Mouse, retired: bool) bool {
        const button: u3 = switch (m.button) {
            .left => 1,
            .middle => 2,
            .right => 4,
            .none => if (m.kind == .release) 7 else 0,
            else => 0,
        };
        const blocked = self.buttons & button != 0;
        switch (m.kind) {
            .press => {
                if (retired) self.buttons |= button else self.buttons &= ~button;
                return !retired;
            },
            .move => return !blocked and !retired,
            .release => {
                self.buttons &= ~button;
                // An existing capture still needs its release.
                return !blocked;
            },
        }
    }
};

pub const Boundary = struct {
    last: Targets = .{},
    routed: bool = false,
    mouse: bool = false,
    blocked: PointerButtons = .{},
    paste: bool = false,
    dropping: bool = false,
    // A delivered paste_begin still needs its paste_end. After its owner
    // disappears, only the adjacent submit belongs to this layer.
    orphaned: bool = false,
    held_paste: bool = false,
    // Keep stale presses separate from moves and releases of an older drag.
    buffered: enum { current, resizing, resized, owner_lost } = .current,
    stale_press: bool = false,
    // A standalone byte decoder has no read boundary. Only a terminal
    // or a host that marks each read can associate an adjacent Enter.
    guard_submit: bool = true,
    inline_input: bool = false,
    skip_enter: bool = false,

    pub inline fn beginRead(self: *Boundary) void {
        self.buffered = .current;
        self.skip_enter = false;
    }

    pub inline fn byte(self: *Boundary, b: u8) void {
        if (b == 27) {
            self.mouse = false;
            self.stale_press = self.buffered != .current;
            self.paste = self.buffered == .owner_lost;
        }
    }

    /// A real delimiter can be followed by a submit from the same read.
    /// An isolated recovery gesture has no such suffix.
    pub fn finishPaste(self: *Boundary, end: enum { delimiter, gesture }) bool {
        const dropped = self.dropping;
        self.dropping = false;
        self.skip_enter = self.guard_submit and (dropped or self.orphaned) and end == .delimiter;
        self.orphaned = false;
        return !dropped;
    }

    pub fn adjacentSubmit(self: *Boundary, ev: input.Event) bool {
        if (!self.skip_enter) return false;
        // CRLF can decode as two plain Enter keys. A modifier or any
        // intervening event starts a new, intentional action.
        if (ev == .key and ev.key.code == .enter and ev.key.activates()) return true;
        self.skip_enter = false;
        return false;
    }

    pub fn deliver(self: *Boundary, ev: input.Event) bool {
        // Inline prompts have no window-relative origin. Mouse reports
        // never take part in activation, even across a resize.
        if (self.inline_input and ev == .mouse) return false;
        if (self.adjacentSubmit(ev)) return false;
        switch (ev) {
            .paste_begin => self.dropping = self.paste,
            .paste_byte => {},
            .paste_end => return self.finishPaste(.delimiter),
            .mouse => |m| return self.pointer(m, self.mouse or (self.stale_press and m.kind == .press)),
            else => return true,
        }
        return !self.dropping;
    }

    pub fn pointer(self: *Boundary, m: input.Mouse, retired: bool) bool {
        // An unmarked release may end a discarded left press. Check
        // before accept clears the button, even if the release came in
        // another read. Never suppress a valid drag's release or submit.
        const lost_left = self.blocked.buttons & 1 != 0;
        const left = m.button == .left or (m.kind == .release and m.button == .none and lost_left);
        const accepted = self.blocked.accept(m, retired);
        self.skip_enter = self.guard_submit and !accepted and left and (m.kind == .press or lost_left);
        return accepted;
    }
};

fn decoder(tty: anytype) if (@hasField(@TypeOf(tty.*), "decoder")) @TypeOf(&tty.decoder) else @TypeOf(tty) {
    return if (@hasField(@TypeOf(tty.*), "decoder")) &tty.decoder else tty;
}

pub fn retire(tty: anytype, mouse: bool, paste: bool) void {
    const d = decoder(tty);
    if (paste and d.boundary.held_paste) {
        d.boundary.held_paste = false;
        d.boundary.dropping = true;
    }
    if (paste and !d.boundary.dropping) {
        // A decoder reading ahead during output can already be past the
        // delimiter. Check the first undelivered event before parser state.
        const active = if (@hasField(@TypeOf(d.*), "pending") and d.pending.len != 0)
            d.pending.startsInPaste()
        else
            d.parser.inPaste();
        if (active) d.boundary.orphaned = true;
    }
    if (paste and d.boundary.buffered == .resizing) {
        d.boundary.buffered = .owner_lost;
        if (@hasField(@TypeOf(d.*), "pending")) d.pending.retire(&d.boundary, .paste);
    } else if (paste and d.boundary.orphaned) {
        if (@hasField(@TypeOf(d.*), "pending")) d.pending.retire(&d.boundary, .tail);
    }
    if (d.parser.state != .esc and d.parser.state != .csi) return;
    if (mouse) d.boundary.mouse = true;
    if (paste) d.boundary.paste = true;
}

pub fn resized(tty: anytype) void {
    retire(tty, true, false);
    const d = decoder(tty);
    if (d.boundary.buffered != .owner_lost) d.boundary.buffered = .resizing;
    if (@hasField(@TypeOf(d.*), "pending")) d.pending.retire(&d.boundary, .mouse);
}

// Only a focus change during layout invalidates the unread paste opener.
// A later Tab followed by paste in the same read remains intentional.
pub fn finishResize(tty: anytype) void {
    const b = &decoder(tty).boundary;
    if (b.buffered == .resizing) b.buffered = .resized;
}

pub fn observe(tty: anytype, current: Targets) void {
    const last = &decoder(tty).boundary.last;
    retire(tty, last.pointer != current.pointer, last.owner != current.owner);
    last.* = current;
}

/// In an ordered VT stream, a key or click can move focus before the
/// next ESC. A host-injected event during an unfinished prefix cannot.
pub fn routing(tty: anytype, event: input.Event, comptime source: enum { terminal, host }) void {
    if (event != .key and event != .mouse) return;
    const d = decoder(tty);
    // Output backpressure can queue an earlier key while the parser
    // has already begun the next prefix. Terminal events stay ordered.
    d.boundary.routed = source == .terminal or (d.parser.state != .esc and d.parser.state != .csi);
}

pub fn painted(tty: anytype, grid: anytype) void {
    const b = &decoder(tty).boundary;
    const next = grid.input_targets;
    const prior = if (b.routed) next.before_routing orelse next.owner else next.owner;
    const changed = prior != b.last.owner;
    retire(tty, changed or next.pointer != b.last.pointer, changed);
    b.routed = false;
    b.last = next;
    grid.input_targets = .{};
}

// Resizing can also wake a blocking read together with the final byte.
// The loop must establish the new layout before delivering that event.
pub fn hold(tty: anytype, ev: input.Event) bool {
    const d = decoder(tty);
    const b = &d.boundary;
    if (ev == .mouse and ev.mouse.kind == .press) {
        _ = b.pointer(ev.mouse, true);
        // The event may have been popped from a read-ahead queue.
        // In that case its suffix is at the head, not after the queue.
        if (@hasField(@TypeOf(d.*), "pending") and d.pending.len != 0 and b.skip_enter) {
            d.pending.after_press = true;
            b.skip_enter = false;
        }
        return false;
    }
    b.held_paste = ev == .paste_begin;
    return true;
}

pub fn resumeHeld(tty: anytype, ev: input.Event) bool {
    if (ev != .paste_begin) return true;
    const b = &decoder(tty).boundary;
    defer b.held_paste = false;
    return b.held_paste;
}

//! A VT mouse report or paste opener can span reads and repaints. Mark
//! only the prefix already in the decoder when its destination changes.
//! Never reset the parser: its suffix and any paste controls remain inert.
const input = @import("input.zig");

pub const Targets = struct {
    pointer: u64 = 0,
    owner: u64 = 0,
};

pub const Boundary = struct {
    last: Targets = .{},
    mouse: bool = false,
    paste: bool = false,
    dropping: bool = false,
    held_paste: bool = false,
    buttons: u3 = 0,

    pub inline fn byte(self: *Boundary, b: u8) void {
        if (b == 27) {
            self.mouse = false;
            self.paste = false;
        }
    }

    pub fn deliver(self: *Boundary, ev: input.Event) bool {
        switch (ev) {
            .paste_begin => self.dropping = self.paste,
            .paste_byte => {},
            .paste_end => {
                defer self.dropping = false;
                return !self.dropping;
            },
            .mouse => |m| return self.pointer(m, self.mouse),
            else => return true,
        }
        return !self.dropping;
    }

    pub fn pointer(self: *Boundary, m: input.Mouse, retired: bool) bool {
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

fn decoder(tty: anytype) if (@hasField(@TypeOf(tty.*), "decoder")) @TypeOf(&tty.decoder) else @TypeOf(tty) {
    return if (@hasField(@TypeOf(tty.*), "decoder")) &tty.decoder else tty;
}

pub fn retire(tty: anytype, mouse: bool, paste: bool) void {
    const d = decoder(tty);
    if (paste and d.boundary.held_paste) {
        d.boundary.held_paste = false;
        d.boundary.dropping = true;
    }
    if (d.parser.state != .esc and d.parser.state != .csi) return;
    if (mouse) d.boundary.mouse = true;
    if (paste) d.boundary.paste = true;
}

pub fn observe(tty: anytype, current: Targets) void {
    const last = &decoder(tty).boundary.last;
    retire(tty, last.pointer != current.pointer, last.owner != current.owner);
    last.* = current;
}

pub fn painted(tty: anytype, grid: anytype) void {
    observe(tty, grid.input_targets);
    grid.input_targets = .{};
}

// Resizing can also wake a blocking read together with the final byte.
// The loop must establish the new layout before delivering that event.
pub fn hold(tty: anytype, ev: input.Event) bool {
    const b = &decoder(tty).boundary;
    if (ev == .mouse and ev.mouse.kind == .press) return b.pointer(ev.mouse, true);
    b.held_paste = ev == .paste_begin;
    return true;
}

pub fn resumeHeld(tty: anytype, ev: input.Event) bool {
    if (ev != .paste_begin) return true;
    const b = &decoder(tty).boundary;
    defer b.held_paste = false;
    return b.held_paste;
}

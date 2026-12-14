//! Optional compact interaction state for immediate-mode forms.
const std = @import("std");
const input = @import("input.zig");
pub const Focus = struct {
    index: usize = 0,
    /// Call when fields are added or removed and before indexing.
    pub fn fit(self: *Focus, count: usize) void {
        self.index = @min(self.index, count -| 1);
    }
    pub fn handle(self: *Focus, k: input.Key, count: usize) bool {
        self.fit(count);
        if (count == 0 or k.code != .tab or k.mods.ctrl or k.mods.alt) return false;
        if (k.mods.shift) {
            self.index = if (self.index == 0) count - 1 else self.index - 1;
        } else self.index = if (self.index + 1 == count) 0 else self.index + 1;
        return true;
    }
};

/// Accumulate one bracketed paste. The result borrows caller-provided storage.
/// The entire payload is rejected on overflow. Content is still untrusted.
pub const Paste = struct {
    storage: []u8,
    used: usize = 0,
    overflow: bool = false,
    displaced: bool = false,
    active: bool = false,
    pub const Result = union(enum) { other, pending, rejected, complete: []const u8 };
    pub fn feed(self: *Paste, event: input.Event) Result {
        switch (event) {
            .paste_begin => {
                self.used = 0;
                self.overflow = false;
                self.displaced = false;
                self.active = true;
                return .pending;
            },
            // A host may stop forwarding the transaction at focus loss.
            // Release the buffer now. Raw hosts can still send the tail,
            // which stays inert through its original delimiter.
            .focus => |focused| {
                if (!focused and self.active) {
                    self.active = false;
                    self.displaced = true;
                    self.used = 0;
                    return .rejected;
                }
                return .other;
            },
            .paste_byte => |b| {
                if (!self.active) return if (self.displaced) .pending else .rejected;
                if (self.used < self.storage.len) {
                    self.storage[self.used] = b;
                    self.used += 1;
                } else self.overflow = true;
                return .pending;
            },
            .paste_end => {
                if (!self.active) return .rejected;
                self.active = false;
                if (self.overflow or self.displaced) return .rejected;
                return .{ .complete = self.storage[0..self.used] };
            },
            else => return .other,
        }
    }
};
test "focus wraps and survives shrinking a form" {
    var f = Focus{};
    try std.testing.expect(f.handle(.{ .code = .tab, .mods = .{ .shift = true } }, 4) and f.index == 3);
    try std.testing.expect(f.handle(.{ .code = .tab }, 2) and f.index == 0);
    try std.testing.expect(!f.handle(.{ .code = .tab }, 0));
}
test "bounded paste rejects overflow as a unit and recovers" {
    var bytes: [2]u8 = undefined;
    var state = Paste{ .storage = &bytes };
    _ = state.feed(.paste_begin);
    for ("abc") |b| _ = state.feed(.{ .paste_byte = b });
    try std.testing.expect(state.feed(.paste_end) == .rejected);
    _ = state.feed(.paste_begin);
    _ = state.feed(.{ .paste_byte = 'X' });
    try std.testing.expectEqualStrings("X", state.feed(.paste_end).complete);
}

test "focus loss releases paste storage even when the host drops the delimiter" {
    const t = std.testing;
    var bytes: [8]u8 = undefined;
    var state = Paste{ .storage = &bytes };
    for ([_]bool{ true, false }) |send_tail| {
        _ = state.feed(.paste_begin);
        _ = state.feed(.{ .paste_byte = 'a' });
        try t.expect(state.feed(.{ .focus = false }) == .rejected);
        try t.expect(!state.active and state.used == 0 and state.displaced);
        _ = state.feed(.{ .focus = true });
        if (send_tail) {
            try t.expect(state.feed(.{ .paste_byte = 'b' }) == .pending);
            try t.expect(state.feed(.paste_end) == .rejected);
            try t.expectEqual(0, state.used);
        }
        _ = state.feed(.paste_begin);
        _ = state.feed(.{ .paste_byte = 'c' });
        try t.expectEqualStrings("c", state.feed(.paste_end).complete);
    }
}

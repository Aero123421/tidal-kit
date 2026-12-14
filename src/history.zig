//! Bounded undo and redo for small value types.
const std = @import("std");

/// Start with `.{}` and keep the current value in your model. Commit once
/// per completed edit (for example, on drag release). Restore cancelled
/// previews yourself. Clear the history when replacing the whole document.
///
/// The ring stores at most `capacity` snapshots, shared by undo and redo.
/// Operations take constant time in the history length. Values are copied
/// by assignment and compared with std.meta.eql. Prefer self-contained
/// data: pointers and slices are shallow copies, so keep their targets
/// alive and immutable. No discarded value is deinitialized.
pub fn History(comptime T: type, comptime capacity: usize) type {
    if (capacity == 0) @compileError("History needs at least one slot");
    return struct {
        const Self = @This();

        // The cursor separates past from future. The preceding slot is the
        // next undo, the cursor itself the next redo or commit destination.
        slots: [capacity]T = undefined,
        cursor: usize = 0,
        past: usize = 0,
        future: usize = 0,

        /// Record an applied edit, dropping the oldest snapshot if full.
        /// An unchanged value returns false and preserves the redo branch.
        pub fn commit(self: *Self, before: T, after: T) bool {
            if (std.meta.eql(before, after)) return false;
            self.slots[self.cursor] = before;
            self.cursor = (self.cursor + 1) % capacity;
            if (self.past < capacity) self.past += 1;
            self.future = 0;
            return true;
        }

        pub fn canUndo(self: *const Self) bool {
            return self.past != 0;
        }

        pub fn canRedo(self: *const Self) bool {
            return self.future != 0;
        }

        /// Return the previous value and save current for redo.
        pub fn undo(self: *Self, current: T) ?T {
            if (!self.canUndo()) return null;
            self.cursor = if (self.cursor == 0) capacity - 1 else self.cursor - 1;
            self.past -= 1;
            self.future += 1;
            return self.exchange(current);
        }

        /// Return the next value and save current for undo.
        pub fn redo(self: *Self, current: T) ?T {
            if (!self.canRedo()) return null;
            const next = self.exchange(current);
            self.cursor = (self.cursor + 1) % capacity;
            self.past += 1;
            self.future -= 1;
            return next;
        }

        fn exchange(self: *Self, current: T) T {
            const value = self.slots[self.cursor];
            self.slots[self.cursor] = current;
            return value;
        }

        /// Forget both directions without changing the caller's current value.
        pub fn clear(self: *Self) void {
            self.past = 0;
            self.future = 0;
        }
    };
}

const t = std.testing;

test "a no-op preserves redo even when the next edit restores the original value" {
    const State = struct { point: [2]i16, label: ?u8 = null };
    var h: History(State, 2) = .{};
    var state = State{ .point = .{ 2, 7 } };
    const before = state;
    state.point[0] = -1;
    try t.expect(h.commit(before, state));
    try t.expect(h.commit(state, before));
    const restored = h.undo(before).?;
    try t.expectEqualDeep(state, restored);
    try t.expect(!h.commit(restored, state));
    try t.expectEqualDeep(before, h.redo(restored).?);
    h.clear();
    try t.expect(!h.canUndo() and !h.canRedo());
}

test "an optional state can record null in a single slot" {
    var h: History(?u32, 1) = .{};
    try t.expect(h.commit(null, 42));
    const previous = h.undo(42);
    try t.expect(previous != null and previous.? == null);
    try t.expect(h.undo(null) == null);
    try t.expectEqual(@as(?u32, 42), h.redo(null).?);
}

const Action = enum { edit, unchanged, undo, redo, clear };

/// Reference timeline keeps the current value in the array, shifts on
/// overflow and never modifies a stored value during navigation.
fn Trial(comptime capacity: usize) type {
    return struct {
        history: History(u32, capacity) = .{},
        values: [capacity + 1]u32 = @splat(0),
        pos: usize = 0,
        end: usize = 0,

        fn step(self: *@This(), action: Action, next: u32) !void {
            const h = &self.history;
            const current = self.values[self.pos];
            switch (action) {
                .edit => {
                    try t.expect(h.commit(current, next));
                    if (self.pos == capacity) {
                        std.mem.copyForwards(u32, self.values[0..capacity], self.values[1..]);
                    } else self.pos += 1;
                    self.end = self.pos;
                    self.values[self.pos] = next;
                },
                .unchanged => try t.expect(!h.commit(current, current)),
                .undo => {
                    const moved = self.pos > 0;
                    if (moved) self.pos -= 1;
                    try t.expectEqual(if (moved) self.values[self.pos] else null, h.undo(current));
                },
                .redo => {
                    const moved = self.pos < self.end;
                    if (moved) self.pos += 1;
                    try t.expectEqual(if (moved) self.values[self.pos] else null, h.redo(current));
                },
                .clear => {
                    h.clear();
                    self.values[0] = current;
                    self.pos = 0;
                    self.end = 0;
                },
            }
            try t.expectEqual(self.pos > 0, h.canUndo());
            try t.expectEqual(self.pos < self.end, h.canRedo());
        }
    };
}

test "all seven-operation histories with one to three slots agree with a timeline" {
    const actions = std.meta.tags(Action);
    inline for (1..4) |capacity| {
        for (0..std.math.pow(usize, actions.len, 7)) |code| {
            var trial: Trial(capacity) = .{};
            var sequence = code;
            for (1..8) |i| {
                try trial.step(actions[sequence % actions.len], @intCast(i));
                sequence /= actions.len;
            }
        }
    }
}

test "long histories wrap, branch and clear at arbitrary positions" {
    var prng = std.Random.DefaultPrng.init(0x54594445);
    const random = prng.random();
    var trial: Trial(31) = .{};
    for (1..50_001) |i| {
        const action: Action = switch (random.int(u8)) {
            0 => .clear,
            1...10 => .unchanged,
            11...80 => .undo,
            81...135 => .redo,
            else => .edit,
        };
        try trial.step(action, @intCast(i));
    }
}

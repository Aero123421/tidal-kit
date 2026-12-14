//! SIXEL graphics belong to the terminal's text surface. Sending a space
//! can erase pixels even when its style is unchanged. Keep enough history
//! to replay on a full repaint, a repaired joiner or a layout transition.
const std = @import("std");
const Encoder = @import("sixel.zig").Encoder;
const images = @import("image_queue.zig");
const core = @import("core.zig");
const render = @import("renderer.zig");
const State = @This();

const Shape = struct { area: core.Rect, width: usize, height: usize };
const Stamp = struct { shape: Shape, hash: u64 };
const Slots = [images.capacity]?Stamp;

encoder: ?Encoder = null,
previous: Slots = @splat(null),

pub fn deinit(self: *State) void {
    if (self.encoder) |*encoder| encoder.deinit();
    self.* = .{};
}

/// A subsequent ANSI frame will erase all previous image cells.
pub fn retire(self: *State, r: *render.Renderer) void {
    for (self.previous) |old| if (old != null) {
        r.invalidate();
        self.previous = @splat(null);
        break;
    };
}

fn ready(self: *State, q: *images.Queue) bool {
    if (q.used == 0) return false;
    if (self.encoder == null) self.encoder = Encoder.init(q.allocator);
    self.encoder.?.reserve() catch return false;
    return true;
}

fn position(writer: anytype, x: usize, y: usize) !void {
    var buf: [32]u8 = undefined;
    try writer.writeAll(try std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ y + 1, x + 1 }));
}

pub fn present(self: *State, r: *render.Renderer, q: *images.Queue, writer: anytype) !render.Stats {
    const allow = r.mode != .mono and self.ready(q);
    var slots: Slots = @splat(null);
    var pictures: [images.capacity]?images.Placement = @splat(null);
    for (&slots, self.previous, 0..) |*slot, old, i| {
        // A pane with text painted over it resolves to cells. Never send
        // pixels over a dialog or an editor's cursor.
        if (q.take(&r.grid, i, allow)) |pic| {
            slot.* = .{
                .shape = .{ .area = pic.area, .width = pic.source.w, .height = pic.source.h },
                .hash = std.hash.Wyhash.hash(0, pic.source.bytes),
            };
            pictures[i] = pic;
        }
        // A deleted or moved picture can expose blank cells. A plain
        // differential render would skip them, leaving the old image.
        if (old) |before| {
            if (slot.* == null or !std.meta.eql(before.shape, slot.*.?.shape)) r.invalidate();
        }
    }
    q.finish(&r.grid);

    var stats = try r.present(writer);
    var moved = false;
    for (pictures, slots, self.previous) |pic, now, old| {
        const layer = pic orelse continue;
        if (!r.repainted and std.meta.eql(now, old)) continue;
        try position(writer, layer.area.x, layer.area.y);
        try self.encoder.?.write(writer, layer.source, .{ .w = layer.source.w, .h = layer.source.h });
        stats.moves += 1;
        moved = true;
    }
    if (moved) {
        const cursor = r.grid.text_cursor orelse core.Grid.TextCursor{ .x = 0, .y = 0 };
        try position(writer, cursor.x, cursor.y);
        stats.moves += 1;
    }
    self.previous = slots;
    return stats;
}

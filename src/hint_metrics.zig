//! Shared by the single-row hints and the responsive bar.
const uni = @import("unicode.zig");
const hints = @import("hints.zig");

/// Stop at the first cluster outside the view. The caller only needs to
/// distinguish exact widths from content that cannot possibly fit.
pub fn measure(text: []const u8, limit: usize) usize {
    const prefix = uni.fitPrefix(text, limit, false);
    return if (prefix.bytes == text.len) prefix.cells else limit + 1;
}

/// Stable priority order without moving or copying any borrowed strings.
pub fn rank(items: []const hints.Item, order: *[hints.max_items]u8) []const u8 {
    for (items, 0..) |item, i| {
        var p = i;
        while (p != 0 and items[order[p - 1]].priority < item.priority) : (p -= 1)
            order[p] = order[p - 1];
        order[p] = @intCast(i);
    }
    return order[0..items.len];
}

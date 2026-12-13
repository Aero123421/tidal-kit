const std = @import("std");
const t = std.testing;
const Presenter = @import("presenter.zig").Presenter;
const Image = @import("image.zig").Image;
const Rect = @import("core.zig").Rect;

const image = Image{ .w = 12, .h = 12, .bytes = &([_]u8{0x55} ** 432) };
const clipped = [_]Rect{
    .{ .w = 6, .h = 1 },
    .{ .y = 1, .w = 2, .h = 2 },
    .{ .x = 4, .y = 1, .w = 2, .h = 2 },
};
const clear = "\x1b_Ga=d,d=i,i=25,q=2;\x1b\\";
const release = "\x1b_Ga=d,d=I,i=25,q=2;\x1b\\";
const visible = "\x1b[?2026h" ++ clear ++
    "\x1b[3;4H\x1b_Ga=p,i=25,p=1,x=0,y=0,w=12,h=4,c=6,r=1,C=1,q=2;\x1b\\" ++
    "\x1b[4;4H\x1b_Ga=p,i=25,p=2,x=0,y=4,w=4,h=8,c=2,r=2,C=1,q=2;\x1b\\" ++
    "\x1b[4;8H\x1b_Ga=p,i=25,p=3,x=8,y=4,w=4,h=8,c=2,r=2,C=1,q=2;\x1b\\" ++
    "\x1b[H\x1b[?2026l";

test "crop commands reuse only the owned image and restore the full presentation" {
    var bytes = std.ArrayList(u8).init(t.allocator);
    defer bytes.deinit();
    var p = Presenter{ .first_id = 25, .origin_x = 3, .origin_y = 2 };
    try p.present(bytes.writer(), image, 6, 3);
    bytes.clearRetainingCapacity();
    var parts = clipped;
    try p.presentVisible(bytes.writer(), image, 6, 3, &parts);
    try t.expectEqualStrings(visible, bytes.items);
    try t.expectEqual(bytes.items.len, p.last.bytes);
    try t.expect(p.last.placed == 3 and p.last.sent == 0 and p.last.deleted == 0);

    bytes.clearRetainingCapacity();
    @memset(&parts, .{}); // The presenter retains no reference to caller storage.
    try p.presentVisible(bytes.writer(), image, 6, 3, &clipped);
    try t.expect(p.last.bytes == 0 and bytes.items.len == 0);

    // Resending a changed tile resets its original placement, so reapply
    // every crop even if the menu itself did not move.
    var rgb = image.bytes[0..432].*;
    rgb[0] = 0;
    const changed = try Image.init(12, 12, &rgb);
    try p.presentVisible(bytes.writer(), changed, 6, 3, &clipped);
    try t.expectEqual(1, p.last.sent);
    try t.expectEqual(3, p.last.placed);
    try t.expect(std.mem.endsWith(u8, bytes.items, visible["\x1b[?2026h".len..]));

    bytes.clearRetainingCapacity();
    try p.present(bytes.writer(), changed, 6, 3);
    try t.expectEqualStrings("\x1b[?2026h" ++ clear ++
        "\x1b[3;4H\x1b_Ga=p,i=25,p=1,x=0,y=0,w=12,h=12,c=6,r=3,C=1,q=2;\x1b\\\x1b[H\x1b[?2026l", bytes.items);
    try t.expect(p.last.placed == 1 and p.last.sent == 0);
    bytes.clearRetainingCapacity();
    try p.close(bytes.writer());
    try t.expectEqualStrings(release, bytes.items);
}

test "invalid or overlapping clips leave the display and the original cache alone" {
    var p = Presenter{};
    var bytes = std.ArrayList(u8).init(t.allocator);
    defer bytes.deinit();
    try p.presentVisible(bytes.writer(), image, 6, 3, &clipped);
    bytes.clearRetainingCapacity();
    const invalid = [_][]const Rect{
        &.{.{}},
        &.{.{ .x = std.math.maxInt(usize), .w = 1, .h = 1 }},
        &.{.{ .x = 5, .w = 2, .h = 1 }},
        &.{.{ .y = 2, .w = 1, .h = 2 }},
        &.{ clipped[0], clipped[0] },
        &([_]Rect{clipped[1]} ** 17),
    };
    for (invalid) |rects|
        try t.expectError(error.InvalidPlacement, p.presentVisible(bytes.writer(), image, 6, 3, rects));
    try t.expectError(error.InvalidPlacement, p.presentVisible(bytes.writer(), image, 5, 3, &.{clipped[1]}));
    try t.expectError(error.InvalidPlacement, p.presentVisible(bytes.writer(), image, 6, 5, &clipped));
    try p.presentVisible(bytes.writer(), image, 6, 3, &clipped);
    try t.expectEqual(0, bytes.items.len);
}

test "each interrupted clip update is repaired by a complete replacement or targeted close" {
    var storage: [2048]u8 = undefined;
    for (0..visible.len) |stop| {
        var p = Presenter{ .first_id = 25, .origin_x = 3, .origin_y = 2 };
        var output = std.io.fixedBufferStream(&storage);
        try p.present(output.writer(), image, 6, 3);
        var limited = std.io.fixedBufferStream(storage[0..stop]);
        try t.expectError(error.NoSpaceLeft, p.presentVisible(limited.writer(), image, 6, 3, &clipped));
        try t.expectEqualStrings(visible[0..stop], limited.getWritten());
        output.reset();
        if (stop % 2 == 0) {
            try p.close(output.writer());
            try t.expectEqualStrings("\x1b\\\x1b[?2026l" ++ release, output.getWritten());
        } else {
            try p.presentVisible(output.writer(), image, 6, 3, &clipped);
            try t.expect(std.mem.startsWith(u8, output.getWritten(), "\x1b\\\x1b[?2026l" ++ release));
            try t.expect(std.mem.endsWith(u8, output.getWritten(), visible["\x1b[?2026h".len..]));
            try t.expect(p.last.sent == 1 and p.last.placed == 3 and p.last.deleted == 1);
            try p.close(output.writer());
        }
        output.reset();
        try p.close(output.writer());
        try t.expect(output.getWritten().len == 0);
    }
}

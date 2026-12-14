//! Shared --images value for full-screen examples. Font size and window
//! dimensions are deliberately separate. A border can affect the latter.
const std = @import("std");
const ui = @import("tidal");
const Mode = @This();

protocol: ui.panes.Protocol = .auto,
cell: ?ui.terminal.Size = null,

pub fn parse(value: []const u8) ?Mode {
    if (std.meta.stringToEnum(ui.panes.Protocol, value)) |protocol| return .{ .protocol = protocol };
    const prefix = "sixel:";
    if (!std.mem.startsWith(u8, value, prefix)) return null;
    const size = value[prefix.len..];
    const pos = std.mem.indexOfScalar(u8, size, 'x') orelse return null;
    const cell = ui.terminal.Size{
        .w = number(size[0..pos]) orelse return null,
        .h = number(size[pos + 1 ..]) orelse return null,
    };
    if (!ui.panes.validCell(cell)) return null;
    return .{ .protocol = .sixel, .cell = cell };
}

fn number(value: []const u8) ?usize {
    for (value) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseUnsigned(usize, value, 10) catch null;
}

test "SIXEL cell size is explicit and bounded" {
    const measured = parse("sixel").?;
    try std.testing.expect(measured.protocol == .sixel and measured.cell == null);
    const manual = parse("sixel:12x24").?;
    try std.testing.expect(manual.protocol == .sixel and manual.cell.?.w == 12 and manual.cell.?.h == 24);
    try std.testing.expect(parse("sixel:1x256") != null);
    for ([_][]const u8{
        "",            "kitty:10x20", "sixel:",     "sixel:x2",    "sixel:2x",    "sixel:0x1",
        "sixel:9x257", "sixel:10X20", "sixel:+2x1", "sixel:2_2x1", "sixel:1x1x1", "sixel:99999999999999999999999x12",
    }) |bad| try std.testing.expect(parse(bad) == null);
}

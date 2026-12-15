//! Model and input fixtures shared by the typed view tests.
const input = @import("input.zig");
const widgets = @import("widgets.zig");
const Picker = @import("picker.zig").Picker;
const Field = @import("field.zig");

pub const TestId = enum { query, group, save, done, menu, other, status, cancel };
pub const TestUI = @import("view.zig").UI(TestId);
pub const TestModel = struct {
    query: Field,
    group: widgets.Selection = .{},
    menu: widgets.Selection = .{},
    done: bool = false,
    other: Picker,
};

pub fn keyEvent(code: input.Code) input.Event {
    return .{ .key = .{ .code = code } };
}

pub fn mouseEvent(x: usize, y: usize, button: input.MouseButton) input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .kind = .press, .button = button } };
}

pub fn pasteInto(v: *TestUI, model: anytype, bytes: []const u8) TestUI.Result {
    _ = v.handle(model, .paste_begin);
    for (bytes) |b| _ = v.handle(model, .{ .paste_byte = b });
    return v.handle(model, .paste_end);
}

//! Pointer activation reuses the same command path as keyboard input.
//! Combined shortcuts like n/p have no hit target.
const ui = @import("tidal");
const chrome = @import("chrome.zig");
const Model = @import("model.zig");
const Text = []const u8;
pub const Controller = ui.hints.Controller(Command);
pub const Command = enum(u8) {
    open = '\r',
    back = 27,
    tab = '\t',
    map = 'm',
    files = 'f',
    find = '/',
    viewed = ' ',
    layout = 's',
    side = 't',
    zoom = 'z',
    refresh = 'r',
    help = '?',
    quit = 'q',
    last = 'l',
    all = 'a',
    staged = 'i',
    unstaged = 'u',

    pub fn event(self: Command) ui.input.Event {
        return .{ .key = switch (self) {
            .open => .{ .code = .enter },
            .back => .{ .code = .escape },
            .tab => .{ .code = .tab },
            else => .{ .code = .char, .cp = @intFromEnum(self) },
        } };
    }
};

const Bar = struct {
    items: [16]Controller.Action = undefined,
    n: usize = 0,

    fn add(self: *Bar, id: ?Command, key: Text, label: Text, priority: u8) void {
        self.items[self.n] = .{ .id = id, .key = key, .label = label, .priority = priority };
        self.n += 1;
    }

    fn draw(self: *Bar, controller: *Controller, c: ui.Canvas, trailing: ?usize) void {
        var theme = chrome.theme;
        theme.bg = chrome.rail;
        c.clear(theme.normal());
        const inset: usize = @intFromBool(c.w >= 16);
        const area = chrome.part(c, inset, c.w - 2 * inset);
        const options = ui.hints.BarOptions{
            .theme = theme,
            .primary = 0,
            .trailing = trailing,
            .keep_gap = c.w >= 24,
        };
        _ = controller.draw(area, self.items[0..self.n], options) catch unreachable;
    }
};

pub fn draw(m: *Model, c: ui.Canvas) void {
    var bar = Bar{};
    if (m.overlay == .help or m.overlay == .files) {
        bar.add(.back, "Esc", if (c.w >= 9) "Close" else "", 10);
        bar.add(null, "↑↓", if (m.overlay == .help) "Scroll" else "Move", 1);
        if (m.overlay == .files) bar.add(.open, "Enter", "Open", 9);
        return bar.draw(&m.footer, c, null);
    }
    const side = m.pairedSide();
    // At 122 cells all shortcuts fit, including both insets and 2-cell
    // gaps. Otherwise borrow Map's five cells so no other target moves.
    const share_map = side != null and c.w < 122;
    const narrow = c.w < 30 or (!m.files_focused and m.view() != null and c.w < 40);
    if (m.list.files.len == 0) {
        bar.add(.last, "l", "Last commit", 8);
        bar.add(.refresh, "r", "Refresh", 7);
        bar.add(.all, "a", "Working tree", 4);
        bar.add(.staged, "i", "Staged", 3);
        bar.add(.unstaged, "u", "Unstaged", 2);
    } else {
        if (m.files_focused) {
            bar.add(.open, "Enter", "Open", 9);
            bar.add(.tab, "Tab", "Patch", 8);
        } else {
            if (m.view() != null) bar.add(null, "n/p", "Hunk", 8);
            bar.add(.tab, "Tab", "Files", 9);
            if (m.view() != null) bar.add(.find, "/", "Find", 6);
        }
        if (!m.files_focused or c.w >= 44) bar.add(.files, "f", "Filter", 5);
        if (m.preview != null and m.worker == null) bar.add(.viewed, "Space", "Viewed", 4);
        if (share_map) {
            bar.add(.side, "t", if (side == .old) "New" else "Old", 4);
        } else if (c.w >= 44) bar.add(.map, "m", "Map", 3);
        if (m.files_focused) {
            if (c.w >= 44) bar.add(null, "↑↓", "Move", 2);
        } else {
            bar.add(null, "[ ]", "File", 2);
            if (m.view() != null) bar.add(.layout, "s", "Layout", 2);
            if (c.w >= 100) bar.add(.zoom, "z", "Zoom", 1);
        }
        bar.add(.refresh, "r", "Refresh", 1);
    }
    if (side != null and !share_map) bar.add(.side, "t", if (side == .old) "New" else "Old", 4);
    const trailing = bar.n;
    bar.add(.help, "?", if (c.w >= 44) "Help" else "", 7);
    bar.add(.quit, "q", if (narrow) "" else "Quit", 10);
    bar.draw(&m.footer, c, trailing);
}

pub fn fileMap(controller: *Controller, c: ui.Canvas, zoom: bool, scale: bool) void {
    var bar = Bar{};
    bar.add(.open, "Enter", if (zoom) "zoom" else "open", 9);
    bar.add(.back, "Esc", if (c.w < 24) "" else "back", 10);
    bar.add(null, "←/→", "move", 4);
    if (scale) bar.add(.layout, "s", "scale", 5);
    bar.add(null, "g/G", "ends", 2);
    bar.add(null, "PgUp/PgDn", "page", 1);
    bar.add(.map, "m", "close", 3);
    const trailing = bar.n;
    bar.add(.quit, "q", if (c.w < 24) "" else "quit", 8);
    bar.draw(controller, c, trailing);
}

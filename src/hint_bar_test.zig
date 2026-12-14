const std = @import("std");
const hints = @import("hints.zig");
const widgets = @import("widgets.zig");
const core = @import("core.zig");
const design = @import("design.zig");
const t = std.testing;
const Rect = core.Rect;
const items = [_]hints.Item{
    .{ .key = "⇧ Tab", .label = "back", .compact = "←", .priority = 2 },
    .{ .key = "F2", .label = "保存する", .compact = "保存", .priority = 4 },
    .{ .key = "　" },
    .{ .key = "👩‍💻", .label = "e\u{301}dit", .priority = 1 },
    .{ .key = "Cmd+↵", .label = "send", .compact = "go" },
    .{ .key = "?", .label = "help", .compact = "", .priority = 3 },
    .{ .key = "q", .label = "quit", .compact = "", .priority = 4 },
};

fn checkPart(outer: Rect, inner: Rect) !void {
    if (inner.w == 0) return t.expectEqual(Rect{}, inner);
    try t.expect(inner.h > 0);
    try t.expectEqual(inner, outer.intersect(inner));
}

fn checkLayout(w: usize, h: usize, options: hints.BarOptions) !void {
    const plan = try hints.measureBar(w, h, &items, options);
    const area = Rect{ .w = w, .h = h };
    try checkPart(area, plan.frame);
    try t.expectEqual(items.len, plan.count);
    try t.expectEqual(plan.shown == 0, plan.frame.w == 0);
    try t.expect(plan.hit(w, h) == null);
    try t.expect(plan.hit(std.math.maxInt(usize), std.math.maxInt(usize)) == null);
    try t.expect(plan.slots[2].bounds.w == 0);
    const border: usize = @intFromBool(plan.variant == .floating);
    const inside = plan.frame.inset(border, border);
    const stack = plan.variant == .toolbar;
    if (!options.wrap) try t.expect(inside.h <= @as(usize, if (stack) 2 else 1));
    var last: ?Rect = null;
    var last_index: usize = 0;
    var shown: usize = 0;
    for (items, plan.placements(), 0..) |item, *slot, i| {
        try t.expectEqual(options.isDisabled(i), slot.disabled);
        const b = slot.bounds;
        if (b.w == 0) {
            try t.expectEqual(hints.Placement{ .disabled = slot.disabled }, slot.*);
            continue;
        }
        shown += 1;
        try checkPart(inside, b);
        try checkPart(b, slot.cap);
        try checkPart(slot.cap, slot.key);
        try checkPart(b, slot.label);
        try checkPart(inside, slot.separator);
        try t.expectEqual(core.width(item.key), slot.key.w);
        try t.expectEqual(core.width(slot.labelText(item)), slot.label.w);
        try t.expect(slot.key.h == 1 and slot.key.y == b.y);
        try t.expect(b.h == if (stack) @as(usize, 2) else 1);
        if (slot.label.w != 0) {
            try t.expect(slot.label.y == b.y + b.h - 1);
            if (!stack) try t.expect(slot.label.x > slot.cap.x + slot.cap.w);
        }
        if (last) |prev| {
            if (b.y == prev.y) {
                if (options.keep_gap) try t.expect(plan.gap >= if (options.gap == 0) @as(usize, 2) else options.gap);
                const split = options.trailing orelse items.len;
                if (last_index < split and i >= split) {
                    try t.expect(b.x >= prev.x + prev.w + plan.gap);
                    try t.expectEqual(0, slot.separator.w);
                } else {
                    const expected = prev.x + prev.w + plan.gap;
                    if (last_index < options.reserve.len) {
                        try t.expect(b.x >= expected and b.x <= expected + options.reserve[last_index]);
                    } else try t.expectEqual(expected, b.x);
                }
                for (prev.x + prev.w..b.x) |x| try t.expect(plan.hit(x, b.y) == null);
                if (slot.separator.w > 0) {
                    try t.expect(slot.separator.x >= prev.x + prev.w);
                    try t.expect(slot.separator.x + slot.separator.w <= b.x);
                    try t.expectEqual(core.width(options.separatorText(plan.variant)), slot.separator.w);
                }
            } else {
                try t.expect(options.wrap and b.y == prev.y + prev.h);
                try t.expect(slot.separator.w == 0);
            }
        } else try t.expect(b.y == border and slot.separator.w == 0);
        for (b.y..b.y + b.h) |y| {
            for (b.x..b.x + b.w) |x| {
                try t.expectEqual(if (slot.disabled) null else @as(?usize, i), plan.hit(x, y));
            }
        }
        last = b;
        last_index = i;
    }
    try t.expectEqual(shown, plan.shown);
}

test "preserve a minimum gap before restoring labels, reservations and padding" {
    const shortcuts = [_]hints.Item{ .{ .key = "x" }, .{ .key = "q", .priority = 2 } };
    try t.expectEqual(2, (try hints.measureBar(3, 1, &shortcuts, .{})).shown);
    const narrow = try hints.measureBar(3, 1, &shortcuts, .{ .keep_gap = true });
    try t.expectEqual(1, narrow.shown);
    try t.expectEqual(1, narrow.hit(0, 0).?);
    const snap = try hints.measureBar(4, 1, &shortcuts, .{ .gap = 0, .keep_gap = true, .reserve = &.{2} });
    try t.expectEqual(2, snap.shown);
    try t.expectEqual(3, snap.slots[1].bounds.x);
    for (std.enums.values(hints.Variant)) |variant| {
        for ([_]usize{ 0, 1, 2, 4, 8192 }) |gap| {
            for (0..80) |w| {
                for (1..6) |h| {
                    try checkLayout(w, h, .{
                        .variant = variant,
                        .gap = gap,
                        .keep_gap = true,
                        .wrap = h > 1,
                        .trailing = 5,
                        .padding = 1,
                        .reserve = &.{ 11, 10, 3 },
                    });
                }
            }
        }
    }
}

test "trailing groups keep the last action at the edge across wraps, clipping and hidden members" {
    for (std.enums.values(hints.Variant)) |variant| {
        for (0..items.len) |split| {
            for (1..67) |w| {
                for (1..6) |height| {
                    const opts = hints.BarOptions{
                        .variant = variant,
                        .trailing = split,
                        .primary = 0,
                        .alignment = .center,
                        .padding = 1,
                        .separator = "│",
                        .wrap = height % 2 == 1,
                    };
                    try checkLayout(w, height, opts);
                    const plan = try hints.measureBar(w, height, &items, opts);
                    const quit = plan.slots[items.len - 1].bounds;
                    const edge = w - @as(usize, @intFromBool(plan.variant == .floating));
                    if (quit.w > 0) try t.expectEqual(edge, quit.x + quit.w);
                }
            }
        }
    }
}

test "longer labels keep their place without making the next button drift" {
    for (std.enums.values(hints.Variant)) |variant| {
        const opts = hints.BarOptions{
            .variant = variant,
            .reserve = &.{if (variant == .toolbar) 5 else 7},
            .gap = 2,
            .padding = 1,
        };
        var commands = [_]hints.Item{ .{ .key = "p", .label = "Play" }, .{ .key = "q", .label = "Quit" } };
        const play = try hints.measureBar(40, 4, &commands, opts);
        commands[0].label = "Pause";
        const pause = try hints.measureBar(40, 4, &commands, opts);
        try t.expectEqualDeep(play.frame, pause.frame);
        try t.expectEqualDeep(play.slots[1], pause.slots[1]);
        const short = play.slots[0].bounds;
        const long = pause.slots[0].bounds;
        try t.expectEqual(short.w + 1, long.w);
        try t.expect(play.hit(short.x + short.w, short.y) == null);
        try t.expect(pause.hit(short.x + short.w, short.y) == 0);
    }
    const keys = [_]hints.Item{ .{ .key = "a" }, .{ .key = "b" }, .{ .key = "c" } };
    const compact = try hints.measureBar(7, 1, &keys, .{ .reserve = &.{ 3, 4 } });
    try t.expectEqualDeep(try hints.measureBar(7, 1, &keys, .{}), compact);
    const wrapped = try hints.measureBar(7, 2, &keys, .{ .reserve = &.{ 3, 4 }, .wrap = true });
    try t.expectEqual(2, wrapped.frame.h);
    try t.expectEqual(4 + wrapped.gap, wrapped.slots[2].key.x);
}

test "emphasis leaves hit areas, selection and overrides intact" {
    const actions = [_]hints.Item{ .{ .key = "s", .label = "Save" }, .{ .key = "q", .label = "Quit" } };
    const theme = design.preset(.harbor);
    var options = hints.BarOptions{ .theme = theme, .trailing = 1, .padding = 1 };
    const original = try hints.measureBar(40, 1, &actions, options);
    options.primary = 0;
    const plan = try hints.measureBar(40, 1, &actions, options);
    try t.expectEqualDeep(original, plan);
    const first = options.styles(.minimal, 0);
    try t.expectEqual(theme.accent, first.key.fg);
    try t.expectEqual(theme.accent, first.label.fg);
    try t.expect(first.label.attrs.bold);
    try t.expectEqual(theme.muted, options.styles(.minimal, 1).label.fg);
    try t.expect(plan.hit(0, 0) == 0 and plan.hit(7, 0) == 0);
    try t.expect(plan.hit(8, 0) == null and plan.hit(39, 0) == 1);
    try t.expectEqual(1, plan.slots[0].key.x);
    try t.expectEqual(3, plan.slots[0].label.x);
    options.pressed = 0;
    options.disabled = 1;
    const disabled = options.styles(.minimal, 0);
    try t.expectEqual(theme.muted, disabled.key.fg);
    try t.expect(!disabled.key.attrs.reverse);
    options.surface = .{ .fg = 0xff00dd, .bg = 0, .attrs = .{ .reverse = true } };
    try t.expectEqual(0xff00dd, (try hints.measureBar(40, 1, &actions, options)).background);
}

test "emphasis and disabled states respect the ink on custom shortcut backgrounds" {
    const theme = design.preset(.paper);
    var options = hints.BarOptions{
        .theme = theme,
        .primary = 0,
        .key = .{ .fg = theme.bg, .bg = theme.accent },
        .label = .{ .fg = theme.bg, .bg = theme.muted },
    };
    const rest = options.styles(.keycaps, 0);
    try t.expectEqual(theme.bg, rest.key.fg);
    try t.expectEqual(theme.bg, rest.label.fg);
    try t.expect(rest.key.attrs.bold and rest.label.attrs.bold);
    options.key.?.attrs.reverse = true;
    options.hovered = 0;
    const hover = options.styles(.keycaps, 0);
    try t.expect(!hover.key.attrs.reverse and hover.key.attrs.underline);
    try t.expectEqual(hover.surface.bg, hover.key.bg);
    try options.setDisabled(0, true);
    const off = options.styles(.keycaps, 0);
    try t.expect(off.label.attrs.italic and !off.label.attrs.dim);
    try t.expect(@import("palette.zig").score(off.label.fg, &.{off.label.bg}) >= 4.5);
}

test "hint bar positions stay in bounds and hit exactly one action at every size" {
    for (std.enums.values(hints.Variant)) |variant| {
        for (std.enums.values(widgets.Align)) |alignment| {
            for (0..7) |height| {
                for (0..85) |width| {
                    for ([_]bool{ false, true }) |wrap| {
                        try checkLayout(width, height, .{
                            .variant = variant,
                            .alignment = alignment,
                            .wrap = wrap,
                            .reserve = if (width % 2 == 0) &.{ 14, 9, 11, 0, 18 } else &.{},
                            .disabled = 0b10100,
                            .focused = 1,
                            .hovered = 5,
                            .pressed = 3,
                            .selected = 0,
                            .padding = if (width % 3 == 0) 2 else null,
                            .separator = if (width % 5 == 0) "◇海" else null,
                        });
                    }
                }
            }
        }
    }
}

test "minimal has the same unbroken actions, priorities and alignment as the one-row API" {
    for (std.enums.values(widgets.Align)) |alignment| {
        for (1..5) |gap| {
            for (0..100) |width| {
                const previous = try hints.layout(width, &items, .{ .gap = gap, .alignment = alignment });
                const plan = try hints.measureBar(width, 1, &items, .{ .gap = gap, .alignment = alignment });
                try t.expectEqual(previous.shown, plan.shown);
                try t.expectEqual(previous.width, plan.frame.w);
                for (plan.placements(), previous.spans()) |slot, old| {
                    try t.expectEqual(old.x, slot.bounds.x);
                    try t.expectEqual(old.w, slot.bounds.w);
                    try t.expectEqual(old.compact, slot.compact);
                }
            }
        }
    }
}

test "a frame yields to a whole shortcut and toolbars degrade at one row" {
    const labels = [_]hints.Item{
        .{ .key = "q", .priority = 1 },
        .{ .key = "Ctrl+Z", .label = "undo", .compact = "", .priority = 2 },
    };
    const exact = try hints.measureBar(6, 3, &labels, .{ .variant = .floating });
    try t.expectEqual(hints.Variant.keycaps, exact.variant);
    try t.expect(exact.hit(0, 0) == 1 and exact.hit(5, 0) == 1);
    const roomy = try hints.measureBar(12, 3, &labels, .{ .variant = .floating });
    try t.expectEqual(hints.Variant.floating, roomy.variant);
    try t.expect(roomy.hit(0, 0) == null and roomy.hit(1, 1) == 0);
    try t.expect(roomy.slots[1].compact and roomy.slots[1].key.w == 6);
    for ([_]hints.Variant{ .floating, .toolbar }) |variant| {
        const small = try hints.measureBar(40, 1, &labels, .{ .variant = variant });
        try t.expectEqual(hints.Variant.keycaps, small.variant);
        try t.expect(small.shown == 2 and small.frame.h == 1 and !small.slots[1].compact);
    }
}

test "every variant uses its measurement, controls all four styles and preserves neighbors" {
    var grid = try core.Grid.init(t.allocator, 90, 8);
    defer grid.deinit();
    const page = grid.canvas();
    const c = page.view(.{ .x = 3, .y = 2, .w = 83, .h = 5 });
    const labels = [_]hints.Item{
        .{ .key = "F2", .label = "保存" },
        .{ .key = "←", .label = "back" },
        .{ .key = "⇧ Tab", .label = "選択" },
    };
    for (std.enums.values(hints.Variant)) |variant| {
        const o = hints.BarOptions{
            .variant = variant,
            .theme = design.preset(.harbor),
            .alignment = .center,
            .separator = "• ",
            .key = .{ .fg = 0x011229, .bg = 0xffe580, .attrs = .{ .bold = true } },
            .label = .{ .fg = 0x86ffff, .bg = 0x011229 },
            .surface = .{ .fg = 0xffffff, .bg = 0x011229 },
            .divider = .{ .fg = 0xcdc0ff, .bg = 0x011229 },
        };
        const plan = try hints.measureBar(c.w, c.h, &labels, o);
        const origin = plan.slots[0];
        for (0..6) |state| {
            var next = o;
            switch (state) {
                1 => next.hovered = 0,
                2 => next.selected = 0,
                3 => next.focused = 0,
                4 => next.pressed = 0,
                5 => {
                    try next.setDisabled(0, true);
                    next.pressed = 0;
                    next.hovered = 0;
                },
                else => {},
            }
            page.fill(page.bounds(), '.', .{});
            const drawn = try hints.bar(c, &labels, next);
            const measured = try hints.measureBar(c.w, c.h, &labels, next);
            try t.expectEqualDeep(measured, drawn);
            try t.expectEqual(plan.frame, drawn.frame);
            for (drawn.placements(), plan.placements()) |a, b| try t.expectEqual(a.bounds, b.bounds);
            try t.expectEqual(state == 5, drawn.hit(origin.key.x, origin.key.y) == null);
            const styles = next.styles(drawn.variant, 0);
            try t.expect(c.get(origin.key.x, origin.key.y).style.eql(styles.key));
            try t.expect(c.get(origin.label.x, origin.label.y).style.eql(styles.label));
            try t.expect(c.get(origin.label.x, origin.label.y).cp == '保');
            const sep = drawn.slots[1].separator;
            try t.expect(c.get(sep.x, sep.y).style.eql(o.divider.?));
            try t.expect(c.get(sep.x, sep.y).cp == '•');
            try t.expect(c.get(0, 0).style.eql(o.surface.?));
            if (variant == .floating) {
                const frame = drawn.frame;
                try t.expect(c.get(frame.x, 0).cp == '╭');
                try t.expect(c.get(frame.x + frame.w - 1, frame.h - 1).cp == '╯');
            }
            for (0..page.h) |y| {
                for (0..page.w) |x| {
                    if (y >= c.oy and y < c.oy + drawn.frame.h and x >= c.ox and x < c.ox + c.w) continue;
                    try t.expectEqual(@as(u21, '.'), page.get(x, y).cp);
                }
            }
        }
    }
}

test "bar limits, upper disabled bit, blank keys and invalid input are atomic" {
    const many = [_]hints.Item{.{ .key = "x" }} ** (hints.max_items + 1);
    const all = many[0..hints.max_items];
    const max = core.Grid.max_axis;
    var opts = hints.BarOptions{ .wrap = true, .gap = max, .padding = max, .separator = "x" ** (max + 1) };
    try opts.setDisabled(63, true);
    try t.expect(!opts.isDisabled(64));
    const plan = try hints.measureBar(max, max, all, opts);
    try t.expectEqual(64, plan.shown);
    try t.expectEqual(64, plan.frame.h);
    try t.expect(plan.hit(0, 63) == null and plan.hit(0, 62) == 62);
    try opts.setDisabled(63, false);
    try t.expectEqual(0, opts.disabled);
    try t.expectError(error.InvalidOptions, opts.setDisabled(64, true));
    try t.expectError(error.TooManyHints, hints.measureBar(0, 0, &many, .{}));
    try t.expectError(error.InvalidWidth, hints.measureBar(max + 1, 1, all, .{}));
    try t.expectError(error.InvalidHeight, hints.measureBar(1, max + 1, all, .{}));

    var grid = try core.Grid.init(t.allocator, 4, 1);
    defer grid.deinit();
    const c = grid.canvas();
    c.fill(c.bounds(), '.', .{});
    const empty = try hints.bar(c, &.{ .{ .key = "" }, .{ .key = "　" }, .{ .key = "x" ** 8193 } }, .{});
    try t.expect(empty.shown == 0 and empty.frame.h == 0);
    for ([_]hints.BarOptions{
        .{ .reserve = &.{ 0, 0 } },     .{ .reserve = &.{max + 1} },
        .{ .trailing = 1 },             .{ .primary = 1 },
        .{ .gap = max + 1 },            .{ .padding = max + 1 },
        .{ .disabled = 2 },             .{ .hovered = 1 },
        .{ .selected = 1 },             .{ .pressed = 1 },
        .{ .focused = 1 },              .{ .theme = .{ .edge = 1 << 24 } },
        .{ .key = .{ .fg = 1 << 24 } }, .{ .surface = .{ .attrs = .{ ._pad = 1 } } },
    }) |bad| {
        try t.expectError(error.InvalidOptions, hints.bar(c, all[0..1], bad));
    }
    for (0..4) |x| try t.expectEqual(@as(u21, '.'), c.get(x, 0).cp);
}

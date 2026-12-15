//! Edit one notification profile. The terminal is restored before writing JSON.
const std = @import("std");
const ui = @import("tidal");
const Text = []const u8;
const Id = enum { name, digest, review, help, review_key, help_key, leave, back, commit, more, more_key, cancel, close };
const V = ui.view.UI(Id);
const system = ui.design.System{ .theme = ui.design.preset(.harbor) };
const cli = @import("preferences_cli.zig");
const max_cells = 20;
const NameStorage = [2 * max_cells * ui.unicode.max_glyph_bytes]u8;
const Decision = enum { print, discard };

const Profile = struct {
    screen: V = .{ .system = &system, .button_hover = true },
    name: ui.Field,
    initial: cli.Settings,
    digest: bool,
    ja: bool,
    decision: ?Decision = null,
    help: bool = false,
    help_options: ui.hints.GuideOptions = .{ .system = &system },
    help_area: ui.Rect = .{},
    suspended: bool = false,
    accepted: bool = false,

    fn init(storage: []u8, ja: bool, initial: cli.Settings) !Profile {
        var self = Profile{ .name = ui.Field.init(storage), .ja = ja, .digest = initial.daily_digest, .initial = initial };
        if (!self.name.set(initial.name) or self.problem().len != 0) return error.InvalidName;
        return self;
    }

    fn tr(self: *const Profile, en: Text, ja: Text) Text {
        return if (self.ja) ja else en;
    }

    fn problem(self: *const Profile) Text {
        const text = self.name.submission() orelse return self.tr("Rejected. Retry", "再入力が必要");
        if (ui.unicode.width(text) > max_cells) return self.tr("Max 20 cells", "全角10・半角20字");
        if (ui.widgets.actionCaption(text, max_cells) == null) return self.tr("Required", "入力必須");
        return "";
    }

    fn escape(self: *Profile) ui.app.Action {
        if (self.help) {
            self.help = false;
        } else if (self.decision != null) {
            self.decision = null;
        } else if (self.digest == self.initial.daily_digest and std.mem.eql(u8, self.initial.name, self.name.value())) {
            return .quit;
        } else {
            self.decision = .discard;
        }
        return .redraw;
    }

    pub fn event(self: *Profile, ev: ui.input.Event) ui.app.Action {
        // Do not reinterpret a second event against a not-yet-painted dialog.
        if (ev == .focus) return self.screen.handle(self, ev).action;
        if (!self.screen.window_focused) return .ignore;
        const depth = @as(usize, @intFromBool(self.help)) + @intFromBool(self.decision != null);
        if (self.suspended) {
            if (ev == .key and ev.key.code == .escape and !ev.key.mods.ctrl and !ev.key.mods.alt) return self.escape();
            return .ignore;
        }
        if (self.screen.modalDepth() != depth) return .redraw;
        // Esc cancels this screen, never acknowledges a rejected name edit.
        if (depth == 0 and ev == .key and ev.key.code == .escape and
            !ev.key.mods.ctrl and !ev.key.mods.alt and self.name.submission() == null)
        {
            _ = self.screen.invalidate();
            return self.escape();
        }
        const r = self.screen.handle(self, ev);
        if (r.cancelled or r.activated == .close or r.activated == .leave or r.activated == .cancel or r.activated == .back)
            return self.escape();
        const key = if (ev == .key and !ev.key.mods.alt and !ev.key.mods.ctrl and !ev.key.mods.shift) ev.key.code else null;
        if (key == .f1 or r.activated == .help or r.activated == .help_key or r.activated == .more or r.activated == .more_key) {
            self.help = !self.help;
            self.help_options.first = .{};
            return .redraw;
        }
        if (self.help) {
            const guide = Guide.init(self);
            if (ui.hints.scrollGuide(&self.help_options, self.help_area, guide.items(), ev) catch unreachable) return .redraw;
            return r.action;
        }
        if (self.decision) |intent| {
            if (r.activated == .commit) {
                self.accepted = intent == .print and self.problem().len == 0;
                return .quit;
            }
            if (self.screen.moveFocusForEvent(ev)) return .redraw;
        } else if (r.activated == .review or r.activated == .review_key or r.activated == .name or
            (ev == .key and ev.key.isCtrl('s')))
        {
            if (self.problem().len == 0) self.decision = .print else _ = self.screen.focusForEvent(ev, .name);
            return .redraw;
        }
        return if (r.hover_changed and r.action == .ignore) .redraw else r.action;
    }

    // Every action has a long caption, even when only the key fits the footer.
    fn editing(self: *Profile) [7]V.HintAction {
        return .{
            .{ .id = .review_key, .key = "Ctrl+S", .label = self.tr("Review", "確認"), .priority = 10, .disabled = self.problem().len != 0 },
            .{ .key = "Tab", .label = self.tr("Next control", "次の項目"), .compact = self.tr("Next", "次へ"), .priority = 2 },
            .{ .key = "Shift+Tab", .label = self.tr("Previous control", "前の項目") },
            .{ .key = "Ctrl+U", .label = self.tr("Clear name while editing", "編集中の名前を消去") },
            .{ .key = "Space", .label = self.tr("Toggle the daily digest checkbox", "日次メールのチェックを切り替え") },
            .{ .id = .help_key, .key = "F1", .label = self.tr("Help", "操作"), .priority = 7, .compact = "" },
            .{ .id = .leave, .key = "Esc", .label = self.tr("Cancel", "中止"), .priority = 10 },
        };
    }

    fn confirming(self: *Profile) [4]V.HintAction {
        return .{
            .{ .key = "Enter", .label = self.tr("Select", "選択"), .priority = 8 },
            .{ .key = "← →", .label = self.tr("Move between buttons", "ボタン間を移動"), .compact = self.tr("Move", "移動") },
            .{ .id = .more_key, .key = "F1", .label = self.tr("Help", "操作"), .priority = 7, .compact = "" },
            .{ .id = .cancel, .key = "Esc", .label = self.tr("Back", "戻る"), .priority = 10 },
        };
    }

    pub fn draw(self: *Profile, c: ui.Canvas, _: ui.app.Frame) void {
        c.clear(system.style(.body, .{}));
        self.suspended = c.w < 24 or c.h < 6;
        if (self.suspended) {
            _ = self.screen.invalidate();
            _ = ui.widgets.paragraph(c, self.tr("Resize to 24×6", "24×6 以上に拡大"), system.style(.title, .{}));
            return;
        }
        const edit = self.editing();
        const confirm = self.confirming();
        const error_text = self.problem();
        const field = V.field(.name, "");
        const roomy = c.h >= 11;
        const gap: usize = @intFromBool(roomy);
        const inset = @max(@as(usize, @intFromBool(c.w >= 26)), (c.w -| 56) / 2);
        const content = V.column(.{ .gap = gap }, &.{
            V.text(self.tr("Notifications", "通知設定")).semantic(.title).fixed(1),
            V.formRow(.{
                .label = self.tr("Name", "名前"),
                .status = if (error_text.len == 0) .normal else .invalid,
                .message = if (error_text.len != 0) error_text else self.tr("Up to 20 cells", "全角10・半角20字"),
                .reserve_message = true,
            }, &field).fixed(2),
            V.checkbox(.digest, self.tr("Daily email digest", "日次メールを受け取る")).onRelease().fixed(1),
            V.row(.{ .gap = 1 }, &.{
                V.button(.review, self.tr("Review", "確認")).disabled(error_text.len != 0).onRelease(),
                V.button(.help, self.tr("Help", "操作一覧")).onRelease(),
            }).fixed(1),
            V.spacer(),
            if (self.help or self.decision != null)
                V.spacer().fixed(1)
            else
                V.hintBar(&.{ .primary = 0, .trailing = edit.len - 2 }, &edit).fixed(1),
        }).padding(inset, 0);
        const root = V.column(.{}, &.{ V.spacer().fixed((c.h -| 12) / 3), content });

        var dialogs: [2]V.Dialog = undefined;
        var n: usize = 0;
        const border = c.h >= 8 and c.w >= 30;
        const title = if (self.decision == .discard) self.tr("Discard changes?", "変更を破棄？") else self.tr("Print JSON?", "JSONを出力？");
        const detail = if (self.digest) self.tr("Daily digest on", "日次メールあり") else self.tr("Daily digest off", "日次メールなし");
        const buttons = [_]V.Node{
            V.button(.back, self.tr("Back", "戻る")).onRelease().fixed(if (c.w < 30) 7 else 11),
            V.button(.more, self.tr("Help", "操作")).onRelease(),
            V.button(.commit, if (self.decision == .discard) self.tr("Discard", "破棄") else self.tr("Print", "出力")).onRelease(),
        };
        const review_rows = [_]V.Node{
            V.text(title).semantic(.title).fixed(1),
            V.text(self.name.value()).fixed(1),
            V.text(detail).semantic(.secondary).fixed(1),
            V.spacer(),
            V.row(.{ .gap = 1 }, &buttons).fixed(1),
            if (self.help) V.spacer().fixed(1) else V.hintBar(&.{ .trailing = confirm.len - 2 }, &confirm).fixed(1),
        };
        if (self.decision != null) {
            dialogs[n] = .{ .scope_id = 1, .width = 42, .height = if (border) 8 else 6, .border = border, .body = V.column(.{}, &review_rows).padding(@intFromBool(border), 0) };
            n += 1;
        }

        var guide: Guide = undefined;
        var position: [32]u8 = undefined;
        const close = [_]V.HintAction{.{ .id = .close, .key = "Esc", .label = self.tr("Close", "閉じる") }};
        var help_rows: [3]V.Node = undefined;
        var bottom: [2]V.Node = undefined;
        if (self.help) {
            guide = Guide.init(self);
            const w = if (border) @min(c.w, 56) else c.w;
            const frame: usize = if (border) 2 else 0;
            const page = ui.hints.measureGuide(w - frame, c.h - frame - 2, guide.items(), self.help_options) catch unreachable;
            const h = if (border) @min(c.h, page.total_rows + 2 + frame) else c.h;
            const indicator = if (page.rows < page.total_rows) blk: {
                const direction: Text = if (std.meta.eql(page.first, ui.hints.GuidePosition{})) "↓" else if (std.meta.eql(page.first, page.last)) "↑" else "↕";
                if (page.first.item + 1 == page.end) break :blk std.fmt.bufPrint(&position, "{s} {d}/{d}", .{ direction, page.end, page.count }) catch unreachable;
                break :blk std.fmt.bufPrint(&position, "{s} {d}–{d}/{d}", .{ direction, page.first.item + 1, page.end, page.count }) catch unreachable;
            } else "";
            bottom = .{ V.text(indicator).semantic(.secondary), V.hintBar(&.{ .alignment = .right }, &close).fixed(12) };
            help_rows = .{
                V.text(if (self.decision != null) self.tr("Confirmation keys", "確認の操作") else self.tr("Notification keys", "通知設定の操作")).semantic(.title).fixed(1),
                V.custom(null, &guide, Guide.paint),
                V.row(.{}, &bottom).fixed(1),
            };
            dialogs[n] = .{ .scope_id = 2, .width = w, .height = h, .border = border, .body = V.column(.{}, &help_rows) };
            n += 1;
        }
        self.screen.drawDialogs(self, c, root, dialogs[0..n]);
    }
};

// The guide and footer share the same keys and full captions. Esc and F1
// control the guide itself, so leave them out of its scrollable contents.
const Guide = struct {
    owner: *Profile,
    actions: [7]V.HintAction,
    count: usize,

    fn init(owner: *Profile) Guide {
        var actions = owner.editing();
        if (owner.decision != null) {
            const confirm = owner.confirming();
            const count = confirm.len - 2;
            actions[0..count].* = confirm[0..count].*;
            return .{ .owner = owner, .actions = actions, .count = count };
        }
        if (actions[0].disabled) actions[0].label = owner.tr("Review unavailable. Edit the name", "名前を修正してから確認");
        return .{ .owner = owner, .actions = actions, .count = actions.len - 2 };
    }

    fn items(self: *const Guide) []const V.HintAction {
        return self.actions[0..self.count];
    }

    fn paint(self: *Guide, c: ui.Canvas, _: ui.widgets.Theme, _: bool) void {
        self.owner.help_area = ui.data.area(c);
        _ = ui.hints.guide(c, self.items(), self.owner.help_options) catch unreachable;
    }
};

fn run(a: std.mem.Allocator, options: cli.Options) !void {
    const out = std.io.getStdOut();
    if (options.mode == .help) return out.writeAll(cli.usage);
    const source = if (options.path) |path| try cli.read(a, path) else null;
    defer if (source) |s| a.free(s.name);
    var storage: NameStorage = undefined;
    var model = try Profile.init(&storage, options.ja, source orelse cli.sample);
    if (options.mode != .edit) {
        return @import("frame_export.zig").write(a, &model, options.width, options.height, options.color, out, if (options.mode == .svg) .svg else .snapshot);
    }
    try ui.run(a, &model, .{ .focused_input = true, .mode = options.color, .terminal = .{
        .standalone = true,
        .focus = true,
        .mouse = true,
        .hover = true,
        .controlling_tty = true,
    } });
    if (model.accepted) try cli.write(a, out, .{ .name = model.name.submission().?, .daily_digest = model.digest });
}

pub fn main() u8 {
    const a = std.heap.page_allocator;
    const args = std.process.argsAlloc(a) catch return 1;
    defer std.process.argsFree(a, args);
    const options = cli.Options.parse(args[1..]) catch |err| {
        std.debug.print("preferences: {s}\n{s}", .{ @errorName(err), cli.usage });
        return 2;
    };
    run(a, options) catch |err| {
        std.debug.print("preferences: {s}\n", .{switch (@as(anyerror, err)) {
            error.NotATerminal, error.NotForeground => "use a foreground terminal or --snapshot",
            error.InvalidProfile => "expected JSON with a string name and a boolean daily_digest",
            error.InvalidName => "expected a visible single-line name up to 20 cells",
            error.StreamTooLong, error.FileTooBig => "input exceeds 16 KiB",
            error.PipeInputExpected => "pipe JSON to --from -",
            else => @errorName(err),
        }});
        return 1;
    };
    return 0;
}

test "review, inspect shortcuts, restore focus, explicitly print" {
    const t = std.testing;
    for ([_]usize{ 80, 40, 24 }, [_]usize{ 24, 10, 6 }) |w, h| {
        var storage: NameStorage = undefined;
        var model = try Profile.init(&storage, true, cli.sample);
        var screen = try ui.testing.init(t.allocator, &model, w, h, .{ .mode = .mono });
        defer screen.deinit();
        _ = screen.step(0);
        try screen.expectContains(cli.sample.name);
        try screen.expectContains("F1");
        _ = screen.press(.enter);
        _ = screen.step(0);
        try screen.expectContains("JSON");
        try t.expect(model.screen.focused() == .back);
        _ = screen.press(.right);
        _ = screen.press(.right);
        _ = screen.press(.f1);
        _ = screen.step(0);
        try screen.expectContains("確認の操作");
        _ = screen.press(.enter);
        try t.expect(!model.accepted and !screen.finished());
        _ = screen.press(.escape);
        _ = screen.step(0);
        try t.expect(model.screen.focused() == .commit);
        _ = screen.press(.enter);
        try t.expect(model.accepted and screen.finished());
    }
}

test "resize while browsing shortcuts then resume the same editor selection" {
    const t = std.testing;
    var bytes: NameStorage = undefined;
    var model = try Profile.init(&bytes, false, cli.sample);
    var screen = try ui.testing.init(t.allocator, &model, 24, 6, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try model.name.selectBytes(0, "佐藤".len);
    _ = screen.press(.f1);
    _ = screen.step(0);
    try screen.expectContains("Notification keys");
    _ = screen.press(.down);
    _ = screen.step(0);
    try t.expectEqual(1, model.help_options.first.item);
    try screen.resize(26, 6);
    _ = screen.step(0);
    try t.expectEqual(1, model.help_options.first.item);
    try screen.clickId(&model.screen, .close);
    _ = screen.step(0);
    try t.expectEqualStrings("佐藤", model.name.selected());
    try t.expect(model.screen.focused() == .name);
    _ = screen.press(.escape);
    try t.expect(screen.finished() and !model.accepted);
}

test "unresolved edit cannot submit, discard needs a separate confirmation" {
    const t = std.testing;
    var storage: NameStorage = undefined;
    var model = try Profile.init(&storage, false, cli.sample);
    var s = try ui.testing.init(t.allocator, &model, 24, 6, .{});
    defer s.deinit();
    _ = s.step(0);
    s.paste("x" ** (@sizeOf(NameStorage) / 2 + 1));
    _ = s.step(0);
    try s.expectContains("Rejected");
    try t.expect(model.screen.bounds(.review_key) == null);
    s.feed("\x13");
    _ = s.step(0);
    try t.expect(model.decision == null);
    _ = s.press(.f1);
    _ = s.step(0);
    try s.expectContains("unavailable");
    _ = s.press(.escape);
    _ = s.step(0);
    s.feed("\x15");
    s.paste("ミナ?");
    _ = s.step(0);
    try s.expectContains("ミナ?");
    _ = s.press(.escape);
    _ = s.step(0);
    try s.expectContains("Discard changes?");
    try s.expectContains("Discard ");
    try t.expect(!s.finished());
    try s.clickId(&model.screen, .commit);
    try t.expect(s.finished() and !model.accepted);
}

test "Tab reaches help, resize cancels a held confirmation and hidden buttons are inert" {
    const t = std.testing;
    var bytes: NameStorage = undefined;
    var model = try Profile.init(&bytes, false, cli.sample);
    var s = try ui.testing.init(t.allocator, &model, 40, 10, .{});
    defer s.deinit();
    _ = s.step(0);
    for (0..3) |_| _ = s.press(.tab);
    try t.expect(model.screen.focused() == .help);
    _ = s.press(.enter);
    _ = s.step(0);
    try t.expect(model.help and model.screen.bounds(.review) == null);
    _ = s.press(.escape);
    _ = s.step(0);
    try t.expect(model.screen.focused() == .help);
    try s.clickId(&model.screen, .review_key);
    _ = s.step(0);
    const rect = model.screen.bounds(.commit).?;
    _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .left, .x = rect.x, .y = rect.y } });
    try s.resize(23, 5);
    _ = s.step(0);
    _ = s.press(.enter);
    try s.resize(40, 10);
    _ = s.step(0);
    _ = s.dispatch(.{ .mouse = .{ .kind = .release, .button = .left, .x = rect.x, .y = rect.y } });
    try t.expect(!s.finished() and !model.accepted);
}

test "Esc cannot silently accept a rejected edit or turn a pending Print into Discard" {
    const t = std.testing;
    var storage: NameStorage = undefined;
    var model = try Profile.init(&storage, false, cli.sample);
    var s = try ui.testing.init(t.allocator, &model, 24, 6, .{});
    defer s.deinit();
    _ = s.step(0);
    s.feed("?");
    _ = s.step(0);
    s.paste("x" ** (@sizeOf(NameStorage) / 2 + 1));
    _ = s.step(0);
    for (0..2) |_| {
        _ = s.press(.escape);
        _ = s.step(0);
    }
    try t.expect(model.name.submission() == null);
    s.feed("a");
    _ = s.step(0);
    _ = s.press(.enter);
    _ = s.step(0);
    _ = s.press(.right);
    _ = s.press(.right);
    _ = s.press(.escape);
    _ = s.press(.escape);
    _ = s.press(.enter);
    _ = s.step(0);
    try t.expect(model.decision == null and !s.finished());
}

test "display cells limit input, including decomposed accents and multi-scalar glyphs" {
    const t = std.testing;
    var storage: NameStorage = undefined;
    const long = "e\u{301}\u{301}" ** max_cells;
    try t.expect(long.len > 48 and ui.unicode.width(long) == max_cells);
    var m = try Profile.init(&storage, false, .{ .name = long, .daily_digest = false });
    try t.expectEqualStrings(long, m.name.submission().?);
    try t.expectEqual(.quit, m.escape());
    for ([_]Text{ long ++ "x", "名" ** 11, "  ", "無\n効", "A\x1b" }) |invalid| {
        try t.expectError(error.InvalidName, Profile.init(&storage, false, .{ .name = invalid, .daily_digest = false }));
    }
}

test "help captures the wheel only inside the guide and reaches every caption" {
    const t = std.testing;
    var storage: NameStorage = undefined;
    var m = try Profile.init(&storage, false, cli.sample);
    var s = try ui.testing.init(t.allocator, &m, 24, 6, .{ .mode = .mono });
    defer s.deinit();
    _ = s.step(0);
    _ = s.press(.f1);
    _ = s.step(0);
    try s.expectContains("1–3/5");
    const area = m.help_area;
    _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .wheel_down, .x = area.x, .y = area.y + area.h } });
    try t.expectEqual(0, m.help_options.first.item);
    _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .wheel_down, .x = area.x, .y = area.y } });
    _ = s.step(0);
    try t.expectEqual(1, m.help_options.first.item);
    _ = s.press(.page_down);
    _ = s.step(0);
    try s.expectContains("Ctrl+U");
    _ = s.press(.end);
    _ = s.step(0);
    try s.expectContains("checkbox");
    try s.expectContains("↑ 5/5");
    _ = s.press(.page_up);
    _ = s.step(0);
    try s.expectContains("Ctrl+U");
    _ = s.press(.home);
    _ = s.step(0);
    try s.expectContains("Ctrl+S");
    s.feed("\x13");
    _ = s.step(0);
    try t.expect(m.help and m.decision == null);
}

test "compact review keeps the escape destination in both languages" {
    const t = std.testing;
    for ([_]bool{ false, true }) |ja| {
        var bytes: NameStorage = undefined;
        var model = try Profile.init(&bytes, ja, cli.sample);
        var s = try ui.testing.init(t.allocator, &model, 24, 6, .{ .mode = .mono });
        defer s.deinit();
        for (24..45) |w| {
            try s.resize(w, if (w < 30) 6 else 8);
            _ = s.step(0);
            try s.expectContains(model.tr("Esc Cancel", "Esc 中止"));
            try s.expectContains(model.tr("Ctrl+S Review", "Ctrl+S 確認"));
            try s.clickId(&model.screen, .review_key);
            _ = s.step(0);
            try s.expectContains(model.tr("Esc Back", "Esc 戻る"));
            try s.expectContains(model.tr("Enter Select", "Enter 選択"));
            try s.clickId(&model.screen, .cancel);
            try t.expect(model.decision == null and !s.finished());
        }
    }
}

test "hover the review caption without taking the name field's keyboard focus" {
    const t = std.testing;
    var bytes: NameStorage = undefined;
    var model = try Profile.init(&bytes, true, cli.sample);
    var s = try ui.testing.init(t.allocator, &model, 24, 6, .{ .mode = .mono });
    defer s.deinit();
    _ = s.step(0);
    try s.expectContains("全角10・半角20字");
    const button = model.screen.bounds(.review).?;
    const x = button.x + button.w / 2;
    const y = button.y;
    _ = s.dispatch(.{ .mouse = .{ .x = x, .y = y, .kind = .move, .button = .none } });
    _ = s.step(0);
    try t.expect(model.screen.focused() == .name);
    try t.expect(s.renderer.canvas().get(x, y).style.attrs.underline);
    try t.expect(!s.renderer.canvas().get(button.x, y).style.attrs.underline);
    _ = s.press(.f12);
    _ = s.step(0);
    try t.expect(!s.renderer.canvas().get(x, y).style.attrs.underline);
    try t.expect(model.decision == null and !model.accepted);
}

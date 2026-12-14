//! Tidal Editor. Optional path. Ctrl+S writes only on request.
//! Run "zig build editor -- notes.txt" or open the scratch buffer without args.
const std = @import("std");
const ui = @import("tidal");
const win = @import("builtin").os.tag == .windows;
const w = ui.widgets;
const Bytes = []const u8;
const action = ui.app.Action;
const max_bytes = 2 * 1024 * 1024;
const cap = 4096;
const utf8_bom = "\xef\xbb\xbf";

const sample =
    \\// Tidal Kit  ·  Editable example
    \\// Press Ctrl+A to select this page, then type to replace it.
    \\
    \\const std = @import("std");
    \\const ui = @import("tidal");
    \\
    \\const Wave = struct {
    \\    pub fn event(_: *Wave, ev: ui.input.Event) ui.app.Action {
    \\        if (ev == .key and ev.key.code == .escape) return .quit;
    \\        return .ignore;
    \\    }
    \\
    \\    pub fn draw(_: *Wave, c: ui.Canvas, frame: ui.app.Frame) void {
    \\        const content = ui.widgets.panel(c, "Ocean", .{});
    \\        const t: f32 = @floatCast(frame.seconds / 3.0);
    \\        const tide = ui.graphics.pulse(t);
    \\
    \\        ui.widgets.progress(content, tide, .{ .accent = 0x69e1e5 });
    \\    }
    \\};
    \\
    \\pub fn main() !void {
    \\    var wave = Wave{};
    \\    try ui.run(std.heap.page_allocator, &wave, .{ .fps = 30 });
    \\}
    \\
;

fn checkPath(path: Bytes) !void {
    if (path.len == 0 or path.len > cap) return error.InvalidPath;
    if (!std.unicode.utf8ValidateSlice(path)) return error.InvalidUtf8;
    for (path) |ch| if (ch < 32 or ch == 127) return error.InvalidPath;
}
fn regular(dir: std.fs.Dir, path: Bytes) !std.fs.File.Stat {
    const stat = if (win) blk: {
        // Inspect the entry itself. A readLink probe on ordinary files
        // requires a reparse-point control code some filesystems lack.
        const windows = std.os.windows;
        const wide = try windows.sliceToPrefixedFileW(dir.fd, path);
        const file = std.fs.File{ .handle = try windows.OpenFile(wide.span(), .{
            .dir = dir.fd,
            .access_mask = windows.FILE_READ_ATTRIBUTES | windows.SYNCHRONIZE,
            .creation = windows.FILE_OPEN,
            .filter = .any,
            .follow_symlinks = false,
        }) };
        defer file.close();
        const meta = try file.metadata();
        if (meta.inner.attributes & windows.FILE_ATTRIBUTE_REPARSE_POINT != 0) return error.LinkNotSupported;
        break :blk try file.stat();
    } else blk: {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        if (dir.readLink(path, &buf)) |_| return error.LinkNotSupported else |err| switch (err) {
            error.NotLink => {},
            else => return err,
        }
        break :blk try dir.statFile(path);
    };
    if (stat.kind != .file) return error.RegularFileRequired;
    if (stat.size > max_bytes) return error.DocumentTooLarge;
    return stat;
}
fn read(a: std.mem.Allocator, dir: std.fs.Dir, path: Bytes) ![]u8 {
    _ = try regular(dir, path);
    const file = try dir.openFile(path, .{});
    defer file.close();
    return file.readToEndAlloc(a, max_bytes);
}

const Document = struct {
    allocator: std.mem.Allocator,
    path_buf: [cap]u8 = undefined,
    path_len: usize = 0,
    snapshot: ?Bytes = null,
    bom: bool = false,
    model: ui.editor.Editor,

    fn path(d: *const Document) Bytes {
        return d.path_buf[0..d.path_len];
    }
    fn label(d: *const Document) Bytes {
        return if (d.path_len == 0) "scratch.zig" else std.fs.path.basename(d.path());
    }
    fn open(a: std.mem.Allocator, dir: std.fs.Dir, name: ?Bytes) !Document {
        var initial: ?Bytes = null;
        errdefer if (initial) |s| a.free(s);
        if (name) |p| {
            try checkPath(p);
            initial = read(a, dir, p) catch |err| switch (err) {
                error.FileNotFound => null,
                else => return err,
            };
        }
        const source = initial orelse if (name == null) sample else "";
        const bom = std.mem.startsWith(u8, source, utf8_bom);
        const skip: usize = if (bom) utf8_bom.len else 0;
        var d = Document{ .allocator = a, .snapshot = initial, .bom = bom, .model = try ui.editor.Editor.init(a, source[skip..], .{ .max_bytes = max_bytes - skip }) };
        if (name) |p| {
            @memcpy(d.path_buf[0..p.len], p);
            d.path_len = p.len;
        }
        return d;
    }
    fn deinit(d: *Document) void {
        d.model.deinit();
        if (d.snapshot) |s| d.allocator.free(s);
        d.* = undefined;
    }
    fn matches(d: *Document, dir: std.fs.Dir) !std.fs.File.Stat {
        const stat = try regular(dir, d.path());
        const bytes = d.snapshot.?;
        if (stat.size != bytes.len) return error.ChangedOnDisk;
        const file = try dir.openFile(d.path(), .{ .mode = .read_write });
        defer file.close();
        var offset: usize = 0;
        var buf: [8192]u8 = undefined;
        while (true) {
            const n = try file.read(&buf);
            if (n == 0) break;
            if (n > bytes.len - offset or !std.mem.eql(u8, buf[0..n], bytes[offset..][0..n])) return error.ChangedOnDisk;
            offset += n;
        }
        if (offset != bytes.len) return error.ChangedOnDisk;
        return stat;
    }
    // A new name is always exclusive. Existing documents require the exact
    // original bytes, then use a same-directory replacement with a final check.
    fn save(d: *Document, dir: std.fs.Dir, new_path: ?Bytes) !void {
        const target = new_path orelse d.path();
        try checkPath(target);
        const bytes = if (d.bom) try std.mem.concat(d.allocator, u8, &.{ utf8_bom, d.model.text() }) else try d.allocator.dupe(u8, d.model.text());
        errdefer d.allocator.free(bytes);
        if (new_path != null or d.snapshot == null) {
            const file = try dir.createFile(target, .{ .exclusive = true, .mode = if (win) std.fs.File.default_mode else 0o600 });
            defer file.close();
            try file.writeAll(bytes);
            try file.sync();
        } else {
            const original = try d.matches(dir);
            var tmp = try dir.atomicFile(target, .{ .mode = if (win) std.fs.File.default_mode else 0o600 });
            defer tmp.deinit();
            try tmp.file.writeAll(bytes);
            if (!win) try tmp.file.chmod(original.mode & 0o777);
            try tmp.file.sync();
            const rechecked = try d.matches(dir);
            if (rechecked.inode != original.inode or rechecked.mode != original.mode) return error.ChangedOnDisk;
            try tmp.finish();
        }
        if (new_path != null) {
            @memcpy(d.path_buf[0..target.len], target);
            d.path_len = target.len;
        }
        if (d.snapshot) |s| d.allocator.free(s);
        d.snapshot = bytes;
        d.model.markSaved();
    }
};

const Mode = enum { editor, find, save_as, go_to, confirm, help };
const accent = 0x6ae4d0;
const coral = 0xffaf87;
const ink = 0xe7efff;
const muted = 0xa0adc7;
const violet = 0xb9a4ff;
const bg = 0x0b0e18;
const bar = 0x141c2d;
fn style(fg: u32, back: u32) ui.Style {
    return .{ .bg = back, .fg = fg };
}
fn slot(c: ui.Canvas, x: usize, y: usize, width: usize) ui.Canvas {
    return c.view(.{ .x = x, .y = y, .w = width, .h = 1 });
}
fn fixCR(s: []u8) Bytes {
    for (s, 0..) |ch, i| if (ch == '\r' and (i + 1 == s.len or s[i + 1] != '\n')) {
        s[i] = '\n';
    };
    return s;
}
const App = struct {
    doc: *Document,
    paste: ui.interaction.Paste,
    query: ui.Field,
    mode: Mode = .editor,
    notice: Bytes = "",
    warn: bool = false,
    small: bool = false,
    discard_visible: bool = false,
    search: [cap]u8 = undefined,
    search_len: usize = 0,
    ignore_case: bool = false,
    prompt_ignore_case: bool = false,

    fn show(a: *App, msg: Bytes) void {
        a.notice = msg;
        a.warn = false;
    }
    fn fail(a: *App, msg: Bytes) void {
        a.notice = msg;
        a.warn = true;
    }
    fn edit(a: *App) void {
        a.mode = .editor;
        a.show("");
    }
    fn prompting(a: *App) bool {
        return switch (a.mode) {
            .find, .save_as, .go_to => true,
            else => false,
        };
    }
    fn prompt(a: *App, mode: Mode) void {
        a.mode = mode;
        a.discard_visible = false;
        a.prompt_ignore_case = a.ignore_case;
        _ = a.query.set("");
        a.show("");
    }
    fn nextMatch(a: *App, backward: bool) void {
        if (a.search_len == 0) {
            a.prompt(.find);
            return;
        }
        const needle = a.search[0..a.search_len];
        const doc = &a.doc.model;
        const found = if (a.ignore_case)
            doc.findWithOptions(needle, .{ .ignore_case = true, .backward = backward }) catch {
                a.fail("Invalid search");
                return;
            }
        else if (backward)
            doc.findPrevious(needle)
        else
            doc.find(needle);
        if (found) {
            a.edit();
            a.show("Match selected  /  F3 next   Shift+F3 previous");
        } else a.fail("No match");
    }
    fn save(a: *App, new_path: ?Bytes) void {
        if (new_path == null and a.doc.path_len == 0) {
            a.prompt(.save_as);
            return;
        }
        if (new_path == null and a.doc.snapshot != null and !a.doc.model.modified()) {
            a.show("No changes");
            return;
        }
        a.doc.save(std.fs.cwd(), new_path) catch |err| {
            a.fail(switch (err) {
                error.ChangedOnDisk => "Changed on disk. Use F2 to save a copy.",
                error.PathAlreadyExists => "File exists. Choose another name.",
                error.FileNotFound => "Path missing. Use F2 to save a copy.",
                else => @errorName(err),
            });
            return;
        };
        a.edit();
        a.show("Saved");
    }
    fn submit(a: *App) void {
        // A rejected suffix must never save under the previous name, even
        // when paste and Enter arrive before the next draw.
        if (a.paste.active) return a.fail("Finish pasting first");
        const s = a.query.submission() orelse return a.fail("Edit the value or Esc");
        if (s.len == 0) {
            a.fail("Type a value or press Esc");
            return;
        }
        switch (a.mode) {
            .find => {
                if (a.prompt_ignore_case and s.len > ui.search.Pattern.capacity) {
                    a.fail("Ignore case accepts up to 512 bytes");
                    return;
                }
                @memcpy(a.search[0..s.len], s);
                a.search_len = s.len;
                a.ignore_case = a.prompt_ignore_case;
                a.nextMatch(false);
            },
            .save_as => a.save(s),
            .go_to => {
                const n = std.fmt.parseUnsigned(usize, s, 10) catch {
                    a.fail("Enter a line number");
                    return;
                };
                if (n < 1 or n > a.doc.model.lineCount()) {
                    a.fail("Line outside document");
                    return;
                }
                a.doc.model.moveTo(.{ .row = n - 1, .column = 0 }, false);
                a.edit();
            },
            else => {},
        }
    }
    fn keyboard(a: *App, k: ui.input.Key) action {
        const model = &a.doc.model;
        if (a.mode == .confirm) {
            if (a.discard_visible and k.code == .char and (k.cp == 'd' or k.cp == 'D') and !k.mods.ctrl and !k.mods.alt) return .quit;
            if (k.code == .escape or k.isCtrl('c')) a.edit();
            if (k.isCtrl('s')) a.save(null);
            if (k.code == .f2) a.prompt(.save_as);
            return .redraw;
        }
        if (a.mode == .help) {
            a.edit();
            return .redraw;
        }
        if (k.isCtrl('q') or (a.mode == .editor and k.isCtrl('c') and model.selected().len == 0)) {
            if (!model.modified()) return .quit;
            a.prompt(.confirm);
            return .redraw;
        }
        if (a.mode != .editor) {
            if (a.mode == .find and k.code == .f4) {
                a.prompt_ignore_case = !a.prompt_ignore_case;
                if (a.query.submission() != null) a.show("");
            } else if (k.code == .escape or k.isCtrl('c')) a.edit() else if (k.code == .enter) a.submit() else {
                if (a.query.handle(.{ .key = k }) == .rejected) {
                    a.fail("Edit the value or Esc");
                } else if (a.query.submission() != null) a.show("");
            }
            return .redraw;
        }
        a.show("");
        if (k.isCtrl('s')) {
            a.save(null);
        } else if (k.isCtrl('f')) {
            a.prompt(.find);
        } else if (k.isCtrl('l')) {
            a.prompt(.go_to);
        } else if (k.code == .f1) {
            a.prompt(.help);
        } else if (k.code == .f2) {
            a.prompt(.save_as);
        } else if (k.code == .f3) {
            a.nextMatch(k.mods.shift);
        } else if (k.code == .f5 and !k.mods.alt and !k.mods.ctrl and !k.mods.shift) {
            const mode: ?ui.editor.Wrap = if (model.wrap()) |current|
                if (current == .word) .glyph else null
            else
                .word;
            model.setWrap(mode) catch {
                a.fail("No memory for line wrap");
                return .redraw;
            };
            a.show(if (mode) |m| if (m == .word) "Wrap at words" else "Wrap at graphemes" else "Horizontal scroll");
        } else {
            const result = model.key(k) catch |err| {
                a.fail(@errorName(err));
                return .redraw;
            };
            switch (result) {
                .copied => a.show("Copied  /  Ctrl+V to paste"),
                .cut => a.show("Cut  /  Ctrl+V to paste"),
                .no_selection => a.show("Select with Shift + arrows"),
                .empty_clipboard => a.show("Internal clipboard is empty"),
                .no_undo => a.show("No earlier edit"),
                .no_redo => a.show("No later edit"),
                else => {},
            }
        }
        return .redraw;
    }
    /// Never commit a partial paste or discard an unsaved edit on recovery.
    pub fn pasteRecovery(a: *App, discarding: bool) void {
        if (a.prompting()) _ = a.query.reject();
        a.paste = .{ .storage = a.paste.storage };
        a.show(if (discarding) "Paste cancelled  /  Wait 0.5s, Ctrl+C to resume" else "Input resumed");
    }

    pub fn event(a: *App, ev: ui.input.Event) action {
        if (ev == .paste_begin or (ev == .focus and !ev.focus)) a.doc.model.cancelDrag();
        if (a.small and ev == .paste_begin) {
            _ = a.paste.feed(ev);
            a.paste.displaced = true;
            return .ignore;
        }
        if (a.small and ev == .key) {
            const k = ev.key;
            if (k.isCtrl('q') or k.isCtrl('c') or k.code == .escape or (a.mode == .confirm and k.code == .char and (k.cp == 'd' or k.cp == 'D'))) return a.keyboard(k);
            return .ignore;
        }
        if (a.small and ev == .mouse) return .ignore;
        switch (a.paste.feed(ev)) {
            .pending => return .ignore,
            .rejected => {
                if (a.prompting()) _ = a.query.reject();
                a.fail(if (a.paste.displaced) "Paste cancelled  /  focus changed" else "Paste rejected  /  64 KiB limit");
                return .redraw;
            },
            .complete => |s| {
                if (a.small or s.len == 0) return .ignore;
                a.show("");
                switch (a.mode) {
                    .editor => a.doc.model.insert(fixCR(a.paste.storage[0..s.len])) catch |err| a.fail(@errorName(err)),
                    .save_as, .find, .go_to => if (a.query.insert(s) == .rejected) {
                        a.fail("Paste one short line");
                    },
                    else => {},
                }
                return .redraw;
            },
            .other => {},
        }
        return switch (ev) {
            .key => |k| a.keyboard(k),
            .mouse => |m| if (a.mode == .editor and a.doc.model.mouse(m)) .redraw else .ignore,
            else => .ignore,
        };
    }
    fn overlay(a: *App, c: ui.Canvas) void {
        const help = a.mode == .help;
        const box = ui.layout.center(c, if (help) 56 else 52, if (help) 17 else 7);
        const v = w.panel(box, if (help) "Shortcuts" else "Unsaved changes", .{ .edge = if (help) violet else coral, .bg = bar, .accent = if (help) violet else coral });
        if (v.h == 0 or v.w == 0) return;
        if (help) {
            const hints = [_][2]Bytes{
                .{ "Ctrl+S            Save", "^S  Save" },
                .{ "F2                Save as a new file", "F2  Save as" },
                .{ "Ctrl+F            Find, F4 toggles case", "^F  Find" },
                .{ "F5                Wrap by word, glyph or off", "F5  Cycle wrap" },
                .{ "F3 / Shift+F3     Next / previous match", "F3 / Shift+F3  Match" },
                .{ "Ctrl+L            Jump to line", "^L  Jump to line" },
                .{ "Shift + arrows    Select", "Shift + arrows  Select" },
                .{ "Ctrl + arrows     Move by word (left / right)", "Ctrl + arrows  Word" },
                .{ "Ctrl+A            Select all", "^A  Select all" },
                .{ "Ctrl+C X V        Copy, cut, paste (internal)", "^C X V  Copy, cut, paste" },
                .{ "Ctrl+Z Y          Undo, redo", "^Z Y  Undo, redo" },
                .{ "Mouse drag        Select text", "Drag  Select" },
                .{ "Wheel             Scroll", "Wheel  Scroll" },
                .{ "Ctrl+Q            Quit", "^Q  Quit" },
            };
            const compact = v.w < 49;
            const x: usize = if (compact) 1 else 2;
            for (hints[0..@min(v.h - 1, hints.len)], 0..) |hint, i|
                _ = v.text(x, i, hint[@intFromBool(compact)], style(ink, bar));
            _ = v.text(x, v.h - 1, "Press any key to return", style(violet, bar));
        } else {
            _ = v.text(1, 0, "Keep your changes?", style(ink, bar));
            _ = v.text(1, 1, if (v.w >= 35) "Ctrl+S  save    Esc  keep editing" else "^S save  Esc keep editing", style(accent, bar));
            const discard = "D  discard and exit";
            a.discard_visible = v.text(1, 2, discard, style(coral, bar)) == discard.len;
            if (a.warn) _ = v.text(1, 4, a.notice, style(coral, bar));
        }
    }
    fn header(a: *App, c: ui.Canvas) void {
        const h = slot(c, 0, 0, c.w);
        h.clear(style(ink, bar));
        const compact = c.w < 54;
        const name = if (compact) "///" else "///  TIDAL EDITOR";
        _ = h.text(1, 0, name, .{ .fg = accent, .bg = bar, .attrs = .{ .bold = true } });
        const x = name.len + 3;
        _ = h.text(x, 0, if (a.doc.model.modified()) "●" else "·", style(if (a.doc.model.modified()) coral else muted, bar));
        const reserve: usize = if (compact) 1 else 16;
        w.label(slot(h, x + 2, 0, c.w -| (x + 2 + reserve)), a.doc.label(), .left, style(ink, bar));
        if (!compact) {
            const lang = ui.richtext.language(a.doc.label());
            w.label(slot(h, c.w - 14, 0, 12), @tagName(lang), .right, style(violet, bar));
        }
    }
    pub fn draw(a: *App, c: ui.Canvas, frame: ui.app.Frame) void {
        c.clear(style(ink, bg));
        a.discard_visible = false;
        a.small = c.w < 28 or c.h < 7;
        if (a.small) {
            a.doc.model.cancelDrag();
            if (a.paste.active) a.paste.displaced = true;
            const save_hint = "Esc cancel  /  Resize to save";
            const keys: []const Bytes = switch (a.mode) {
                .confirm => &.{ save_hint, "Esc cancel", "Esc" },
                .help => &.{ "Esc then Ctrl+Q to exit", "Esc then ^Q quit", "Esc back", "Esc" },
                else => &.{ "Ctrl+Q  exit", "Ctrl+Q", "^Q" },
            };
            @import("size_notice.zig").draw(c, style(accent, bg), &.{ "Editor  /  28 x 7 minimum", "28 x 7 minimum", "28 x 7 min", "28 x 7", "28x7" }, style(muted, bg), keys);
            if (a.mode == .confirm) {
                const discard = "D discard";
                if (c.w >= discard.len)
                    a.discard_visible = c.text(0, 2, discard, style(coral, bg)) == discard.len;
                if (c.w < save_hint.len and c.w >= "Resize to save".len)
                    _ = c.text(0, 3, "Resize to save", style(muted, bg));
            }
            return;
        }
        a.header(c);
        const prompt_active = a.prompting();
        const model = &a.doc.model;
        const inset: usize = if (c.h >= 20) 1 else 0;
        const content = c.view(.{ .x = 1, .y = 1 + inset, .w = c.w - 2, .h = c.h - 3 - inset * 2 - @as(usize, @intFromBool(prompt_active)) });
        model.draw(content, .{ .focused = frame.focused and a.mode == .editor, .language = ui.richtext.language(a.doc.label()), .theme = .{ .syntax = .{ .accent = accent } } });
        if (prompt_active) {
            const title: Bytes = switch (a.mode) {
                .find => if (a.prompt_ignore_case) "Any case" else "Find",
                .go_to => "Line",
                else => "Save as",
            };
            const field_bg = 0x222941;
            c.fill(.{ .y = c.h - 3, .w = c.w, .h = 1 }, ' ', style(ink, field_bg));
            _ = c.text(1, c.h - 3, title, style(accent, field_bg));
            a.query.draw(slot(c, 10, c.h - 3, c.w - 11), "", true, .{ .accent = accent, .selected = field_bg });
        }
        const status = slot(c, 0, c.h - 2, c.w);
        status.clear(style(ink, bar));
        const pos = model.cursor();
        if (a.notice.len > 0) {
            w.label(slot(status, 1, 0, c.w - 2), a.notice, .left, style(if (a.warn) coral else accent, bar));
        } else {
            _ = status.print(1, 0, "Ln {d}   Col {d}", .{ pos.row + 1, pos.column + 1 }, style(accent, bar));
            if (c.w >= 59) {
                const picked = model.selected().len;
                if (picked > 0) _ = status.print(25, 0, "{d} B selected", .{picked}, style(violet, bar)) else _ = status.print(25, 0, "{d} lines", .{model.lineCount()}, style(muted, bar));
                if (c.w >= 74) if (model.wrap()) |m| {
                    _ = status.print(c.w - 30, 0, "Wrap {s}", .{@tagName(m)}, style(accent, bar));
                };
                _ = status.print(c.w - 15, 0, "UTF-8   {s}", .{if (model.newline().len == 2) @as(Bytes, "CRLF") else "LF"}, style(muted, bar));
            }
        }
        const hints: Bytes = if (prompt_active and a.query.submission() == null)
            "Edit to retry   Esc cancel"
        else if (a.mode == .find)
            if (c.w < 46) "Enter find   F4 case   Esc" else if (a.prompt_ignore_case) "Enter find   F4 match case   Esc cancel" else "Enter find   F4 ignore case   Esc cancel"
        else if (prompt_active) "Enter accept   Esc cancel" else if (c.w >= 78) "^S Save    ^F Find    ^L Line    ^Z Undo    F5 Wrap    F1 Help    ^Q Quit" else if (c.w >= 45) "^S Save    ^F Find    F1 Help    ^Q Quit" else "^S Save  F1 Help  ^Q Quit";
        w.label(slot(c, 1, c.h - 1, c.w - 2), hints, .left, style(muted, bg));
        if (a.mode == .help or a.mode == .confirm) a.overlay(c);
    }
};

const usage =
    \\Usage: editor [--] [path]
    \\
    \\Open a UTF-8 text file or start a new draft. Use -- before a path
    \\that looks like an option, for example editor -- --help.
    \\Ctrl+S save   F2 save as   Ctrl+F find   F5 wrap   F1 help   Ctrl+Q quit
    \\
;

pub fn main() !u8 {
    const alloc = std.heap.smp_allocator;
    const args = try std.process.argsAlloc(alloc);
    defer std.process.argsFree(alloc, args);
    if (args.len == 2 and (std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h"))) {
        try std.io.getStdOut().writeAll(usage);
        return 0;
    }
    const escaped = args.len > 1 and std.mem.eql(u8, args[1], "--");
    const paths = if (escaped) args[2..] else args[1..];
    if (paths.len > 1 or (!escaped and paths.len == 1 and std.mem.startsWith(u8, paths[0], "-"))) {
        try std.io.getStdErr().writeAll(usage);
        return 2;
    }
    var doc = try Document.open(alloc, std.fs.cwd(), if (paths.len == 1) paths[0] else null);
    defer doc.deinit();
    var query: [cap * 2]u8 = undefined;
    var paste: [64 * 1024]u8 = undefined;
    var app = App{ .doc = &doc, .query = ui.Field.init(&query), .paste = .{ .storage = &paste } };
    try ui.run(alloc, &app, .{
        .focused_input = true,
        .quit_on_ctrl_c = false,
        .terminal = .{ .standalone = true, .mouse = true, .focus = true },
    });
    return 0;
}

test "new paths are exclusive and a conflicting edit remains unsaved" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var d = try Document.open(std.testing.allocator, tmp.dir, "draft.zig");
    defer d.deinit();
    try d.model.insert("abc");
    try tmp.dir.writeFile(.{ .sub_path = "draft.zig", .data = "xyz" });
    try std.testing.expectError(error.PathAlreadyExists, d.save(tmp.dir, null));
    try std.testing.expect(d.model.modified());
    try d.save(tmp.dir, "copy.zig");
    try std.testing.expect(!d.model.modified());
    try d.model.insert("d");
    try tmp.dir.writeFile(.{ .sub_path = "copy.zig", .data = "xyz" });
    try std.testing.expectError(error.ChangedOnDisk, d.save(tmp.dir, null));
    try std.testing.expect(d.model.modified());
    const disk = try read(std.testing.allocator, tmp.dir, "copy.zig");
    defer std.testing.allocator.free(disk);
    try std.testing.expectEqualStrings("xyz", disk);
    try std.testing.expectEqualStrings("abcd", d.model.text());
}

test "save preserves original UTF-8 BOM and CRLF and resets save point" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "draft.txt", .data = utf8_bom ++ "ab\r\n猫" });
    var d = try Document.open(std.testing.allocator, tmp.dir, "draft.txt");
    defer d.deinit();
    try std.testing.expectEqualStrings("ab\r\n猫", d.model.text());
    _ = try d.model.key(.{ .code = .enter });
    try d.save(tmp.dir, null);
    try std.testing.expect(!d.model.modified());
    const disk = try read(std.testing.allocator, tmp.dir, "draft.txt");
    defer std.testing.allocator.free(disk);
    try std.testing.expectEqualStrings(utf8_bom ++ "\r\nab\r\n猫", disk);
    try std.testing.expect(d.model.undo() and d.model.modified());
}

test "the compact editor shows how to return from help, quit and keep unsaved changes" {
    const t = std.testing;
    var d = try Document.open(t.allocator, std.fs.cwd(), null);
    defer d.deinit();
    try d.model.insert("a");
    var query: [cap * 2]u8 = undefined;
    var app = App{ .doc = &d, .query = ui.Field.init(&query), .paste = .{ .storage = &.{} }, .mode = .help };
    var screen = try ui.testing.init(t.allocator, &app, 16, 4, .{ .focused_input = true });
    defer screen.deinit();
    _ = screen.step(0);
    try screen.expectContains("Esc then ^Q quit");
    _ = screen.press(.escape);
    _ = screen.step(0);
    try screen.expectContains("28 x 7 minimum");
    try screen.expectContains("Ctrl+Q  exit");
    screen.feed("\x11");
    _ = screen.step(0);
    try screen.expectContains("Esc cancel");
    try screen.expectContains("D discard");
    try screen.expectContains("Resize to save");
    screen.feed("\x1b[Od\x1b[I");
    try t.expect(!screen.finished() and app.mode == .confirm);
    _ = screen.press(.escape);
    try screen.resize(26, 6);
    _ = screen.step(0);
    try screen.expectContains("Editor  /  28 x 7 minimum");
    try t.expect(!screen.finished() and d.model.modified());
}

test "repeated quit never discards changes, even in tiny windows" {
    var d = try Document.open(std.testing.allocator, std.fs.cwd(), null);
    defer d.deinit();
    var query: [cap * 2]u8 = undefined;
    var paste: [16]u8 = undefined;
    var app = App{ .doc = &d, .query = ui.Field.init(&query), .paste = .{ .storage = &paste } };
    var grid = try ui.Grid.init(std.testing.allocator, 80, 24);
    defer grid.deinit();
    const q: ui.input.Event = .{ .key = .{ .code = .char, .cp = 'q', .mods = .{ .ctrl = true } } };
    const discard: ui.input.Event = .{ .key = .{ .code = .char, .cp = 'D' } };
    try d.model.insert("a");
    for (0..81) |i| {
        app.draw(grid.canvas().view(.{ .w = i, .h = i % 25 }), .{ .seconds = 0, .focused = true, .last = .{} });
        try std.testing.expect(app.event(q) == .redraw and app.mode == .confirm);
        try std.testing.expect(app.event(q) == .redraw and app.mode == .confirm);
        // A batched Ctrl+Q D must wait for the prompt to paint, even
        // when a previous confirmation was visible at a different size.
        try std.testing.expect(app.event(discard) != .quit);
        app.draw(grid.canvas().view(.{ .w = i, .h = i % 25 }), .{ .seconds = 0, .focused = true, .last = .{} });
        try std.testing.expect((app.event(discard) == .quit) == (i >= "D discard".len and i % 25 >= 3));
        try std.testing.expect(app.event(.{ .key = .{ .code = .escape } }) == .redraw and app.mode == .editor);
    }
}
test "paste is inert, atomic on overflow, and controls are rejected" {
    var d = try Document.open(std.testing.allocator, std.fs.cwd(), null);
    defer d.deinit();
    var query: [cap * 2]u8 = undefined;
    var paste: [8]u8 = undefined;
    var app = App{ .doc = &d, .query = ui.Field.init(&query), .paste = .{ .storage = &paste } };
    d.model.selectAll();
    for ([_]Bytes{ "abc\x11", "abcdefghi", "\x1b\x13" }) |in| {
        _ = app.event(.paste_begin);
        for (in) |b| _ = app.event(.{ .paste_byte = b });
        try std.testing.expect(app.event(.paste_end) == .redraw);
        try std.testing.expect(app.warn and app.mode == .editor);
        try std.testing.expectEqualStrings(sample, d.model.selected());
    }
    _ = app.event(.paste_begin);
    for ("猫\r犬") |b| _ = app.event(.{ .paste_byte = b });
    _ = app.event(.paste_end);
    try std.testing.expectEqualStrings("猫\n犬", d.model.text());
    try std.testing.expect(d.model.undo());
    try std.testing.expectEqualStrings(sample, d.model.text());
}

test "case folding is explicit and Shift+F3 finds the previous match" {
    const t = std.testing;
    var d = try Document.open(t.allocator, std.fs.cwd(), null);
    defer d.deinit();
    try d.model.reload("ks\n海Kſ\nKS");
    var query: [cap * 2]u8 = undefined;
    var paste: [16]u8 = undefined;
    var app = App{ .doc = &d, .query = ui.Field.init(&query), .paste = .{ .storage = &paste } };
    app.prompt(.find);
    try t.expect(app.query.insert("ks") == .edited);
    _ = app.keyboard(.{ .code = .f4 });
    _ = app.keyboard(.{ .code = .enter });
    try t.expectEqualStrings("ks", d.model.selected());
    _ = app.keyboard(.{ .code = .f3 });
    try t.expectEqualStrings("Kſ", d.model.selected());
    _ = app.keyboard(.{ .code = .f3, .mods = .{ .shift = true } });
    try t.expectEqualStrings("ks", d.model.selected());
    try t.expectEqual(0, d.model.cursor().column);
    app.prompt(.find);
    _ = app.keyboard(.{ .code = .f4 });
    _ = app.keyboard(.{ .code = .escape });
    _ = app.keyboard(.{ .code = .f3, .mods = .{ .shift = true } });
    try t.expectEqualStrings("KS", d.model.selected());
    try t.expect(!d.model.modified());
}

test "a draft hidden during a paste cannot receive it after growing" {
    const t = std.testing;
    var d = try Document.open(t.allocator, std.fs.cwd(), null);
    defer d.deinit();
    var query: [cap * 2]u8 = undefined;
    var paste: [16]u8 = undefined;
    var app = App{ .doc = &d, .query = ui.Field.init(&query), .paste = .{ .storage = &paste } };
    var s = try ui.testing.init(t.allocator, &app, 60, 14, .{});
    defer s.deinit();
    _ = s.step(0);
    for ([_]bool{ true, false }) |start_visible| {
        if (start_visible) _ = s.dispatch(.paste_begin);
        try s.resize(16, 4);
        _ = s.step(0);
        if (!start_visible) _ = s.dispatch(.paste_begin);
        _ = s.dispatch(.{ .paste_byte = 'X' });
        try s.resize(60, 14);
        _ = s.step(0);
        _ = s.dispatch(.paste_end);
        try t.expect(!d.model.modified());
    }
    s.paste("Y");
    try t.expect(d.model.modified());
}

test "a rejected prompt edit blocks Enter through navigation until corrected or cancelled" {
    const t = std.testing;
    var d = try Document.open(t.allocator, std.fs.cwd(), null);
    defer d.deinit();
    var query: [4]u8 = undefined; // two editable bytes
    var paste: [3]u8 = undefined;
    var app = App{ .doc = &d, .query = ui.Field.init(&query), .paste = .{ .storage = &paste } };
    const enter = ui.input.Key{ .code = .enter };
    app.prompt(.go_to);
    _ = app.keyboard(.{ .code = .char, .cp = '1' });
    for ([_]Bytes{ "\n", "1234", "00" }) |bad| {
        _ = app.event(.paste_begin);
        for (bad) |b| _ = app.event(.{ .paste_byte = b });
        _ = app.event(.paste_end);
        _ = app.keyboard(.{ .code = .left });
        _ = app.keyboard(enter);
        try t.expect(app.warn and app.mode == .go_to);
        try t.expectEqualStrings("1", app.query.value());
        _ = app.keyboard(.{ .code = .char, .cp = '0' });
        _ = app.keyboard(.{ .code = .backspace });
        try t.expect(app.query.submission() != null);
    }
    _ = app.keyboard(.{ .code = .char, .cp = '0' });
    _ = app.keyboard(.{ .code = .char, .cp = '9' });
    _ = app.keyboard(enter);
    try t.expect(app.warn and app.mode == .go_to);
    _ = app.keyboard(.{ .code = .escape });
    app.prompt(.go_to);
    _ = app.keyboard(.{ .code = .char, .cp = '2' });
    app.pasteRecovery(true);
    app.pasteRecovery(false);
    _ = app.keyboard(enter);
    try t.expect(app.mode == .go_to);
    _ = app.keyboard(.{ .code = .backspace });
    _ = app.keyboard(.{ .code = .char, .cp = '2' });
    _ = app.keyboard(enter);
    try t.expect(app.mode == .editor and d.model.cursor().row == 1);
}

test "an interrupted prompt paste rejects the old value and accepts a fresh edit" {
    const t = std.testing;
    var d = try Document.open(t.allocator, std.fs.cwd(), null);
    defer d.deinit();
    var query: [cap * 2]u8 = undefined;
    var paste: [16]u8 = undefined;
    var app = App{ .doc = &d, .query = ui.Field.init(&query), .paste = .{ .storage = &paste } };
    var s = try ui.testing.init(t.allocator, &app, 60, 14, .{ .focused_input = true, .quit_on_ctrl_c = false });
    defer s.deinit();
    _ = s.step(0);
    s.feed("\x0c1");
    _ = s.dispatch(.paste_begin);
    _ = s.dispatch(.{ .paste_byte = '0' });
    _ = s.dispatch(.{ .focus = false });
    _ = s.dispatch(.paste_end);
    _ = s.dispatch(.{ .focus = true });
    _ = s.press(.enter);
    try t.expect(app.mode == .go_to and app.warn and !app.paste.active);
    try t.expectEqualStrings("1", app.query.value());
    s.feed("\x152\r");
    try t.expect(app.mode == .editor and d.model.cursor().row == 1);
}

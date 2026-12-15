"""Compare shortcut captions in eight clients and exact dispatch in six scoped APIs."""
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import KeyEvent, Shortcut, Shortcuts


# C and C++ expose caption formatting and validation only. The other clients
# also exercise a scope with a keyboard-only save, a disabled F12 and a reminder.
CAPTIONS = ["Ctrl+s", "Ctrl+Alt+Shift+Backspace", "Alt+海", "Y", "Space", "↑", "F12", "👩‍💻 保存"]


def python_client(library):
    ctrl_s = KeyEvent("char", "s", ctrl=True)
    save = Shortcut("save", ctrl_s, pointer=False)
    scope = Shortcuts([
        save,
        Shortcut("erase", KeyEvent("backspace", ctrl=True, alt=True, shift=True)),
        Shortcut("sea", KeyEvent("char", "海", alt=True)),
        Shortcut("yes", KeyEvent("char", "Y")),
        Shortcut("space", KeyEvent("char", " ")),
        Shortcut("up", KeyEvent("up")),
        Shortcut("help", KeyEvent("f12"), disabled=True),
        Shortcut(caption="👩‍💻 保存"),
    ], library=library)
    for i, hint in enumerate(scope.hints):
        if hint.key != CAPTIONS[i]:
            raise AssertionError((i, hint.key, CAPTIONS[i]))
        yield hint.key.encode()

    assert scope.match_unhandled(ctrl_s) == "save"
    assert scope.match_unhandled(KeyEvent("char", "海", alt=True)) == "sea"
    assert scope.match_unhandled(KeyEvent("char", "s")) is None
    assert scope.match_unhandled(KeyEvent("char", "S", ctrl=True)) is None
    assert scope.match_unhandled(KeyEvent("f12")) is None
    assert [scope.action_at(i) for i in (0, 5, 6, 7)] == [None, "up", None, None]
    enter = KeyEvent("enter")
    rebound = Shortcuts([Shortcut("save", enter, caption="Ctrl+s"), Shortcut(caption="Ctrl+s")],
                        library=library)
    assert rebound.match_unhandled(ctrl_s) is None and rebound.match_unhandled(enter) == "save"
    for entries in ([save, Shortcut("other", ctrl_s, disabled=True)],
                    [Shortcut(caption="  ")], [Shortcut(caption="a\nb")]):
        try:
            Shortcuts(entries, library=library)
        except ValueError:
            continue
        raise AssertionError(entries)


SOURCES = {
    "c": r"""
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <tidal.h>
static void emit(uint32_t code, uint32_t cp, uint32_t mods) {
    char buf[24] = {0};
    uint32_t n = tidal_key_caption(code, cp, mods, NULL, 0);
    assert(n && n <= sizeof(buf));
    assert(tidal_key_caption(code, cp, mods, buf, n-1) == n && buf[0] == 0);
    assert(tidal_key_caption(code, cp, mods, buf, n) == n && tidal_caption_valid(buf, n));
    fwrite(buf, 1, n, stdout);
    putchar(0);
}
int main(void) {
    emit(TIDAL_KEY_CHAR, 's', TIDAL_CTRL);
    emit(TIDAL_KEY_BACKSPACE, 0, TIDAL_CTRL | TIDAL_ALT | TIDAL_SHIFT);
    emit(TIDAL_KEY_CHAR, 0x6d77, TIDAL_ALT);
    emit(TIDAL_KEY_CHAR, 'Y', 0);
    emit(TIDAL_KEY_CHAR, ' ', 0);
    emit(TIDAL_KEY_UP, 0, 0);
    emit(TIDAL_KEY_F12, 0, 0);
    const char legend[] = "👩‍💻 保存";
    assert(tidal_caption_valid(legend, sizeof(legend)-1));
    fwrite(legend, 1, sizeof(legend), stdout);
    assert(!tidal_caption_valid("  ", 2) && !tidal_caption_valid("a\nb", 3));
    assert(!tidal_key_caption(TIDAL_KEY_UP, 'x', 0, NULL, 0));
    return 0;
}
""",
    "zig": r"""
const std = @import("std");
const ui = @import("tidal");
const expect = std.testing.expect;
const Keys = ui.hints.Bindings(enum { save, erase, sea, yes, space, up, help });
pub fn main() !void {
    const ctrl_s = ui.input.Key{ .code=.char, .cp='s', .mods=.{ .ctrl=true } };
    const entries = [_]Keys.Entry{
        .{ .id=.save, .key=ctrl_s, .pointer=false },
        .{ .id=.erase, .key=.{ .code=.backspace, .mods=.{ .ctrl=true, .alt=true, .shift=true } } },
        .{ .id=.sea, .key=.{ .code=.char, .cp='海', .mods=.{ .alt=true } } },
        .{ .id=.yes, .key=.{ .code=.char, .cp='Y' } },
        .{ .id=.space, .key=.{ .code=.char, .cp=' ' } },
        .{ .id=.up, .key=.{ .code=.up } },
        .{ .id=.help, .key=.{ .code=.f12 }, .disabled=true },
        .{ .caption="👩‍💻 保存" },
    };
    var buf: ui.hints.KeyBuffer = undefined;
    for (entries) |e| try std.io.getStdOut().writer().print("{s}\x00", .{(try e.action(&buf)).key});
    var grid = try ui.Grid.init(std.heap.page_allocator, 100, 1);
    defer grid.deinit();
    var scope = Keys{};
    _ = try scope.draw(1, grid.canvas(), &entries, .{});
    try expect(scope.matchUnhandled(.{ .key=ctrl_s }) == .save);
    try expect(scope.matchUnhandled(.{ .key=entries[2].key.? }) == .sea);
    try expect(scope.matchUnhandled(.{ .key=.{ .code=.char, .cp='s' } }) == null);
    try expect(scope.matchUnhandled(.{ .key=.{ .code=.char, .cp='S', .mods=.{ .ctrl=true } } }) == null);
    try expect(scope.matchUnhandled(.{ .key=.{ .code=.f12 } }) == null);
    try expect(scope.bar.bounds(.save) == null and scope.bar.bounds(.up) != null);
    _ = try scope.draw(1, grid.canvas(), &.{
        .{ .id=.save, .key=.{ .code=.enter }, .caption="Ctrl+s" }, .{ .caption="Ctrl+s" },
    }, .{});
    try expect(scope.matchUnhandled(.{ .key=ctrl_s }) == null);
    try expect(scope.matchUnhandled(.{ .key=.{ .code=.enter } }) == .save);
    try std.testing.expectError(error.DuplicateKey, scope.draw(1, grid.canvas(), &.{
        entries[0], .{ .id=.help, .key=ctrl_s, .disabled=true },
    }, .{}));
    try expect(!ui.hints.validCaption("  ") and !ui.hints.validCaption("a\nb"));
}
""",
    "go": r"""
package main
import "fmt"
import ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
type Entry = ui.Shortcut[string]
func main() {
    ctrlS := ui.Chord{Code:ui.Char, Rune:'s', Mods:ui.Ctrl}
    save := Entry{ID:"save", Key:ctrlS, KeyboardOnly:true}
    scope, err := ui.NewShortcuts([]Entry{
        save,
        {ID:"erase", Key:ui.Chord{Code:ui.Backspace, Mods:ui.Ctrl|ui.Alt|ui.Shift}},
        {ID:"sea", Key:ui.Chord{Code:ui.Char, Rune:'海', Mods:ui.Alt}},
        {ID:"yes", Key:ui.Chord{Code:ui.Char, Rune:'Y'}},
        {ID:"space", Key:ui.Chord{Code:ui.Char, Rune:' '}},
        {ID:"up", Key:ui.Chord{Code:ui.Up}},
        {ID:"help", Key:ui.Chord{Code:ui.F12}, Disabled:true},
        {Caption:"👩‍💻 保存", Reminder:true},
    })
    if err != nil { panic(err) }
    for _, hint := range scope.Hints() { fmt.Print(hint.Key, "\x00") }
    check := func(code ui.KeyCode, r rune, mods ui.Modifiers, want string) {
        id, ok := scope.MatchUnhandled(ui.Event{Kind:ui.Key, Code:code, Rune:r, Mods:mods})
        if id != want || ok != (want != "") { panic("wrong key action") }
    }
    check(ui.Char, 's', ui.Ctrl, "save")
    check(ui.Char, '海', ui.Alt, "sea")
    check(ui.Char, 's', 0, "")
    check(ui.Char, 'S', ui.Ctrl, "")
    check(ui.F12, 0, 0, "")
    for i, want := range map[int]string{0:"",5:"up",6:"",7:""} {
        if id, ok := scope.ActionAt(i); id != want || ok != (want != "") { panic("wrong pointer action") }
    }
    scope, err = ui.NewShortcuts([]Entry{
        {ID:"save", Key:ui.Chord{Code:ui.Enter}, Caption:"Ctrl+s"}, {Reminder:true, Caption:"Ctrl+s"},
    })
    if err != nil { panic(err) }
    check(ui.Char, 's', ui.Ctrl, "")
    check(ui.Enter, 0, 0, "save")
    for _, bad := range [][]Entry{
        {save, {ID:"other", Key:ctrlS, Disabled:true}}, {{Reminder:true, Caption:"  "}}, {{Reminder:true, Caption:"a\nb"}},
    } {
        if _, err := ui.NewShortcuts(bad); err == nil { panic("accepted invalid scope") }
    }
}
""",
    "rs": r"""
use tidal_kit::{Event, Key::*, Modifiers, Shortcut, Shortcuts};
fn main() {
    let plain = Modifiers::default();
    let ctrl = Modifiers { ctrl: true, ..plain };
    let alt = Modifiers { alt: true, ..plain };
    let all = Modifiers { ctrl: true, alt: true, shift: true };
    let save = Shortcut::new("save", Character('s'), "").modifiers(ctrl).keyboard_only();
    let scope = Shortcuts::new(&[
        save,
        Shortcut::new("erase", Backspace, "").modifiers(all),
        Shortcut::new("sea", Character('海'), "").modifiers(alt),
        Shortcut::new("yes", Character('Y'), ""),
        Shortcut::new("space", Character(' '), ""),
        Shortcut::new("up", Up, ""),
        Shortcut::new("help", Function(12), "").disabled(true),
        Shortcut::reminder("👩‍💻 保存", ""),
    ]).unwrap();
    for hint in scope.hints().iter() { print!("{}\0", hint.key); }
    let event = |key, mods| Event::Key { key, mods };
    let ctrl_s = event(Character('s'), ctrl);
    assert_eq!(scope.match_unhandled(ctrl_s), Some("save"));
    assert_eq!(scope.match_unhandled(event(Character('海'), alt)), Some("sea"));
    for e in [event(Character('s'), plain), event(Character('S'), ctrl), event(Function(12), plain)] {
        assert_eq!(scope.match_unhandled(e), None);
    }
    assert_eq!([0, 5, 6, 7].map(|i| scope.action_at(i)), [None, Some("up"), None, None]);
    let rebound = Shortcuts::new(&[
        Shortcut::new("save", Enter, "").caption("Ctrl+s"), Shortcut::reminder("Ctrl+s", ""),
    ]).unwrap();
    assert_eq!(rebound.match_unhandled(ctrl_s), None);
    assert_eq!(rebound.match_unhandled(event(Enter, plain)), Some("save"));
    let duplicate = Shortcut::new("other", Character('s'), "").modifiers(ctrl).disabled(true);
    assert!(Shortcuts::new(&[save, duplicate]).is_err());
    for text in ["  ", "a\nb"] {
        assert!(Shortcuts::new(&[Shortcut::<&str>::reminder(text, "")]).is_err());
    }
}
""",
    "mts": r"""
import { Tidal } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const ui = await Tidal.create(100, 1, wasm);
    const scope = ui.shortcuts([
        {id:"save", key:{code:"char", text:"s", ctrl:true}, pointer:false},
        {id:"erase", key:{code:"backspace", ctrl:true, alt:true, shift:true}},
        {id:"sea", key:{code:"char", text:"海", alt:true}},
        {id:"yes", key:{code:"char", text:"Y"}},
        {id:"space", key:{code:"char", text:" "}},
        {id:"up", key:{code:"up"}},
        {id:"help", key:{code:"f12"}, disabled:true},
        {caption:"👩‍💻 保存"},
    ]);
    const plain = {ctrl:false, alt:false, shift:false, text:""};
    if (scope.matchUnhandled({...plain,type:"key",code:"char",text:"s",ctrl:true}) !== "save" ||
        scope.matchUnhandled({...plain,type:"key",code:"char",text:"海",alt:true}) !== "sea" ||
        scope.matchUnhandled({...plain,type:"key",code:"char",text:"s"}) !== null ||
        scope.matchUnhandled({...plain,type:"key",code:"char",text:"S",ctrl:true}) !== null ||
        scope.matchUnhandled({...plain,type:"key",code:"f12"}) !== null) throw Error("wrong key action");
    const layout = scope.draw(ui);
    if (layout.actionAt(0) !== null || layout.actionAt(5) !== "up" ||
        layout.actionAt(6) !== null || layout.actionAt(7) !== null) throw Error("wrong pointer action");
    const rebound = ui.shortcuts([{id:"save",key:{code:"enter"},caption:"Ctrl+s"}, {caption:"Ctrl+s"}]);
    if (rebound.matchUnhandled({...plain,type:"key",code:"char",text:"s",ctrl:true}) !== null ||
        rebound.matchUnhandled({...plain,type:"key",code:"enter"}) !== "save") throw Error("rebind");
    for (const invalid of [
        () => ui.shortcuts([{id:"save",key:{code:"char",text:"s",ctrl:true}},
                            {id:"other",key:{code:"char",text:"s",ctrl:true},disabled:true}]),
        () => ui.shortcuts([{caption:"  "}]),
        () => ui.shortcuts([{caption:"a\nb"}]),
    ]) {
        try { invalid(); } catch { continue; }
        throw Error("accepted invalid scope");
    }
    ui.destroy();
    return scope.hints.map(h => h.key);
}
""",
}


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shortcuts-input-") as tmp:
        source = Path(tmp)
        for ext, code in SOURCES.items():
            (source / f"main.{ext}").write_text(code, encoding="utf-8")
        compare(source, python_client, CAPTIONS, cpp=True)
    print("PASS shortcut captions across eight clients and dispatch across six scoped APIs")

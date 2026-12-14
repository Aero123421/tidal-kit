"""Check directional focus on one clipped layout in eight SDK clients."""
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from control_clients import ROOT, compare

sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import Focus, Region, Tidal


# On a 24 x 11 screen, 4 touches a corner of 1. Right from 1 must
# prefer aligned 5. Its clipped center favors 6 over earlier 7 below.
# Above 5, the symmetric pair ties so earlier 11 wins over 9.
# The off-screen 10 must never be a neighbor.
LAYOUT = [
    Region(1, 1, 3, 4, 2),
    Region(2, 5, 3, 3, 2, disabled=True),
    Region(3, 8, 3, 3, 2, pointer_only=True),
    Region(4, 5, 1, 4, 2),
    Region(5, 16, 3, 20, 2),
    Region(7, 21, 7, 3, 2),
    Region(6, 17, 7, 4, 8),
    Region(8, 2, 8, 3, 2),
    Region(11, 20, 1, 4, 2),
    Region(9, 16, 1, 4, 2),
    Region(10, 24, 3, 4, 2),
]
# Expected neighbor, or zero for a miss. Only explicit moves change focus.
STEPS = [
    ("left", 0), ("enter", 0), ("right", 5), ("right", 0),
    ("down", 6), ("right", 7), ("left", 6), ("left", 8),
    ("up", 1), ("up", 4), ("up", 0), ("right", 9),
    ("left", 4), ("down", 1), ("right", 5), ("up", 11), ("down", 5),
]


def python_client(library):
    with Tidal(24, 11, library=library) as ui, Focus(len(LAYOUT), library=library) as f:
        f.sync(ui, LAYOUT)
        owner = 1
        for key, target in STEPS:
            preview = f.neighbor(key) or 0
            before = f.current
            moved = f.move_focus(key)
            actual = preview, before, int(moved), f.current
            expected = target, owner, int(bool(target)), target or owner
            if actual != expected:
                raise AssertionError(f"Python {owner} {key}: {actual} vs {expected}")
            owner = target or owner
            yield ",".join(map(str, actual)).encode()
        # Left from 5 would return 1 if the stale layout were still live.
        f.invalidate()
        if f.neighbor("left") is not None or f.move_focus("left"):
            raise AssertionError("Python moved on invalidated geometry")
        yield b"0,0"


# Generate only registration and key literals. Each client uses its own
# public navigation API and reports the owner immediately after the query.
SOURCES = {
    "zig": r"""
const std = @import("std");
const ui = @import("tidal");
pub fn main() !void {
    var grid = try ui.Grid.init(std.heap.page_allocator, 24, 11);
    defer grid.deinit();
    var regions: [COUNT]ui.scene.Region = undefined;
    var f = ui.scene.Scene.init(&regions, &.{});
    const c = grid.canvas();
    f.beginFrame();
    REGIONS
    f.endFrame();
    const out = std.io.getStdOut().writer();
    for ([_]ui.input.Code{ KEYS }) |key| {
        const target = f.neighbor(key) orelse 0;
        const before = f.focused_id orelse 0;
        const moved = f.moveFocus(key);
        try out.print("{d},{d},{d},{d}\x00", .{target, before, @intFromBool(moved), f.focused_id orelse 0});
    }
    f.invalidate();
    try out.print("{d},{d}\x00", .{f.neighbor(.left) orelse 0, @intFromBool(f.moveFocus(.left))});
}
""",
    "c": r"""
#include <stdio.h>
#include <tidal.h>
int main(void) {
    tidal_ctx *ui = tidal_create(24, 11);
    tidal_focus *f = tidal_focus_create(COUNT);
    const tidal_focus_region regions[] = { REGIONS };
    const uint32_t keys[] = { KEYS };
    if (!ui || !f || !tidal_focus_sync(f, ui, regions, COUNT, 0)) return 1;
    if (tidal_focus_neighbor(f, UINT32_MAX)) return 1;
    for (size_t i = 0; i < sizeof keys / sizeof *keys; ++i) {
        uint32_t target = tidal_focus_neighbor(f, keys[i]);
        uint32_t before = tidal_focus_current(f);
        int moved = target && tidal_focus_set(f, target);
        printf("%u,%u,%d,%u%c", target, before, moved, tidal_focus_current(f), 0);
    }
    tidal_focus_invalidate(f);
    uint32_t stale = tidal_focus_neighbor(f, TIDAL_KEY_LEFT);
    printf("%u,%d%c", stale, stale && tidal_focus_set(f, stale), 0);
    tidal_focus_destroy(f);
    tidal_destroy(ui);
    return 0;
}
""",
    "rs": r"""
use tidal_kit::{FocusRegion, FocusRouter, Key, Rect, Tidal};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let ui = Tidal::new(24, 11)?;
    let mut f = FocusRouter::new(COUNT)?;
    f.sync(&ui, &[REGIONS], false)?;
    for key in [KEYS] {
        let target = f.neighbor(key).unwrap_or(0);
        let before = f.current().unwrap_or(0);
        let moved = f.move_focus(key);
        print!("{target},{before},{},{}\0", moved as u8, f.current().unwrap_or(0));
    }
    f.invalidate();
    print!("{},{}\0", f.neighbor(Key::Left).unwrap_or(0), f.move_focus(Key::Left) as u8);
    Ok(())
}
""",
    "go": r"""
package main
import "fmt"
import ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
func must[T any](value T, err error) T {
    if err != nil { panic(err) }
    return value
}
func main() {
    screen := must(ui.New(24, 11))
    defer screen.Close()
    f := must(ui.NewFocusRouter(COUNT))
    defer f.Close()
    must(f.Sync(screen, []ui.FocusRegion{REGIONS}, false))
    for _, key := range []ui.KeyCode{KEYS} {
        target := must(f.Neighbor(key))
        before := must(f.Current())
        moved := must(f.MoveFocus(key))
        if moved != target { panic("move disagrees with preview") }
        changed := 0
        if moved != 0 { changed = 1 }
        fmt.Printf("%d,%d,%d,%d\x00", target, before, changed, must(f.Current()))
    }
    if err := f.Invalidate(); err != nil { panic(err) }
    fmt.Printf("%d,%d\x00", must(f.Neighbor(ui.Left)), must(f.MoveFocus(ui.Left)))
}
""",
    "mts": """
import { Focus, Tidal, button, stack } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const ui = await Tidal.create(24, 11, wasm);
    const f = new Focus();
    ui.draw(stack({}, REGIONS), {focus: f});
    const records = [];
    for (const key of [KEYS]) {
        if (key !== "left" && key !== "right" && key !== "up" && key !== "down" && key !== "enter")
            throw new Error(key);
        const target = f.neighbor(key) ?? 0;
        const before = f.id;
        records.push([target, before, +f.moveFocus(key), f.id].join(","));
    }
    f.invalidate();
    records.push([f.neighbor("left") ?? 0, +f.moveFocus("left")].join(","));
    ui.destroy();
    return records;
}
""",
}


def registration(ext, region):
    i = region.id
    x, y, w, h = region.area
    rect = f"{x}, {y}, {w}, {h}"

    def option(disabled, pointer_only, default=""):
        if region.disabled:
            return disabled
        return pointer_only if region.pointer_only else default

    if ext == "zig":
        opts = option(".disabled = true", ".focusable = false")
        return f"try f.register({i}, c.view(.{{ .x={x}, .y={y}, .w={w}, .h={h} }}), .{{{opts}}});"
    if ext == "c":
        flag = option("TIDAL_FOCUS_DISABLED", "TIDAL_FOCUS_POINTER_ONLY", "0")
        return f"{{{i}, {{{rect}}}, {flag}}}"
    if ext == "rs":
        suffix = option(".disabled()", ".pointer_only()")
        return f"FocusRegion::new({i}, Rect::new({rect})){suffix}"
    if ext == "go":
        opts = option(", Disabled: true", ", PointerOnly: true")
        return f"{{ID: {i}, Area: ui.Rect{{X:{x}, Y:{y}, Width:{w}, Height:{h}}}{opts}}}"
    opts = option(", disabled: true", ", pointerOnly: true")
    return f'button("{i}", {{id:"{i}", x:{x}, y:{y}, width:{w}, height:{h}{opts}}})'


if __name__ == "__main__":
    formats = {"zig": ".{}", "c": "TIDAL_KEY_{}", "go": "ui.{}", "rs": "Key::{}", "mts": '"{}"'}
    with tempfile.TemporaryDirectory(prefix="navigation-input-") as tmp:
        source = Path(tmp)
        for ext, template in SOURCES.items():
            case = {"c": str.upper, "go": str.title, "rs": str.title}.get(ext, str)
            keys = ", ".join(formats[ext].format(case(key)) for key, _ in STEPS)
            sep = "\n    " if ext == "zig" else ",\n        "
            regions = sep.join(registration(ext, r) for r in LAYOUT)
            client = template.replace("REGIONS", regions).replace("KEYS", keys)
            (source / f"main.{ext}").write_text(client.replace("COUNT", str(len(LAYOUT))))
        labels = [f"step {i}: {key}" for i, (key, _) in enumerate(STEPS)]
        compare(source, python_client, labels + ["after invalidate"], cpp=True)

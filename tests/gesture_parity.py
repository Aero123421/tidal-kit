"""Replay one timed gesture sequence in Zig, C, C++, Go, Rust, Python, JS and TS."""
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from control_clients import ROOT, compare

sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import Gesture, MouseEvent, MousePixel


# Pixel reports stay in cell (5, 2). Width means cell width for mouse reports
# and target width for sync. Use non-default repeat (50 ms) and slop (2 px).
# Cross 2**32 within the repeat window, then jump a full 2**32 past a release.
# A client that drops the high word will misclassify both presses.
T = 2**32 - 10
U = T + 109 + 2**32
# action, ms, pixel x, width, expected result, held, dragging, clicks
STEPS = [
    ("sync",    0,        0, 5, "ignored",   0, 0, 0),
    ("press",   T,       42, 8, "pressed",   1, 0, 1),
    ("sync",    0,        0, 5, "ignored",   1, 0, 1),
    ("release", T + 1,   44, 8, "clicked",   0, 0, 1),
    ("press",   T + 51,  42, 8, "pressed",   1, 0, 2),
    ("release", T + 52,  42, 8, "clicked",   0, 0, 2),
    ("press",   T + 53,  42, 8, "pressed",   1, 0, 3),
    ("release", T + 54,  42, 8, "clicked",   0, 0, 3),
    ("press",   T + 55,  42, 8, "pressed",   1, 0, 1),
    ("release", T + 56,  42, 8, "clicked",   0, 0, 1),
    # One millisecond past the configured repeat window.
    ("press",   T + 107, 42, 8, "pressed",   1, 0, 1),
    ("release", T + 108, 42, 8, "clicked",   0, 0, 1),
    ("press",   U,       42, 8, "pressed",   1, 0, 1),
    ("move",    U + 1,   44, 8, "ignored",   1, 0, 1),
    ("move",    U + 2,   45, 8, "dragged",   1, 1, 0),
    ("release", U + 3,   42, 8, "released",  0, 0, 0),
    ("press",   U + 4,   46, 8, "pressed",   1, 0, 1),
    ("move",    U + 5,   46, 9, "cancelled", 0, 0, 0),
    ("press",   U + 6,   46, 9, "pressed",   1, 0, 1),
    ("sync",    0,        0, 4, "cancelled", 0, 0, 0),
    ("release", U + 7,   46, 9, "ignored",   0, 0, 0),
    ("press",   U + 8,   46, 9, "pressed",   1, 0, 1),
    ("cancel",  0,        0, 0, "cancelled", 0, 0, 0),
]


def python_client(library):
    g = Gesture(50, 2, library=library)
    for op, ms, x, w, result, held, dragging, clicks in STEPS:
        if op == "sync":
            effect = g.sync(3, 1, w, 4)
        elif op == "cancel":
            effect = g.cancel()
        else:
            event = MouseEvent("left", op, 5, 2, pixel=MousePixel(x, 34, w, 16))
            effect = g.handle(event, ms)
        state = effect.name.lower(), int(g.held), int(g.dragging), g.clicks
        if state != (result, held, dragging, clicks):
            raise AssertionError(f"Python {op} at {ms}: {state}, "
                                 f"expected {(result, held, dragging, clicks)}")
        yield f"{effect.value},{held},{dragging},{clicks}".encode()


# Emit only the input rows into each client's native syntax. All clients
# report one NUL-delimited state per step to control_clients.compare.
SOURCES = {
    "zig": ('.{{ .{op}, {ms}, {x}, {w} }}', r"""
const std = @import("std");
const ui = @import("tidal");
pub fn main() !void {
    var g = ui.Gesture{ .repeat_ms = 50, .slop_px = 2 };
    const Op = enum { sync, cancel, press, move, release };
    const steps = [_]struct { Op, u64, u16, u16 }{ STEPS };
    for (steps) |step| {
        const op, const ms, const x, const w = step;
        const result = switch (op) {
            .sync => g.sync(.{ .x = 3, .y = 1, .w = w, .h = 4 }),
            .cancel => g.cancel(),
            else => g.handle(.{ .mouse = .{
                .kind = switch (op) { .press => .press, .move => .move, else => .release },
                .button = .left, .x = 5, .y = 2,
                .pixel = .{ .x = x, .y = 34, .cell_w = w, .cell_h = 16 },
            } }, ms),
        };
        try std.io.getStdOut().writer().print("{d},{d},{d},{d}\x00",
            .{ @intFromEnum(result), @intFromBool(g.held), @intFromBool(g.dragging), g.clicks });
    }
}
"""),
    "c": ('{{ op_{op}, {ms}, {x}, {w} }}', r"""
#include <stdio.h>
#include <tidal_app.h>
int main(void) {
    enum op { op_press = TIDAL_MOUSE_PRESS, op_release = TIDAL_MOUSE_RELEASE,
              op_move = TIDAL_MOUSE_MOVE, op_sync, op_cancel };
    const struct { enum op kind; uint64_t ms; uint32_t x, w; } steps[] = { STEPS };
    tidal_gesture g;
    if (!tidal_gesture_init(&g, 50, 2)) return 1;
    for (size_t i = 0; i < sizeof steps / sizeof *steps; ++i) {
        uint32_t result;
        if (steps[i].kind == op_sync) {
            const tidal_rect area = {3, 1, steps[i].w, 4};
            result = tidal_gesture_sync(&g, &area);
        } else if (steps[i].kind == op_cancel) {
            result = tidal_gesture_cancel(&g);
        } else {
            uint32_t words[] = {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, (uint32_t)steps[i].kind, 0, 5, 2};
            for (int j = 0; j < 6; ++j) words[j] = tidal_read_word(&words[j]);
            const uint32_t pixels[] = {steps[i].x, 34, steps[i].w, 16};
            result = tidal_gesture_event(&g, words, pixels, steps[i].ms);
        }
        printf("%u,%u,%u,%u%c", result, g.held, g.dragging, g.clicks, 0);
    }
    return 0;
}
"""),
    "go": ('{{"{op}", {ms}, {x}, {w}}}', r"""
package main
import "fmt"
import ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
func bit(b bool) int {
    if b { return 1 }
    return 0
}
func main() {
    g := ui.NewGesture(50, 2)
    steps := []struct { op string; ms uint64; x, w int }{ STEPS }
    action := map[string]ui.MouseAction{"press": ui.Press, "move": ui.Move, "release": ui.Release}
    for _, s := range steps {
        var result ui.GestureResult
        var err error
        switch s.op {
        case "sync":
            result, err = g.Sync(ui.Rect{X: 3, Y: 1, Width: s.w, Height: 4})
        case "cancel":
            result = g.Cancel()
        default:
            event := ui.Event{Kind: ui.Mouse, Button: ui.MouseLeft, Action: action[s.op], X: 5, Y: 2}
            pixels := ui.MousePixels{X: s.x, Y: 34, CellWidth: s.w, CellHeight: 16}
            result, err = g.Handle(event, s.ms, pixels)
        }
        if err != nil { panic(err) }
        fmt.Printf("%d,%d,%d,%d\x00", result, bit(g.Held()), bit(g.Dragging()), g.Clicks())
    }
}
"""),
    "rs": ('("{op}", {ms}, {x}, {w})', r"""
use tidal_kit::{Button, Event, Gesture, MouseKind, MousePixels, Rect};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut g = Gesture::new(50, 2);
    for (op, ms, x, w) in [STEPS] {
        let result = match op {
            "sync" => g.sync(Rect::new(3, 1, w, 4))?,
            "cancel" => g.cancel()?,
            _ => {
                let kind = match op {
                    "press" => MouseKind::Press, "move" => MouseKind::Move, _ => MouseKind::Release
                };
                let event = Event::Mouse { kind, button: Button::Left, x: 5, y: 2, mods: Default::default() };
                let pixels = MousePixels { x, y: 34, cell_width: w, cell_height: 16 };
                g.handle_with_pixels(event, Some(pixels), ms)?
            }
        };
        print!("{},{},{},{}\0", result as u32, g.held() as u8, g.dragging() as u8, g.clicks());
    }
    Ok(())
}
"""),
    "mts": ('{{op: "{op}", ms: {ms}, x: {x}, w: {w}}}', """
import { Tidal } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const ui = await Tidal.create(12, 7, wasm);
    const g = ui.gesture({repeatMs: 50, slopPx: 2});
    const effects = ["ignored", "pressed", "dragged", "clicked", "released", "cancelled"];
    const records = [STEPS].map(({op, ms, x, w}) => {
        let effect;
        if (op === "sync") effect = g.sync(ui.region({x: 3, y: 1, width: w, height: 4}));
        else if (op === "cancel") effect = g.cancel();
        else if (op === "press" || op === "move" || op === "release") {
            const pixel = {x, y: 34, cellWidth: w, cellHeight: 16};
            effect = g.handle({type: "mouse", button: "left", kind: op, x: 5, y: 2,
                               ctrl: false, alt: false, shift: false, pixel}, ms);
        } else throw new Error(op);
        return [effects.indexOf(effect), +g.held, +g.dragging, g.clicks].join(",");
    });
    ui.destroy();
    return records;
}
"""),
}


if __name__ == "__main__":
    records = [f"step {i} {op} at {ms}" for i, (op, ms, *_) in enumerate(STEPS)]
    with tempfile.TemporaryDirectory(prefix="gesture-input-") as tmp:
        source = Path(tmp)
        for ext, (row, template) in SOURCES.items():
            rows = [row.format(op=op, ms=ms, x=x, w=w) for op, ms, x, w, *_ in STEPS]
            (source / f"main.{ext}").write_text(template.replace("STEPS", ",\n    ".join(rows)))
        compare(source, python_client, records, cpp=True)

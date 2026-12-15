"""Compare wrapped controls in Zig, C, C++, Rust, Go, Python, JS and strict TS."""
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import flow


# Bounds, gap, preferred row gap, alignment, (width, height) items.
# Expect occupied height, visible lines, shown items, actual gap and absolute
# rectangles. None means an invalid request, distinct from no visible items.
HIDDEN = (0, 0, 0, 0)
BUTTONS = ((6, 1), (5, 1), (6, 1), (10, 1))
MIXED = ((0, 1), (3, 2), (2, 0), (4, 1), (15, 3), (1, 1))
EDGE = (8191, 8191, 1, 1)
ALIGN = ("left", "center", "right")
CASES = {
    "exact fit": ((2, 3, 30, 5), 1, 2, "center", BUTTONS,
                  (1, 1, 4, 0, (2, 3, 6, 1), (9, 3, 5, 1), (15, 3, 6, 1), (22, 3, 10, 1))),
    "center and compact": ((2, 3, 17, 3), 1, 2, "center", BUTTONS,
                           (3, 2, 4, 1, (4, 3, 6, 1), (11, 3, 5, 1), (2, 5, 6, 1), (9, 5, 10, 1))),
    "hidden last line": ((2, 3, 17, 1), 1, 2, "center", BUTTONS,
                         (1, 1, 2, 0, (4, 3, 6, 1), (11, 3, 5, 1), HIDDEN, HIDDEN)),
    "partial final line": ((5, 2, 10, 4), 1, 2, "right", MIXED,
                           (4, 2, 3, 0, HIDDEN, (7, 2, 3, 2), HIDDEN, (11, 2, 4, 1), (5, 4, 10, 2), HIDDEN)),
    "mixed heights": ((5, 2, 10, 10), 1, 2, "right", MIXED,
                      (10, 3, 4, 2, HIDDEN, (7, 2, 3, 2), HIDDEN, (11, 2, 4, 1), (5, 6, 10, 3), (14, 11, 1, 1))),
    "no gaps": ((2, 1, 7, 6), 0, 0, "left", ((2, 2), (5, 3), (4, 1)),
                (4, 2, 3, 0, (2, 1, 2, 2), (4, 1, 5, 3), (2, 4, 4, 1))),
    "zero width": ((8192, 0, 0, 8), 1, 1, "left", BUTTONS, (0, 0, 0, 0, *((HIDDEN,) * 4))),
    "zero height": ((3, 4, 10, 0), 2, 1, "right", BUTTONS, (0, 0, 0, 0, *((HIDDEN,) * 4))),
    "zero sizes": (EDGE, 1, 1, "center", ((0, 1), (1, 0)), (0, 0, 0, 0, HIDDEN, HIDDEN)),
    "maximum size": (EDGE, 8192, 8192, "left", ((8192, 8192),), (1, 1, 1, 0, EDGE)),
    "64 lines": ((8, 0, 10, 8192), 8192, 8192, "right", ((1, 1),) * 64,
                 (8191, 64, 64, 129, *((17, i * 130, 1, 1) for i in range(64)))),
    "zero items": (EDGE, 1, 0, "left", (), None),
    "65 items": (EDGE, 1, 0, "left", ((1, 1),) * 65, None),
    "bad gap": (EDGE, 8193, 1, "left", BUTTONS, None),
    "bad row gap": (EDGE, 1, 8193, "left", BUTTONS, None),
    "bad hidden width": (EDGE, 0, 0, "left", (*BUTTONS, (8193, 0)), None),
    "bad hidden height": (EDGE, 0, 0, "left", (*BUTTONS, (0, 8193)), None),
    "outside grid": ((0, 8192, 1, 1), 0, 0, "left", BUTTONS, None),
}


def python_client(library):
    for name, (bounds, gap, row_gap, align, items, expected) in CASES.items():
        try:
            a = flow(bounds, items, gap=gap, row_gap=row_gap, align=align, library=library)
        except ValueError:
            if expected is not None:
                raise
            yield b"invalid"
            continue
        actual = (a.height, a.lines, a.shown, a.row_gap, *a.rects)
        if actual != expected:
            raise AssertionError(f"Python {name}: {actual} != {expected}")
        values = [*actual[:4], *(value for rect in a.rects for value in rect)]
        yield ",".join(map(str, values)).encode()


# Clients receive only the inputs. Four bounds, gap, row gap, alignment,
# count, then one width and height per control.
SOURCES = {
    "zig": r"""
const std = @import("std");
const ui = @import("tidal");
pub fn main() !void {
    const out = std.io.getStdOut().writer();
    for ([_][]const usize{ INPUTS }) |v| {
        var items: [65]ui.layout.FlowItem = undefined;
        for (items[0..v[7]], 0..) |*item, i| {
            item.* = .{ .width = v[8+i*2], .height = v[9+i*2] };
        }
        const a = ui.layout.flow(.{.x=v[0], .y=v[1], .w=v[2], .h=v[3]},
            .{.gap=v[4], .row_gap=v[5], .alignment=@enumFromInt(v[6])}, items[0..v[7]]) catch {
            try out.writeAll("invalid\x00");
            continue;
        };
        try out.print("{d},{d},{d},{d}", .{a.height, a.lines, a.shown, a.row_gap});
        for (a.items()) |r| try out.print(",{d},{d},{d},{d}", .{r.x, r.y, r.w, r.h});
        try out.writeByte(0);
    }
}
""",
    "c": r"""
#include <stdio.h>
#include <tidal.h>
int main(void) {
    const uint32_t inputs[][8 + 65*2] = { INPUTS };
    for (size_t i = 0; i < sizeof inputs / sizeof *inputs; i++) {
        const uint32_t *v = inputs[i];
        tidal_rect bounds = {v[0], v[1], v[2], v[3]}, rects[65];
        tidal_flow_item items[65];
        for (uint32_t j = 0; j < v[7]; j++) {
            items[j].width = v[8+j*2];
            items[j].height = v[9+j*2];
        }
        tidal_flow_result a;
        if (!tidal_flow(&bounds, v[4], v[5], v[6], items, v[7], rects, &a)) {
            printf("invalid%c", 0);
            continue;
        }
        printf("%u,%u,%u,%u", a.height, a.lines, a.shown, a.row_gap);
        for (uint32_t j = 0; j < v[7]; j++)
            printf(",%u,%u,%u,%u", rects[j].x, rects[j].y, rects[j].w, rects[j].h);
        putchar(0);
    }
    return 0;
}
""",
    "rs": r"""
use tidal_kit::{flow, Align, Error, FlowItem, Rect};
fn main() {
    let inputs: &[&[u32]] = &[ INPUTS ];
    for v in inputs {
        let bounds = Rect::new(v[0], v[1], v[2], v[3]);
        let align = [Align::Left, Align::Center, Align::Right][v[6] as usize];
        let items: Vec<_> = v[8..].chunks_exact(2).map(|p| FlowItem::new(p[0], p[1])).collect();
        let a = match flow(bounds, v[4], v[5], align, &items) {
            Err(Error::InvalidLayout) => { print!("invalid\0"); continue; }
            other => other.unwrap(),
        };
        print!("{},{},{},{}", a.height, a.lines, a.shown, a.row_gap);
        for r in a.rects { print!(",{},{},{},{}", r.x, r.y, r.w, r.h); }
        print!("\0");
    }
}
""",
    "go": r"""
package main
import "fmt"
import ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
func main() {
    for _, v := range [][]int{ INPUTS } {
        bounds := ui.Rect{X:v[0], Y:v[1], Width:v[2], Height:v[3]}
        opts := ui.FlowOptions{Gap:v[4], RowGap:v[5], Alignment:ui.Alignment(v[6])}
        items := make([]ui.FlowItem, v[7])
        for i := range items {
            items[i] = ui.FlowItem{Width:v[8+i*2], Height:v[9+i*2]}
        }
        a, err := ui.Flow(bounds, opts, items...)
        if err == ui.ErrRange { fmt.Print("invalid\x00"); continue }
        if err != nil { panic(err) }
        fmt.Printf("%d,%d,%d,%d", a.Height, a.Lines, a.Shown, a.RowGap)
        for _, r := range a.Rects { fmt.Printf(",%d,%d,%d,%d", r.X, r.Y, r.Width, r.Height) }
        fmt.Print("\x00")
    }
}
""",
    "mts": """
import { Tidal } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const ui = await Tidal.create(1, 1, wasm);
    const records = [];
    for (const [x, y, width, height, gap, rowGap, alignment, count, ...v] of [ INPUTS ]) {
        const align = alignment === 0 ? "left" : alignment === 1 ? "center" : "right";
        const items = Array.from({length: count}, (_, i) => ({width:v[2*i], height:v[2*i+1]}));
        try {
            const a = ui.flow({x, y, width, height}, items, {gap, rowGap, align});
            const rects = a.rects.flatMap(r => [r.x, r.y, r.width, r.height]);
            records.push([a.height, a.lines, a.shown, a.rowGap, ...rects].join(","));
        } catch (error) {
            if (!(error instanceof RangeError)) throw error;
            records.push("invalid");
        }
    }
    ui.destroy();
    return records;
}
""",
}


if __name__ == "__main__":
    inputs = []
    for bounds, gap, row_gap, align, items, _ in CASES.values():
        values = [*bounds, gap, row_gap, ALIGN.index(align), len(items), *(v for item in items for v in item)]
        inputs.append(", ".join(map(str, values)))
    with tempfile.TemporaryDirectory(prefix="flow-input-") as tmp:
        source = Path(tmp)
        for ext, template in SOURCES.items():
            left, right = ("[", "]") if ext in ("rs", "mts") else ("{", "}")
            start = {"zig": "&.", "rs": "&"}.get(ext, "") + left
            data = ",\n".join(start + row + right for row in inputs)
            (source / f"main.{ext}").write_text(template.replace("INPUTS", data))
        compare(source, python_client, CASES, cpp=True)
    print(f"PASS {len(CASES)} flow layouts across eight clients")

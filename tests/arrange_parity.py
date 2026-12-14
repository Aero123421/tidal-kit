"""Compare responsive layouts in Zig, C, C++, Rust, Go, Python, JS and strict TS."""
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import TrackSpec, arrange


# Inputs are bounds, axis, gap and (min, max, weight, priority) tracks.
# Expected outputs are fits, shown, actual gap, spare and absolute rectangles.
# None means invalid input, distinct from a valid layout that does not fit.
HIDDEN = (0, 0, 0, 0)
AUTO = (0, 0, 0, 0)
PANES = ((12, 16, 1, 1), (24, 0, 1, 0), (10, 10, 1, 2))
EDGE = (8191, 8191, 1, 1)
CASES = {
    "three panes": ((7, 3, 66, 8), "columns", 2, PANES,
                    (1, 3, 2, 0, (7, 3, 16, 8), (25, 3, 36, 8), (63, 3, 10, 8))),
    "later higher priority": ((7, 3, 36, 8), "columns", 2, PANES,
                              (1, 2, 2, 0, HIDDEN, (7, 3, 24, 8), (33, 3, 10, 8))),
    "reduced gap": ((7, 3, 35, 8), "columns", 2, PANES,
                    (1, 2, 1, 0, HIDDEN, (7, 3, 24, 8), (32, 3, 10, 8))),
    "required only": ((7, 3, 33, 8), "columns", 2, PANES,
                      (1, 1, 0, 0, HIDDEN, (7, 3, 33, 8), HIDDEN)),
    "required too large": ((7, 3, 23, 8), "columns", 2, PANES, (0, 0, 0, 23, HIDDEN, HIDDEN, HIDDEN)),
    "skip expensive and break tie": (
        (1, 9, 11, 9), "rows", 3, ((10, 0, 1, 255), (3, 3, 1, 8), (5, 5, 1, 0), (3, 3, 1, 8)),
        (1, 2, 1, 0, HIDDEN, (1, 9, 11, 3), (1, 13, 11, 5), HIDDEN)),
    "cap and redistribute": (
        (4, 5, 8, 11), "rows", 1, ((1, 2, 65535, 0), (1, 0, 2, 0), AUTO),
        (1, 3, 1, 0, (4, 5, 8, 2), (4, 8, 8, 5), (4, 14, 8, 2))),
    "spare after fixed panes": (
        (1, 2, 16, 3), "columns", 2, ((3, 3, 0, 0), (20, 0, 1, 1), (4, 4, 0, 0)),
        (1, 2, 2, 7, (1, 2, 3, 3), HIDDEN, (6, 2, 4, 3))),
    "no optional fits": (EDGE, "rows", 0, ((2, 2, 1, 1),), (0, 0, 0, 1, HIDDEN)),
    "empty cross axis": ((3, 4, 0, 12), "rows", 0, (AUTO,), (0, 0, 0, 12, HIDDEN)),
    "maximum extent": ((0, 0, 8192, 1), "columns", 8192, (AUTO,), (1, 1, 0, 0, (0, 0, 8192, 1))),
    "last of 64": (EDGE, "columns", 0, ((1, 0, 0, 1),) * 63 + ((1, 0, 0, 255),),
                   (1, 1, 0, 0, *((HIDDEN,) * 63), EDGE)),
    "zero tracks": (EDGE, "columns", 0, (), None),
    "65 tracks": (EDGE, "rows", 0, (AUTO,) * 65, None),
    "minimum exceeds cap": (EDGE, "columns", 0, ((2, 1, 1, 0),), None),
    "invalid gap": (EDGE, "rows", 8193, (AUTO,), None),
    "outside grid": ((8192, 0, 1, 1), "columns", 0, (AUTO,), None),
}


def python_client(library):
    # Some invalid inputs cannot be expressed by Zig's enum and u16 fields.
    for axis, weight in (("unknown", 1), ("rows", 65536)):
        try:
            arrange(EDGE, axis, 0, [TrackSpec(weight=weight)], library=library)
        except ValueError:
            continue
        raise AssertionError(f"Accepted invalid axis {axis} or weight {weight}")
    for name, (bounds, axis, gap, tracks, expected) in CASES.items():
        try:
            specs = [TrackSpec(min=m, max=n, weight=w, priority=p) for m, n, w, p in tracks]
            a = arrange(bounds, axis, gap, specs, library=library)
        except ValueError:
            if expected is not None:
                raise
            yield b"invalid"
            continue
        actual = (int(a.fits), a.shown, a.gap, a.spare, *a.rects)
        if actual != expected:
            raise AssertionError(f"Python {name}: {actual} != {expected}")
        values = [*actual[:4], *(value for rect in a.rects for value in rect)]
        yield ",".join(map(str, values)).encode()


# Each client receives just the inputs. The first seven integers are the
# four bounds, row flag, gap and count, followed by the four fields per track.
SOURCES = {
    "zig": r"""
const std = @import("std");
const ui = @import("tidal");
pub fn main() !void {
    const out = std.io.getStdOut().writer();
    for ([_][]const usize{ INPUTS }) |v| {
        var tracks: [65]ui.layout.TrackSpec = undefined;
        for (tracks[0..v[6]], 0..) |*t, i| {
            const p = v[7 + i*4 ..];
            t.* = .{ .min=p[0], .max=p[1], .weight=@intCast(p[2]), .priority=@intCast(p[3]) };
        }
        const a = ui.layout.arrange(.{.x=v[0], .y=v[1], .w=v[2], .h=v[3]},
            if (v[4] == 0) .horizontal else .vertical, v[5], tracks[0..v[6]]) catch {
            try out.writeAll("invalid\x00");
            continue;
        };
        try out.print("{d},{d},{d},{d}", .{@intFromBool(a.fits), a.shown, a.gap, a.spare});
        for (a.items()) |r| try out.print(",{d},{d},{d},{d}", .{r.x, r.y, r.w, r.h});
        try out.writeByte(0);
    }
}
""",
    "c": r"""
#include <stdio.h>
#include <tidal.h>
int main(void) {
    const tidal_rect unit = {0, 0, 1, 1};
    tidal_rect rect = {1, 2, 3, 4};
    tidal_arrangement out = {5, 6, 7, 8};
    tidal_track_spec item = {1, 0, 1, 0};
    if (tidal_arrange(&unit, 2, 0, &item, 1, &rect, &out)) return 1;
    item.weight = 65536;
    if (tidal_arrange(&unit, TIDAL_ROWS, 0, &item, 1, &rect, &out)) return 1;
    if (rect.x != 1 || rect.y != 2 || rect.w != 3 || rect.h != 4 ||
        out.fits != 5 || out.shown != 6 || out.gap != 7 || out.spare != 8) return 1;
    const uint32_t inputs[][7 + 65*4] = { INPUTS };
    for (size_t i = 0; i < sizeof inputs / sizeof *inputs; i++) {
        const uint32_t *v = inputs[i];
        tidal_rect bounds = {v[0], v[1], v[2], v[3]}, rects[65];
        tidal_track_spec tracks[65];
        for (uint32_t j = 0; j < v[6]; j++) {
            const uint32_t *p = v + 7 + j*4;
            tidal_track_spec spec = {p[0], p[1], p[2], p[3]};
            tracks[j] = spec;
        }
        tidal_arrangement a;
        if (!tidal_arrange(&bounds, v[4] ? TIDAL_ROWS : TIDAL_COLUMNS, v[5], tracks, v[6], rects, &a)) {
            printf("invalid%c", 0);
            continue;
        }
        printf("%u,%u,%u,%u", a.fits, a.shown, a.gap, a.spare);
        for (uint32_t j = 0; j < v[6]; j++)
            printf(",%u,%u,%u,%u", rects[j].x, rects[j].y, rects[j].w, rects[j].h);
        putchar(0);
    }
    return 0;
}
""",
    "rs": r"""
use tidal_kit::{arrange, Axis, Error, Rect, TrackSpec};
fn main() {
    let bad = TrackSpec { weight: 65536, ..Default::default() };
    assert!(matches!(arrange(Rect::new(0, 0, 1, 1), Axis::Rows, 0, &[bad]), Err(Error::InvalidLayout)));
    let inputs: &[&[u32]] = &[ INPUTS ];
    for v in inputs {
        let bounds = Rect::new(v[0], v[1], v[2], v[3]);
        let axis = if v[4] == 0 { Axis::Columns } else { Axis::Rows };
        let tracks: Vec<_> = v[7..].chunks_exact(4).map(|p| TrackSpec {
            min: p[0], max: p[1], weight: p[2], priority: p[3],
        }).collect();
        let a = match arrange(bounds, axis, v[5], &tracks) {
            Err(Error::InvalidLayout) => { print!("invalid\0"); continue; }
            other => other.unwrap(),
        };
        print!("{},{},{},{}", a.fits as u8, a.shown, a.gap, a.spare);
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
    unit := ui.Rect{Width:1, Height:1}
    if _, err := ui.Arrange(unit, 2, 0, ui.TrackSpec{}); err != ui.ErrRange { panic("invalid axis") }
    if _, err := ui.Arrange(unit, ui.SplitRows, 0, ui.TrackSpec{Weight:65536}); err != ui.ErrRange { panic("invalid weight") }
    for _, v := range [][]int{ INPUTS } {
        bounds := ui.Rect{X:v[0], Y:v[1], Width:v[2], Height:v[3]}
        axis := ui.SplitColumns
        if v[4] != 0 { axis = ui.SplitRows }
        tracks := make([]ui.TrackSpec, v[6])
        for i := range tracks {
            p := v[7+i*4:]
            tracks[i] = ui.TrackSpec{Min:p[0], Max:p[1], Weight:p[2], Priority:p[3]}
        }
        a, err := ui.Arrange(bounds, axis, v[5], tracks...)
        if err == ui.ErrRange { fmt.Print("invalid\x00"); continue }
        if err != nil { panic(err) }
        fits := 0
        if a.Fits { fits = 1 }
        fmt.Printf("%d,%d,%d,%d", fits, a.Shown, a.Gap, a.Spare)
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
    try {
        ui.arrange({x:0, y:0, width:1, height:1}, "rows", 0, [{weight:65536}]);
        throw new Error("Accepted invalid weight");
    } catch (error) {
        if (!(error instanceof RangeError)) throw error;
    }
    for (const [x, y, width, height, rows, gap, count, ...v] of [ INPUTS ]) {
        const tracks = Array.from({length: count}, (_, i) => ({
            min: v[4*i], max: v[4*i+1], weight: v[4*i+2], priority: v[4*i+3],
        }));
        try {
            const a = ui.arrange({x, y, width, height}, rows ? "rows" : "columns", gap, tracks);
            const rects = a.rects.flatMap(r => [r.x, r.y, r.width, r.height]);
            records.push([+a.fits, a.shown, a.gap, a.spare, ...rects].join(","));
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
    for bounds, axis, gap, tracks, _ in CASES.values():
        values = [*bounds, int(axis == "rows"), gap, len(tracks), *(v for track in tracks for v in track)]
        inputs.append(", ".join(map(str, values)))
    with tempfile.TemporaryDirectory(prefix="arrange-input-") as tmp:
        source = Path(tmp)
        for ext, template in SOURCES.items():
            left, right = ("[", "]") if ext in ("rs", "mts") else ("{", "}")
            start = {"zig": "&.", "rs": "&"}.get(ext, "") + left
            data = ",\n".join(start + row + right for row in inputs)
            (source / f"main.{ext}").write_text(template.replace("INPUTS", data))
        compare(source, python_client, CASES, cpp=True)
    print(f"PASS {len(CASES)} responsive layouts across eight clients")

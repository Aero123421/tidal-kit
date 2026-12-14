"""Compare virtual tile layout, hit testing and navigation across eight clients."""
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from control_clients import ROOT, compare

sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import Tiles


# Keep the last item visible through a resize. The maximum count is also
# the ABI's miss sentinel, one beyond the largest valid index.
N = 0xffffffff
LAST = N - 1
# Each width has three expected records:
#   count, first, end, columns, rows and the final tile's absolute rectangle
#   hits at the origin, a column boundary, a row gap, a ragged slot and LAST
#   right and down from the top right, then Page Up and Home from LAST
PAGES = {
    35: ((N, N - 7, N, 4, 2, 25, 8, 7, 4),
         (N - 7, None, None, N - 2, LAST),
         (None, LAST, N - 9, 0)),
    13: ((N, N - 3, N, 2, 2, 7, 8, 5, 4),
         (N - 3, N - 2, None, None, LAST),
         (None, LAST, N - 5, 0)),
}


def python_client(library):
    first = 0
    for width, expected in PAGES.items():
        t = Tiles((7, 3, width, 9), N, min_width=5, min_height=2, gap_x=2, gap_y=1,
                  max_columns=4, max_rows=2, first=first, reveal=LAST, library=library)
        first = t.first
        edge = first + t.columns - 1
        rect = t.rect(LAST)
        if rect is None or t.rect(0) is not None:
            raise AssertionError(f"Python tile visibility at width {width}")
        actual = (
            (t.count, first, t.end, t.columns, t.rows, *rect),
            (t.hit(7, 3), t.hit(14, 3), t.hit(7, 7), t.hit(19, 11), t.hit(*rect[:2])),
            (t.step(edge, "right"), t.step(edge, "down"), t.step(LAST, "page_up"), t.step(LAST, "home")),
        )
        if actual != expected:
            raise AssertionError(f"Python width {width}: {actual} vs {expected}")
        for record in actual:
            yield ",".join(str(N if v is None else v) for v in record).encode()


SOURCES = {
    "zig": r"""
const std = @import("std");
const ui = @import("tidal");
pub fn main() !void {
    const out = std.io.getStdOut().writer();
    const n: usize = 0xffffffff;
    const last = n - 1;
    var first: usize = 0;
    for ([_]usize{ WIDTHS }) |width| {
        const t = ui.layout.Tiles.init(.{ .x=7, .y=3, .w=width, .h=9 }, n, .{
            .min_width=5, .min_height=2, .gap_x=2, .gap_y=1, .max_columns=4,
            .max_rows=2, .first=first, .reveal=last,
        });
        first = t.first;
        const edge = first + t.columns - 1;
        const r = t.rect(last) orelse return error.MissingTile;
        if (t.rect(0) != null) return error.OffscreenTile;
        try out.print("{d},{d},{d},{d},{d},{d},{d},{d},{d}\x00",
            .{t.count, first, t.end, t.columns, t.rows, r.x, r.y, r.w, r.h});
        try out.print("{d},{d},{d},{d},{d}\x00", .{t.hit(7, 3) orelse n, t.hit(14, 3) orelse n,
            t.hit(7, 7) orelse n, t.hit(19, 11) orelse n, t.hit(r.x, r.y) orelse n});
        try out.print("{d},{d},{d},{d}\x00", .{t.step(edge, .right) orelse n,
            t.step(edge, .down) orelse n, t.step(last, .page_up) orelse n, t.step(last, .home) orelse n});
    }
}
""",
    "c": r"""
#include <stdio.h>
#include <tidal.h>
int main(void) {
    const uint32_t widths[] = { WIDTHS }, last = UINT32_MAX - 1;
    const tidal_tile_options options = {5, 2, 2, 1, 4, 2};
    uint32_t first = 0;
    for (size_t i = 0; i < sizeof widths / sizeof *widths; ++i) {
        const tidal_rect area = {7, 3, widths[i], 9};
        tidal_tiles t;
        tidal_rect r;
        if (!tidal_tiles_layout(&area, UINT32_MAX, &options, first, last, &t)) return 1;
        if (tidal_tiles_rect(&t, 0, &r) || !tidal_tiles_rect(&t, last, &r)) return 1;
        first = t.first;
        uint32_t edge = first + t.columns - 1;
        printf("%u,%u,%u,%u,%u,%u,%u,%u,%u%c",
               t.count, first, t.end, t.columns, t.rows, r.x, r.y, r.w, r.h, 0);
        printf("%u,%u,%u,%u,%u%c", tidal_tiles_hit(&t, 7, 3), tidal_tiles_hit(&t, 14, 3),
               tidal_tiles_hit(&t, 7, 7), tidal_tiles_hit(&t, 19, 11), tidal_tiles_hit(&t, r.x, r.y), 0);
        printf("%u,%u,%u,%u%c", tidal_tiles_step(&t, edge, TIDAL_KEY_RIGHT),
               tidal_tiles_step(&t, edge, TIDAL_KEY_DOWN), tidal_tiles_step(&t, last, TIDAL_KEY_PAGE_UP),
               tidal_tiles_step(&t, last, TIDAL_KEY_HOME), 0);
    }
    return 0;
}
""",
    "go": r"""
package main
import "fmt"
import ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
const n = 0xffffffff
func index(i int, ok bool) int {
    if !ok { return n }
    return i
}
func main() {
    first, last := 0, n-1
    for _, width := range []int{ WIDTHS } {
        area := ui.Rect{X:7, Y:3, Width:width, Height:9}
        t, err := ui.LayoutTiles(area, n, ui.TileOptions{
            MinWidth:5, MinHeight:2, GapX:2, GapY:1, MaxColumns:4, MaxRows:2, First:first, Reveal:&last,
        })
        if err != nil { panic(err) }
        first = t.First()
        edge := first + t.Columns() - 1
        r, ok := t.Rect(last)
        if _, visible := t.Rect(0); !ok || visible { panic("tile visibility") }
        fmt.Printf("%d,%d,%d,%d,%d,%d,%d,%d,%d\x00",
            t.Count(), first, t.End(), t.Columns(), t.Rows(), r.X, r.Y, r.Width, r.Height)
        fmt.Printf("%d,%d,%d,%d,%d\x00", index(t.Hit(7, 3)), index(t.Hit(14, 3)),
            index(t.Hit(7, 7)), index(t.Hit(19, 11)), index(t.Hit(r.X, r.Y)))
        fmt.Printf("%d,%d,%d,%d\x00", index(t.Step(edge, ui.Right)), index(t.Step(edge, ui.Down)),
            index(t.Step(last, ui.PageUp)), index(t.Step(last, ui.Home)))
    }
}
""",
    "rs": r"""
use tidal_kit::{Key, Rect, Tiles, TileOptions};
fn main() {
    let n = u32::MAX as usize;
    let last = n - 1;
    let mut first = 0;
    for width in [WIDTHS] {
        let t = Tiles::new(Rect::new(7, 3, width, 9), n, TileOptions {
            min_width: 5, min_height: 2, gap_x: 2, gap_y: 1, max_columns: 4, max_rows: 2,
            first, reveal: Some(last),
        }).unwrap();
        first = t.first();
        let edge = first + t.columns() - 1;
        let r = t.rect(last).unwrap();
        assert!(t.rect(0).is_none());
        print!("{},{},{},{},{},{},{},{},{}\0",
            t.count(), first, t.end(), t.columns(), t.rows(), r.x, r.y, r.w, r.h);
        print!("{},{},{},{},{}\0", t.hit(7, 3).unwrap_or(n), t.hit(14, 3).unwrap_or(n),
            t.hit(7, 7).unwrap_or(n), t.hit(19, 11).unwrap_or(n), t.hit(r.x, r.y).unwrap_or(n));
        print!("{},{},{},{}\0", t.step(edge, Key::Right).unwrap_or(n), t.step(edge, Key::Down).unwrap_or(n),
            t.step(last, Key::PageUp).unwrap_or(n), t.step(last, Key::Home).unwrap_or(n));
    }
}
""",
    "mts": """
import { Tidal } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const ui = await Tidal.create(48, 12, wasm);
    const n = 0xffffffff, last = n - 1, records = [];
    let first = 0;
    for (const width of [WIDTHS]) {
        const t = ui.tiles({x: 7, y: 3, width, height: 9}, n, {
            minWidth: 5, minHeight: 2, gapX: 2, gapY: 1, maxColumns: 4, maxRows: 2, first, reveal: last,
        });
        first = t.first;
        const edge = first + t.columns - 1;
        const r = t.rect(last);
        if (!r || t.rect(0) !== null) throw new Error("tile visibility");
        records.push([t.count, first, t.end, t.columns, t.rows, r.x, r.y, r.width, r.height].join(","));
        records.push([t.hit(7, 3), t.hit(14, 3), t.hit(7, 7), t.hit(19, 11), t.hit(r.x, r.y)]
            .map(i => i ?? n).join(","));
        records.push([t.step(edge, "right"), t.step(edge, "down"), t.step(last, "page_up"), t.step(last, "home")]
            .map(i => i ?? n).join(","));
    }
    ui.destroy();
    return records;
}
""",
}


if __name__ == "__main__":
    labels = [f"width {w} {field}" for w in PAGES for field in ("layout", "hits", "steps")]
    with tempfile.TemporaryDirectory(prefix="tile-input-") as tmp:
        source = Path(tmp)
        widths = ", ".join(map(str, PAGES))
        for ext, template in SOURCES.items():
            (source / f"main.{ext}").write_text(template.replace("WIDTHS", widths))
        compare(source, python_client, labels, cpp=True)

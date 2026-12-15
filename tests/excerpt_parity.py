"""Compare match excerpts and painted cells across eight public clients."""
import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Style, Tidal, excerpt


# Inputs are text, absolute UTF-8 hit and cell limit. Expect source, visible
# hit, highlight cells, width and the leading, trailing and full_hit flags.
# None means rejection. Narrow layouts remain successful, even at zero cells.
CASES = {
    "all": ("abcDEFghi", 3, 6, 9, (0, 9, 3, 6, 3, 6, 9, 0, 0, 1)),
    "balanced": ("abcDEFghi", 3, 6, 7, (2, 7, 3, 6, 2, 5, 7, 1, 1, 1)),
    "odd spare": ("abcDEFghi", 3, 6, 6, (2, 6, 3, 6, 2, 5, 6, 1, 1, 1)),
    "both markers": ("abcDEFghi", 3, 6, 5, (3, 6, 3, 6, 1, 4, 5, 1, 1, 1)),
    "one marker": ("abcDEFghi", 3, 6, 4, (3, 6, 3, 6, 1, 4, 4, 1, 0, 1)),
    "no markers": ("abcDEFghi", 3, 6, 3, (3, 6, 3, 6, 0, 3, 3, 0, 0, 1)),
    "partial": ("abcDEFghi", 3, 6, 2, (3, 5, 3, 5, 0, 2, 2, 0, 0, 0)),
    "wide and marker": ("a東京b", 1, 7, 3, (1, 4, 1, 4, 0, 2, 3, 0, 1, 0)),
    "one wide": ("a東京b", 1, 7, 2, (1, 4, 1, 4, 0, 2, 2, 0, 0, 0)),
    "marker only": ("a東京b", 1, 7, 1, (1, 1, 1, 1, 0, 1, 1, 0, 1, 0)),
    "zero cells": ("a東京b", 1, 7, 0, (1, 1, 1, 1, 0, 0, 0, 0, 0, 0)),
    "CRLF and tab": ("a\r\nb\t", 2, 3, 4, (0, 5, 1, 3, 1, 2, 4, 0, 0, 1)),
    "inside conjunct": ("aक्षिb", 7, 10, 3, (1, 13, 1, 13, 0, 3, 3, 0, 0, 1)),
    "inside combining pair": ("e\u0301b", 1, 3, 2, (0, 4, 0, 3, 0, 1, 2, 0, 0, 1)),
    "ZWJ": ("a👩‍💻b", 8, 12, 8192, (0, 13, 1, 12, 1, 3, 4, 0, 0, 1)),
    "flag suffix": ("🇯🇵" * 125 + "!", 1000, 1001, 6, (984, 1001, 1000, 1001, 5, 6, 6, 1, 0, 1)),
    "whole words": ("Use the ramp to the right of the main entrance", 38, 46, 20,
                    (29, 46, 38, 46, 10, 18, 18, 1, 0, 1)),
    "empty match": ("abc", 1, 1, 8, None),
    "backwards": ("abc", 2, 1, 8, None),
    "out of bounds": ("abc", 0, 4, 8, None),
    "split start": ("海", 1, 3, 8, None),
    "split end": ("海", 0, 2, 8, None),
    "invalid limit": ("abc", 0, 1, 8193, None),
}

# Draw at x=1 in eight cells. The source contains a CRLF and an orphan mark
# which would join the arrow if replacements were drawn as a single string.
PAINT = "a\r\n\u0301\t海b"
RECORDS = (*CASES, "painted row and highlight colors")


def python_client(library):
    for name, (text, start, end, limit, expected) in CASES.items():
        try:
            a = excerpt(text, (start, end), limit, library=library)
        except ValueError:
            if expected is not None:
                raise
            yield b"invalid"
            continue
        actual = (a.start, a.end, a.hit_start, a.hit_end, a.highlight_start, a.highlight_end,
                  a.cells, int(a.leading), int(a.trailing), int(a.full_hit))
        if actual != expected:
            raise AssertionError(f"Python {name}: {actual} != {expected}")
        yield ",".join(map(str, actual)).encode()
    with Tidal(8, 1, library=library) as ui:
        result = ui.draw_excerpt(1, 0, PAINT, (6, 9), max_width=14, fg=1, highlight_style=Style(2, 0))
        if result != excerpt(PAINT, (6, 9), 7, library=library):
            raise AssertionError("Painted layout differs from measured layout")
        record = ui.snapshot() + "|" + "".join(str(ui.cell_at(x, 0).fg) for x in range(1, 8))
        if record != " a↵�⇥海b|1111221":
            raise AssertionError(f"Python painter: {record!r}")
        yield record.encode()


SOURCES = {
    "zig": r"""
const std = @import("std");
const ui = @import("tidal");
fn check(text: []const u8, start: usize, end: usize, limit: usize) !void {
    const out = std.io.getStdOut().writer();
    const a = ui.search.excerpt(text, .{.start=start, .end=end}, limit) catch return out.writeAll("invalid\x00");
    try out.print("{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}\x00", .{
        a.start, a.end, a.hit_start, a.hit_end, a.highlight_start, a.highlight_end, a.cells,
        @intFromBool(a.leading), @intFromBool(a.trailing), @intFromBool(a.full_hit),
    });
}
pub fn main() !void {
    INPUTS
    var grid = try ui.Grid.init(std.heap.page_allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const part = try ui.widgets.excerpt(c.view(.{.x=1,.w=14,.h=1}), PAINT, .{.start=6,.end=9}, .{.fg=1}, .{.fg=2});
    if (part.cells != 7) return error.WrongWidth;
    const out = std.io.getStdOut().writer();
    try ui.snapshot.write(&grid, out);
    try out.writeByte('|');
    for (1..8) |x| try out.print("{d}", .{c.get(x, 0).style.fg});
    try out.writeByte(0);
}
""",
    "c": r"""
#include <stdio.h>
#include <string.h>
#include <tidal.h>
static void check(const char *text, uint32_t start, uint32_t end, uint32_t limit) {
    tidal_excerpt_result a;
    if (!tidal_excerpt((const uint8_t *)text, (uint32_t)strlen(text), start, end, limit, &a)) {
        printf("invalid%c", 0);
        return;
    }
    printf("%u,%u,%u,%u,%u,%u,%u,%u,%u,%u%c", a.start, a.end, a.hit_start, a.hit_end,
           a.highlight_start, a.highlight_end, a.cells, a.leading, a.trailing, a.full_hit, 0);
}
int main(void) {
    INPUTS
    tidal_ctx *ui = tidal_create(8, 1);
    const tidal_rect area = {1, 0, 14, 1};
    const tidal_style base = {1, 0, 0}, mark = {2, 0, 0};
    const char text[] = PAINT;
    tidal_excerpt_result part;
    if (!tidal_draw_excerpt(ui, &area, (const uint8_t *)text, sizeof text - 1, 6, 9,
                            &base, &mark, &part) || part.cells != 7) return 1;
    uint8_t row[64];
    uint32_t len = tidal_snapshot(ui, row, sizeof row);
    if (len > sizeof row) return 1;
    fwrite(row, 1, len, stdout);
    putchar('|');
    for (uint32_t x = 1; x < 8; x++) {
        uint32_t cell[14];
        if (!tidal_cell_at(ui, x, 0, cell)) return 1;
        /* Cell words are little-endian. The test colors fit in one byte. */
        printf("%u", (unsigned)((uint8_t *)&cell[11])[0]);
    }
    putchar(0);
    tidal_destroy(ui);
    return 0;
}
""",
    "rs": r"""
use tidal_kit::{excerpt, Error, Rect, Style, Tidal};
fn check(text: &str, start: usize, end: usize, limit: u32) {
    let a = match excerpt(text, start..end, limit) {
        Err(Error::InvalidExcerpt) => { print!("invalid\0"); return; }
        other => other.unwrap(),
    };
    print!("{},{},{},{},{},{},{},{},{},{}\0", a.source.start, a.source.end, a.hit.start, a.hit.end,
           a.highlight.start, a.highlight.end, a.cells, a.leading as u8, a.trailing as u8, a.full_hit as u8);
}
fn main() {
    INPUTS
    let mut ui = Tidal::new(8, 1).unwrap();
    let part = ui.draw_excerpt(Rect::new(1, 0, 14, 1), PAINT, 6..9, Style::new(1, 0), Style::new(2, 0)).unwrap();
    assert_eq!(part.cells, 7);
    print!("{}|", ui.snapshot().unwrap());
    for x in 1..8 { print!("{}", ui.cell_at(x, 0).unwrap().style.fg); }
    print!("\0");
}
""",
    "go": r"""
package main
import "fmt"
import ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
func bit(value bool) int {
    if value { return 1 }
    return 0
}
func check(text string, start, end, limit int) {
    a, err := ui.Excerpt(text, start, end, limit)
    if err == ui.ErrRange { fmt.Print("invalid\x00"); return }
    if err != nil { panic(err) }
    fmt.Printf("%d,%d,%d,%d,%d,%d,%d,%d,%d,%d\x00", a.Start, a.End, a.HitStart, a.HitEnd,
               a.HighlightStart, a.HighlightEnd, a.Cells, bit(a.Leading), bit(a.Trailing), bit(a.FullHit))
}
func main() {
    INPUTS
    screen, err := ui.New(8, 1)
    if err != nil { panic(err) }
    defer screen.Close()
    part, err := screen.DrawExcerpt(ui.Rect{X:1, Width:14, Height:1}, PAINT, 6, 9, ui.Style{FG:1}, ui.Style{FG:2})
    if err != nil || part.Cells != 7 { panic("draw") }
    row, err := screen.Snapshot()
    if err != nil { panic(err) }
    fmt.Print(row, "|")
    for x := 1; x < 8; x++ {
        cell, ok, err := screen.CellAt(x, 0)
        if err != nil || !ok { panic("cell") }
        fmt.Printf("%d", cell.Style.FG)
    }
    fmt.Print("\x00")
}
""",
    "mts": r"""
import { Tidal } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const ui = await Tidal.create(8, 1, wasm);
    const records = [];
    for (const {text, start, end, limit} of [INPUTS]) {
        try {
            const a = ui.excerpt(text, {start, end}, limit);
            records.push([a.start, a.end, a.hitStart, a.hitEnd, a.highlightStart, a.highlightEnd,
                          a.cells, +a.leading, +a.trailing, +a.fullHit].join(","));
        } catch (error) {
            if (!(error instanceof RangeError)) throw error;
            records.push("invalid");
        }
    }
    const part = ui.drawExcerpt(PAINT, {start:6, end:9}, {x:1, width:14, fg:1, highlight:{fg:2}});
    if (part.cells !== 7) throw new Error("draw");
    let row = ui.snapshot() + "|";
    for (let x = 1; x < 8; ++x) row += ui.cellAt(x, 0)?.fg;
    records.push(row);
    ui.destroy();
    return records;
}
""",
}


def inputs(ext):
    for text, start, end, limit, _ in CASES.values():
        literal = json.dumps(text, ensure_ascii=False)
        if ext == "mts":
            yield f"{{text: {literal}, start: {start}, end: {end}, limit: {limit}}},"
        else:
            prefix = "try " if ext == "zig" else ""
            yield f"{prefix}check({literal}, {start}, {end}, {limit});"


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="excerpt-input-") as tmp:
        source = Path(tmp)
        for ext, template in SOURCES.items():
            code = template.replace("INPUTS", "\n    ".join(inputs(ext))).replace("PAINT", json.dumps(PAINT, ensure_ascii=False))
            (source / f"main.{ext}").write_text(code, encoding="utf-8")
        compare(source, python_client, RECORDS, cpp=True)
    print(f"PASS {len(CASES)} excerpts and one highlighted row across eight clients")

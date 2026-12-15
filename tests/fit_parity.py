"""Check grapheme-safe fitting in Zig, C, C++, Rust, Go, Python, JS and strict TS."""
import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Tidal


# Text, limit, reserve an ellipsis, expected source prefix, expected cells.
# No NUL in the fixtures because control_clients uses NUL-delimited records.
MARKS = "e" + "\u0301" * 5
LONG = "x" * 8191
CASES = {
    "empty": ("", 0, True, "", 0),
    "no space": ("海", 0, False, "", 0),
    "marker alone": ("ab", 1, True, "", 0),
    "exact fit": ("A海", 3, True, "A海", 3),
    "wide gap": ("A海", 2, False, "A", 1),
    "wide gap with marker": ("A海", 2, True, "A", 1),
    "without marker": ("A海B", 3, False, "A海", 3),
    "reserve on overflow": ("A海B", 3, True, "A", 1),
    "split conjunct forbidden": ("Aक्षिB", 3, False, "A", 1),
    "whole conjunct": ("Aक्षिB", 4, False, "Aक्षि", 4),
    "conjunct and marker": ("Aक्षिB", 4, True, "A", 1),
    "bounded glyph storage": (MARKS + "!", 2, False, "", 0),
    "whole combining sequence": (MARKS + "!", 3, False, MARKS, 3),
    "original spelling": ("e\u0301éx", 2, False, "e\u0301é", 2),
    "CRLF indivisible": ("a\r\nb", 2, False, "a", 1),
    "CRLF complete": ("a\r\nb", 3, False, "a\r\n", 3),
    "ZWJ family": ("👩‍👩‍👧‍👦海", 3, True, "👩‍👩‍👧‍👦", 2),
    "regional pair": ("🇯🇵🇧🇷!", 3, False, "🇯🇵", 2),
    "voiced kana": ("ｶﾞ海", 2, False, "ｶﾞ", 2),
    "jamo": ("한X", 2, False, "한", 2),
    "preserve leading BOM": ("\ufeffAB", 2, False, "\ufeffA", 2),
    "large limit": (LONG + "海", 8192, True, LONG, 8191),
}


def python_client(library):
    with Tidal(1, 1, library=library) as screen:
        for name, (text, limit, reserve, prefix, cells) in CASES.items():
            clipped = text != prefix
            for source, want in ((text, prefix), (text.encode(), prefix.encode())):
                fit = screen.fit_text(source, limit, ellipsis=reserve)
                if (fit.prefix, fit.cells, fit.clipped) != (want, cells, clipped):
                    raise AssertionError(f"Python {name} ({type(source).__name__}): {fit!r}")
            yield f"{cells},{int(clipped)},".encode() + prefix.encode()


# Output the actual UTF-8 prefix, not just its length. Offsets in the host
# string may count UTF-16 code units or Unicode scalars instead of bytes.
SOURCES = {
    "zig": r"""
const std = @import("std");
const ui = @import("tidal");
fn check(text: []const u8, limit: usize, reserve: bool) !void {
    const fit = ui.grapheme.fit(text, limit, reserve);
    const out = std.io.getStdOut().writer();
    try out.print("{d},{d},{s}\x00", .{fit.cells, @intFromBool(fit.bytes < text.len), text[0..fit.bytes]});
}
pub fn main() !void {
    INPUTS
}
""",
    "c": r"""
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tidal.h>
static void check(const char *text, uint32_t limit, uint32_t reserve) {
    tidal_text_fit fit;
    uint32_t len = (uint32_t)strlen(text);
    if (!tidal_fit_text(text, len, limit, reserve, &fit) || fit.bytes > len) exit(1);
    printf("%u,%d,", fit.cells, fit.bytes < len);
    fwrite(text, 1, fit.bytes, stdout);
    putchar(0);
}
int main(void) {
    INPUTS
    return 0;
}
""",
    "rs": r"""
use tidal_kit::fit_text;
fn check(text: &str, limit: u32, reserve: bool) {
    let fit = fit_text(text, limit, reserve).unwrap();
    print!("{},{},{}\0", fit.cells, fit.clipped as u8, fit.prefix);
}
fn main() {
    INPUTS
}
""",
    "go": r"""
package main
import "fmt"
import ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
func check(text string, limit int, reserve bool) {
    fit, err := ui.FitText(text, limit, reserve)
    if err != nil { panic(err) }
    clipped := 0
    if fit.Clipped { clipped = 1 }
    fmt.Printf("%d,%d,%s\x00", fit.Cells, clipped, fit.Prefix)
}
func main() {
    INPUTS
}
""",
    "mts": r"""
import { Tidal } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const ui = await Tidal.create(1, 1, wasm);
    const records = [];
    for (const {text, limit, ellipsis} of [INPUTS]) {
        const fit = ui.fitText(text, limit, {ellipsis});
        records.push([fit.cells, +fit.clipped, fit.prefix].join(","));
    }
    ui.destroy();
    return records;
}
""",
}


def inputs(ext):
    for text, limit, reserve, _, _ in CASES.values():
        literal = json.dumps(text, ensure_ascii=False)
        if ext == "go":
            # Go rejects a literal BOM anywhere after the start of the file.
            literal = literal.replace("\ufeff", r"\ufeff")
        flag = int(reserve) if ext == "c" else json.dumps(reserve)
        if ext == "mts":
            yield f"{{text: {literal}, limit: {limit}, ellipsis: {flag}}},"
        else:
            start = "try " if ext == "zig" else ""
            yield f"{start}check({literal}, {limit}, {flag});"


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="fit-input-") as tmp:
        source = Path(tmp)
        for ext, template in SOURCES.items():
            data = "\n    ".join(inputs(ext))
            (source / f"main.{ext}").write_text(template.replace("INPUTS", data), encoding="utf-8")
        compare(source, python_client, CASES, cpp=True)
    print(f"PASS {len(CASES)} text fits across eight clients")

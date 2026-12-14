"""Paste palette's exported expressions into seven real clients. Use --prefix zig-out."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from control_clients import ROOT, clients


# Render a button, then return all six colors, including those the button didn't use.
SOURCES = {
    "zig": """
const std = @import("std");
const ui = @import("tidal");
pub fn main() !void {
    const t = THEME;
    var grid = try ui.Grid.init(std.heap.page_allocator, 8, 1);
    defer grid.deinit();
    ui.widgets.button(grid.canvas(), "Save", false, t);
    try std.io.getStdOut().writer().print("{d},{d},{d},{d},{d},{d}",
        .{t.bg, t.fg, t.muted, t.edge, t.accent, t.selected});
}
""",
    "c": """
#include <stdio.h>
#include <tidal.h>
int main(void) {
    tidal_theme t = THEME;
    tidal_ctx *ui = tidal_create(8, 1);
    tidal_rect row = {0, 0, 8, 1};
    if (!ui || !tidal_button(ui, &row, "Save", 4, 0, &t)) return 1;
    tidal_destroy(ui);
    printf("%u,%u,%u,%u,%u,%u", t.bg, t.fg, t.muted, t.edge, t.accent, t.selected);
}
""",
    "go": """
package main
import "fmt"
import "github.com/Aero123421/tidal-kit/bindings/go/v2"
func main() {
    t := THEME
    screen, err := tidal.New(8, 1)
    if err != nil { panic(err) }
    defer screen.Close()
    if err := screen.Button(screen.Area(), "Save", false, t); err != nil { panic(err) }
    fmt.Printf("%d,%d,%d,%d,%d,%d", t.BG, t.FG, t.Muted, t.Edge, t.Accent, t.Selected)
}
""",
    "rs": """
fn main() {
    let t = THEME;
    let mut screen = tidal_kit::Tidal::new(8, 1).unwrap();
    screen.button(screen.area(), "Save", false, t).unwrap();
    print!("{},{},{},{},{},{}", t.bg, t.fg, t.muted, t.edge, t.accent, t.selected);
}
""",
    "mts": """
import { button, Tidal } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const screen = await Tidal.create(8, 1, wasm);
    const theme = THEME;
    screen.draw(button("Save", {id: "save"}), {theme});
    screen.destroy();
    return [[theme.bg, theme.fg, theme.muted, theme.edge, theme.accent, theme.surface].join(",")];
}
""",
    "py": """
from tidal import Theme, Tidal
import sys
t = THEME
with Tidal(8, 1, library=sys.argv[1]) as screen:
    screen.button(0, 0, 8, 1, "Save", theme=t)
print(t.bg, t.fg, t.muted, t.edge, t.accent, t.selected, sep=",", end="")
""",
}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    cli.add_argument("--static", action="store_true")
    args = cli.parse_args()
    prefix = args.prefix.resolve()

    def export(fmt):
        data = subprocess.check_output([prefix / "bin/palette", "--format", fmt],
                                       stdin=subprocess.DEVNULL, timeout=10)
        assert data.endswith(b"\n") and not data.endswith(b"\n\n") and b"\x1b" not in data
        return data[:-1].decode("ascii")

    colors = json.loads(export("json"))
    names = ("bg", "fg", "muted", "edge", "accent", "selected")
    assert tuple(colors) == names and all(re.fullmatch("#[0-9a-f]{6}", c) for c in colors.values())
    expected = ",".join(str(int(c[1:], 16)) for c in colors.values()).encode()
    assert export("css") == ":root {\n" + "".join(f"  --tidal-{n}: {colors[n]};\n" for n in names) + "}"
    with tempfile.TemporaryDirectory(prefix="palette clients ") as tmp:
        work = Path(tmp)
        source = work / "source"
        source.mkdir()
        formats = {"rs": "rust", "mts": "ts", "py": "python"}
        for ext, template in SOURCES.items():
            expression = export(formats.get(ext, ext))
            assert not expression.rstrip().endswith(";")
            if ext == "mts":  # Same expression, both interpreted and compiled by clients().
                assert expression == export("js")
            (source / f"main.{ext}").write_text(template.replace("THEME", expression))
        lib = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
        python = subprocess.check_output([sys.executable, source / "main.py", prefix / "lib" / lib],
                                         env=dict(os.environ, PYTHONPATH=str(ROOT / "bindings/python")), timeout=30)
        assert python == expected, ("Python", python, expected)
        for host, output in clients(work, prefix, args.static, source):
            if host in ("JavaScript", "TypeScript"):
                output = output.removesuffix(b"\0")  # run.mjs delimits records.
            assert output == expected, (host, output, expected)


if __name__ == "__main__":
    main()

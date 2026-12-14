"""Compare native and Wasm color previews through each public binding."""
import argparse
import math
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from control_clients import ROOT, clients

sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import Oklch, Theme, indexed_color


# Each row exercises an independent RGB preview and an OKLCH edit. The last
# two pairs describe the same hue before and after wrapping, inside and
# outside the gamut. Feed the mapped edit into the theme builder as an accent.
CASES = [
    (0x000000, 0.0, 0.1, 0.0),
    (0xffffff, 1.0, 0.0, 720.0),
    (0x808080, 0.58, 0.04, -38.0),
    (0x575757, 0.58, 0.04, 322.0),
    (0x0000ff, 0.65, 0.75, -390.0),
    (0x7cf3b9, 0.65, 0.75, 690.0),
]
FIELDS = "index color roundtrip inGamut mapped bg fg muted edge accent selected l c h maxChroma".split()


def reference(library):
    for rgb, lightness, chroma, hue in CASES:
        p = indexed_color(rgb, library=library)
        x = Oklch.from_rgb(rgb, library=library)
        if x.to_rgb(library=library) != rgb:
            raise AssertionError(f"Python roundtrip failed for {rgb:#08x}")
        edit = Oklch(lightness, chroma, hue)
        mapped = edit.to_rgb(library=library)
        t = Theme.from_colors(0x0f162b, 0xb3c9dc, mapped, high_contrast=True, library=library)
        yield (p.index, p.color, rgb, int(edit.in_gamut(library=library)), mapped,
               t.bg, t.fg, t.muted, t.edge, t.accent, t.selected, x.l, x.c, x.h,
               Oklch.max_chroma(lightness, hue, library=library))


SOURCES = {
    "zig": r"""
const std = @import("std");
const ui = @import("tidal");
const Oklch = ui.color.Oklch;
pub fn main() !void {
    const rows = [_]struct { u32, f64, f64, f64 }{ CASES };
    for (rows) |row| {
        const rgb, const l, const c, const h = row;
        const p = ui.renderer.indexedColor(rgb);
        const x = Oklch.fromRgb(rgb);
        const edit = Oklch{ .l = l, .c = c, .h = h };
        const mapped = edit.toRgb();
        const t = try ui.widgets.Theme.fromColors(0x0f162b, 0xb3c9dc, mapped, .high);
        try std.io.getStdOut().writer().print(
            "{d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d}\n",
            .{p.index, p.color, x.toRgb(), @intFromBool(edit.inGamut()), mapped,
              t.bg, t.fg, t.muted, t.edge, t.accent, t.selected, x.l, x.c, x.h,
              Oklch.maxChroma(l, h)});
    }
}
""",
    "c": r"""
#include <stdio.h>
#include <tidal.h>
int main(void) {
    const struct { uint32_t rgb; double l, c, h; } rows[] = { CASES };
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); ++i) {
        uint32_t p[2];
        double x[3], l = rows[i].l, c = rows[i].c, h = rows[i].h;
        uint32_t mapped = tidal_oklch_to_rgb(l, c, h);
        tidal_theme t;
        if (!tidal_indexed_color(rows[i].rgb, p) ||
            !tidal_oklch_from_rgb(rows[i].rgb, x) ||
            !tidal_theme_from_colors(0x0f162b, 0xb3c9dc, mapped, 1, &t)) return 1;
        printf("%u %u %u %u %u %u %u %u %u %u %u %.17g %.17g %.17g %.17g\n",
               p[0], p[1], tidal_oklch_to_rgb(x[0], x[1], x[2]),
               tidal_oklch_in_gamut(l, c, h), mapped,
               t.bg, t.fg, t.muted, t.edge, t.accent, t.selected,
               x[0], x[1], x[2], tidal_oklch_max_chroma(l, h));
    }
    return 0;
}
""",
    "go": """
package main
import "fmt"
import "github.com/Aero123421/tidal-kit/bindings/go/v2"
func main() {
    rows := []struct { rgb tidal.Color; l, c, h float64 }{ CASES }
    for _, r := range rows {
        index, color, err := tidal.IndexedColor(r.rgb)
        if err != nil { panic(err) }
        x, err := tidal.OKLCHFromRGB(r.rgb)
        if err != nil { panic(err) }
        edit := tidal.OKLCH{L: r.l, C: r.c, H: r.h}
        mapped := edit.RGB()
        t, err := tidal.ThemeFromColors(0x0f162b, 0xb3c9dc, mapped, true)
        if err != nil { panic(err) }
        gamut := 0
        if edit.InGamut() { gamut = 1 }
        fmt.Println(index, color, x.RGB(), gamut, mapped,
            t.BG, t.FG, t.Muted, t.Edge, t.Accent, t.Selected,
            x.L, x.C, x.H, tidal.MaxChroma(r.l, r.h))
    }
}
""",
    "rs": """
use tidal_kit::{Oklch, Theme, indexed_color};
fn main() {
    for (rgb, l, c, h) in [CASES] {
        let p = indexed_color(rgb).unwrap();
        let x = Oklch::from_rgb(rgb).unwrap();
        let edit = Oklch { l, c, h };
        let mapped = edit.to_rgb();
        let t = Theme::from_colors(0x0f162b, 0xb3c9dc, mapped, true).unwrap();
        println!("{} {} {} {} {} {} {} {} {} {} {} {} {} {} {}",
            p.index, p.color, x.to_rgb(), edit.in_gamut() as u8, mapped,
            t.bg, t.fg, t.muted, t.edge, t.accent, t.selected, x.l, x.c, x.h,
            Oklch::max_chroma(l, h));
    }
}
""",
    "mts": r"""
import { Tidal } from "tidal-kit";
export async function run(wasm = new Uint8Array()) {
    const ui = await Tidal.create(1, 1, wasm);
    const rows = [CASES].map(([rgb, l, c, h]) => {
        const p = ui.indexedColor(rgb);
        const x = ui.oklchFromRGB(rgb);
        const mapped = ui.oklchToRGB({l, c, h});
        const t = ui.themeFromColors({
            bg: 0x0f162b, fg: 0xb3c9dc, accent: mapped, highContrast: true
        });
        return [p.index, p.color, ui.oklchToRGB(x), Number(ui.oklchInGamut({l, c, h})), mapped,
                t.bg, t.fg, t.muted, t.edge, t.accent, t.surface, x.l, x.c, x.h,
                ui.oklchMaxChroma(l, h)].join(" ");
    });
    ui.destroy();
    return [rows.join("\n")];
}
""",
}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    cli.add_argument("--static", action="store_true")
    args = cli.parse_args()
    prefix = args.prefix.resolve()
    # ctypes always uses the shared library, even for static client comparisons.
    lib = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    expected = list(reference(prefix / "lib" / lib))
    with tempfile.TemporaryDirectory(prefix="tidal-color-") as tmp:
        work = Path(tmp)
        source = work / "source"
        source.mkdir()
        for ext, template in SOURCES.items():
            left, right = {"zig": (".{", "}"), "rs": ("(", ")"),
                           "mts": ("[", "]")}.get(ext, ("{", "}"))
            rows = ", ".join(left + ", ".join(map(str, case)) + right for case in CASES)
            (source / f"main.{ext}").write_text(template.replace("CASES", rows))
        for host, output in clients(work, prefix, args.static, source, cpp=True):
            lines = output.removesuffix(b"\0").splitlines()
            if len(lines) != len(CASES):
                raise AssertionError(f"{host} returned {len(lines)} rows for {len(CASES)} cases")
            for case, row, line in zip(CASES, expected, lines):
                values = line.split()
                if len(values) != len(FIELDS) or len(row) != len(FIELDS):
                    raise AssertionError(f"{host} {case}: malformed row {line!r}")
                for field, want, raw in zip(FIELDS, row, values):
                    if isinstance(want, float):
                        matches = math.isclose(float(raw), want, rel_tol=1e-10, abs_tol=1e-10)
                    else:
                        matches = int(raw) == want
                    if not matches:
                        raise AssertionError(f"{host} {case} {field}: {raw!r} vs Python {want}")


if __name__ == "__main__":
    main()

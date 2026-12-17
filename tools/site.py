"""Build the static website from a checkout, including the local Zig renderer."""
import argparse
from pathlib import Path
from shutil import copyfile

ROOT = Path(__file__).resolve().parents[1]


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        raise ValueError("Choose an empty website directory")
    for name in ("index.html", "style.css", "main.js", "examples.js", "mark.svg"):
        copyfile(ROOT / "site" / name, out / name)
    runtime = out / "runtime"
    runtime.mkdir()
    for name in ("index.js", "abi.js", "input.js", "batch.js", "picker.js",
                 "data-grid.js", "text-area.js", "diff-view.js", "tidal.wasm",
                 "LICENSE", "NOTICE", "LICENSE-Inter.txt"):
        copyfile(ROOT / "bindings/js" / name, runtime / name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    build(parser.parse_args().out)

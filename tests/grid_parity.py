"""Compare seven public data grid clients without a TTY or network.

Use --prefix zig-out or --prefix dist/linux-x64. With --static, C, Go and
Rust link archives. Python still loads the shared library. Provide tsc on
PATH, set TSC to its path, or install the React binding's development tools.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(ROOT / "bindings/python"))
from review_parity import stage
from tidal import Attr, DataGrid, KeyEvent, MouseEvent, Theme, Tidal

ROWS = 0xFFFFFFFF
FRAMES = ("wide", "frozen", "one cell")
RECORDS = [f"{frame} {kind}" for frame in FRAMES for kind in ("callbacks", "text", "ANSI")]


def python_client(library):
    """Check literal geometry and cells before comparing style output."""
    body = "  7  ┃海e\u0301   │  π  │  42"
    cases = [
        (24, 5, range(3), [0, 1, 2, 3],
         [" " * 24, "  ID ╥Name  ┬Type ┬   N ", body + "┃", body + "│", body + "│"]),
        (11, 5, range(ROWS - 3, ROWS), [0, 3],
         [" " * 11, "  ID ╥ N ↑ ", "  7  ┃  42│", "  7  ┃  42│", "  7  ┃  42┃"]),
        (3, 2, range(ROWS - 1, ROWS), [3], ["   ", "  …"]),
    ]
    with Tidal(24, 5, library=library) as ui, DataGrid(
            ROWS, [3, 6, 5, 4], frozen=1, library=library) as grid:
        for w, h, rows, columns, lines in cases:
            ui.resize(w, h)
            visits = []

            def cell(row, col):
                visits.append((row, col))
                return ("7", "海e\u0301", "π", "42")[col]

            frame = grid.draw(ui, ["ID", "Name", "Type", "N"], cell, 2, 1, 80, 12,
                              alignments=["left", "left", "center", "right"], focused=w != 11, theme=Theme.DUSK)
            assert visits == [(r, c) for r in rows for c in columns], (w, visits)
            assert frame.rows == rows and [s.column for s in frame.spans] == columns
            assert frame.frozen == int(w != 3)
            assert ui.snapshot() == "\n".join(lines), repr(ui.snapshot())
            if w == 11:
                assert ui.cell_at(2, 2).attrs == Attr.UNDERLINE
                assert ui.cell_at(9, 4).attrs == Attr.UNDERLINE | Attr.BOLD
            else:
                assert ui.cell_at(2, frame.body.y).attrs == Attr.REVERSE | Attr.BOLD
            yield "".join(f"{r}:{c} " for r, c in visits).encode()
            yield ui.snapshot().encode()
            ansi = ui.render()
            assert b"38;2;" in ansi and b"48;2;" in ansi
            yield ansi
            if w == 24:
                sort = grid.handle(MouseEvent("left", "press", 19, 1))
                assert (sort.kind, sort.column, sort.order) == ("sort", 3, "ascending")
                grid.set_sort(sort.column, sort.order)
                grid.handle(MouseEvent("left", "press", 2, 2))
                assert grid.handle(KeyEvent("enter")).kind == "ignored"
                grid.select(0, 0)
                grid.handle(KeyEvent("end", ctrl=True, shift=True))
                assert grid.state.selection == (range(ROWS), range(4))
        hit = grid.handle(KeyEvent("enter"))
        assert (hit.kind, hit.row, hit.column) == ("activate", ROWS - 1, 3)


def clients(work, prefix, static):
    app = work / "app"
    lib = stage(prefix, work / "sdk", static)
    shutil.copytree(ROOT / "tests/grid", app)
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off",
               GOWORK="off", GOENV="off", GOSUMDB="off", CARGO_TARGET_DIR=str(work / "target"))
    for name in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH",
                 "TIDAL_LIB_DIR", "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(name, None)
    loader = "DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"
    env[loader] = str(lib) + (os.pathsep + env[loader] if env.get(loader) else "")

    def run(*args):
        return subprocess.check_output(args, cwd=app, env=env, stdin=subprocess.DEVNULL, timeout=180)

    # Run identical, JS-compatible client code once directly and once after
    # strict compilation against the published tidal-kit declarations.
    (app / "node_modules").mkdir()
    (app / "node_modules/tidal-kit").symlink_to(ROOT / "bindings/js", target_is_directory=True)
    wasm = prefix / "lib/tidal.wasm"
    if not wasm.exists():
        wasm = ROOT / "bindings/js/tidal.wasm"
    shutil.copyfile(app / "main.mts", app / "main.mjs")
    yield "JavaScript", run("node", "run.mjs", "./main.mjs", wasm)
    tsc = (shutil.which(os.environ.get("TSC", "tsc"))
           or ROOT / "bindings/react/node_modules/.bin/tsc")
    if not Path(tsc).is_file():
        raise SystemExit("TypeScript compiler not found. Set TSC to the path to tsc.")
    # tsc prints diagnostics to stdout, separate from client output.
    subprocess.run([Path(tsc).resolve(), "main.mts", "--strict", "--module", "NodeNext",
                    "--target", "ES2022", "--lib", "ES2022", "--outDir", "compiled"],
                   cwd=app, env=env, check=True, timeout=180)
    yield "TypeScript", run("node", "run.mjs", "./compiled/main.mjs", wasm)

    run("zig", "build-exe", "-j1", "--dep", "tidal", "-Mroot=main.zig",
        "-Mtidal=../sdk/src/root.zig", "-femit-bin=zig-grid")
    yield "Zig", run("./zig-grid")
    run("cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-I../sdk/include",
        "main.c", f"-L{lib}", "-ltidal_static" if static else "-ltidal", "-o", "c-grid")
    yield "C", run("./c-grid")
    tags = ["-tags", "tidal_static"] if static else []
    yield "Go", run("go", "run", "-buildvcs=false", *tags, "main.go")
    features = ["--features", "tidal-kit/static"] if static else []
    yield "Rust", run("cargo", "run", "--quiet", "--offline", *features)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    cli.add_argument("--static", action="store_true")
    args = cli.parse_args()
    prefix = args.prefix.resolve()
    library = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    expected = list(python_client(prefix / "lib" / library))
    with tempfile.TemporaryDirectory(prefix="tidal-grid-") as tmp:
        for name, data in clients(Path(tmp), prefix, args.static):
            actual = data.split(b"\0")
            if len(actual) != len(RECORDS) + 1 or actual.pop():
                raise AssertionError(f"{name} returned malformed output ({len(data)} bytes)")
            for record, want, got in zip(RECORDS, expected, actual):
                if want != got:
                    pos = next((i for i, (a, b) in enumerate(zip(want, got)) if a != b),
                               min(len(want), len(got)))
                    raise AssertionError(f"{name} {record} byte {pos}: {got[pos:pos+48]!r} "
                                         f"vs Python {want[pos:pos+48]!r}")
    print("PASS Zig, C, Rust, Go, Python, JS and compiled TS: matching grid callbacks, text and ANSI")


if __name__ == "__main__":
    main()

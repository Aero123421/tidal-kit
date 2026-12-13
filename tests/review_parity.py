"""Compare Zig, Rust and Go command palette, diff and chart snapshots without a terminal."""
import argparse
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TARGET = {
    ("Linux", "x86_64"): "linux-x64",
    ("Linux", "aarch64"): "linux-arm64",
    ("Darwin", "arm64"): "macos-arm64",
}


def stage(prefix, sdk, static):
    # Full SDKs supply everything. A Zig build prefix supplies only native files.
    if (prefix / "src").is_dir() or (prefix / "bindings").is_dir():
        source = prefix
        prefix = source / "dist" / TARGET[platform.system(), platform.machine()]
    else:
        source = ROOT
    native = sdk / "zig-out/lib"
    native.mkdir(parents=True)
    shared = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    lib = "libtidal_static.a" if static else shared
    shutil.copyfile(prefix / "lib" / lib, native / lib)
    header = Path("include/tidal.h")
    (sdk / "include").mkdir()
    shutil.copyfile(prefix / header, sdk / header)
    if (sdk / header).read_bytes() != (source / header).read_bytes():
        raise AssertionError("SDK header and selected library prefix disagree")
    shutil.copytree(source / "src", sdk / "src")
    for pattern in ("bindings/go/*.go", "bindings/go/go.mod", "bindings/rust/Cargo.toml",
                    "bindings/rust/build.rs", "bindings/rust/src/*.rs"):
        for path in source.glob(pattern):
            target = sdk / path.relative_to(source)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, target)
    return native


def run_clients(prefix, work, static):
    sdk = work / "sdk"
    native = stage(prefix, sdk, static)
    app = work / "app"
    shutil.copytree(ROOT / "tests/review_widgets", app)
    (app / "Cargo.toml").write_text("""[package]
name = "review"
version = "0.1.0"
edition = "2021"
[[bin]]
name = "review"
path = "main.rs"
[dependencies]
tidal-kit = { path = "../sdk/bindings/rust" }
""")
    (app / "go.mod").write_text("""module example.invalid/review
go 1.20
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ../sdk/bindings/go
""")
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off",
               GOWORK="off", GOENV="off", GOSUMDB="off", CARGO_TARGET_DIR=str(work / "target"))
    for key in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH",
                "TIDAL_LIB_DIR", "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(key, None)
    features = ["--features", "tidal-kit/static"] if static else []
    tags = ["-tags", "tidal_static"] if static else []
    for cmd in (["zig", "build-exe", "--dep", "tidal", "-Mroot=main.zig",
                 "-Mtidal=../sdk/src/root.zig", "-femit-bin=zig-review"],
                ["cargo", "build", "--offline", *features],
                ["go", "build", "-buildvcs=false", *tags, "-o", "go-review", "main.go"]):
        subprocess.run(cmd, cwd=app, env=env, check=True, timeout=180)
    for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH"):
        env.pop(key, None)
    if static:
        shutil.rmtree(sdk)
    else:
        env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = str(native)
    for exe in (app / "zig-review", work / "target/debug/review", app / "go-review"):
        yield subprocess.check_output([exe], cwd=app, env=env, stdin=subprocess.DEVNULL, timeout=30)


def compare(zig, rust, go):
    # Each frame is its plain grid, NUL, the ANSI delta, NUL. Check
    # emitted color as well as text, including incremental repaints.
    chunks = zig.split(b"\0")
    if len(chunks) != 2 * 18 + 1 or chunks[-1]:
        raise AssertionError("Expected 18 text and ANSI frame pairs")
    for name, actual in (("Rust", rust), ("Go", go)):
        if actual == zig:
            continue
        for i, (a, b) in enumerate(zip(chunks, actual.split(b"\0"))):
            if a != b:
                offset = next((j for j, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
                kind = "ANSI" if i % 2 else "text"
                raise AssertionError(
                    f"{name} {kind} frame {i // 2 + 1}, byte {offset}: "
                    f"Zig {a[offset:offset+64]!r}, {name} {b[offset:offset+64]!r}")
        raise AssertionError(f"{name} emitted {len(actual)} bytes, expected {len(zig)}")

    deltas = chunks[1::2]
    if b"38;2;" not in deltas[-2] or b"48;2;" not in deltas[-2]:
        raise AssertionError("Missing RGB foreground or background in the chart")
    if not 0 < len(deltas[13]) < len(deltas[12]):
        raise AssertionError("Switching sides should repaint only part of the Dusk pane")
    # Independently verify content so three identical empty frames cannot pass.
    rows = b"".join(chunks[::2]).decode("utf-8").split("\n")

    def frame(height, *expected):
        lines = rows[:height]
        del rows[:height]
        content = "\n".join(lines)
        for text in expected:
            if text not in content:
                raise AssertionError(f"Expected {text!r} in frame\n{content}")
        return lines

    frame(6, "éq", ">!Delete 海", "Read only")
    frame(2, "> Revi")
    frame(6, "> Review 👩‍💻", "Ctrl+R")
    frame(6, "Input rejected")
    frame(6, "Search commands", "> Open")

    frame(10, "Hunk 1/2", "東京.txt", "new 👩‍💻")
    split = frame(10, "extra")
    if not any("old 海" in row and "│>" in row and "new 👩‍💻" in row for row in split):
        raise AssertionError(f"Replacement lines were not paired: {split!r}")
    narrow = frame(10, "old 海", "new 👩‍💻")
    if any("│" in row for row in narrow):
        raise AssertionError("71 columns should fall back to unified lines")
    frame(1, "+")
    hit = frame(10, "│", "茶")
    if not any("old 海" in row and "│>" in row and "new 👩‍💻" in row and row.count(">") == 1
               for row in hit):
        raise AssertionError(f"Search should mark only the matching side: {hit!r}")
    if frame(10, "│", "café") != split:
        raise AssertionError("Resize changed the restored split view")
    frame(10, "Hunk 2/2", "> @@ -20 +21 @@")

    for side in (0, 1):
        paired = frame(10, "Hunk 1/2")[3].split("│")
        if (len(paired) != 2 or "old 海" not in paired[0] or "new 👩‍💻" not in paired[1]
                or not paired[side].startswith(">") or ">" in paired[1 - side]):
            raise AssertionError(f"Pointer should mark only pane {side}: {paired!r}")
    frame(10, "Hunk 2/2", "> @@ -20 +21 @@", "│")
    unified = frame(10, "Hunk 1/2", "> @@ -1,2 +1,3 @@", "new 👩‍💻")
    if any("│" in row for row in unified):
        raise AssertionError("Dusk overview jump lost the narrow layout")

    wide = frame(10, "█", "─")
    if wide[6][5] != "◆" or wide[6][9] != "x" or wide[6][13] != "·":
        raise AssertionError(f"Unexpected chart markers: {wide[6]!r}")
    grouped = frame(10, "▀")
    if grouped[5] != "◆x·":
        raise AssertionError(f"Unexpected grouped axis: {grouped[5]!r}")
    if rows != [""]:
        raise AssertionError("Unexpected row count or missing final newline")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", type=Path, default=ROOT / "zig-out",
                     help="full extracted SDK root or native build prefix")
    cli.add_argument("--static", action="store_true", help="link Rust and Go with the SDK archive")
    args = cli.parse_args()
    with tempfile.TemporaryDirectory(prefix="tidal review ") as tmp:
        compare(*run_clients(args.prefix.resolve(), Path(tmp), args.static))
    print("Zig, Rust and Go match in text and RGB ANSI across 18 command palette, diff and chart frames")

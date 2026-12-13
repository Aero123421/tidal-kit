"""Compare one raster scene, 12 cell placements and idle redraws via public APIs.

Use --prefix zig-out or --prefix dist/linux-x64. With --static, C, Rust and Go
link archives. Python still loads shared libraries. No network or TTY required.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CLIENTS = ROOT / "tests/image_parity"
sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import PixelSurface, Tidal

FITS = ("contain", "stretch", "cover")
MODES = ("quadrants", "half", "mono", "auto")
RGB_LEN = 13 * 7 * 3


def python_client(lib):
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    with PixelSurface(13, 7, library=lib / ("libtidal_pixels" + suffix)) as p:
        p.gradient(0, 0, 13, 7, 0x123456, 0x341142)
        with p.clip(2, 1, 9, 5):
            p.rect(0, 2, 8, 5, 0x20cf95, radius=2, alpha=170)
            p.line(1, 6, 10, 0, 0xffcc66, thickness=1.5, alpha=204)
        p.circle(10, 4, 2, 0x759bff, alpha=180)
        p.pixel(12, 0, 0xff0099)
        rgb = p.rgb()
        result = {"RGB": rgb}
        # The requested 12×7 cells are clipped to 8×4 before fitting.
        area = (2, 1, 12, 7)
        for fit in FITS:
            for mode in MODES:
                with Tidal(10, 5, library=lib / ("libtidal" + suffix)) as ui:
                    if mode == "auto":
                        ui.set_mode("mono")
                    opts = dict(fit=fit, mode="quadrants" if mode == "auto" else mode,
                                background=0x345678)
                    p.draw_to(ui, *area, **opts)
                    result[f"{fit}/{mode} snapshot"] = ui.snapshot().encode()
                    result[f"{fit}/{mode} ANSI"] = ui.render()
                    ui.draw_rgb(rgb, 13, 7, *area, **opts)
                    if ui.render():
                        raise AssertionError(f"Python {fit}/{mode} unexpectedly repainted")
    return result


def clients(prefix, static, work):
    lib = prefix / "lib"
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off",
               GOWORK="off", GOENV="off", GOSUMDB="off", TIDAL_LIB_DIR=str(lib),
               CARGO_TARGET_DIR=str(work / "target"), CARGO_INCREMENTAL="0")
    loader = "DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"
    env[loader] = str(lib) + (os.pathsep + env[loader] if env.get(loader) else "")
    for key in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH",
                "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(key, None)

    def run(*args, cwd=ROOT):
        return subprocess.check_output(args, cwd=cwd, env=env, stdin=subprocess.DEVNULL, timeout=180)

    run("zig", "build-exe", "--dep", "tidal", f"-Mroot={CLIENTS}/main.zig",
        "-Mtidal=src/root.zig", f"-femit-bin={work}/zig-client")
    yield "Zig", run(work / "zig-client")

    links = ("-ltidal_static", "-ltidal_pixels_static") if static else ("-ltidal", "-ltidal_pixels")
    run("cc", "-std=c11", "-Wall", "-Wextra", "-Werror", f"-I{prefix}/include",
        CLIENTS / "main.c", f"-L{lib}", *links, "-o", work / "c-client")
    yield "C", run(work / "c-client")

    # Native distributions ship pixel.wasm alongside the libraries. Core
    # Wasm comes from the JS package when the prefix omits it.
    core = lib / "tidal.wasm"
    if not core.exists():
        core = ROOT / "bindings/js/tidal.wasm"
    yield "JS/Wasm", run("node", CLIENTS / "main.mjs", core, lib / "pixel.wasm")

    # Isolate the bindings from any other SDK libraries in the checkout.
    (work / "zig-out").symlink_to(prefix, target_is_directory=True)
    (work / "include").symlink_to(prefix / "include", target_is_directory=True)
    go = work / "bindings/go"
    shutil.copytree(ROOT / "bindings/go", go, ignore=shutil.ignore_patterns("cmd", "*_test.go"))
    tags = "tidal_pixels,tidal_static" if static else "tidal_pixels"
    yield "Go", run("go", "run", "-buildvcs=false", "-tags", tags, CLIENTS / "main.go", cwd=go)

    (work / "tidal").symlink_to(ROOT / "bindings/rust", target_is_directory=True)
    (work / "src").mkdir()
    shutil.copyfile(CLIENTS / "main.rs", work / "src/main.rs")
    (work / "Cargo.toml").write_text("""[package]
name = "image-parity"
version = "0.1.0"
edition = "2021"
[dependencies]
tidal-kit = { path = "tidal", features = ["pixels"] }
""")
    flags = ["--features", "tidal-kit/static"] if static else []
    yield "Rust", run("cargo", "run", "--offline", "--quiet", *flags, cwd=work)


def compare(name, data, expected):
    # Each fixture emits raw RGB, then NUL-terminated UTF-8 snapshots and ANSI
    # frames in the same order as python_client. Neither text format uses NUL.
    records = [data[:RGB_LEN], *data[RGB_LEN:].split(b"\0")]
    if len(records) != len(expected) + 1 or records.pop():
        raise AssertionError(f"{name} malformed output ({len(data)} bytes)")
    for (label, want), got in zip(expected.items(), records):
        if got != want:
            at = next((i for i, (a, b) in enumerate(zip(want, got)) if a != b),
                      min(len(want), len(got)))
            raise AssertionError(f"{name} {label} differs at byte {at}: "
                                 f"{got[at:at+20]!r} vs Python {want[at:at+20]!r}")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    cli.add_argument("--static", action="store_true")
    args = cli.parse_args()
    prefix = args.prefix.resolve()
    expected = python_client(prefix / "lib")
    # Catch shared regressions, including an accidental no-op or ignored fit.
    rgb = expected["RGB"]
    assert len(rgb) == RGB_LEN and rgb[:3] == b"\x12\x34\x56" and rgb[36:39] == b"\xff\0\x99"
    assert len({expected[f"{fit}/mono snapshot"] for fit in FITS}) == len(FITS)
    # Contain pads above and below the landscape source. Cover crops its sides.
    assert expected["contain/mono snapshot"].splitlines()[1] == b"  --------"
    assert expected["cover/mono snapshot"].splitlines()[1] == b"  ...--=-:"
    assert "▗".encode() in expected["stretch/quadrants snapshot"]
    for fit in FITS:
        assert expected[f"{fit}/auto snapshot"] == expected[f"{fit}/mono snapshot"]
        assert expected[f"{fit}/half snapshot"] == (" " * 10 + ("\n  " + "▀" * 8) * 4).encode()
        for mode in MODES:
            assert expected[f"{fit}/{mode} snapshot"].startswith(b"          \n  ")
            ansi = expected[f"{fit}/{mode} ANSI"]
            assert ansi.startswith(b"\x1b[") and b"\x1b_G" not in ansi
    with tempfile.TemporaryDirectory(prefix="tidal-parity-") as tmp:
        for name, data in clients(prefix, args.static, Path(tmp)):
            compare(name, data, expected)
    print("PASS Zig, C, JS/Wasm, Python, Go and Rust: identical RGB, 12 snapshots, ANSI and idle redraws")


if __name__ == "__main__":
    main()

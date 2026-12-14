"""Compare gradients, paths, traces, hits, text metrics, atlas RGB, PNG and 12 cell placements via public APIs.

Use --prefix zig-out or --prefix dist/linux-x64. With --static, C, C++, Rust and Go
link archives. Python still loads shared libraries. No network or TTY required.
"""
import argparse
from hashlib import sha256
import math
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CLIENTS = ROOT / "tests/image_parity"
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from png_reference import decode_rgb
from tidal import (Brush, FillRule, Gradient, GradientStop, ImageViewport, MouseEvent,
                   MousePixel, PathCommand as P, PixelSurface, Sampling, Tidal, Transform, VectorPath)

FITS = ("contain", "stretch", "cover")
MODES = ("quadrants", "half", "mono", "auto")
RGB_LEN = 13 * 7 * 3
PATH_LEN = 48 * 32 * 3
VIEW_LEN = 50 * 26 * 3
ATLAS_HASH = "fb6065034aa3b2c3d658a52031b2fe16ac9b779c9eb74d5515efadaef545999b"
TRACE_HASH = "c937f5ec68523fa9d8f8fe1a00db3650afc02d2c54e6e1fc8bcdd10a504282d8"
VIEW_HASH = "616000cddaff8a4ce1f09e950e481f2d22b90935c6b8a4985d65cf853f64e0eb"
PATH_HASH = "094569f334080fb6902f19cc2ab855c3368dbd0306baf267a2c2772b52e0436f"
GRADIENT_HASH = "eacede2ee5aba60398d1d375f588f91744b3b399bc5cc654ffabce2e275fc4ec"
# Exact RGBA samples, in order of the five device coordinates in gradient_scene.
GRADIENT_SAMPLES = bytes.fromhex(
    "123456ff 34dda0f0 6a4664e0 123456ff 6a4664e0 "  # repeat, including negative projection
    "123456ff 34dda0f0 34dda078 34dda078 34dda078 "  # reflect across the radius
    "123456ff 123456ff 34dda0f0 34dda078 123456ff"   # clockwise from the positive x axis
)
# Width, height, then even-odd, non-zero and stroke hit results.
PATH_META = bytes((48, 32, 0, 1, 1))
# Send the same portable one-glyph atlas to every process on stdin.
# The 3×2 mask overhangs by one pixel and advances 8.25 pixels at size 16.
MASK = bytes((255, 128, 0, 0, 64, 255))
ATLAS = struct.pack("<4sHHIIHHhhHH", b"TKA1", 0, 1, ord("海"), 28, 3, 2, -1, 2, 528, 16) + MASK


def atlas_scene(library):
    with PixelSurface(48, 54, library=library) as p:
        p.clear(0)
        p.set_atlas(ATLAS)
        glyph = p.metrics("海", size=16)
        assert (glyph.advance, glyph.left, glyph.top, glyph.right, glyph.bottom) == (8.25, -1, 2, 2, 4)

        # A fallback, a built-in glyph and a missing scalar. Only the first
        # line has the matching size and an attached atlas.
        label = "海g月"
        metrics = bytearray()
        for row, size in enumerate((16, 15, 16)):
            if row == 2:
                p.clear_atlas()
            style = dict(size=size, bold=True, tracking=0.375)
            m = p.metrics(label, **style)
            assert (m.fallback, m.missing) == ((1, 1) if row == 0 else (0, 2))
            assert math.isclose(m.baseline, size * 0.864, abs_tol=1e-5)
            # A descender keeps bottom distinct from baseline in the packed fields.
            if row == 0:
                assert (m.advance, m.left, m.top, m.right) == (30.5, -1, 2, 29.25)
                assert math.isclose(m.bottom - m.baseline, 3.4375, abs_tol=1e-5)
            assert p.measure(label, **style) == m.advance
            advance = p.text(2, row * 18, label, 0xffffff, **style)
            assert advance == m.advance
            metrics.extend(struct.pack("<6f2I", m.advance, m.baseline, m.left, m.top,
                                       m.right, m.bottom, m.fallback, m.missing))

        # Clearing the atlas must leave the first row's mask intact.
        for i, coverage in enumerate(MASK):
            assert p.color_at(1 + i % 3, 2 + i // 3) == 0x010101 * coverage
        return {"text metrics": bytes(metrics), "atlas RGB": p.rgb()}


def gradient_scene(p, path, transform, library):
    # The second 0.5 stop wins at the hard edge. The final transparent red
    # must not tint the green as its alpha falls to zero.
    stops = [GradientStop(0, 0x123456, 255), GradientStop(0.5, 0xd34e73, 192),
             GradientStop(0.5, 0x34dda0, 240), GradientStop(1, 0xff0022, 0)]
    modes = (("linear", "repeat"), ("radial", "reflect"), ("sweep", "pad"))
    paints = [Gradient((20, 14), (28, 14), stops, kind=k, spread=s) for k, s in modes]
    samples = bytearray()
    for paint in paints:
        for x, y in ((20, 14), (24, 14), (14, 14), (20, 4), (30, 14)):
            color, alpha = paint.sample(x, y, library=library)
            samples.extend(color.to_bytes(3, "big"))
            samples.append(alpha)

    background = 0x0e1624
    p.clear(background)
    with p.clip(10, 3, 29, 19):
        p.paint_rect(2, 4, 34, 23, paints[0], radius=7, alpha=205)
        p.fill_gradient(path, paints[1], transform=transform, rule=FillRule.NON_ZERO, alpha=183)
        p.stroke_gradient(path, paints[2], transform=transform, width=2.25, alpha=229)
    # Adjacent pixels straddle the left and lower clip edges. The upper
    # right corner lies inside the clip but outside the rounded rectangle.
    assert p.color_at(9, 12) == background != p.color_at(10, 12)
    assert p.color_at(20, 22) == background != p.color_at(20, 21)
    assert p.color_at(35, 4) == background

    # A negative quarter turn runs upward from the right. After closing
    # the sector the off-axis ellipse must start its own contour.
    commands = [P.arc(39, 23, 6, 6, 0, -math.pi / 2), P.line(39, 23), P.close(),
                P.arc(35, 27, 10, 3, 0.25, 4.25), P.close()]
    with VectorPath(commands, tolerance=0.125, library=library) as arcs:
        assert arcs.bounds() == (25, 17, 45, 30)
        assert arcs.contains(41, 20) and not arcs.contains(41, 26)
        assert arcs.contains(35, 27) and not arcs.contains(37, 20)
        p.fill_gradient(arcs, paints[2], alpha=199)
        p.stroke_path(arcs, 0xffda86, width=1.25, alpha=231)
        assert p.color_at(41, 20) != background and p.color_at(35, 27) != background
    # Export always captures the complete surface, even inside a draw clip.
    with p.clip(3, 4, 5, 6):
        png = p.encode_png()
    return {"gradient samples": bytes(samples), "gradient RGB": p.rgb(), "gradient PNG": png}


def path_scene(library):
    commands = [P.move(3, 3), P.line(17, 3), P.quadratic(23, 4, 19, 13),
                P.cubic(17, 18, 2, 19, 3, 3), P.close(),
                P.move(7, 7), P.line(11, 7), P.line(11, 10), P.line(7, 10), P.close()]
    t = Transform().scale(1.5, 1.25).translate(4, 2)
    with VectorPath(commands, tolerance=0.125, library=library) as path, \
            PixelSurface(48, 32, library=library) as p:
        p.clear(0x172330)
        p.fill_path(path, 0x64ced3, transform=t, alpha=178)
        p.stroke_path(path, 0xffdf97, transform=t, width=1.75, alpha=211)
        b = path.bounds(transform=t, stroke_width=1.5)
        assert b.min_y == 5 and b.contains(19, 5)
        n = path.nearest(19, 2.75, transform=t)
        assert (n.x, n.y, n.distance, n.t, n.segment) == (19, 5.75, 3, 0.5, 0)
        flip = Transform().scale(2, -4).translate(8, 12)
        assert flip.vector(3, 5, library=library) == (6, -20)
        assert flip.inverse(library=library).point(14, -8, library=library) == (3, 5)
        meta = bytes((p.width, p.height, path.contains(17, 12, transform=t),
                      path.contains(17, 12, transform=t, rule=FillRule.NON_ZERO),
                      path.contains_stroke(9, 6, transform=t, width=1.75)))
        view = ImageViewport(48, 32, 20, 20, library=library)
        with PixelSurface(50, 26, library=library) as dest:
            dest.clear(0x03172f)
            assert view.pixel_at(2, 1) is None and view.pixel_at(10, 10) == (24, 16)
            dest.draw_view(p, view, 1, 2)
            view.zoom_at(4, 10, 10)
            view.drag(2.5, -1.25)
            view.resize(22, 18)
            assert view.pixel_at(11, 9) == (22, 16)
            dest.draw_view(p, view, 24, 1, sampling=Sampling.NEAREST, alpha=221)
            with dest.clip(42, 15, 7, 9):
                dest.draw_view(p, view, 39, 13, sampling=Sampling.LINEAR, alpha=197)
            result = {"path metadata": meta, "path RGB": p.rgb(), "viewport RGB": dest.rgb()}
        result.update(gradient_scene(p, path, t, library))
        return result


def trace_scene(core, pixels):
    # Sparse lane with an isolated point and a segment crossing the full extent.
    # Dense lane with one-sample spikes, an interior gap and an outer clip.
    sparse = [0, 7, float("nan"), 4, float("inf"), -2, 9]
    dense = [1] * 97
    dense[6], dense[81], dense[96] = 7, 6, 0
    dense[32:58] = [float("nan")] * 26
    points = bytearray()
    with PixelSurface(36, 27, library=pixels) as p, Tidal(4, 1, library=core) as ui:
        p.clear(0x07101f)
        try:
            p.trace(sparse, 2, 1, 32, 11, extent=(0, 7), thickness=17)
        except ValueError:
            pass
        else:
            raise AssertionError("Invalid stroke accepted")
        top = p.trace(sparse, 2, 1, 32, 11, extent=(0, 7), columns=4)
        with p.clip(2, 15, 25, 11):
            bottom = p.trace(dense, 2, 15, 28, 11, extent=(0, 7), columns=4,
                             thickness=2.25, color=0xe68047, alpha=183)

        # A click at a projected point must select its source bucket, including
        # the extra pixel belonging to the right half of an odd-width cell.
        brush = Brush(library=core)
        for values, lane, cell_w in ((sparse, top, 8), (dense, bottom, 7)):
            plot = ui.trace(values, extent=(0, 7), brush=brush)
            for i, value in enumerate(values):
                point = lane.point(i, value)
                if point is None:
                    assert not 0 <= value <= 7
                    points.extend((255, 255))
                    continue
                x, y = point
                points.extend((int(4 * x), int(4 * y)))  # quarter-pixel coordinates
                # Projection covers the whole lane, even outside the paint clip.
                assert abs(y - (lane.area.y + 0.5 + (7 - value) * 10 / 7)) < 1e-5
                pixel = MousePixel(int(x) - lane.area.x, int(y) - lane.area.y, cell_w, 11)
                for kind in ("press", "release"):
                    brush.handle(MouseEvent("left", kind, pixel.x // cell_w, 0, pixel=pixel))
                dot, _ = plot.dot(i, value)
                assert brush.range == plot.dot_at(dot, 0)
                assert brush.range.first <= i < brush.range.end
        return {"trace points": bytes(points), "trace RGB": p.rgb()}


def python_client(lib):
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    pixels = lib / ("libtidal_pixels" + suffix)
    result = path_scene(pixels)
    result.update(trace_scene(lib / ("libtidal" + suffix), pixels))
    result.update(atlas_scene(pixels))
    with PixelSurface(13, 7, library=pixels) as p:
        p.gradient(0, 0, 13, 7, 0x123456, 0x341142)
        with p.clip(2, 1, 9, 5):
            p.rect(0, 2, 8, 5, 0x20cf95, radius=2, alpha=170)
            p.line(1, 6, 10, 0, 0xffcc66, thickness=1.5, alpha=204)
        p.circle(10, 4, 2, 0x759bff, alpha=180)
        p.pixel(12, 0, 0xff0099)
        rgb = p.rgb()
        result["RGB"] = rgb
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


def clients(prefix, static, work, typescript):
    lib = prefix / "lib"
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off",
               GOWORK="off", GOENV="off", GOSUMDB="off", TIDAL_LIB_DIR=str(lib),
               CARGO_TARGET_DIR=str(work / "target"), CARGO_INCREMENTAL="0")
    loader = "DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"
    env[loader] = str(lib) + (os.pathsep + env[loader] if env.get(loader) else "")
    for key in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH",
                "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(key, None)

    def run(*args, cwd=ROOT, data=b""):
        return subprocess.check_output(args, cwd=cwd, env=env, input=data, timeout=180)

    run("zig", "build-exe", "-j1", "--dep", "tidal", f"-Mroot={CLIENTS}/main.zig",
        "-Mtidal=src/root.zig", f"-femit-bin={work}/zig-client")
    yield "Zig", run(work / "zig-client", data=ATLAS)

    links = ("-ltidal_static", "-ltidal_pixels_static") if static else ("-ltidal", "-ltidal_pixels")
    for name, compiler, lang, std in [("C", "cc", "c", "c11"), ("C++", "c++", "c++", "c++17")]:
        run(compiler, "-x", lang, f"-std={std}", "-Wall", "-Wextra", "-Werror", f"-I{prefix}/include",
            CLIENTS / "main.c", f"-L{lib}", *links, "-o", work / "c-client")
        yield name, run(work / "c-client", data=ATLAS)

    # Native distributions ship pixel.wasm alongside the libraries. Core
    # Wasm comes from the JS package when the prefix omits it.
    core = lib / "tidal.wasm"
    if not core.exists():
        core = ROOT / "bindings/js/tidal.wasm"
    # The scene fixtures run directly as JS and also as strict TS.
    (work / "node_modules").mkdir()
    (work / "node_modules/tidal-kit").symlink_to(ROOT / "bindings/js", target_is_directory=True)
    scenes = ("gradient", "trace", "atlas")
    for scene in scenes:
        shutil.copyfile(CLIENTS / f"{scene}.mts", work / f"{scene}.mjs")
    js = ("node", CLIENTS / "main.mjs", core, lib / "pixel.wasm")

    def run_scenes(folder):
        urls = [(folder / f"{scene}.mjs").as_uri() for scene in scenes]
        return run(*js, *urls, data=ATLAS)

    yield "JS/Wasm", run_scenes(work)
    if typescript:
        tsc = (shutil.which(os.environ.get("TSC", "tsc"))
               or ROOT / "bindings/react/node_modules/.bin/tsc")
        if not Path(tsc).is_file():
            raise SystemExit("TypeScript compiler not found. Set TSC to the path to tsc.")
        files = [f"{scene}.mts" for scene in scenes]
        for file in files:
            shutil.copyfile(CLIENTS / file, work / file)
        subprocess.run([Path(tsc).resolve(), *files, "--strict", "--module", "NodeNext",
                        "--target", "ES2022", "--outDir", "compiled"], cwd=work, env=env,
                       check=True, timeout=180)
        yield "TypeScript/Wasm", run_scenes(work / "compiled")

    # Isolate the bindings from any other SDK libraries in the checkout.
    (work / "zig-out").symlink_to(prefix, target_is_directory=True)
    (work / "include").symlink_to(prefix / "include", target_is_directory=True)
    go = work / "bindings/go"
    shutil.copytree(ROOT / "bindings/go", go, ignore=shutil.ignore_patterns("cmd", "*_test.go"))
    tags = "tidal_pixels,tidal_static" if static else "tidal_pixels"
    yield "Go", run("go", "run", "-buildvcs=false", "-tags", tags, CLIENTS / "main.go", cwd=go, data=ATLAS)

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
    yield "Rust", run("cargo", "run", "--offline", "--quiet", *flags, cwd=work, data=ATLAS)


def compare(name, data, expected):
    # Binary records matching the reference lengths precede the NUL-terminated text and ANSI.
    records = []
    offset = 0
    for label in ("path metadata", "path RGB", "viewport RGB", "gradient samples", "gradient RGB",
                  "gradient PNG", "trace points", "trace RGB", "text metrics", "atlas RGB", "RGB"):
        end = offset + len(expected[label])
        records.append(data[offset:end])
        offset = end
    records.extend(data[offset:].split(b"\0"))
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
    cli.add_argument("--typescript", action="store_true", help="also compile pixel scenes with strict tsc")
    args = cli.parse_args()
    prefix = args.prefix.resolve()
    expected = python_client(prefix / "lib")
    if expected["path metadata"] != PATH_META:
        raise AssertionError(f"Python path dimensions or hits changed: {list(expected['path metadata'])}")
    pixels = expected["path RGB"]
    digest = sha256(pixels).hexdigest()
    if len(pixels) != PATH_LEN or digest != PATH_HASH:
        raise AssertionError(f"Python path RGB: {len(pixels)} bytes, SHA-256 {digest}, expected {PATH_HASH}")
    view = expected["viewport RGB"]
    if len(view) != VIEW_LEN or sha256(view).hexdigest() != VIEW_HASH:
        raise AssertionError(f"Python viewport RGB: {len(view)} bytes, SHA-256 {sha256(view).hexdigest()}")
    samples = expected["gradient samples"]
    if samples != GRADIENT_SAMPLES:
        raise AssertionError(f"Python gradient samples: {samples.hex(' ', 4)}")
    painted = expected["gradient RGB"]
    if len(painted) != PATH_LEN or sha256(painted).hexdigest() != GRADIENT_HASH:
        raise AssertionError(f"Python gradient RGB: {len(painted)} bytes, SHA-256 {sha256(painted).hexdigest()}")
    # Each client must emit the same PNG in this build. Compare decoded
    # pixels independently so compression can change between releases.
    if decode_rgb(expected["gradient PNG"], 48, 32) != painted:
        raise AssertionError("Decoded PNG differs from the gradient surface")
    trace = expected["trace RGB"]
    if len(trace) != 36 * 27 * 3 or sha256(trace).hexdigest() != TRACE_HASH:
        raise AssertionError(f"Python trace RGB: {len(trace)} bytes, SHA-256 {sha256(trace).hexdigest()}")
    labels = expected["atlas RGB"]
    if len(labels) != 48 * 54 * 3 or sha256(labels).hexdigest() != ATLAS_HASH:
        raise AssertionError(f"Python atlas RGB: {len(labels)} bytes, SHA-256 {sha256(labels).hexdigest()}")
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
        for name, data in clients(prefix, args.static, Path(tmp), args.typescript):
            compare(name, data, expected)
    wasm = "JS + strict TS" if args.typescript else "JS"
    print(f"PASS Zig, C, C++, {wasm}/Wasm, Python, Go and Rust ({'static' if args.static else 'shared'}): "
          f"48x32 paths ({PATH_LEN:,} RGB bytes), fills, hits, snapping and inverse transforms, {VIEW_LEN:,} viewport bytes, "
          "15 gradient samples, gradient and arc RGB + PNG, trace points, brush hits, trace and raster RGB, "
          "text metrics and atlas RGB, 12 snapshots, ANSI and idle redraws")


if __name__ == "__main__":
    main()

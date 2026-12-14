"""Compare shortcut overlays from five live applications on private PTYs."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from panes import BLOCK, END, ROOT, crop, decode
from session_view import session

SOURCE = ROOT / "tests/bar_terminal"
LIB = ROOT / "zig-out/lib"


def clients(work):
    app = work / "app"
    app.mkdir()
    (work / "sdk").symlink_to(ROOT, target_is_directory=True)
    shutil.copyfile(ROOT / "tests/control_clients/Cargo.toml", app / "Cargo.toml")
    shutil.copyfile(SOURCE / "main.rs", app / "main.rs")
    loader = "DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"
    paths = [str(LIB), os.environ.get(loader)]
    native = ["env", loader + "=" + os.pathsep.join(filter(None, paths))]

    def build(*args):
        subprocess.run(args, cwd=app, check=True, timeout=180,
                       env=dict(os.environ, GOWORK="off", CGO_ENABLED="1", TIDAL_LIB_DIR=str(LIB),
                                CARGO_TARGET_DIR=str(work / "target")))

    build("cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-I", ROOT / "include",
          SOURCE / "main.c", "-L", LIB, "-ltidal", "-ltidal_pixels", "-o", "bar")
    yield "C", [*native, app / "bar"]
    yield "Python", [*native, f"TIDAL_LIB_DIR={LIB}", f"PYTHONPATH={ROOT}/bindings/python",
                     sys.executable, SOURCE / "main.py"]
    yield "JavaScript", ["node", SOURCE / "main.mjs"]
    build("go", "-C", ROOT / "bindings/go", "build", "-buildvcs=false", "-tags", "tidal_pixels",
          "-o", app / "go-bar", SOURCE / "main.go")
    yield "Go", [*native, app / "go-bar"]
    build("cargo", "build", "--offline", "--quiet", "--features", "tidal-kit/pixels")
    yield "Rust", [*native, work / "target/debug/control-parity"]


def exercise(command):
    frames = []

    def run(size, wait, send, append, output):
        def upload(cols):
            wire = wait(END)
            # Node tiles and compresses the same row that native clients
            # send as a single image. Reassemble in scanline order.
            sent, _ = decode(wire, compression=True)
            tiles = sorted(sent.values())
            left = 2
            for x, y, w, h, width, height, _ in tiles:
                assert (x, y, h, width, height) == (left, 1, 1, w * 8, 16)
                left += w
            assert left == cols - 2, wire[-300:]
            pixels = b"".join(crop(rgb, width, 0, row, width, 1) for row in range(16)
                              for *_, width, height, rgb in tiles)
            assert len(set(pixels)) > 8
            frames.append(pixels)
            return sorted(sent)

        def fallback(key, ids, *labels):
            send(key)
            wire = wait(END)
            sent, removed = decode(wire)
            assert not sent and sorted(removed) == ids, wire[-300:]
            assert BLOCK not in wire and all(label in wire for label in labels), wire[-300:]

        first = upload(120)
        fallback(b"m", first, b"Save", b"Help", b"Menu")
        send(b"r")
        second = upload(120)
        fallback(b"u", second, "保存".encode(), b"Help")
        send(b"r")
        upload(120)
        assert frames[0] == frames[1] == frames[2]
        size(40, 12)
        upload(40)
        # The trailing Help action stays flush right as the gap contracts.
        def right_edge(rgb):
            stride = len(rgb) // (16 * 3)
            return crop(rgb, stride, stride - 6 * 8, 0, 6 * 8, 16)

        edge = right_edge(frames[-1])
        assert edge == right_edge(frames[0]) and len(set(edge)) > 8
        send(b"\x03")

    session(None, command, run)
    return frames


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="tidal-bar-") as tmp:
        for name, command in clients(Path(tmp)):
            frames = exercise(command)
            if name == "C":
                reference = frames
            assert frames == reference, f"{name} shortcut pixels differ from C"
            print(f"PASS {name} shortcut overlays, snapshots, fallback and resize")

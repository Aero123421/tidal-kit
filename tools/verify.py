"""Local release checks, Python 3.9+. Does not install or send anything."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
from tempfile import TemporaryDirectory

BASE = Path(__file__).resolve().parents[1]
APPS = ("demo", "studio", "hybrid", "inspect", "scroll-form", "gallery", "editor", "logs", "sheet", "timings", "plot",
        "easing", "palette", "contact-sheet", "projects", "commands", "jobs", "worker", "stream", "choose", "changes", "compose", "tidal-review", "meter")
POSIX_TARGETS = ("linux-x64", "linux-arm64", "macos-arm64")
STATIC_TARGETS = (*POSIX_TARGETS, "windows-x64")


def verify_files():
    entries = (BASE / "SHA256SUMS").read_text(encoding="utf-8").splitlines()
    seen = set()
    for line in entries:
        checksum, name = line.split("  ", 1)
        file = BASE / name
        if (not file.resolve().is_relative_to(BASE) or file.is_symlink()
                or name in seen or not file.is_file()):
            raise ValueError("Missing or invalid release entry: " + name)
        if hashlib.sha256(file.read_bytes()).hexdigest() != checksum:
            raise ValueError("Checksum mismatch: " + name)
        seen.add(name)
    required = {"LICENSE", "NOTICE", "bindings/js/tidal.wasm", "bindings/js/pixel.wasm",
                "TidalDemo.html", "TidalKit.html", "TidalSession.html", "TidalStudio.html", "src/fonts/LICENSE-Inter.txt",
                "skills/tidal-kit/SKILL.md", "dist/skills/tidal-kit.zip",
                "bindings/go/go.mod", "bindings/rust/Cargo.toml", "tools/new.py", "tools/versions.py",
                "tools/native_artifacts.py", "tools/doctor.py", "examples/counter.c", "examples/queue.c",
                "bindings/python/tidal.py", "bindings/python/counter.py", "bindings/python/snippets.py",
                "bindings/python/test_counter.py", "bindings/python/test_snippets.py"}
    for target in POSIX_TARGETS:
        required.add(f"dist/{target}/lib/libtidal_static.a")
        required.add(f"dist/{target}/lib/libtidal_pixels_static.a")
    required.update({"dist/windows-x64/lib/tidal_static.lib", "dist/windows-x64/lib/tidal_pixels_static.lib"})
    for target in STATIC_TARGETS:
        suffix = ".exe" if target == "windows-x64" else ""
        required.update(f"dist/{target}/bin/{app}{suffix}" for app in APPS)
        required.add(f"dist/{target}/include/tidal.h")
        required.add(f"dist/{target}/include/tidal_app.h")
        required.add(f"dist/{target}/include/tidal_pixels.h")
    missing = sorted(required - seen)
    if missing:
        raise ValueError("Incomplete release manifest: " + ", ".join(missing))
    print(f"PASS SHA256 for {len(entries)} files")


def host():
    targets = {
        ("linux", "x86_64"): ("linux-x64", "lib/libtidal.so"),
        ("linux", "aarch64"): ("linux-arm64", "lib/libtidal.so"),
        ("linux", "arm64"): ("linux-arm64", "lib/libtidal.so"),
        ("darwin", "arm64"): ("macos-arm64", "lib/libtidal.dylib"),
        ("win32", "amd64"): ("windows-x64", "bin/tidal.dll"),
        ("win32", "x86_64"): ("windows-x64", "bin/tidal.dll"),
    }
    entry = targets.get((sys.platform, platform.machine().lower()))
    if entry is None:
        raise ValueError("Unsupported native host. Try --files-only.")
    return entry


def check_png(pixels, surface):
    import ctypes
    import struct
    import zlib

    def chunk(tag, payload):
        return (struct.pack(">I", len(payload)) + tag + payload
                + struct.pack(">I", zlib.crc32(tag + payload)))

    rgb = bytes.fromhex("184862ff6633")
    header = struct.pack(">IIBBBBB", 2, 1, 8, 2, 0, 0, 0)
    image = (bytes.fromhex("89504e470d0a1a0a") + chunk(b"IHDR", header)
             + chunk(b"IDAT", zlib.compress(bytes([0]) + rgb)) + chunk(b"IEND", b""))
    u = ctypes.c_uint32
    load = pixels.tidal_pixels_load_png
    load.argtypes = [ctypes.c_void_p, ctypes.c_char_p, u, u, u, u]
    load.restype = u
    if not load(surface, image, len(image), 2, 1, 0):
        raise ValueError("PNG decode failed")
    for dimension, expected in (("width", 2), ("height", 1)):
        get = getattr(pixels, "tidal_pixels_" + dimension)
        get.argtypes = [ctypes.c_void_p]
        get.restype = u
        if get(surface) != expected:
            raise ValueError("PNG resize failed")
    data = pixels.tidal_pixels_data(surface)
    if not data or ctypes.string_at(data, len(rgb)) != rgb:
        raise ValueError("PNG pixels differ")
    print("PASS native PNG to RGB24")


def smoke(build=None, expect=None):
    import ctypes

    name, shared = host()
    if expect and expect != name:
        raise ValueError(f"Expected {expect} host, found {name}")
    dist = (build if build is not None else BASE / "dist" / name).resolve(strict=True)
    print(f"Testing {name} in {dist}")
    for stem in APPS:
        binary = dist / "bin" / (stem + (".exe" if sys.platform == "win32" else ""))
        if not binary.is_file():
            raise ValueError(f"Missing application {binary}")
        if sys.platform != "win32" and not os.access(binary, os.X_OK):
            raise ValueError(f"Cannot execute {binary}. Use unzip to preserve executable permissions "
                             "and check that the filesystem allows execution.")
    for header in ("tidal.h", "tidal_app.h", "tidal_pixels.h"):
        if (dist / "include" / header).read_bytes() != (BASE / "include" / header).read_bytes():
            raise ValueError(f"Outdated installed header {header}")
    sys.path.insert(0, str(BASE / "bindings/python"))
    from tidal import Tidal
    with Tidal(60, 8, library=dist / shared) as ui:
        with ui.commands() as draw:
            draw.text(2, 1, "海と月")
            draw.progress(2, 3, 36, 0.75)
        if "海と月".encode() not in ui.render() or ui.render() != b"":
            raise ValueError("Unexpected render diff")
        ui.set_mode("mono")
        mono = ui.render()
        if not mono or b"38;2;" in mono:
            raise ValueError("Unexpected output in mono mode")
    print("PASS native ABI 1, UTF-8, batch and idle output")
    pixels = ctypes.CDLL(str(dist / shared.replace("tidal.", "tidal_pixels.")))
    ctx = ctypes.c_void_p
    u32 = ctypes.c_uint32
    pixels.tidal_pixels_create.argtypes = [u32, u32]
    pixels.tidal_pixels_create.restype = ctx
    pixels.tidal_pixels_clear.argtypes = [ctx, u32]
    pixels.tidal_pixels_destroy.argtypes = [ctx]
    pixels.tidal_pixels_destroy.restype = None
    pixels.tidal_pixels_data.argtypes = [ctx]
    pixels.tidal_pixels_data.restype = ctx
    if pixels.tidal_pixels_version() != 1:
        raise ValueError("Unexpected pixel ABI version")
    surface = pixels.tidal_pixels_create(24, 10)
    if not surface:
        raise ValueError("Unable to create pixel surface")
    try:
        if not pixels.tidal_pixels_clear(surface, 0x6FE1CC):
            raise ValueError("RGB clear failed")
        start = pixels.tidal_pixels_data(surface)
        if not start or ctypes.string_at(start, 720) != bytes.fromhex("6fe1cc") * 240:
            raise ValueError("Unexpected RGB data")
        if b"tidal_pixels_load_png(" in (dist / "include/tidal_pixels.h").read_bytes():
            check_png(pixels, surface)
    finally:
        pixels.tidal_pixels_destroy(surface)
    print("PASS native pixel ABI 1, RGB24")
    with TemporaryDirectory() as tmp:
        studio = dist / "bin" / ("studio.exe" if sys.platform == "win32" else "studio")
        capture = subprocess.run([str(studio), "--frame", "400", "280", "0"],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, cwd=tmp,
                                 check=True, timeout=10).stdout
        header = b"P6\n400 280\n255\n"
        if not capture.startswith(header) or len(capture) != len(header) + 400 * 280 * 3:
            raise ValueError("Unexpected Studio output")
        print(f"PASS {name} studio --frame")
        binary = dist / "bin" / ("logs.exe" if sys.platform == "win32" else "logs")
        output = subprocess.check_output([str(binary), "--once"], stdin=subprocess.DEVNULL,
                                         stderr=subprocess.PIPE, cwd=tmp, timeout=10)
        if b"file=2 lines=3 error_lines=1" not in output or b"\x1b" in output:
            raise ValueError("Unexpected output from logs")
        print(f"PASS {name} logs --once")
        binary = dist / "bin" / ("sheet.exe" if sys.platform == "win32" else "sheet")
        selected = subprocess.check_output([str(binary), "--print", "--sort", "B", "--range", "A1", "-"],
                                           input='key,count\n"b,c",10\n"海",2\n'.encode(),
                                           stderr=subprocess.PIPE, cwd=tmp, timeout=10)
        if selected != '"海"\n'.encode():
            raise ValueError(f"Unexpected range from sheet: {selected!r}")
        print(f"PASS {name} sheet --sort --range")
        binary = dist / "bin" / ("timings.exe" if sys.platform == "win32" else "timings")
        result = subprocess.run([str(binary), "--range", "2:4", "--budget", "6", "-"],
                                input=b"5\n-\n6\n10\n", capture_output=True, cwd=tmp, timeout=10, check=True)
        if result.stderr or json.loads(result.stdout) != {
                "first": 2, "last": 4, "count": 2, "missing": 1, "min_ms": 6, "mean_ms": 8, "p95_ms": 10,
                "max_ms": 10, "peak": 4, "over": 1, "budget_ms": 6}:
            raise ValueError(f"Unexpected timing summary: {result!r}")
        print(f"PASS {name} timings --range --budget")
        binary = dist / "bin" / ("plot.exe" if sys.platform == "win32" else "plot")
        result = subprocess.run([str(binary), "--snapshot", "--mono", "--log-y", "-"],
                                input=b"time,volts\n1,1\n2,\n5,100\n", capture_output=True,
                                cwd=tmp, timeout=10, check=True)
        if result.stderr or any(s not in result.stdout for s in (b"time", b"volts", b"Log Y")):
            raise ValueError(f"Unexpected plot snapshot: {result!r}")
        print(f"PASS {name} plot --log-y")
        binary = dist / "bin" / ("meter.exe" if sys.platform == "win32" else "meter")
        sample = bytes(range(256)) * 257
        result = subprocess.run([str(binary), "--total", str(len(sample))], input=sample,
                                capture_output=True, cwd=tmp, timeout=10, check=True)
        if result.stdout != sample or result.stderr != b"Transfer  65792 bytes\n":
            raise ValueError(f"Unexpected meter byte count {len(result.stdout)} or status {result.stderr!r}")
        print(f"PASS {name} meter binary stdout and plain stderr")
        binary = dist / "bin" / ("easing.exe" if sys.platform == "win32" else "easing")
        result = subprocess.run([str(binary), "--curve", ".42, 0, .58, 1", "--duration", "275", "--css"],
                                capture_output=True, cwd=tmp, timeout=10, check=True)
        if result.stderr or result.stdout != b"275ms cubic-bezier(0.42, 0, 0.58, 1)\n":
            raise ValueError(f"Unexpected timing curve: {result!r}")
        print(f"PASS {name} easing --css")
        binary = dist / "bin" / ("palette.exe" if sys.platform == "win32" else "palette")
        result = subprocess.run([str(binary), "--bg", "000", "--accent", "444", "--high"],
                                input=b"", capture_output=True, cwd=tmp, timeout=10, check=True)
        if result.stderr or json.loads(result.stdout) != {
                "bg": "#000000", "fg": "#f5f1e7", "muted": "#a9a7a1", "edge": "#5c5c5c",
                "accent": "#b2b2b2", "selected": "#161616"}:
            raise ValueError(f"Unexpected theme from palette: {result!r}")
        print(f"PASS {name} palette --high")
        binary = dist / "bin" / ("stream.exe" if sys.platform == "win32" else "stream")
        summary = subprocess.check_output([str(binary), "--once"], input="海\r\nERROR\nend".encode(),
                                          stderr=subprocess.PIPE, cwd=tmp, timeout=10)
        if summary != b"lines=3 errors=1 clipped=0 repaired=0\n":
            raise ValueError(f"Unexpected output from stream: {summary!r}")
        print(f"PASS {name} stream --once")
        binary = dist / "bin" / ("changes.exe" if sys.platform == "win32" else "changes")
        summary = subprocess.check_output([str(binary), "--once", "--sample"], stdin=subprocess.DEVNULL,
                                          stderr=subprocess.PIPE, cwd=tmp, timeout=10)
        if summary != b"files=2 hunks=3 additions=4 deletions=2\n":
            raise ValueError(f"Unexpected output from changes: {summary!r}")
        for image, flags in (("changes.svg", ["--height", "13"]),
                             ("changes-narrow.svg", ["--width", "48", "--height", "15"])):
            svg = subprocess.check_output([str(binary), "--sample", "--split", "--svg", *flags],
                                          stdin=subprocess.DEVNULL, stderr=subprocess.PIPE, cwd=tmp, timeout=10)
            if svg != (BASE / "docs" / image).read_bytes():
                raise ValueError(f"Review rendering differs from docs/{image}")
        print(f"PASS {name} changes --once and wide and narrow SVG previews")
        binary = dist / "bin" / ("tidal-review.exe" if sys.platform == "win32" else "tidal-review")
        # Help must work outside a repository without Git on PATH.
        help_text = subprocess.check_output([str(binary), "--help"], stdin=subprocess.DEVNULL,
                                            stderr=subprocess.PIPE, cwd=tmp, timeout=10,
                                            env=dict(os.environ, PATH=tmp))
        if b"tidal-review" not in help_text or b"--repo" not in help_text or b"\x1b" in help_text:
            raise ValueError("Unexpected output from tidal-review --help")
        print(f"PASS {name} tidal-review --help")
        binary = dist / "bin" / ("compose.exe" if sys.platform == "win32" else "compose")
        frame = subprocess.check_output([str(binary), "--snapshot"], stdin=subprocess.DEVNULL,
                                        stderr=subprocess.PIPE, cwd=tmp, timeout=10)
        check_compose(frame)
        print(f"PASS {name} compose --snapshot")
        binary = dist / "bin" / ("jobs.exe" if sys.platform == "win32" else "jobs")
        frame = subprocess.check_output([str(binary), "--snapshot"], stdin=subprocess.DEVNULL,
                                        stderr=subprocess.PIPE, cwd=tmp, timeout=10)
        check_jobs(frame)
        print(f"PASS {name} jobs --snapshot")
        binary = dist / "bin" / ("worker.exe" if sys.platform == "win32" else "worker")
        frame = subprocess.check_output([str(binary), "--snapshot"], stdin=subprocess.DEVNULL,
                                        stderr=subprocess.PIPE, cwd=tmp, timeout=10)
        if frame != b"Ready   Enter hash   Esc cancel".ljust(60):
            raise ValueError("Unexpected worker start screen")
        print(f"PASS {name} worker --snapshot")
        binary = dist / "bin" / ("commands.exe" if sys.platform == "win32" else "commands")
        frame = subprocess.check_output([str(binary), "--snapshot"], stdin=subprocess.DEVNULL,
                                        stderr=subprocess.PIPE, cwd=tmp, timeout=10)
        check_commands(frame)
        print(f"PASS {name} commands --snapshot")
    return dist


def check_jobs(frame):
    rows = frame.decode("utf-8").split("\n")
    if (len(rows) != 12 or not rows[0].startswith("Job queue   1 / 100000")
            or not rows[1].startswith("> #000001 Build API") or "Test 日本語" not in rows[10]
            or "Enter Print" not in rows[-1] or b"\x1b" in frame):
        raise ValueError("Unexpected Jobs snapshot")


def check_commands(frame):
    text = frame.decode("utf-8")
    if (len(text.split("\n")) != 12 or "\x1b" in text or any(label not in text for label in
            ("Overview", "Search commands", "Show activity", "Toggle high contrast", "Export report"))):
        raise ValueError("Unexpected Commands snapshot")


def check_compose(frame):
    rows = frame.decode("utf-8").split("\n")
    if (len(rows) != 12 or "Compose" not in rows[0] or "Release notes" not in rows[1]
            or "日本語のガイド" not in rows[2] or "Ctrl+S" not in rows[-1] or b"\x1b" in frame):
        raise ValueError("Unexpected Compose snapshot")


def terminal_checks(dist):
    """Exercise shipped binaries in private consoles, without a compiler."""
    commands = [("projects.py", ["--prefix", dist]), ("platform_console.py", ["--prefix", dist])]
    if sys.platform in ("linux", "darwin"):
        commands.extend([("terminal_io.py", ["--prefix", dist]),
                         ("streaming.py", [dist / "bin/stream"]),
                         ("changes.py", [dist / "bin/changes"]),
                         ("commands.py", [dist / "bin/commands"]),
                         ("platform_images.py", ["--prefix", dist, "--seconds", "10"])])
    sys.stdout.flush()
    for name, flags in commands:
        subprocess.run([sys.executable, "-I", BASE / "tests" / name, *flags],
                       cwd=BASE, stdin=subprocess.DEVNULL, timeout=65, check=True)
    print(f"PASS terminal checks on {host()[0]}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--files-only", action="store_true", help="skip native execution")
    mode.add_argument("--build", type=Path, help="test a fresh Zig install prefix without ZIP checks")
    parser.add_argument("--expect-host", help="fail if the detected platform differs from this target")
    parser.add_argument("--terminal", action="store_true",
                        help="also check session restoration, plus pipes, inline UI and images on POSIX")
    args = parser.parse_args()
    try:
        if args.files_only and (args.expect_host or args.terminal):
            parser.error("--expect-host and --terminal require native tests")
        if args.build is None:
            verify_files()
        if not args.files_only:
            dist = smoke(args.build, args.expect_host)
            if args.terminal:
                terminal_checks(dist)
    except (OSError, ValueError, RuntimeError, AttributeError, subprocess.SubprocessError) as error:
        sys.exit(f"FAIL {error}")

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
APPS = ("demo", "studio", "hybrid", "inspect", "preferences", "scroll-form", "gallery", "files", "editor", "logs", "sheet", "timings", "plot",
        "easing", "palette", "contact-sheet", "projects", "commands", "jobs", "worker", "stream", "choose", "changes", "compose", "tidal-review", "meter")
POSIX_TARGETS = ("linux-x64", "linux-arm64", "macos-arm64")
STATIC_TARGETS = (*POSIX_TARGETS, "windows-x64")
WEB_OUTPUTS = ("bindings/js/tidal.wasm", "bindings/js/pixel.wasm", "TidalDemo.html",
               "TidalKit.html", "TidalSession.html", "TidalStudio.html")


def native_outputs():
    """Paths shared by the packager and the standalone verifier."""
    for target in STATIC_TARGETS:
        root = f"dist/{target}"
        windows = target == "windows-x64"
        for app in APPS:
            yield f"{root}/bin/{app}" + (".exe" if windows else "")
        for header in ("tidal.h", "tidal_app.h", "tidal_pixels.h"):
            yield f"{root}/include/{header}"
        if windows:
            yield f"{root}/lib/tidal_static.lib"
            yield f"{root}/bin/tidal.exe"
        for library in ("tidal", "tidal_pixels"):
            if windows:
                yield f"{root}/bin/{library}.dll"
                yield f"{root}/lib/{library}.lib"
            else:
                extension = "dylib" if target.startswith("macos-") else "so"
                yield f"{root}/lib/lib{library}.{extension}"
                yield f"{root}/lib/lib{library}_static.a"


def compare_build(root, checksums, report=None):
    """Compare outputs of build_dist.sh. Never execute the other tree's code."""
    root = root.resolve(strict=True)
    if root == BASE:
        raise ValueError("Use a separate build directory for --compare-build")
    outputs = {name: name for name in (*native_outputs(), *WEB_OUTPUTS)}
    # The pixels step writes this same module to each native install prefix.
    # The SDK ships one copy under bindings/js.
    for target in STATIC_TARGETS:
        outputs[f"dist/{target}/lib/pixel.wasm"] = "bindings/js/pixel.wasm"
    failures = []
    for name, reference in outputs.items():
        file = root / name
        if (not file.is_file() or file.is_symlink() or not file.resolve().is_relative_to(root)
                or file.samefile(BASE / reference)):
            failures.append(f"{name} (missing or not a separate file)")
        elif hashlib.sha256(file.read_bytes()).hexdigest() != checksums[reference]:
            failures.append(f"{name} (different bytes)")
    if failures:
        raise ValueError(f"{len(failures)} of {len(outputs)} rebuild outputs failed:\n" + "\n".join(failures))
    if report is not None:
        # A passing comparison has one common digest per output. Keep paths
        # relative so a build machine's directory names stay private.
        data = {
            "schema": 1,
            "status": "pass",
            "manifest_sha256": hashlib.sha256((BASE / "SHA256SUMS").read_bytes()).hexdigest(),
            "outputs": {name: {"sdk_path": ref, "sha256": checksums[ref]} for name, ref in outputs.items()},
        }
        with report.open("x", encoding="utf-8", newline="\n") as out:
            json.dump(data, out, indent=2, sort_keys=True)
            out.write("\n")
    print(f"PASS {len(outputs)} native, Wasm and HTML outputs match the SDK")


def required_files():
    return {*native_outputs(), *WEB_OUTPUTS, "LICENSE", "NOTICE", "src/fonts/LICENSE-Inter.txt",
            "src/fonts/ui-400.bin", "src/fonts/ui-600.bin",
            "src/fonts/mono-400.bin", "src/fonts/mono-700.bin",
            "skills/tidal-kit/SKILL.md", "dist/skills/tidal-kit.zip",
            "bindings/go/go.mod", "bindings/rust/Cargo.toml", "tools/new.py", "tools/versions.py",
            "tools/native_artifacts.py", "tools/doctor.py", "tools/verify.py", "tools/zig_command.py",
            "tools/host_check.py", "demo.sh", "demo.ps1", "tidal", "tools/projects.py",
            "tools/zig_starters.py", "tools/project_setup.py", "tools/app_dist.py", "tools/vendor.py", "tools/compile_ts.mjs",
            "tools/cli_install.py", "tools/cli_channels.py", "tools/registry_native.py",
            "bindings/create-tidal-kit/index.js", "tools/site.py", "site/index.html",
            "tools/c_sdk.py", "tools/TidalKitConfig.cmake.in", "tools/portable_deps.py",
            "tools/release_manifest.py", "tools/prepare_wheels.py", "tools/release.py",
            "examples/counter.c", "examples/queue.c", "examples/test_counter.c", "examples/test_queue.c",
            "bindings/python/tidal.py", "bindings/python/counter.py", "bindings/python/snippets.py",
            "bindings/python/test_counter.py", "bindings/python/test_snippets.py"}


def verify_files(*, quiet=False):
    entries = (BASE / "SHA256SUMS").read_text(encoding="utf-8").splitlines()
    seen = {}
    for line in entries:
        checksum, name = line.split("  ", 1)
        file = BASE / name
        if (not file.resolve().is_relative_to(BASE) or file.is_symlink()
                or name in seen or not file.is_file()):
            raise ValueError("Missing or invalid release entry: " + name)
        if hashlib.sha256(file.read_bytes()).hexdigest() != checksum:
            raise ValueError("Checksum mismatch: " + name)
        seen[name] = checksum
    missing = sorted(required_files() - seen.keys())
    if missing:
        raise ValueError("Incomplete release manifest: " + ", ".join(missing))
    if not quiet:
        print(f"PASS SHA256 for {len(entries)} files")
    return seen


def target_for(system, machine):
    targets = {
        ("linux", "x86_64"): ("linux-x64", "lib/libtidal.so"),
        ("linux", "aarch64"): ("linux-arm64", "lib/libtidal.so"),
        ("linux", "arm64"): ("linux-arm64", "lib/libtidal.so"),
        ("darwin", "arm64"): ("macos-arm64", "lib/libtidal.dylib"),
        ("win32", "amd64"): ("windows-x64", "bin/tidal.dll"),
        ("win32", "x86_64"): ("windows-x64", "bin/tidal.dll"),
    }
    return targets.get((system, machine))


def host():
    entry = target_for(sys.platform, platform.machine().lower())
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


def check_help(directory, work, runner=()):
    """All examples can explain themselves on pipes, outside a checkout."""
    suffix = ".exe" if sys.platform == "win32" else ""
    # The native Git reviewer must not need Git to print its own help.
    env = None if runner else dict(os.environ, PATH=str(work))
    for stem in APPS:
        command = [*runner, directory / (stem + suffix)]
        text = None
        for flag in ("--help", "-h"):
            result = subprocess.run([*command, flag], stdin=subprocess.DEVNULL, capture_output=True,
                                    cwd=work, timeout=10, env=env)
            if (result.returncode or result.stderr or b"\x1b" in result.stdout or
                    not result.stdout.endswith(b"\n") or not result.stdout.decode("utf-8").strip()):
                raise ValueError(f"Unexpected help for {stem} {flag}: {result.stderr[:256]!r}")
            if text is not None and result.stdout != text:
                raise ValueError(f"{stem} -h differs from --help")
            text = result.stdout
        if stem == "tidal-review" and (b"tidal-review" not in text or b"--repo" not in text):
            raise ValueError("Unexpected output from tidal-review --help")
    print(f"PASS {len(APPS)} applications with --help and -h on redirected streams")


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
        svg = ui.snapshot_svg()
        if not svg.startswith("<svg ") or "海" not in svg or not svg.endswith("</svg>\n"):
            raise ValueError("Unexpected SVG snapshot")
        if "海と月".encode() not in ui.render() or ui.render() != b"":
            raise ValueError("Unexpected render diff")
        ui.set_mode("mono")
        mono = ui.render()
        if not mono or b"38;2;" in mono:
            raise ValueError("Unexpected output in mono mode")
    print("PASS native ABI 1, UTF-8, batch, SVG and idle output")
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
        check_applications(dist / "bin", Path(tmp))
    return dist


def check_applications(directory, work, runner=()):
    """Run the same CLI contracts on a host and under an optional emulator."""
    suffix = ".exe" if sys.platform == "win32" else ""
    check_help(directory, work, runner)

    def run(app, *args, data=None, stderr=b""):
        result = subprocess.run([*runner, directory / (app + suffix), *args],
                                input=data, stdin=subprocess.DEVNULL if data is None else None,
                                capture_output=True, cwd=work, timeout=15)
        if result.returncode or result.stderr != stderr:
            raise ValueError(f"{app} {args} exited {result.returncode}, stderr {result.stderr[:256]!r}")
        return result.stdout

    capture = run("studio", "--frame", "400", "280", "0")
    header = b"P6\n400 280\n255\n"
    if not capture.startswith(header) or len(capture) != len(header) + 400 * 280 * 3:
        raise ValueError("Unexpected Studio output")

    mobile = BASE / "examples/review/mobile.png"
    desktop = BASE / "examples/review/desktop.png"
    same = json.loads(run("inspect", "--check", mobile, mobile))
    if same != {"before": {"width": 390, "height": 790}, "after": {"width": 390, "height": 790},
                "threshold": 0, "pixels": 308100, "changed": 0, "unpaired": 0,
                "max_delta": 0, "bounds": None}:
        raise ValueError(f"Unexpected result for identical screenshots: {same!r}")
    contact = run("contact-sheet", "--snapshot", "68", "12", "--mono", mobile, desktop)
    if any(label not in contact for label in (b"01 mobile.png", b"02 desktop.png", "390×790".encode())):
        raise ValueError("Unexpected contact sheet")
    print("PASS Studio frame, Inspect PNG comparison and Contact Sheet thumbnails")

    folder = work / "sample files"
    folder.mkdir()
    (folder / "notes.txt").write_bytes(b"Example note\n")
    listing = run("files", "--snapshot", "80", "16", folder.name)
    if b"sample files/" not in listing or b"notes.txt" not in listing or b"\x1b" in listing:
        raise ValueError("Unexpected Files snapshot")
    print("PASS plain Files directory listing")

    output = run("logs", "--once")
    if b"file=2 lines=3 error_lines=1" not in output or b"\x1b" in output:
        raise ValueError("Unexpected output from logs")
    selected = run("sheet", "--print", "--sort", "B", "--range", "A1", "-",
                   data='key,count\n"b,c",10\n"海",2\n'.encode())
    if selected != '"海"\n'.encode():
        raise ValueError(f"Unexpected range from sheet: {selected!r}")
    stats = json.loads(run("timings", "--range", "2:4", "--budget", "6", "-", data=b"5\n-\n6\n10\n"))
    if stats != {"first": 2, "last": 4, "count": 2, "missing": 1, "min_ms": 6, "mean_ms": 8,
                 "p95_ms": 10, "max_ms": 10, "peak": 4, "over": 1, "budget_ms": 6}:
        raise ValueError(f"Unexpected timing summary: {stats!r}")
    chart = run("plot", "--snapshot", "--mono", "--log-y", "-", data=b"time,volts\n1,1\n2,\n5,100\n")
    if any(label not in chart for label in (b"time", b"volts", b"Log Y")):
        raise ValueError("Unexpected plot snapshot")
    print("PASS log counts, sorted CSV selection, timing statistics and logarithmic plot")

    sample = bytes(range(256)) * 257
    status = f"Transfer  {len(sample)} bytes\n".encode()
    if run("meter", "--total", str(len(sample)), data=sample, stderr=status) != sample:
        raise ValueError("Meter changed binary stdout")
    rows = "鹿児島\n新大阪\n東京\n".encode()
    if run("choose", "--filter", "新大阪", data=rows) != "新大阪\n".encode():
        raise ValueError("Unexpected filter result from choose")
    summary = run("stream", "--once", data="海\r\nERROR\nend".encode())
    if summary != b"lines=3 errors=1 clipped=0 repaired=0\n":
        raise ValueError(f"Unexpected output from stream: {summary!r}")
    print("PASS binary transfer and status, multilingual filtering and streamed records")

    curve = run("easing", "--curve", ".42, 0, .58, 1", "--duration", "275", "--css")
    if curve != b"275ms cubic-bezier(0.42, 0, 0.58, 1)\n":
        raise ValueError(f"Unexpected timing curve: {curve!r}")
    colors = json.loads(run("palette", "--bg", "000", "--accent", "444", "--high"))
    if colors != {"bg": "#000000", "fg": "#f5f1e7", "muted": "#a9a7a1",
                  "edge": "#5c5c5c", "accent": "#b2b2b2", "selected": "#161616"}:
        raise ValueError(f"Unexpected theme from palette: {colors!r}")
    print("PASS timing curve CSS and high contrast palette")

    summary = run("changes", "--once", "--sample")
    if summary != b"files=2 hunks=3 additions=4 deletions=2\n":
        raise ValueError(f"Unexpected output from changes: {summary!r}")
    for image, flags in (("changes.svg", ["--height", "13"]),
                         ("changes-narrow.svg", ["--width", "48", "--height", "15"])):
        svg = run("changes", "--sample", "--split", "--svg", *flags)
        if svg != (BASE / "docs" / image).read_bytes():
            raise ValueError(f"Review rendering differs from docs/{image}")
    print("PASS changes summary and wide and narrow SVG previews")

    check_compose(run("compose", "--snapshot"))
    check_jobs(run("jobs", "--snapshot"))
    check_commands(run("commands", "--snapshot"))
    if run("worker", "--snapshot") != b"Ready   Enter hash   Esc cancel".ljust(60):
        raise ValueError("Unexpected worker start screen")
    form = run("scroll-form", "--snapshot")
    if b"[x] Direct mentions" not in form or b"Cancel  Esc" not in form:
        raise ValueError("Unexpected scrollable settings")
    profile = run("preferences", "--from", "-", "--snapshot", "--width", "24", "--height", "6", "--ja",
                  data=b'{"name":"Ari","daily_digest":false}')
    # At 24 columns F1 uses its compact caption. Check each row separately
    # so a shortcut in the button row cannot mask a clipped footer.
    rows = profile.decode("utf-8").splitlines()
    expected = (("通知設定",), ("名前", "Ari"), ("全角10・半角20字",),
                ("[ ] 日次メールを受け取る",), ("確認", "操作一覧"), ("Ctrl+S 確認", "F1", "Esc 中止"))
    if len(rows) != len(expected):
        raise ValueError(f"Expected six notification rows, got {len(rows)}")
    for i, (row, labels) in enumerate(zip(rows, expected), start=1):
        if not all(label in row for label in labels):
            raise ValueError(f"Unexpected notification profile row {i}: {row!r}")
    print("PASS Compose, Jobs, Commands, Worker, Preferences and scrollable form snapshots")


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
                         ("inspect_cli.py", ["--prefix", dist]),
                         ("contact_sheet.py", ["--prefix", dist]),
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
    mode.add_argument("--compare-build", type=Path, metavar="TREE",
                      help="check SDK hashes and compare a separate build_dist.sh tree without running it")
    mode.add_argument("--build", type=Path, help="test a fresh Zig install prefix without ZIP checks")
    parser.add_argument("--report", type=Path, metavar="FILE",
                        help="save matching hashes to a new JSON file after --compare-build succeeds")
    parser.add_argument("--expect-host", help="fail if the detected platform differs from this target")
    parser.add_argument("--terminal", action="store_true",
                        help="also check session restoration, plus pipes, inline UI and images on POSIX")
    args = parser.parse_args()
    try:
        if args.report is not None and args.compare_build is None:
            parser.error("--report requires --compare-build")
        if (args.files_only or args.compare_build is not None) and (args.expect_host or args.terminal):
            parser.error("--expect-host and --terminal require native tests")
        if args.build is None:
            checksums = verify_files()
        if args.compare_build is not None:
            compare_build(args.compare_build, checksums, args.report)
        elif not args.files_only:
            dist = smoke(args.build, args.expect_host)
            if args.terminal:
                terminal_checks(dist)
    except (OSError, ValueError, RuntimeError, AttributeError, subprocess.SubprocessError) as error:
        sys.exit(f"FAIL {error}")

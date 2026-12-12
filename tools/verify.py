"""Local release checks, Python 3.9+. Does not install or send anything."""
import argparse
import ctypes
import hashlib
from pathlib import Path
import platform
import subprocess
import sys
from tempfile import TemporaryDirectory

BASE = Path(__file__).resolve().parents[1]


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
    if not {"LICENSE", "NOTICE", "bindings/js/tidal.wasm", "bindings/js/pixel.wasm", "TidalKit.html", "TidalStudio.html", "src/fonts/LICENSE-Inter.txt"} <= seen:
        raise ValueError("Incomplete release manifest")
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
    name, shared = host()
    if expect and expect != name:
        raise ValueError(f"Expected {expect} host, found {name}")
    dist = (build if build is not None else BASE / "dist" / name).resolve(strict=True)
    print(f"Testing {name} in {dist}")
    for stem in ("demo", "studio", "hybrid", "gallery", "editor", "monitor", "momus"):
        binary = dist / "bin" / (stem + (".exe" if sys.platform == "win32" else ""))
        if not binary.is_file():
            raise ValueError(f"Missing application {binary}")
    for header in ("tidal.h", "tidal_pixels.h"):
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
        for program, marker in (("monitor", b"system="), ("momus", b"source=sample")):
            binary = dist / "bin" / (program + (".exe" if sys.platform == "win32" else ""))
            proc = subprocess.run([str(binary), "--once"], stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=tmp,
                                  check=True, timeout=10)
            if marker not in proc.stdout or b"\x1b" in proc.stdout:
                raise ValueError(f"Unexpected output from {program}")
            print(f"PASS {name} {program} --once")
    return dist


def terminal_checks(dist):
    """Exercise shipped binaries in private consoles, without a compiler."""
    commands = [("platform_console.py", [])]
    if sys.platform in ("linux", "darwin"):
        commands.append(("platform_images.py", ["--seconds", "10"]))
    sys.stdout.flush()
    for name, flags in commands:
        subprocess.run([sys.executable, "-I", BASE / "tests" / name, "--prefix", dist, *flags],
                       cwd=BASE, stdin=subprocess.DEVNULL, timeout=65, check=True)
    print(f"PASS terminal checks on {host()[0]}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--files-only", action="store_true", help="skip native execution")
    mode.add_argument("--build", type=Path, help="test a fresh Zig install prefix without ZIP checks")
    parser.add_argument("--expect-host", help="fail if the detected platform differs from this target")
    parser.add_argument("--terminal", action="store_true",
                        help="also test editor and terminal restoration, plus images on POSIX")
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

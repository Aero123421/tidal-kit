"""Assemble one standalone platform wheel per selected native build.

    python3 bindings/python/build_wheels.py --prefix dist

This is an offline packager. It neither runs target binaries nor uploads files.
"""
import argparse
import base64
import csv
import hashlib
from io import StringIO
from pathlib import Path
import re
import struct
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
SOURCE = (HERE / "tidal.py").read_bytes()
VERSION = re.search(rb'^__version__ = "([^"]+)"$', SOURCE, re.MULTILINE)[1].decode("ascii")
NAME = "tidal_kit"
DIST = f"{NAME}-{VERSION}"
INFO = f"{DIST}.dist-info"
TARGETS = {
    "linux-x64": Path("lib/libtidal.so"),
    "linux-arm64": Path("lib/libtidal.so"),
    "macos-arm64": Path("lib/libtidal.dylib"),
    "windows-x64": Path("bin/tidal.dll"),
}


def platform_tag(target, blob):
    """Read the architecture and minimum macOS version from the native header."""
    if target in ("linux-x64", "linux-arm64"):
        if blob.startswith(b"\x7fELF\x02\x01") and struct.unpack_from("<HH", blob, 16) == (3, 62 if target == "linux-x64" else 183):
            return "linux_x86_64" if target == "linux-x64" else "linux_aarch64"
    elif target == "windows-x64":
        if blob.startswith(b"MZ"):
            start, = struct.unpack_from("<I", blob, 60)
            if (blob[start:start + 6] == b"PE\0\0\x64\x86"
                    and struct.unpack_from("<H", blob, start + 22)[0] & 0x2000):
                return "win_amd64"
    elif target == "macos-arm64":
        if (blob.startswith(b"\xcf\xfa\xed\xfe\x0c\0\0\x01")
                and struct.unpack_from("<I", blob, 12)[0] == 6):
            start = 32
            count, = struct.unpack_from("<I", blob, 16)
            for _ in range(count):
                cmd, size = struct.unpack_from("<II", blob, start)
                if size < 8 or start + size > len(blob):
                    raise ValueError("Invalid Mach-O load command")
                if cmd == 0x32:
                    os_id, minos = struct.unpack_from("<II", blob, start + 8)
                    if os_id == 1:
                        major = max(11, minos >> 16)
                        return f"macosx_{major}_0_arm64"
                start += size
    raise ValueError(f"Expected a shared library for {target}")


def native(prefix, target):
    path = prefix / target / TARGETS[target]
    blob = path.read_bytes()
    tag = platform_tag(target, blob)
    # Catch accidentally staged binaries from an earlier release.
    for feature in (b"tidal_version", b"tidal_batch", b"tidal_set_mode", b"tidal_parser_step"):
        if feature not in blob:
            raise ValueError(f"{path} appears to be missing {feature.decode()}")
    return path.name, blob, f"py3-none-{tag}"


def contents(name, blob, tag):
    metadata = (
        "Metadata-Version: 2.4\n"
        "Name: tidal-kit\n"
        f"Version: {VERSION}\n"
        "Summary: Tidal terminal drawing and VT input with a bundled Zig core\n"
        "Requires-Python: >=3.9\n"
        "License-Expression: MIT\n"
        "License-File: LICENSE\n"
        "License-File: NOTICE\n"
        "Description-Content-Type: text/markdown\n\n"
    ).encode()
    wheel = (
        "Wheel-Version: 1.0\n"
        "Generator: tidal-kit\n"
        "Root-Is-Purelib: false\n"
        f"Tag: {tag}\n"
    ).encode()
    files = {
        "tidal/__init__.py": SOURCE,
        f"tidal/{name}": blob,
        f"{INFO}/licenses/LICENSE": (ROOT / "LICENSE").read_bytes(),
        f"{INFO}/licenses/NOTICE": (ROOT / "NOTICE").read_bytes(),
        f"{INFO}/METADATA": metadata + (ROOT / "docs" / "PYTHON.md").read_bytes(),
        f"{INFO}/WHEEL": wheel,
        f"{INFO}/top_level.txt": b"tidal\n",
    }
    stream = StringIO(newline="")
    writer = csv.writer(stream, lineterminator="\n")
    for path, data in files.items():
        digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=")
        writer.writerow([path, "sha256=" + digest.decode("ascii"), len(data)])
    writer.writerow([f"{INFO}/RECORD", "", ""])
    files[f"{INFO}/RECORD"] = stream.getvalue().encode()
    return files


def emit(folder, name, blob, tag):
    destination = folder / f"{DIST}-{tag}.whl"
    files = contents(name, blob, tag)
    # Write with fixed timestamps and POSIX mode bits for repeatable packaging.
    folder.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        staging = Path(tmp) / destination.name
        with ZipFile(staging, "w") as archive:
            for path, data in files.items():
                entry = ZipInfo(path)
                entry.create_system = 3
                entry.external_attr = (0o100755 if path == f"tidal/{name}" else 0o100644) << 16
                archive.writestr(entry, data, compress_type=ZIP_DEFLATED, compresslevel=9)
        staging.replace(destination)
    print(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "dist",
                        help="directory containing platform-specific Zig install prefixes")
    parser.add_argument("--out-dir", "--out", "--output", type=Path, default=None,
                        help="directory for wheels, default PREFIX/wheels")
    parser.add_argument("--target", "--platform", action="append", choices=tuple(TARGETS),
                        help="repeat to select a subset, default all four")
    options = parser.parse_args()
    try:
        builds = [native(options.prefix, t) for t in dict.fromkeys(options.target or TARGETS)]
        for name, blob, tag in builds:
            emit(options.out_dir or options.prefix / "wheels", name, blob, tag)
    except (OSError, ValueError, struct.error) as err:
        parser.error(str(err))


if __name__ == "__main__":
    main()

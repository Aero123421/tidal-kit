"""Offline SDK checks shared by the Python packager and project generators."""
from pathlib import Path
import re
import struct

TARGETS = {
    "linux-x64": Path("lib/libtidal.so"),
    "linux-arm64": Path("lib/libtidal.so"),
    "macos-arm64": Path("lib/libtidal.dylib"),
    "windows-x64": Path("bin/tidal.dll"),
}


def check_executable(path, target):
    """Catch cross-toolchain overrides before giving users a mislabeled app."""
    with path.open("rb") as stream:
        data = stream.read(64)
        if len(data) == 64:
            if target in ("linux-x64", "linux-arm64") and data.startswith(b"\x7fELF\x02\x01"):
                kind, cpu = struct.unpack_from("<HH", data, 16)
                if kind in (2, 3) and cpu == (62 if target == "linux-x64" else 183):
                    return
            if target == "macos-arm64" and data.startswith(b"\xcf\xfa\xed\xfe\x0c\0\0\x01"):
                if struct.unpack_from("<I", data, 12)[0] == 2:
                    return
            if target == "windows-x64" and data.startswith(b"MZ"):
                stream.seek(struct.unpack_from("<I", data, 60)[0])
                pe = stream.read(24)
                if len(pe) == 24 and pe.startswith(b"PE\0\0\x64\x86"):
                    if struct.unpack_from("<H", pe, 22)[0] & 0x2002 == 2:
                        return
    raise ValueError(f"Unexpected executable for {target}. Check compiler and cross-build settings.")


def _platform_tag(target, blob):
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


def platform_tag(target, blob):
    try:
        return _platform_tag(target, blob)
    except struct.error:
        raise ValueError(f"Truncated native header for {target}") from None


def missing_symbols(data, header):
    """Check all the plain C declarations in an SDK header without loading code.

    Match exact names in the symbol strings. Mach-O adds a leading underscore.
    This catches stale packages before compilation. Actual link and ABI tests
    still run on the finished distributions.
    """
    declarations = re.sub(rb"/\*.*?\*/", b"", header.read_bytes(), flags=re.S)
    api = set(re.findall(rb"\b(tidal_\w+)\s*\(", declarations))
    # Header-only helpers have no external symbol. Keep calls from their
    # bodies in the check, as they can depend on real exports.
    api.difference_update(re.findall(rb"\bstatic\s+inline\s+\w+\s+(tidal_\w+)\s*\(", declarations))
    if not api:
        raise ValueError(f"No Tidal function declarations found in {header}")
    symbols = set(re.findall(rb"\b_?(tidal_\w+)\0", data))
    return sorted(name.decode("ascii") for name in api - symbols)


def python_libraries(root, prefix, target):
    primary = prefix / TARGETS[target]
    pixels = primary.with_name(primary.name.replace("tidal.", "tidal_pixels."))
    files, tags = {}, set()
    for library, header in ((primary, "tidal.h"), (pixels, "tidal_pixels.h")):
        blob = library.read_bytes()
        tags.add(platform_tag(target, blob))
        missing = missing_symbols(blob, root / "include" / header)
        if missing:
            raise ValueError(f"{library} appears to be missing {missing[0]}. Restore the matching SDK.")
        files["tidal/" + library.name] = blob
    if len(tags) != 1:
        raise ValueError(f"Native libraries disagree on platform tag for {target}")
    return files, f"py3-none-{tags.pop()}"

"""Remove build-machine paths from Zig 0.14.1's ELF and COFF archive members."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


def normalize(archive):
    zig = ["zig"] if shutil.which("zig") else [sys.executable, "-m", "ziglang"]

    def ar(*args):
        return subprocess.check_output([*zig, "ar", *args], timeout=60)

    # Zig may emit absolute cache paths as archive members. Reindex
    # using plain filenames, preserving object order and every byte of code.
    windows = archive.suffix == ".lib"
    extension = ".obj" if windows else ".o"
    signature = b"\x64\x86" if windows else b"\x7fELF"
    names = [Path(line).name for line in ar("t", archive).decode().splitlines()]
    expected = ["compiler_rt" + extension, archive.name + extension]
    if windows:
        expected.append("tidal_pixels.obj")
    if sorted(names) != sorted(expected):
        raise ValueError(f"Unexpected archive members in {archive}: {names}")
    with TemporaryDirectory(dir=archive.parent) as folder:
        tmp = Path(folder)
        result = tmp / archive.name
        objects = []
        for name in names:
            data = ar("p", archive, name)
            if not data.startswith(signature):
                raise ValueError(f"Invalid object {name} in {archive}")
            obj = tmp / name
            obj.write_bytes(data)
            objects.append(obj)
        ar("--format=" + ("coff" if windows else "gnu"), "rcsD", result, *objects)
        if ar("t", result).decode().splitlines() != names:
            raise ValueError(f"Failed to strip paths from {archive}")
        for obj in objects:
            if ar("p", result, obj.name) != obj.read_bytes():
                raise ValueError(f"Archive changed {obj.name} in {archive}")
        result.replace(archive)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    normalize(parser.parse_args().archive.resolve())

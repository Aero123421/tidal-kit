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
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
SOURCE = (HERE / "tidal.py").read_bytes()
VERSION = re.search(rb'^__version__ = "([^"]+)"$', SOURCE, re.MULTILINE)[1].decode("ascii")
NAME = "tidal_kit"
DIST = f"{NAME}-{VERSION}"
INFO = f"{DIST}.dist-info"
sys.path.insert(0, str(ROOT / "tools"))
from native_artifacts import TARGETS, python_libraries


def native(prefix, target):
    return python_libraries(ROOT, prefix / target, target)


def contents(libraries, tag):
    metadata = (
        "Metadata-Version: 2.4\n"
        "Name: tidal-kit\n"
        f"Version: {VERSION}\n"
        "Summary: Tidal terminal drawing, RGB graphics and VT input with bundled Zig libraries\n"
        "Project-URL: Source, https://github.com/Aero123421/tidal-kit\n"
        f"Project-URL: Documentation, https://github.com/Aero123421/tidal-kit/tree/v{VERSION}/bindings/python\n"
        "Project-URL: Issues, https://github.com/Aero123421/tidal-kit/issues\n"
        f"Project-URL: Changelog, https://github.com/Aero123421/tidal-kit/blob/v{VERSION}/CHANGELOG.md\n"
        "Classifier: Environment :: Console\n"
        "Classifier: Programming Language :: Python :: 3 :: Only\n"
        "Classifier: Typing :: Typed\n"
        "Requires-Python: >=3.9\n"
        "License-Expression: MIT AND OFL-1.1 AND Unicode-3.0\n"
        "License-File: LICENSE\n"
        "License-File: NOTICE\n"
        "License-File: LICENSE-Inter.txt\n"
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
        "tidal/py.typed": b"",
        "tidal/examples/__init__.py": b'"""Standalone examples. Run with python -m tidal.examples.counter."""\n',
        "tidal/examples/counter.py": (HERE / "counter.py").read_bytes(),
        "tidal/examples/snippets.py": (HERE / "snippets.py").read_bytes(),
        **libraries,
        f"{INFO}/licenses/LICENSE-Inter.txt": (ROOT / "src/fonts/LICENSE-Inter.txt").read_bytes(),
        f"{INFO}/licenses/LICENSE": (ROOT / "LICENSE").read_bytes(),
        f"{INFO}/licenses/NOTICE": (ROOT / "NOTICE").read_bytes(),
        f"{INFO}/METADATA": metadata + (HERE / "WHEEL.md").read_bytes(),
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


def emit(folder, libraries, tag):
    destination = folder / f"{DIST}-{tag}.whl"
    files = contents(libraries, tag)
    # Write with fixed timestamps and POSIX mode bits for repeatable packaging.
    folder.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        staging = Path(tmp) / destination.name
        with ZipFile(staging, "w") as archive:
            for path, data in files.items():
                entry = ZipInfo(path)
                entry.create_system = 3
                entry.external_attr = (0o100755 if path in libraries else 0o100644) << 16
                archive.writestr(entry, data, compress_type=ZIP_DEFLATED, compresslevel=9)
        staging.replace(destination)
    return destination


def build_wheel(wheel_directory, config_settings=None, metadata_directory=None):
    """PEP 517 entry point for a local checkout or the extracted SDK.

    Build only for the current interpreter's host. The explicit cross-target
    packager below never loads or executes a target library.
    """
    from verify import host
    target, shared = host()
    settings = dict(config_settings or {})
    requested = settings.pop("tidal-prefix", None)
    if settings:
        raise ValueError("Unknown build setting. Use -Ctidal-prefix=PATH for a local SDK prefix.")
    if requested is not None and (not isinstance(requested, str) or not requested):
        raise ValueError("Pass a single nonempty tidal-prefix")

    with tempfile.TemporaryDirectory(prefix="tidal native ") as tmp:
        if requested is not None:
            prefix = ROOT / requested
        elif (ROOT / "dist" / target / shared).is_file():
            prefix = ROOT / "dist" / target
        else:
            # Use Zig's incremental cache so a modified checkout never picks
            # up unrelated or stale libraries from a previous zig-out build.
            zig = shutil.which("zig")
            if zig is None:
                raise RuntimeError("Need Zig 0.14.1 on PATH, the full SDK or -Ctidal-prefix=zig-out "
                                   "after building native and pixels.")
            prefix = Path(tmp)
            subprocess.run([zig, "build", "native", "pixels", "-Doptimize=ReleaseSafe", "--prefix", prefix],
                           cwd=ROOT, check=True)
        libraries, tag = python_libraries(ROOT, prefix, target)
        return emit(Path(wheel_directory), libraries, tag).name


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
        for libraries, tag in builds:
            print(emit(options.out_dir or options.prefix / "wheels", libraries, tag))
    except (OSError, ValueError) as err:
        parser.error(str(err))


if __name__ == "__main__":
    main()

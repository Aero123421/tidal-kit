"""Create the self-contained Zig source dependency without native binaries."""
from gzip import GzipFile
from io import BytesIO
import os
from pathlib import Path
import posixpath
import re
import tarfile

ROOT = Path(__file__).resolve().parents[1]


# The SDK uses literal relative paths for local imports and font data.
# Skip comments and quoted or multiline text containing example imports.
_REFERENCE = re.compile(
    r"""//[^\n]* | \\\\[^\n]* | "(?:[^"\\\n]|\\.)*" | '(?:[^'\\\n]|\\.)*'
      | @(import|embedFile)\s*\(\s*"([^"\n]+)"\s*\)""", re.X)


def framework_files(root):
    """Check the same framework source set used by tools/new.zig."""
    names = set()
    for base, dirs, files in os.walk(root / "src"):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("node_modules", "zig-out")]
        relative = Path(base).relative_to(root)
        names.update((relative / f).as_posix() for f in files if f.endswith(".zig"))
    names.update(path.relative_to(root).as_posix() for path in (root / "src/fonts").glob("*.bin"))
    names.add("src/root.zig")
    for name in sorted(names):
        path = root / name
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Expected a regular file at {name}. Restore the SDK files.")
        if name.endswith(".zig"):
            for match in _REFERENCE.finditer(path.read_text(encoding="utf-8")):
                kind, dep = match.groups()
                if kind is None or (kind == "import" and not dep.endswith(".zig")):
                    continue
                target = posixpath.normpath(posixpath.join(posixpath.dirname(name), dep))
                if target not in names:
                    raise ValueError(f"Missing {target} required by {name}. Restore the SDK files.")
    return names


def source_files(version):
    zon = (ROOT / "build.zig.zon").read_text()
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or f'.version = "{version}"' not in zon:
        raise ValueError("Unexpected Zig package version")
    names = {"build.zig", "build.zig.zon", "LICENSE", "NOTICE", "tools/new.zig",
             "starter/README.md", "skills/tidal-kit/SKILL.md", "examples/session.ms"}
    names.update("src/fonts/" + font for font in (
        "ui-400.bin", "ui-600.bin", "mono-400.bin", "mono-700.bin", "LICENSE-Inter.txt"))
    names.update(framework_files(ROOT))
    for pattern in ("examples/*.zig", "examples/review/*.zig", "bench/*.zig",
                    "include/*.h", "starter/*.zig",
                    "starter/build.zig.zon"):
        names.update(p.relative_to(ROOT).as_posix() for p in ROOT.glob(pattern))
    files = {}
    for name in names | {"README.md"}:
        source = ROOT / ("starter/README.md" if name == "README.md" else name)
        if source.is_symlink() or not source.is_file():
            raise ValueError(f"Invalid Zig source {source}")
        files[name] = source.read_bytes()
    return files


def build(output, version):
    files = source_files(version)
    base = "tidal-" + version
    output.mkdir(parents=True, exist_ok=True)
    artifact = output / (base + ".tar.gz")
    write_archive(artifact, base, files)
    return artifact


def write_archive(artifact, base, files, *, executables=()):
    """Create a reproducible, single-directory tarball from SDK files."""
    with artifact.open("wb") as file, GzipFile(filename="", mode="wb", fileobj=file, mtime=0) as compressed:
        with tarfile.open(fileobj=compressed, mode="w|", format=tarfile.USTAR_FORMAT) as tar:
            for name, data in sorted(files.items()):
                item = tarfile.TarInfo(base + "/" + name)
                item.size = len(data)
                item.mode = 0o755 if name in executables else 0o644
                tar.addfile(item, BytesIO(data))


if __name__ == "__main__":
    import argparse
    import sys
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, default=ROOT / "dist/zig",
                        help="directory for the source archive (default: dist/zig)")
    args = parser.parse_args()
    sys.path.insert(0, str(ROOT / "tools"))
    from versions import sdk_version
    print(build(args.output_dir, sdk_version()))

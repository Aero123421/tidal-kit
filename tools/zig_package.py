"""Create the self-contained Zig source dependency without native binaries."""
from gzip import GzipFile
from io import BytesIO
from pathlib import Path
import re
import tarfile

ROOT = Path(__file__).resolve().parents[1]


def build(output, version):
    zon = (ROOT / "build.zig.zon").read_text()
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or f'.version = "{version}"' not in zon:
        raise ValueError("Unexpected Zig package version")
    names = {"build.zig", "build.zig.zon", "LICENSE", "NOTICE", "tools/new.zig",
             "starter/README.md", "skills/tidal-kit/SKILL.md", "examples/session.ms"}
    names.update("src/fonts/" + font for font in (
        "ui-400.bin", "ui-600.bin", "mono-400.bin", "mono-700.bin", "LICENSE-Inter.txt"))
    for pattern in ("src/**/*.zig",
                    "examples/*.zig", "examples/review/*.zig", "bench/*.zig",
                    "include/*.h", "starter/*.zig",
                    "starter/build.zig.zon"):
        names.update(p.relative_to(ROOT).as_posix() for p in ROOT.glob(pattern))
    base = "tidal-" + version
    output.mkdir(parents=True, exist_ok=True)
    artifact = output / (base + ".tar.gz")
    files = {}
    for name in names | {"README.md"}:
        source = ROOT / ("starter/README.md" if name == "README.md" else name)
        if source.is_symlink() or not source.is_file():
            raise ValueError(f"Invalid Zig source {source}")
        files[name] = source.read_bytes()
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

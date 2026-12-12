"""Create the self-contained Zig source dependency without native binaries."""
from gzip import GzipFile
from io import BytesIO
from pathlib import Path
import json
import re
import tarfile

ROOT = Path(__file__).resolve().parents[1]


def build(output, version):
    zon = (ROOT / "build.zig.zon").read_text()
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or f'.version = "{version}"' not in zon:
        raise ValueError("Unexpected Zig package version")
    names = {"build.zig", "build.zig.zon", "LICENSE", "NOTICE", "examples/agents.jsonl"}
    for pattern in ("src/**/*.zig", "src/fonts/*.bin", "src/fonts/*.txt",
                    "examples/*.zig", "bench/*.zig", "include/*.h", "starter/*.zig",
                    "starter/build.zig.zon"):
        names.update(p.relative_to(ROOT).as_posix() for p in ROOT.glob(pattern))
    base = "tidal-" + version
    output.mkdir(parents=True, exist_ok=True)
    artifact = output / (base + ".tar.gz")
    with artifact.open("wb") as file, GzipFile(filename="", mode="wb", fileobj=file, mtime=0) as compressed:
        with tarfile.open(fileobj=compressed, mode="w|", format=tarfile.USTAR_FORMAT) as tar:
            for name in sorted(names | {"README.md"}):
                source = ROOT / ("starter/README.md" if name == "README.md" else name)
                if source.is_symlink() or not source.is_file():
                    raise ValueError(f"Invalid Zig source {source}")
                data = source.read_bytes()
                item = tarfile.TarInfo(base + "/" + name)
                item.size = len(data)
                item.mode = 0o644
                tar.addfile(item, BytesIO(data))
    return artifact


if __name__ == "__main__":
    print(build(ROOT / "dist/zig", json.loads((ROOT / "bindings/js/package.json").read_text())["version"]))

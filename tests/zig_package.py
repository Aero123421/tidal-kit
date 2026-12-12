"""Verify the vendored source package and an independent Zig 0.14.1 consumer."""
from importlib.util import find_spec
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import os
import subprocess
import sys
import tarfile

root = Path(__file__).resolve().parents[1]
version = json.loads((root / "bindings/js/package.json").read_text())["version"]
name = "tidal-" + version
source = root / ("dist/zig/" + name + ".tar.gz")
zig = [sys.executable, "-m", "ziglang"] if find_spec("ziglang") else ["zig"]
with TemporaryDirectory(prefix="tidal downstream ") as temp:
    work = Path(temp)
    dep = work / "vendor/tidal"
    with tarfile.open(source, mode="r:gz") as archive:
        archive.extractall(work, filter="data")
    dep.parent.mkdir()
    (work / name).rename(dep)
    for file in ("build.zig", "main.zig", "build.zig.zon"):
        content = (dep / "starter" / file).read_text()
        (work / file).write_text(content.replace('.path = ".."', '.path = "vendor/tidal"'))
    for cwd, steps in ((dep, ["test", "test-apps", "--summary", "all"]), (work, [])):
        subprocess.run([*zig, "build", "-Doptimize=ReleaseSafe", *steps], cwd=cwd,
                       timeout=420, check=True)
    exe = work / "zig-out/bin" / ("counter.exe" if os.name == "nt" else "counter")
    if not exe.is_file():
        raise RuntimeError("No consumer binary")
    print("PASS", name, "standalone consumer", exe.stat().st_size, "bytes")

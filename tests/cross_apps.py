"""Build cross-target applications in a Linux SDK and verify their file formats."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from doctor import native_host
from native_artifacts import TARGETS, check_executable, platform_tag


def tidal(*args, reject=False):
    result = subprocess.run([sys.executable, "-I", ROOT / "tidal", *args], capture_output=True, timeout=300)
    if bool(result.returncode) != reject or b"Traceback" in result.stderr:
        raise AssertionError((args, result.returncode, result.stderr[-1000:]))
    return result.stdout


def exercise(work, dist):
    host = native_host()[0]
    for language in ("python", "c", "zig"):
        app = work / language
        prefix = [] if language == "zig" else ["--prefix", dist / host]
        tidal("new", language, app, "--template", "counter", *prefix)
        for target, library in TARGETS.items():
            if host == target:
                continue
            options = ["--target", target, "--json"]
            if language != "zig":
                if language == "c":
                    tidal("package", app, *options, "--prefix", dist / host, reject=True)
                options += ["--prefix", dist / target]
            details = json.loads(tidal("build", app, *options))
            assert details["target"] == target
            folder = Path(details["path"])
            if language == "python":
                for name in ("tidal", "tidal_pixels"):
                    file = library.with_name(library.name.replace("tidal.", name + "."))
                    actual = (folder / "tidal" / file.name).read_bytes()
                    assert actual == (dist / target / file).read_bytes()
                    platform_tag(target, actual)
            else:
                exe = folder / details["command"][0]
                check_executable(exe, target)
                for other in set(TARGETS) - {target}:
                    try:
                        check_executable(exe, other)
                    except ValueError:
                        continue
                    raise AssertionError(f"{target} accepted as {other}")
            print(f"PASS {language} {target} format", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, default=ROOT / "dist")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="tidal other targets ") as base:
        exercise(Path(base), args.dist.resolve())

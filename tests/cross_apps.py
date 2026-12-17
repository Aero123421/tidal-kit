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
    return result.stderr if reject else result.stdout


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


def check_go(work):
    app = work / "go portable"
    single = work / "go host"
    tidal("new", "go", single, "--prefix", ROOT / "dist/linux-x64")
    tidal("build", single, "--target", "linux-arm64", reject=True)
    tidal("new", "go", app, "--template", "counter", "--portable")
    assert b"Apple SDK" in tidal("build", app, "--target", "macos-arm64", reject=True)
    for target in ("linux-arm64", "windows-x64"):
        details = json.loads(tidal("build", app, "--target", target, "--json"))
        assert details["target"] == target
        check_executable(Path(details["path"]) / details["command"][0], target)
        print(f"PASS Go portable {target} format", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, default=ROOT / "dist")
    parser.add_argument("--go", action="store_true", help="also check Go with a full SDK on Linux x64")
    args = parser.parse_args()
    if args.go and (native_host()[0] != "linux-x64" or args.dist.resolve() != ROOT / "dist"):
        parser.error("--go uses the full SDK's dist/ from a Linux x64 builder")
    with TemporaryDirectory(prefix="tidal other targets ") as base:
        exercise(Path(base), args.dist.resolve())
        if args.go:
            check_go(Path(base))

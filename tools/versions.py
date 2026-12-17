"""Check coordinated releases against the Zig package. ABI numbers are independent."""
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def read_version(file, pattern):
    match = re.search(pattern, (ROOT / file).read_text(encoding="utf-8"), re.MULTILINE)
    if not match:
        raise ValueError(f"No version in {file}")
    return match[1]


def sdk_version(root=ROOT):
    return read_version(root / "build.zig.zon", r'^\s*\.version = "(\d+\.\d+\.\d+)",')


def python_binding_version(root=ROOT):
    """Check the binding as text, without importing it or opening the native libraries."""
    version = sdk_version(root)
    binding = read_version(root / "bindings/python/tidal.py", r'^__version__ = "([^"]+)"')
    if binding != version:
        raise ValueError(f"Restore the Python binding matching this SDK version ({version}). Found {binding}.")
    return version


def check():
    version = python_binding_version()

    def expect(file, actual, expected=version):
        if actual != expected:
            raise ValueError(f"{file}: expected {expected}, found {actual}")

    for name, pattern in (
        ("bindings/zig17/build.zig.zon", r'^\s*\.version = "([^"]+)"'),
        ("starter/build.zig.zon", r'^\s*\.version = "([^"]+)"'),
        ("bindings/rust/Cargo.toml", r'^version = "([^"]+)"'),
        ("bindings/rust/Cargo.lock", r'^name = "tidal-kit"\nversion = "([^"]+)"'),
        ("bindings/react/host.js", r'^\s*rendererVersion: "([^"]+)"'),
        ("site/index.html", r'<span id="release">v(\d+\.\d+\.\d+)</span>'),
        ("CHANGELOG.md", r'^## (\d+\.\d+\.\d+)\b'),
    ):
        expect(name, read_version(name, pattern))
    for binding in ("rust", "go", "zig17", "js"):
        for name in ("LICENSE", "NOTICE"):
            file = ROOT / "bindings" / binding / name
            if file.read_bytes() != (ROOT / name).read_bytes():
                raise ValueError(f"Refresh {file.relative_to(ROOT)} from {name}")
    go = "bindings/go/go.mod"
    expect(go, read_version(go, r'^module (.+)$'),
           "github.com/Aero123421/tidal-kit/bindings/go/v" + version.split(".")[0])
    creator = json.loads((ROOT / "bindings/create-tidal-kit/package.json").read_bytes())
    expect("create-tidal-kit", creator["version"])
    expect("create-tidal-kit core", creator["dependencies"]["tidal-kit"])
    for name in ("js", "react", "solid"):
        base = ROOT / "bindings" / name
        pkg = json.loads((base / "package.json").read_text())
        expect(name, pkg["version"])
        if name != "js":
            lock = json.loads((base / "package-lock.json").read_text())
            expect(name, lock["version"])
            for key in ("", "../js"):
                expect(name, lock["packages"][key]["version"])
            for meta in (pkg, lock["packages"][""]):
                expect(name, meta["peerDependencies"]["tidal-kit"], "^2.0.0")
    return version


if __name__ == "__main__":
    print("PASS release metadata", check())

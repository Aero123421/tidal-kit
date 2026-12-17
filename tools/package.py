"""Build the local SDK ZIP and standalone Rust and Go archives. Never publishes."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tarfile
import tempfile
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from zig_package import build as zig_package, write_archive
from new import library_files
from verify import STATIC_TARGETS, WEB_OUTPUTS, native_outputs
from skill_package import build as skill_package
import versions
import zig_starters
VERSION = versions.sdk_version()
SKIP = {"node_modules", "target", "__pycache__", "zig-out", ".zig-cache", ".verify", ".venv", ".git",
        "dist", ".mypy_cache", ".pytest_cache", ".venv-ssh"}
# Local examples can leave executables and shared libraries beside the source.
# The SDK's native artifacts come only from the target-specific lists below.
BUILD_OUTPUTS = {".a", ".dll", ".dylib", ".exe", ".lib", ".o", ".obj", ".pdb", ".pyc", ".so",
                 ".tgz", ".tmp", ".whl"}


def normalize_npm(archive):
    """Keep npm's file selection and contents, independent of checkout modes."""
    files = {}
    with tarfile.open(archive, "r:gz") as tar:
        for entry in tar:
            path = PurePosixPath(entry.name).relative_to("package")
            if not entry.isfile() or not path.parts or ".." in path.parts or path.as_posix() in files:
                raise ValueError(f"Unexpected npm archive member {entry.name}")
            with tar.extractfile(entry) as data:
                files[path.as_posix()] = data.read()

    # Zig may emit executable Wasm. npm also inherits the caller's umask.
    # Only commands declared in package.json should be executable.
    commands = json.loads(files["package.json"]).get("bin", {})
    paths = [commands] if isinstance(commands, str) else commands.values()
    bins = {PurePosixPath(path).as_posix() for path in paths}
    if not bins.issubset(files):
        raise ValueError(f"Missing npm commands in {archive.name}")
    write_archive(archive, "package", files, executables=bins)


def collect():
    names = set(map(Path, ("README.md", "README.en.md", "README.ja.md", "CHANGELOG.md", "SECURITY.md",
        "CONTRIBUTING.md", "CONTRIBUTING.ja.md", "LICENSE", "NOTICE", "build.zig", "build.zig.zon", "demo.sh",
        "demo.ps1", "tidal", ".gitignore", ".gitattributes", *WEB_OUTPUTS)))
    for tree in ("src", "examples", "bench", "include", "docs", "bindings", "tests",
                 "starter", "tools", "playground", ".github", "reports", "skills", "site"):
        for root, dirs, files in os.walk(tree):
            dirs[:] = [d for d in dirs if d not in SKIP]
            for name in files:
                file = Path(root, name)
                if file.suffix.lower() in BUILD_OUTPUTS or name == ".DS_Store":
                    continue
                # On Unix, go build ./cmd/pick writes bindings/go/pick.
                if file.parent == Path("bindings/go") and (file.parent / "cmd" / name / "main.go").is_file():
                    continue
                if file.is_symlink():
                    raise ValueError(f"Unexpected symlink {file}")
                names.add(file)

    for file in map(Path, native_outputs()):
        if file.suffix == ".h" and file.read_bytes() != Path("include", file.name).read_bytes():
            raise ValueError(f"Stale header in {file.parent}")
        names.add(file)

    names.add(zig_package(Path("dist/zig"), VERSION))
    names.add(skill_package(Path("dist/skills")))
    # Use only the packages built now. Old files in dist are never bundled.
    with tempfile.TemporaryDirectory() as temp:
        dest = Path(temp).resolve()
        subprocess.run([sys.executable, "bindings/python/build_wheels.py", "--out", temp], check=True)
        for package in ("js", "react", "solid", "create-tidal-kit"):
            path = Path("bindings", package)
            info = json.loads((path / "package.json").read_text())
            if info["version"] != VERSION or info["license"] != "MIT":
                raise ValueError(f"Inconsistent package metadata in {path}")
            subprocess.run(["npm", "pack", "--ignore-scripts", "--silent", "--pack-destination",
                            str(dest)], cwd=path, check=True)
        for ext, folder in (("whl", "wheels"), ("tgz", "npm")):
            products = list(dest.glob("*." + ext))
            if len(products) != (len(STATIC_TARGETS) if ext == "whl" else 4):
                raise ValueError(f"Unexpected number of {ext} packages")
            for item in products:
                if ext == "tgz":
                    normalize_npm(item)
                target = Path("dist", folder, item.name)
                target.parent.mkdir(exist_ok=True, parents=True)
                target.write_bytes(item.read_bytes())
                names.add(target)

    for file in names:
        if not file.is_file() or file.is_symlink():
            raise ValueError(f"Missing or invalid source {file}")
        if file.suffix == ".md":
            prose = re.sub(r"^`{3}.*?^`{3}", "", file.read_text(encoding="utf-8"), flags=re.M | re.S)
            prose = re.sub(r"`[^`\n]*`", "", prose)
            for link in re.findall(r'\]\(([^)#\n ]+)', prose):
                if "://" not in link:
                    ref = (file.parent / link).resolve().relative_to(ROOT)
                    if ref not in names and not any(ref in p.parents for p in names):
                        raise ValueError(f"Missing local link from {file} to {ref}")
    return sorted(names)


def native_packages(staging):
    """Prepare standalone dependencies beside the ZIP, one target per archive."""
    for language in ("rust", "go"):
        for target in STATIC_TARGETS:
            base = f"tidal-kit-{language}-{VERSION}-{target}"
            archive = staging / (base + ".tar.gz")
            files = library_files(language, ROOT / "dist" / target, target)
            write_archive(archive, base, files)
            yield archive


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "release")
    out = parser.parse_args().out.resolve()
    os.chdir(ROOT)
    out.mkdir(parents=True, exist_ok=True)
    versions.check()
    subprocess.run([sys.executable, "playground/build.py"], check=True)
    subprocess.run([sys.executable, "playground/session.py"], check=True)
    for player in ("studio", "demo"):
        subprocess.run([sys.executable, f"playground/{player}.py", "--verify"], check=True)
    for name in ("tidal.wasm", "pixel.wasm"):
        if Path("bindings/js", name).read_bytes() != Path("zig-out/lib", name).read_bytes():
            raise ValueError(f"Outdated {name}. Rebuild with sh tools/build_dist.sh")
    if Path("src/fonts/LICENSE-Inter.txt").read_bytes() != Path("bindings/js/LICENSE-Inter.txt").read_bytes():
        raise ValueError("Font license mismatch")
    starters = zig_starters.generate()
    files = sorted([*collect(), *starters])
    target = out / f"TidalKit-{VERSION}.zip"
    sums = []
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        staged = Path(tmp, target.name)
        with ZipFile(staged, "w", compression=ZIP_DEFLATED, compresslevel=9) as z:
            def add(name, blob, executable=False):
                record = ZipInfo("tidal-kit/" + name, (2026, 1, 1, 0, 0, 0))
                record.create_system = 3
                record.external_attr = (0o100755 if executable else 0o100644) << 16
                z.writestr(record, blob, compress_type=ZIP_DEFLATED, compresslevel=9)
            for source in files:
                data = starters[source] if source in starters else source.read_bytes()
                name = source.as_posix()
                add(name, data, "bin" in source.parts or source.suffix == ".sh" or name in ("bindings/js/cli.js", "bindings/create-tidal-kit/index.js", "tidal"))
                sums.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
            add("SHA256SUMS", "".join(sums).encode())
        staging = Path(tmp)
        products = list(native_packages(staging))
        products.append(staged)
        for product in products:
            digest = hashlib.sha256(product.read_bytes()).hexdigest()
            (staging / (product.name + ".sha256")).write_bytes(f"{digest}  {product.name}\n".encode())
        for product in products:
            name = product.name
            print(f"{product.stat().st_size} bytes  {name}")
            product.replace(out / name)
            (staging / (name + ".sha256")).replace(out / (name + ".sha256"))
    print(f"{len(files)} SDK files, {len(products) - 1} native dependencies")


if __name__ == "__main__":
    main()

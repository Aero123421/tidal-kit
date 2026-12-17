"""Assemble and verify a local release directory after sh tools/build_dist.sh. Never uploads."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import BadZipFile, ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from c_sdk import sdk_files
from portable_deps import portable_files
from release_manifest import digest_file, verify_manifest, write_manifest
from verify import STATIC_TARGETS
from versions import sdk_version
from zig_package import write_archive


def revision(explicit):
    if (ROOT / ".git").exists():
        def git(*args):
            return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()
        if git("status", "--porcelain", "--untracked-files=all"):
            raise ValueError("Use a clean checkout for release assembly.")
        head = git("rev-parse", "HEAD")
        if explicit and explicit != head:
            raise ValueError("Revision must match HEAD.")
        return head
    if not explicit or not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", explicit):
        raise ValueError("From a source archive pass --revision with its full Git commit hash.")
    return explicit


def check_sources(sdk, commit):
    """Reject ignored local files and source drift, including during assembly."""
    listing = subprocess.check_output(["git", "ls-tree", "-rz", commit], cwd=ROOT)
    blobs = {}
    for entry in listing.split(b"\0"):
        if entry:
            prefix, path = entry.split(b"\t", 1)
            mode, kind, digest = prefix.split()
            if kind != b"blob" or mode not in (b"100644", b"100755"):
                raise ValueError(f"Unsupported Git entry: {path!r}")
            blobs[path.decode("utf-8")] = digest.decode("ascii")
    with ZipFile(sdk) as archive:
        for path in archive.namelist():
            name = path.removeprefix("tidal-kit/")
            if name.startswith("dist/") or name == "SHA256SUMS":
                continue
            expected = blobs.pop(name, None)
            if expected is None:
                raise ValueError(f"Unexpected source in SDK: {name}")
            payload = archive.read(path)
            # Git object ID, independent of the release's SHA-256 checksums.
            data = f"blob {len(payload)}\0".encode() + payload
            actual = hashlib.new("sha1" if len(expected) == 40 else "sha256", data, usedforsecurity=False)
            if actual.hexdigest() != expected:
                raise ValueError(f"SDK source differs from recorded revision: {name}")
    if blobs:
        raise ValueError(f"Missing source in SDK: {min(blobs)}")


def unpack_products(sdk, stage, manylinux):
    # Use exact products in the finished SDK. Old files under dist/ must
    # never be promoted just because their names match a glob.
    counts = {"npm": 4, "zig": 1, "skills": 1, "wheels": len(STATIC_TARGETS)}
    with ZipFile(sdk) as archive:
        for channel, expected in counts.items():
            prefix = "tidal-kit/dist/" + channel + "/"
            entries = [p for p in archive.namelist() if p.startswith(prefix)]
            if len(entries) != expected:
                raise ValueError(f"Expected {expected} {channel} packages in the SDK")
            if manylinux and channel == "wheels":
                continue
            for path in entries:
                name = path[len(prefix):]
                if Path(name).name != name or not name:
                    raise ValueError(f"Invalid package path: {path}")
                with (stage / name).open("xb") as dest:
                    dest.write(archive.read(path))
    if manylinux:
        with TemporaryDirectory(dir=stage.parent) as directory:
            subprocess.run([sys.executable, "-I", ROOT / "tools/prepare_wheels.py",
                            "--out", directory], cwd=ROOT, check=True)
            for path in Path(directory).glob("*.whl"):
                shutil.copyfile(path, stage / path.name)


def extras(stage, sdk, version):
    # Build the channel definitions last. They pin the SHA of the complete SDK,
    # so including them *inside* that ZIP would create a circular dependency.
    with TemporaryDirectory(dir=stage.parent) as temp:
        for tool, name, options in (("cli_channels", "channels", ["--sdk", sdk]), ("site", "site", [])):
            directory = Path(temp) / name
            subprocess.run([sys.executable, "-I", ROOT / f"tools/{tool}.py", *options, "--out", directory],
                           cwd=ROOT, check=True)
            files = {path.relative_to(directory).as_posix(): path.read_bytes()
                     for path in directory.rglob("*") if path.is_file()}
            base = f"tidal-kit-{name}-{version}"
            if name == "channels":
                (stage / "install-tidal.py").write_bytes(files["install-tidal.py"])
            write_archive(stage / (base + ".tar.gz"), base, files)


def assemble(out, commit, manylinux):
    if out.exists() or out.is_symlink():
        raise ValueError(f"Choose a new release directory: {out}")
    version = sdk_version()
    out.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=out.parent) as tmp:
        stage = Path(tmp) / "release"
        subprocess.run([sys.executable, "-I", ROOT / "tools/package.py", "--out", stage], cwd=ROOT, check=True)
        sdk = stage / f"TidalKit-{version}.zip"
        if (ROOT / ".git").exists():
            check_sources(sdk, commit)
        unpack_products(sdk, stage, manylinux)
        extras(stage, sdk, version)
        for target in STATIC_TARGETS:
            base = f"tidal-kit-c-{version}-{target}"
            write_archive(stage / (base + ".tar.gz"), base, sdk_files(ROOT / "dist" / target, target))
        for language in ("go", "rust"):
            base = f"tidal-kit-{language}-{version}-portable"
            write_archive(stage / (base + ".tar.gz"), base, portable_files(language))
        for path in sorted(stage.iterdir()):
            sidecar = stage / (path.name + ".sha256")
            if path.suffix != ".sha256" and not sidecar.exists():
                sidecar.write_bytes(f"{digest_file(path)}  {path.name}\n".encode())
        index = write_manifest(stage, version, commit)
        targets = [item["platform"] for item in index["artifacts"] if item["format"] == "whl"]
        if len(targets) != len(STATIC_TARGETS) or set(targets) != set(STATIC_TARGETS):
            raise ValueError(f"Incomplete wheel matrix: {targets}")
        pin = digest_file(stage / "SHA256SUMS")
        verify_manifest(stage, sha256=pin)
        stage.rename(out)
    print(f"Verified {len(index['artifacts'])} local artifacts in {out}\n{pin}  SHA256SUMS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True, help="new directory outside the source trees")
    parser.add_argument("--revision", help="source archive's full Git commit, defaults to HEAD in a checkout")
    parser.add_argument("--manylinux", action="store_true", help="prepare audited standalone Linux wheels")
    args = parser.parse_args()
    try:
        assemble(args.out.absolute(), revision(args.revision), args.manylinux)
    except (ValueError, OSError, subprocess.CalledProcessError, BadZipFile) as exc:
        parser.exit(1, f"Cannot stage release: {exc}\n")


if __name__ == "__main__":
    main()

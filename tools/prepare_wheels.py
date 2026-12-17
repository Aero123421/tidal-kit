"""Stage index-ready wheels from trusted SDK prefixes, offline. See docs/WHEELS.md."""
import argparse
import base64
import csv
from email.parser import BytesParser
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import BadZipFile, ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bindings/python"))
import build_wheels as builder

LINUX = {"linux-x64": "x86_64", "linux-arm64": "aarch64"}


def validate(path, libraries, tag, platforms):
    """Allow policy tags and RECORD to change, but no grafts or payload edits."""
    expected = builder.contents(libraries, tag)
    wheel = f"{builder.INFO}/WHEEL"
    record = f"{builder.INFO}/RECORD"
    names = {f"py3-none-{platform}" for platform in platforms}
    filename = f"{builder.DIST}-py3-none-{'.'.join(sorted(platforms))}.whl"
    if path.name != filename:
        raise ValueError(f"Expected {filename}, got {path.name}")
    with ZipFile(path) as archive:
        members = [item.filename for item in archive.infolist() if not item.is_dir()]
        if sorted(members) != sorted(expected):
            raise ValueError(f"{path.name}: unexpected, missing or duplicate files")
        fields = BytesParser().parsebytes(archive.read(wheel))
        if (sorted(fields.get_all("Tag", [])) != sorted(names)
                or fields["Root-Is-Purelib"] != "false" or fields["Wheel-Version"] != "1.0"):
            raise ValueError(f"{path.name}: invalid WHEEL metadata")
        rows = [[record, "", ""]]
        for name in members:
            if name == record:
                continue
            data = archive.read(name)
            if name != wheel and data != expected[name]:
                raise ValueError(f"{path.name}: changed {name}")
            digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=")
            rows.append([name, "sha256=" + digest.decode("ascii"), str(len(data))])
        if sorted(csv.reader(archive.read(record).decode().splitlines())) != sorted(rows):
            raise ValueError(f"{path.name}: invalid RECORD")


def prepare(dist, target, work):
    libraries, tag = builder.native(dist, target)
    path = builder.emit(work / "raw", libraries, tag)
    platforms = [tag.removeprefix("py3-none-")]
    if target in LINUX:
        arch = LINUX[target]
        platforms = [f"manylinux_2_17_{arch}", f"manylinux2014_{arch}"]
        # Let auditwheel enforce the policy and write both the PEP 600 tag and
        # its legacy alias. Never substitute a filename edit on failure.
        # Explicit --plat choices are host-specific. The oldest aarch64
        # policy is 2.17, so auto must produce exactly that or validate fails.
        policy = "auto" if arch == "aarch64" else platforms[0]
        repaired = work / target
        # auditwheel copies the temporary directory modes into ZIP entries.
        # Pin only the child process's mask inside our private staging tree.
        subprocess.run(["auditwheel", "repair", "--only-plat", "--plat", policy,
                        "-w", repaired, path], check=True, umask=0o022,
                       env={**os.environ, "SOURCE_DATE_EPOCH": "315532800"})
        path, = repaired.glob("*.whl")
    validate(path, libraries, tag, platforms)
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, default=ROOT / "dist")
    parser.add_argument("--out", type=Path, required=True, help="new or empty wheelhouse")
    parser.add_argument("--target", action="append", choices=builder.TARGETS, help="repeat for a subset")
    args = parser.parse_args()
    try:
        targets = dict.fromkeys(args.target or builder.TARGETS)
        if LINUX.keys() & targets.keys() and sys.platform != "linux":
            raise ValueError("Prepare manylinux wheels on Linux with auditwheel and patchelf on PATH")
        out = args.out.resolve()
        if out.exists() and any(out.iterdir()):
            raise ValueError(f"Expected an empty wheelhouse at {out}")
        out.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
            wheels = [prepare(args.dist, target, Path(tmp)) for target in targets]
            out.mkdir(exist_ok=True)
            for path in wheels:
                print(path.replace(out / path.name))
    except (OSError, ValueError, BadZipFile, subprocess.CalledProcessError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()

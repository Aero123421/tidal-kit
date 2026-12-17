"""Check offline pip selection on every target and run the host wheel."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(ROOT / "bindings/python"))
sys.path.insert(0, str(ROOT / "tools"))
import build_wheels as builder
from compat_wheel import check_wheel_sources
from verify import host


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, default=ROOT / "dist")
    parser.add_argument("--target", action="append", choices=builder.TARGETS)
    parser.add_argument("--render", action="store_true", help="validate the PyPI page with readme-renderer[md]")
    args = parser.parse_args()
    if args.render:
        from readme_renderer.markdown import render
        page = render((ROOT / "bindings/python/WHEEL.md").read_text(encoding="utf-8"))
        if not page or page.count("<pre") != 3 or "Draw your first frame" not in page:
            raise ValueError("Incomplete PyPI Markdown rendering")
    targets = dict.fromkeys(args.target or builder.TARGETS)
    with tempfile.TemporaryDirectory(prefix="tidal wheels ") as tmp:
        folder = Path(tmp)
        out = folder / "wheelhouse"
        command = [sys.executable, ROOT / "tools/prepare_wheels.py", "--dist", args.dist.resolve(),
                   "--out", out]
        for target in targets:
            command.extend(["--target", target])
        if any(target.startswith("linux-") for target in targets):
            subprocess.run(command, check=True, cwd=folder, umask=0o022)
            other = folder / "restrictive"
            subprocess.run([*command, "--out", other], check=True, cwd=folder, umask=0o077)
            for wheel in out.glob("*.whl"):
                if wheel.read_bytes() != (other / wheel.name).read_bytes():
                    raise ValueError(f"{wheel.name} changed with the builder's umask")
        else:
            subprocess.run(command, check=True, cwd=folder)
        if len(list(out.iterdir())) != len(targets):
            raise ValueError("Expected one wheel per target")
        env = {**os.environ, "PIP_CONFIG_FILE": os.devnull}
        for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "PYTHONPATH"):
            env.pop(key, None)
        for target in targets:
            libraries, tag = builder.native(args.dist, target)
            platform = tag.removeprefix("py3-none-").replace("linux_", "manylinux_2_17_")
            selected = folder / target
            subprocess.run([sys.executable, "-I", "-m", "pip", "--isolated", "--disable-pip-version-check",
                            "download", "--no-cache-dir", "--no-index", "--only-binary=:all:",
                            "--python-version", "3.9", "--abi", "none",
                            "--find-links", out, "--dest", selected, "--platform", platform,
                            f"tidal-kit=={builder.VERSION}"], cwd=folder, env=env, check=True)
            wheel, = selected.glob("*.whl")
            with ZipFile(wheel) as archive:
                check_wheel_sources(archive)
                for name, data in libraries.items():
                    if archive.read(name) != data:
                        raise ValueError(f"Wrong library in {wheel.name}: {name}")
            if target == host()[0]:
                subprocess.run([sys.executable, "-I", ROOT / "tests/compat_wheel.py", "--wheel", wheel],
                               cwd=folder, env=env, check=True)
        # A failed audit must leave no partial or generic Linux release.
        if any(target.startswith("linux-") for target in targets):
            rejected = folder / "failed"
            failed = subprocess.run([*command, "--out", rejected], cwd=folder,
                                    env={**env, "PATH": str(folder)}, capture_output=True)
            if not failed.returncode or b"auditwheel" not in failed.stderr or list(rejected.glob("*")):
                raise ValueError("Missing auditwheel should stop preparation before staging any wheels")


if __name__ == "__main__":
    main()

"""Test the current host's native wheel from a fresh install prefix, offline."""
import argparse
import os
from pathlib import Path
from shutil import copyfile
import subprocess
import sys
from tempfile import TemporaryDirectory
import venv

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from verify import host


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    args = parser.parse_args()
    target, shared = host()
    with TemporaryDirectory(prefix="tidal wheel ") as tmp:
        temp = Path(tmp)
        library = temp / target / shared
        library.parent.mkdir(parents=True)
        copyfile(args.prefix / shared, library)
        subprocess.run([sys.executable, ROOT / "bindings/python/build_wheels.py",
                        "--prefix", temp, "--target", target], cwd=temp, check=True)
        wheel, = (temp / "wheels").glob("*.whl")
        env = temp / "venv"
        venv.EnvBuilder(with_pip=True).create(env)
        python = env / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
        subprocess.run([python, "-I", "-m", "pip", "--isolated", "--disable-pip-version-check",
                        "install", "--no-index", "--no-deps", wheel], cwd=temp, check=True)
        subprocess.run([python, "-I", ROOT / "bindings/python/test_tidal.py"],
                       cwd=temp, check=True)
        print(f"PASS isolated wheel {wheel.name}")


if __name__ == "__main__":
    main()

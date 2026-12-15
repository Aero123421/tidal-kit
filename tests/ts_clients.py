"""Compile the JavaScript-compatible parity fixtures without a Node TS loader."""
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def compile_clients(directory, env, *files):
    tsc = (shutil.which(os.environ.get("TSC", "tsc"))
           or ROOT / "bindings/react/node_modules/.bin/tsc")
    if not Path(tsc).is_file():
        raise SystemExit("TypeScript compiler not found. Set TSC to the path to tsc.")
    # No DOM types or @types/node. Each control should work with just the
    # packaged declarations. Leave diagnostics on stdout for test runners.
    subprocess.run([Path(tsc).resolve(), *files, "--strict", "--module", "NodeNext",
                    "--target", "ES2022", "--lib", "ES2022", "--outDir", "compiled"],
                   cwd=directory, env=env, check=True, timeout=180)

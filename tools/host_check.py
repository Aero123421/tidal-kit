"""Local diagnostics for an unpacked release. No installs or uploads."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "tools"))
from verify import host

PYTHON = [sys.executable, "-I", "-B", "-X", "utf8"]


def inspect_release(work):
    # All subprocesses use an empty working directory outside the package.
    env = os.environ.copy()
    for key in ("NODE_OPTIONS", "NODE_COMPILE_CACHE", "NODE_V8_COVERAGE", "PYTHONPATH", "PYTHONHOME"):
        env.pop(key, None)
    env.update(PYTHONDONTWRITEBYTECODE="1", PYTHONNOUSERSITE="1", PYTHONUTF8="1",
               ZIG_GLOBAL_CACHE_DIR=str(work / "global"),
               ZIG_LOCAL_CACHE_DIR=str(work / "local"))

    def run(cmd, timeout, capture=False):
        return subprocess.run(cmd, cwd=work, env=env, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL,
                              timeout=timeout, check=True).stdout

    def version(cmd, option="version"):
        if not cmd:
            return None
        try:
            output = run([*cmd, option], 15, capture=True).strip()
        except (OSError, subprocess.SubprocessError):
            return None
        match = re.fullmatch(rb"v?(\d{1,4}\.\d{1,4}\.\d{1,4})", output)
        return match[1].decode() if match else None

    checks = {}

    def check(name, cmd, skip=None, snapshot=False):
        if skip:
            checks[name] = {"status": "skipped", "reason": skip}
            return
        try:
            output = run(cmd, 180 if name == "compat" else 60, capture=snapshot)
            if snapshot and (b"Sample replay" not in output or "▀".encode() not in output
                             or b"PNG unavailable" in output):
                checks[name] = {"status": "fail", "reason": "unexpected-snapshot"}
            else:
                checks[name] = {"status": "pass"}
        except subprocess.TimeoutExpired:
            checks[name] = {"status": "fail", "reason": "timeout"}
        except subprocess.CalledProcessError as error:
            checks[name] = {"status": "fail", "exit_code": error.returncode}
        except OSError:
            checks[name] = {"status": "fail", "reason": "could-not-start"}

    try:
        target = host()[0]
    except ValueError:
        target = None
    try:
        digest = hashlib.sha256((ROOT / "SHA256SUMS").read_bytes()).hexdigest()
    except OSError:
        digest = None
    verify = [*PYTHON, ROOT / "tools/verify.py"]
    check("manifest", [*verify, "--files-only"])
    blocked = None if checks["manifest"]["status"] == "pass" and digest else "manifest-failed"
    native = blocked or (None if target else "unsupported-host")
    prefix = ROOT / "dist" / (target or "unsupported")
    check("native", [*verify, "--build", prefix, "--expect-host", target], native)
    check("console", [*PYTHON, ROOT / "tests/platform_console.py", "--prefix", prefix], native)

    node = shutil.which("node")
    zig = ([*PYTHON, "-m", "ziglang"] if importlib.util.find_spec("ziglang") else
           ["zig"] if shutil.which("zig") else None)
    needs_node = blocked or (None if node else "node-unavailable")
    check("compat", [*PYTHON, ROOT / "tests/compat.py", "--prefix", prefix,
                     "--wasm-dir", ROOT / "bindings/js"],
          native or needs_node or (None if zig else "zig-unavailable"))
    check("session", [node, ROOT / "examples/session.mjs", "--snapshot"], needs_node,
          snapshot=True)

    runtime = {"python": platform.python_version(), "node": None, "zig": None}
    if not blocked:
        runtime["node"] = version([node], "--version") if node else None
        runtime["zig"] = version(zig)
    statuses = {entry["status"] for entry in checks.values()}
    overall = "fail" if "fail" in statuses or not target or not digest else (
        "partial" if "skipped" in statuses else "pass")
    return {"schema": 1, "status": overall, "target": target,
            "os": sys.platform, "arch": platform.machine().lower() if target else "unsupported",
            "runtime": runtime, "manifest_sha256": digest, "checks": checks}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="create a new JSON file instead of printing")
    parser.add_argument("--require-all", action="store_true",
                        help="return exit code 1 for a partial report if any checks were skipped")
    args = parser.parse_args()
    try:
        with TemporaryDirectory(prefix="tidal host ") as folder:
            result = inspect_release(Path(folder))
        body = json.dumps(result, indent=2) + "\n"
        if args.out:
            with args.out.open("x", encoding="utf-8") as file:
                file.write(body)
        else:
            sys.stdout.write(body)
    except OSError:
        parser.error("Cannot use temporary storage or create a new output file")
    return int(result["status"] == "fail" or (args.require_all and result["status"] != "pass"))


if __name__ == "__main__":
    sys.exit(main())

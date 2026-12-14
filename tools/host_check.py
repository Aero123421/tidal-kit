"""Local diagnostics for an unpacked release. No installs or uploads."""
import argparse
import hashlib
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
from verify import STATIC_TARGETS, host, target_for, verify_files
from zig_command import zig_command

PYTHON = [sys.executable, "-I", "-B", "-X", "utf8"]
CHECKS = {"manifest", "native", "console", "compat", "session"}


def overall_status(statuses):
    if "fail" in statuses:
        return "fail"
    return "pass" if all(status == "pass" for status in statuses) else "partial"


def inspect_release(work):
    # All subprocesses use an empty working directory outside the package.
    env = os.environ.copy()
    # A relative tool directory refers to the caller's location, including
    # when the compatibility test performs its own lookup in the child.
    if env.get("PATH"):
        env["PATH"] = os.pathsep.join(os.path.abspath(p) for p in os.get_exec_path(env))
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

    node = shutil.which("node", path=env.get("PATH"))
    zig = zig_command(python=PYTHON, optional=True)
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
    overall = overall_status(statuses) if target and digest else "fail"
    return {"schema": 1, "status": overall, "target": target,
            "os": sys.platform, "arch": platform.machine().lower() if target else "unsupported",
            "runtime": runtime, "manifest_sha256": digest, "checks": checks}


def check_report(report, digest):
    if not isinstance(report, dict) or report.get("schema") != 1:
        raise ValueError("Expected a schema 1 host report")
    system, arch = report.get("os"), report.get("arch")
    native = target_for(system, arch) if isinstance(system, str) and isinstance(arch, str) else None
    if not native or native[0] != report.get("target"):
        raise ValueError("Host target does not match the reported OS and architecture")
    target = native[0]
    if report.get("manifest_sha256") != digest:
        raise ValueError(f"{target} was checked against a different SDK manifest")
    checks = report.get("checks")
    if not isinstance(checks, dict) or checks.keys() != CHECKS:
        raise ValueError(f"Expected all five check results for {target}")
    statuses = []
    for name, entry in checks.items():
        status = entry.get("status") if isinstance(entry, dict) else None
        if status not in ("pass", "fail", "skipped"):
            raise ValueError(f"Invalid {name} result for {target}")
        statuses.append(status)
    result = overall_status(statuses)
    if report.get("status") != result:
        raise ValueError(f"Summary disagrees with individual checks for {target}")
    return target, result


def compare_reports(paths):
    """Check local files and reports without running the SDK's applications."""
    verify_files(quiet=True)
    digest = hashlib.sha256((ROOT / "SHA256SUMS").read_bytes()).hexdigest()
    targets = dict.fromkeys(STATIC_TARGETS, "missing")
    for path in paths:
        try:
            target, result = check_report(json.loads(path.read_bytes()), digest)
        except (OSError, ValueError) as error:
            raise ValueError(f"{path.name}: {error}") from error
        if targets[target] != "missing":
            raise ValueError(f"Supply only one report for {target}")
        targets[target] = result
    return {"schema": 1, "status": overall_status(targets.values()),
            "manifest_sha256": digest, "targets": targets}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="create a new JSON file instead of printing")
    parser.add_argument("--compare", type=Path, action="extend", nargs="+", metavar="REPORT",
                        help="compare host reports with the extracted SDK, showing missing targets")
    parser.add_argument("--require-all", action="store_true",
                        help="fail on skipped checks and, with --compare, on missing targets")
    args = parser.parse_args()
    try:
        if args.compare:
            result = compare_reports(args.compare)
        else:
            with TemporaryDirectory(prefix="tidal host ") as folder:
                result = inspect_release(Path(folder))
        body = json.dumps(result, indent=2) + "\n"
        if args.out:
            with args.out.open("x", encoding="utf-8") as file:
                file.write(body)
        else:
            sys.stdout.write(body)
    except FileNotFoundError:
        parser.error("Check the extracted SDK, SHA256SUMS and output directory")
    except OSError:
        parser.error("Cannot read SDK files, use temporary storage or create a new output file")
    except ValueError as error:
        parser.error(str(error))
    return int(result["status"] == "fail" or (args.require_all and result["status"] != "pass"))


if __name__ == "__main__":
    sys.exit(main())

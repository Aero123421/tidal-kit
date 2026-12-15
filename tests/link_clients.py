"""Build real C11 consumers of Tidal's shipped libraries. Runtime checks are opt-in."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path, PureWindowsPath
from platform import machine
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "tests"
sys.path.insert(0, str(ROOT / "tools"))
from doctor import archive_names
from verify import host
from zig_command import zig_command

TARGETS = {
    "linux-x64": ("x86_64-linux-gnu", "lib/lib{}.so"),
    "linux-arm64": ("aarch64-linux-gnu", "lib/lib{}.so"),
    "macos-arm64": ("aarch64-macos", "lib/lib{}.dylib"),
    "windows-x64": ("x86_64-windows-gnu", "bin/{}.dll"),
}
LIBRARIES = ("tidal", "tidal_pixels")
HEADERS = ("include/tidal.h", "include/tidal_app.h", "include/tidal_pixels.h")


def baseline(client):
    # A reference for every C entry point prevents dead stripping from turning
    # this into a check of just the functions used at runtime.
    api = (TESTS / "compat.c").read_text(encoding="utf-8")
    symbols = re.findall(r"^(?:NATIVE_)?API\((tidal_\w+),", api, flags=re.MULTILINE)
    if len(symbols) < 299 or len(symbols) != len(set(symbols)):
        raise ValueError("Incomplete ABI 1 baseline")
    refs = "\n".join(f"    slot = &check_{name};" for name in symbols)
    client.write_text(
        '#include "compat.c"\n'
        'int main(void) {\n'
        '    const void *volatile slot;\n' + refs + '\n'
        '    return !slot || tidal_version() != TIDAL_ABI_VERSION ||\n'
        '           tidal_pixels_version() != TIDAL_PIXELS_ABI_VERSION || check_textarea();\n'
        '}\n', encoding="ascii")
    return len(symbols)


def check_archive(zig, scratch, archive, windows, *, packaged):
    # Each standalone link must bring its own compiler runtime. The
    # Windows archive also carries the pixel implementation for MSVC.
    members = subprocess.check_output([*zig, "ar", "t", archive], cwd=scratch,
                                      text=True, timeout=60).splitlines()
    if not packaged:
        # Local Zig builds can embed full paths. The release rehearsal
        # must still reject an archive that wasn't normalized.
        members = [PureWindowsPath(member).name for member in members]
    expected = (["compiler_rt.obj", "tidal_pixels.obj", "tidal_static.lib.obj"]
                if windows else ["compiler_rt.o", archive + ".o"])
    if sorted(members) != expected:
        raise ValueError(f"Unexpected archive members in {archive}: {members!r}")


def check(target, prefix, execute, zig, *, static=False):
    triple, pattern = TARGETS[target]
    windows = target == "windows-x64"
    dlls = [pattern.format(name) for name in LIBRARIES]
    imports = [f"lib/{name}.lib" for name in LIBRARIES] if windows else []
    archives = ["lib/" + name for name in archive_names(target)] if static else []
    files = archives if static else dlls + imports
    with TemporaryDirectory(prefix="tidal consumers ") as folder:
        scratch = Path(folder)
        hashes = {}
        for name in [*HEADERS, *files]:
            data = (prefix / name).read_bytes()
            if name.startswith("include/") and data != (ROOT / name).read_bytes():
                raise ValueError(f"Stale header {prefix / name}")
            hashes[name] = sha256(data).hexdigest()
            (scratch / Path(name).name).write_bytes(data)

        # Only the copies next to the executables are used. Do not install
        # anything or add the build tree to the system DLL search path.
        libs = [Path(name).name for name in (archives or imports or dlls)]
        if static:
            for archive in libs:
                check_archive(zig, scratch, archive, windows,
                              packaged=prefix.resolve() == (ROOT / "dist" / target).resolve())
        # The combined link checks the entire ABI. Link each library
        # independently as well, including Windows' single static archive.
        count = baseline(scratch / "abi.c")
        jobs = [("abi", "abi.c", libs),
                ("grid", TESTS / "smoke.c", libs[:1]),
                ("pixels", TESTS / "pixel_smoke.c", libs[-1:])]
        if windows and not static:
            # Zig's GNU Windows linker can also consume PE export tables
            # directly. A stale import library cannot mask a missing export.
            jobs.append(("direct", "abi.c", [Path(name).name for name in dlls]))

        for name, source, inputs in jobs:
            out = scratch / (name + (".exe" if windows else ""))
            subprocess.run([*zig, "cc", "-target", triple, "-std=c11", "-O2",
                            "-Werror", "-DCHECK_PNG=1", "-DCHECK_PNG_STATUS=1", "-I.", "-I", TESTS,
                            source, *inputs, "-o", out], cwd=scratch, check=True, timeout=180)
            if execute:
                env = os.environ.copy()
                for variable in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES"):
                    env.pop(variable, None)
                if not static and not windows:
                    key = "DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"
                    env[key] = str(scratch)
                subprocess.run([out], cwd=scratch, stdin=subprocess.DEVNULL, env=env,
                               check=True, timeout=30)
        kind = "static" if static else "shared"
        result = {"target": target, "linkage": kind, "abi_symbols": count, "linked": [j[0] for j in jobs],
                  "execution": "native" if execute else "not-run", "sha256": hashes}
        print(f"PASS {target} {kind}, {count} ABI names, {len(jobs)} C clients, "
              f"execution={result['execution']}", flush=True)
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    which = parser.add_mutually_exclusive_group()
    which.add_argument("--target", choices=TARGETS, help="defaults to the current platform")
    which.add_argument("--all-targets", action="store_true", help="link all four dist/ targets")
    parser.add_argument("--prefix", type=Path, help="use a custom build, e.g. zig-out")
    parser.add_argument("--static", action="store_true", help="check archive contents and link without shared libraries")
    parser.add_argument("--run", action="store_true", help="also run clients on a matching host")
    parser.add_argument("--report", type=Path, help="create a new JSON evidence file on success")
    args = parser.parse_args()
    if args.all_targets and (args.prefix or args.run):
        parser.error("--all-targets uses dist/ and cannot be combined with --run or --prefix")
    if args.run and args.target and args.target != host()[0]:
        parser.error("--run requires a matching host")
    targets = list(TARGETS) if args.all_targets else [args.target or host()[0]]
    zig = zig_command()
    version = subprocess.check_output([*zig, "version"], text=True, timeout=15).strip()
    checks = [check(t, (args.prefix or ROOT / "dist" / t).resolve(), args.run, zig, static=args.static)
              for t in targets]
    if args.report:
        with args.report.open("x", encoding="utf-8") as output:
            json.dump({"host": [sys.platform, machine()], "zig": version, "checks": checks},
                      output, indent=2)
            output.write("\n")


if __name__ == "__main__":
    main()

"""Compare the native SDK with Wasm on the current host, without a terminal or npm.

Use --prefix zig-out after building native, native-static, pixels and wasm.
Pass --prefix dist/linux-arm64 --qemu-sysroot /usr/aarch64-linux-gnu to test
the Linux ARM64 release on Linux x86-64.
"""
import argparse
from importlib.util import find_spec
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parent))
from image_parity import ATLAS
from link_clients import LIBRARIES, ROOT, TARGETS, TESTS, host
from doctor import archive_names

CASES = ("document", "editor", "interaction", "live", "picker", "scale", "svg", "trace", "image")


def wasm_clients(work, prefix):
    # No directory symlinks or package installation, including on Windows.
    package = work / "node_modules/tidal-kit"
    package.mkdir(parents=True)
    source = ROOT / "bindings/js"
    for path in [source / "package.json", *source.glob("*.js")]:
        shutil.copyfile(path, package / path.name)
    shutil.copyfile(TESTS / "control_clients/run.mjs", work / "run.mjs")

    def module(filename):
        # These clients intentionally use the JS subset of TypeScript.
        dest = work / (filename.stem + ".mjs")
        shutil.copyfile(filename, dest)
        return dest.as_uri()

    def binary(name):
        file = prefix / "lib" / name
        return file if file.is_file() else source / name

    for case in CASES:
        path = TESTS / (case + "_parity")
        if case == "image":
            scenes = [module(path / (name + ".mts")) for name in ("gradient", "trace", "atlas")]
            args = [path / "main.mjs", binary("tidal.wasm"), binary("pixel.wasm"), *scenes]
            data = ATLAS
        else:
            args = [work / "run.mjs", module(path / "main.mts"), binary("tidal.wasm")]
            data = b""
        expected = subprocess.check_output(["node", *args], cwd=work, input=data, timeout=60)
        if not expected:
            raise AssertionError(f"{case}: no Wasm output")
        yield case, path / "main.c", data, expected


def check(prefix, target, runner, static):
    zig = [sys.executable, "-m", "ziglang"] if find_spec("ziglang") else ["zig"]
    triple, shared = TARGETS[target]
    windows = target == "windows-x64"
    if static:
        libraries = [prefix / "lib" / name for name in archive_names(target)]
    elif windows:
        libraries = [prefix / "lib" / (name + ".lib") for name in LIBRARIES]
    else:
        libraries = [prefix / shared.format(name) for name in LIBRARIES]

    env = os.environ.copy()
    for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES"):
        env.pop(key, None)
    if not static and not windows:
        loader = "DYLD_LIBRARY_PATH" if target == "macos-arm64" else "LD_LIBRARY_PATH"
        env[loader] = str(prefix / "lib")
    with TemporaryDirectory(prefix="tidal portable ") as directory:
        work = Path(directory)
        if windows and not static:
            for name in LIBRARIES:
                shutil.copyfile(prefix / shared.format(name), work / (name + ".dll"))
        total = 0
        for case, program, data, expected in wasm_clients(work, prefix):
            client = work / (case + (".exe" if windows else ""))
            subprocess.run([*zig, "cc", "-std=c11", "-target", triple, "-O2", "-Werror",
                            "-I", prefix / "include", program, *libraries, "-o", client],
                           cwd=work, check=True, timeout=180)
            actual = subprocess.check_output([*runner, client], cwd=work, env=env, input=data, timeout=60)
            if actual != expected:
                start = next((i for i, (a, b) in enumerate(zip(actual, expected)) if a != b),
                             min(len(actual), len(expected)))
                raise AssertionError(f"{target} {case} at byte {start}: C {actual[start:start+48]!r}, "
                                     f"Wasm {expected[start:start+48]!r}")
            total += len(actual)
            print(f"PASS {case} {len(actual)} bytes", flush=True)
    mode = "static" if static else "shared"
    print(f"PASS {target} {mode}, {len(CASES)} C and Wasm clients, {total} matching bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", default=ROOT / "zig-out", type=Path)
    parser.add_argument("--static", action="store_true")
    parser.add_argument("--qemu-sysroot", type=Path)
    options = parser.parse_args()
    target, _ = host()
    runner = []
    if options.qemu_sysroot:
        target = "linux-arm64"
        runner = ["qemu-aarch64", "-L", options.qemu_sysroot.resolve(strict=True)]
    check(options.prefix.resolve(strict=True), target, runner, options.static)

"""Check the ABI 1 baseline against installed headers, native libraries and Wasm."""
import argparse
import ctypes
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
sys.path.insert(0, str(ROOT / "tools"))
from zig_command import zig_command

CLIENT = ROOT / "tests/compat.c"
LIBS = {
    "win32": ("bin/tidal.dll", "bin/tidal_pixels.dll"),
    "linux": ("lib/libtidal.so", "lib/libtidal_pixels.so"),
    "darwin": ("lib/libtidal.dylib", "lib/libtidal_pixels.dylib"),
}


def linux_upgrade(previous, prefix):
    # A linker can satisfy calls with a compiler runtime from another DSO.
    # A normal rebuild would silently replace these imports and hide a break.
    def exports(library):
        output = subprocess.check_output(["nm", "--dynamic", "--defined-only", "--format=posix",
                                          library], text=True, timeout=30)
        return {line.split()[0] for line in output.splitlines() if line.strip()}

    if not shutil.which("nm"):
        raise ValueError("--previous-linux requires nm from binutils or LLVM")
    for path, version in zip(LIBS["linux"], ("tidal_version", "tidal_pixels_version")):
        old, new = previous / path, prefix / path
        if old.samefile(new):
            raise ValueError(f"Use a separate previous SDK for {path}")
        names = exports(old)
        if version not in names:
            raise ValueError(f"Missing {version} in {old}")
        missing = sorted(names - exports(new))
        if missing:
            raise ValueError(f"{new} lost {len(missing)} previous exports including {', '.join(missing[:8])}")
        print(f"PASS {path} retains {len(names)} previous exports including compiler runtime symbols")


def linux_link_order(prefix, directory, zig, previous=None):
    # Use independent consumers. Python already loaded its own math library
    # and would mask errors during glibc's initial IFUNC relocations.
    system_cc = shutil.which("cc")
    cc = [system_cc] if system_cc else [*zig, "cc", "-fno-sanitize=all"]
    # Zig can drop -lm and supply its own math implementations.
    math = "-l:libm.so.6" if not system_cc and platform.libc_ver()[0] == "glibc" else "-lm"
    source = CLIENT.with_name("compat_math.c")
    exe = directory / "consumer"
    env = dict(os.environ, LD_LIBRARY_PATH=str(prefix / "lib"), LD_BIND_NOW="1",
               TERM="xterm-256color", COLORTERM="truecolor", NO_COLOR="1")
    for name in ("tidal", "tidal_pixels"):
        libs = [math, "-l" + name]
        flags = ["-DCHECK_ENV"] if name == "tidal" else []
        # v2.0.0 Rust binaries may have no dependency on libm. Also check
        # taking a function address from non-position-independent code.
        orders = (libs, libs[::-1], libs[1:], ["-fno-pie", "-no-pie", *libs[::-1]])
        cases = [(prefix, order) for order in orders]
        if previous:
            cases.append((previous, libs[1:]))
        for sdk, order in cases:
            subprocess.run([*cc, "-std=c11", "-Werror", "-fno-builtin", "-I", sdk / "include",
                            "-L", sdk / "lib", f"-DVERSION={name}_version", *flags, source,
                            "-Wl,--no-as-needed", *order, "-o", exe], check=True, timeout=60)
            result = subprocess.run([exe], env=env, timeout=10)
            if result.returncode:
                raise ValueError(f"Linux consumer built with {sdk} {' '.join(order)} exited with {result.returncode}")
    print("PASS Linux consumers with libm first, last, omitted and non-PIE function pointers")
    if previous:
        print("PASS C consumers linked to previous libraries and run with the current build")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--wasm-dir", type=Path, help="default PREFIX/lib")
    parser.add_argument("--previous-linux", type=Path, metavar="OLD_PREFIX",
                        help="also check exports and run callers linked against an older Linux SDK (requires nm)")
    args = parser.parse_args()
    prefix = args.prefix.resolve()
    if args.previous_linux:
        if sys.platform != "linux":
            parser.error("--previous-linux requires a Linux host")
        linux_upgrade(args.previous_linux, prefix)
    wasm = args.wasm_dir or prefix / "lib"
    zig = zig_command()
    headers = prefix / "include"
    declared = set()
    inline = set()
    for name in ("tidal.h", "tidal_pixels.h", "tidal_app.h"):
        data = (headers / name).read_bytes()
        if (ROOT / "include" / name).read_bytes() != data:
            raise ValueError(f"Stale installed header {headers / name}")
        code = re.sub(r"/\*.*?\*/|//[^\n]*", "", data.decode("utf-8"), flags=re.S)
        # Skip the action return type in the runner's function pointer.
        declared.update(re.findall(r"\b(tidal_\w+)\s*\((?!\s*\*)", code))
        inline.update(re.findall(r"\bstatic\s+inline\s+[\w\s*]+?\b(tidal_\w+)\s*\(", code))
    baseline = CLIENT.read_text(encoding="utf-8")
    names = re.findall(r"^API\((tidal_\w+),", baseline, re.M)
    extra = re.findall(r"^NATIVE_API\((tidal_\w+),", baseline, re.M)
    helpers = re.findall(r"^INLINE_API\((tidal_\w+),", baseline, re.M)
    if sorted(helpers) != sorted(inline):
        raise ValueError(f"Header-only API mismatch: {sorted(inline)} vs {sorted(helpers)}")
    declared -= inline
    checked = set(names + extra)
    if len(names) < 216 or len(checked) < 299 or len(names + extra) != len(checked):
        raise ValueError("Invalid ABI 1 baseline")
    if checked != declared:
        raise ValueError(f"Unverified declarations: {sorted(declared - checked)}, "
                         f"missing declarations: {sorted(checked - declared)}")
    flags = ["-std=c11", "-Werror", "-I", str(headers), "-DCHECK_PNG", "-DCHECK_PNG_STATUS"]
    with TemporaryDirectory(prefix="tidal abi ") as tmp:
        obj, module = Path(tmp, "client.o"), Path(tmp, "client.wasm")
        subprocess.run([*zig, "cc", *flags, "-c", CLIENT, "-o", obj], check=True)
        if sys.platform == "linux":
            linux_link_order(prefix, Path(tmp), zig, args.previous_linux)
        native = [ctypes.CDLL(str(prefix / lib)) for lib in LIBS[sys.platform]]
        if sys.platform == "linux" and platform.machine() in ("x86_64", "aarch64"):
            # A rebuild would silently get these from libgcc or libatomic.
            # Existing v2.0.0 binaries may still need them from either DSO.
            for handle in native:
                for symbol in ("__udivti3", "__atomic_load_16", "__atomic_store_16"):
                    getattr(handle, symbol)
        for name in names + extra:
            getattr(native[int(name.startswith("tidal_pixels_"))], name)
        if native[0].tidal_version() != 1 or native[1].tidal_pixels_version() != 1:
            raise ValueError("Expected native ABI 1")
        print(f"PASS C11 signatures, {len(helpers)} inline helpers, constants and {len(checked)} native exports", flush=True)
        subprocess.run([*zig, "cc", *flags, "-target", "wasm32-freestanding", "-nostdlib",
                        "-Wl,--no-entry", CLIENT, "-o", module], check=True)
        subprocess.run(["node", CLIENT.with_suffix(".mjs"), module, wasm,
                        json.dumps(names)], check=True)


if __name__ == "__main__":
    main()

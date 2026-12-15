"""Check the ABI 1 baseline against installed headers, native libraries and Wasm."""
import argparse
import ctypes
import json
import os
from pathlib import Path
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


def linux_link_order(prefix, directory, zig):
    # A host may already use libm. With compiler-rt symbols exported,
    # glibc can fail to relocate sincos before main when libm comes first.
    # Use separate processes. Python has already loaded its math library.
    cc = ["cc"] if shutil.which("cc") else [*zig, "cc"]
    source = directory / "math.c"
    source.write_text("""#include <math.h>
#include "tidal.h"
#include "tidal_pixels.h"
int main(int argc, char **argv) {
    (void)argv;
    double sample = sin((double)argc);
    return VERSION() != 1 || !(sample > 0.84 && sample < 0.85);
}
""", encoding="ascii")
    exe = directory / "consumer"
    env = dict(os.environ, LD_LIBRARY_PATH=str(prefix / "lib"))
    for name in ("tidal", "tidal_pixels"):
        libs = ["-lm", "-l" + name]
        for order in (libs, libs[::-1]):
            subprocess.run([*cc, "-std=c11", "-Werror", "-fno-builtin", "-I", prefix / "include",
                            "-L", prefix / "lib", f"-DVERSION={name}_version", source,
                            "-Wl,--no-as-needed", *order, "-o", exe], check=True, timeout=60)
            result = subprocess.run([exe], env=env, timeout=10)
            if result.returncode:
                raise ValueError(f"Linux consumer {' '.join(order)} exited with {result.returncode}")
    print("PASS independent C consumers with libm before and after each shared library")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--wasm-dir", type=Path, help="default PREFIX/lib")
    args = parser.parse_args()
    prefix = args.prefix.resolve()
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
            linux_link_order(prefix.resolve(), Path(tmp), zig)
        native = [ctypes.CDLL(str(prefix / lib)) for lib in LIBS[sys.platform]]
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

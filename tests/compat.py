"""Check the ABI 1 baseline against installed headers, native libraries and Wasm."""
import argparse
import ctypes
from importlib.util import find_spec
import json
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
CLIENT = ROOT / "tests/compat.c"
LIBS = {
    "win32": ("bin/tidal.dll", "bin/tidal_pixels.dll"),
    "linux": ("lib/libtidal.so", "lib/libtidal_pixels.so"),
    "darwin": ("lib/libtidal.dylib", "lib/libtidal_pixels.dylib"),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--wasm-dir", type=Path, help="default PREFIX/lib")
    args = parser.parse_args()
    prefix = args.prefix.resolve()
    wasm = args.wasm_dir or prefix / "lib"
    zig = [sys.executable, "-m", "ziglang"] if find_spec("ziglang") else ["zig"]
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

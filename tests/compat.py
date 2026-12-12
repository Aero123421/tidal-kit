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
    for name in ("tidal.h", "tidal_pixels.h"):
        if (ROOT / "include" / name).read_bytes() != (headers / name).read_bytes():
            raise ValueError(f"Stale installed header {headers / name}")
    names = re.findall(r"^API\((tidal_\w+),", CLIENT.read_text(encoding="utf-8"), re.M)
    flags = ["-std=c11", "-Werror", "-I", str(headers)]
    if b"tidal_pixels_load_png(" in (headers / "tidal_pixels.h").read_bytes():
        flags.append("-DCHECK_PNG")
    else:
        names.remove("tidal_pixels_load_png")
    if b"tidal_pixels_load_png_status(" in (headers / "tidal_pixels.h").read_bytes():
        flags.append("-DCHECK_PNG_STATUS")
    else:
        names.remove("tidal_pixels_load_png_status")
    if len(set(names)) < 48 or len(names) != len(set(names)):
        raise ValueError("Invalid ABI 1 baseline")
    with TemporaryDirectory(prefix="tidal abi ") as tmp:
        obj, module = Path(tmp, "client.o"), Path(tmp, "client.wasm")
        subprocess.run([*zig, "cc", *flags, "-c", CLIENT, "-o", obj], check=True)
        native = [ctypes.CDLL(str(prefix / lib)) for lib in LIBS[sys.platform]]
        for name in names:
            getattr(native[int(name.startswith("tidal_pixels_"))], name)
        if native[0].tidal_version() != 1 or native[1].tidal_pixels_version() != 1:
            raise ValueError("Expected native ABI 1")
        print(f"PASS C11 signatures, constant values and {len(names)} native exports", flush=True)
        subprocess.run([*zig, "cc", *flags, "-target", "wasm32-freestanding", "-nostdlib",
                        "-Wl,--no-entry", CLIENT, "-o", module], check=True)
        subprocess.run(["node", CLIENT.with_suffix(".mjs"), module, wasm,
                        json.dumps(names)], check=True)


if __name__ == "__main__":
    main()

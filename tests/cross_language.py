"""Run Tidal's seven-language comparisons against one local SDK build."""
import argparse
from pathlib import Path
import shlex
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent

# Each script also runs independently. The widget and Git review tests
# compare only Zig, Rust and Go and have separate build requirements.
CASES = ("search", "image", "svg", "grid", "editor", "ansi", "screen", "live", "picker", "diff", "interaction",
         "color", "gesture", "navigation", "arrange", "flow", "fit", "excerpt", "shortcuts", "tiles", "scale",
         "palette", "document", "trace", "workspace")


def commands(prefix, cases, link):
    modes = ("shared", "static") if link == "both" else (link,)
    for case in cases:
        name = "palette_clients.py" if case == "palette" else case + "_parity.py"
        for mode in modes:
            cmd = [sys.executable, "-I", str(HERE / name), "--prefix", str(prefix)]
            if mode == "static":
                cmd.append("--static")
            if case in ("image", "search"):
                cmd.append("--typescript")
            yield case, mode, cmd


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--link", choices=("shared", "static", "both"), default="both",
                        help="native clients only, Python always uses the shared library")
    parser.add_argument("--only", choices=CASES, action="append", help="repeat to choose cases")
    parser.add_argument("--list", action="store_true", help="list selected comparisons and exit")
    args = parser.parse_args()
    cases = dict.fromkeys(args.only or CASES)
    count = 0
    for case, mode, cmd in commands(args.prefix.resolve(), cases, args.link):
        print(f"{case} ({mode})", flush=True)
        if args.list:
            continue
        # A separate interpreter is important here. Each client loads a
        # particular native library and some tests supply their own module path.
        result = subprocess.run(cmd, cwd=ROOT, stdin=subprocess.DEVNULL)
        if result.returncode:
            sys.exit(f"Failed {case} ({mode}). Reproduce with {shlex.join(cmd)}")
        count += 1
    if count:
        units = "case" if len(cases) == 1 else "cases"
        runs = "comparison" if count == 1 else "comparisons"
        print(f"PASS {count} {runs} across {len(cases)} {units}")


if __name__ == "__main__":
    main()

"""Check public search APIs against literal row indices and byte ranges.

Use --prefix zig-out or --prefix dist/linux-x64. With --static, C, Rust
and Go link archives. Python still uses the shared library. Use Node 20+
for JavaScript and add --typescript to also check the strict TS build.
"""
import argparse
from itertools import accumulate
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from review_parity import stage
from ts_clients import compile_clients
from tidal import FilterIndex, find

# Byte 0x1e separates fixture records, so LF, NUL and malformed UTF-8
# survive unchanged. The expected row:start:end values are independent
# of Tidal, Python casefold (which expands ß) and host Unicode versions.
LABELS = [
    b"", "海Kſ KS".encode(), b"k", b"s", b"\xffKS", b"k\xffs", b"KS\0A\nB",
    "Σςσ".encode(), "Straße".encode(), "CAFÉ".encode(), "Cafe\u0301".encode(),
    b"KS\0A\nB", b"." * 150 + "KſZ!".encode(), "É".encode() * 256,
    # Beria Erfe Arkab (Unicode 17) and the length-changing ram's horn fold.
    "海\U00016ea0\ua7cb".encode(), "!\U00016ebb\u0264".encode(),
]
KS = "1:3:8 4:1:3 6:0:2 11:0:2 12:150:155"
CASES = [
    ("ks", KS), ("Kſ", KS), ("\0a\nb", "6:2:6 11:2:6"), ("ς", "7:0:2"),
    ("ss", ""), ("ß", "8:4:6"), ("é", "9:3:5 13:0:2"),
    ("E\u0301", "10:3:6"), ("\ufffd", ""), ("ksz!", "12:150:157"),
    ("é" * 256, "13:0:512"), ("é" * 256 + "x", "limit"),
    ("\U00016ebb\u0264", "14:3:10 15:1:7"), ("\U00016ea0\ua7cb", "14:3:10 15:1:7"),
    ("", " ".join(f"{i}:0:0" for i in range(len(LABELS)))),
]


def python_client(lib):
    index = FilterIndex(LABELS, library=lib)
    for query, _ in CASES:
        if len(query.encode()) > 512:
            for call in (index.filter, lambda q: find(LABELS[0], q, library=lib)):
                try:
                    call(query)
                except ValueError:
                    continue
                raise AssertionError("Python accepted 513 bytes")
            yield "limit"
            continue
        spans = [find(label, query, library=lib) for label in LABELS]
        hits = index.filter(query)
        if list(hits) != [i for i, span in enumerate(spans) if span is not None]:
            raise AssertionError("Python find and filter disagree")
        for start in range(len(LABELS) + 1):
            if list(index.filter(query, first=start)) != [i for i in hits if i >= start]:
                raise AssertionError(f"Python changed row IDs after {start}")
        yield " ".join(f"{i}:{spans[i][0]}:{spans[i][1]}" for i in hits)


def fixtures(app):
    # Give the C client the exact packed buffers expected by its public API.
    with (app / "fixtures.h").open("w", encoding="ascii") as header:
        for name, rows in (("labels", LABELS), ("queries", [q.encode() for q, _ in CASES])):
            (app / name).write_bytes(b"\x1e".join(rows))
            data = ",".join(map(str, b"".join(rows)))
            offsets = ",".join(map(str, accumulate(map(len, rows), initial=0)))
            print(f"static const uint8_t {name}[] = {{{data}}};", file=header)
            print(f"static const uint32_t {name}_at[] = {{{offsets}}};", file=header)


def clients(work, prefix, static, typescript):
    sdk, app = work / "sdk", work / "app"
    lib = stage(prefix, sdk, static)
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    yield "Python", list(python_client(prefix / "lib" / ("libtidal" + suffix)))
    shutil.copytree(ROOT / "tests/search_parity", app)
    fixtures(app)
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off",
               GOWORK="off", GOENV="off", GOSUMDB="off", CARGO_TARGET_DIR=str(work / "target"))
    for key in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH",
                "TIDAL_LIB_DIR", "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(key, None)
    loader = "DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"
    env[loader] = str(lib) + (os.pathsep + env[loader] if env.get(loader) else "")

    def run(*args):
        data = subprocess.check_output(args, cwd=app, env=env, stdin=subprocess.DEVNULL, timeout=180)
        return [line.strip() for line in data.decode("ascii").splitlines()]

    run("zig", "build-exe", "--dep", "tidal", "-Mroot=main.zig",
        "-Mtidal=../sdk/src/root.zig", "-femit-bin=zig-search")
    yield "Zig", run("./zig-search")
    run("cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-I../sdk/include",
        "main.c", f"-L{lib}", "-ltidal_static" if static else "-ltidal", "-o", "c-search")
    yield "C", run("./c-search")

    (app / "node_modules").mkdir()
    (app / "node_modules/tidal-kit").symlink_to(ROOT / "bindings/js", target_is_directory=True)
    wasm = prefix / "lib/tidal.wasm"
    if not wasm.exists():
        wasm = ROOT / "bindings/js/tidal.wasm"
    shutil.copyfile(app / "search.mts", app / "search.mjs")
    yield "JavaScript", run("node", "main.mjs", "./search.mjs", wasm)
    if typescript:
        compile_clients(app, env, "search.mts")
        yield "TypeScript", run("node", "main.mjs", "./compiled/search.mjs", wasm)

    (app / "go.mod").write_text("""module example.invalid/search
go 1.20
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ../sdk/bindings/go
""")
    tags = ["-tags", "tidal_static"] if static else []
    yield "Go", run("go", "run", "-buildvcs=false", *tags, "main.go")
    features = ["--features", "tidal-kit/static"] if static else []
    yield "Rust", run("cargo", "run", "--quiet", "--offline", *features)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    cli.add_argument("--static", action="store_true")
    cli.add_argument("--typescript", action="store_true", help="also compile the search client with strict tsc")
    args = cli.parse_args()
    with tempfile.TemporaryDirectory(prefix="tidal-search-") as tmp:
        for name, actual in clients(Path(tmp), args.prefix.resolve(), args.static, args.typescript):
            if len(actual) != len(CASES):
                raise AssertionError(f"{name} returned {len(actual)} lines for {len(CASES)} queries")
            for (query, expected), got in zip(CASES, actual):
                if got != expected:
                    raise AssertionError(f"{name} {query!r}: expected {expected!r}, got {got!r}")
    js = "JS and strict TS" if args.typescript else "JS"
    print(f"PASS Zig, C, Rust, Go, Python, {js}: {len(CASES)} queries including every suffix boundary")


if __name__ == "__main__":
    main()

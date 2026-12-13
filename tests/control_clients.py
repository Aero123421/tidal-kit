"""Compile control examples against a staged SDK and compare each output field."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from review_parity import ROOT, stage


def clients(work, prefix, static, source, *, cpp=False):
    app = work / "app"
    lib = stage(prefix, work / "sdk", static)
    shutil.copytree(ROOT / "tests/control_clients", app)
    for path in source.glob("main.*"):
        shutil.copyfile(path, app / path.name)
    shutil.copyfile(prefix / "include/tidal_app.h", work / "sdk/include/tidal_app.h")
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off",
               GOWORK="off", GOENV="off", GOSUMDB="off", CARGO_TARGET_DIR=str(work / "target"))
    for name in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH",
                 "TIDAL_LIB_DIR", "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(name, None)
    loader = "DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"
    env[loader] = str(lib) + (os.pathsep + env[loader] if env.get(loader) else "")

    def run(*args):
        return subprocess.check_output(args, cwd=app, env=env, stdin=subprocess.DEVNULL, timeout=180)

    # Run identical, JS-compatible client code once directly and once after
    # strict compilation against the published tidal-kit declarations.
    (app / "node_modules").mkdir()
    (app / "node_modules/tidal-kit").symlink_to(ROOT / "bindings/js", target_is_directory=True)
    wasm = prefix / "lib/tidal.wasm"
    if not wasm.exists():
        wasm = ROOT / "bindings/js/tidal.wasm"
    shutil.copyfile(app / "main.mts", app / "main.mjs")
    yield "JavaScript", run("node", "run.mjs", "./main.mjs", wasm)
    tsc = (shutil.which(os.environ.get("TSC", "tsc"))
           or ROOT / "bindings/react/node_modules/.bin/tsc")
    if not Path(tsc).is_file():
        raise SystemExit("TypeScript compiler not found. Set TSC to the path to tsc.")
    # tsc prints diagnostics to stdout, separate from client output.
    subprocess.run([Path(tsc).resolve(), "main.mts", "--strict", "--module", "NodeNext",
                    "--target", "ES2022", "--lib", "ES2022", "--outDir", "compiled"],
                   cwd=app, env=env, check=True, timeout=180)
    yield "TypeScript", run("node", "run.mjs", "./compiled/main.mjs", wasm)

    run("zig", "build-exe", "-j1", "--dep", "tidal", "-Mroot=main.zig",
        "-Mtidal=../sdk/src/root.zig", "-femit-bin=zig-client")
    yield "Zig", run("./zig-client")
    flags = ["-Wall", "-Wextra", "-Werror", "-I../sdk/include",
             "main.c", f"-L{lib}", "-ltidal_static" if static else "-ltidal"]
    run("cc", "-std=c11", *flags, "-o", "c-client")
    yield "C", run("./c-client")
    if cpp:
        run("c++", "-x", "c++", "-std=c++17", *flags, "-o", "cpp-client")
        yield "C++", run("./cpp-client")
    tags = ["-tags", "tidal_static"] if static else []
    yield "Go", run("go", "run", "-buildvcs=false", *tags, "main.go")
    features = ["--features", "tidal-kit/static"] if static else []
    yield "Rust", run("cargo", "run", "--quiet", "--offline", *features)


def compare(source, python_client, records, *, cpp=False):
    cli = argparse.ArgumentParser(description=sys.modules["__main__"].__doc__)
    cli.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    cli.add_argument("--static", action="store_true")
    args = cli.parse_args()
    prefix = args.prefix.resolve()
    library = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    expected = list(python_client(prefix / "lib" / library))
    if len(expected) != len(records):
        raise AssertionError("Python client returned the wrong number of fields")
    with tempfile.TemporaryDirectory(prefix="tidal-" + source.name + "-") as tmp:
        for name, data in clients(Path(tmp), prefix, args.static, source, cpp=cpp):
            actual = data.split(b"\0")
            if len(actual) != len(records) + 1 or actual.pop():
                raise AssertionError(f"{name} returned malformed output ({len(data)} bytes)")
            for record, want, got in zip(records, expected, actual):
                if want != got:
                    pos = next((i for i, (a, b) in enumerate(zip(want, got)) if a != b),
                               min(len(want), len(got)))
                    raise AssertionError(f"{name} {record} byte {pos}: {got[pos:pos+48]!r} "
                                         f"vs Python {want[pos:pos+48]!r}")

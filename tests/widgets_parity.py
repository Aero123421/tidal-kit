"""Compare independent Rust and Go widget clients using only the selected SDK."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def run_clients(prefix, work):
    sdk = work / "sdk"
    native = sdk / "zig-out/lib"
    native.mkdir(parents=True)
    lib = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    shutil.copyfile(prefix / "lib" / lib, native / lib)
    for pattern in ("include/tidal.h", "bindings/go/*.go", "bindings/go/go.mod",
                    "bindings/rust/Cargo.toml", "bindings/rust/build.rs", "bindings/rust/src/*.rs"):
        for source in ROOT.glob(pattern):
            target = sdk / source.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)

    app = work / "app"
    (app / "src").mkdir(parents=True)
    shutil.copyfile(ROOT / "tests/widgets/main.rs", app / "src/main.rs")
    shutil.copyfile(ROOT / "tests/widgets/main.go", app / "main.go")
    (app / "Cargo.toml").write_text("""[package]
name = "widgets"
version = "0.1.0"
edition = "2021"
[dependencies]
tidal-kit = { path = "../sdk/bindings/rust" }
""")
    (app / "go.mod").write_text("""module example.invalid/widgets
go 1.20
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ../sdk/bindings/go
""")
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off",
               GOWORK="off", GOENV="off", GOSUMDB="off", CARGO_TARGET_DIR=str(work / "target"))
    for key in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH",
                "TIDAL_LIB_DIR", "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(key, None)
    for cmd in (["cargo", "build", "--offline"],
                ["go", "build", "-buildvcs=false", "-o", work / "go-widgets", "main.go"]):
        subprocess.run(cmd, cwd=app, env=env, check=True, timeout=180)
    env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = str(native)
    for exe in (work / "target/debug/widgets", work / "go-widgets"):
        data = subprocess.check_output([exe], cwd=app, env=env, stdin=subprocess.DEVNULL, timeout=30)
        yield data.decode("utf-8").split("\n")


def compare(rust, go):
    row = 0
    for width in range(1, 41):
        for height in range(1, 11):
            a, b = rust[row:row + height], go[row:row + height]
            if len(a) != height or a != b:
                raise AssertionError(f"{width}x{height} Rust {a!r}, Go {b!r}")
            row += height
    if rust[row:] != [""] or go[row:] != [""]:
        raise AssertionError("Unexpected row count or missing final newline")
    # Check actual visible content as well as cross-language equality.
    last = "\n".join(rust[row - 10:row])
    for expected in ("👩‍💻 界", "Résumé", "👩‍💻 海", "> 波海", "🍎 海", "e\u0301"):
        if expected not in last:
            raise AssertionError(f"Expected {expected!r} in 40x10 frame\n{last}")
    print("Rust and Go widget snapshots match at 400 sizes")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    with tempfile.TemporaryDirectory(prefix="tidal widgets ") as tmp:
        compare(*run_clients(cli.parse_args().prefix.resolve(), Path(tmp)))

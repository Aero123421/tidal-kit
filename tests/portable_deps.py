"""Check all target selections and run relocated Rust and Go clients offline."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from install_native import GO, MODULE, RUST, VERSION, environment, run
from portable_deps import archive_names, portable_files
from new import write_project

TARGETS = {
    "linux-x64": ("x86_64-unknown-linux-gnu", "linux", "amd64"),
    "linux-arm64": ("aarch64-unknown-linux-gnu", "linux", "arm64"),
    "macos-arm64": ("aarch64-apple-darwin", "darwin", "arm64"),
    "windows-x64": ("x86_64-pc-windows-msvc", "windows", "amd64"),
}


def check_rust(app, work, env, dist):
    dep = app / "rust"
    run(dep, env, "cargo", "package", "--offline", "--features", "pixels")
    # Consume Cargo's verified, unpacked copy. Test selection separately
    # from linking, without requiring cross linkers or foreign Rust stdlibs.
    shutil.rmtree(dep)
    (work / "target/package" / ("tidal-kit-" + VERSION)).rename(dep)
    script = work / "select"
    run(dep, env, "rustc", "--edition=2021", "build.rs", "-o", script)
    for target, (triple, _, _) in TARGETS.items():
        cross = dict(env, TARGET=triple, HOST="test", CARGO_FEATURE_PIXELS="1",
                     CARGO_MANIFEST_DIR=str(dep))
        output = subprocess.check_output([script], env=cross, text=True)
        assert f"cargo:rustc-link-search=native={dep / 'native' / target}\n" in output
        for name in archive_names(target):
            assert f"/{name}\n" in output
            assert (dep / "native" / target / name).read_bytes() == (dist / target / "lib" / name).read_bytes()
    (app / "Cargo.toml").write_text("""[package]
name = "client"
version = "0.1.0"
edition = "2021"

[dependencies]
tidal-kit = { path = "rust" }
""")
    (app / "src").mkdir()
    main = app / "src/main.rs"
    main.write_text(RUST, encoding="utf-8")
    run(app, env, "cargo", "build", "--offline")
    main.write_text(RUST.replace("    Ok(())", "    let _ = tidal_kit::PixelSurface::new(2, 2)?;\n    Ok(())"),
                    encoding="utf-8")
    run(app, env, "cargo", "build", "--offline", "--features", "tidal-kit/pixels,tidal-kit/static")
    check_run(work / "target/debug/client")
    shutil.rmtree(work / "target")


def check_run(binary):
    assert subprocess.check_output([binary], cwd=binary.parent, env={}, timeout=15) == " 海 v2  ".encode()


def check_go(app, work, env, dist):
    dep = app / "go"
    (app / "go.mod").write_text(f"""module example.org/client

go 1.20
require {MODULE} v{VERSION}
replace {MODULE} => ./go
""")
    main = app / "main.go"
    main.write_text(GO, encoding="utf-8")
    run(app, env, "go", "build", "-o", "plain", ".")
    check_run(app / "plain")
    main.write_text(GO.replace("    defer screen.Close()", """    defer screen.Close()
    pixels, err := tidal.NewPixelSurface(2, 2)
    if err != nil { panic(err) }
    defer pixels.Close()"""), encoding="utf-8")
    run(app, env, "go", "mod", "vendor")
    vendor = app / "vendor" / MODULE
    for path in dep.iterdir():
        if path.suffix in (".a", ".lib", ".h"):
            assert (vendor / path.name).read_bytes() == path.read_bytes()
    shutil.rmtree(dep)
    for target, (_, system, arch) in TARGETS.items():
        cross = dict(env, GOOS=system, GOARCH=arch)
        flags = subprocess.check_output(
            ["go", "list", "-mod=vendor", "-tags", "tidal_pixels", "-f", "{{.CgoLDFLAGS}}", MODULE],
            cwd=app, env=cross, text=True)
        suffix = f"_{system}_{arch}"
        libraries = [flag[2:] for flag in flags.strip().strip("[]").split() if flag.startswith("-ltidal")]
        originals = archive_names(target)
        assert len(libraries) == len(originals)
        for library, name in zip(libraries, originals):
            assert library.endswith(suffix)
            filename = f"{library}.lib" if system == "windows" else f"lib{library}.a"
            assert (vendor / filename).read_bytes() == (dist / target / "lib" / name).read_bytes()
    run(app, env, "go", "build", "-mod=vendor", "-tags", "tidal_pixels", "-o", "drawing", ".")
    check_run(app / "drawing")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, default=ROOT / "dist")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="portable 日本語 ") as tmp:
        work = Path(tmp).resolve()
        app = work / "app"
        app.mkdir()
        env = environment(work)
        env["CARGO_BUILD_JOBS"] = "2"
        for lang, check in (("rust", check_rust), ("go", check_go)):
            write_project(work / lang, portable_files(lang, args.dist))
            (work / lang).rename(app / lang)
            check(app, work, env, args.dist)
            print(f"PASS {lang} target selection and offline host clients")


if __name__ == "__main__":
    main()

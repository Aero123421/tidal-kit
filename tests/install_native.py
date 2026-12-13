"""Install the Rust crate and Go module offline, then run without the SDK."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from versions import sdk_version

VERSION = sdk_version()
MODULE = "github.com/Aero123421/tidal-kit/bindings/go/v2"
TARGET = {
    ("Linux", "x86_64"): "linux-x64",
    ("Linux", "aarch64"): "linux-arm64",
    ("Darwin", "arm64"): "macos-arm64",
}[(platform.system(), platform.machine())]

RUST = """
use tidal_kit::{Style, Tidal};

fn main() -> tidal_kit::Result<()> {
    let mut screen = Tidal::new(8, 1)?;
    assert_eq!(screen.text(1, 0, "海 v2", Style::default())?, 5);
    print!("{}", screen.snapshot()?);
    assert!(!screen.render()?.is_empty());
    assert!(screen.render()?.is_empty());
    Ok(())
}
"""
GO = f"""package main
import (
    "fmt"
    "{MODULE}"
)
""" + """
func main() {
    screen, err := tidal.New(8, 1)
    if err != nil { panic(err) }
    defer screen.Close()
    n, err := screen.Text(1, 0, "海 v2", tidal.Style{})
    if err != nil || n != 5 { panic("width") }
    snapshot, err := screen.Snapshot()
    if err != nil { panic(err) }
    fmt.Print(snapshot)
    if b, err := screen.Render(); err != nil || len(b) == 0 { panic("frame") }
    if b, err := screen.Render(); err != nil || len(b) != 0 { panic("diff") }
}
"""


def environment(work):
    # Keep only the host compilers and their tools. No Zig, Python or package installers.
    tools = work / "tools"
    tools.mkdir()
    for tool in ("cargo", "rustc", "rustdoc", "go", "cc", "gcc", "clang", "ar", "as", "ld",
                 "ld.bfd", "ld.lld", "ranlib", "strip", "xcrun", "xcode-select", "dsymutil"):
        if path := shutil.which(tool):
            (tools / tool).symlink_to(path)
    env = dict(os.environ, PATH=str(tools), CARGO_HOME=str(work / "cargo"),
               CARGO_TARGET_DIR=str(work / "target"), CARGO_NET_OFFLINE="true",
               CGO_ENABLED="1", GOENV="off", GOWORK="off", GOPROXY="off", GOSUMDB="off",
               GOFLAGS="-buildvcs=false", GOTOOLCHAIN="local", GOPATH=str(work / "go"),
               GOMODCACHE=str(work / "go/pkg/mod"), GOPRIVATE="", GONOPROXY="")
    for key in ("CC", "CXX", "CGO_CFLAGS", "CGO_CPPFLAGS", "CGO_LDFLAGS", "LIBRARY_PATH",
                "CPATH", "C_INCLUDE_PATH", "TIDAL_LIB_DIR", "RUSTFLAGS", "RUSTC_WRAPPER"):
        env.pop(key, None)
    return env


def run(cwd, env, *args):
    subprocess.run(args, check=True, cwd=cwd, env=env, timeout=240)


def check_notices(directory):
    for name in ("LICENSE", "NOTICE"):
        if (directory / name).read_bytes() != (ROOT / name).read_bytes():
            raise ValueError(f"Stale {name} in {directory}")


def package_rust(work, sdk, app, env):
    # Cargo verifies the source package by unpacking and compiling it. Use that
    # unpacked crate as an offline directory source for a version-only dependency.
    run(sdk / "bindings/rust", env, "cargo", "package", "--offline", "--locked",
        "--features", "static")
    package = work / "target/package"
    name = "tidal-kit-" + VERSION
    vendor = work / "vendor" / name
    vendor.parent.mkdir()
    (package / name).rename(vendor)
    check_notices(vendor)
    checksums = {
        "package": sha256((package / (name + ".crate")).read_bytes()).hexdigest(),
        "files": {str(p.relative_to(vendor)): sha256(p.read_bytes()).hexdigest()
                  for p in vendor.rglob("*") if p.is_file()},
    }
    (vendor / ".cargo-checksum.json").write_text(json.dumps(checksums))
    (app / ".cargo").mkdir()
    (app / ".cargo/config.toml").write_text('''[source.crates-io]
replace-with = "local"
[source.local]
directory = "../vendor"
''')


def package_go(work, sdk):
    # A file proxy exercises semantic import versioning and Go's module cache.
    # Uppercase letters are escaped in proxy URLs but preserved in the ZIP.
    proxy = work / "proxy"
    versions = proxy / MODULE.replace("Aero", "!aero") / "@v"
    versions.mkdir(parents=True)
    version = "v" + VERSION
    module = sdk / "bindings/go"
    (versions / "list").write_text(version + "\n")
    (versions / f"{version}.info").write_text(json.dumps({
        "Version": version, "Time": "2026-01-01T00:00:00Z",
    }))
    shutil.copyfile(module / "go.mod", versions / f"{version}.mod")
    with ZipFile(versions / f"{version}.zip", "w") as archive:
        for item in module.rglob("*"):
            if item.is_file():
                archive.write(item, f"{MODULE}@{version}/{item.relative_to(module)}")
    return proxy.as_uri()


def build(work, out, prefix):
    env = environment(work)
    sdk, app = work / "sdk", work / "client"
    for lang in ("go", "rust"):
        shutil.copytree(ROOT / "bindings" / lang, sdk / "bindings" / lang,
                        ignore=shutil.ignore_patterns("target"))
    lib = sdk / "dist" / TARGET / "lib"
    lib.mkdir(parents=True)
    (sdk / "include").mkdir()
    shutil.copyfile(prefix / "lib/libtidal_static.a", lib / "libtidal_static.a")
    shutil.copyfile(prefix / "include/tidal.h", sdk / "include/tidal.h")
    (app / "src").mkdir(parents=True)
    (app / "src/main.rs").write_text(RUST, encoding="utf-8")
    (app / "main.go").write_text(GO, encoding="utf-8")

    for mode in ("path", "packaged"):
        rust = 'path = "../sdk/bindings/rust"'
        replace = f"replace {MODULE} => ../sdk/bindings/go"
        if mode == "packaged":
            # Neither detached binding has the header or library at ../../.
            external = work / "external sdk"
            external.mkdir()
            lib.rename(external / "lib")
            (sdk / "include").rename(external / "include")
            env.update(TIDAL_LIB_DIR=str(external / "lib"),
                       CGO_CFLAGS=f'"-I{external}/include"', CGO_LDFLAGS=f'"-L{external}/lib"',
                       GOPROXY=package_go(work, sdk))
            package_rust(work, sdk, app, env)
            rust, replace = f'version = "={VERSION}"', ""
        (app / "Cargo.toml").write_text(f'''[package]
name = "client"
version = "0.1.0"
edition = "2021"
[dependencies]
tidal-kit = {{ {rust}, features = ["static"] }}
''')
        (app / "go.mod").write_text(f"""module example.invalid/client

go 1.20

require {MODULE} v{VERSION}
{replace}
""")
        run(app, env, "cargo", "build", "--offline")
        shutil.copy2(work / "target/debug/client", out / f"rust-{mode}")
        if mode == "packaged":
            run(app, env, "go", "mod", "download", MODULE)
            env["GOPROXY"] = "off"
        run(app, env, "go", "build", "-mod=readonly", "-tags", "tidal_static",
            "-o", out / f"go-{mode}", ".")
        if mode == "packaged":
            # Go vendors the binding and notices, but the native SDK stays external.
            run(app, env, "go", "mod", "vendor")
            check_notices(app / "vendor" / MODULE)
            run(app, env, "go", "build", "-mod=vendor", "-tags", "tidal_static",
                "-o", out / "go-vendor", ".")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "dist" / TARGET)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="tidal deployed ") as output:
        out = Path(output)
        with TemporaryDirectory(prefix="tidal install ") as work:
            build(Path(work), out, args.prefix)
        # No SDK, source, proxy, module cache or loader search path survives.
        for client in sorted(out.iterdir()):
            data = subprocess.check_output([client], cwd=out, env={}, timeout=15)
            if data != " 海 v2  ".encode():
                raise ValueError(f"{client.name}: {data!r}")
            print("PASS", TARGET, client.name, "without SDK or loader environment")


if __name__ == "__main__":
    main()

"""Install by version from a loopback Cargo registry and a local Go proxy."""
import argparse
from hashlib import sha256
from http.server import SimpleHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from install_native import GO, MODULE, RUST, VERSION, environment, package_go, run

STAGE = ROOT / "tools/registry_native.py"


def check_run(binary):
    actual = subprocess.check_output([binary], cwd=binary.parent, env={}, timeout=15)
    assert actual == " 海 v2  ".encode(), actual


def check_cargo(work, env, dist):
    crate = work / "crate"
    run(work, env, sys.executable, "-I", STAGE, "rust", crate, "--dist", dist)
    # Dry-run needs a registry API URL even with zero dependencies. Serve
    # only the ephemeral sparse index and the .crate produced by Cargo.
    index = work / "index"
    (index / "ti/da").mkdir(parents=True)

    class Registry(SimpleHTTPRequestHandler):
        def __init__(self, *args):
            super().__init__(*args, directory=index)

    with HTTPServer(("127.0.0.1", 0), Registry) as server:
        url = f"http://127.0.0.1:{server.server_port}"
        (index / "config.json").write_text(json.dumps({"api": url, "dl": url + "/{crate}-{version}.crate"}))
        Thread(target=server.serve_forever, daemon=True).start()
        local = dict(env, CARGO_REGISTRIES_SMOKE_INDEX=f"sparse+{url}/", CARGO_NET_OFFLINE="false",
                     NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
        try:
            run(crate, local, "cargo", "publish", "--dry-run", "--registry", "smoke")
            # New Cargo releases discard the upload archive on dry run.
            # Build the actual file for our temporary registry explicitly.
            run(crate, local, "cargo", "package", "--offline")
            package = work / "target/package" / f"tidal-kit-{VERSION}.crate"
            assert package.stat().st_size < 10 * 1024 * 1024
            record = dict(name="tidal-kit", vers=VERSION, deps=[], links="tidal", yanked=False,
                          features={"static": [], "pixels": []}, cksum=sha256(package.read_bytes()).hexdigest())
            (index / "ti/da/tidal-kit").write_text(json.dumps(record) + "\n")
            shutil.copyfile(package, index / package.name)
            shutil.rmtree(work / "target")
            shutil.rmtree(crate)
            client = work / "client"
            (client / "src").mkdir(parents=True)
            (client / "Cargo.toml").write_text(f"""[package]
name = "client"
version = "0.1.0"
edition = "2021"

[dependencies]
tidal-kit = {{ version = "={VERSION}", registry = "smoke" }}
""")
            main = client / "src/main.rs"
            main.write_text(RUST, encoding="utf-8")
            run(client, local, "cargo", "fetch")
        finally:
            server.shutdown()
    run(client, local, "cargo", "build", "--locked", "--offline")
    check_run(work / "target/debug/client")
    main.write_text(RUST.replace("    Ok(())", "    let _ = tidal_kit::PixelSurface::new(2, 2)?;\n    Ok(())"),
                    encoding="utf-8")
    run(client, local, "cargo", "build", "--locked", "--offline", "--features", "tidal-kit/pixels")
    check_run(work / "target/debug/client")


def check_go(work, env, dist):
    # Keep even unreferenced Git objects outside the source repository.
    objects = work / "objects"
    objects.mkdir()
    original = subprocess.check_output(["git", "rev-parse", "--git-path", "objects"], cwd=ROOT, text=True).strip()
    git = dict(os.environ, GIT_OBJECT_DIRECTORY=str(objects),
               GIT_ALTERNATE_OBJECT_DIRECTORIES=str((ROOT / original).resolve()))
    module = work / "bindings/go"
    module.parent.mkdir()
    tree = subprocess.check_output([sys.executable, "-I", STAGE, "go", module,
                                    "--dist", dist, "--go-tree", "HEAD"], env=git, text=True).strip()
    changed = subprocess.check_output(["git", "diff", "--name-only", "HEAD", tree], cwd=ROOT, env=git, text=True)
    assert changed and all(name.startswith("bindings/go/") for name in changed.splitlines())
    listed = subprocess.check_output(["git", "ls-tree", "-r", tree + ":bindings/go"], cwd=ROOT, env=git, text=True)
    staged = {name: subprocess.check_output(["git", "hash-object", str(module / name)], cwd=ROOT, text=True).strip()
              for name in os.listdir(module)}
    assert {line.split("\t")[1]: line.split()[2] for line in listed.splitlines()} == staged
    proxy = package_go(work, work)
    shutil.rmtree(module)
    app = work / "app"
    app.mkdir()
    run(app, env, "go", "mod", "init", "example.org/client")
    run(app, dict(env, GOPROXY=proxy), "go", "get", f"{MODULE}@v{VERSION}")
    assert "replace" not in (app / "go.mod").read_text()
    shutil.rmtree(work / "proxy")
    main = app / "main.go"
    main.write_text(GO, encoding="utf-8")
    run(app, env, "go", "build", "-mod=readonly", "-o", "plain", ".")
    check_run(app / "plain")
    main.write_text(GO.replace("    defer screen.Close()", """    defer screen.Close()
    pixels, err := tidal.NewPixelSurface(2, 2)
    if err != nil { panic(err) }
    defer pixels.Close()"""), encoding="utf-8")
    run(app, env, "go", "mod", "vendor")
    run(app, env, "go", "build", "-mod=vendor", "-tags", "tidal_pixels", "-o", "drawing", ".")
    check_run(app / "drawing")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, default=ROOT / "dist")
    args = parser.parse_args()
    for language, check in (("rust", check_cargo), ("go", check_go)):
        with TemporaryDirectory(prefix="registry client ") as tmp:
            work = Path(tmp).resolve()
            env = environment(work)
            env["CARGO_BUILD_JOBS"] = "2"
            check(work, env, args.dist.resolve())
            print(f"PASS {language} registry install, core and pixel clients")


if __name__ == "__main__":
    main()

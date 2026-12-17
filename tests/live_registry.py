"""After publication, install one exact release from its public registry as a new user."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from install_native import GO, MODULE, RUST, VERSION


def run(work, env, *args):
    subprocess.run(args, cwd=work, env=env, check=True, timeout=180, stdin=subprocess.DEVNULL)


def npm(work, env):
    env.update(npm_config_yes="true", npm_config_audit="false", npm_config_fund="false",
               npm_config_registry="https://registry.npmjs.org/", npm_config_fetch_retries="1")
    # Exercise initializer resolution before installing anything in the parent.
    run(work, env, "npm", "create", f"tidal-kit@{VERSION}", "viewer", "--", "--lang", "js")
    run(work / "viewer", env, "npm", "test")
    (work / "package.json").write_text('{"private":true,"type":"module"}')
    packages = ("tidal-kit", "tidal-kit-react", "tidal-kit-solid")
    run(work, env, "npm", "install", "--ignore-scripts", "--save-exact",
        *(f"{name}@{VERSION}" for name in packages), "react@19.2.3", "solid-js@1.9.20")
    (work / "check.mjs").write_text("""
import assert from "node:assert/strict";
import { createElement } from "react";
import { Tidal } from "tidal-kit";
import { createRoot, Text } from "tidal-kit-react";
import { mount, text } from "tidal-kit-solid";

const ui = await Tidal.create(24, 2);
const root = createRoot(ui);
root.render(createElement(Text, {}, "React"));
assert.match(ui.snapshot(), /React/);
root.unmount();
const solid = mount(ui, () => () => text("Solid"));
assert.match(ui.snapshot(), /Solid/);
solid.dispose();
ui.destroy();
""")
    run(work, env, "node", "check.mjs")


def pypi(work, env):
    run(work, env, sys.executable, "-I", "-m", "venv", "venv")
    python = work / "venv/bin/python"
    run(work, env, python, "-I", "-m", "pip", "--isolated", "--disable-pip-version-check",
        "install", "--only-binary=:all:", "--no-cache-dir", "--index-url", "https://pypi.org/simple",
        f"tidal-kit=={VERSION}")
    shutil.copyfile(HERE / "python_consumer.py", work / "check.py")
    run(work, env, python, "-I", "check.py")


def crates(work, env):
    # rustup needs the installed toolchain, but Cargo gets an empty registry cache.
    env["RUSTUP_HOME"] = os.environ.get("RUSTUP_HOME", str(Path.home() / ".rustup"))
    (work / "src").mkdir()
    (work / "src/main.rs").write_text(RUST, encoding="utf-8")
    (work / "Cargo.toml").write_text(f"""[package]
name = "client"
version = "0.1.0"
edition = "2021"

[dependencies]
tidal-kit = "={VERSION}"
""")
    run(work, env, "cargo", "fetch")
    run(work, env, "cargo", "build", "--locked", "--offline")
    check_frame(work / "target/debug/client")


def go(work, env):
    env.update(GOWORK="off", GOENV="off", GOTOOLCHAIN="local", CGO_ENABLED="1",
               GOPROXY="https://proxy.golang.org,direct", GOSUMDB="sum.golang.org")
    run(work, env, "go", "mod", "init", "example.org/client")
    (work / "main.go").write_text(GO, encoding="utf-8")
    run(work, env, "go", "get", f"{MODULE}@v{VERSION}")
    env["GOPROXY"] = "off"
    run(work, env, "go", "build", "-buildvcs=false", "-mod=readonly", "-o", "client", ".")
    check_frame(work / "client")


def check_frame(binary):
    output = subprocess.check_output([binary], cwd=binary.parent, env={}, timeout=15)
    if output != " 海 v2  ".encode():
        raise ValueError(f"Unexpected native frame: {output!r}")


def main():
    checks = {"npm": npm, "pypi": pypi, "crates": crates, "go": go}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("registry", choices=checks)
    parser.add_argument("--attempts", type=int, default=1, help="fresh installs while registry metadata propagates")
    parser.add_argument("--delay", type=int, default=30, help="seconds between attempts")
    args = parser.parse_args()
    if args.attempts < 1 or args.delay < 0:
        parser.error("Use at least one attempt and a nonnegative delay.")
    for attempt in range(1, args.attempts + 1):
        print(f"Checking {args.registry} v{VERSION}, attempt {attempt}/{args.attempts}", flush=True)
        with TemporaryDirectory(prefix="registry-") as temp:
            home = Path(temp).resolve()
            work = home / "app"
            work.mkdir()
            # Keep the public network route on hosts that require a proxy.
            # Don't inherit package manager configuration, credentials or caches.
            network = ("HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR")
            env = {k: v for k, v in os.environ.items() if k.upper() in network}
            env.update(PATH=os.environ["PATH"], HOME=str(home), CI="true", LANG="C.UTF-8")
            try:
                checks[args.registry](work, env)
            except subprocess.SubprocessError:
                if attempt == args.attempts:
                    raise
            else:
                print(f"PASS {args.registry} v{VERSION}")
                return
        time.sleep(args.delay)


if __name__ == "__main__":
    main()

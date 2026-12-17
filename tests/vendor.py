"""Install into independent projects and use the suggested commands, offline."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def check(base, language, prefix, portable):
    app = base / "existing project"
    app.mkdir()
    env = dict(os.environ, GOWORK="off", GOPROXY="off", CARGO_NET_OFFLINE="true", npm_config_offline="true")
    for name in ("TIDAL_LIB_DIR", "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "NODE_PATH", "PYTHONPATH"):
        env.pop(name, None)

    def run(*args, reject=False):
        result = subprocess.run(args, cwd=app, env=env, capture_output=True, timeout=240)
        if bool(result.returncode) != reject or b"Traceback" in result.stderr:
            raise AssertionError((args, result.returncode, result.stdout[-500:], result.stderr[-1000:]))
        return result.stdout

    if language in ("js", "ts"):
        (app / "package.json").write_text('{"private": true, "type":"module"}')
    if language == "rust":
        run("cargo", "init", "--bin", "--name", "consumer", "--vcs", "none")
    if language == "go":
        run("go", "mod", "init", "example.org/consumer")
    if language == "zig":
        for file in ("build.zig", "main.zig"):
            shutil.copyfile(ROOT / "starter" / file, app / file)
        zon = (ROOT / "starter/build.zig.zon").read_text().replace('".."', '"third_party/tidal"')
        (app / "build.zig.zon").write_text(zon)
    (app / "unrelated").write_text("keep")
    original = {f: f.read_bytes() for f in app.rglob("*") if f.is_file()}
    command = [sys.executable, "-I", ROOT / "tidal", "vendor", language, "--json"]
    if portable and language in ("go", "rust"):
        command.append("--portable")
    elif prefix and language in ("c", "python", "rust", "go"):
        command.extend(["--prefix", prefix])
    metadata = json.loads(run(*command))
    assert metadata["language"] == language and Path(metadata["path"]).is_dir()
    run(*command, reject=True)
    assert all(f.read_bytes() == data for f, data in original.items())
    app = app.rename(base / "moved consumer")
    step = metadata["steps"][0]
    if language in ("js", "ts"):
        run(shutil.which("npm"), *step.split()[1:])
        source = metadata["steps"][1] + "\nconst ui = await Tidal.create(16, 2); ui.destroy();"
        (app / "index.js").write_text(source)
        run("node", "index.js")
        if language == "ts":
            assert (app / "third_party/tidal/index.d.ts").is_file()
    elif language == "python":
        run(sys.executable, "-E", "-s", "-c", step + "; from tidal import Tidal; Tidal(10, 2).close()")
    elif language == "go":
        run(*step.split())
        shutil.copyfile(ROOT / "bindings/go/cmd/counter/main.go", app / "main.go")
        assert run("go", "run", ".", "--snapshot")
    elif language == "rust":
        run(*step.split())
        shutil.copyfile(ROOT / "bindings/rust/examples/counter.rs", app / "src/main.rs")
        assert run("cargo", "run", "--offline", "--", "--snapshot")
    elif language == "c":
        (app / "main.c").write_text("#include <tidal.h>\nint main(void){return tidal_version()!=TIDAL_ABI_VERSION;}\n")
        (app / "CMakeLists.txt").write_text("\n".join([
            "cmake_minimum_required(VERSION 3.15)", "project(consumer C)", step,
            "add_executable(your_app main.c)", metadata["steps"][1], "enable_testing()",
            "add_test(NAME runtime COMMAND your_app)", ""]))
        run("cmake", "-S", ".", "-B", "build")
        run("cmake", "--build", "build", "--config", "Release")
        run("ctest", "--test-dir", "build", "-C", "Release", "--output-on-failure")
    elif language == "zig":
        assert run("zig", "build", "run", "-j2", "--", "--snapshot")
    print("PASS", language, metadata["target"], flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("languages", nargs="*")
    parser.add_argument("--portable", action="store_true")
    parser.add_argument("--prefix", type=Path)
    args = parser.parse_args()
    for language in args.languages or ["python", "js", "ts", "c", "rust", "go", "zig"]:
        with TemporaryDirectory(prefix="tidal consumer ") as directory:
            check(Path(directory), language, args.prefix.absolute() if args.prefix else None, args.portable)


if __name__ == "__main__":
    main()

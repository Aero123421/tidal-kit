"""Native Windows x64 consumers, plus two relocated, offline starter builds."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def check(prefix, cc):
    lib = prefix / "lib"
    names = ("tidal_static.lib", "tidal.lib", "tidal_pixels.lib")
    for name in names:
        if not (lib / name).is_file():
            raise FileNotFoundError(lib / name)
    # Also exercise loading the matching DLLs without copying them to System32
    # or any directory in the user's persistent search path.
    env = dict(os.environ, GOPROXY="off", GOTOOLCHAIN="local", GOSUMDB="off", GOWORK="off",
               CGO_ENABLED="1", CC=cc, CARGO_NET_OFFLINE="true", CARGO_INCREMENTAL="0")
    env.pop("TIDAL_LIB_DIR", None)
    env.pop("CGO_LDFLAGS", None)
    host = dict(env, PATH=str(prefix / "bin") + os.pathsep + env["PATH"],
                TIDAL_LIB_DIR=str(lib), CGO_LDFLAGS=f'"-L{lib.as_posix()}"')

    def run(cwd, environ, *args, capture=False):
        print(cwd, *args, flush=True)
        return subprocess.run(args, cwd=cwd, env=environ, check=True, timeout=300,
                              stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE if capture else None).stdout

    for features in ("static,pixels", "pixels"):
        run(ROOT / "bindings/rust", host, "cargo", "test", "--locked", "--offline",
            "--all-targets", "--features", features)
    for tags in ("tidal_static,tidal_pixels", "tidal_pixels"):
        run(ROOT / "bindings/go", host, "go", "test", "-tags", tags, "./...")

    with TemporaryDirectory(prefix="Tidal clients ") as folder:
        work = Path(folder)
        # A parent checkout may have workspaces that do not include these apps.
        (work / "Cargo.toml").write_text("[workspace]\nmembers = []\n", encoding="utf-8")
        (work / "go.work").write_text("go 1.20\n", encoding="utf-8")
        results = []
        for lang in ("rust", "go"):
            run(work, env, sys.executable, "-I", ROOT / "tools/new.py", lang, "generate",
                "--template", "projects", "--prefix", prefix)
            project = work / (lang + " app")
            (work / "generate").rename(project)
            if lang == "rust":
                run(project, env, "cargo", "test", "--offline")
                run(project, env, "cargo", "build", "--offline")
                exe = project / "target/debug/tidal-app.exe"
            else:
                inherited = env.copy()
                inherited.pop("GOWORK")
                # Exercise the actual cmd.exe wrapper from the generated README
                # before testing the vendored module with the isolated environment.
                readme = (project / "README.md").read_text(encoding="utf-8")
                commands = readme.split("```sh\n", 1)[1].split("```", 1)[0].splitlines()
                if len(commands) != 2:
                    raise RuntimeError("Expected Go test and snapshot commands")
                for command in commands:
                    print(project, command, flush=True)
                    subprocess.run(command, cwd=project, env=inherited, check=True, timeout=300,
                                   stdin=subprocess.DEVNULL)
                run(project, env, "go", "mod", "vendor")
                (project / "sdk").rename(work / "moved-sdk")
                run(project, env, "go", "test", "-mod=vendor", "./...")
                exe = project / "projects.exe"
                run(project, env, "go", "build", "-mod=vendor", "-o", exe, ".")
            # Run outside both projects, with the original PATH and neither
            # SDK library search path. The two clients must agree.
            results.append(run(work, env, exe, "--snapshot", capture=True))
        if not results[0] or results[0] != results[1] or b"\x1b" in results[0]:
            raise RuntimeError("Windows Rust and Go snapshots differ or contain controls")
        if ((work / "Cargo.toml").read_text() != "[workspace]\nmembers = []\n" or
                (work / "go.work").read_text() != "go 1.20\n"):
            raise RuntimeError("The relocated starter changed its parent workspace")
        print("PASS Rust and Go standalone Windows starters with identical snapshots")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--cc", default=os.environ.get("CC", "gcc"))
    args = parser.parse_args()
    if os.name != "nt":
        parser.error("Requires a Windows x64 host with MSVC and a cgo compiler")
    check(args.prefix.resolve(), args.cc)

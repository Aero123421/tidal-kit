"""Check offline prerequisites for Tidal Kit starters. Python 3.9+."""
import argparse
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
LANGUAGES = ("zig", "rust", "go")
TARGETS = {
    ("linux", "x86_64"): ("linux-x64", "linux/amd64", "x86_64-unknown-linux"),
    ("linux", "aarch64"): ("linux-arm64", "linux/arm64", "aarch64-unknown-linux"),
    ("win32", "amd64"): ("windows-x64", "windows/amd64", "x86_64-pc-windows-msvc"),
    ("darwin", "arm64"): ("macos-arm64", "darwin/arm64", "aarch64-apple-darwin"),
}
LIB = "libtidal_static.a"
PIXEL_LIB = "libtidal_pixels_static.a"


def archive_names(target):
    if target == "windows-x64":
        return "tidal_static.lib", "tidal_pixels_static.lib"
    return LIB, PIXEL_LIB


# Shared with new.py. A glob alone silently omits a lost source file.
# tests/doctor.py checks this list against both complete binding trees.
BINDING_FILES = {
    "rust": ("Cargo.toml", "build.rs", "LICENSE", "NOTICE", "src/lib.rs", "src/app.rs",
             "src/cells.rs", "src/diff.rs", "src/ffi.rs", "src/field.rs", "src/filter.rs", "src/grid.rs", "src/focus.rs", "src/split.rs", "src/input.rs", "src/palette.rs", "src/testing.rs",
             "src/virtual_list.rs", "src/widgets.rs", "src/paths.rs", "src/pixels.rs", "src/pixel_ffi.rs"),
    "go": ("go.mod", "LICENSE", "NOTICE", "tidal.go", "link.go", "focus.go", "split.go", "app.go", "batch.go", "cells.go", "diff.go", "field.go", "filter.go", "grid.go",
           "image.go", "input.go", "palette.go", "paths.go", "pixels.go", "testing.go", "textarea.go", "virtual_list.go", "widgets.go"),
}


def require_file(path):
    if not path.is_file():
        name = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
        raise ValueError(f"Missing {name.as_posix()}. Restore the SDK files.")
    return path


def query(*args):
    # Keep Go on the installed toolchain and redirect its telemetry directory
    # to a non-directory. GOTELEMETRY is a read-only go env value.
    env = dict(os.environ, GOPROXY="off", GOTOOLCHAIN="local", GOWORK="off",
               TEST_TELEMETRY_DIR=os.devnull, CARGO_NET_OFFLINE="true",
               RUSTUP_AUTO_INSTALL="0", PYTHONDONTWRITEBYTECODE="1")
    try:
        return subprocess.check_output(args, cwd=ROOT, env=env, timeout=8, text=True,
                                       stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError(f"Cannot run {args[0]} ({exc}). Check your PATH and local toolchain.") from exc


def field(path, pattern):
    match = re.search(pattern, (ROOT / path).read_text(encoding="utf-8"), re.M)
    if not match:
        raise ValueError(f"Missing version in {path}. Restore the SDK files.")
    return match[1]


def minimum(name, output, required):
    match = re.search(r'\b(?:go)?(\d+\.\d+(?:\.\d+)?)\b', output)
    if not match or tuple(map(int, match[1].split("."))) < tuple(map(int, required.split("."))):
        raise ValueError(f"Use {name} {required} or newer. Found {output[:80]!r}.")
    return match[1]


def zig():
    required = field("build.zig.zon", r'\.minimum_zig_version = "([\d.]+)"')
    if not shutil.which("zig"):
        raise ValueError(f"Put Zig {required} on PATH and check zig version.")
    version = query("zig", "version")
    if version != required:
        hint = ""
        arch = platform.machine().lower()
        if sys.platform == "linux":
            arch = {"arm64": "aarch64", "amd64": "x86_64"}.get(arch, arch)
        if version == "0.17.1" and (sys.platform, arch) in TARGETS:
            hint = " For the native adapter with an existing SDK, see bindings/zig17/README.md."
        raise ValueError(f"Select Zig {required} on PATH. Found {version!r}." + hint)
    return f"Zig {version}"


def archive(path, target) -> bytes:
    data = path.read_bytes()
    # Check for a host object and the symbols used by this binding revision
    # without loading any code. A matching header alone can hide an old .a.
    marker = {
        "linux-x64": b"\x7fELF\x02\x01.{10}\x01\x00\x3e\x00",
        "linux-arm64": b"\x7fELF\x02\x01.{10}\x01\x00\xb7\x00",
        # AMD64 COFF object with a .text section. Import libraries alone
        # have the same extension but cannot satisfy a static dependency.
        "windows-x64": b"\x64\x86.{18}\x2etext\x00",
        "macos-arm64": b"\xcf\xfa\xed\xfe\x0c\x00\x00\x01",
    }[target]
    # The two installed headers contain plain C declarations. Check all of
    # them, including optional APIs this revision's pixel bindings import.
    # Exact names matter, e.g. path_contains_stroke cannot replace path_contains.
    header = "tidal_pixels.h" if path.name == archive_names(target)[1] else "tidal.h"
    text = require_file(ROOT / "include" / header).read_bytes()
    declarations = re.sub(rb"/\*.*?\*/", b"", text, flags=re.S)
    api = set(re.findall(rb"\b(tidal_\w+)\s*\(", declarations))
    symbols = set(re.findall(rb"\b_?(tidal_\w+)\0", data))
    if not (data.startswith(b"!<arch>\n") and api and api <= symbols
            and re.search(marker, data, re.S)):
        raise ValueError(f"Expected a Tidal {target} archive at {path}. Restore the matching SDK.")
    return data


def native_files(prefix, target):
    """Check both archives and matching headers before generating a dependency."""
    files = {}
    for lib, header in zip(archive_names(target), ("tidal.h", "tidal_pixels.h")):
        files[lib] = archive(require_file(prefix / "lib" / lib), target)
        path = require_file(prefix / "include" / header)
        files[header] = require_file(ROOT / "include" / header).read_bytes()
        if path.read_bytes() != files[header]:
            raise ValueError(f"{path} differs from include/{header}. Rebuild or restore the SDK.")
    return files


def native(language, details, commands):
    machine = platform.machine().lower()
    if sys.platform == "linux" and machine == "arm64":
        machine = "aarch64"
    if sys.platform == "win32" and machine == "x86_64":
        machine = "amd64"
    host = TARGETS.get((sys.platform, machine))
    if not host:
        raise ValueError("Static starters require Linux x64/arm64, macOS arm64 or Windows x64.")
    target, go_target, rust_target = host
    core, pixels = archive_names(target)
    details.append(target)
    prefix = Path("dist") / target
    if not (ROOT / prefix / "lib" / core).is_file():
        prefix = Path("zig-out")
    library = ROOT / prefix / "lib" / core
    build = not library.is_file()
    if not build:
        native_files(ROOT / prefix, target)
        details.extend(str(prefix / "lib" / lib) for lib in (core, pixels))
    else:
        details.append("No host archive. Build from source or use the full SDK ZIP.")
        if not (ROOT / "build.zig").is_file() or not (ROOT / "src/ffi.zig").is_file():
            raise ValueError("Missing native sources. Restore the SDK files.")
        details.append(zig())
        commands.append("zig build native-static -Doptimize=ReleaseSafe -j2")
    if language == "rust":
        required = field("bindings/rust/Cargo.toml", r'^rust-version = "([\d.]+)"')
        rust = query("rustc", "-vV")
        details.append("rustc " + minimum("rustc", rust, required))
        details.append("Cargo " + minimum("Cargo", query("cargo", "--version"), required))
        if f"host: {rust_target}" not in rust or not os.getenv("CARGO_BUILD_TARGET", rust_target).startswith(rust_target):
            raise ValueError(f"Select a native {rust_target} Rust toolchain and unset CARGO_BUILD_TARGET.")
        if sys.platform == "win32":
            details.append("Windows x64 requires the MSVC linker and Windows SDK.")
        override = os.getenv("TIDAL_LIB_DIR")
        if override is None:
            details.append("TIDAL_LIB_DIR unset")
        else:
            details.append(f"TIDAL_LIB_DIR={override!r} overrides the generated app's library.")
            path = Path(override)
            if not path.is_absolute() or not (path / core).is_file():
                raise ValueError("Unset TIDAL_LIB_DIR to use the app's bundled archive.")
            archive(path / core, target)
            commands.append("Remove-Item Env:TIDAL_LIB_DIR" if sys.platform == "win32" else "unset TIDAL_LIB_DIR")
        if sys.platform == "win32":
            # rustc can locate link.exe through Visual Studio even when this
            # process does not run in a Developer PowerShell session.
            return "build" if build else "ready"
        compiler = ["cc"]
    else:
        required = field("bindings/go/go.mod", r'^go ([\d.]+)$')
        info = json.loads(query("go", "env", "-json", "GOVERSION", "GOOS", "GOARCH", "CGO_ENABLED", "CC"))
        details.append("Go " + minimum("Go", info["GOVERSION"], required))
        if info["GOOS"] + "/" + info["GOARCH"] != go_target:
            raise ValueError(f"Select {go_target} for local development. Unset GOOS and GOARCH.")
        if info["CGO_ENABLED"] != "1":
            raise ValueError("Go needs cgo. Set CGO_ENABLED=1 and install a C compiler.")
        details.append("CGO_ENABLED=1")
        compiler = shlex.split(info["CC"], posix=sys.platform != "win32")
        if sys.platform == "win32" and compiler:
            compiler[0] = compiler[0].strip('"')
    # zig cc bundles its own linker. In particular, a Windows Go build
    # using it does not require a separate MinGW ld.exe on PATH.
    bundled = (len(compiler) >= 2 and Path(compiler[0]).stem.lower() == "zig" and compiler[1] == "cc")
    if not compiler or not shutil.which(compiler[0]) or (not bundled and not shutil.which("ld")):
        raise ValueError(f"Put the native compiler ({shlex.join(compiler) or 'cc'}) and linker (ld) on PATH.")
    query(*compiler, "--version")
    if not bundled:
        query("ld", "-v" if sys.platform == "darwin" else "--version")
    details.append(f"{shlex.join(compiler)} and {'bundled linker' if bundled else 'ld'} on PATH")
    return "build" if build else "ready"


def check(language, template="projects"):
    details, commands = [], []
    try:
        files = ["build.zig.zon", "skills/tidal-kit/SKILL.md", "LICENSE", "NOTICE"]
        if language == "zig":
            example = "starter/main.zig" if template == "counter" else f"examples/{template}.zig"
            files.extend(["build.zig", "src/root.zig", "tools/new.zig", "starter/build.zig", example])
        else:
            files.extend(["tools/new.py", "tools/verify.py", "tools/versions.py", "include/tidal.h",
                          "include/tidal_pixels.h", "src/fonts/LICENSE-Inter.txt"])
            files.extend(f"bindings/{language}/{name}" for name in BINDING_FILES[language])
            if language == "rust":
                files.extend([f"bindings/rust/examples/{template}.rs", "bindings/rust/examples/pixels.rs"])
            else:
                files.extend([f"bindings/go/cmd/{template}/main.go",
                              f"bindings/go/cmd/{template}/main_test.go"])
        for name in files:
            require_file(ROOT / name)
        if language == "zig":
            details.append(zig())
            status = "ready"
        else:
            status = native(language, details, commands)
        app = "my-" + language + "-app"
        create = "zig build new -j2 --" if language == "zig" else ("python " if sys.platform == "win32" else "python3 ") + "tools/new.py " + language
        test = {"zig": "zig build test -j2", "rust": "cargo test --offline -j 2",
                "go": "go test -p 2 -tags tidal_static ./..."}[language]
        commands.extend([f"{create} {app} --template {template}", f"cd {app}", test])
    except (OSError, ValueError, KeyError, TypeError) as exc:
        status, commands = "blocked", []
        details.append(str(exc))
    return dict(status=status, details=details, commands=commands)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("languages", nargs="*", metavar="LANG", help="zig, rust or go (default all)")
    parser.add_argument("--json", action="store_true", help="print a machine-readable report")
    parser.add_argument("--template", choices=("projects", "jobs", "compose", "counter"), default="projects",
                        help="example to generate next (default projects)")
    args = parser.parse_args()
    if set(args.languages) - set(LANGUAGES):
        parser.error("choose zig, rust or go")
    results = {lang: check(lang, args.template) for lang in dict.fromkeys(args.languages or LANGUAGES)}
    host = f"{sys.platform} {platform.machine()}"
    if args.json:
        print(json.dumps(dict(host=host, checks=results), indent=2))
    else:
        print(f"Tidal Kit on {host} / Python {platform.python_version()}")
        for lang, result in results.items():
            print(f"\n{lang} [{result['status']}]")
            for detail in result["details"]:
                print("  " + detail)
            if result["commands"]:
                print("  Next, from the SDK root")
                for command in result["commands"]:
                    print("    " + command)
    return int(any(r["status"] == "blocked" for r in results.values()))


if __name__ == "__main__":
    sys.exit(main())

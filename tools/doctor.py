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
sys.path.insert(0, str(ROOT / "tools"))
try:
    from native_artifacts import TARGETS as LIBRARIES, missing_symbols, python_libraries
except ImportError as exc:
    raise SystemExit(f"Cannot load SDK checks ({exc}). Restore the SDK tools directory.") from None

LANGUAGES = ("zig", "rust", "go", "c", "python", "js", "ts")
COMMON_TEMPLATES = ("counter", "projects", "jobs", "compose")
TEMPLATES = {name: COMMON_TEMPLATES for name in ("zig", "rust", "go")}
TEMPLATES.update(c=("counter", "queue"), python=("counter", "snippets"),
                 js=("dashboard", "pixels", "agent", "session", "embed"), ts=("palette",))
DEFAULTS = {lang: "projects" if "projects" in options else options[0] for lang, options in TEMPLATES.items()}
SNAPSHOT_COMMANDS = {"rust": "cargo run --offline -- --snapshot", "go": "go run . --snapshot"}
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
        return ("tidal_static.lib",)
    return LIB, PIXEL_LIB


# Shared with new.py. A glob alone silently omits a lost source file.
# tests/doctor.py checks this list against both complete binding trees.
BINDING_FILES = {
    "rust": ("Cargo.toml", "build.rs", "LICENSE", "NOTICE", "src/lib.rs", "src/app.rs", "src/session.rs", "src/canvas.rs", "src/hints.rs", "src/design.rs", "src/layer.rs", "src/form.rs",
             "src/cells.rs", "src/diff.rs", "src/document.rs", "src/ffi.rs", "src/field.rs", "src/filter.rs", "src/grid.rs", "src/focus.rs", "src/split.rs", "src/trace.rs", "src/scale.rs", "src/input.rs", "src/interaction.rs", "src/motion.rs", "src/palette.rs", "src/testing.rs",
             "src/virtual_list.rs", "src/widgets.rs", "src/paths.rs", "src/pixels.rs", "src/pixel_ffi.rs", "src/viewport.rs"),
    "go": ("go.mod", "LICENSE", "NOTICE", "tidal.go", "link.go", "focus.go", "split.go", "app.go", "batch.go", "canvas.go", "hints.go", "hint_bar.go", "hint_guide.go", "design.go", "layer.go", "form.go", "cells.go", "color.go", "diff.go", "document.go", "field.go", "filter.go", "grid.go",
           "image.go", "indexed_ansi.go", "input.go", "interaction.go", "motion.go", "palette.go", "paths.go", "pixels.go", "pixel_trace.go",
           "testing.go", "textarea.go", "trace.go", "scale.go", "viewport.go", "virtual_list.go", "widgets.go", "workspace.go"),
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
    headers = ("tidal.h", "tidal_pixels.h") if target == "windows-x64" else (
        "tidal_pixels.h" if path.name == PIXEL_LIB else "tidal.h",)
    missing = [name for header in headers
               for name in missing_symbols(data, require_file(ROOT / "include" / header))]
    if not (data.startswith(b"!<arch>\n") and not missing
            and re.search(marker, data, re.S)):
        reason = f" Missing {missing[0]}." if missing else ""
        raise ValueError(f"Expected a Tidal {target} archive at {path}.{reason} Restore the matching SDK.")
    return data


def native_files(prefix, target, *, app_header=False):
    """Check the static libraries and matching headers before generating a dependency."""
    files = {}
    for lib in archive_names(target):
        files[lib] = archive(require_file(prefix / "lib" / lib), target)
    headers = ["tidal.h", "tidal_pixels.h"]
    if app_header:
        headers.append("tidal_app.h")
    for header in headers:
        path = require_file(prefix / "include" / header)
        files[header] = require_file(ROOT / "include" / header).read_bytes()
        if path.read_bytes() != files[header]:
            raise ValueError(f"{path} differs from include/{header}. Rebuild or restore the SDK.")
    return files


def app_command(language, target, command):
    """Run fixed starter commands in isolation, including after a move."""
    if target == "windows-x64":
        # Scope SET to the child shell. No space before && (part of the value).
        if language == "go":
            return f'cmd.exe /d /c "set GOWORK=off&& {command}"'
        if "<" in command:
            return f'cmd.exe /d /c "{command}"'
    elif language == "go":
        return "GOWORK=off " + command
    return command


def c_commands(target, template):
    archive = "sdk/lib/" + archive_names(target)[0]

    def build(name):
        if target == "windows-x64":
            return (f"cl /nologo /std:c11 /utf-8 /W4 /Isdk/include {name}.c "
                    f"{archive} kernel32.lib ntdll.lib /Fe:{name}.exe", f".\\{name}.exe")
        return (f"cc -std=c11 -Wall -Wextra -Isdk/include {name}.c {archive} -o {name}", "./" + name)

    compile_app, binary = build(template)
    return (*build("test_" + template), compile_app, binary + " --snapshot", binary)


def python_commands(target, template):
    interpreter = "python" if target == "windows-x64" else "python3"
    entry = f"{interpreter} {template}.py"
    return (f"{interpreter} -m unittest test_{template}", entry + " --snapshot", entry)


def native_host():
    machine = platform.machine().lower()
    if sys.platform == "linux" and machine == "arm64":
        machine = "aarch64"
    if sys.platform == "win32" and machine == "x86_64":
        machine = "amd64"
    host = TARGETS.get((sys.platform, machine))
    if not host:
        raise ValueError("Native starters require Linux x64/arm64, macOS arm64 or Windows x64.")
    return host


def check_binding_headers(language):
    """A matching pair of headers and archives can still predate the binding."""
    if language not in BINDING_FILES:
        return
    headers = b"\n".join(require_file(ROOT / "include" / name).read_bytes()
                         for name in ("tidal.h", "tidal_pixels.h"))
    headers = re.sub(rb"/\*.*?\*/|//[^\n]*", b" ", headers, flags=re.S)
    available = set(re.findall(rb"\b(?:tidal|TIDAL)_\w+\b", headers))
    for name in BINDING_FILES[language]:
        if not name.endswith((".go", "ffi.rs")):
            continue
        path = require_file(ROOT / "bindings" / language / name)
        source = path.read_bytes()
        if language == "rust":
            required = set(re.findall(rb"(?m)^\s*pub fn (tidal_\w+)\s*\(", source))
        else:
            # Include calls inside cgo's C preambles as well as Go selectors.
            source = re.sub(rb'//[^\n]*|"(?:[^"\\]|\\.)*"|`[^`]*`', b" ", source)
            required = set(re.findall(rb"\bC\.((?:tidal|TIDAL)_\w+)\b", source))
            required.update(re.findall(rb"\b(tidal_\w+)\s*\(", source))
            required.difference_update(re.findall(rb"\bstatic\s+\w+\s+(tidal_\w+)\s*\(", source))
        missing = required - available
        if missing:
            raise ValueError(f"Missing {min(missing).decode()} in include/ headers required by "
                             f"{path.relative_to(ROOT).as_posix()}. Restore the headers and bindings from the same SDK.")


def starter_inputs(language, prefix, target):
    """Check one SDK as a unit and suggest a verified local alternative."""
    check_binding_headers(language)

    def read(folder):
        if language == "python":
            return python_libraries(ROOT, folder, target)
        return native_files(folder, target, app_header=language == "c"), None

    try:
        return read(prefix)
    except (ValueError, OSError) as error:
        # Never switch a requested build or target. A stale dist/ can
        # otherwise conceal a successful local build in a source checkout.
        local = ROOT / "zig-out"
        def is_selected(directory):
            if prefix == directory:
                return True
            try:
                return prefix.samefile(directory)
            except OSError:
                return False

        is_local = is_selected(local)
        if not is_local and not is_selected(ROOT / "dist" / target):
            raise
        try:
            host = native_host()[0]
        except ValueError:
            host = None
        if host != target:
            raise
        if not is_local:
            try:
                read(local)
            except (ValueError, OSError):
                pass
            else:
                raise ValueError(f"{error} The local SDK files for this starter passed these checks. "
                                 "From the SDK root, retry with --prefix zig-out.") from error
        if not (ROOT / "build.zig").is_file() or not (ROOT / "src/ffi.zig").is_file():
            raise
        steps = "native pixels" if language == "python" else "native-static"
        raise ValueError(f"{error} From the SDK root, run zig build {steps} "
                         "-Doptimize=ReleaseSafe and retry with --prefix zig-out.") from error


def native(language, details, commands, host, prefix=None, *, source_first=False):
    target, go_target, rust_target = host
    archives = archive_names(target)
    core = archives[0]
    details.append(target)
    shared = language == "python"
    if shared:
        try:
            from versions import python_binding_version
        except ImportError as exc:
            raise ValueError("Restore the SDK version checks in tools/versions.py.") from exc
        version = python_binding_version(ROOT)
        try:
            import ctypes
        except (ImportError, OSError) as exc:
            raise ValueError("Use a Python installation with ctypes.") from exc
        if sys.version_info < (3, 9) or ctypes.sizeof(ctypes.c_void_p) != 8:
            raise ValueError("Use 64-bit Python 3.9 or newer.")
        details.append(f"64-bit Python {platform.python_version()} with ctypes and local tidal {version}")
    primary = LIBRARIES[target] if shared else Path("lib") / core
    if prefix is None:
        prefix = Path("dist") / target
        if source_first or not (ROOT / prefix / primary).is_file():
            prefix = Path("zig-out")
        build = not (ROOT / prefix / primary).is_file()
    else:
        # An explicit prefix must stand on its own, just as in new.py.
        build = False
    if not build:
        files, tag = starter_inputs(language, ROOT / prefix, target)
        if shared:
            details.append(tag)
            details.extend(str(prefix / primary.parent / Path(name).name) for name in files)
        else:
            details.extend(str(prefix / "lib" / lib) for lib in archives)
    else:
        check_binding_headers(language)
        details.append("No host library. Build from source or use the full SDK ZIP.")
        if not (ROOT / "build.zig").is_file() or not (ROOT / "src/ffi.zig").is_file():
            raise ValueError("Missing native sources. Restore the SDK files.")
        details.append(zig())
        step = "native pixels" if shared else "native-static"
        commands.append(f"zig build {step} -Doptimize=ReleaseSafe -j2")
    if shared:
        return "build" if build else "ready"
    if language == "c":
        if sys.platform == "win32":
            if not shutil.which("cl") or not shutil.which("link"):
                raise ValueError("Use a Visual Studio x64 Developer Command Prompt with C11 and the Windows SDK.")
            details.append("cl and link on PATH")
            return "build" if build else "ready"
        compiler = ["cc"]
    elif language == "rust":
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
            try:
                archive(path / core, target)
            except (ValueError, OSError) as error:
                raise ValueError(f"{error} Unset TIDAL_LIB_DIR to use the app's bundled archive.") from error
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


# Match bindings/js/cli.js, including the palette's designSystem requirements.
DASHBOARD_EXPORTS = ("theme_preset", "hint_bar")
PALETTE_EXPORTS = (*DASHBOARD_EXPORTS, "system_style", "system_spacing",
                   "workspace_split", "workspace_panel", "workspace_heading", "workspace_row")

# Inspect the two binaries using only Node built-ins. In particular, do not
# import any JS from the package or instantiate a module to call its exports.
WASM_CHECK = """
const { readFileSync } = require("node:fs");
for (const name of ["tidal.wasm", "pixel.wasm"]) {
  try {
    const module = new WebAssembly.Module(readFileSync("bindings/js/" + name));
    const entries = new Map(WebAssembly.Module.exports(module).map(e => [e.name, e.kind]));
    const pixels = name === "pixel.wasm";
    const prefix = pixels ? "tidal_pixels_" : "tidal_";
    const required = ["version", "create", "destroy", "clear",
      ...(pixels ? ["data", "input"] : ["alloc", "free", "text", "width", "render", ...process.argv.slice(1)])];
    const missing = required.find(fn => entries.get(prefix + fn) !== "function");
    if (missing) {
      console.log(name + ". Missing function " + prefix + missing);
      process.exit(0);
    }
    if (!WebAssembly.Module.imports(module).length && entries.get("memory") === "memory") continue;
  } catch {}
  console.log(name);
  process.exit(0);
}
console.log("ok");
"""


def node_project(language, template, details, commands):
    base = ROOT / "bindings/js"
    package = json.loads(require_file(base / "package.json").read_text(encoding="utf-8"))
    assets = package["files"]
    required = {"index.js", "cli.js", "starter-preview.js", "app.js", "testing.js", "tidal.wasm", "pixel.wasm",
                "input.js", "batch.js", "abi.js", "data-grid.js", "diff-view.js", "text-area.js", "picker.js", "tty-output.js", "fit-kitty.js"}
    required.update({
        "dashboard": ("starter.js",),
        "palette": ("index.d.ts", "line-editor.js", "line-editor.d.ts", "batch.d.ts",
                    "typescript-starter.mts", "typescript-run.mjs"),
        "pixels": ("pixels.js", "pixel-starter.js"),
        "agent": ("pixels.js", "attachments.js", "agent-starter.js", "sources.js", "review-view.js"),
        "session": ("session-starter.js", "sources.js", "session-sample.js"),
        "embed": ("embed-app.js", "embed-main.js", "embed-check.js", "sources.js"),
    }[template])
    if template in ("session", "embed"):
        required.update(("pixels.js", "attachments.js", "session.js", "line-editor.js", "captures.js",
                         "transcript.js", "session-wrap.js"))
    if "attachments.js" in required:
        required.update(("image-worker.js", "image-cells.js", "image-panes.js"))
    if (package.get("name") != "tidal-kit" or not isinstance(assets, list) or
            any(not isinstance(name, str) or not name or "/" in name or "\\" in name or name == ".."
                for name in assets)):
        raise ValueError("Restore the complete Tidal Kit npm package manifest.")
    missing = required.difference(assets)
    if missing:
        raise ValueError(f"Missing {min(missing)} in package.json. Restore the complete Tidal Kit npm package manifest.")
    for name in [*assets, "LICENSE"]:
        path = require_file(base / name)
        if path.stat().st_size == 0:
            raise ValueError(f"Empty {path}. Restore the npm package files.")
        if path.suffix == ".wasm" and path.read_bytes()[:8] != b"\0asm\1\0\0\0":
            raise ValueError(f"Invalid WebAssembly file {path}. Restore the matching package.")
    details.append("Node.js " + minimum("Node.js", query("node", "--version").lstrip("v"), "20.0"))
    exports = {"dashboard": DASHBOARD_EXPORTS, "palette": PALETTE_EXPORTS, "pixels": ("hints",)}.get(template, ())
    invalid = query("node", "--input-type=commonjs", "-e", WASM_CHECK, *exports)
    if invalid != "ok":
        raise ValueError(f"Invalid WebAssembly module or incompatible exports in {invalid}. Reinstall the matching tidal-kit package.")
    if not shutil.which("npm"):
        raise ValueError("Put npm on PATH to install the vendored package offline.")
    if language == "ts":
        if query("node", "-p", "Boolean(process.features.typescript)") == "true":
            details.append("Node.js can strip TypeScript types")
        else:
            details.append("TypeScript " + minimum("TypeScript", query("tsc", "--version"), "5.5"))
    option = "" if template == "dashboard" else " --typescript" if language == "ts" else " --" + template
    app = f"my-{language}-app"
    commands.extend([f"node bindings/js/cli.js init {app}{option}", f"cd {app}",
                     "npm install --offline --ignore-scripts --no-audit --no-fund --prefix . --workspaces=false", "npm test"])


def prefix_argument(prefix):
    path = str(prefix)
    if sys.platform != "win32":
        return shlex.quote(path)
    # Double quotes also work at a Developer Command Prompt. Prefer a
    # literal PowerShell string if the path would trigger interpolation.
    if "$" in path or "`" in path:
        return "'" + path.replace("'", "''") + "'"
    return '"' + path + '"'


def check(language, template=None, prefix=None, *, source_first=False):
    details, commands = [], []
    try:
        template = template or DEFAULTS[language]
        if template not in TEMPLATES[language]:
            raise ValueError(f"Choose a {language} template from {', '.join(TEMPLATES[language])}.")
        if language in ("js", "ts"):
            node_project(language, template, details, commands)
            return dict(status="ready", details=details, commands=commands)
        files = ["build.zig.zon", "skills/tidal-kit/SKILL.md", "LICENSE", "NOTICE"]
        if language == "zig":
            # Every generated app contains a standalone SDK, including its own starter.
            files.extend(["build.zig", "src/root.zig", "tools/new.zig", "bench/main.zig", "examples/review/model.zig",
                          "starter/build.zig", "starter/build.zig.zon", "starter/README.md", "starter/main.zig", "examples/session.ms",
                          "include/tidal.h", "include/tidal_app.h", "include/tidal_pixels.h",
                          "src/fonts/LICENSE-Inter.txt", "src/fonts/ui-400.bin", "src/fonts/ui-600.bin",
                          "src/fonts/mono-400.bin", "src/fonts/mono-700.bin"])
            if template != "counter":
                files.append(f"examples/{template}.zig")
        else:
            files.extend(["tools/new.py", "tools/native_artifacts.py", "tools/verify.py", "tools/versions.py", "include/tidal.h",
                          "include/tidal_pixels.h", "src/fonts/LICENSE-Inter.txt"])
            files.extend(f"bindings/{language}/{name}" for name in BINDING_FILES.get(language, ()))
            if language == "rust":
                files.extend([f"bindings/rust/examples/{template}.rs", "bindings/rust/examples/pixels.rs"])
            elif language == "go":
                files.extend([f"bindings/go/cmd/{template}/main.go",
                              f"bindings/go/cmd/{template}/main_test.go"])
            elif language == "c":
                files.extend(["include/tidal_app.h", f"examples/{template}.c", f"examples/test_{template}.c"])
            else:
                files.extend(["bindings/python/tidal.py", f"bindings/python/{template}.py",
                              f"bindings/python/test_{template}.py"])
        for name in files:
            require_file(ROOT / name)
        app = "my-" + language + "-app"
        if language == "zig":
            try:
                from zig_package import framework_files
            except ImportError as exc:
                raise ValueError("Restore the SDK source checks in tools/zig_package.py.") from exc
            framework_files(ROOT)
            details.append(zig())
            change = {
                "counter": "rename the counter label to Attempts",
                "projects": "change Release notes from 85% to 75%",
                "jobs": "rename Build API to Build CLI",
                "compose": "rename the Compose panel to Draft",
            }[template]
            details.append(f"After the preview, {change} in main.zig. See the generated README.md for the test edit.")
            status = "ready"
            create = f"zig build new -j2 -- {app} --template {template}"
        else:
            host = native_host()
            # Input paths are relative to the caller. Printed commands run
            # from the SDK root, which may be a different directory.
            if prefix is not None:
                prefix = Path(prefix).absolute()
            status = native(language, details, commands, host, prefix, source_first=source_first)
            python = "python" if sys.platform == "win32" else "python3"
            create = f"{python} tools/new.py {language} {app} --template {template}"
            if source_first and prefix is None:
                prefix = ROOT / "zig-out"
            if prefix is not None:
                create += " --prefix " + prefix_argument(prefix)
        commands.extend([create, f"cd {app}"])
        if language in ("c", "python"):
            steps = c_commands if language == "c" else python_commands
            commands.extend(steps(host[0], template)[:-1])
        elif language == "zig":
            size = " 60 17" if template == "projects" else ""
            commands.extend(["zig build test -j2", "zig build run -j2 -- --snapshot" + size])
        else:
            test = "go test -p 2 ./..." if language == "go" else "cargo test --offline -j 2"
            commands.extend(app_command(language, host[0], cmd) for cmd in (test, SNAPSHOT_COMMANDS[language]))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        status, commands = "blocked", []
        details.append(str(exc))
    return dict(status=status, details=details, commands=commands)


def project_launcher():
    # A native or script wrapper can point to the SDK without a symlink.
    source = ROOT / "tidal"
    if os.environ.get("TIDAL_SDK_LAUNCHER") == "tidal":
        return "tidal"
    found = shutil.which("tidal")
    if found and source.samefile(found):
        return "tidal"
    if Path.cwd() == ROOT and sys.platform != "win32" and os.access(source, os.X_OK):
        return "./tidal"
    python = "python" if sys.platform == "win32" else "python3"
    return python + " " + ("tidal" if Path.cwd() == ROOT else prefix_argument(source))


def project_commands(lang, template, prefix, portable):
    cli = project_launcher()
    app = f"my-{lang}-app"
    create = f"{cli} new {lang} {app}"
    if template:
        create += f" --template {template}"
    if portable:
        create += " --portable"
    elif prefix and lang in ("rust", "go", "c", "python"):
        create += " --prefix " + prefix_argument(prefix.absolute())
    return [create, f"{cli} test {app}", f"{cli} inspect {app}", f"{cli} package {app}"]


def main(argv=None, *, source_first=False, launcher=False):
    parser = argparse.ArgumentParser(prog="tidal doctor" if launcher else None, description=__doc__)
    parser.add_argument("languages", nargs="*", metavar="LANG", help=", ".join(LANGUAGES) + " (default all matching)")
    parser.add_argument("--json", action="store_true", help="print a machine-readable report")
    parser.add_argument("--prefix", type=Path,
                        help="use only this native SDK directory for Rust, Go, C and Python (e.g. zig-out)")
    parser.add_argument("--template", choices=sorted(set().union(*TEMPLATES.values())),
                        help="check starters offering this example")
    if launcher:
        parser.add_argument("--portable", action="store_true", help="check every Rust or Go library target")
    args = parser.parse_args(argv)
    portable = launcher and args.portable
    if portable:
        if args.prefix or set(args.languages) - {"rust", "go"}:
            parser.error("Use --portable with Rust or Go and omit --prefix.")
        args.languages = args.languages or ["rust", "go"]
    if set(args.languages) - set(LANGUAGES):
        parser.error("choose " + ", ".join(LANGUAGES))
    languages = args.languages or [lang for lang in LANGUAGES if not args.template or args.template in TEMPLATES[lang]]
    if args.prefix is not None and not set(languages).intersection(("rust", "go", "c", "python")):
        parser.error("--prefix requires a Rust, Go, C or Python check")
    results = {}
    for lang in dict.fromkeys(languages):
        if portable:
            from portable_deps import portable_files
            try:
                portable_files(lang)
            except (ValueError, OSError) as exc:
                results[lang] = dict(status="blocked", details=[str(exc)], commands=[], project_commands=[])
                continue
        result = check(lang, args.template, args.prefix, source_first=source_first and not portable)
        if portable:
            result["details"].append("Static libraries ready for " + ", ".join(LIBRARIES))
        if launcher:
            result["project_commands"] = (project_commands(lang, args.template, args.prefix, portable)
                                          if result["status"] != "blocked" else [])
        results[lang] = result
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
                print("  Next, from here" if launcher else "  Next, from the SDK root")
                for command in result.get("project_commands", result["commands"]):
                    print("    " + command)
    return int(any(r["status"] == "blocked" for r in results.values()))


if __name__ == "__main__":
    sys.exit(main())

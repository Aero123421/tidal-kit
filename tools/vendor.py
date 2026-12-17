"""Stage a local dependency in an existing project, leaving manifests untouched."""
import json
from pathlib import Path
import shutil
import subprocess
import sys

import doctor
from versions import read_version, sdk_version

ROOT = doctor.ROOT


def add_parser(commands):
    parser = commands.add_parser("vendor", help="copy a library into an existing project",
                                 description=__doc__)
    parser.add_argument("language", choices=doctor.LANGUAGES)
    parser.add_argument("directory", type=Path, nargs="?", default=Path.cwd(), help="existing project root")
    parser.add_argument("--prefix", type=Path, help="use this native SDK prefix")
    parser.add_argument("--target", choices=doctor.LIBRARIES, help="select one native target")
    parser.add_argument("--portable", action="store_true", help="Rust or Go with all four SDK targets")
    parser.add_argument("--json", action="store_true", help="report installation path and next steps as JSON")


def node_files():
    from new import keep_inputs
    package = ROOT / "bindings/js"
    info = json.loads((package / "package.json").read_bytes())
    if info["version"] != sdk_version() or info["name"] != "tidal-kit":
        raise ValueError("Restore the JavaScript binding matching this SDK.")
    names = set(info["files"]) | {"package.json", "LICENSE", "NOTICE", "LICENSE-Inter.txt"}
    files = {}
    for name in sorted(names):
        if Path(name).name != name or name.startswith("."):
            raise ValueError(f"Expected a package file name: {name}")
        files[name] = doctor.require_file(package / name).read_bytes()
    files[".gitignore"] = keep_inputs(files)
    return files


def native_files(lang, args):
    from new import library_files
    if args.portable:
        if lang not in ("rust", "go") or args.target or args.prefix:
            raise ValueError("Use --portable with Rust or Go and omit --target and --prefix.")
        from portable_deps import portable_files
        return portable_files(lang), "portable"
    target = args.target or doctor.native_host()[0]
    prefix = args.prefix
    if not prefix and not args.target and (ROOT / ".git").exists():
        prefix = ROOT / "zig-out"
        if shutil.which("zig"):
            steps = ["native", "pixels"] if lang == "python" else ["native-static"]
            subprocess.run(["zig", "build", *steps, "-Doptimize=ReleaseSafe", "-j2"], cwd=ROOT,
                           stdout=sys.stderr, check=True)
    prefix = prefix or ROOT / "dist" / target
    if lang == "c":
        from c_sdk import sdk_files
        files = sdk_files(prefix, target)
    else:
        files = library_files(lang, prefix, target)
    if lang == "python":
        files = {key[6:]: data for key, data in files.items() if key.startswith("tidal/")}
    return files, target


def steps(lang):
    if lang == "go":
        module = read_version("bindings/go/go.mod", r"^module (\S+)$")
        return [f"go mod edit -require={module}@v{sdk_version()} -replace={module}=./third_party/tidal",
                f'Import tidal "{module}" in your Go source.']
    if lang in ("js", "ts"):
        return ["npm install --prefix . --workspaces=false --offline --ignore-scripts --no-audit --no-fund ./third_party/tidal",
                'import { Tidal } from "tidal-kit";']
    if lang == "rust":
        return ["cargo add --offline --path ./third_party/tidal", "use tidal_kit::*;"]
    if lang == "python":
        return ["from tidal import App, TestScreen"]
    if lang == "c":
        return ['find_package(TidalKit CONFIG REQUIRED PATHS "${CMAKE_CURRENT_SOURCE_DIR}/third_party/tidal" NO_DEFAULT_PATH)',
                "target_link_libraries(your_app PRIVATE TidalKit::tidal)"]
    return ['Add to .dependencies in build.zig.zon: .tidal = .{ .path = "third_party/tidal" },',
            'In build.zig: exe.root_module.addImport("tidal", b.dependency("tidal", .{}).module("tidal"));']


def install(args):
    from new import write_project
    lang = args.language
    project = args.directory.resolve(strict=True)
    if not project.is_dir():
        raise ValueError(f"Expected an existing project directory: {project}")
    dest = project / ("tidal" if lang == "python" else "third_party/tidal")
    if dest.parent.is_symlink() or dest.is_symlink() or dest.exists():
        raise ValueError(f"Choose a project with a free dependency path: {dest}")
    if lang in ("js", "ts", "zig"):
        if args.prefix or args.target or args.portable:
            raise ValueError(f"No native build options apply to {lang}.")
        if lang == "zig":
            from zig_package import source_files
            files = source_files(sdk_version())
        else:
            files = node_files()
        target = "source" if lang == "zig" else "node"
    else:
        files, target = native_files(lang, args)
    next_steps = steps(lang)
    dest.parent.mkdir(exist_ok=True)
    write_project(dest, files)
    if args.json:
        return json.dumps(dict(language=lang, path=str(dest), target=target, steps=next_steps)) + "\n"
    return f"Created {dest} ({target}). Project manifests unchanged.\n" + "\n".join(next_steps) + "\n"

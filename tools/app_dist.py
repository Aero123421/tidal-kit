"""Turn a trusted generated project into a small runnable directory or ZIP."""
import json
import os
from pathlib import Path
import sys
import re
import shlex
import shutil
import subprocess
import tempfile
import unicodedata
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

import doctor
from release_manifest import digest_file
from native_artifacts import TARGETS, check_executable, platform_tag, python_libraries

ZIG_TARGETS = {"linux-x64": "x86_64-linux-gnu", "linux-arm64": "aarch64-linux-gnu",
               "macos-arm64": "aarch64-macos", "windows-x64": "x86_64-windows"}
NOTICES = ("LICENSE", "NOTICE", "LICENSE-Inter.txt")
NODE = ("js", "ts")
HELPERS = {"starter-preview.js", "sources.js", "review.js", "review-view.js", "session-sample.js"}
DEVELOPMENT = {"cli.js", "demo.js", "embed-app.js", "embed-main.js", "embed-check.js",
               "typescript-run.mjs", "starter.js", *HELPERS}


def add_parsers(commands):
    for action, product in (("build", "a runnable directory"), ("package", "a ZIP and SHA-256 checksum")):
        parser = commands.add_parser(action, help="create " + product,
                                     description=f"Create {product} for a trusted generated project.")
        parser.add_argument("directory", type=Path, nargs="?", default=Path.cwd())
        parser.add_argument("--out", type=Path, help="parent directory for outputs (default: APP/dist)")
        parser.add_argument("--name", help="base name (default: project directory name)")
        parser.add_argument("--target", choices=TARGETS,
                            help="Zig, C, Python or portable Go (Linux/Windows). Defaults to this host.")
        parser.add_argument("--prefix", type=Path, help="SDK prefix for cross-target C and Python")
        parser.add_argument("--include", action="append", default=[], metavar="FILE",
                            help="also ship this regular file relative to APP (repeatable)")
        parser.add_argument("--json", action="store_true", help="report paths and launch arguments as JSON")


def component(name):
    # Keep output names portable even when packaging on a case-sensitive OS.
    if (not name or name.startswith((".", "-", " ")) or name.endswith((" ", "."))
            or re.search(r'[\x00-\x1f\x7f<>:"/\\|?*]', name)
            or re.fullmatch(r"con|prn|aux|nul|com[1-9]|lpt[1-9]", name.split(".")[0], re.I)):
        raise ValueError(f"Not a portable file name: {name!r}. Choose another name.")
    return name


def regular(root, name):
    path = root
    for part in name.split("/"):
        path /= component(part)
        if path.is_symlink():
            raise ValueError(f"Cannot ship a symbolic link: {path}")
    if not path.is_file():
        raise ValueError(f"Expected a regular file: {path}")
    return path


def copy(root, stage, name, dest=None):
    source = regular(root, name)
    target = stage / (dest or name)
    target.parent.mkdir(parents=True, exist_ok=True)
    with source.open("rb") as src, target.open("xb") as dst:
        shutil.copyfileobj(src, dst)


def node_files(project, stage):
    root = project.path
    package = json.loads(regular(root, "package.json").read_bytes())
    vendor = "vendor/tidal-kit/"
    library = json.loads(regular(root, vendor + "package.json").read_bytes())
    if not isinstance(package, dict) or not isinstance(library, dict):
        raise ValueError("Expected a JSON object in both package.json files.")
    if (package.get("dependencies") != {"tidal-kit": "file:./vendor/tidal-kit"}
            or library.get("name") != "tidal-kit" or package.get("optionalDependencies")
            or package.get("peerDependencies") or library.get("dependencies")):
        raise ValueError("Expected only the vendored tidal-kit runtime. Bundle extra npm dependencies separately.")
    # Copy real files. A file: dependency in node_modules is normally a symlink
    # back into the source tree and would break on the recipient's machine.
    names = library.get("files")
    if not isinstance(names, list) or not all(isinstance(n, str) for n in names):
        raise ValueError("Expected the tidal-kit package file list.")
    runtime = {n for n in names if n.endswith((".js", ".mjs", ".wasm"))
               and n not in DEVELOPMENT and not n.endswith("-starter.js")}
    runtime.update(("package.json", "index.js", "tidal.wasm", "pixel.wasm", *NOTICES))
    for name in sorted(runtime):
        copy(root, stage, vendor + name, "node_modules/tidal-kit/" + name)
    (stage / "package.json").write_bytes(b'{"private":true,"type":"module"}\n')
    if "tidal" in package:
        config = package["tidal"]
        helpers = config.get("files") if isinstance(config, dict) else None
        if not isinstance(helpers, list) or not all(isinstance(n, str) and n in HELPERS for n in helpers):
            raise ValueError("Expected generated helpers in package.json. Use --include for additional files.")
    else:
        # Earlier starters have no helper inventory. Only accept their known
        # static and dynamic import patterns, never scan the whole directory.
        entry = regular(root, project.entry).read_bytes()
        helpers = {"starter-preview.js"} | {n for n in HELPERS if
                    b'from "./' + n.encode() + b'"' in entry or b'import("./' + n.encode() + b'")' in entry}
    for name in sorted(set(helpers)):
        copy(root, stage, name)
    if project.language == "ts":
        copy(root, stage, "run.mjs")
        regular(root, project.entry)
        if b'"./main.mjs"' not in (stage / "run.mjs").read_bytes():
            # Earlier starters compile in their launcher. They also support
            # direct type stripping, so preserve a customized launcher.
            copy(root, stage, project.entry)
            return "Node.js 22.18+ with type stripping", ["node", "run.mjs"]
        subprocess.run(["node", doctor.ROOT / "tools/compile_ts.mjs", stage / "main.mjs"],
                       cwd=root, stdout=sys.stderr, check=True)
        return "Node.js 20+", ["node", "run.mjs"]
    copy(root, stage, project.entry)
    return "Node.js 20+", ["node", project.entry]


def python_files(project, stage, target, prefix):
    root = project.path
    copy(root, stage, project.entry)
    for name in ("__init__.py", "py.typed", *NOTICES):
        copy(root, stage, "tidal/" + name)
    if prefix:
        if (stage / "tidal/__init__.py").read_bytes() != (doctor.ROOT / "bindings/python/tidal.py").read_bytes():
            raise ValueError("Use the same Python binding as this SDK before changing targets.")
        files, _ = python_libraries(doctor.ROOT, prefix, target)
        for name, data in files.items():
            (stage / name).write_bytes(data)
    else:
        for lib in ("tidal", "tidal_pixels"):
            name = "tidal/" + TARGETS[target].name.replace("tidal.", lib + ".")
            copy(root, stage, name)
            platform_tag(target, (stage / name).read_bytes())
    return "Python 3.9+", ["python" if target == "windows-x64" else "python3", project.entry]


def cross_c(project, work, target, prefix):
    files = doctor.native_files(prefix, target, app_header=True)
    for name, data in files.items():
        if name.endswith(".h") and regular(project.path, "sdk/include/" + name).read_bytes() != data:
            raise ValueError(f"Cross-target SDK header differs from the project: {name}")
    binary = work / ("app.exe" if target == "windows-x64" else "app")
    libs = [prefix / "lib" / doctor.archive_names(target)[0]]
    if target == "windows-x64":
        libs.extend(["-lkernel32", "-lntdll"])
    subprocess.run(["zig", "cc", "-target", ZIG_TARGETS[target], "-std=c11", "-O2", "-s", "-Isdk/include",
                    project.entry, *libs, "-o", binary], cwd=project.path, check=True)
    return binary


def go_build(project, work, *, release, target=None):
    env = project.environment()
    windows = sys.platform == "win32"
    if target and target != doctor.native_host()[0]:
        from portable_deps import GO_TARGETS
        if target == "macos-arm64":
            raise ValueError("Build Go apps on macOS arm64 with the Apple SDK and its system libraries.")
        tag = GO_TARGETS[target]
        link = regular(project.path, "sdk/bindings/go/link.go").read_bytes()
        if f"#cgo {tag} LDFLAGS: -ltidal_static_".encode() not in link:
            raise ValueError("Cross-building Go requires the four-target dependency from tidal new go NAME --portable.")
        if not shutil.which("zig"):
            raise ValueError("Put Zig 0.14.1 on PATH for the Go cross-compiler.")
        goos, goarch = tag.split(",")
        windows = goos == "windows"
        triple = "x86_64-windows-gnu" if windows else ZIG_TARGETS[target]
        env.update(GOOS=goos, GOARCH=goarch, CGO_ENABLED="1", CC=f"zig cc -target {triple}")
    binary = work / ("app.exe" if windows else "app")
    flags = ["-trimpath", "-buildvcs=false", "-ldflags=-s -w"] if release else []
    subprocess.run(["go", "build", "-p", "2", *flags, "-o", binary, "."], cwd=project.path,
                   env=env, check=True, stdin=subprocess.DEVNULL, stdout=sys.stderr)
    return binary


def native_files(project, stage, work, name, target, prefix):
    lang = project.language
    if lang == "c" and prefix:
        binary = cross_c(project, work, target, prefix)
    elif lang == "go":
        binary = go_build(project, work, release=True, target=target)
    else:
        command = project.build(work, release=True, zig_target=ZIG_TARGETS[target] if lang == "zig" else None)
        binary = Path(command[0])
    executable = name + (".exe" if target == "windows-x64" else "")
    check_executable(binary, target)
    shutil.copyfile(binary, stage / executable)
    (stage / executable).chmod(0o755)
    source = {"zig": "vendor/tidal/", "c": "sdk/", "go": "sdk/bindings/go/", "rust": "sdk/bindings/rust/"}[lang]
    for notice in NOTICES:
        folder = "src/fonts/" if lang == "zig" and notice.endswith(".txt") else ""
        copy(project.path, stage, source + folder + notice, "licenses/tidal-kit/" + notice)
    return "native", ["./" + executable]


def inventory(stage):
    return {p.relative_to(stage).as_posix(): digest_file(p) for p in sorted(stage.rglob("*")) if p.is_file()}


def package(stage, output, binary):
    # Normalize times, order and modes. Compiler output itself can vary by host.
    with ZipFile(output, "x") as archive:
        for path in sorted(stage.rglob("*")):
            if path.is_file():
                relative = path.relative_to(stage).as_posix()
                info = ZipInfo(stage.name + "/" + relative)
                info.create_system = 3
                info.external_attr = (0o100755 if relative == binary else 0o100644) << 16
                info.compress_type = ZIP_DEFLATED
                info.file_size = path.stat().st_size
                with path.open("rb") as source, archive.open(info, "w") as dest:
                    shutil.copyfileobj(source, dest)


def distribute(project, args):
    lang = project.language
    if lang in NODE:
        if args.target:
            raise ValueError("Node.js projects are portable. Omit --target.")
        target = "node"
    else:
        target = args.target or doctor.native_host()[0]
    if args.prefix and lang not in ("python", "c"):
        raise ValueError("--prefix only selects native inputs for Python and C.")
    prefix = args.prefix.absolute() if args.prefix else None
    if lang in ("python", "c", "rust") and target != doctor.native_host()[0]:
        if lang == "rust":
            raise ValueError(f"Build this {lang} starter on {target} with a matching native dependency.")
        prefix = prefix or doctor.ROOT / "dist" / target
    name = component(project.path.name if args.name is None else args.name)
    parent = (args.out or project.path / "dist").absolute()
    base = name + "-" + target
    zipped = args.action == "package"
    output = parent / (base + ".zip" if zipped else base)
    sidecar = parent / (output.name + ".sha256")
    for path in [output, sidecar] if zipped else [output]:
        if path.exists() or path.is_symlink():
            raise ValueError(f"Output already exists: {path}. Choose a fresh --out or --name.")
    parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=parent, prefix=".tidal-") as temp:
        work = Path(temp)
        stage = work / base
        stage.mkdir()
        if lang in NODE:
            runtime, command = node_files(project, stage)
        elif lang == "python":
            runtime, command = python_files(project, stage, target, prefix)
        else:
            runtime, command = native_files(project, stage, work, name, target, prefix)
        for raw in args.include:
            item = Path(raw)
            if item.is_absolute() or item.drive or not item.parts or ".." in item.parts:
                raise ValueError(f"--include needs a project-relative file: {raw}")
            copy(project.path, stage, item.as_posix())
        files = inventory(stage)
        paths = [p.relative_to(stage).as_posix() for p in stage.rglob("*")]
        paths.append("tidal-app.json")
        if len({unicodedata.normalize("NFC", p).casefold() for p in paths}) != len(paths):
            raise ValueError("Conflicting output names. Check case, Unicode and the reserved tidal-app.json.")
        details = dict(name=name, language=lang, target=target, runtime=runtime, command=command)
        (stage / "tidal-app.json").write_bytes((json.dumps(dict(**details, files=files), indent=2,
                                                            ensure_ascii=False) + "\n").encode())
        if zipped:
            archive = work / output.name
            package(stage, archive, command[0][2:] if runtime == "native" else None)
            details["sha256"] = digest_file(archive)
            with sidecar.open("xb") as stream:
                stream.write(f"{details['sha256']}  {output.name}\n".encode())
            try:
                archive.rename(output)
            except BaseException:
                sidecar.unlink()
                raise
        else:
            stage.rename(output)
    details["path"] = str(output)
    if args.json:
        return json.dumps(details, ensure_ascii=False) + "\n"
    command = command.copy()
    if target == "windows-x64" and runtime == "native":
        command[0] = ".\\" + command[0][2:]
    windows = target == "windows-x64" or (target == "node" and os.name == "nt")
    launch = subprocess.list2cmdline(command) if windows else shlex.join(command)
    return (f"Created {output}\n" + (f"SHA-256 {details['sha256']}\nExtract the ZIP. " if zipped else "") +
            f"Run inside {base} ({runtime}): {launch}\n")

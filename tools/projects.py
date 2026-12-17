"""Project commands for trusted Tidal Kit starters. Python 3.9+, standard library only."""
import argparse
from contextlib import ExitStack
from dataclasses import dataclass
from difflib import unified_diff
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import stat
import statistics
import subprocess
import sys
import tempfile
import time

import app_dist
import cli_install
import doctor
import project_setup
import release_manifest
import vendor
from versions import sdk_version

ROOT = doctor.ROOT
SOURCE = (ROOT / ".git").exists()
PYTHON = sys.executable
WINDOWS = sys.platform == "win32"
NODE = ("js", "ts")
EXCLUDE = {".git", ".zig-cache", "zig-out", "__pycache__", "node_modules", "vendor",
           "target", "dist", "sdk", ".venv", "skills"}
SOURCES = {".zig", ".zon", ".py", ".rs", ".go", ".mod", ".c", ".h", ".toml",
           ".js", ".mjs", ".mts", ".ts", ".json", ".css", ".txt", ".tsv", ".csv", ".png", ".md", ".jsonl"}


def check_input(path, state):
    if not stat.S_ISREG(state.st_mode):
        raise ValueError(f"--stdin-file requires a regular file: {path}")
    if any(os.path.samestat(state, os.fstat(fd)) for fd in (1, 2)):
        raise ValueError("--stdin-file cannot also be the output or diagnostics file.")


def input_stamp(path):
    if path is None:
        return None
    try:
        state = path.stat()
    except FileNotFoundError:
        return None  # An editor can briefly remove the file while saving.
    check_input(path, state)
    return state.st_mtime_ns, state.st_size, state.st_ino


def open_input(path, flags):
    # Avoid blocking if a FIFO replaces the file between stat and open.
    return os.open(path, flags | getattr(os, "O_NONBLOCK", 0))


def run(command, cwd, *, capture=False, env=None, stdin=subprocess.DEVNULL):
    """Keep build messages off the app's stdout. Never interpret paths as shell code."""
    result = subprocess.run(command, cwd=cwd, env=env, check=True,
                            stdin=stdin, stdout=subprocess.PIPE if capture else sys.stderr)
    return result.stdout


def emit(text):
    sys.stdout.buffer.write(text.encode("utf-8"))
    sys.stdout.buffer.flush()


def python_command(tmp):
    # Timestamp-based .pyc files can miss a same-length edit within one
    # second. Use a fresh cache per build, including for imported helpers.
    return [PYTHON, "-X", f"pycache_prefix={tmp}"]


def generate(args):
    language = args.language
    template = args.template or doctor.DEFAULTS[language]
    if template not in doctor.TEMPLATES[language]:
        raise ValueError(f"Choose a {language} template from {', '.join(doctor.TEMPLATES[language])}.")
    if args.prefix and language not in project_setup.NATIVE:
        raise ValueError("--prefix only applies to C, Python, Rust and Go.")
    dest = args.directory.absolute()
    project_setup.validate_destination(dest)
    if language == "zig":
        import zig_starters
        if not SOURCE and (ROOT / zig_starters.FOLDER).is_dir():
            zig_starters.materialize(dest, template)
        else:
            run(["zig", "build", "new", "-j2", "--", dest, "--template", template], ROOT, capture=True)
    elif language in NODE:
        npm = shutil.which("npm")
        if not npm:
            raise ValueError("Put npm on PATH to install the vendored package offline.")
        run(["node", "bindings/js/cli.js", "new", language, dest, "--template", template], ROOT, capture=True)
    elif args.portable:
        from new import starter_files, write_project
        target = doctor.native_host()[0]
        files, _ = starter_files(language, template, target, None, portable=True)
        write_project(dest, files)
    else:
        command = [PYTHON, "-I", "-B", ROOT / "tools/new.py", language, dest, "--template", template]
        if args.prefix:
            command.extend(["--prefix", args.prefix.absolute()])
        else:
            # Incremental builds also catch a stale binary after switching branches.
            build = SOURCE and shutil.which("zig") is not None
            if not build:
                check = doctor.check(language, template, source_first=SOURCE)
                if check["status"] == "blocked":
                    raise ValueError(check["details"][-1])
                build = check["status"] == "build"
            if build:
                steps = ["native", "pixels"] if language == "python" else ["native-static"]
                run(["zig", "build", *steps, "-Doptimize=ReleaseSafe", "-j2"], ROOT)
            if SOURCE:
                command.extend(["--prefix", ROOT / "zig-out"])
        run(command, ROOT, capture=True)
    entry = Project.find(dest).entry
    launcher = doctor.project_launcher()
    directory = doctor.prefix_argument(dest if str(args.directory).startswith("-") else args.directory)
    if launcher == "tidal":
        emit(f"Created {language}/{template} in {dest}\nEdit {entry}. Try:\n"
             f"  cd {directory}\n  tidal test\n  tidal inspect\n  tidal dev --fit\n"
             "Stop with Ctrl+C, then run tidal build or tidal package.\n")
        return
    emit(f"Created {language}/{template} in {dest}\nEdit {entry}. From here, try:\n"
         f"  {launcher} test {directory}\n  {launcher} inspect {directory}\n"
         f"  {launcher} dev {directory} --fit\n")


@dataclass
class Project:
    path: Path
    language: str
    entry: str

    @classmethod
    def find(cls, path):
        path = path.resolve(strict=True)
        entries = [
            ("zig", "main.zig", "vendor/tidal/build.zig"),
            ("rust", "src/main.rs", "sdk/bindings/rust/Cargo.toml"),
            ("go", "main.go", "sdk/bindings/go/go.mod"),
            ("js", "main.js", "vendor/tidal-kit/package.json"),
            ("ts", "main.mts", "vendor/tidal-kit/package.json"),
        ]
        entries.extend(("python", name + ".py", "tidal/__init__.py") for name in doctor.TEMPLATES["python"])
        entries.extend(("c", name + ".c", "sdk/include/tidal.h") for name in doctor.TEMPLATES["c"])
        matches = [(lang, entry) for lang, entry, marker in entries
                   if (path / entry).is_file() and (path / marker).is_file()]
        if len(matches) != 1:
            raise ValueError(f"Expected one generated Tidal starter in {path}. See tidal new --help.")
        return cls(path, *matches[0])

    def environment(self):
        env = os.environ.copy()
        if self.language == "go":
            env["GOWORK"] = "off"
        if self.language == "rust":
            env.pop("TIDAL_LIB_DIR", None)
        if self.language == "python":
            env.pop("PYTHONPATH", None)
            env.pop("TIDAL_LIB_DIR", None)
        return env

    def compile_c(self, tmp, name, release=False):
        # These are fixed starter names, never interpolated user paths.
        command = doctor.c_commands(doctor.native_host()[0], name)[2].split()
        exe = tmp / (name + (".exe" if WINDOWS else ""))
        if WINDOWS:
            command[-1:] = ["/Fe:" + str(exe), "/Fo:" + str(exe.with_suffix(".obj"))]
        else:
            command[-1] = exe
        if release:
            command.insert(1, "/O2" if WINDOWS else "-O2")
        run(command, self.path)
        return exe

    def check_node_install(self):
        # Keep an unrelated parent workspace from supplying a different SDK.
        if not (self.path / "node_modules/tidal-kit/package.json").is_file():
            raise ValueError("Run npm install --prefix . --workspaces=false --offline --ignore-scripts --no-audit --no-fund in the app directory.")

    def test(self, tmp):
        lang = self.language
        if lang == "c":
            command = [self.compile_c(tmp, "test_" + Path(self.entry).stem)]
        elif lang == "python":
            command = [*python_command(tmp), "-m", "unittest", "discover"]
        elif lang == "go":
            command = ["go", "test", "-p", "2", "./..."]
        elif lang == "rust":
            command = ["cargo", "test", "--offline", "-j", "2"]
        elif lang == "zig":
            command = ["zig", "build", "test", "-j2"]
        else:
            self.check_node_install()
            command = [shutil.which("npm") or "npm", "test", "--prefix", ".", "--workspaces=false"]
        # Some Node starters write a rendered ANSI frame as their test.
        result = run(command, self.path, env=self.environment(), capture=lang in NODE)
        if result is not None:
            print("npm test passed.", file=sys.stderr)

    def build(self, tmp, release=False, zig_target=None):
        """Return an argv for the app itself. Keep build tools out of the timed path."""
        lang = self.language
        env = self.environment()
        if lang == "zig":
            flags = ["-Doptimize=ReleaseSafe"] if release else []
            if zig_target:
                flags.append("-Dtarget=" + zig_target)
            windows = "windows" in zig_target if zig_target else WINDOWS
            run(["zig", "build", "install", "-j2", "--prefix", tmp, *flags], self.path)
            executables = [p for p in (tmp / "bin").iterdir()
                           if p.is_file() and (p.suffix == ".exe" if windows else p.suffix == "")]
            if len(executables) != 1:
                raise ValueError("Expected exactly one installed Zig executable.")
            return executables
        if lang == "rust":
            if release:
                env.setdefault("CARGO_PROFILE_RELEASE_STRIP", "symbols")
            flags = ["--release"] if release else []
            output = run(["cargo", "build", "--offline", "-j", "2", "--message-format=json-render-diagnostics",
                          *flags], self.path, capture=True, env=env)
            artifacts = [json.loads(line) for line in output.splitlines()]
            executables = [a["executable"] for a in artifacts
                           if a.get("executable") and "bin" in a["target"]["kind"]]
            if len(executables) != 1:
                raise ValueError("Expected exactly one Rust binary target.")
            return executables
        if lang == "go":
            return [app_dist.go_build(self, tmp, release=release)]
        if lang == "c":
            return [self.compile_c(tmp, Path(self.entry).stem, release)]
        if lang == "python":
            return [*python_command(tmp), self.entry]
        self.check_node_install()
        return ["node", "run.mjs" if lang == "ts" else self.entry]

    def preview(self, command, size, args):
        option = "--preview" if self.language in NODE else "--snapshot"
        dimensions = list(map(str, size)) if size else []
        with ExitStack() as stack:
            stdin = subprocess.DEVNULL
            if args.stdin_file is not None:
                stdin = stack.enter_context(open(args.stdin_file, "rb", opener=open_input))
                check_input(args.stdin_file, os.fstat(stdin.fileno()))
            data = run([*command, option, *dimensions, *args.forwarded], self.path,
                       capture=True, env=self.environment(), stdin=stdin)
        text = data.decode("utf-8").replace("\r\n", "\n")
        if not text or any(c != "\n" and (ord(c) < 32 or 127 <= ord(c) < 160) for c in text):
            raise ValueError(f"Expected a plain UTF-8 frame from {option}. Use a current starter.")
        if not text.endswith("\n"):
            text += "\n"
        if size and text.count("\n") != size[1]:
            raise ValueError(f"The starter did not emit {size[1]} rows. Use a current starter.")
        return text

    def changes(self):
        outputs = [os.fstat(fd) for fd in (1, 2)]
        for root, dirs, files in os.walk(self.path):
            dirs[:] = sorted(d for d in dirs if d not in EXCLUDE and not d.startswith("."))
            for name in sorted(files):
                source = Path(root) / name
                if source.suffix in SOURCES and not name.startswith("."):
                    try:
                        state = source.stat()
                    except FileNotFoundError:
                        continue
                    # Redirected frames and build logs are outputs, even inside the app.
                    if not any(os.path.samestat(state, out) for out in outputs):
                        yield source, state.st_mtime_ns, state.st_size, state.st_ino


def digest(frame):
    return hashlib.sha256(frame.encode()).hexdigest()


def inspect(project, tmp, args):
    frame = project.preview(project.build(tmp), args.size, args)
    if args.check:
        expected = args.check.read_text(encoding="utf-8")
        if frame == expected:
            return 0
        for line in unified_diff(expected.splitlines(True), frame.splitlines(True),
                                 fromfile=str(args.check), tofile=project.entry):
            sys.stderr.write(line)
        return 1
    if args.json:
        emit(json.dumps(dict(language=project.language, entry=project.entry, size=args.size,
                             sha256=digest(frame), text=frame), ensure_ascii=False) + "\n")
    else:
        emit(frame)
    return 0


def bench(project, tmp, args):
    command = project.build(tmp, release=True)
    reference = project.preview(command, args.size, args)
    times = []
    for _ in range(args.rounds):
        start = time.perf_counter_ns()
        frame = project.preview(command, args.size, args)
        times.append((time.perf_counter_ns() - start) / 1e6)
        if frame != reference:
            raise ValueError("Preview changed between runs. Use deterministic sample data.")
    print(json.dumps(dict(language=project.language, entry=project.entry, size=args.size, rounds=len(times),
                          metric="process-to-preview-and-exit-ms", sha256=digest(reference),
                          median=statistics.median(times), p95=sorted(times)[math.ceil(.95 * len(times)) - 1])))


def terminal_size():
    cols, rows = os.get_terminal_size()
    # Track the status row too. Resizing between one and two rows needs a repaint even
    # though both sizes leave one row for the app.
    return max(1, min(cols, 256)), max(1, min(rows, 129))


def watch_status(size):
    cols, rows = size
    grid = f"{cols}x{rows}"
    # Avoid wrapping past the last cell. Always keep key names whole.
    for label in (f"{grid}   Ctrl+C stop", f"{grid}  ^C", grid, "^C"):
        if len(label) < cols:
            return label
    return ""


def show_preview(path, frame, fit_bounds):
    if sys.stdout.isatty() and os.environ.get("TERM") != "dumb" and not WINDOWS:
        emit("\x1b[H\x1b[2J")
    if fit_bounds and fit_bounds[1] == 1:
        emit(frame[:-1] + "\r")  # A newline would scroll the only row away.
        return
    emit(frame)
    if fit_bounds:
        cols, rows = fit_bounds
        print(watch_status((cols, rows - 1)), end="\r", file=sys.stderr, flush=True)
    else:
        print(f"Watching {path}  ·  Ctrl+C to stop", file=sys.stderr)


def argument_files(directory, values):
    """Watch standalone regular file arguments, including files created after startup."""
    outputs = [os.fstat(fd) for fd in (1, 2)]
    for value in values:
        if value.startswith("-"):
            continue
        path = directory / value
        try:
            state = path.stat()
        except OSError:
            # This may be ordinary text, such as a label or a long search term.
            continue
        if stat.S_ISREG(state.st_mode) and not any(os.path.samestat(state, out) for out in outputs):
            yield path, state.st_mtime_ns, state.st_size, state.st_ino


def watch(project, args):
    if args.fit and not sys.stdout.isatty():
        raise ValueError("Use --fit in a terminal or --size COLS ROWS for redirected output.")
    def observe():
        return (tuple(project.changes()), input_stamp(args.stdin_file),
                tuple(argument_files(project.path, args.forwarded)),
                terminal_size() if args.fit else args.size)

    built = previous = command = None
    with ExitStack() as outputs:
        while True:
            current = observe()
            if current != previous:
                # Debounce editor replacements and rapid terminal resizes.
                time.sleep(.12)
                if current != observe():
                    continue
                sources, _, _, bounds = current
                size = (bounds[0], max(1, bounds[1] - 1)) if args.fit else bounds
                try:
                    if sources != built:
                        # Keep this build for pure resizes, including while the
                        # editor is open. A renamed output starts in a clean folder.
                        outputs.close()
                        command = None
                        built = sources
                        folder = outputs.enter_context(tempfile.TemporaryDirectory(prefix="tidal-preview-"))
                        command = project.build(Path(folder))
                    frame = project.preview(command, size, args) if command else None
                except (OSError, ValueError, subprocess.CalledProcessError) as error:
                    previous = current
                    print(f"Preview failed. {error}\nWatching for the next save.", file=sys.stderr)
                else:
                    # An output failure cannot be repaired by saving the source.
                    # The app can take longer than a resize or a save. Suppress
                    # obsolete output and retry even if bounds return to this size.
                    if current != observe():
                        previous = None
                        continue
                    previous = current
                    if frame is not None:
                        show_preview(project.path, frame, bounds if args.fit else None)
            time.sleep(.25)


def parser():
    cli = argparse.ArgumentParser(prog="tidal", description="Create, test and ship Tidal Kit apps offline. "
                                  "Run tidal new my-app, then cd my-app and run tidal dev.",
                                  epilog="Project commands default to the current directory. Use install-cli to link the SDK. "
                                         "The npm package ships its own Node.js commands.")
    cli.add_argument("--version", action="version", version=f"Tidal Kit SDK {sdk_version()}")
    commands = cli.add_subparsers(dest="action", required=True)
    cli.new_parser = project_setup.add_parser(commands)
    cli_install.add_parser(commands)
    app_dist.add_parsers(commands)
    vendor.add_parser(commands)
    release_manifest.add_options(commands.add_parser("verify", help="verify a download offline"))
    listing = commands.add_parser("list", help="show starter templates and defaults")
    listing.add_argument("--json", action="store_true")
    for name, desc in (("test", "run the starter tests"), ("run", "run the interactive app"),
                       ("inspect", "print a plain text frame"), ("dev", "refresh a preview on each save"),
                       ("bench", "measure repeatable preview launches as JSON")):
        sub = commands.add_parser(name, help=desc, description=desc + " (trusted projects only)")
        sub.add_argument("directory", type=Path, nargs="?", default=Path.cwd(),
                         help="generated project (default: current directory)")
        if name in ("dev", "inspect", "bench"):
            sub.add_argument("--stdin-file", type=Path, metavar="FILE",
                             help="open a regular file from the current directory as stdin for each preview")
            sub.epilog = "Pass app arguments after --. The launcher supplies --snapshot or --preview."
            sizing = sub.add_mutually_exclusive_group()
            sizing.add_argument("--size", nargs=2, type=int, metavar=("COLS", "ROWS"),
                                help="render at 1..256 columns and 1..128 rows")
            if name == "dev":
                sizing.add_argument("--fit", action="store_true", help="follow the terminal size")
        if name == "run":
            sub.epilog = "Pass arguments to the app after --, e.g. tidal run viewer -- notes.txt"
        if name == "inspect":
            mode = sub.add_mutually_exclusive_group()
            mode.add_argument("--json", action="store_true")
            mode.add_argument("--check", type=Path, metavar="FILE", help="compare the frame to a saved preview")
        if name == "bench":
            sub.add_argument("--rounds", type=int, default=10, metavar="N", help="timed launches, 1 to 1000")
    commands.add_parser("doctor", help="check toolchains and libraries (doctor --help for options)")
    commands.add_parser("docs", help="search the offline manual (docs --help for options)")
    return cli


def main():
    try:
        if sys.argv[1:2] == ["doctor"]:
            return doctor.main(sys.argv[2:], source_first=SOURCE, launcher=True)
        if sys.argv[1:2] == ["docs"]:
            return subprocess.call(["node", ROOT / "tools/help.mjs", *sys.argv[2:]])
        argv = sys.argv[1:]
        forwarded = []
        if argv and argv[0] in ("run", "inspect", "bench", "dev") and "--" in argv:
            boundary = argv.index("--")
            argv, forwarded = argv[:boundary], argv[boundary + 1:]
        cli = parser()
        # Support flags between the optional language and the destination.
        args = cli.new_parser.parse_intermixed_args(argv[1:]) if argv[:1] == ["new"] else cli.parse_args(argv)
        if args.action == "new":
            generate(project_setup.resolve(args))
        elif args.action == "install-cli":
            emit(cli_install.install(args.bin_dir))
        elif args.action == "verify":
            emit(release_manifest.verify_download(args.path, sha256=args.sha256) + "\n")
        elif args.action == "vendor":
            emit(vendor.install(args))
        elif args.action == "list":
            if args.json:
                print(json.dumps({k: dict(default=doctor.DEFAULTS[k], templates=v)
                                  for k, v in doctor.TEMPLATES.items()}))
            else:
                for name, templates in doctor.TEMPLATES.items():
                    print(f"{name:7} " + "  ".join(t + ("*" if t == doctor.DEFAULTS[name] else "") for t in templates))
                print("* default")
        else:
            if getattr(args, "size", None) and not (1 <= args.size[0] <= 256 and 1 <= args.size[1] <= 128):
                raise ValueError("Choose 1..256 columns and 1..128 rows.")
            if args.action == "bench" and not 1 <= args.rounds <= 1000:
                raise ValueError("Choose --rounds between 1 and 1000.")
            if args.action in ("inspect", "bench", "dev"):
                for arg in forwarded:
                    flag = arg.partition("=")[0]
                    if arg in ("-h", "--help"):
                        raise ValueError(f"Use tidal run APP -- {arg} for app help instead of a preview.")
                    if flag in ("--snapshot", "--preview"):
                        raise ValueError(f"The launcher supplies {flag}. Use --size COLS ROWS before --.")
                args.forwarded = forwarded
                if args.stdin_file is not None:
                    check_input(args.stdin_file, args.stdin_file.stat())
            project = Project.find(args.directory)
            if args.action in ("build", "package"):
                emit(app_dist.distribute(project, args))
                return 0
            if args.action == "dev":
                watch(project, args)
                return 0
            with tempfile.TemporaryDirectory(prefix="tidal-") as folder:
                tmp = Path(folder)
                if args.action == "test":
                    project.test(tmp)
                elif args.action == "run":
                    return subprocess.call([*project.build(tmp), *forwarded], cwd=project.path, env=project.environment())
                elif args.action == "inspect":
                    return inspect(project, tmp, args)
                else:
                    bench(project, tmp, args)
    except KeyboardInterrupt:
        return 130
    except BrokenPipeError:
        # Do not retry a buffered write during interpreter shutdown.
        try:
            sys.stdout.close()
        except BrokenPipeError:
            pass
        return 1
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        if isinstance(error, subprocess.CalledProcessError) and error.stdout:
            sys.stderr.buffer.write(error.stdout)
        print(f"tidal: {error}", file=sys.stderr)
        return 1
    return 0

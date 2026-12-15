"""Verify the vendored source package and an independent Zig 0.14.1 consumer."""
import argparse
from pathlib import Path
from tempfile import TemporaryDirectory
import gzip
import os
import re
import shutil
import subprocess
import sys
import tarfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "tools"))
from versions import sdk_version
from zig_command import zig_command

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--from-source", action="store_true",
                    help="test a temporary archive and the first edits in the starter guides, leaving dist/zig alone")
options = parser.parse_args()

version = sdk_version()
name = "tidal-" + version
source = root / ("dist/zig/" + name + ".tar.gz")
zig = zig_command()

# The first exercise in each generated README. Edit only the disposable
# downstream copy, after checking that the unmodified project is relocatable.
first_edits = {
    "counter": (("カウント", "Attempts"), ("ui.widgets.Theme{}", "ui.design.preset(.paper)")),
    "projects": ((".percent = 85", ".percent = 75"), ("In review  85%", "In review  75%")),
    "compose": (('"Compose"', '"Draft"'),),
    "jobs": (("Build API", "Build CLI"),),
}
edited_text = {"counter": "Attempts   0", "projects": "In review  75%", "compose": "Draft", "jobs": "#000001 Build CLI"}


def file_set(base):
    return {p.relative_to(base) for p in base.rglob("*") if p.is_file()}


def check_distribution(work, app):
    """Use a clean Git export in the subsequent builds and test Zig's .paths filter."""
    files = file_set(app)
    if shutil.which("git"):
        repo = work / "parent"
        repo.mkdir()
        original = repo / app.name
        app.rename(original)
        (repo / ".gitignore").write_text("vendor/\n**/vendor/**\n*.bin\n*.h\n*.ms\nbench/\nexamples/\n", encoding="ascii")
        (original / "vendor/tidal/src/fonts/private.bin").write_bytes(b"ignored")
        cache = original / "vendor/tidal/.zig-cache"
        cache.mkdir()
        (cache / "temporary.zig").write_bytes(b"ignored")
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        checkout = work / "clean checkout"
        for args in (["init", "-q"], ["add", "."], ["checkout-index", "--all", f"--prefix={checkout.as_posix()}/"]):
            subprocess.run(["git", *args], cwd=repo, env=env, check=True, timeout=30)
        (checkout / app.name).rename(app)
        exported = file_set(app)
        if exported != files:
            raise RuntimeError(f"Git export differs from generated starter: {exported ^ files}")

    package = work / "app.tar.gz"
    with tarfile.open(package, mode="w:gz") as archive:
        archive.add(app, arcname=app.name)
    cache = work / "fetch cache"
    digest = subprocess.check_output([*zig, "fetch", package], cwd=work, timeout=60, text=True,
                                     env=dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(cache))).strip()
    fetched = file_set(cache / "p" / digest)
    if fetched != files:
        raise RuntimeError(f"Zig fetch differs from generated starter: {fetched ^ files}")


with TemporaryDirectory(prefix="tidal downstream ") as temp:
    work = Path(temp)
    # A developer can check the package without replacing a release archive.
    staging = work / "local build"
    package = [sys.executable, "-I", root / "tools/zig_package.py", "--output-dir", staging]
    help_text = subprocess.check_output([*package, "--help"], cwd=work, timeout=10)
    if b"--output-dir" not in help_text or staging.exists():
        raise RuntimeError("Package help must not write an archive")
    staged = Path(subprocess.check_output(package, cwd=work, timeout=30, text=True).strip())
    if staged != staging / source.name or not staged.is_file():
        raise RuntimeError("The source packager did not write the requested archive")
    if options.from_source:
        source = staged
        print("Testing a temporary Zig archive from this checkout", flush=True)
    else:
        # Compare the tar streams across Python versions and compression levels.
        if not source.is_file():
            raise RuntimeError("Missing distribution. Use --from-source to test the current checkout.")
        if gzip.decompress(staged.read_bytes()) != gzip.decompress(source.read_bytes()):
            raise RuntimeError("The staged Zig package differs from the distribution")
    subprocess.run([*zig, "fetch", source], cwd=work, check=True, timeout=60)
    with tarfile.open(source, mode="r:gz") as archive:
        archive.extractall(work, filter="data")
    dep = work / name
    expected = file_set(dep)
    # Keep nested Zig imports in the SDK without bundling the JS demo's PNGs.
    review = Path("examples/review")
    modules = {p.relative_to(root) for p in (root / review).glob("*.zig")}
    if not modules or {p for p in expected if review in p.parents} != modules:
        raise RuntimeError("Unexpected review modules in the Zig SDK")
    for path in modules | {review.with_suffix(".zig"), Path("examples/session.ms")}:
        if (dep / path).read_bytes() != (root / path).read_bytes():
            raise RuntimeError(f"Outdated source in the Zig SDK: {path}")

    def generate(*args, success=True):
        result = subprocess.run([*zig, "build", "new", "--", *args], cwd=dep,
                                timeout=180, capture_output=True)
        if (result.returncode == 0) != success:
            raise RuntimeError(f"Unexpected result for {args}: {result.stdout!r} {result.stderr!r}")
        return result.stdout + result.stderr

    skill = Path("skills/tidal-kit/SKILL.md")
    if (dep / skill).read_bytes() != (root / skill).read_bytes():
        raise RuntimeError("The Zig SDK is missing the current implementation skill")
    help_text = generate("--help")
    if any(choice not in help_text for choice in (b"counter", b"projects", b"compose", b"jobs")) or (dep / "--help").exists():
        raise RuntimeError("Expected starter choices without creating an app")
    for flags in (["--unknown"], ["--template"], ["--template", "unknown"],
                  ["--template", "counter", "--template", "projects"], ["extra"]):
        generate("Unused", *flags, success=False)
        if (dep / "Unused").exists():
            raise RuntimeError(f"Invalid arguments created a project: {flags}")
    empty = work / "empty"
    empty.mkdir()
    generate(empty, "--template", "projects", success=False)
    if list(empty.iterdir()):
        raise RuntimeError("Generator modified an existing empty directory")
    incomplete = work / "Incomplete"
    for path in ("starter/README.md", "starter/build.zig.zon", "examples/projects.zig", "src/system.zig",
                 "src/fonts/ui-400.bin", "src/fonts/ui-600.bin",
                 "src/fonts/mono-400.bin", "src/fonts/mono-700.bin", "src/fonts/LICENSE-Inter.txt", "examples/session.ms"):
        (dep / path).rename(work / "held")
        try:
            message = generate(incomplete, "--template", "projects", success=False)
            if path.encode() not in message or incomplete.exists():
                raise RuntimeError(f"Missing {path} should be diagnosed before creating a project: {message!r}")
        finally:
            (work / "held").rename(dep / path)
    # An import added after this release must be checked without updating a file list.
    nested = dep / "src/probe_module"
    nested.mkdir()
    probe = nested / "feature.zig"
    probe.write_bytes(b'// @import("example.zig")\nconst x = @import("../future.zig");\n')
    try:
        message = generate(incomplete, success=False)
        if b"src/future.zig" not in message or incomplete.exists():
            raise RuntimeError(f"Missing nested dependency left a project: {message!r}")
    finally:
        probe.unlink()
        nested.rmdir()
    # A system-wide SDK can be read-only. Its permissions must not propagate
    # to the user's editable app, including files copied into the vendor tree.
    if os.name == "posix":
        module = dep / "src/root.zig"
        held = work / "linked source"
        module.rename(held)
        try:
            module.symlink_to(held)
            message = generate(incomplete, success=False)
            if b"src/root.zig" not in message or b"symbolic link" not in message or incomplete.exists():
                raise RuntimeError("Generator silently skipped a linked source")
        finally:
            held.replace(module)
        layout = dep / "src/layout.zig"
        before = layout.stat().st_mode
        try:
            layout.chmod(0)
            # A privileged build user may still have read access.
            if not os.access(layout, os.R_OK):
                message = generate(incomplete, success=False)
                if b"src/layout.zig" not in message or incomplete.exists():
                    raise RuntimeError("Unreadable SDK source left a partially created project")
        finally:
            layout.chmod(before)
        for path in ("examples/projects.zig", "src/root.zig", "tools/new.zig", "starter/README.md"):
            (dep / path).chmod(0o400)
    generate("--template", "projects", "Before")
    if (dep / "Before/main.zig").read_bytes() != (dep / "examples/projects.zig").read_bytes():
        raise RuntimeError("Template before destination selected the wrong source")

    for binary, template, flags in (
        ("counter", "starter/main.zig", []),
        ("projects", "examples/projects.zig", ["--template", "projects"]),
        ("jobs", "examples/jobs.zig", ["--template", "jobs"]),
        ("compose", "examples/compose.zig", ["--template", "compose"]),
    ):
        app = work / "My App"
        generate(app, *flags)
        guide = (app / "README.md").read_text(encoding="utf-8")
        if not guide.startswith("# " + binary.title() + "\n") or "zig build test" not in guide:
            raise RuntimeError(f"Missing {binary} quickstart")
        preview = "zig build run -- --snapshot" + (" 60 17" if binary == "projects" else "")
        if preview + "\n" not in guide or any(new.strip('"') not in guide for _, new in first_edits[binary]):
            raise RuntimeError(f"Missing {binary} preview or first change")
        for link in re.findall(r"\]\(([^)]+)\)", guide):
            target = (app / link).resolve()
            if not target.is_relative_to(app.resolve()) or not target.is_file():
                raise RuntimeError(f"Broken {binary} guide link: {link}")
        main = app / "main.zig"
        original = (dep / template).read_bytes()
        if main.read_bytes() != original:
            raise RuntimeError(f"Missing editable source from {template}")
        main.write_bytes(original + b"// local changes\n")
        generate(app, *flags, success=False)
        if main.read_bytes() != original + b"// local changes\n":
            raise RuntimeError("Project generator did not preserve an existing directory")
        # The generator must neither omit files nor pull in local caches.
        sdk = app / "vendor/tidal"
        if os.name == "posix":
            for path in (main, sdk / "src/root.zig", sdk / "tools/new.zig", sdk / "README.md"):
                if not path.stat().st_mode & 0o200:
                    raise RuntimeError(f"Generated a read-only file: {path}")
        actual = file_set(sdk)
        if expected != actual:
            raise RuntimeError(f"Generated SDK differs from tarball: {expected ^ actual}")
        for path in expected:
            if (dep / path).read_bytes() != (sdk / path).read_bytes():
                raise RuntimeError(f"Generated SDK has unexpected contents for {path}")
        app.rename(work / binary)

    check_distribution(work, work / "projects")

    # Check the compiler cache too. Zig normally runs anonymous imports
    # even when the filter has selected no named tests.
    def selection(*args, error=None):
        result = subprocess.run([*zig, "build", *args, "--summary", "all"], cwd=dep,
                                timeout=420, capture_output=True, text=True)
        output = result.stdout + result.stderr
        if error is not None:
            if result.returncode == 0 or error not in output:
                raise RuntimeError(f"Expected {error} for {args}: {output}")
        elif result.returncode != 0:
            raise RuntimeError(f"Step selection failed for {args}: {output}")
        return output

    # Each selector belongs to its step. A bad name must fail before even
    # the valid member of the request has been installed.
    for bad, diagnostic in (("plto", "Unknown -Dapp=plto"), ("coast", "zig build coast")):
        prefix = work / ("invalid " + bad)
        selection("apps", "-Dapp=choose", "-Dapp=" + bad, "--prefix", prefix, error=diagnostic)
        if file_set(prefix):
            raise RuntimeError(f"Partial installation for -Dapp={bad}")

    suffix = ".exe" if os.name == "nt" else ""
    prefix = work / "selected apps"
    selection("apps", "-Dapp=choose", "-Dapp=plot", "-Dtest-app=fiels", "-Doptimize=ReleaseSmall", "--prefix", prefix)
    expected_apps = {Path("bin") / (app + suffix) for app in ("choose", "plot")}
    if file_set(prefix) != expected_apps:
        raise RuntimeError(f"Unexpected selected applications: {file_set(prefix)}")
    prefix = work / "selected review"
    selection("apps", "-Dapp=review", "-Doptimize=ReleaseSafe", "--prefix", prefix)
    if file_set(prefix) != {Path("bin") / ("tidal-review" + suffix)}:
        raise RuntimeError(f"Unexpected review installation: {file_set(prefix)}")
    print("PASS Zig application selection, review name and invalid requests", flush=True)

    for _ in range(2):
        summary = selection("test-apps", "-Dtest-app=files", "-Dtest-filter=reload", "-Dapp=coast")
        if "run test-files" not in summary or "run test-logs" in summary:
            raise RuntimeError(f"Expected only the Files test runner: {summary}")
    summary = selection("test-apps", "-Dtest-app=files", "-Dtest-app=logs",
                        "-Dtest-filter=reload", "-Dtest-filter=search")
    if "run test-files" not in summary or "run test-logs" not in summary:
        raise RuntimeError(f"Expected both application test runners: {summary}")
    selection("test-apps", "-Dtest-app=fiels", error="Unknown -Dtest-app=fiels")
    selection("test", "-Dtest-filter=nonexistent-tidal-case-91ff", error="no named tests matched")
    print("PASS Zig test selection, warm runs, multiple apps and unmatched filters", flush=True)

    # A fresh extraction compiles both suites. Zig can schedule the library
    # tests after the last application, so allow one build budget per suite.
    subprocess.run([*zig, "build", "-Doptimize=ReleaseSafe", "test", "test-apps", "--summary", "all"],
                   cwd=dep, timeout=2 * 420, check=True)
    prefix = work / "review only"
    subprocess.run([*zig, "build", "install-review", "-Dapp=choose", "-Doptimize=ReleaseSafe", "--prefix", prefix],
                   cwd=dep, timeout=420, check=True)
    review_exe = prefix / "bin" / ("tidal-review.exe" if os.name == "nt" else "tidal-review")
    if {p for p in prefix.rglob("*") if p.is_file()} != {review_exe}:
        raise RuntimeError("install-review must install only the tidal-review executable")
    help_text = subprocess.check_output([review_exe, "--help"], cwd=work, stdin=subprocess.DEVNULL,
                                        timeout=10, env=dict(os.environ, PATH=str(prefix / "bin")))
    forwarded = subprocess.check_output([*zig, "build", "review", "-Dapp=coast", "-Doptimize=ReleaseSafe", "--", "--help"],
                                        cwd=dep, stdin=subprocess.DEVNULL, timeout=180)
    if b"--repo" not in help_text or forwarded != help_text:
        raise RuntimeError("zig build review did not forward --help")
    print("PASS", name, "install-review and review -- --help")
    # Even an absolute reference to the original SDK should fail after this move.
    dep.rename(work / "old SDK")
    for binary in ("counter", "projects", "compose", "jobs"):
        moved = work / binary
        subprocess.run([*zig, "build", "-Doptimize=ReleaseSafe", "test", "install", "--summary", "all"],
                       cwd=moved, timeout=420, check=True)
        exe = moved / "zig-out/bin" / (binary + ".exe" if os.name == "nt" else binary)
        if not exe.is_file():
            raise RuntimeError(f"No consumer binary for {binary}")
        # A direct executable test would miss a starter that drops b.args.
        def output(argv):
            return subprocess.run(argv, cwd=moved, check=True, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, timeout=180).stdout

        # Reuse compiled executables to avoid a second Zig build per template.
        renamed = work / ("my 仕事" + exe.suffix)
        shutil.copy2(exe, renamed)
        for app, expected in ((exe, binary), (renamed, "my 仕事")):
            usage = f"usage: {expected} [".encode()
            if not output([app, "--help"]).startswith(usage):
                raise RuntimeError(f"Incorrect command name for {app}")
            result = subprocess.run([app, "--typo"], cwd=moved, stdin=subprocess.DEVNULL,
                                    capture_output=True, timeout=15)
            if result.returncode == 0 or result.stdout or usage not in result.stderr:
                raise RuntimeError(f"Incorrect usage for {app}: {result!r}")
            if binary == "jobs":
                result = subprocess.run([app, "--tsv"], cwd=moved, input=b"broken\n",
                                        capture_output=True, timeout=15)
                if result.returncode != 1 or result.stdout or not result.stderr.startswith(
                        f"{expected}: TSV row 1: ".encode()):
                    raise RuntimeError(f"Incorrect TSV diagnostic for {app}: {result!r}")

        if binary == "counter":
            preview = output([exe, "--snapshot"])
            if "カウント   0".encode() not in preview or b"\x1b" in preview:
                raise RuntimeError(f"Invalid counter preview: {preview!r}")
            for flag in ("--help", "-h"):
                if b"--snapshot" not in output([exe, flag]):
                    raise RuntimeError(f"Missing counter preview option in {flag}")
            for args in [("--typo",), ("--snapshot", "extra"), ("-h", "--snapshot")]:
                result = subprocess.run([exe, *args], cwd=moved, stdin=subprocess.DEVNULL,
                                        capture_output=True, timeout=15)
                if result.returncode == 0 or result.stdout or b"usage: counter" not in result.stderr:
                    raise RuntimeError(f"Invalid counter invocation: {result!r}")

        previews = {
            "counter": (["--snapshot"],),
            "projects": (["--snapshot", "60", "17"], ["--svg", "84", "20"]),
            "compose": (["--snapshot"],),
            "jobs": (["--snapshot"],),
        }
        for args in previews[binary]:
            actual = output([*zig, "build", "-Doptimize=ReleaseSafe", "run", "--", *args])
            if not actual or actual != output([exe, *args]):
                raise RuntimeError(f"{binary} did not forward {args} after relocation")
            print("PASS", binary, "run forwards", *args)
        print("PASS", name, "standalone", binary, exe.stat().st_size, "bytes")
        if options.from_source:
            main = moved / "main.zig"
            edited = main.read_text(encoding="utf-8")
            for old, new in first_edits[binary]:
                if old not in edited:
                    raise RuntimeError(f"{binary} starter has no {old!r} for its first edit")
                edited = edited.replace(old, new)
            main.write_text(edited, encoding="utf-8")
            output([*zig, "build", "test"])
            frame = output([*zig, "build", "run", "--", *previews[binary][0]])
            if edited_text[binary].encode() not in frame:
                raise RuntimeError(f"{binary} preview did not show the first edit: {frame!r}")
            print("PASS", binary, "edited tests and preview")

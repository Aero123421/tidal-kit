"""Verify the vendored source package and an independent Zig 0.14.1 consumer."""
from importlib.util import find_spec
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import re
import subprocess
import sys
import tarfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "tools"))
from versions import sdk_version

version = sdk_version()
name = "tidal-" + version
source = root / ("dist/zig/" + name + ".tar.gz")
zig = [sys.executable, "-m", "ziglang"] if find_spec("ziglang") else ["zig"]
with TemporaryDirectory(prefix="tidal downstream ") as temp:
    work = Path(temp)
    subprocess.run([*zig, "fetch", source], cwd=work, check=True, timeout=60)
    with tarfile.open(source, mode="r:gz") as archive:
        archive.extractall(work, filter="data")
    dep = work / name
    expected = {p.relative_to(dep) for p in dep.rglob("*") if p.is_file()}
    # Keep nested Zig imports in the SDK without bundling the JS demo's PNGs.
    review = Path("examples/review")
    modules = {p.relative_to(root) for p in (root / review).glob("*.zig")}
    if not modules or {p for p in expected if review in p.parents} != modules:
        raise RuntimeError("Unexpected review modules in the Zig SDK")
    for path in modules | {review.with_suffix(".zig")}:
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
        actual = {p.relative_to(sdk) for p in sdk.rglob("*") if p.is_file()}
        if expected != actual:
            raise RuntimeError(f"Generated SDK differs from tarball: {expected ^ actual}")
        for path in expected:
            if (dep / path).read_bytes() != (sdk / path).read_bytes():
                raise RuntimeError(f"Generated SDK has unexpected contents for {path}")
        app.rename(work / binary)

    subprocess.run([*zig, "build", "-Doptimize=ReleaseSafe", "test", "test-apps", "--summary", "all"],
                   cwd=dep, timeout=420, check=True)
    prefix = work / "review only"
    subprocess.run([*zig, "build", "install-review", "-Doptimize=ReleaseSafe", "--prefix", prefix],
                   cwd=dep, timeout=420, check=True)
    review_exe = prefix / "bin" / ("tidal-review.exe" if os.name == "nt" else "tidal-review")
    if {p for p in prefix.rglob("*") if p.is_file()} != {review_exe}:
        raise RuntimeError("install-review must install only the tidal-review executable")
    help_text = subprocess.check_output([review_exe, "--help"], cwd=work, stdin=subprocess.DEVNULL,
                                        timeout=10, env=dict(os.environ, PATH=str(prefix / "bin")))
    forwarded = subprocess.check_output([*zig, "build", "review", "-Doptimize=ReleaseSafe", "--", "--help"],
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

"""Test the current host's native wheel from a fresh install prefix, offline."""
import argparse
from email.parser import BytesParser
import os
from pathlib import Path
import re
from shutil import copyfile
import subprocess
import sys
from tempfile import TemporaryDirectory
import venv
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from verify import host


def check_wheel_sources(archive):
    """Check the same Python API and instructions on every target without loading native code."""
    wheel = Path(archive.filename).name
    binding = ROOT / "bindings/python"
    metadata, = (name for name in archive.namelist() if name.endswith(".dist-info/METADATA"))
    info = metadata.rsplit("/", 1)[0]
    fields = BytesParser().parsebytes(archive.read(metadata))
    dist = f"tidal_kit-{fields['Version']}"
    if info != f"{dist}.dist-info" or not wheel.startswith(dist + "-"):
        raise ValueError(f"{wheel}: inconsistent version metadata")
    expected = {"Metadata-Version": "2.4", "Name": "tidal-kit", "Requires-Python": ">=3.9",
                "License-Expression": "MIT AND OFL-1.1 AND Unicode-3.0",
                "Description-Content-Type": "text/markdown"}
    if "Requires-Dist" in fields or any(fields.get_all(k) != [v] for k, v in expected.items()):
        raise ValueError(f"{wheel}: unexpected package metadata or runtime dependency")
    if fields.get_payload(decode=True) != (binding / "WHEEL.md").read_bytes():
        raise ValueError(f"{wheel}: missing or stale quick start")
    if archive.read("tidal/py.typed") != b"":
        raise ValueError(f"{wheel}: expected a PEP 561 marker")
    if archive.read("tidal/__init__.py") != (binding / "tidal.py").read_bytes():
        raise ValueError(f"{wheel}: stale Python wrapper")
    for example in ("counter.py", "snippets.py"):
        entry = "tidal/examples/" + example
        if entry not in archive.namelist() or archive.read(entry) != (binding / example).read_bytes():
            raise ValueError(f"{wheel}: missing or stale example {example}")
    declared = fields.get_all("License-File", [])
    for path in (ROOT / "LICENSE", ROOT / "NOTICE", ROOT / "src/fonts/LICENSE-Inter.txt"):
        name = path.name
        if name not in declared or archive.read(f"{info}/licenses/{name}") != path.read_bytes():
            raise ValueError(f"{wheel}: missing or stale {name}")


def check_examples(python, cwd):
    # The installed examples must work without the checkout or a terminal.
    subprocess.run([python, "-I", "-c", "import sys, tidal, importlib.metadata as m; "
                    "assert 'tidal.examples' not in sys.modules; "
                    "assert tidal.__version__ == m.version('tidal-kit')"],
                   cwd=cwd, check=True)
    for name, args, expected in (("counter", [], "カウント   0"),
                                 ("snippets", ["--filter", "meeting"], "> Meeting notes")):
        output = subprocess.check_output(
            [python, "-I", "-m", f"tidal.examples.{name}", "--snapshot", *args],
            stdin=subprocess.DEVNULL, cwd=cwd, timeout=10)
        if b"\x1b" in output or expected not in output.decode("utf-8"):
            raise ValueError(f"Unexpected {name} preview from the installed wheel")

    # Run the public quick start as a standalone script against the installed wheel.
    guide = (ROOT / "bindings/python/WHEEL.md").read_text(encoding="utf-8")
    example, = re.findall(r"^```python\n(.*?)^```$", guide, re.M | re.S)
    (cwd / "status.py").write_text(example, encoding="utf-8")
    subprocess.run([python, "-I", "status.py"], cwd=cwd, check=True)
    if b"<svg" not in (cwd / "status.svg").read_bytes():
        raise ValueError("The PyPI quick start did not generate an SVG")


def guide_examples(directory):
    # Readers copy a single fenced block. Do not let imports or variable
    # definitions from earlier examples leak into the type check.
    directory.mkdir()
    for language, path in (("en", "bindings/python/README.md"), ("ja", "docs/PYTHON.md")):
        source = (ROOT / path).read_text(encoding="utf-8")
        blocks = list(re.finditer(r"^```python\n(.*?)^```$", source, re.M | re.S))
        if not blocks:
            raise ValueError(f"No Python examples in {path}")
        for block in blocks:
            line = source.count("\n", 0, block.start()) + 2
            (directory / f"{language}_line_{line}.py").write_text(block[1], encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    source.add_argument("--wheel", type=Path, help="install the exact wheel from a distribution")
    parser.add_argument("--types", action="store_true", help="type-check an external consumer and both Python guides")
    args = parser.parse_args()
    target, shared = host()
    pixels = shared.replace("tidal.", "tidal_pixels.")
    with TemporaryDirectory(prefix="tidal wheel ") as tmp:
        temp = Path(tmp)
        if args.wheel is not None:
            wheel = args.wheel.resolve(strict=True)
            if not wheel.is_file() or wheel.suffix != ".whl":
                parser.error("expected a local .whl file")
        else:
            library = temp / target / shared
            library.parent.mkdir(parents=True)
            copyfile(args.prefix / shared, library)
            copyfile(args.prefix / pixels, temp / target / pixels)
            subprocess.run([sys.executable, ROOT / "bindings/python/build_wheels.py",
                            "--prefix", temp, "--target", target], cwd=temp, check=True)
            wheel, = (temp / "wheels").glob("*.whl")
        with ZipFile(wheel) as archive:
            check_wheel_sources(archive)
            for path in (shared, pixels):
                entry = "tidal/" + Path(path).name
                if not archive.read(entry):
                    raise ValueError(f"{wheel.name}: empty {entry}")
        env = temp / "venv"
        venv.EnvBuilder(with_pip=True).create(env)
        python = env / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
        if args.wheel is None:
            # The PEP 517 frontend should consume the very same SDK files as
            # the cross-platform packager. Build isolation stays enabled.
            local = temp / "local wheels"
            subprocess.run([python, "-I", "-m", "pip", "--isolated", "--disable-pip-version-check",
                            "wheel", "--no-index", "--no-deps", "--no-cache-dir", "--wheel-dir", local,
                            "--config-settings", f"tidal-prefix={args.prefix.resolve()}",
                            ROOT / "bindings/python"], cwd=temp, check=True)
            if (local / wheel.name).read_bytes() != wheel.read_bytes():
                raise ValueError("pip wheel changed the SDK wheel contents")
        subprocess.run([python, "-I", "-m", "pip", "--isolated", "--disable-pip-version-check",
                        "install", "--no-cache-dir", "--no-index", "--no-deps", wheel], cwd=temp, check=True)
        check_examples(python, temp)
        subprocess.run([python, "-I", ROOT / "bindings/python/test_tidal.py"],
                       cwd=temp, check=True)
        if args.types:
            # Import from the temporary venv's site-packages, without exposing
            # the checkout on the consumer's module search path.
            consumer = copyfile(ROOT / "tests/python_consumer.py", temp / "consumer.py")
            check = [sys.executable, "-m", "mypy", "--no-incremental", "--cache-dir", os.devnull,
                     "--python-executable", python]
            subprocess.run([*check, "--strict", consumer], cwd=temp, check=True)
            subprocess.run([*check, "--strict", "-p", "tidal.examples"], cwd=temp, check=True)
            guide_examples(temp / "guides")
            subprocess.run([*check, "--python-version", "3.9", "--check-untyped-defs", "guides"],
                           cwd=temp, check=True)
            subprocess.run([python, "-I", consumer], cwd=temp, check=True)
        preview = [python, "-I", ROOT / "bindings/python/preview.py"]
        plain = subprocess.check_output(preview, cwd=temp)
        if b"\x1b" in plain or b"Tide level" not in plain:
            raise ValueError("Expected a plain preview without terminal controls")
        ppm = subprocess.check_output([*preview, "--ppm"], cwd=temp)
        header = b"P6\n384 144\n255\n"
        if not ppm.startswith(header) or len(ppm) != len(header) + 384 * 144 * 3:
            raise ValueError("Unexpected PPM preview")
        # A pipe alone still permits the viewer to open the caller's console.
        if os.name == "nt":
            # DETACHED_PROCESS applies to the venv launcher. It can start the
            # actual interpreter with a new console. Detach in that child only
            # and verify the precondition before exercising the installed wheel.
            child = """
import ctypes, runpy, sys
kernel = ctypes.WinDLL("kernel32", use_last_error=True)
if kernel.GetConsoleCP() and not kernel.FreeConsole():
    raise ctypes.WinError(ctypes.get_last_error())
if kernel.GetConsoleCP():
    raise RuntimeError("The preview child still has a console")
runpy.run_path(sys.argv.pop(1), run_name="__main__")
"""
            preview = [python, "-I", "-c", child, preview[-1]]
            detached = dict(creationflags=subprocess.DETACHED_PROCESS)
        else:
            detached = dict(start_new_session=True)
        no_tty = subprocess.run([*preview, "-i"], input=b"", capture_output=True,
                                cwd=temp, timeout=10, **detached)
        if not no_tty.returncode or no_tty.stdout or b"exclusive TTY" not in no_tty.stderr:
            raise ValueError("Interactive preview should report a missing terminal")
        print(f"PASS isolated wheel {wheel.name}")


if __name__ == "__main__":
    main()

"""Exercise project creation, testing and plain previews outside the checkout."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CLI = [sys.executable, "-I", str(ROOT / "tidal")]


def invoke(directory, *args, status=0, diagnostic=None):
    result = subprocess.run([*CLI, *args], cwd=directory, capture_output=True,
                            stdin=subprocess.DEVNULL, timeout=240)
    if result.returncode != status:
        raise AssertionError((args, result.returncode, result.stdout[-1024:], result.stderr[-4096:]))
    if diagnostic is not None:
        assert diagnostic in result.stderr and not result.stdout, (result.stdout, result.stderr)
    return result.stdout


def check_sizes(app, prefix):
    sys.path.insert(0, str(ROOT / "bindings/python"))
    from tidal import Tidal
    filename = {"win32": "bin/tidal.dll", "darwin": "lib/libtidal.dylib"}.get(sys.platform, "lib/libtidal.so")
    library = prefix / filename if prefix else None
    with Tidal(1, 1, library=library) as ui:
        for width, height in ((1, 1), (36, 8), (256, 128)):
            args = ["--size", str(width), str(height)]
            info = json.loads(invoke(app, "inspect", "--json", *args))
            assert info["size"] == [width, height]
            lines = info["text"].split("\n")
            assert lines[-1] == "" and len(lines) == height + 1, (width, height, len(lines))
            for i, line in enumerate(lines[:-1]):
                assert ui.measure(line) == width, (info["language"], info["entry"], width, i, line)


def check_inputs(app, language, template):
    base = app.parent
    if (language, template) == ("python", "snippets"):
        options = ["--size", "64", "8", "--", "--filter", "meeting", "--theme", "light"]
        marker = b"> Meeting notes"
    elif (language, template) == ("js", "dashboard"):
        name = "東京 sample.md"
        (app / name).write_text("hello", encoding="utf-8")
        options = ["--size", "50", "8", "--", name]
        marker = name.encode()
    elif (language, template) == ("go", "jobs"):
        sample = base / "未処理 jobs.tsv"
        sample.write_bytes(b"99\tCargo sample\tqueued\n")
        options = ["--stdin-file", sample.name, "--", "--tsv"]
        marker = b"Cargo sample"
    else:
        return
    info = json.loads(invoke(base, "inspect", app, "--json", *options))
    assert marker in info["text"].encode(), info
    expected = base / "input.txt"
    expected.write_bytes(info["text"].encode())
    invoke(base, "inspect", app, "--check", expected, *options)
    result = json.loads(invoke(base, "bench", app, "--rounds", "2", *options))
    assert result["sha256"] == info["sha256"]


def exercise(language, template, default, prefix, sizes):
    with tempfile.TemporaryDirectory(prefix="tidal projects ") as directory:
        base = Path(directory)
        project = "東京 sample"
        if language in ("js", "ts"):
            (base / "package.json").write_text('{"name":"root","private":true,"workspaces":["*"]}', encoding="utf-8")
        options = [] if template == default else ["--template", template]
        if language in ("go", "rust", "python", "c") and prefix:
            options.extend(["--prefix", str(prefix)])
        invoke(base, "new", language, project, *options)
        app = base / project
        info = json.loads(invoke(app, "inspect", "--json"))
        entry = app / info["entry"]
        assert entry.is_file() and info["language"] == language
        frame = info["text"].encode()
        assert frame and b"\x1b" not in frame and sha256(frame).hexdigest() == info["sha256"]
        # Move before testing. Let the app have a different name than its binary.
        moved = base / "moved"
        app.rename(moved)
        source = moved / info["entry"]
        before = source.read_bytes()
        invoke(base, "new", language, moved, *options, status=1)
        assert source.read_bytes() == before
        invoke(base, "test", "moved")
        if language == "js" and template == "dashboard":
            # A green preview must not mask failures in the generated input tests.
            replay = moved / "viewer.test.js"
            saved = replay.read_bytes()
            replay.write_bytes(saved + b'\nthrow new Error("viewer-replay-failed");\n')
            invoke(base, "test", "moved", status=1, diagnostic=b"viewer-replay-failed")
            replay.write_bytes(saved)
            extra = moved / "extra.test.js"
            extra.write_text('throw new Error("additional-test-failed");', encoding="utf-8")
            invoke(base, "test", moved, status=1, diagnostic=b"additional-test-failed")
            extra.unlink()
            # npm can otherwise fall back to a different SDK in the parent.
            installed = moved / "node_modules"
            installed.rename(base / "node_modules")
            try:
                for action in ("test", "inspect"):
                    invoke(base, action, moved, status=1, diagnostic=b"npm install --prefix .")
            finally:
                (base / "node_modules").rename(installed)
        if language == "python" and template == default:
            extra = moved / "test_extra.py"
            extra.write_text('raise AssertionError("additional-test-failed")', encoding="utf-8")
            invoke(base, "test", moved, status=1, diagnostic=b"additional-test-failed")
            extra.unlink()
        plain = invoke(base, "inspect", moved)
        assert plain == frame, (language, template, len(plain), len(frame), plain[-40:], frame[-40:])
        assert frame.endswith(b"\n")
        if language in ("js", "ts"):
            assert not (base / "package-lock.json").exists()
            assert not (base / "node_modules").exists()
            assert (moved / "node_modules/tidal-kit/package.json").is_file()
        if language == "python":
            assert invoke(base, "run", moved, "--", "--snapshot").rstrip(b"\n") == frame.rstrip(b"\n")
        check_inputs(moved, language, template)
        if sizes:
            check_sizes(moved, prefix)
        expected = base / "expected.txt"
        expected.write_bytes(frame)
        invoke(base, "inspect", "moved", "--check", "expected.txt")
        expected.write_text("different\n", encoding="utf-8")
        invoke(base, "inspect", moved, "--check", expected, status=1)
        result = json.loads(invoke(moved, "bench", "--rounds", "2"))
        assert result["sha256"] == info["sha256"] and result["rounds"] == 2
        assert 0 < result["median"] <= result["p95"]
        print(f"PASS {language}/{template} {info['entry']} {len(frame)} bytes", flush=True)


def main():
    catalog = json.loads(invoke(ROOT, "list", "--json"))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("languages", nargs="*", help=", ".join(catalog))
    parser.add_argument("--prefix", type=Path, help="native build prefix")
    parser.add_argument("--sizes", action="store_true", help="measure three layouts using the native library")
    parser.add_argument("--all", action="store_true", help="check every template in each language")
    args = parser.parse_args()
    prefix = args.prefix.resolve(strict=True) if args.prefix else None
    if set(args.languages) - set(catalog):
        parser.error("choose from " + ", ".join(catalog))
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        invoke(root, "inspect", status=1)
        invoke(root, "bench", "--rounds", "0", status=1)
        for width, height in ((0, 5), (4, 0), (257, 1), (1, 129)):
            message = ["inspect", "--size", str(width), str(height)]
            invoke(root, *message, status=1)
        invoke(root, "new", "zig", "test", "--template", "palette", status=1)
        invoke(root, "new", "js", "test", "--prefix", "build", status=1)
        assert not (root / "test").exists()
        for command in ("inspect", "dev", "bench"):
            for flag in ("--preview", "--snapshot", "--snapshot=12"):
                invoke(root, command, "--", flag, status=1, diagnostic=b"Use --size")
            invoke(root, command, "--stdin-file", root, status=1, diagnostic=b"regular file")
            for flag in ("--help", "-h"):
                invoke(root, command, "--", flag, status=1, diagnostic=b"tidal run")
    for language in args.languages or catalog:
        default = catalog[language]["default"]
        templates = catalog[language]["templates"] if args.all else [default]
        for template in templates:
            exercise(language, template, default, prefix, args.sizes)


if __name__ == "__main__":
    main()

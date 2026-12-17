"""Build, detach and run generated apps without a compiler or SDK on PATH."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]


def tidal(cwd, *args, reject=False):
    result = subprocess.run([sys.executable, "-I", ROOT / "tidal", *args], cwd=cwd, capture_output=True)
    if bool(result.returncode) != reject or b"Traceback" in result.stderr:
        raise AssertionError((args, result.returncode, result.stdout[-300:], result.stderr[-1000:]))
    return result.stderr if reject else result.stdout


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check(app, language, expected, work):
    metadata = json.loads((app / "tidal-app.json").read_bytes())
    files = {p.relative_to(app).as_posix(): digest(p) for p in app.rglob("*")
             if p.is_file() and p.name != "tidal-app.json"}
    assert files == metadata["files"]
    assert metadata["language"] == language
    assert files["assets/例 文.txt"] == hashlib.sha256(b"example").hexdigest()
    assert not any(name.endswith((".env", ".log", ".pyc", ".test.js")) for name in files)
    assert all(any(name.endswith(n) for name in files) for n in ("LICENSE", "NOTICE", "LICENSE-Inter.txt"))
    if language == "ts":
        assert "main.mjs" in files and "main.mts" not in files
        assert metadata["runtime"] == "Node.js 20+"
    argv = metadata["command"]
    if language in ("js", "ts"):
        argv = [shutil.which("node"), app / argv[1], "--preview"]
    elif language == "python":
        argv = [sys.executable, "-E", "-s", "-B", app / argv[1], "--snapshot"]
    else:
        argv = [app / argv[0], "--snapshot"]
    env = {k: v for k, v in os.environ.items() if not k.startswith(("NODE_", "PYTHON", "TIDAL_", "DYLD_", "LD_"))}
    env["PATH"] = str(work / "empty")
    frame = subprocess.check_output([*argv, "55", "9"], env=env, cwd=work, timeout=30)
    assert frame.replace(b"\r\n", b"\n").rstrip(b"\n") == expected.rstrip(b"\n"), (argv, frame, expected)


def exercise(language, template, prefix, portable):
    with TemporaryDirectory(prefix="tidal app ") as directory:
        base = Path(directory)
        app = base / "sample"
        options = ["--prefix", prefix] if prefix and language in ("go", "rust", "c", "python") else []
        if portable and language in ("rust", "go"):
            options = ["--portable"]
        tidal(base, "new", language, "--template", template, app, *options)
        expected = tidal(base, "inspect", app, "--size", "55", "9")
        (app / ".env").write_text("private")
        (app / "debug.log").write_text("private")
        if language == "js" and template == "dashboard":
            (app / "review.js").write_text("private")
            with (app / "main.js").open("a") as script:
                script.write("// See ./review.js for notes.\n")
            expected = tidal(base, "inspect", app, "--size", "55", "9")
        (app / "assets").mkdir()
        (app / "assets/例 文.txt").write_bytes(b"example")
        options = ["--include", "assets/例 文.txt", "--name", "海 view", "--json"]
        built = json.loads(tidal(app, "build", *options))
        product = json.loads(tidal(base, "package", app, *options))
        archive = Path(product["path"])
        if language == "js" and template == "dashboard":
            assert not (Path(built["path"]) / "review.js").exists()
            assert not (Path(built["path"]) / "node_modules/tidal-kit/cli.js").exists()
        checksum = digest(archive)
        assert checksum == product["sha256"]
        assert b"consistency only" in tidal(base, "verify", archive)
        assert b"digest pinned" in tidal(base, "verify", archive, "--sha256", checksum)
        tidal(base, "verify", archive, "--sha256", "0" * 64, reject=True)
        assert archive.with_name(archive.name + ".sha256").read_bytes() == f"{checksum}  {archive.name}\n".encode()
        assert b"already exists" in tidal(base, "package", app, *options, reject=True)
        assert archive.is_file() and digest(archive) == checksum
        if language in ("js", "ts", "python"):
            repeat = json.loads(tidal(app, "package", *options, "--out", base / "repeat"))
            assert repeat["sha256"] == checksum
        unpacked = base / "extracted"
        built_path = Path(built["path"])
        with ZipFile(archive) as z:
            assert z.testzip() is None
            assert all(p.startswith(built_path.name + "/") and ".." not in Path(p).parts for p in z.namelist())
            z.extractall(unpacked)
            for info in z.infolist():
                if info.external_attr >> 16 & 0o111:
                    (unpacked / info.filename).chmod(0o755)
        moved = base / "relocated"
        built_path.rename(moved)
        # Keep only the moved products. The old workspace must not satisfy an import.
        shutil.rmtree(app)
        check(moved, language, expected, base)
        check(unpacked / built_path.name, language, expected, base)
        print(f"PASS {language}/{template}   {archive.name}   {len(expected)} preview bytes", flush=True)


def exclusions():
    with TemporaryDirectory(prefix="tidal safety ") as temp:
        base = Path(temp)
        app = base / "viewer"
        tidal(base, "new", "js", app)
        private = base / "secret.txt"
        private.write_text("private")
        for name in ("../secret.txt", str(private), ".env", "node_modules", "main.js"):
            tidal(app, "package", "--include", name, reject=True)
        for name in ("..", "NUL", "con.txt", "a/b", "a\\b", "-attack", "x\nxyz"):
            tidal(app, "build", "--name", name, reject=True)
        for directory in ("Main.js", "tidal-app.json"):
            if not (app / directory).exists():
                (app / directory).mkdir()
                (app / directory / "extra.txt").write_text("additional data")
                tidal(app, "package", "--include", directory + "/extra.txt", reject=True)
        if os.name != "nt":
            (app / "alias").symlink_to(private)
            (app / "parent").symlink_to(base, target_is_directory=True)
            for name in ("alias", "parent/secret.txt"):
                assert b"symbolic link" in tidal(app, "package", "--include", name, reject=True)
        assert not list((app / "dist").glob("*"))
        package = app / "package.json"
        manifest = json.loads(package.read_bytes())
        package.write_text("null")
        assert b"JSON object" in tidal(app, "package", reject=True)
        manifest["dependencies"]["other-package"] = "*"
        package.write_text(json.dumps(manifest))
        assert b"extra npm dependencies" in tidal(app, "package", reject=True)
        assert private.read_text() == "private"
        print("PASS file selection, containment and collisions", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("languages", nargs="*")
    parser.add_argument("--all", action="store_true", help="test every template")
    parser.add_argument("--prefix", type=Path)
    parser.add_argument("--portable", action="store_true", help="bundle all Rust and Go targets")
    args = parser.parse_args()
    catalog = json.loads(tidal(ROOT, "list", "--json"))
    if not args.languages or "js" in args.languages:
        exclusions()
    for language in args.languages or catalog:
        group = catalog[language]
        for template in group["templates"] if args.all else [group["default"]]:
            exercise(language, template, args.prefix.absolute() if args.prefix else None, args.portable)


if __name__ == "__main__":
    main()

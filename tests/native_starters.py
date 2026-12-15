"""Relocate and test standalone C, Python, Rust and Go apps offline on Linux x64."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[1]
PREFIX = ROOT / "dist/linux-x64"
USE_PREFIX = False
ARCHIVE = Path("lib/libtidal_static.a")
COUNTER_FRAME = ("カウント   0" + " " * 21 + "\nEnter / click  +1       Esc  quit\n").encode()


class NativeStarters(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory(prefix="tidal 日本語 ")
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name).resolve()
        self.env = dict(os.environ, CGO_ENABLED="1", GOENV="off", GOWORK="off",
                        GOFLAGS="-buildvcs=false", GOTOOLCHAIN="local", GOPROXY="off",
                        GOSUMDB="off", CARGO_HOME=str(self.work / "cargo"))
        sdk_lib = self.env.pop("TIDAL_LIB_DIR", None)
        if sdk_lib and "LD_LIBRARY_PATH" in self.env:
            paths = self.env["LD_LIBRARY_PATH"].split(os.pathsep)
            self.env["LD_LIBRARY_PATH"] = os.pathsep.join(p for p in paths if p != sdk_lib)
        for key in ("LIBRARY_PATH", "CPATH", "C_INCLUDE_PATH",
                    "CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "RUSTFLAGS",
                    "CARGO_ENCODED_RUSTFLAGS", "CARGO_TARGET_DIR"):
            self.env.pop(key, None)

    def test_creation_message_with_legacy_pipe_encoding(self):
        # On Windows a child writing to a pipe can inherit a legacy code page.
        for mode in ([], ["--library"]):
            dest = self.work / ("東京 library" if mode else "東京 app")
            result = subprocess.run(
                [sys.executable, ROOT / "tools/new.py", "python", dest, "--prefix", PREFIX, *mode],
                cwd=self.work, env=dict(self.env, PYTHONIOENCODING="cp1252"),
                capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(str(dest), result.stdout.decode("utf-8"))
            self.assertTrue((dest / "README.md").is_file())

    def generate(self, language, dest, *args, reject=False):
        # Default runs exercise SDK discovery. A source-only run selects
        # one build, except for tests that deliberately pass another path.
        if USE_PREFIX and "--prefix" not in args:
            args = (*args, "--prefix", PREFIX)
        result = subprocess.run([sys.executable, "-I", ROOT / "tools/new.py", language,
                                 dest, *args], cwd=self.work, env=self.env,
                                capture_output=True, timeout=30)
        if reject:
            self.assertGreater(result.returncode, 0, result)
        else:
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_refusals(self):
        existing = self.work / "existing"
        existing.mkdir()
        marker = existing / "main.go"
        marker.write_bytes(b"keep")
        self.generate("go", existing, reject=True)
        self.assertEqual(list(existing.iterdir()), [marker])
        self.assertEqual(marker.read_bytes(), b"keep")

        prefix = self.work / "incomplete"
        (prefix / "lib").mkdir(parents=True)
        shutil.copytree(PREFIX / "include", prefix / "include")
        dest = self.work / "new project"
        for args in (("--template", "unknown"), ("--prefix", prefix)):
            self.generate("rust", dest, *args, reject=True)
            self.assertFalse(dest.exists())
        self.generate("go", dest / "child", reject=True)
        self.assertFalse(dest.exists())
        for language, template in (("c", "snippets"), ("python", "queue"), ("rust", "queue")):
            self.generate(language, dest, "--template", template, reject=True)
            self.assertFalse(dest.exists())
        for language in ("c", "python"):
            self.generate(language, existing, reject=True)
            self.generate(language, dest, "--prefix", prefix, reject=True)
            self.assertFalse(dest.exists())
            self.assertEqual(list(existing.iterdir()), [marker])

    def standalone(self, lang, name, *args):
        fresh = self.work / "新規"
        self.generate(lang, fresh, *args)
        app = fresh.rename(self.work / f"移動 {lang} {name}")
        self.assertFalse(any(p.is_symlink() for p in app.rglob("*")))
        for guide in app.rglob("README.md"):
            for link in re.findall(r"\]\(([^)]+)\)", guide.read_text(encoding="utf-8")):
                target = (guide.parent / link).resolve()
                self.assertTrue(target.is_relative_to(app) and target.is_file(), (guide, link))
        dep = (app / "tidal" if lang == "python" else (app if "--library" in args else app / "sdk"))
        if lang == "python":
            self.assertEqual((dep / "py.typed").read_bytes(), b"")
        for notice in ("LICENSE", "NOTICE", "src/fonts/LICENSE-Inter.txt"):
            self.assertEqual((dep / Path(notice).name).read_bytes(), (ROOT / notice).read_bytes())
        return app

    def invoke(self, app, *cmd):
        env = self.env.copy()
        for key in ("LD_LIBRARY_PATH", "PYTHONPATH", "PYTHONHOME"):
            env.pop(key, None)
        return subprocess.check_output(cmd, cwd=app, env=env, stdin=subprocess.DEVNULL, timeout=30)

    def check_options(self, exe):
        for flag in ("--help", "-h"):
            help_text = self.launch(exe, flag)
            self.assertEqual(help_text.returncode, 0)
            self.assertIn(b"--snapshot", help_text.stdout)
            self.assertEqual(help_text.stderr, b"")
        for args in (("--typo",), ("--snapshot", "extra"), ("-h", "--snapshot")):
            invalid = self.launch(exe, *args)
            self.assertNotEqual(invalid.returncode, 0)
            self.assertEqual(invalid.stdout, b"")
            self.assertIn(b"usage:", invalid.stderr)

    def launch(self, exe, *args):
        env = self.env.copy()
        env.pop("LD_LIBRARY_PATH", None)
        return subprocess.run([exe, *args], cwd=self.work, env=env, stdin=subprocess.DEVNULL,
                              capture_output=True, timeout=15)

    def apply_first_change(self, app, old, new, *files):
        """Follow only the first-edit links, leaving vendored dependencies alone."""
        guide = (app / "README.md").read_text(encoding="utf-8")
        edit = guide.split("## Make a first change\n", 1)[1].split("\n\n", 1)[0]
        for text in (old, new, "--snapshot"):
            self.assertIn(f"`{text}`", edit)
        self.assertEqual(re.findall(r"\]\(([^)]+)\)", edit), list(files))
        for name in files:
            path = app / name
            # Match the C label Count without renaming the Counter type.
            source = path.read_text(encoding="utf-8")
            edited, count = re.subn(r"\b" + re.escape(old) + r"\b", new, source)
            self.assertGreater(count, 0, (name, old))
            path.write_text(edited, encoding="utf-8")

    def check_binding_change(self, app, language, template):
        old, new = {
            "counter": ("カウント", "Attempts"),
            "projects": ("Build pipeline", "Build website"),
            "jobs": ("Build API", "Build CLI"),
            "compose": ("Release notes", "Field notes"),
        }[template]
        if language == "rust":
            files = ["src/main.rs"]
            test = ["cargo", "test", "--offline"]
            preview = ["cargo", "run", "--offline", "--", "--snapshot"]
        else:
            files = ["main.go"]
            if template != "projects":
                files.append("main_test.go")
            test = ["go", "test", "./..."]
            preview = ["go", "run", ".", "--snapshot"]
        self.apply_first_change(app, old, new, *files)
        subprocess.run(test, cwd=app, env=self.env, check=True, timeout=180)
        frame = subprocess.check_output(preview, cwd=app, env=self.env, stdin=subprocess.DEVNULL, timeout=180)
        self.assertIn(new.encode(), frame)
        self.assertNotIn(old.encode(), frame)

    def test_c_starters(self):
        for template in ("counter", "queue"):
            with self.subTest(template=template):
                args = [] if template == "counter" else ["--template", template]
                app = self.standalone("c", template, *args)
                self.assertEqual((app / "sdk" / ARCHIVE).read_bytes(), (PREFIX / ARCHIVE).read_bytes())
                self.assertEqual((app / "sdk/include/tidal_app.h").read_bytes(),
                                 (ROOT / "include/tidal_app.h").read_bytes())
                test = "test_" + template
                self.assertIn(test + ".c", (app / "README.md").read_text(encoding="utf-8"))
                self.invoke(app, "cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2", "-DNDEBUG",
                            "-Isdk/include", test + ".c", "sdk/lib/libtidal_static.a", "-o", test)
                self.assertEqual(self.invoke(app, app / test), b"")
                self.invoke(app, "cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Isdk/include",
                            f"{template}.c", "sdk/lib/libtidal_static.a", "-o", template)
                binary = (app / template).rename(self.work / template)
                frame = self.invoke(self.work, binary, "--snapshot")
                self.assertNotIn(b"\x1b", frame)
                self.check_options(binary)
                if template == "counter":
                    self.assertEqual([line.rstrip() for line in frame.splitlines()],
                                     [b"Count   0", b"Enter / click  +1       Esc  quit"])
                else:
                    self.assertIn(b"Night bus maps", frame)
                    self.assertIn(b"PRINT ROOM", self.invoke(self.work, binary, "--snapshot", "32", "12"))

                old, new = ("Count", "Score") if template == "counter" else ("Night bus maps", "Night rail map")
                self.apply_first_change(app, old, new, template + ".c", test + ".c")
                for name in (test, template):
                    self.invoke(app, "cc", "-std=c11", "-Isdk/include", name + ".c",
                                "sdk/lib/libtidal_static.a", "-o", name)
                self.assertEqual(self.invoke(app, app / test), b"")
                self.assertIn(new.encode(), self.invoke(app, app / template, "--snapshot"))

    def test_python_starters_without_installed_packages(self):
        for template in ("counter", "snippets"):
            with self.subTest(template=template):
                args = [] if template == "counter" else ["--template", template]
                app = self.standalone("python", template, *args)
                self.invoke(app, sys.executable, "-S", "-m", "unittest", f"test_{template}")
                frame = self.invoke(app, sys.executable, "-S", f"{template}.py", "--snapshot")
                self.assertNotIn(b"\x1b", frame)
                if template == "counter":
                    self.assertEqual(frame, COUNTER_FRAME)
                else:
                    self.assertIn(b"Project update", frame)
                self.assertEqual(self.invoke(app, sys.executable, "-S", f"{template}.py"), frame)

                if template == "counter":
                    new = "Attempts"
                    self.apply_first_change(app, "カウント", new, "counter.py", "test_counter.py")
                else:
                    new = "Daily update"
                    self.apply_first_change(app, "Project update", new, "snippets.py")
                self.invoke(app, sys.executable, "-S", "-m", "unittest", f"test_{template}")
                self.assertIn(new.encode(), self.invoke(app, sys.executable, "-S", f"{template}.py", "--snapshot"))

    def test_c_and_python_dependencies(self):
        c = self.standalone("c", "library", "--library")
        py = self.standalone("python", "library", "--library")
        for folder, name in ((c / "lib", "libtidal_static.a"), (c / "lib", "libtidal_pixels_static.a"),
                             (py / "tidal", "libtidal.so"), (py / "tidal", "libtidal_pixels.so")):
            self.assertEqual((folder / name).read_bytes(), (PREFIX / "lib" / name).read_bytes())
        self.invoke(c, "cc", "-std=c11", "-Iinclude", ROOT / "examples/counter.c", ARCHIVE, "-o", "copy")
        self.assertIn(b"Count", self.invoke(c, "./copy", "--snapshot"))
        code = ("from tidal import Tidal, PixelSurface\n"
                "with Tidal(4, 2) as grid, PixelSurface(4, 4) as pixels:\n"
                "    pixels.clear(0x123456)\n"
                "    assert pixels.rgb() == bytes.fromhex('123456') * 16\n")
        self.invoke(py, sys.executable, "-S", "-c", code)

    def build(self, language, template):
        dest = self.work / f"新規 {template}"
        args = [] if template == "counter" else ["--template", template]
        if template == "compose":
            args.extend(["--target", "linux-x64", "--prefix", PREFIX])
        self.generate(language, dest, *args)
        app = dest.rename(self.work / f"移動 {template}")
        local = app / "sdk/bindings" / language
        archive = local / ARCHIVE.name
        pixels = local / "libtidal_pixels_static.a"
        self.assertEqual(set(app.rglob("libtidal*")), {archive, pixels})
        self.assertEqual(pixels.read_bytes(), (PREFIX / "lib" / pixels.name).read_bytes())
        self.assertEqual((local / "LICENSE-Inter.txt").read_bytes(), (ROOT / "src/fonts/LICENSE-Inter.txt").read_bytes())
        self.assertEqual(archive.read_bytes(), (PREFIX / ARCHIVE).read_bytes())
        self.assertEqual((local / "tidal.h").read_bytes(), (ROOT / "include/tidal.h").read_bytes())
        for name in ("LICENSE", "NOTICE"):
            self.assertEqual((app / "sdk" / name).read_bytes(), (ROOT / name).read_bytes())
            self.assertEqual((local / name).read_bytes(), (ROOT / name).read_bytes())
        skill = Path("skills/tidal-kit/SKILL.md")
        self.assertEqual((app / skill).read_bytes(), (ROOT / skill).read_bytes())
        self.assertFalse(any(p.is_symlink() for p in app.rglob("*")))
        readme = (app / "README.md").read_text(encoding="utf-8")
        self.assertIn(f"](sdk/bindings/{language}/README.md)", readme)
        self.assertEqual("TIDAL_LIB_DIR" in readme, language == "rust")
        for guide in app.rglob("README.md"):
            for link in re.findall(r"\]\(([^)]+)\)", guide.read_text(encoding="utf-8")):
                target = (guide.parent / link).resolve()
                # The binding must also make sense outside its parent app.
                self.assertTrue(target.is_relative_to(guide.parent) and target.is_file(), (guide, link))

        for command in ("test", "build"):
            if language == "rust":
                cmd = ["cargo", command, "--offline"]
                binary = app / "target/debug/tidal-app"
            else:
                cmd = ["go", command, "./..."]
                binary = app / "tidalapp"
            subprocess.run(cmd, cwd=app, env=self.env, check=True, timeout=180)

        if language == "go":
            # Vendoring copies the Go module, never its parent SDK.
            subprocess.run(["go", "mod", "vendor"], cwd=app, env=self.env, check=True, timeout=60)
            module = (local / "go.mod").read_text(encoding="utf-8").split()[1]
            vendor = app / "vendor" / module
            # The app can still compile when an optional widget is absent.
            # Compare the full package with both copies, independent of the
            # generator's own list of files.
            sources = {p.name for p in (ROOT / "bindings/go").glob("*.go")
                       if not p.name.endswith("_test.go")}
            for installed in (local, vendor):
                self.assertEqual({p.name for p in installed.glob("*.go")}, sources)
            for name in ("tidal.h", ARCHIVE.name, "link.go", "LICENSE", "NOTICE", ".gitignore",
                         "LICENSE-Inter.txt", "tidal_pixels.h", pixels.name, "README.md"):
                self.assertEqual((vendor / name).read_bytes(), (local / name).read_bytes())
            shutil.rmtree(app / "sdk")
            binary.unlink()
            for command in ("test", "build"):
                subprocess.run(["go", command, "-mod=vendor", "./..."], cwd=app, env=self.env,
                               check=True, timeout=180)

        exe = binary.rename(self.work / f"{language}-{template}")
        self.check_binding_change(app, language, template)
        shutil.rmtree(app)
        run = self.launch(exe, "--snapshot")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(run.stderr, b"")
        if template in ("counter", "projects"):
            self.check_options(exe)
        if template == "counter":
            self.assertEqual(run.stdout, COUNTER_FRAME)
            # Redirected I/O must reach the app's TTY check, even without the SDK.
            interactive = self.launch(exe)
            self.assertEqual(interactive.returncode, 1, interactive)
            self.assertIn(b"terminal", interactive.stderr.lower())
            self.assertEqual(interactive.stdout, b"")
        else:
            heading = b"Job queue   1 / 100000" if template == "jobs" else template.title().encode()
            self.assertIn(heading, run.stdout)
            self.assertIn("日本語".encode(), run.stdout)
        return run.stdout

    def checkout(self, repo, *unrelated):
        inputs = [path.relative_to(repo) for path in repo.rglob("*") if path.is_file()]
        for path in unrelated:
            (repo / path).write_bytes(b"ignored")
        self.invoke(repo, "git", "init", "-q")
        (repo / ".gitignore").write_text("lib/\ninclude/\nsdk/\n**/sdk/**\nexamples/\n**/vendor/**\n"
                                         "*.a\n*.lib\n*.so\n*.h\n*.txt\n*.py\n", encoding="ascii")
        self.invoke(repo, "git", "add", ".")
        checkout = self.work / "clean checkout"
        self.invoke(repo, "git", "checkout-index", "--all", f"--prefix={checkout}/")
        for path in inputs:
            self.assertEqual((checkout / path).read_bytes(), (repo / path).read_bytes(), path)
        for path in unrelated:
            self.assertFalse((checkout / path).exists(), path)
        return checkout

    @unittest.skipUnless(shutil.which("git"), "needs git")
    def test_c_checkout_keeps_the_bundled_archives(self):
        repo = self.work / "new repo"
        repo.mkdir()
        self.generate("c", repo / "app", "--prefix", PREFIX)
        self.generate("c", repo / "dependency", "--library", "--prefix", PREFIX)
        checkout = self.checkout(repo, "app/sdk/lib/unrelated.a", "dependency/include/unrelated.h")
        self.invoke(checkout / "app", "cc", "-std=c11", "-Isdk/include", "counter.c",
                    "sdk/lib/libtidal_static.a", "-o", "counter")
        self.assertIn(b"Count", self.invoke(checkout / "app", "./counter", "--snapshot"))
        self.invoke(checkout / "app", "cc", "-std=c11", "-Isdk/include", "test_counter.c",
                    "sdk/lib/libtidal_static.a", "-o", "test_counter")
        self.invoke(checkout / "app", "./test_counter")

    @unittest.skipUnless(shutil.which("git"), "needs git")
    def test_python_checkout_keeps_a_copied_package(self):
        repo = self.work / "new repo"
        repo.mkdir()
        self.generate("python", repo / "app", "--prefix", PREFIX)
        self.generate("python", self.work / "dependency", "--library", "--prefix", PREFIX)
        shutil.copytree(self.work / "dependency/tidal", repo / "client/tidal")
        checkout = self.checkout(repo, "app/other.py", "client/tidal/unrelated.so")
        self.invoke(checkout / "app", sys.executable, "-S", "-m", "unittest", "test_counter")
        self.invoke(checkout / "client", sys.executable, "-S", "-c",
                    "from tidal import Tidal, PixelSurface; Tidal(4, 2).close(); PixelSurface(4, 4).close()")

    @unittest.skipUnless(shutil.which("git"), "needs git")
    def test_static_archive_is_a_source_input(self):
        repo = self.work / "new repo"
        repo.mkdir()
        for lang in ("rust", "go"):
            self.generate(lang, repo / lang, "--prefix", PREFIX)
        self.invoke(repo / "go", "go", "mod", "vendor")
        checkout = self.checkout(repo, "rust/sdk/bindings/rust/other.a", "go/sdk/bindings/go/other.h",
                                 "go/vendor/unrelated.txt")
        self.assertEqual(len(list((checkout / "go/vendor").rglob("*.a"))), 2)
        self.invoke(checkout / "go", "go", "list", "-mod=vendor", "./...")
        # A parent that ignores the directory itself can still omit vendor/.
        (repo / ".gitignore").write_text("vendor/\n", encoding="ascii")
        self.invoke(repo, "git", "check-ignore", "--no-index", "go/vendor/modules.txt")

    def test_jobs_in_parent_workspaces(self):
        parent = self.work / "parent workspace"
        parent.mkdir()
        manifests = {"Cargo.toml": b"[workspace]\nmembers = []\n", "go.work": b"go 1.20\n"}
        for name, data in manifests.items():
            (parent / name).write_bytes(data)
        for lang in ("rust", "go"):
            # Generate outside the workspace, then follow the README after moving.
            fresh = self.work / lang
            self.generate(lang, fresh, "--template", "jobs", "--prefix", PREFIX)
            app = fresh.rename(parent / lang)
            env = self.env.copy()
            env.pop("GOWORK")
            readme = (app / "README.md").read_text(encoding="utf-8")
            commands = readme.split("```sh\n", 1)[1].split("```", 1)[0]
            preview = subprocess.check_output(["sh", "-ec", commands], cwd=app, env=env, timeout=180)
            self.assertIn(b"Job queue", preview)
            (app / "jobs.tsv").write_bytes(b"ci-7\tCheck docs\trunning\n")
            command = re.search(r"`([^`]+ --tsv < jobs.tsv)`", readme).group(1)
            custom = subprocess.check_output(["sh", "-ec", command], cwd=app, env=env, timeout=60)
            self.assertIn(b"Check docs", custom)
        for name, data in manifests.items():
            self.assertEqual((parent / name).read_bytes(), data)
        self.assertEqual({p.name for p in parent.iterdir()}, {*manifests, "rust", "go"})

    def test_rust_parent_matches_nested_starter(self):
        # A parent glob can pick up the app even with its own [workspace].
        # Exercise both options in the starter guide from each directory.
        parent = self.work / "monorepo"
        app = parent / "tools/queue"
        app.parent.mkdir(parents=True)
        self.generate("rust", app, "--template", "jobs")
        root = parent / "Cargo.toml"
        project = app / "Cargo.toml"
        members = '[workspace]\nresolver = "2"\nmembers = ["tools/*"]\n'
        root.write_text(members + 'exclude = ["tools/queue"]\n', encoding="utf-8")

        def workspace(path):
            meta = subprocess.check_output(
                ["cargo", "metadata", "--offline", "--no-deps", "--format-version", "1"],
                cwd=path, env=self.env, timeout=30)
            return Path(json.loads(meta)["workspace_root"])

        self.assertEqual(workspace(parent), parent)
        self.assertEqual(workspace(app), app)
        project.write_text(project.read_text(encoding="utf-8").replace("[workspace]\n", ""), encoding="utf-8")
        root.write_text(members, encoding="utf-8")
        self.assertEqual(workspace(parent), parent)
        self.assertEqual(workspace(app), parent)

    def test_offline_apps(self):
        for template in ("counter", "projects", "compose", "jobs"):
            with self.subTest(template=template):
                self.assertEqual(self.build("rust", template), self.build("go", template))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False, allow_abbrev=False)
    parser.add_argument("--prefix", type=Path)
    options, remaining = parser.parse_known_args()
    if options.prefix is not None:
        PREFIX = options.prefix.resolve()
        USE_PREFIX = True
    unittest.main(argv=[sys.argv[0], *remaining])

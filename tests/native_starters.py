"""Relocate and test standalone C, Python, Rust and Go apps offline on Linux x64."""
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

    def generate(self, language, dest, *args, reject=False):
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

    def test_c_starters(self):
        for template in ("counter", "queue"):
            with self.subTest(template=template):
                args = [] if template == "counter" else ["--template", template]
                app = self.standalone("c", template, *args)
                self.assertEqual((app / "sdk" / ARCHIVE).read_bytes(), (PREFIX / ARCHIVE).read_bytes())
                self.assertEqual((app / "sdk/include/tidal_app.h").read_bytes(),
                                 (ROOT / "include/tidal_app.h").read_bytes())
                self.invoke(app, "cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Isdk/include",
                            f"{template}.c", "sdk/lib/libtidal_static.a", "-o", template)
                binary = (app / template).rename(self.work / template)
                frame = self.invoke(self.work, binary, "--snapshot")
                self.assertNotIn(b"\x1b", frame)
                if template == "counter":
                    self.check_options(binary)
                    self.assertEqual([line.rstrip() for line in frame.splitlines()],
                                     [b"Count   0", b"Enter / click  +1       Esc  quit"])
                else:
                    self.assertIn(b"Night bus maps", frame)
                    self.assertIn(b"PRINT ROOM", self.invoke(self.work, binary, "--snapshot", "32", "12"))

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
        for guide in app.rglob("README.md"):
            for link in re.findall(r"\]\(([^)]+)\)", guide.read_text(encoding="utf-8")):
                target = (guide.parent / link).resolve()
                self.assertTrue(target.is_relative_to(app) and target.is_file(), (guide, link))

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
            for name in ("tidal.h", ARCHIVE.name, "link.go", "LICENSE", "NOTICE", ".gitignore",
                         "LICENSE-Inter.txt", "tidal_pixels.h", pixels.name):
                self.assertEqual((vendor / name).read_bytes(), (local / name).read_bytes())
            shutil.rmtree(app / "sdk")
            binary.unlink()
            for command in ("test", "build"):
                subprocess.run(["go", command, "-mod=vendor", "./..."], cwd=app, env=self.env,
                               check=True, timeout=180)

        exe = binary.rename(self.work / f"{language}-{template}")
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

    @unittest.skipUnless(shutil.which("git"), "needs git")
    def test_c_checkout_keeps_the_bundled_archives(self):
        repo = self.work / "new repo"
        repo.mkdir()
        self.invoke(repo, "git", "init", "-q")
        (repo / ".gitignore").write_text("lib/\nsdk/\n*.a\n", encoding="ascii")
        self.generate("c", repo / "app", "--prefix", PREFIX)
        self.generate("c", repo / "dependency", "--library", "--prefix", PREFIX)
        (repo / "app/sdk/lib/unrelated.a").write_bytes(b"ignored")
        self.invoke(repo, "git", "add", ".")
        checkout = self.work / "clean checkout"
        self.invoke(repo, "git", "checkout-index", "--all", f"--prefix={checkout}/")
        for base in ("app/sdk", "dependency"):
            for name in ("libtidal_static.a", "libtidal_pixels_static.a"):
                self.assertEqual((checkout / base / "lib" / name).read_bytes(), (PREFIX / "lib" / name).read_bytes())
        self.assertFalse((checkout / "app/sdk/lib/unrelated.a").exists())
        self.invoke(checkout / "app", "cc", "-std=c11", "-Isdk/include", "counter.c",
                    "sdk/lib/libtidal_static.a", "-o", "counter")
        self.assertIn(b"Count", self.invoke(checkout / "app", "./counter", "--snapshot"))

    @unittest.skipUnless(shutil.which("git"), "needs git")
    def test_static_archive_is_a_source_input(self):
        # A nested .gitignore cannot restore archives if Git skips sdk/ itself.
        subprocess.run(["git", "init", "-q"], cwd=self.work, check=True, env=self.env)
        (self.work / ".gitignore").write_text("dist/\nsdk/\n*.a\n", encoding="ascii")
        for lang in ("rust", "go"):
            self.generate(lang, self.work / lang, "--prefix", PREFIX)
            app = self.work / lang
            archives = sorted((app / "sdk/bindings" / lang).glob("*.a"))
            self.assertEqual(len(archives), 2)
            unrelated = archives[0].with_name("other.a")
            unrelated.write_bytes(b"ignored")
            self.invoke(self.work, "git", "check-ignore", "--", unrelated.relative_to(self.work))
            unrelated.unlink()
            if lang == "go":
                subprocess.run(["go", "mod", "vendor"], cwd=app, env=self.env, check=True, timeout=60)
                vendor = list((app / "vendor").rglob("*.a"))
                self.assertEqual(len(vendor), 2)
                archives.extend(vendor)
            for archive in archives:
                self.assertTrue(archive.is_file(), archive)
                status = subprocess.run(["git", "check-ignore", "--", archive.relative_to(self.work)],
                                        cwd=self.work, env=self.env, capture_output=True)
                self.assertEqual(status.returncode, 1, status)

    def test_offline_apps(self):
        for template in ("counter", "projects", "compose", "jobs"):
            with self.subTest(template=template):
                self.assertEqual(self.build("rust", template), self.build("go", template))


if __name__ == "__main__":
    unittest.main()

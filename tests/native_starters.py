"""Generate, relocate, and build standalone Rust and Go apps offline on Linux x64."""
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
        env = self.env.copy()
        env.pop("LD_LIBRARY_PATH", None)
        args = [] if template == "counter" else ["--snapshot"]
        run = subprocess.run([exe, *args], cwd=self.work, env=env, stdin=subprocess.DEVNULL,
                             capture_output=True, timeout=15)
        if template == "counter":
            # Redirected I/O must reach the app's TTY check, even without the SDK.
            self.assertEqual(run.returncode, 1, run)
            self.assertIn(b"terminal", run.stderr.lower())
            self.assertEqual(run.stdout, b"")
        else:
            self.assertEqual(run.returncode, 0, run.stderr)
            heading = b"Job queue   1 / 100000" if template == "jobs" else template.title().encode()
            self.assertIn(heading, run.stdout)
            self.assertIn("日本語".encode(), run.stdout)
        return run.stdout

    @unittest.skipUnless(shutil.which("git"), "needs git")
    def test_static_archive_is_a_source_input(self):
        # Generating under a project that ignores dist/ and *.a should
        # still leave the selected native archive visible to version control.
        subprocess.run(["git", "init", "-q"], cwd=self.work, check=True, env=self.env)
        (self.work / ".gitignore").write_text("dist/\n*.a\n", encoding="ascii")
        for lang in ("rust", "go"):
            self.generate(lang, self.work / lang)
            app = self.work / lang
            archives = sorted((app / "sdk/bindings" / lang).glob("*.a"))
            self.assertEqual(len(archives), 2)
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

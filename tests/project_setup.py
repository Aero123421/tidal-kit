"""Exercise tidal new without requiring a compiler, npm or native libraries."""
import argparse
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import doctor
import project_setup


class Terminal(io.StringIO):
    def isatty(self):
        return True


class Setup(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="tidal setup ")
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name) / "東京 sample"
        self.parser = argparse.ArgumentParser(prog="tidal")
        project_setup.add_parser(self.parser.add_subparsers())

    def resolve(self, *args, answers=""):
        self.output = Terminal()
        with patch("sys.stdin", Terminal(answers)), patch("sys.stderr", self.output):
            return project_setup.resolve(self.parser.parse_args(["new", *map(str, args)]))

    def test_scripted(self):
        for lang, templates in doctor.TEMPLATES.items():
            for template in templates:
                for form in [(lang, self.app), (self.app, "--language", lang)]:
                    args = self.resolve(*form, "--template", template)
                    self.assertEqual((args.language, args.directory, args.template), (lang, self.app, template))
                    self.assertEqual(self.output.getvalue(), "")

    def test_portable(self):
        args = self.resolve(self.app, "--portable", answers="go\n\n")
        self.assertEqual(args.language, "go")
        self.assertNotIn("Python", self.output.getvalue())
        with self.assertRaisesRegex(ValueError, "Rust or Go"):
            self.resolve("python", self.app, "--portable")
        with self.assertRaisesRegex(ValueError, "omit --prefix"):
            self.resolve("rust", self.app, "--portable", "--prefix", self.app.parent)

    def test_legacy_option_order(self):
        result = subprocess.run([sys.executable, ROOT / "tidal", "new", "python", "--template",
                                 "snippets", self.app.parent], capture_output=True, text=True)
        self.assertIn("Destination already exists", result.stderr)

    def test_menus(self):
        for number, lang in enumerate(doctor.LANGUAGES, 1):
            args = self.resolve(self.app, answers=f"{number}\n\n")
            self.assertEqual((args.language, args.template), (lang, doctor.DEFAULTS[lang]))
            self.assertNotIn("\x1b", self.output.getvalue())
            for template in doctor.TEMPLATES[lang]:
                self.assertIn(template, self.output.getvalue())

    def test_retry_and_filters(self):
        args = self.resolve(self.app, answers="invalid\n JavaScript \n0\n3\n")
        self.assertEqual((args.language, args.template), ("js", "agent"))
        prefix = self.app.parent
        args = self.resolve(self.app, "--prefix", prefix, "--template", "jobs", answers="go\n")
        self.assertEqual((args.language, args.prefix, args.template), ("go", prefix, "jobs"))
        self.assertNotIn("Zig", self.output.getvalue())
        self.assertNotIn("Choose a template", self.output.getvalue())

    def test_cancel(self):
        for answers in ("", "q\n", "rust\n", "ts\nq\n"):
            with self.assertRaisesRegex(ValueError, "cancelled"):
                self.resolve(self.app, answers=answers)
        self.assertFalse(self.app.exists())

    def test_destination(self):
        with self.assertRaisesRegex(ValueError, "Missing parent"):
            self.resolve(self.app / "child")
        self.assertEqual(self.output.getvalue(), "")
        self.app.mkdir()
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.resolve(self.app)
        self.assertEqual(self.output.getvalue(), "")

    def test_redirected_streams(self):
        for stdin, stderr in [(Terminal("go"), io.StringIO()), (io.StringIO("go"), Terminal())]:
            with patch("sys.stdin", stdin), patch("sys.stderr", stderr):
                with self.assertRaisesRegex(ValueError, "--language"):
                    project_setup.resolve(self.parser.parse_args(["new", str(self.app)]))
            self.assertEqual(stdin.tell(), 0)
            self.assertEqual(stderr.getvalue(), "")

    def invoke(self, *args):
        return subprocess.run([sys.executable, "-I", ROOT / "tidal", "new", *args],
                              cwd=self.app.parent, input=b"python\ncounter\n", capture_output=True, timeout=10)

    def test_cli(self):
        help_text = self.invoke("--help")
        self.assertEqual(help_text.returncode, 0)
        self.assertIn(b"--language", help_text.stdout)
        for options, diagnostic in [
            ([self.app], b"--language"),
            ([self.app, "--language", "unknown"], b"invalid choice"),
            (["js", self.app, "--language", "ts"], b"once"),
            ([self.app, "--prefix", ".", "--template", "dashboard"], b"No matching"),
            ([self.app, "--language", "js", "--prefix", "."], b"--prefix"),
            ([self.app, "--language", "go", "--template", "queue"], b"template"),
        ]:
            result = self.invoke(*options)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, b"")
            self.assertIn(diagnostic, result.stderr)
            self.assertNotIn(b"Traceback", result.stderr)
            self.assertNotIn(b"Choose a language", result.stderr)
            self.assertFalse(self.app.exists())


if __name__ == "__main__":
    unittest.main()

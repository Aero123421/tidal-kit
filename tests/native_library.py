"""Build existing CLI projects with relocated static dependencies, offline."""
import argparse
from hashlib import sha256
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from install_native import GO, MODULE, RUST, TARGET, VERSION, check_notices, environment, run

PACKAGES = None
ARCHIVE = "libtidal_static.a"
PREFIX = ROOT / "dist" / TARGET
if not (PREFIX / "lib" / ARCHIVE).is_file():
    PREFIX = ROOT / "zig-out"


def check_packages(directory):
    # Compare every file, including notices and the platform marker, with
    # what the full SDK would generate before unpacking either host copy.
    from new import library_files
    from verify import STATIC_TARGETS
    for lang in ("rust", "go"):
        for target in STATIC_TARGETS:
            base = f"tidal-kit-{lang}-{VERSION}-{target}"
            package = directory / (base + ".tar.gz")
            digest = sha256(package.read_bytes()).hexdigest()
            if (directory / (package.name + ".sha256")).read_bytes() != f"{digest}  {package.name}\n".encode():
                raise ValueError(f"Checksum differs for {package.name}")
            files = library_files(lang, ROOT / "dist" / target, target)
            expected = {base + "/" + k: v for k, v in files.items()}
            with tarfile.open(package, "r:gz") as archive:
                for member in archive:
                    if not member.isfile() or member.name not in expected or member.mode != 0o644:
                        raise ValueError(f"Unexpected member in {package.name}: {member.name}")
                    with archive.extractfile(member) as stream:
                        if stream.read() != expected.pop(member.name):
                            raise ValueError(f"Contents differ at {member.name}")
            if expected:
                raise ValueError(f"Missing {next(iter(expected))}")
            print(f"PASS {package.name} matches the SDK dependency")


class Library(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory(prefix="tidal CLI 日本語 ")
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name).resolve()
        self.env = environment(self.work)
        self.sdk = self.work / "test SDK"
        for name in ("tools", "bindings/go", "bindings/rust"):
            shutil.copytree(ROOT / name, self.sdk / name,
                            ignore=shutil.ignore_patterns("target", "__pycache__"))
        for name in ("build.zig.zon", "include/tidal.h", "include/tidal_pixels.h", "src/fonts/LICENSE-Inter.txt",
                     "LICENSE", "NOTICE"):
            path = self.sdk / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, path)
        self.prefix = self.sdk / "dist" / TARGET
        for name in ("include/tidal.h", "lib/" + ARCHIVE, "include/tidal_pixels.h", "lib/libtidal_pixels_static.a"):
            path = self.prefix / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(PREFIX / name, path)

    def generate(self, lang, path, *args, reject=False):
        result = subprocess.run([sys.executable, "-I", self.sdk / "tools/new.py", lang,
                                 path, "--library", *args], cwd=self.work, env=self.env,
                                capture_output=True, timeout=30)
        if reject:
            self.assertGreater(result.returncode, 0, result)
            self.assertNotIn(b"Traceback", result.stderr)
        else:
            self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def test_native_checkout_and_cross_target(self):
        # A checkout only has zig-out. Spelling out the host target must
        # select the same archive as omitting --target.
        local = self.prefix.rename(self.sdk / "zig-out")
        dest = self.work / "native"
        self.generate("rust", dest, "--target", TARGET)
        self.assertEqual((dest / ARCHIVE).read_bytes(), (local / "lib" / ARCHIVE).read_bytes())
        self.assertEqual((dest / "tidal-target.txt").read_text(encoding="ascii"), TARGET + "\n")
        other = "linux-arm64" if TARGET == "linux-x64" else "linux-x64"
        dest = self.work / "foreign"
        result = self.generate("go", dest, "--target", other, reject=True)
        self.assertIn(f"dist/{other}".encode(), result.stderr)
        self.assertFalse(dest.exists())
        for lang in ("go", "rust"):
            result = self.generate(lang, dest, "--target", other, "--prefix", local, reject=True)
            self.assertIn(f"Expected a Tidal {other} archive".encode(), result.stderr)
            self.assertFalse(dest.exists())

    def test_relative_prefix_preserves_local_recovery_advice(self):
        local = self.sdk / "zig-out"
        shutil.copytree(self.prefix, local)
        (self.prefix / "include/tidal.h").write_bytes(b"stale")
        dest = self.work / "new dependency"
        for path in (self.prefix, self.prefix.relative_to(self.work)):
            result = self.generate("go", dest, "--prefix", path, reject=True)
            self.assertIn(b"--prefix zig-out", result.stderr)
            self.assertFalse(dest.exists())
        self.generate("go", dest, "--prefix", local.relative_to(self.work))
        self.assertEqual((dest / ARCHIVE).read_bytes(), (local / "lib" / ARCHIVE).read_bytes())

    def test_explicit_target_on_unsupported_host(self):
        dest = self.work / "foreign"
        script = ("import platform, runpy, sys; platform.machine = lambda: 'other'; "
                  "sys.argv.pop(0); runpy.run_path(sys.argv[0], run_name='__main__')")
        result = subprocess.run([sys.executable, "-I", "-c", script, self.sdk / "tools/new.py",
                                 "go", dest, "--library", "--target", TARGET],
                                cwd=self.work, env=self.env, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((dest / ARCHIVE).read_bytes(), (self.prefix / "lib" / ARCHIVE).read_bytes())

    def test_refusals(self):
        dest = self.work / "library"
        for args in (("--template", "counter"), ("--prefix", self.work)):
            self.generate("go", dest, *args, reject=True)
            self.assertFalse(dest.exists())
        (self.prefix / "include/tidal.h").write_bytes(b"stale")
        self.generate("rust", dest, reject=True)
        self.assertFalse(dest.exists())
        dest.mkdir()
        marker = dest / "Cargo.toml"
        marker.write_bytes(b"keep")
        self.generate("rust", dest, reject=True)
        self.assertEqual(marker.read_bytes(), b"keep")

    def test_stale_headers_in_both_locations_leave_no_dependency(self):
        for root in (self.sdk, self.prefix):
            path = root / "include/tidal.h"
            path.write_bytes(re.sub(rb"(?m)^uint32_t tidal_theme_preset\(.*$", b"", path.read_bytes()))
        dest = self.work / "dependency"
        for lang in ("go", "rust"):
            result = self.generate(lang, dest, reject=True)
            self.assertIn(b"tidal_theme_preset", result.stderr)
            self.assertFalse(dest.exists())

    def test_incomplete_sdk_leaves_no_dependency(self):
        dest = self.work / "dependency"
        for lang, name in (("rust", "tools/doctor.py"), ("go", "tools/verify.py"),
                           ("rust", "tools/versions.py"), ("go", "bindings/go/input.go"),
                           ("rust", "bindings/rust/src/palette.rs"), ("rust", "bindings/rust/LICENSE"),
                           ("go", "bindings/go/NOTICE"), ("go", f"dist/{TARGET}/include/tidal.h"),
                           ("go", f"dist/{TARGET}/lib/libtidal_pixels_static.a"),
                           ("rust", f"dist/{TARGET}/include/tidal_pixels.h")):
            with self.subTest(name=name):
                source = self.sdk / name
                moved = source.rename(self.work / "moved")
                try:
                    result = self.generate(lang, dest, reject=True)
                    self.assertIn(b"Restore", result.stderr)
                    self.assertIn((source.stem if name.startswith("tools/") else name).encode(),
                                  result.stderr)
                    self.assertFalse(dest.exists())
                finally:
                    moved.rename(source)

    def test_relocated_cargo_package(self):
        # Verify the archive Cargo actually extracts. Neither the original SDK
        # nor the generated path dependency should be available to this client.
        dep = self.work / "library source"
        self.generate("rust", dep)
        shutil.rmtree(self.sdk)
        run(dep, self.env, "cargo", "package", "--offline", "--features", "pixels")
        package = self.work / "target/package" / ("tidal-kit-" + VERSION)
        for name in (".gitignore", "tidal-target.txt", "tidal.h", "tidal_pixels.h", "LICENSE", "NOTICE",
                     "LICENSE-Inter.txt", ARCHIVE, "libtidal_pixels_static.a"):
            self.assertEqual((package / name).read_bytes(), (dep / name).read_bytes(), name)
        app = self.work / "relocated 日本語"
        (app / "src").mkdir(parents=True)
        package.rename(app / "tidal")
        shutil.rmtree(dep)
        (app / "Cargo.toml").write_text("""[package]
name = "offline"
version = "0.1.0"
edition = "2021"
[dependencies]
tidal-kit = { path = "tidal", features = ["pixels"] }
""", encoding="utf-8")
        source = """use tidal_kit::{PixelSurface, Style, Tidal};

fn main() -> tidal_kit::Result<()> {
    let mut screen = Tidal::new(8, 1)?;
    screen.text(1, 0, "海 v2", Style::default())?;
    print!("{}", screen.snapshot()?);
    let mut image = PixelSurface::new(4, 5)?;
    image.canvas().clear(0xab4321)?;
    assert_eq!(image.color_at(2, 3), Some(0xab4321));
    Ok(())
}
"""
        (app / "src/main.rs").write_text(source, encoding="utf-8")
        if git := shutil.which("git"):
            # The crate's nested ignore rules must survive Cargo packaging so
            # a clean Git checkout still contains both static libraries.
            (app / ".gitignore").write_text("*.a\n*.lib\n", encoding="ascii")
            run(app, self.env, git, "init", "-q")
            run(app, self.env, git, "add", ".")
            checkout = self.work / "fresh checkout 日本語"
            run(app, self.env, git, "checkout-index", "--all", f"--prefix={checkout}/")
            app = checkout
        env = dict(self.env, CARGO_TARGET_DIR=str(app / "fresh"))
        run(app, env, "cargo", "build", "--offline")
        data = subprocess.check_output([app / "fresh/debug/offline"], env={}, cwd=app, timeout=15)
        self.assertEqual(data, " 海 v2  ".encode())

    def test_existing_cli(self):
        app = self.work / "existing app"
        (app / "src").mkdir(parents=True)
        (app / "src/main.rs").write_text(RUST, encoding="utf-8")
        (app / "main.go").write_text(GO, encoding="utf-8")
        (app / "Cargo.toml").write_text("""[package]
name = "client"
version = "0.1.0"
edition = "2021"

[dependencies]
tidal-kit = { path = "third_party/rust" }
""")
        (app / "go.mod").write_text(f"""module example.org/client

go 1.20

require {MODULE} v{VERSION}
replace {MODULE} => ./third_party/go
""")
        deps = app / "third_party"
        deps.mkdir()
        for lang in ("rust", "go"):
            path = self.work / "new dependency"
            args = ["--target", TARGET, "--prefix", self.prefix] if lang == "rust" else []
            if PACKAGES is None:
                self.generate(lang, path, *args)
                self.generate(lang, path, reject=True)
            else:
                package = PACKAGES / f"tidal-kit-{lang}-{VERSION}-{TARGET}.tar.gz"
                path.mkdir()
                subprocess.run(["tar", "-xzf", package, "--strip-components=1", "-C", path],
                               check=True, timeout=30)
                guide = (path / "README.md").read_text(encoding="utf-8")
                snippet = re.findall(r"^```" + lang + r"\n(.*?)^```", guide, re.M | re.S)[-1]
                file = app / ("src/main.rs" if lang == "rust" else "main.go")
                file.write_text(snippet, encoding="utf-8")
            check_notices(path)
            self.assertIn(TARGET, (path / "README.md").read_text(encoding="utf-8"))
            self.assertIn("!/" + ARCHIVE, (path / ".gitignore").read_text())
            self.assertFalse(any(p.is_symlink() or p.name in ("main.rs", "main.go", "sdk", "skills")
                                 for p in path.rglob("*")))
            self.assertEqual((path / ARCHIVE).read_bytes(), (self.prefix / "lib" / ARCHIVE).read_bytes())
            self.assertEqual((path / "tidal.h").read_bytes(), (self.prefix / "include/tidal.h").read_bytes())
            path.rename(deps / lang)
        shutil.rmtree(self.sdk)
        run(app, self.env, "cargo", "build", "--offline")
        # The explicit override must still win, including after Cargo has
        # cached a successful build. A bad path must fail instead of falling back.
        override = dict(self.env, TIDAL_LIB_DIR=str(self.work / "missing override"))
        result = subprocess.run(["cargo", "build", "--offline"], cwd=app, env=override,
                                capture_output=True, timeout=180)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"missing override", result.stderr)
        run(app, self.env, "cargo", "build", "--offline")
        run(app, self.env, "go", "build", "-o", "local", ".")
        # Existing manifests and scripts with explicit static selection still work.
        run(app, self.env, "cargo", "build", "--offline", "--features", "tidal-kit/static")
        run(app, self.env, "go", "build", "-tags", "tidal_static", "-o", "tagged", ".")
        run(app, self.env, "go", "mod", "vendor")
        vendor = app / "vendor" / MODULE
        check_notices(vendor)
        for name in (ARCHIVE, "tidal.h", "tidal_pixels.h", "libtidal_pixels_static.a", "LICENSE-Inter.txt"):
            self.assertEqual((vendor / name).read_bytes(), (deps / "go" / name).read_bytes())
        shutil.rmtree(deps)
        run(app, self.env, "go", "build", "-mod=vendor", "-o", "vendored", ".")
        shutil.rmtree(app / "vendor")
        for binary in (self.work / "target/debug/client", app / "local", app / "tagged", app / "vendored"):
            data = subprocess.check_output([binary], env={}, cwd=self.work, timeout=15)
            self.assertEqual(data, " 海 v2  ".encode())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, add_help=False)
    parser.add_argument("--prefix", type=Path, help="use these host headers and archives for generated dependencies")
    parser.add_argument("--archives", type=Path, help="verify standalone release packages and use them for the CLI test")
    options, remaining = parser.parse_known_args()
    if options.prefix:
        PREFIX = options.prefix.resolve()
    if options.archives:
        PACKAGES = options.archives.resolve()
        check_packages(PACKAGES)
    unittest.main(argv=[sys.argv[0], *remaining])

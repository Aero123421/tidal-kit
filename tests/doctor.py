"""Exercise offline starter diagnostics without relying on installed compilers."""
import importlib.util
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "tools/doctor.py"
spec = importlib.util.spec_from_file_location("tidal_doctor", SCRIPT)
doctor = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(doctor)


HEADERS = {
    "tidal.h": b"int tidal_cell_at(void);\nint tidal_place_popup(void);\n"
               b"static inline int tidal_local(void) { return tidal_cell_at(); }\n"
               b"/* Ask for tidal_unused() after reading the header. */",
    "tidal_pixels.h": b"int tidal_pixels_path_contains(void);\n"
                      b"int tidal_pixels_path_contains_stroke(void);\n",
}
SYMBOLS = (b"tidal_cell_at\0tidal_place_popup\0",
           b"tidal_pixels_path_contains\0tidal_pixels_path_contains_stroke\0")


class Doctor(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="tidal doctor ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.go = dict(GOVERSION="go1.25.1", GOOS="linux", GOARCH="amd64", CC="gcc", CGO_ENABLED="1")
        self.tools = dict(zig="0.16.2", rustc="rustc 1.90.1\nhost: x86_64-unknown-linux-gnu",
                          cargo="cargo 1.90.0", cc="cc", gcc="gcc", ld="ld", go="go")
        for mock in (patch.object(doctor, "ROOT", self.root),
                     patch.object(sys, "platform", "linux"),
                     patch.object(doctor.platform, "machine", return_value="x86_64"),
                     patch.object(doctor.shutil, "which", side_effect=self.tools.get),
                     patch.object(doctor.subprocess, "check_output", side_effect=self.query),
                     patch.dict(os.environ, {}, clear=True)):
            mock.start()
            self.addCleanup(mock.stop)
        for name in ("build.zig", "src/root.zig", "src/ffi.zig", "starter/build.zig", "tools/new.zig", "examples/projects.zig", "LICENSE",
                     "starter/build.zig.zon", "starter/README.md", "starter/main.zig", "bench/main.zig", "examples/review/model.zig",
                     "src/fonts/ui-400.bin", "src/fonts/ui-600.bin",
                     "src/fonts/mono-400.bin", "src/fonts/mono-700.bin", "include/tidal_app.h", "examples/session.ms",
                     "NOTICE", "skills/tidal-kit/SKILL.md", "tools/new.py", "tools/native_artifacts.py", "tools/verify.py", "tools/versions.py",
                     "include/tidal.h", "include/tidal_pixels.h", "src/fonts/LICENSE-Inter.txt",
                     "bindings/rust/examples/projects.rs", "bindings/rust/examples/pixels.rs",
                     "bindings/go/cmd/projects/main.go", "bindings/go/cmd/projects/main_test.go"):
            self.write(name, b"fixture")
        for lang, names in doctor.BINDING_FILES.items():
            for name in names:
                self.write(f"bindings/{lang}/{name}", b"fixture")
        self.write("build.zig.zon", b'.version = "2.0.0",\n.minimum_zig_version = "0.16.2"')
        self.write("bindings/rust/Cargo.toml", b'rust-version = "1.86"')
        self.write("bindings/go/go.mod", b"go 1.22\n")

    def query(self, args, **kwargs):
        env = kwargs["env"]
        self.assertEqual(env["GOPROXY"], "off")
        self.assertEqual(env["GOTOOLCHAIN"], "local")
        self.assertEqual(env["CARGO_NET_OFFLINE"], "true")
        if args[0] not in self.tools:
            raise FileNotFoundError(args[0])
        if args[:2] == ("node", "-p"):
            return self.tools.get("types", "false")
        if args[:2] == ("node", "--input-type=commonjs"):
            return "ok"
        return json.dumps(self.go) if args[0] == "go" else self.tools[args[0]]

    def write(self, name, data):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def sdk(self, prefix="dist/linux-x64"):
        for name, data in HEADERS.items():
            self.write("include/" + name, data)
            self.write(prefix + "/include/" + name, data)
        for name, data in zip((doctor.LIB, doctor.PIXEL_LIB), SYMBOLS):
            self.write(prefix + "/lib/" + name, b"!<arch>\n" + data +
                       b"\x7fELF\x02\x01" + bytes(10) + b"\x01\x00\x3e\x00")

    def test_symbol_prefix_is_not_a_definition(self):
        self.sdk()
        path = self.root / "dist/linux-x64/lib" / doctor.PIXEL_LIB
        path.write_bytes(path.read_bytes().replace(b"tidal_pixels_path_contains\0", b""))
        self.blocked("rust", "Expected a Tidal")
        self.blocked("go", "Expected a Tidal")

    def test_matching_old_headers_and_archives_must_also_fit_the_binding(self):
        self.sdk()
        for prefix in ("include", "dist/linux-x64/include"):
            self.write(prefix + "/tidal.h", HEADERS["tidal.h"] + b"/* tidal_new() TIDAL_NEW */")
        for language, source, compatible, newer in (
            ("rust", "src/ffi.rs", b"    pub fn tidal_cell_at();", b"    pub fn tidal_new();"),
            ("rust", "src/pixel_ffi.rs", b"pub fn tidal_pixels_path_contains();", b"pub fn tidal_new();"),
            ("go", "app.go", b"C.tidal_cell_at()", b"C.TIDAL_NEW"),
            ("go", "hints.go", b"/* return tidal_local(); */", b"/* return tidal_new(); */"),
        ):
            with self.subTest(source=source):
                path = f"bindings/{language}/{source}"
                self.write(path, newer)
                self.blocked(language, path)
                self.write(path, compatible)
                self.assertEqual(doctor.check(language)["status"], "ready")

    def test_macos_symbols_have_leading_underscores(self):
        self.sdk("dist/macos-arm64")
        prefix = self.root / "dist/macos-arm64"
        for name, data in zip((doctor.LIB, doctor.PIXEL_LIB), SYMBOLS):
            (prefix / "lib" / name).write_bytes(b"!<arch>\n" + data.replace(b"tidal", b"_tidal") +
                                              b"\xcf\xfa\xed\xfe\x0c\0\0\1")
        self.assertEqual(len(doctor.native_files(prefix, "macos-arm64")), 4)

    def test_matching_headers_with_a_stale_static_library(self):
        self.sdk()
        path = self.root / "dist/linux-x64/lib" / doctor.LIB
        self.assertEqual(doctor.missing_symbols(path.read_bytes(), self.root / "include/tidal.h"), [])
        path.write_bytes(path.read_bytes().replace(b"tidal_cell_at", b"tidal_old_api"))
        self.assertEqual(doctor.missing_symbols(path.read_bytes(), self.root / "include/tidal.h"), ["tidal_cell_at"])
        self.blocked("rust", "Expected a Tidal")
        self.blocked("go", "Expected a Tidal")

    def blocked(self, language, message):
        result = doctor.check(language)
        self.assertEqual(result["status"], "blocked", result)
        self.assertIn(message, " ".join(result["details"]))
        self.assertEqual(result["commands"], [])

    def test_zig_needs_the_vendored_starter_even_for_projects(self):
        for name in ("starter/build.zig.zon", "starter/README.md", "starter/main.zig",
                     "src/fonts/LICENSE-Inter.txt", "src/fonts/ui-400.bin", "src/fonts/ui-600.bin",
                     "src/fonts/mono-400.bin", "src/fonts/mono-700.bin",
                     "include/tidal_app.h", "bench/main.zig", "examples/review/model.zig", "examples/session.ms"):
            with self.subTest(name=name):
                (self.root / name).unlink()
                self.blocked("zig", name)
                self.write(name, b"fixture")
        self.assertEqual(doctor.check("zig", "counter")["status"], "ready")

    def test_zig_checks_nested_sources_and_ignores_examples_in_comments(self):
        self.write("src/root.zig", br'''
            // @import("comment.zig")
            const sample = "@import(\"quoted.zig\")";
            const help =
                \\\\Use @import("literal.zig");
            ;
            const std = @import("std");
            pub const feature = @import(
                "parts/module.zig"
            );
        ''')
        self.write("src/parts/module.zig", b'const shared = @import("../shared.zig");')
        self.blocked("zig", "src/shared.zig required by src/parts/module.zig")
        self.write("src/shared.zig", b'const data = @embedFile("fonts/extra.bin");')
        self.blocked("zig", "src/fonts/extra.bin")
        self.write("src/fonts/extra.bin", b"fixture")
        self.write("src/.zig-cache/temp.zig", b'const ignored = @import("missing.zig");')
        self.assertEqual(doctor.check("zig")["status"], "ready")

    def test_zig_preview_commands(self):
        for template, edit in (("counter", "Attempts"), ("projects", "75%"), ("compose", "Draft"), ("jobs", "Build CLI")):
            with self.subTest(template=template):
                if template not in ("projects", "counter"):
                    self.write(f"examples/{template}.zig", b"fixture")
                result = doctor.check("zig", template)
                size = " 60 17" if template == "projects" else ""
                self.assertEqual(result["commands"][-2:], ["zig build test -j2", "zig build run -j2 -- --snapshot" + size])
                self.assertIn(edit, result["details"][-1])

    def test_adapter_hint(self):
        self.tools["zig"] = "0.17.1"
        self.blocked("zig", "bindings/zig17/README.md")
        with patch.object(doctor.platform, "machine", return_value="arm64"):
            self.blocked("zig", "bindings/zig17/README.md")
            with patch.object(sys, "platform", "darwin"):
                self.blocked("zig", "bindings/zig17/README.md")
        with patch.object(doctor.platform, "machine", return_value="riscv64"):
            self.assertNotIn("zig17", " ".join(doctor.check("zig")["details"]))

    def test_source(self):
        self.assertEqual(doctor.check("zig")["status"], "ready")
        for lang in ("rust", "go"):
            result = doctor.check(lang)
            self.assertEqual(result["status"], "build", result)
            self.assertIn("zig build native-static", result["commands"][0])
        self.sdk("zig-out")
        self.assertEqual(doctor.check("rust")["status"], "ready")
        self.tools.pop("zig")
        self.blocked("zig", "0.16.2")
        self.assertEqual(doctor.check("go")["status"], "ready")

    def test_extracted_and_override(self):
        self.sdk()
        self.tools.pop("zig")
        self.assertIn("TIDAL_LIB_DIR unset", doctor.check("rust")["details"])
        os.environ["TIDAL_LIB_DIR"] = str(self.root / "custom/lib")
        self.blocked("rust", "Unset TIDAL_LIB_DIR")
        self.assertEqual(doctor.check("go")["status"], "ready")
        self.sdk("custom")
        self.assertEqual(doctor.check("rust")["commands"][0], "unset TIDAL_LIB_DIR")
        self.write("custom/lib/" + doctor.LIB, b"stale")
        self.blocked("rust", "Missing tidal_cell_at")
        self.blocked("rust", "Unset TIDAL_LIB_DIR")

    def test_jobs(self):
        self.assertIn("examples/jobs.zig", doctor.check("zig", "jobs")["details"][-1])
        self.write("examples/jobs.zig", b"fixture")
        self.assertIn("--template jobs", doctor.check("zig", "jobs")["commands"][0])

    def test_native_previews(self):
        self.sdk()
        self.write("bindings/rust/examples/counter.rs", b"fixture")
        for name in ("main.go", "main_test.go"):
            self.write("bindings/go/cmd/counter/" + name, b"fixture")
        for template in ("counter", "projects"):
            self.assertEqual(doctor.check("rust", template)["commands"][-1], "cargo run --offline -- --snapshot")
            self.assertEqual(doctor.check("go", template)["commands"][-2:],
                             ["GOWORK=off go test -p 2 ./...", "GOWORK=off go run . --snapshot"])

    def test_precedence(self):
        self.sdk()
        self.sdk("zig-out")
        self.write("dist/linux-x64/include/tidal.h", b"other")
        self.blocked("go", "differs")
        self.blocked("go", "passed these checks")
        self.write("dist/linux-x64/lib/" + doctor.LIB, b"invalid")
        self.blocked("rust", "Expected a Tidal")
        self.blocked("rust", "--prefix zig-out")
        for lang in ("go", "rust"):
            result = doctor.check(lang, prefix=self.root / "zig-out")
            self.assertEqual(result["status"], "ready", result)
            self.assertEqual(shlex.split(result["commands"][0])[-2:], ["--prefix", str(self.root / "zig-out")])
        self.write("zig-out/lib/" + doctor.PIXEL_LIB, b"invalid")
        self.blocked("rust", "zig build native-static")
        self.assertNotIn("passed these checks", " ".join(doctor.check("rust")["details"]))

    def test_alternate_spellings_of_the_same_sdk_keep_the_recovery_hint(self):
        self.sdk()
        self.sdk("zig-out")
        (self.root / "tools").mkdir(exist_ok=True)
        self.write("dist/linux-x64/lib/" + doctor.LIB, b"invalid")
        for lang in ("rust", "go"):
            original = self.root / "dist/linux-x64"
            alias = self.root / "tools" / ".." / "dist/linux-x64"
            for prefix in (original, alias):
                with self.subTest(lang=lang, prefix=prefix):
                    result = doctor.check(lang, prefix=prefix)
                    self.assertEqual(result["status"], "blocked", result)
                    self.assertIn("retry with --prefix zig-out", " ".join(result["details"]))
                    self.assertEqual(result["commands"], [])
        # Same directory name in a custom build tree does not make it
        # the checkout's own archive.
        custom = self.root / "other/dist/linux-x64"
        self.sdk("other/dist/linux-x64")
        self.write(custom / "lib" / doctor.LIB, b"invalid")
        result = doctor.check("go", prefix=custom)
        self.assertNotIn("--prefix zig-out", " ".join(result["details"]))

    def test_explicit_prefix_never_substitutes_a_default_or_source_build(self):
        self.sdk()
        prefix = self.root / "builds" / "today's SDK"
        self.assertEqual(doctor.check("go", prefix=prefix)["status"], "blocked")
        self.sdk(str(prefix.relative_to(self.root)))
        self.write("examples/counter.c", b"fixture")
        self.write("examples/test_counter.c", b"fixture")
        self.write("include/tidal_app.h", b"app")
        self.write(prefix / "include/tidal_app.h", b"stale")
        self.assertEqual(doctor.check("c", prefix=prefix)["status"], "blocked")
        self.write(prefix / "include/tidal_app.h", b"app")
        args = [str(SCRIPT), "zig", "c", "--prefix", prefix.name, "--json"]
        with patch.object(sys, "argv", args), patch.object(sys, "stdout", io.StringIO()) as output, \
                patch.object(os, "getcwd", return_value=str(prefix.parent)):
            self.assertEqual(doctor.main(), 0, output.getvalue())
        checks = json.loads(output.getvalue())["checks"]
        self.assertNotIn("--prefix", checks["zig"]["commands"][0])
        self.assertEqual(shlex.split(checks["c"]["commands"][0])[-2:], ["--prefix", str(prefix)])
        self.write(prefix / "lib" / doctor.PIXEL_LIB, b"invalid")
        self.assertEqual(doctor.check("rust", prefix=prefix)["status"], "blocked")

    def test_missing_generator_inputs(self):
        self.sdk()
        for lang, name in (("rust", "tools/verify.py"), ("go", "tools/versions.py"),
                           ("go", "bindings/go/NOTICE"), ("rust", "bindings/rust/LICENSE"),
                           ("go", "bindings/go/input.go"), ("rust", "bindings/rust/src/palette.rs"),
                           ("go", "dist/linux-x64/include/tidal.h"), ("go", "dist/linux-x64/include/tidal_pixels.h"),
                           ("rust", "bindings/rust/examples/pixels.rs"), ("rust", "src/fonts/LICENSE-Inter.txt")):
            with self.subTest(name=name):
                original = (self.root / name).read_bytes()
                (self.root / name).unlink()
                self.blocked(lang, f"Missing {name}. Restore")
                self.write(name, original)
                self.assertEqual(doctor.check(lang)["status"], "ready")

    def test_hosts(self):
        self.sdk("dist/linux-arm64")
        with patch.object(doctor.platform, "machine", return_value="aarch64"):
            self.blocked("go", "Expected a Tidal linux-arm64")
        with patch.object(sys, "platform", "win32"):
            self.blocked("rust", "x86_64-pc-windows-msvc")
            self.assertEqual(doctor.check("zig")["status"], "ready")

    def test_windows_static_archives(self):
        prefix = "dist/windows-x64"
        self.sdk(prefix)
        self.tools["rustc"] = "rustc 1.90.1\nhost: x86_64-pc-windows-msvc"
        self.go.update(GOOS="windows")
        libs = doctor.archive_names("windows-x64")
        self.assertEqual(libs, ("tidal_static.lib",))
        for template in ("counter", "queue"):
            commands = doctor.c_commands("windows-x64", template)
            for command in (commands[0], commands[2]):
                self.assertIn("tidal_static.lib kernel32.lib ntdll.lib", command)
        def install(symbols):
            obj = b"!<arch>\n" + symbols + b"\x64\x86" + bytes(18) + b".text\0"
            self.write(prefix + "/lib/" + libs[0], obj)

        install(b"".join(SYMBOLS))
        with patch.object(sys, "platform", "win32"), patch.object(doctor.platform, "machine", return_value="AMD64"):
            for lang in ("rust", "go"):
                result = doctor.check(lang)
                self.assertEqual(result["status"], "ready", result)
                self.assertTrue(result["commands"][0].startswith("python tools/new.py"))
                explicit = doctor.check(lang, prefix=self.root / prefix)
                self.assertTrue(explicit["commands"][0].endswith(f'--prefix "{self.root / prefix}"'))
            self.go["CC"] = "zig cc -target x86_64-windows-gnu"
            self.tools.pop("ld")
            self.assertEqual(doctor.check("go")["commands"][-2:],
                             ['cmd.exe /d /c "set GOWORK=off&& go test -p 2 ./..."',
                              'cmd.exe /d /c "set GOWORK=off&& go run . --snapshot"'])
            self.assertEqual(doctor.app_command("go", "windows-x64", "go run . --snapshot --tsv < jobs.tsv"),
                             'cmd.exe /d /c "set GOWORK=off&& go run . --snapshot --tsv < jobs.tsv"')
            install(SYMBOLS[0])
            self.blocked("go", "Expected a Tidal windows-x64")
            self.write(prefix + "/lib/" + libs[0], b"!<arch>\n__imp_tidal_app_open")
            self.blocked("rust", "Expected a Tidal windows-x64")

    def test_versions(self):
        self.sdk()
        self.tools.update(zig="0.16.3", cargo="cargo 1.85.9")
        self.blocked("zig", "0.16.2")
        self.blocked("rust", "Cargo 1.86")
        self.go["GOVERSION"] = "go1.21.13"
        self.blocked("go", "Go 1.22")

    def test_compiler_and_header_for_c(self):
        self.sdk()
        for name in ("examples/counter.c", "examples/queue.c", "include/tidal_app.h", "examples/test_counter.c"):
            self.write(name, b"fixture")
        self.blocked("c", "tidal_app.h")
        self.write("dist/linux-x64/include/tidal_app.h", b"other")
        self.blocked("c", "differs")
        self.write("dist/linux-x64/include/tidal_app.h", b"fixture")
        self.assertIn("test_queue.c", " ".join(doctor.check("c", "queue")["details"]))
        self.write("examples/test_queue.c", b"fixture")
        report = doctor.check("c", "queue")
        self.assertEqual(report["status"], "ready", report)
        self.assertEqual(report["commands"][-1], "./queue --snapshot")
        self.assertIn("test_queue.c", report["commands"][-4])
        self.assertEqual(report["commands"][-3], "./test_queue")
        self.assertIn("sdk/lib/libtidal_static.a", report["commands"][-2])
        self.tools.pop("cc")
        self.blocked("c", "compiler")

    def test_python_uses_shared_libraries_and_checks_both(self):
        self.write("bindings/python/tidal.py", b'__version__ = "2.0.0"\n')
        for name in ("counter", "test_counter", "snippets", "test_snippets"):
            self.write(f"bindings/python/{name}.py", b"fixture")
        self.sdk()
        # A static archive cannot be loaded with ctypes.
        build = doctor.check("python")
        self.assertEqual(build["status"], "build", build)
        self.assertIn("native pixels", build["commands"][0])
        self.tools.pop("zig")
        header = b"\x7fELF\x02\x01" + bytes(10) + b"\x03\x00\x3e\x00"
        self.write("dist/linux-x64/lib/libtidal.so", header + SYMBOLS[0])
        self.blocked("python", "libtidal_pixels.so")
        self.write("dist/linux-x64/lib/libtidal_pixels.so", header + SYMBOLS[1].partition(b"\0")[2])
        self.blocked("python", "missing tidal_pixels_path_contains")
        self.write("dist/linux-x64/lib/libtidal_pixels.so", header + SYMBOLS[1])
        ready = doctor.check("python", "snippets")
        self.assertEqual(ready["status"], "ready", ready)
        self.assertEqual(ready["commands"][-1], "python3 snippets.py --snapshot")
        self.assertNotIn("pip", " ".join(ready["commands"]))
        self.assertEqual(doctor.check("python", prefix=self.root / "zig-out")["status"], "blocked")
        explicit = doctor.check("python", prefix=self.root / "dist/linux-x64")
        self.assertEqual(explicit["status"], "ready", explicit)
        self.assertIn("--prefix", explicit["commands"][0])
        self.write("bindings/python/tidal.py", b'__version__ = "1.9.9"\n')
        self.blocked("python", "matching this SDK version")
        self.write("bindings/python/tidal.py", b'__version__ = "2.0.0"\nraise AssertionError("Do not import")')
        with patch.dict(sys.modules, {"ctypes": None}):
            self.blocked("python", "ctypes")
        with patch("ctypes.sizeof", return_value=4):
            self.blocked("python", "64-bit")
        self.assertEqual(doctor.check("python")["status"], "ready")
        self.write("dist/linux-x64/lib/libtidal.so", header[:-2] + b"\xb7\0" + SYMBOLS[0])
        self.blocked("python", "linux-x64")
        self.blocked("python", "zig build native pixels")
        self.write("zig-out/lib/libtidal.so", header + SYMBOLS[0])
        self.write("zig-out/lib/libtidal_pixels.so", header + SYMBOLS[1])
        self.blocked("python", "passed these checks")

    def test_node_and_typescript_start_offline(self):
        self.tools.update(node="v20.13.0", npm="npm")
        files = ["index.js", "app.js", "cli.js", "testing.js", "index.d.ts", "starter.js", "pixel-starter.js", "starter-preview.js",
                 "pixels.js", "line-editor.js", "line-editor.d.ts", "batch.d.ts",
                 "input.js", "batch.js", "abi.js", "data-grid.js", "diff-view.js", "text-area.js", "picker.js", "tty-output.js", "fit-kitty.js",
                 "typescript-starter.mts", "typescript-run.mjs", "tidal.wasm", "pixel.wasm"]
        self.write("bindings/js/package.json", json.dumps({"name": "tidal-kit", "files": files}).encode())
        for name in ["LICENSE", *files]:
            self.write("bindings/js/" + name, b"\0asm\1\0\0\0" if name.endswith(".wasm") else b"source")
        js = doctor.check("js")
        self.assertEqual(js["status"], "ready", js)
        self.assertIn("--offline", js["commands"][-2])
        self.assertEqual(doctor.check("js", "pixels")["commands"][0],
                         "node bindings/js/cli.js init my-js-app --pixels")
        self.blocked("ts", "tsc")
        self.tools["tsc"] = "Version 5.4.5"
        self.blocked("ts", "5.5")
        self.tools["tsc"] = "Version 5.5.0"
        self.assertEqual(doctor.check("ts")["status"], "ready")
        self.tools.pop("tsc")
        self.tools.update(node="v24.1.0", types="true")
        self.assertIn("--typescript", doctor.check("ts")["commands"][0])
        self.tools["node"] = "v18.1.3"
        self.blocked("js", "20.0")
        self.write("bindings/js/tidal.wasm", b"broken")
        self.blocked("js", "Invalid WebAssembly")
        self.assertEqual(doctor.check("ts", "counter")["status"], "blocked")

    def test_compiler_and_target(self):
        self.sdk()
        self.tools.pop("gcc")
        self.blocked("go", "gcc")
        self.go["CGO_ENABLED"] = "0"
        self.blocked("go", "CGO_ENABLED=1")
        self.go["GOARCH"] = "arm64"
        self.blocked("go", "linux/amd64")
        self.tools.pop("ld")
        self.blocked("rust", "linker")
        self.tools.pop("cargo")
        self.blocked("rust", "cargo")


class Command(unittest.TestCase):
    @unittest.skipUnless(shutil.which("node") and shutil.which("npm"), "needs Node and npm")
    def test_preflight_inspects_wasm_without_importing_the_package(self):
        if int(doctor.query("node", "-p", "process.versions.node.split('.')[0]")) < 20:
            self.skipTest("needs Node 20+")
        source = doctor.ROOT / "bindings/js"
        manifest = json.loads((source / "package.json").read_text(encoding="utf-8"))
        with tempfile.TemporaryDirectory() as tmp, patch.object(doctor, "ROOT", Path(tmp)):
            package = doctor.ROOT / "bindings/js"
            package.mkdir(parents=True)
            for name in ["LICENSE", *manifest["files"]]:
                if name.endswith(".wasm"):
                    shutil.copyfile(source / name, package / name)
                else:
                    (package / name).write_text("throw Error('Do not import')", encoding="utf-8")
            path = package / "package.json"
            path.write_text(json.dumps(manifest), encoding="utf-8")
            result = doctor.check("js")
            self.assertEqual(result["status"], "ready", result)
            for name, other in (("tidal.wasm", "pixel.wasm"), ("pixel.wasm", "tidal.wasm")):
                for blob in ((source / other).read_bytes(), b"\0asm\1\0\0\0", (source / name).read_bytes()[:-1]):
                    (package / name).write_bytes(blob)
                    result = doctor.check("js")
                    self.assertEqual(result["status"], "blocked", result)
                    self.assertIn(name, result["details"][-1])
                    self.assertEqual(result["commands"], [])
                shutil.copyfile(source / name, package / name)
            # A valid module can still lack functions used by the selected starter.
            core = (source / "tidal.wasm").read_bytes()
            for fn in ("tidal_system_spacing", "tidal_hint_bar", "tidal_theme_preset"):
                (package / "tidal.wasm").write_bytes(core.replace(fn.encode(), b"X" + fn[1:].encode()))
                for lang in ("js", "ts"):
                    result = doctor.check(lang)
                    if lang == "js" and fn == "tidal_system_spacing":
                        self.assertEqual(result["status"], "ready", result)
                        continue
                    self.assertEqual(result["status"], "blocked", result)
                    self.assertIn(fn, result["details"][-1])
                    self.assertIn("matching tidal-kit", result["details"][-1])
                    self.assertEqual(result["commands"], [])
            for template in ("agent", "session", "pixels", "embed"):
                result = doctor.check("js", template)
                self.assertEqual(result["status"], "ready", result)
            for name in ("image-worker.js", "image-cells.js", "image-panes.js"):
                incomplete = [item for item in manifest["files"] if item != name]
                path.write_text(json.dumps({**manifest, "files": incomplete}), encoding="utf-8")
                for template in ("agent", "session", "embed"):
                    result = doctor.check("js", template)
                    self.assertEqual(result["status"], "blocked", result)
                    self.assertIn(name, result["details"][-1])
            path.write_text(json.dumps(manifest), encoding="utf-8")
            (package / "tidal.wasm").write_bytes(core.replace(b"tidal_hints", b"Xidal_hints"))
            result = doctor.check("js", "pixels")
            self.assertEqual(result["status"], "blocked", result)
            self.assertIn("tidal_hints", result["details"][-1])
            self.assertEqual(result["commands"], [])
            (package / "tidal.wasm").write_bytes(core)
            manifest["files"].remove("starter.js")
            path.write_text(json.dumps(manifest), encoding="utf-8")
            self.assertEqual(doctor.check("js")["status"], "blocked")

    def test_generator_covers_all_binding_sources(self):
        for lang, pattern in (("go", "*.go"), ("rust", "src/*.rs")):
            binding = SCRIPT.parents[1] / "bindings" / lang
            sources = {p.relative_to(binding).as_posix() for p in binding.glob(pattern)
                       if not p.name.endswith("_test.go")}
            metadata = {"go.mod"} if lang == "go" else {"Cargo.toml", "build.rs"}
            self.assertEqual(sources | metadata | {"LICENSE", "NOTICE"}, set(doctor.BINDING_FILES[lang]))

    def test_missing_tools(self):
        result = subprocess.run([sys.executable, "-I", SCRIPT, "zig", "--json"],
                                env=dict(os.environ, PATH=""), capture_output=True, text=True)
        self.assertEqual(result.returncode, 1, result)
        checks = json.loads(result.stdout)["checks"]
        self.assertEqual(list(checks), ["zig"])
        self.assertEqual(checks["zig"]["status"], "blocked")


if __name__ == "__main__":
    unittest.main()

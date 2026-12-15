"""Compile and exercise the developer skill and runnable guide examples offline."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from skill_package import build as skill_package
from zig_command import zig_command


def blocks(name, language):
    content = (ROOT / name).read_text(encoding="utf-8")
    return re.findall(r"^```" + language + r"\n(.*?)^```\s*$", content, re.M | re.S)


def command(work, args, env=None, expected=None):
    task = subprocess.run(args, cwd=work, check=True, stdin=subprocess.DEVNULL,
                          env=env, timeout=240, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    checks = expected if isinstance(expected, tuple) else (expected,)
    for text in checks:
        if text and text.encode() not in task.stdout:
            raise ValueError(f"{args}: missing {text!r} in {task.stdout[-1000:]!r}")


def zig_docs(work):
    zig = zig_command()
    sdk = ROOT / "src" / "root.zig"
    zipped = skill_package(work / "skills")
    with ZipFile(zipped) as package:
        if sorted(package.namelist()) != ["tidal-kit/LICENSE", "tidal-kit/NOTICE", "tidal-kit/SKILL.md"]:
            raise ValueError("Expected a standalone skill folder with its license and notice")
        if package.read("tidal-kit/SKILL.md") != (ROOT / "skills/tidal-kit/SKILL.md").read_bytes():
            raise ValueError("Skill source and archive differ")
        skill = package.read("tidal-kit/SKILL.md").decode("utf-8")
        for name in re.findall(r"`((?:bindings|docs|examples|include|src|starter|tools)/[\w/.-]+)`", skill):
            if not (ROOT / name).is_file():
                raise ValueError(f"Skill references a missing SDK file: {name}")
    for language in ("zig", "sh"):
        if blocks("README.md", language) != blocks("README.ja.md", language):
            raise ValueError(f"README {language} examples differ across translations")
    glint, app, interaction = blocks("README.md", "zig")
    (work / "glint.zig").write_text("""const ui = @import("tidal");
const t = @import("std").testing;
test "the two colors share one cell" {
    var grid = try ui.Grid.init(t.allocator, 160, 36);
    defer grid.deinit();
    const c = grid.canvas();
""" + glint + """
    const cell = c.get(80, 28);
    try t.expectEqual('▀', cell.cp);
    try t.expectEqual(0xffce6d, cell.style.fg);
    try t.expectEqual(0x416a92, cell.style.bg);
}
""", encoding="utf-8")
    (work / "path_prompt.zig").write_text(app + r"""

test "a UTF-8 filename is ready only after confirmation" {
    const t = std.testing;
    var bytes: [1024]u8 = undefined;
    var app = App{ .path = ui.Field.init(&bytes) };
    var screen = try ui.testing.init(t.allocator, &app, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.paste("notes/海辺.md");
    _ = screen.step(0);
    try screen.expectContains("notes/海辺.md");
    try t.expectEqualStrings("notes/海辺.md", app.result());
    _ = screen.press(.tab);
    _ = screen.step(0);
    _ = screen.press(.enter);
    _ = screen.step(0);
    try t.expect(app.short and !app.accepted);
    try t.expectEqualStrings("海辺.md", app.result());
    _ = screen.press(.tab);
    _ = screen.step(0);
    try t.expect(screen.press(.enter) == .quit);
    try t.expect(app.accepted);
}

test "a rejected paste cannot print the old path" {
    const t = std.testing;
    var bytes: [32]u8 = undefined;
    var app = App{ .path = ui.Field.init(&bytes) };
    var screen = try ui.testing.init(t.allocator, &app, 36, 8, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.paste("notes/海辺.md");
    _ = screen.step(0);
    try t.expectEqualStrings("notes/海辺.md", app.result());
    screen.paste("extra");
    _ = screen.step(0);
    try screen.expectContains("Edit to retry");
    try t.expectEqualStrings("notes/海辺.md", app.path.value());
    try t.expectEqualStrings("", app.result());
    _ = screen.press(.tab);
    _ = screen.press(.tab);
    _ = screen.press(.enter);
    _ = screen.step(0);
    try t.expect(!app.accepted and !screen.finished());
    try t.expect(screen.press(.escape) == .quit);
    try t.expect(!app.accepted);
}

test "typing, moving focus and printing can arrive before the next draw" {
    const t = std.testing;
    var bytes: [64]u8 = undefined;
    var app = App{ .path = ui.Field.init(&bytes) };
    var screen = try ui.testing.init(t.allocator, &app, 24, 6, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("notes/海辺.md\t\r\t\r");
    try t.expect(screen.finished() and app.accepted);
    try t.expectEqualStrings("海辺.md", app.result());
}
""", encoding="utf-8")
    command(work, [*zig, "build-exe", "-fno-emit-bin", "--dep", "tidal",
                   "-Mroot=path_prompt.zig", "-Mtidal=" + str(sdk)])
    projects = (ROOT / "examples/projects.zig").read_text(encoding="utf-8")
    (work / "readme.zig").write_text(projects + "\n" + interaction, encoding="utf-8")
    cases = blocks("skills/tidal-kit/SKILL.md", "zig")
    if len(cases) != 2:
        raise ValueError("Expected two runnable skill examples")
    # The starter brings its own tests. Check that each appended example ran.
    names = [re.findall(r'^test "([^"]+)"', case, re.M) for case in cases]
    if any(len(matches) != 1 for matches in names):
        raise ValueError("Expected a named Zig test in each skill example")
    skill_tests = tuple(f"skill.test.{name}...OK" for name, in names)
    starter = (ROOT / "starter/main.zig").read_text(encoding="utf-8")
    (work / "skill.zig").write_text(starter + "\n" + "\n".join(cases), encoding="utf-8")
    form, sidebar, actions, _, jobs = blocks("docs/COMPONENTS.md", "zig")
    (work / "responsive.zig").write_text("""const ui = @import("tidal");
const t = @import("std").testing;
const V = ui.view.UI(enum { files, body, done, save });
test "responsive layout keeps the editor focused and fits the save label" {
    var grid = try ui.Grid.init(t.allocator, 60, 9);
    defer grid.deinit();
    var model = struct {
        screen: V = .{},
        files: ui.widgets.Selection = .{},
        body: ui.TextArea,
        done: bool = false,
    }{ .body = try ui.TextArea.init(t.allocator, "", 64) };
    const self = &model;
    defer self.body.deinit();
    const names = &.{ "A", "B" };
    for ([_]usize{ 60, 24 }) |w| {
        const c = grid.canvas().view(.{ .w = w, .h = 9 });
""" + sidebar + """
        if (w == 60) try t.expect(self.screen.focus(.body));
        try t.expect(self.screen.focused() == .body);
    }
""" + actions + """
    const bar = grid.canvas().view(.{ .w = 24, .h = 1 });
    self.screen.draw(self, bar, actions);
    try t.expect(bar.get(19, 0).cp == '保' and bar.get(21, 0).cp == '存');
}
""", encoding="utf-8")
    (work / "form.zig").write_text(form + "\n" + jobs + """
test "documentation controls receive real input" {
    var buffer: [128]u8 = undefined;
    var model = Form{ .name = ui.view.Field.init(&buffer) };
    var s = try ui.testing.init(std.testing.allocator, &model, 46, 8, .{});
    defer s.deinit();
    _ = s.step(0);
    s.paste("Mira");
    _ = s.step(0);
    _ = s.press(.tab);
    _ = s.press(.tab);
    _ = s.press(.enter);
    _ = s.step(0);
    try std.testing.expect(model.greeting);
    try s.expectContains("Mira");
    var jobs = Jobs{ .names = &.{ "Build", "Release" } };
    var table = try ui.testing.init(std.testing.allocator, &jobs, 46, 8, .{});
    defer table.deinit();
    _ = table.step(0);
    _ = table.press(.down);
    _ = table.step(0);
    try table.expectContains("Release");
}
""", encoding="utf-8")
    (area,) = blocks("docs/TEXTAREA.md", "zig")
    (work / "textarea.zig").write_text(area, encoding="utf-8")
    (data,) = blocks("docs/DATA.md", "zig")
    (work / "data.zig").write_text(data, encoding="utf-8")
    translated = ("DIALOGS", "INSPECT", "LOGS", "SHEET", "DATA-GRID", "POPOVERS", "VECTOR", "VECTOR-QUERIES", "PAINTS", "VIEWPORT",
                  "DOCUMENT", "TRACE", "CHOOSE", "MOTION", "SLIDER", "CANVAS", "HINTS", "HINT_BARS", "DESIGN", "LAYERS",
                  "FORM-ROWS", "PALETTE", "GESTURES", "NAVIGATION", "TILES", "SCALES", "ARRANGE", "LABELS", "LIVE",
                  "LAYOUT-INSPECTION", "DIFF", "FLOW", "SHORTCUTS", "READABLE-LABELS")
    for name in ("JOBS", "TEST-SCREEN", "TEXT-WIDTH", "TEXT-SEARCH", "COMMANDS", "CHARTS",
                 "WORKERS", "GRAPHICS", "PANES", "SPLIT", *translated):
        snippets = blocks(f"docs/{name}.md", "zig")
        expected_count = {"DESIGN": 3, "DIFF": 2, "TRACE": 2, "HINT_BARS": 3, "LAYOUT-INSPECTION": 3}.get(name, 1)
        if len(snippets) != expected_count:
            raise ValueError(
                f"docs/{name}.md: expected {expected_count} Zig blocks, got {len(snippets)}")
        source = "\n".join(snippets)
        if name in translated and snippets != blocks(f"docs/{name}.ja.md", "zig"):
            raise ValueError(f"{name} examples differ across translations")
        if name == "COMMANDS":
            source = 'const ui = @import("tidal");\n' + source + """
test "registered command" {
    var storage: Palette.Storage(commands.len, 96) = undefined;
    var palette = try storage.init(&commands);
    try @import("std").testing.expectEqual(@as(usize, 30), palette.selected().?.id);
    try @import("std").testing.expectEqual(@as(usize, 30), palette.handle(.{ .key = .{ .code = .enter } }).chosen);
}
"""
        if name == "DIFF":
            source += r"""
test "render a patch" {
    var grid = try ui.Grid.init(std.testing.allocator, 80, 6);
    defer grid.deinit();
    const input = "@@ -1 +1 @@\n-a\n+return b\n";
    try preview(std.testing.allocator, input, grid.canvas());
    var patch = try ui.diff.Patch.parse(std.testing.allocator, input, .{});
    defer patch.deinit();
    var view = try patch.splitView();
    try std.testing.expectEqual(@as(?usize, 2), nextReturn(&view, grid.canvas()));
}
"""
        (work / f"{name}.zig").write_text(source, encoding="utf-8")
        action = "build-exe" if name in ("WORKERS", "PANES") else "test"
        command(work, [*zig, action, "--dep", "tidal", "-Mroot=" + name + ".zig",
                       "-Mtidal=" + str(sdk)], expected="tests passed" if action == "test" else None)
        if name in ("GRAPHICS", "POPOVERS", "FLOW"):
            command(work, [*zig, "build-exe", "-fno-emit-bin", "--dep", "tidal",
                           f"-Mroot={name}.zig", "-Mtidal=" + str(sdk)])
        if name == "VECTOR":
            image = subprocess.check_output(
                [*zig, "run", "--dep", "tidal", "-Mroot=VECTOR.zig", "-Mtidal=" + str(sdk)],
                cwd=work, stdin=subprocess.DEVNULL, timeout=240)
            if image != (ROOT / "docs/vector-pins.png").read_bytes():
                raise ValueError("VECTOR output differs from the documented image")
        print(f"PASS Zig {name}")
    (work / "pointer.zig").write_text(blocks("docs/TERMINAL.md", "zig")[-1], encoding="utf-8")
    for action, source, expected in (("test", "pointer", "All 1 tests passed"),
                                     ("test", "glint", "All 1 tests passed"),
                                     ("test", "path_prompt", "All 3 tests passed"),
                                     ("test", "readme", "complete the invoice project...OK"),
                                     ("test", "skill", skill_tests),
                                     ("test", "form", "All 1 tests passed"),
                                     ("test", "responsive", "All 1 tests passed"),
                                     ("test", "textarea", "All 1 tests passed"),
                                     ("run", "data", "first=cache nodes=3 following=false")):
        command(work, [*zig, action, "--dep", "tidal", "-Mroot=" + source + ".zig",
                       "-Mtidal=" + str(sdk)], expected=expected)
        print(f"PASS Zig {source}")


def c_design_docs(work, prefix):
    examples = blocks("docs/C.md", "c")
    if examples != blocks("docs/C.ja.md", "c"):
        raise ValueError("C11 examples differ across translations")
    counter, test, _, preview, help_pane, log = examples
    (work / "counter.c").write_text(counter, encoding="utf-8")
    for name, source in (("test_counter", test), ("preview", preview), ("help", help_pane), ("log", log)):
        client = work / (name + ".c")
        client.write_text(source, encoding="utf-8")
        command(work, ["cc", "-Wall", "-Wextra", "-Werror", "-pedantic", "-std=c11",
                       "-I", prefix / "include", client, prefix / "lib/libtidal_static.a",
                       "-o", work / name])
        result = subprocess.check_output([work / name], cwd=work, timeout=15)
        lines = [s.rstrip() for s in result.decode("utf-8").splitlines()]
        if name == "test_counter":
            if result:
                raise ValueError(f"Unexpected counter test output: {result!r}")
        elif name == "log":
            if result != "ERROR海 …".encode():
                raise ValueError(f"Unexpected indexed log output: {result!r}")
        elif name == "preview":
            if (len(lines) != 2 or not lines[0].startswith("full | ") or
                    not lines[1].startswith("clipped | ") or not lines[1].endswith("Ready to print") or
                    any("東京" not in line for line in lines)):
                raise ValueError(f"Unexpected list and preview: {lines!r}")
        elif lines != ["R    Retry failed jobs", "Esc  Quit", "F1 Help  Esc Quit"]:
            raise ValueError(f"Unexpected guide page and footer: {lines!r}")
        print(f"PASS C11 {name} in both guides")


def native_docs(work, prefix):
    # Go inspects every C source in its package directory during go test.
    directory = work / "c"
    directory.mkdir()
    c_design_docs(directory, prefix)
    (c,) = blocks("docs/TERMINAL.md", "c")
    (directory / "terminal.c").write_text(c, encoding="utf-8")
    command(directory, ["cc", "-Wall", "-Werror", "-std=c11", "-I", prefix / "include",
                   "-fsyntax-only", "terminal.c"])
    print("PASS terminal C snippet")
    sdk = work / "sdk"
    for name in ("bindings/go", "bindings/rust"):
        shutil.copytree(ROOT / name, sdk / name, ignore=shutil.ignore_patterns("target", "__pycache__"))
    shutil.copytree(prefix / "include", sdk / "include")
    lib = sdk / "zig-out/lib"
    lib.mkdir(parents=True)
    shutil.copyfile(prefix / "lib/libtidal_static.a", lib / "libtidal_static.a")
    env = dict(os.environ, CARGO_TARGET_DIR=str(work / "target"), TIDAL_LIB_DIR=str(lib),
               CGO_ENABLED="1", GOWORK="off", GOTOOLCHAIN="local", GOPROXY="off", GOSUMDB="off")
    (work / "Cargo.toml").write_text("""[package]
name = "guide"
edition = "2021"
version = "0.1.0"
[dependencies]
tidal-kit = { path = "sdk/bindings/rust", features = ["static"] }
""", encoding="utf-8")
    (work / "src").mkdir()
    (work / "tests").mkdir()
    (main,) = blocks("docs/RUST-COMPONENTS.md", "rust")
    (rust,) = blocks("docs/TEST-SCREEN.md", "rust")
    (work / "src/main.rs").write_text(main, encoding="utf-8")
    (work / "tests/counter.rs").write_text(rust, encoding="utf-8")
    command(work, ["cargo", "test", "--offline", "--test", "counter"], env, "1 passed")
    command(work, ["cargo", "run", "--offline"], env)
    print("PASS Rust components and test screen")
    (work / "go.mod").write_text("""module example.invalid/docs
go 1.20
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ./sdk/bindings/go
""", encoding="utf-8")
    (go,) = blocks("docs/TEST-SCREEN.md", "go")
    (work / "counter_test.go").write_text(go, encoding="utf-8")
    init, draw, sync_panel, names = blocks("docs/GO-COMPONENTS.md", "go")
    (work / "picker_test.go").write_text("""package counter
import (
    ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
    "testing"
    "strings"
)
""" + draw + sync_panel + names + """
func render(s *ui.Surface) error {
""" + init + """
    return draw(s, picker)
}
func TestDocs(t *testing.T) {
    s, err := ui.New(46, 10)
    if err != nil { t.Fatal(err) }
    defer s.Close()
    if err := render(s); err != nil { t.Fatal(err) }
    text, err := s.Snapshot()
    if err != nil || !strings.Contains(text, "日本語ガイド") { t.Fatalf("%q: %v", text, err) }
    list := ui.NewVirtualList(2)
    list.Select(1)
    if err := drawNames(s, list, []string{"cache", "東京"}); err != nil { t.Fatal(err) }
    text, err = s.Snapshot()
    if err != nil || !strings.Contains(text, "> 東京") { t.Fatalf("%q: %v", text, err) }
    rect := ui.Rect{X: 3, Y: 6, Width: 20, Height: 2}
    if err := drawSync(s, rect, true, 0.75, ui.ButtonFocused); err != nil { t.Fatal(err) }
    text, err = s.Snapshot()
    if err != nil || !strings.Contains(strings.Split(text, "\\n")[6], "Sync") {
        t.Fatalf("%q: %v", text, err)
    }
}
""", encoding="utf-8")
    command(work, ["go", "test", "-v", "-buildvcs=false", "-count=1", "-tags", "tidal_static", "."], env, "PASS: TestDocs")
    print("PASS Go components and test screen")

    # Install only the public modules, with the same native build as above.
    (py,) = blocks("docs/TEST-SCREEN.md", "python")
    shutil.copyfile(ROOT / "bindings/python/tidal.py", work / "tidal.py")
    shared = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    shutil.copyfile(prefix / "lib" / shared, work / shared)
    (work / "prompt.py").write_text(py, encoding="utf-8")
    command(work, [sys.executable, "-E", "-s", "prompt.py"])
    (js,) = blocks("docs/TEST-SCREEN.md", "js")
    shutil.copytree(ROOT / "bindings/js", work / "node_modules/tidal-kit",
                    ignore=shutil.ignore_patterns("node_modules", "*.tgz"))
    (work / "prompt.mjs").write_text(js, encoding="utf-8")
    command(work, ["node", "prompt.mjs"])
    (inspection,) = blocks("docs/LAYOUT-INSPECTION.md", "js")
    if [inspection] != blocks("docs/LAYOUT-INSPECTION.ja.md", "js"):
        raise ValueError("Layout inspection JS examples differ across translations")
    (work / "inspection.mjs").write_text(inspection, encoding="utf-8")
    command(work, ["node", "inspection.mjs"])
    (review,) = [code for code in blocks("bindings/js/README.md", "js") if "ui.diffView(" in code]
    if review not in blocks("bindings/js/README.ja.md", "js"):
        raise ValueError("JS patch review examples differ across translations")
    (work / "review.mjs").write_text(review, encoding="utf-8")
    command(work, ["node", "review.mjs"], expected='{"path":"b/config.zig","line":12}')
    print("PASS Python and JS test screens, JS layout inspection and patch review")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--zig-only", action="store_true")
    options = parser.parse_args()
    try:
        with TemporaryDirectory(prefix="Tidal guides ") as folder:
            zig_docs(Path(folder))
            if not options.zig_only:
                native_docs(Path(folder), options.prefix.resolve())
    except subprocess.CalledProcessError as error:
        print(error.stdout.decode("utf-8", "replace"), file=sys.stderr)
        raise

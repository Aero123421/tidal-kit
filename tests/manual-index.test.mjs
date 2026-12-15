import assert from "node:assert/strict";
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { pathToFileURL } from "node:url";
import { indexManual, loadManual } from "../tools/manual/index.mjs";

test("raw sections preserve source lines and skip headings inside examples", () => {
  const lines = [
    "---", "name: test", "---", "", "# **Widgets**", "Intro.",
    "````md", "# Example", "```", "## Still in a fence", "~~~~", "````",
    "  ## [Draw](guide.md) with `pane.drawTo` ###", "  ~~~sh", "# one", "  ~~~~",
    "    ## Indented code", "### Colors", "\x1b[31mred\x1b[0m and \0blue",
  ];
  const { entries } = indexManual(new Map([["docs/guide.md", lines.join("\r\n")]]));
  assert.deepEqual(entries.map(e => [e.line, e.title]), [
    [5, "Widgets"], [13, "Draw with pane.drawTo"], [18, "Colors"],
  ]);
  assert.ok(entries.every(e => e.book === "Widgets" && e.file === "docs/guide.md" && e.lang === "en"));
  assert.equal(entries[0].text, lines.slice(4, 12).join("\n"));
  assert.equal(entries[1].text, lines.slice(12, 17).join("\n"));
  assert.equal(entries[2].text, "### Colors\nred and blue");
});

test("search is conjunctive, ranks headings and binding guides, and preserves API punctuation", () => {
  const { entries, search } = indexManual(new Map([
    ["docs/commands.md", "# Search an archive\n## Paths\nDraw an arc."],
    ["other.md", "# Ongoing widgets\nA slider and drawTo example.\n## Gradient\nA Rust example."],
    ["bindings/rust/README.md", "# Paint\n## Color scale\nUse Gradient::new()."],
    ["bindings/js/README.md", "# Charts\nSee pane.drawTo\n## drawTo\nPaint a pane."],
    ["bindings/go/README.md", "# Charts\n## Slider\nKeyboard control."],
    ["docs/README.md", "# Start\n## Index\nPick a section."],
    ["docs/API.md", "# Examples\n\n```zig\n// scatter\n```\n## Ctrl+C\nQuit."],
  ]));
  assert.equal(entries[0].file, "docs/README.md");
  assert.deepEqual(search("  \t "), entries);
  assert.equal(search("gradient")[0].title, "Gradient");
  assert.equal(search("arc")[0].title, "Paths");
  assert.equal(search("RUST gradient")[0].title, "Color scale");
  assert.equal(search("go slider").length, 1);
  assert.equal(search("go slider")[0].title, "Slider");
  assert.equal(search("zig scatter")[0].file, "docs/API.md");
  assert.equal(search("ts drawTo")[0].title, "drawTo");
  assert.equal(search("js/ts pane.drawTo").length, 1);
  assert.deepEqual(search("gradient:new"), []);
  assert.deepEqual(search("pane-drawTo"), []);
  assert.equal(search("ctrl+c")[0].title, "Ctrl+C");
  assert.deepEqual(search("ctrl c++"), []);
  assert.equal(search("gradient::new()")[0], entries.find(e => e.title === "Color scale"));
});

test("Unicode normalization and language hints work for Japanese and mixed-script guides", () => {
  const { search } = indexManual(new Map([
    ["docs/PAINTS.ja.md", "# Gradients\n画像\n## Color scale\nCafé"],
    ["docs/PAINTS.md", "# Gradients\n## Color scale\nCafé"],
    ["docs/IMAGES.md", "# 画像を表示する\nUTF-8\n## API\nパネル"],
    ["docs/PYTHON.md", "# Python\n端末で動くアプリを作ります。"],
  ]));
  assert.equal(search("画像")[0].title, "画像を表示する");
  assert.equal(search("ﾊﾟﾈﾙ")[0].lang, "ja");
  assert.equal(search("ＣＡＦＥ\u0301").length, 2);
  assert.equal(search("ja cafe\u0301")[0].file, "docs/PAINTS.ja.md");
  assert.equal(search("en café")[0].file, "docs/PAINTS.md");
  assert.equal(search("python")[0].lang, "ja");
  assert.deepEqual(search("ja en"), []);
});

test("local links resolve to the original section with numbered duplicate anchors", () => {
  const { entries, search, resolve } = indexManual(new Map([
    ["docs/README.md", "# Map\n## Quick link"],
    ["docs/Paint here.md", "# Paint\n## Ctrl+C\n## Ctrl+C\n## 日本語の見出し"],
    ["bindings/js/README.md", "# Code sample\n## `pick_many`"],
  ]));
  const from = entries[0];
  assert.equal(resolve(from, "#quick-link"), entries[1]);
  assert.equal(resolve(from, "./Paint%20here.md"), search("Paint")[0]);
  assert.equal(resolve(from, "Paint%20here.md#ctrlc-1"), search("ctrl+c")[1]);
  assert.equal(resolve(from, "Paint%20here.md#" + encodeURIComponent("日本語の見出し")), search("日本語")[0]);
  assert.equal(resolve(from, "../bindings/js/#pick_many"), search("pick_many")[0]);
  assert.equal(resolve(search("pick_many")[0], "../../docs/README.md"), from);
  for (const href of ["", null, "#missing", "%", "%2Fdocs/README.md", "../unlisted.md", "../../docs/README.md",
    "file:///docs/README.md", "https://example.org/README.md", "//docs/README.md", "README.md#missing"])
    assert.equal(resolve(from, href), null, href);
  assert.equal(resolve({ ...from }, "#quick-link"), null);
});

test("the loader skips unrelated trees and symlinks, including intermediate directories", {
  skip: process.platform === "win32",
}, async t => {
  const root = mkdtempSync(join(tmpdir(), "tidal-manual-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  for (const dir of ["tools/manual", "docs", "node_modules", "other/js"])
    mkdirSync(join(root, dir), { recursive: true });
  const index = join(root, "tools/manual/index.mjs");
  copyFileSync(new URL("../tools/manual/index.mjs", import.meta.url), index);
  writeFileSync(join(root, "docs/README.md"), "# Guide");
  writeFileSync(join(root, "node_modules/outside.md"), "# Ignored");
  writeFileSync(join(root, "other/js/README.md"), "# Ignored");
  symlinkSync("../node_modules/outside.md", join(root, "docs/alias.md"));
  symlinkSync("other", join(root, "bindings"));
  const fixture = await import(pathToFileURL(index));
  assert.deepEqual(fixture.loadManual().entries.map(e => e.file), ["docs/README.md"]);
});

test("the real manual exposes starter guides and cross-language API examples", () => {
  const { entries, search, resolve } = loadManual();
  assert.equal(entries[0].file, "docs/README.md");
  for (const file of ["README.md", "docs/PAINTS.md", "skills/tidal-kit/SKILL.md", "starter/README.md",
    ...["js", "go", "python", "rust", "solid", "react", "zig17"].map(name => "bindings/" + name + "/README.md")])
    assert.ok(entries.some(e => e.file === file), file);
  for (const query of ["python pick_many", "rust gradient", "zig scatter", "go slider", "ts drawTo", "画像", "TextArea"]) {
    const results = search(query);
    assert.ok(results.length && entries.includes(results[0]), query);
  }
  assert.equal(resolve(entries[0], "../README.md")?.file, "README.md");
});

test("Zig searches start with the source SDK unless the adapter is requested", () => {
  const { search } = loadManual();
  for (const query of ["zig", "zig projects", "zig 0.14.1"]) {
    const first = search(query)[0];
    assert.equal(first.file, "starter/README.md", query);
    assert.match(first.text, /zig build new -- my-app --template projects/);
  }
  for (const query of ["zig counter", "0.14.1 Zig counter"])
    assert.match(search(query)[0].text, /zig build new -- my-counter/, query);
  for (const query of ["zig17", "zig 0.17.1"]) {
    assert.equal(search(query)[0].file, "bindings/zig17/README.md", query);
    assert.match(search(query + " counter")[0].text, /cd bindings\/zig17\nzig build test/, query);
  }
  assert.ok(!search("zig17").some(entry => entry.file === "starter/README.md"));
  assert.equal(search("zig ja")[0].file, "docs/ZIG.md");
  assert.equal(search("zig scatter")[0].file, "docs/SCALES.md");
});

test("language searches distinguish a guide, its links and an example in the requested language", () => {
  const { search } = indexManual(new Map([
    ["docs/Actions.md", "# Layout in Python\nSee [show_panel](#show_panel) and [render](#render)."],
    ["docs/PYTHON.md", "# First app\n[show_panel](#show_panel) · [render](#render)"],
    ["docs/Both.md", "# Mixing languages\n~~~py\nshow_panel()\n~~~\n~~~js\nrender()\n~~~"],
    ["docs/Canvas.md", "# Draw a frame\n~~~python\nrender(show_panel())\n~~~"],
    ["docs/Widgets.md", "# Python widgets\n## show_panel\nAvailable in Python."],
  ]));
  assert.equal(search("python")[0].file, "docs/PYTHON.md");
  assert.equal(search("py render")[0].file, "docs/Canvas.md");
  assert.equal(search("js render")[0].file, "docs/Both.md");
  assert.equal(search("python render show_panel")[0].file, "docs/Canvas.md");
  assert.equal(search("python show_panel")[0].title, "show_panel");
});

test("SDK task searches surface examples ahead of guide links", () => {
  const { search } = loadManual();
  for (const [query, sample] of [
    ["zig charts", /```zig\n[\s\S]*?ui\.charts\./],
    ["js modal", /```js\n[\s\S]*?modal\(/],
    ["python pick_many", /```python\n[\s\S]*?pick_many\(/],
    ["go pick", /```go\n[\s\S]*?\.PickCLI\(/],
    ["go PickCLI", /```go\n[\s\S]*?\.PickCLI\(/],
    ["rust gradient", /```rust\n[\s\S]*?Gradient::/],
  ]) assert.match(search(query)[0].text, sample, query);
});

test("one command line outranks scattered mentions without merging separate examples", () => {
  const { search } = indexManual(new Map([
    ["tutorial.md", "# Run\n~~~console\n$ ./paint show desk --check image\n~~~"],
    ["tutorial.ja.md", "# 試す\n例は `./paint show desk --check image` です。"],
    ["paths.md", "# ./paint show --check\n~~~sh\n./paint show desk\n./paint test --check\n~~~"],
    ["api.md", "# paint show --check\n~~~js\n./paint show desk --check image\n~~~"],
    ["npm.md", "# Commands\n| `paint show --check` | Inspect |"],
  ]));
  for (const query of ["./paint show --check", "paint show desk --check", "en ./paint show --check"]) {
    const results = search(query);
    assert.equal(results[0].file, "tutorial.md", query);
    assert.ok(results.some(entry => entry.file === "paths.md"));
  }
  assert.equal(search("ja ./paint show --check")[0].file, "tutorial.ja.md");
  assert.ok(!search("./paint show --check").some(entry => entry.file === "npm.md"));
  assert.deepEqual(search("./paint show --missing"), []);
});

test("the bilingual manual finds checkout guides, binding examples and launcher commands", () => {
  const { search } = loadManual();
  for (const lang of ["en", "ja"]) {
    const file = stem => "docs/" + stem + (lang === "ja" ? ".ja.md" : ".md");
    for (const stem of ["PROJECT-CLI", "SHORTCUTS", "FLOW", "READABLE-LABELS", "APPROVALS", "GIT-REVIEW-STAGE"]) {
      const first = search(lang + " " + stem.replaceAll("-", " "))[0];
      assert.equal(first.file, file(stem));
      assert.equal(first.line, 1);
    }
    for (const [query, stem, sample] of [
      ["zig shortcuts", "SHORTCUTS", "ui.hints.Bindings"],
      ["python shortcuts", "SHORTCUTS", "keys = Shortcuts("],
      ["js shortcuts", "SHORTCUTS", "ui.shortcuts("],
      ["js flow", "FLOW", "ui.flow("],
      ["python flow", "FLOW", "plan = flow("],
      ["js readable labels", "READABLE-LABELS", "ui.drawExcerpt("],
      ["./tidal inspect --check", "PROJECT-CLI", "./tidal inspect viewer --check"],
      ["./tidal dev --fit", "PROJECT-CLI", "./tidal dev viewer --fit"],
      ["./tidal new go --template jobs", "PROJECT-CLI", "./tidal new go queue --template jobs"],
      ["node examples/approvals.mjs --events", "APPROVALS", "node examples/approvals.mjs --events"],
      ["python3 -I examples/git_review_stage.py --snapshot", "GIT-REVIEW-STAGE", "--snapshot 80 16"],
    ]) {
      const first = search(lang + " " + query)[0];
      assert.equal(first?.file, file(stem), query);
      assert.ok(first.text.includes(sample), lang + " " + query);
    }
  }
});

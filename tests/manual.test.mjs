import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { Tidal } from "../bindings/js/index.js";
import { TestScreen } from "../bindings/js/testing.js";
import { article } from "../tools/manual/article.mjs";
import { indexManual, loadManual } from "../tools/manual/index.mjs";
import { reader } from "../tools/manual/reader.mjs";

const catalog = indexManual(new Map([
  ["docs/README.md", "# Open the book\n\nUse [文書](pages.md#read) here.\n\n## Search\nFind another article here."],
  ["docs/pages.md", "# Pages\n\n## Read\nAn example. [Home](README.md).\n\n" +
    "```js\nconsole.log('code');\n```\n\n" + "sample ".repeat(360) + "\n\nend of prose"],
  ["docs/other.md", "# Appendix\nLink to [example](https://example.org) or [src](../src/name.zig)."],
]));
const program = fileURLToPath(new URL("../tools/help.mjs", import.meta.url));
const click = (screen, x, y) => screen.dispatch({
  type: "mouse", kind: "press", button: "left", x, y, ctrl: false, alt: false, shift: false,
});

async function open(t, term, width = 54, height = 13) {
  const app = reader(catalog, term);
  const screen = await TestScreen.create({ ...app, width, height });
  t.after(() => screen.close());
  const first = await screen.render();
  return { app, screen, first };
}

test("the installed manual lists, locates and returns real sections offline", () => {
  const cli = (...args) => spawnSync(process.execPath, [program, ...args], { encoding: "utf8", timeout: 10000 });
  const location = JSON.parse(cli("--json", "python", "pick_many").stdout)[0];
  assert.equal(location.file, "bindings/python/README.md");
  const listed = cli("python pick_many");
  assert.equal(listed.status, 0, listed.stderr);
  assert.ok(listed.stdout.startsWith(location.file + ":" + location.line + "\t" + location.title));
  const printed = cli("--print", "python", "pick_many");
  assert.match(printed.stdout, /```python\nfrom tidal import pick_many/);
  const screen = cli("--snapshot", "42", "12", "python", "pick_many");
  assert.equal(screen.status, 0, screen.stderr);
  assert.ok(screen.stdout.includes("from tidal import pick_many"));
  assert.doesNotMatch(listed.stdout + printed.stdout + screen.stdout, /\x1b/);
  const second = JSON.parse(cli("--json", "go", "TextArea").stdout)[1];
  const address = cli("--list", "go", "TextArea").stdout.split("\n")[1].split("\t")[0];
  assert.equal(address, second.file + ":" + second.line);
  assert.deepEqual(JSON.parse(cli("--json", address).stdout), [second]);
  const entry = loadManual().entries.find(e => e.file === second.file && e.line === second.line);
  assert.equal(cli("--print", address).stdout, entry.text + "\n");
  const fragment = "docs/DOCTOR.ja.md#問題の解決";
  assert.match(cli("--snapshot", "56", "12", fragment).stdout, /1 \/ 1[\s\S]*docs\/DOCTOR\.ja\.md:\d+/);
  assert.match(cli("--print", fragment).stdout, /^## 問題の解決\n/);
  const stale = cli("--print", "docs/DOCTOR.ja.md:999999");
  assert.equal(stale.status, 1);
  assert.equal(stale.stdout, "");
  const missing = cli("--json", "unlisted-test-token-671b");
  assert.equal(missing.status, 1);
  assert.equal(missing.stdout, "[]\n");
  for (const arg of ["--other", "\x1b[2J", "docs/DOCTOR.md:1\x1b[2J", "海".repeat(171)]) {
    const result = cli("--list", arg);
    assert.equal(result.status, 2);
    assert.equal(result.stdout, "");
    assert.doesNotMatch(result.stderr, /\x1b/);
  }
});

test("every bundled section has drawable spans and links into this catalog", async t => {
  const ui = await Tidal.create(52, 12);
  t.after(() => ui.destroy());
  const manual = loadManual(), entries = new Set(manual.entries);
  for (const entry of manual.entries) {
    assert.deepEqual(manual.search(entry.file + ":" + entry.line), [entry]);
    const { doc, links, paint } = article(ui, manual, entry, 50);
    try {
      assert.ok(doc.rows > 0, entry.file + ":" + entry.line);
      for (const link of links) assert.ok(entries.has(link.target));
      for (let first = 0; first < doc.rows; first += 12) {
        ui.clear();
        paint({ x: 1, y: 0, width: 50, height: 12 }, first);
      }
    } finally { doc.destroy(); }
  }
});

test("select a Japanese link by keyboard, return and click the second half of a glyph", async t => {
  const { screen, first } = await open(t);
  assert.equal(first.requestedFps, 0);
  assert.equal((await screen.render()).ansi.length, 0);
  screen.press("tab");
  assert.match((await screen.render()).text, /Enter → Read/);
  screen.press("enter");
  const result = await screen.render();
  assert.match(result.text, /docs\/pages\.md:3/);
  assert.match(result.text, /console.log\('code'\);/);
  screen.press("left");
  assert.equal((await screen.render()).text, first.text);
  const y = first.rows.findIndex(line => line.includes("文書"));
  const x = first.rows[y].indexOf("文書");
  click(screen, x + 1, y);
  assert.equal((await screen.render()).text, result.text);
  screen.press("escape");
  assert.equal((await screen.render()).text, first.text);
});

test("mixed-width resizing does not walk the reading position up a paragraph", async t => {
  const { screen } = await open(t, "Read");
  screen.press("page_down");
  screen.press("page_down");
  const section = await screen.render();
  assert.match(section.text, /sample sample/);
  for (const width of [112, 71, 28, 72, 88, 54]) {
    screen.resize(width, 13);
    const next = await screen.render();
    assert.match(next.text, /sample sample/);
    if (width === 54) assert.equal(next.text, section.text);
  }
  screen.press("end");
  assert.match((await screen.render()).text, /end of prose/);
  screen.press("home");
  assert.match((await screen.render()).text, /An example/);
});

test("typing a query, cancelling it and exporting always use the visible section", async t => {
  const { screen, first, app } = await open(t, "Open the book", 96, 24);
  screen.press("/");
  screen.paste("missing");
  assert.match((await screen.render()).text, /No results/);
  screen.press("escape");
  assert.equal((await screen.render()).text, first.text);
  screen.paste("Read\nexample");
  screen.press("enter");
  await screen.render();
  screen.press("p");
  assert.equal(screen.stopped, true);
  assert.equal(app.picked.title, "Read");
  assert.ok(app.picked.text.includes("```js"));
});

test("blur, hidden screens, rejected queries and stale pointer input cannot print or open a result", async t => {
  const { app, screen, first } = await open(t);
  const linkRow = first.rows.findIndex(line => line.includes("文書"));
  screen.press("down");
  click(screen, 7, linkRow);
  const next = await screen.render();
  assert.match(next.text, /Find another article/);
  screen.dispatch({ type: "focus", focused: false });
  screen.press("p");
  screen.dispatch({ type: "focus", focused: true });
  screen.resize(27, 6);
  screen.press("p");
  assert.match((await screen.render()).text, /28 x 7/);
  screen.press("p");
  screen.resize(54, 13);
  await screen.render();
  screen.paste("open", true);
  screen.press("enter");
  assert.match((await screen.render()).text, /Rejected/);
  assert.equal(app.picked, undefined);
  screen.press("escape");
  assert.equal((await screen.render()).text, next.text);
});

test("links to a website or source file never become interactive", async t => {
  const { screen, first } = await open(t, "appendix");
  assert.match(first.text, /Link to example or src/);
  screen.press("tab");
  screen.press("enter");
  assert.equal((await screen.render()).text, first.text);
});

test("reflow follows a full-width spelling of a match until the reader scrolls", async t => {
  const app = reader(loadManual(), "python ｐｉｃｋ＿ｍａｎｙ");
  const screen = await TestScreen.create({ ...app, width: 145, height: 23 });
  t.after(() => screen.close());
  const first = await screen.render();
  assert.match(first.text, /from tidal import pick_many/);
  screen.resize(28, 7);
  assert.match((await screen.render()).text, /pick_many/);
  screen.resize(145, 23);
  assert.equal((await screen.render()).text, first.text);
  screen.resize(28, 7);
  await screen.render();
  screen.press("home");
  assert.doesNotMatch((await screen.render()).text, /pick_many/);
  screen.resize(31, 8);
  assert.doesNotMatch((await screen.render()).text, /pick_many/);
});

test("batched wheel input scrolls every tick and clamped navigation preserves the page", async t => {
  const { screen } = await open(t, "Read", 96, 12);
  const wheel = (x, button) => screen.dispatch({ type: "mouse", kind: "press", button, x, y: 6 });
  for (let i = 0; i < 3; i++) wheel(66, "wheel_down");
  const after = await screen.render();
  assert.match(after.text, /10–17/);
  screen.press("up");
  wheel(5, "wheel_up");
  assert.equal((await screen.render()).text, after.text);
  screen.press("home");
  for (let i = 0; i < 3; i++) {
    wheel(66, "wheel_down");
    await screen.render();
  }
  assert.equal((await screen.render()).text, after.text);
});

test("cancel restores a link, including after positioning the query caret with the mouse", async t => {
  const { screen } = await open(t, "Open the book", 96, 24);
  screen.press("tab");
  const before = await screen.render();
  screen.press("/");
  await screen.render();
  click(screen, 18, 0);
  screen.press("x");
  assert.match((await screen.render()).text, /Openx the book/);
  screen.press("escape");
  assert.equal((await screen.render()).text, before.text);
  screen.press("enter");
  assert.match((await screen.render()).text, /docs\/pages\.md:3/);
});

test("normalizing a valid compatibility spelling can exceed the document query limit", async t => {
  const term = "㍍".repeat(120);
  const manual = indexManual(new Map([["units.md", "# Length\n" + term.normalize("NFKC")]]));
  const screen = await TestScreen.create({ ...reader(manual, term), width: 60, height: 10 });
  t.after(() => screen.close());
  assert.match((await screen.render()).text, /Length/);
});

test("exact locations cannot fall back to a mention or a nearby heading", () => {
  const file = "docs/手順  書.md";
  const { entries, search } = indexManual(new Map([
    [file, "# 見出し\r\n\r\n## 同じ\r\n前\r\n## 同じ\r\n後"],
    ["README.md", "# Links\n" + file + ":4 " + file + "#missing unlisted.md:1 docs/a.md#other"],
  ]));
  const second = entries.find(e => e.line === 5);
  for (const query of [file + ":5", file + "#同じ-1", "docs/手順%20%20書.md#" + encodeURIComponent("同じ-1")]) {
    assert.deepEqual(search(query), [second]);
    assert.equal(search(query)[0], second);
  }
  for (const tail of [":0", ":-5", ":4", ":5x", ":5.0", ":999999999999999999", "#", "#missing", "#%ff", "#同じ%00"])
    assert.deepEqual(search(file + tail), [], tail);
  for (const query of ["unlisted.md:1", "docs/a.md#other", "readme.md:1", "../README.md:1", "/README.md#links",
    "file:///README.md#links", "https://example.org/README.md#links", "README.md:1\x1b[2J"])
    assert.deepEqual(search(query), [], query);
  assert.equal(search("Links docs/a.md#other")[0].file, "README.md");
});

test("pasting a location opens the heading even when the same location appears below the fold", async t => {
  const path = "docs/手順  書.md";
  const manual = indexManual(new Map([[path, "# Home\n## 戻る\nFirst\n## 戻る\nSecond\n" +
    "body\n".repeat(60) + path + ":4\n" + path + "#戻る-1"]]));
  const app = reader(manual);
  const screen = await TestScreen.create({ ...app, width: 60, height: 10 });
  t.after(() => screen.close());
  await screen.render();
  for (const location of [path + ":4", path + "#戻る-1"]) {
    screen.paste(location + "\r\n");
    screen.press("enter");
    assert.match((await screen.render()).text, /Second/);
    screen.paste(path + ":3");
    screen.press("enter");
    assert.match((await screen.render()).text, /No results/);
    screen.press("escape");
    assert.match((await screen.render()).text, /Second/);
  }
  screen.press("p");
  assert.equal(app.picked, manual.entries[2]);
});

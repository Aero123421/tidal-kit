import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { TestScreen } from "../bindings/js/testing.js";
import { catalog, reference } from "../examples/reference.mjs";

const book = catalog();
const program = fileURLToPath(new URL("../examples/reference.mjs", import.meta.url));
const press = (screen, x, y, extra) => screen.dispatch({
  type: "mouse", kind: "press", button: "left", x, y, ctrl: false, shift: false, alt: false, ...extra,
});

async function open(t, initial, options) {
  const app = reference(book, initial);
  const screen = await TestScreen.create({ ...app, width: 96, height: 24, ...options });
  t.after(() => screen.close());
  const frame = await screen.render();
  return { screen, frame, app };
}

test("a background paste or Enter cannot change or print a signature", async t => {
  const { screen, app } = await open(t);
  screen.dispatch({ type: "focus", focused: false });
  screen.press("enter");
  screen.paste("tidal_create");
  screen.press("down");
  assert.equal(screen.stopped, false);
  assert.equal(app.accepted, undefined);
  screen.dispatch({ type: "focus", focused: true });
  screen.press("enter");
  assert.ok(screen.stopped);
  assert.match(app.accepted, /tidal_document_find\(/);
});

test("the index covers each ABI function once, with correct source locations and tags", () => {
  const baseline = readFileSync(new URL("./compat.c", import.meta.url), "utf8");
  const names = [...baseline.matchAll(/^(?:NATIVE_)?API\((tidal_\w+),/gm)].map(m => m[1]);
  assert.deepEqual(book.entries.map(e => e.name).sort(), names.sort());
  const headers = new Map();
  const bytes = Buffer.from(book.text);
  for (const [i, entry] of book.entries.entries()) {
    const { start, end, file, line, name, finish, signature } = entry;
    if (!headers.has(file)) headers.set(file,
      readFileSync(new URL("../include/" + file, import.meta.url), "utf8").split(/\r?\n/));
    const raw = headers.get(file).slice(line - 1).join("\n").split(";")[0];
    assert.equal(raw.replace(/\s+/g, " ") + ";", signature);
    assert.equal(bytes.toString("utf8", start, end), name);
    assert.equal(bytes.toString("utf8", finish - Buffer.byteLength(signature), finish), signature);
    const link = book.spans.find(s => s.tag === i + 1);
    assert.equal(link.start, start);
    assert.equal(link.end, end);
  }
});

test("abbreviated layouts keep the selected symbol and restore the page after repeated resizes", async t => {
  const { screen, frame } = await open(t);
  assert.match(frame.text, /include\/tidal\.h:\d+/);
  screen.resize(37, 10);
  const narrow = await screen.render();
  assert.match(narrow.rows[0], /tidal_document_find/);
  assert.match(narrow.rows[3], /uint32_t tidal_document_find/);
  assert.match(narrow.text, /capacity\);/);
  for (const [w, h] of [[28, 6], [29, 7], [75, 14], [76, 9], [166, 18]]) {
    screen.resize(w, h);
    const f = await screen.render();
    assert.ok(f.rows.slice(3, -1).some(line => line.includes("tidal_document_find")));
    assert.ok(f.rows.every(line => line.length === w));
  }
  screen.resize(96, 24);
  assert.equal((await screen.render()).text, frame.text);
  screen.press("page_down");
  const moved = await screen.render();
  assert.notEqual(moved.text, frame.text);
  for (const w of [55, 120, 45, 68, 28, 96]) {
    screen.resize(w, 24);
    await screen.render();
  }
  assert.equal((await screen.render()).text, moved.text);
  screen.resize(12, 2);
  assert.match((await screen.render()).text, /28 x 6/);
  screen.press("escape");
  assert.ok(screen.stopped);
});

test("folded search, keyboard selection and document links route to the chosen declaration", async t => {
  const { screen, app } = await open(t, "tidal_version");
  screen.press("/");
  screen.paste("TRACE\n");
  press(screen, 2, 5); // old sidebar, before repaint
  const total = book.entries.filter(e => e.name.includes("trace")).length;
  assert.ok((await screen.render()).rows[0].endsWith("1 / " + total + " "));
  screen.press("down");
  screen.press("enter");
  const { rows } = await screen.render();
  assert.match(rows[1], /tidal_trace_hit/);
  const y = rows.findIndex((s, i) => i >= 3 && s.includes("tidal_trace_band("));
  assert.ok(y > 0);
  const x = rows[y].indexOf("tidal_trace_band") + 4;
  press(screen, x, y, { cancelled: true });
  assert.match((await screen.render()).rows[1], /tidal_trace_hit/);
  press(screen, x, y);
  assert.match((await screen.render()).rows[1], /tidal_trace_band/);
  screen.press("enter");
  assert.ok(screen.stopped);
  assert.equal(app.accepted, book.entries.find(e => e.name === "tidal_trace_band").signature);
});

test("invalid input never prints the stale selection, empty results recover and repeated hits deduplicate", async t => {
  const { screen, app } = await open(t, undefined, { mode: "mono" });
  for (const [value, truncated] of [["tidal", true], ["海".repeat(43), false]]) {
    screen.paste(value, truncated);
    assert.match((await screen.render()).text, /Input rejected/);
    screen.press("enter");
    screen.press("enter");
    assert.equal(screen.stopped, false);
    screen.press("escape");
  }
  screen.paste("海辺");
  screen.press("down");
  screen.press("enter");
  screen.press("enter");
  assert.match((await screen.render()).text, /No match/);
  screen.press("escape");
  screen.paste("_");
  assert.ok((await screen.render()).rows[0].includes("/ " + book.entries.length));
  screen.press("escape");
  screen.press("q");
  assert.ok(screen.stopped);
  assert.equal(app.accepted, undefined);
});

test("print and snapshot work with no tty and keep diagnostics off stdout", () => {
  const run = (...args) => spawnSync(process.execPath, [program, ...args], { encoding: "utf8", timeout: 8000 });
  const fn = book.entries.at(-1);
  const printed = run("--print", fn.name);
  assert.equal(printed.status, 0);
  assert.equal(printed.stdout, fn.signature + "\n");
  assert.equal(printed.stderr, "");
  const frame = run("--snapshot", "96", "24", fn.name);
  assert.equal(frame.status, 0);
  assert.ok(frame.stdout.includes(fn.name));
  assert.equal(frame.stdout.split("\n").length, 25);
  assert.ok(!frame.stdout.includes("\x1b"));
  for (const args of [["--print", "missing_fn"], ["--snapshot", "4", "-1"]]) {
    const invalid = run(...args);
    assert.equal(invalid.status, 1);
    assert.equal(invalid.stdout, "");
    assert.match(invalid.stderr, /^reference: /);
  }
});

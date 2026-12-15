import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Tidal } from "tidal-kit";

async function screen(t) {
  const ui = await Tidal.create(32, 4);
  t.after(() => ui.destroy());
  return ui;
}

test("excerpt turns a find result into a one-line preview with cell-based highlighting", async t => {
  const ui = await screen(t);
  const label = "海\r\nabc\tDEF\rx\nz";
  const hit = ui.find(label, "AbC");
  assert.deepEqual(hit, { start: 5, end: 8 });
  ui.render();
  const row = ui.excerpt(label, hit);
  assert.deepEqual(row, {
    start: 0, end: Buffer.byteLength(label), hitStart: 5, hitEnd: 8,
    highlightStart: 3, highlightEnd: 6, cells: 14, leading: false, trailing: false, fullHit: true,
    before: "海\r\n", match: "abc", after: "\tDEF\rx\nz", text: "海↵abc⇥DEF↵x↵z",
  });
  assert.deepEqual(ui.excerpt(Buffer.from(label), hit), row);
  assert.equal(ui.render().length, 0);
  assert.equal(ui.text(0, 0, row.text), row.cells);
  ui.restyle({ x: row.highlightStart, y: 0, width: row.highlightEnd - row.highlightStart,
    height: 1, add: Attr.bold });
  for (let x = 0; x < row.cells; x++)
    assert.equal(!!(ui.cellAt(x, 0).attrs & Attr.bold), x >= 3 && x < 6);
});

test("excerpt expands partial matches across graphemes, CRLF and multi-glyph clusters", async t => {
  const ui = await screen(t);
  for (const [cluster, query] of [["\r\n", "\n"], ["👩🏽‍💻", "💻"], ["क्षि", "ष"],
    ["e\u0301", "\u0301"], ["🇯🇵", "🇵"], ["\ufeff", "\ufeff"]]) {
    const label = "\ufeff前" + cluster + "後";
    const hit = cluster === "\ufeff" ? { start: 6, end: 9 } : ui.find(label, query);
    const row = ui.excerpt(label, hit);
    assert.equal(row.before, "\ufeff前");
    assert.equal(row.match, cluster);
    assert.equal(row.after, "後");
    assert.equal(row.hitStart, 6);
    assert.equal(row.hitEnd, 6 + Buffer.byteLength(cluster));
    assert.equal(row.highlightStart, 3);
    assert.equal(row.highlightEnd, row.cells - 2);
    assert.equal(ui.measure(row.text), row.cells);
  }
});

test("excerpt uses region width and highlights only a marker if the first cluster cannot fit", async t => {
  const ui = await screen(t);
  const label = "x海end", hit = ui.find(label, "海");
  for (const width of [0, 1]) {
    assert.deepEqual(ui.region({ width }).excerpt(label, hit), {
      start: 1, end: 1, hitStart: 1, hitEnd: 1, highlightStart: 0, highlightEnd: width,
      cells: width, leading: false, trailing: !!width, fullHit: false,
      before: "", match: "", after: "", text: width ? "…" : "",
    });
  }
  assert.equal(ui.excerpt(label, hit, 2).text, "海");
  const long = "e" + "\u0301".repeat(8192);
  assert.equal(ui.excerpt(long, ui.find(long, "e"), 16).text, "…");
});

test("excerpt gives a match priority over context, then omission markers", async t => {
  const ui = await screen(t);
  const label = "abcDEFghi", hit = ui.find(label, "def");
  assert.deepEqual(ui.excerpt(label, hit, 7), {
    start: 2, end: 7, hitStart: 3, hitEnd: 6, highlightStart: 2, highlightEnd: 5,
    cells: 7, leading: true, trailing: true, fullHit: true,
    before: "c", match: "DEF", after: "g", text: "…cDEFg…",
  });
  for (const [limit, text] of [[6, "…cDEF…"], [5, "…DEF…"], [4, "…DEF"], [3, "DEF"], [2, "DE"]])
    assert.equal(ui.excerpt(label, hit, limit).text, text);
  assert.deepEqual(ui.excerpt("a東京b", { start: 1, end: 7 }, 3), {
    start: 1, end: 4, hitStart: 1, hitEnd: 4, highlightStart: 0, highlightEnd: 2,
    cells: 3, leading: false, trailing: true, fullHit: false,
    before: "", match: "東", after: "", text: "東…",
  });
});

test("excerpt counts controls separately from a following standalone mark", async t => {
  const ui = await screen(t);
  for (const control of ["\r", "\n", "\r\n", "\t"]) {
    const label = control + "\u0301a";
    const row = ui.excerpt(label, ui.find(label, "a"));
    const marker = control === "\t" ? "⇥" : "↵";
    assert.equal(row.text, marker + "\u0301a");
    assert.equal(row.before, control + "\u0301");
    // Separate draws keep the mark from joining the marker.
    const x = ui.text(0, 0, marker);
    assert.equal(x + ui.text(x, 0, row.before.slice(control.length)), row.highlightStart);
    assert.equal(row.highlightStart + ui.text(row.highlightStart, 0, row.match), row.cells);
    assert.equal(ui.cellAt(row.highlightStart, 0).text, "a");
  }
});

test("excerpt checks UTF-8 boundaries, sizes, ranges and screen lifetime before borrowing scratch", async t => {
  const ui = await screen(t), pane = ui.region();
  const hit = { start: 0, end: 3 };
  for (const [start, end] of [[0, 0], [0, 1], [1, 3], [3, 0], [0, 4], [-1, 3], [0, 1.5], [0, "3"]])
    assert.throws(() => ui.excerpt("海", { start, end }), RangeError);
  for (const bad of [-1, 8193, null, "2", NaN])
    assert.throws(() => ui.excerpt("海", hit, bad), RangeError);
  for (const bad of ["海\udfff", Uint8Array.of(97, 98, 99, 255), "海" + "x".repeat((1 << 20) - 2)])
    assert.throws(() => ui.excerpt(bad, hit), RangeError);
  assert.throws(() => ui.excerpt("abc", null), TypeError);
  assert.throws(() => ui.excerpt({}, hit), TypeError);
  assert.equal(ui.excerpt("海" + "x".repeat((1 << 20) - 3), hit, 8192).cells, 8192);
  assert.throws(() => pane.excerpt("海", { get start() { ui.destroy(); return 0; }, end: 3 }), /closed/);
});

test("older Wasm modules can still find hits without excerpt support", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_excerpt: undefined, tidal_draw_excerpt: undefined } };
  });
  const ui = await screen(t);
  const hit = ui.find("海", "海");
  assert.deepEqual(hit, { start: 0, end: 3 });
  assert.throws(() => ui.excerpt("海", hit), /matching/);
  assert.throws(() => ui.drawExcerpt("海", hit), /matching/);
});

test("drawExcerpt keeps control symbols and synthetic ellipses separate from isolated marks", async t => {
  const ui = await screen(t);
  const label = "abc\r\n\u0301x", hit = ui.find(label, "x");
  const normal = { fg: 0x123456, bg: 0xabcdef, attrs: Attr.italic };
  for (const [y, width, marker] of [[0, 3, "…"], [1, 6, "↵"]]) {
    const row = ui.drawExcerpt(label, hit, { ...normal, y, width });
    assert.deepEqual(row, ui.excerpt(label, hit, width));
    const x = row.highlightStart;
    assert.deepEqual(ui.cellAt(x - 2, y), { ...normal, text: marker, width: 1 });
    assert.equal(ui.cellAt(x - 1, y).width, 1);
    assert.deepEqual(ui.cellAt(x, y), { text: "x", width: 1, fg: normal.bg, bg: normal.fg,
      attrs: Attr.italic | Attr.bold });
  }
});

test("drawExcerpt clips to a nested region, honors styles and leaves padding untouched", async t => {
  const ui = await screen(t);
  ui.fill(0, 0, ui.width, ui.height, ".");
  const pane = ui.region({ x: 1, width: 12 }).region({ x: 2, y: 1, width: 6 });
  const label = Buffer.from("a東京b"), hit = pane.find(label, "東京");
  const highlight = { fg: 0xabcdef, bg: 0x123456, attrs: 0 };
  const row = pane.drawExcerpt(label, hit, { x: 3, width: 20, attrs: Attr.italic, highlight });
  assert.deepEqual(row, pane.excerpt(label, hit, 3));
  assert.deepEqual(ui.cellAt(6, 1), { text: "東", width: 2, ...highlight });
  assert.equal(ui.cellAt(8, 1).text, "…");
  assert.equal(ui.cellAt(8, 1).attrs, Attr.italic);
  assert.equal(ui.cellAt(9, 1).text, ".");
  assert.equal(ui.cellAt(6, 2).text, ".");
  pane.drawExcerpt(label, hit, { width: 1, highlight });
  assert.deepEqual(pane.cellAt(0, 0), { text: "…", width: 1, ...highlight });
  pane.drawExcerpt("a", { start: 0, end: 1 }, { y: 1 });
  assert.equal(pane.cellAt(1, 1).text, ".");
  assert.deepEqual(pane.drawExcerpt(label, hit, { height: 0 }), ui.excerpt(label, hit, 0));
  assert.deepEqual(pane.cellAt(0, 0), { text: "…", width: 1, ...highlight });
});

test("drawExcerpt rejects invalid input before touching the grid and handles reentrant styles", async t => {
  const ui = await screen(t);
  const label = "海", hit = ui.find(label, label);
  ui.render();
  for (const bad of [{ fg: -1 }, { attrs: 64 }, { highlight: { attrs: 70 } }, { highlight: { bg: null } }])
    assert.throws(() => ui.drawExcerpt(label, hit, bad), RangeError);
  assert.throws(() => ui.drawExcerpt(label, hit, { highlight: true }), TypeError);
  assert.throws(() => ui.drawExcerpt(label, { start: 1, end: 3 }), RangeError);
  assert.throws(() => ui.drawExcerpt(Uint8Array.of(255), { start: 0, end: 1 }), RangeError);
  assert.equal(ui.render().length, 0);
  ui.drawExcerpt(label, hit, { highlight: { get fg() { ui.measure("x".repeat(4096)); return 42; } } });
  assert.equal(ui.cellAt(0, 0).fg, 42);
  assert.throws(() => ui.drawExcerpt(label, hit, { highlight: { get fg() { ui.destroy(); return 0; } } }), /closed/);
});

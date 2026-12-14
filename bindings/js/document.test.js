import test from "node:test";
import assert from "node:assert/strict";
import { Attr, TextDocument, Tidal, view } from "tidal-kit";

async function screen(t, width = 20, height = 4) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  return ui;
}

// Byte spans: 海 0..3, é 3..6, 👩‍💻 6..17, CRLF 17..19, OK 19..21, LF 21..22.
const text = "海e\u0301👩‍💻\r\nOK\n";

test("document maps UTF-8 bytes to terminal cells and expands selections to whole glyphs", async t => {
  const ui = await screen(t);
  const doc = ui.document(text, 5, { wrap: "glyph" });
  assert.ok(doc instanceof TextDocument);
  assert.equal(doc.text, text);
  assert.equal(doc.byteLength, 22);
  assert.equal(doc.rows, 2);
  assert.deepEqual(doc.row(0), { start: 0, end: 17, next: 19 });
  assert.deepEqual(doc.row(1), { start: 19, end: 21, next: 22 });
  assert.equal(doc.row(2), null);
  assert.deepEqual(doc.locate(4), { row: 0, column: 2 });
  assert.deepEqual(doc.locate(13), { row: 0, column: 3 });
  assert.deepEqual(doc.locate(18), { row: 0, column: 5 });
  assert.deepEqual(doc.locate(22), { row: 1, column: 2 });
  for (const col of [0, 1]) assert.deepEqual(doc.hit(col, 0), { start: 0, end: 3, tag: 0 });
  for (const col of [3, 4]) assert.deepEqual(doc.hit(col, 0), { start: 6, end: 17, tag: 0 });
  assert.equal(doc.hit(2, 1), null);
  assert.equal(doc.hit(0, 2), null);
  assert.deepEqual(doc.selection(13, 4), { start: 3, end: 17 });
  assert.deepEqual(doc.selection(13, 13), { start: 6, end: 6 });
  assert.equal(doc.selectedText(4, 13), "é👩‍💻");
  assert.equal(doc.selectedText(18, 17), "\r\n");
  assert.equal(doc.selectedText(19, 18), "\r\n");
  assert.equal(doc.selectedText(18, 18), "");
});

test("prose measurement, drawing and indexed rows agree on mixed-script breaks", async t => {
  const ui = await screen(t, 8, 3);
  const wrap = "prose";
  for (const [value, width, lines] of [
    ["海辺。明日", 4, ["海", "辺。", "明日"]],
    ["海「空」へ", 6, ["海", "「空」", "へ"]],
    ["東京からGoへ", 6, ["東京か", "らGoへ"]],
    ["手順 CLIを開く", 8, ["手順 CLI", "を開く"]],
    ["次のページ", 5, ["次の", "ペー", "ジ"]],
    ["a   b", 3, ["a", "b"]],
  ]) {
    const pane = ui.region({ width });
    assert.equal(pane.wrappedHeight(value, width, { wrap }), lines.length);
    assert.equal(ui.wrappedHeight(value, width, { maxRows: 1, wrap }), 1);
    ui.clear();
    assert.equal(pane.wrappedText(value, { wrap }), lines.length);
    const snapshot = ui.snapshot();
    assert.deepEqual(snapshot.trimEnd().split("\n").map(s => s.trimEnd()), lines);
    const doc = ui.document(value, width, { wrap });
    assert.equal(doc.wrap, wrap);
    assert.equal(doc.rows, lines.length);
    ui.clear();
    assert.equal(doc.draw(pane), lines.length);
    assert.equal(ui.snapshot(), snapshot);
    doc.destroy();
  }
});

test("prose reflow preserves byte tags and keeps read-only defaults distinct from the editor", async t => {
  const ui = await screen(t, 4, 1), value = "海辺。明日";
  const doc = ui.document(value);
  assert.equal(doc.wrap, "word");
  assert.equal(doc.row(0).end, 6);
  doc.setSpans([{ start: 6, end: 9, tag: 17 }]);
  assert.equal(doc.reflow(4, { wrap: "prose" }), 3);
  assert.deepEqual(doc.row(1), { start: 3, end: 9, next: 9 });
  assert.deepEqual(doc.locate(6), { row: 1, column: 2 });
  assert.deepEqual(doc.hit(3, 1), { start: 6, end: 9, tag: 17 });
  assert.equal(ui.wrappedText(value, { offset: 1, wrap: doc.wrap }), 1);
  assert.equal(ui.snapshot(), "辺。");
  doc.reflow(8);
  assert.equal(doc.wrap, "prose");
  for (const wrap of [null, 3, "Prose"]) {
    assert.throws(() => doc.reflow(4, { wrap }), RangeError);
    assert.throws(() => ui.wrappedHeight(value, 4, { wrap }), RangeError);
    assert.throws(() => ui.wrappedText(value, { wrap }), RangeError);
  }
  assert.equal(doc.width, 8);
  assert.equal(doc.wrap, "prose");
});

test("reflow keeps byte positions and styles, width zero hides the layout only", async t => {
  const ui = await screen(t, 1);
  const doc = ui.document("a   b");
  doc.setSpans([{ start: 4, end: 5, tag: 7 }]);
  assert.deepEqual([doc.width, doc.wrap, doc.rows], [1, "word", 2]);
  assert.deepEqual(doc.row(0), { start: 0, end: 1, next: 4 });
  assert.deepEqual(doc.locate(2), { row: 0, column: 1 });
  assert.equal(doc.reflow(0), 0);
  for (const hidden of [doc, ui.document("")]) {
    assert.equal(hidden.rows, 0);
    assert.equal(hidden.hit(0, 0), null);
    assert.equal(hidden.locate(0), null);
    assert.equal(hidden.row(0), null);
    assert.equal(hidden.draw(ui), 0);
  }
  assert.equal(doc.selectedText(0, 5), "a   b");
  assert.deepEqual(doc.find("B"), [{ start: 4, end: 5 }]);
  assert.equal(doc.reflow(3, { wrap: "glyph" }), 2);
  assert.deepEqual(doc.row(0), { start: 0, end: 3, next: 3 });
  assert.equal(doc.reflow(2), 3);
  assert.equal(doc.wrap, "glyph");
  assert.equal(doc.hit(0, 2).tag, 7);
  for (const wrap of ["word", "glyph", "prose"]) {
    const narrow = ui.document("海\r\n", 1, { wrap });
    assert.equal(narrow.rows, 1);
    assert.equal(narrow.draw(ui), 1);
    assert.equal(ui.cellAt(0, 0).text, "…");
    assert.deepEqual(narrow.hit(0, 0), { start: 0, end: 3, tag: 0 });
  }
});

test("spans, highlights and action tags share glyphs while nested drawing clips without reflow", async t => {
  const ui = await screen(t, 12, 5), doc = ui.document(text, 5);
  const pane = ui.region({ x: 2, y: 1, width: 9, height: 3 }).region({ x: 1, width: 6 });
  const base = { fg: 0x112233, bg: 0x445566, attrs: Attr.bold };
  const link = { fg: 0xabcabc, bg: 0x202020, attrs: Attr.underline };
  const mark = { fg: 0, bg: 0xffcc44, attrs: Attr.italic };
  const spans = [
    { start: 3, end: 4, ...link, tag: 0xffffffff },
    { start: 4, end: 6, ...base, tag: 2 },
    { start: 10, end: 13, ...link, tag: 9 },
  ];
  doc.setSpans(spans);
  spans[0].tag = 5;
  ui.fill(0, 0, ui.width, ui.height, ".");
  assert.equal(doc.draw(pane, { ...base, x: 1, y: 1 }), 2);
  assert.deepEqual(ui.cellAt(4, 2), { text: "海", width: 2, ...base });
  assert.deepEqual(ui.cellAt(6, 2), { text: "é", width: 1, ...link });
  assert.deepEqual(ui.cellAt(7, 2), { text: "👩‍💻", width: 2, ...link });
  assert.equal(ui.cellAt(9, 2).text, ".");
  assert.deepEqual(doc.hit(2, 0), { start: 3, end: 6, tag: 0xffffffff });
  const highlight = { start: 4, end: 10, ...mark, tag: 12 };
  doc.draw(pane, { ...base, x: 1, y: 1, highlight });
  assert.deepEqual(ui.cellAt(6, 2), { text: "é", width: 1, ...mark });
  assert.deepEqual(ui.cellAt(7, 2), { text: "👩‍💻", width: 2, ...mark });
  assert.equal(doc.hit(4, 0).tag, 9);
  doc.draw(pane, { x: 1, y: 1, highlight: { start: 4, end: 4 } });
  assert.equal(ui.cellAt(6, 2).fg, link.fg);
  assert.equal(doc.draw(pane, { ...base, first: 1, width: 1, highlight: doc.find("o")[0] }), 1);
  assert.equal(pane.cellAt(0, 0).fg, base.bg);
  assert.equal(pane.cellAt(1, 0).text, ".");
  assert.equal(doc.draw(pane, { first: 0xffffffff }), 0);
  doc.setSpans([]);
  assert.equal(doc.hit(4, 0).tag, 0);
  ui.draw(view(doc, base));
  assert.deepEqual(ui.cellAt(2, 0), { text: "é", width: 1, ...base });
});

test("search keeps exact non-overlapping byte ranges and supports bounded continuation", async t => {
  const ui = await screen(t), doc = ui.document(text);
  assert.deepEqual(doc.find("\u0301"), [{ start: 4, end: 6 }]);
  assert.deepEqual(doc.find("💻"), [{ start: 13, end: 17 }]);
  assert.deepEqual(doc.find("É"), []);
  assert.deepEqual(doc.find("ok"), [{ start: 19, end: 21 }]);
  assert.deepEqual(doc.find(""), []);
  const many = ui.document("Éé" + "a".repeat(8196));
  assert.deepEqual(many.find("é"), [{ start: 0, end: 2 }, { start: 2, end: 4 }]);
  assert.deepEqual(many.find("é", { limit: 0 }), []);
  const page = many.find("aa");
  assert.equal(page.length, 4096);
  assert.deepEqual(page[1], { start: 6, end: 8 });
  assert.deepEqual(many.find("AA", { start: page.at(-1).end, limit: 1 }), [{ start: 8196, end: 8198 }]);
  assert.deepEqual(many.find("a".repeat(512), { limit: 1 }), [{ start: 4, end: 516 }]);
});

test("invalid offsets, styles, dimensions and query limits preserve the layout and screen", async t => {
  const ui = await screen(t), other = await screen(t);
  const doc = ui.document(text, 5);
  const link = { start: 0, end: 3, tag: 3 };
  doc.setSpans([link]);
  doc.draw(ui);
  ui.render();
  for (const bad of ["\ud800", "x\udfff", "a".repeat(1048577), "水".repeat(350000)])
    assert.throws(() => ui.document(bad), RangeError);
  assert.throws(() => ui.document(3), TypeError);
  assert.throws(() => new TextDocument(), /ui.document/);
  assert.throws(() => doc.draw(other), /original screen/);
  assert.throws(() => doc.draw(other.region()), /original screen/);
  for (const call of [
    () => doc.reflow(8193), () => doc.reflow(3, { wrap: "words" }),
    () => doc.row(-1), () => doc.hit(2 ** 32, 0), () => doc.locate(1),
    () => doc.locate(23), () => doc.selection(0, 7), () => doc.selectedText(5, 6),
    () => doc.find("X", { start: 1 }), () => doc.find("a", { limit: 4097 }),
    () => doc.find("\ud800"), () => doc.find("é".repeat(257)),
    () => doc.draw(ui, { first: -1 }), () => doc.draw(ui, { attrs: 64 }),
    () => doc.setSpans([link, link]), () => doc.setSpans([link, { start: 3, end: 3 }]),
    () => doc.setSpans(new Array(65537)),
  ]) assert.throws(call, RangeError);
  for (const bad of [{ start: 1 }, { end: 2 }, { start: 4 }, { end: 23 }, { fg: 0x1000000 },
    { bg: -1 }, { attrs: 64 }, { tag: 2 ** 32 }, { tag: 0.1 }]) {
    const span = { ...link, ...bad };
    assert.throws(() => doc.setSpans([span]), RangeError);
    assert.throws(() => doc.draw(ui, { highlight: span }), RangeError);
  }
  assert.deepEqual([doc.width, doc.wrap, doc.rows], [5, "word", 2]);
  assert.deepEqual(doc.hit(0, 0), link);
  assert.equal(ui.render().length, 0);
});

test("span and highlight getters cannot overwrite staged words or revive a closed document", async t => {
  const ui = await screen(t), doc = ui.document("ab");
  doc.setSpans([{ start: 0, end: 1, tag: 5 }, {
    start: 1, end: 2,
    get fg() {
      ui.measure("".padEnd(1 << 18, "x"));
      doc.find("b");
      return 0xabcdef;
    },
  }]);
  assert.equal(doc.hit(0, 0).tag, 5);
  doc.draw(ui, { x: 3, highlight: {
    start: 0, end: 1, get bg() { doc.hit(0, 0); return 0x223344; },
  } });
  assert.equal(ui.cellAt(3, 0).bg, 0x223344);
  assert.equal(ui.cellAt(4, 0).fg, 0xabcdef);
  assert.throws(() => doc.setSpans([{
    start: 0, end: 1, get tag() { doc.destroy(); return 0; },
  }]), /closed/);
  const next = ui.document(text);
  assert.throws(() => next.draw(ui, { highlight: {
    start: 0, end: 3, get fg() { ui.destroy(); return 0; },
  } }), /closed/);
  assert.throws(() => next.text, /closed/);
});

test("maximum document and span tables survive Wasm growth and close exactly once", async t => {
  const instantiate = WebAssembly.instantiate;
  let freed = 0, large = 0;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    const grow = op => (...args) => {
      const result = op(...args);
      api.memory.grow(1);
      return result;
    };
    return { exports: { ...api,
      tidal_document_create: grow(api.tidal_document_create),
      tidal_document_set_spans: grow(api.tidal_document_set_spans),
      tidal_document_find: grow(api.tidal_document_find),
      tidal_document_hit: grow(api.tidal_document_hit),
      tidal_document_selection: grow(api.tidal_document_selection),
      tidal_document_destroy(ptr) { freed++; api.tidal_document_destroy(ptr); },
      tidal_free(ptr, size) {
        if (size > (1 << 20)) large++;
        api.tidal_free(ptr, size);
      },
    } };
  });
  const ui = await screen(t);
  const value = "x".repeat(1 << 20);
  const doc = ui.document(value, 256);
  const bom = ui.document("\ufeff海");
  const spans = Array.from({ length: 65536 }, (_, i) => ({ start: i, end: i + 1, tag: i }));
  doc.setSpans(spans);
  assert.equal(doc.rows, 4096);
  assert.equal(doc.hit(255, 255).tag, 65535);
  assert.equal(doc.text, value);
  assert.equal(bom.selectedText(0, 6), "\ufeff海");
  assert.deepEqual(bom.find("海"), [{ start: 3, end: 6 }]);
  spans.at(-1).end--;
  assert.throws(() => doc.setSpans(spans), RangeError);
  assert.equal(large, 2);
  assert.equal(doc.hit(255, 255).tag, 65535);
  doc.destroy();
  doc.destroy();
  assert.equal(freed, 1);
  ui.destroy();
  bom.destroy();
  assert.equal(freed, 2);
  assert.throws(() => bom.rows, /closed/);
  assert.throws(() => doc.hit(0, 0), /closed/);
});

test("older cores keep their existing rendering API", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_document_find: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.document("ab"), /matching tidal.wasm/);
  assert.equal(ui.wrappedText("ab"), 1);
});

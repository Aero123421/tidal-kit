import test from "node:test";
import assert from "node:assert/strict";
import { Tidal } from "tidal-kit";

const accents = "a" + "\u0301".repeat(5);
const clusters = ["क्षि", "का", "நி", accents, "👩🏽‍💻", "🇯🇵", "\r\n"];

async function screen(t) {
  const ui = await Tidal.create(18, 4);
  t.after(() => ui.destroy());
  return ui;
}

test("Unicode 17 boundaries preserve the exact source, including BOMs and CRLF", async t => {
  const ui = await screen(t);
  const pane = ui.region({ width: 0 });
  const parts = ["\ufeff", "\u0308", "A", "\0", ...clusters, "🇨🇦", "🇧", "\ufeff", "海", "�"];
  const text = parts.join("");
  ui.render();
  assert.deepEqual(ui.graphemes(""), []);
  assert.deepEqual(ui.graphemes(text), parts);
  assert.equal(pane.graphemes(text).join(""), text);
  assert.equal(ui.render().length, 0);
  assert.throws(() => ui.graphemes(null), TypeError);
  for (const bad of ["\ud800", "\udfff", "ok\ud800a", "海\udc00"])
    assert.throws(() => pane.graphemes(bad), RangeError);
  ui.destroy();
  assert.throws(() => pane.graphemes(""), /closed/);
});

test("grapheme storage grows safely and the limit counts UTF-8 bytes", async t => {
  const ui = await screen(t);
  const initial = ui.graphemes("👩‍💻海");
  const long = "X" + "\u0301".repeat((1 << 19) - 1);
  const result = ui.graphemes(long + "Y");
  assert.deepEqual(result, [long, "Y"]);
  assert.throws(() => ui.graphemes(long + "é"), RangeError);
  assert.throws(() => ui.graphemes("a".repeat((1 << 20) + 1)), RangeError);
  assert.equal(ui.graphemes("abc".repeat(100000)).length, 300000);
  assert.deepEqual(initial, ["👩‍💻", "海"]);
  assert.equal(ui.measure("海"), 2);
});

test("legacy screens do not require grapheme segmentation for ordinary text", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_grapheme_ends: undefined, tidal_fit_text: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.graphemes("a"), /matching/);
  assert.throws(() => ui.fitText("a"), /matching/);
  assert.equal(ui.text(0, 0, "海"), 2);
});

test("multiline selection, deletion, search and undo keep whole editing clusters", async t => {
  const ui = await screen(t), draft = ui.textArea();
  const key = (code, mods) => draft.handle({ type: "key", code, ...mods });
  for (const cluster of clusters) {
    draft.value = "A" + cluster + "B";
    key("left");
    key("left", { shift: true });
    assert.equal(draft.selectedText, cluster);
    assert.equal(draft.state.selectionStart, 1);
    assert.equal(draft.state.selectionEnd, 1 + Buffer.byteLength(cluster));
    key("delete");
    assert.equal(draft.value, "AB");
    key("char", { ctrl: true, text: "z" });
    assert.equal(draft.selectedText, cluster);
    const first = [...cluster][0];
    draft.selectBytes(1 + Buffer.byteLength(first), 1);
    assert.equal(draft.selectedText, cluster);
    assert.ok(draft.find([...cluster].at(-1)));
    assert.equal(draft.selectedText, cluster);
    key("right");
    key("backspace");
    assert.equal(draft.value, "AB");
  }
});

test("clicking inside a multi-cell editing cluster keeps the caret on a boundary", async t => {
  const ui = await screen(t), draft = ui.textArea({ value: "क्षिX" });
  draft.draw(ui);
  draft.moveTo(0, 1);
  assert.equal(draft.state.selectionStart, 0);
  draft.moveTo(0, 100);
  for (const kind of ["press", "release"])
    draft.handle({ type: "mouse", kind, button: "left", x: 1, y: 0 });
  assert.equal(draft.state.selectionStart, 0);
  draft.handle({ type: "key", code: "delete" });
  assert.equal(draft.value, "X");
});

test("fitText uses local width and reserves a marker only when clipped", async t => {
  const ui = await screen(t), pane = ui.region({ width: 3 });
  const marker = { ellipsis: true };
  ui.render();
  assert.deepEqual(ui.fitText("", 0, marker), { prefix: "", cells: 0, clipped: false });
  assert.deepEqual(ui.region({ width: 0 }).fitText("a"), { prefix: "", cells: 0, clipped: true });
  assert.deepEqual(ui.fitText("a海b"), { prefix: "a海b", cells: 4, clipped: false });
  assert.deepEqual(pane.fitText("a海b"), { prefix: "a海", cells: 3, clipped: true });
  assert.deepEqual(pane.fitText("a海", undefined, marker), { prefix: "a海", cells: 3, clipped: false });
  assert.deepEqual(pane.fitText("a海b", undefined, marker), { prefix: "a", cells: 1, clipped: true });
  assert.deepEqual(pane.fitText("ab", 1, marker), { prefix: "", cells: 0, clipped: true });
  assert.equal(ui.render().length, 0);
});

test("fitText preserves whole graphemes, glyphs and exact UTF-16 source prefixes", async t => {
  const ui = await screen(t);
  for (const cluster of [...clusters, "e" + "\u0301".repeat(65536)]) {
    const text = "\ufeff海" + cluster;
    const cells = ui.measure(text);
    assert.deepEqual(ui.fitText(text, cells - 1), { prefix: "\ufeff海", cells: 3, clipped: true });
    assert.deepEqual(ui.fitText(text + "Z", cells), { prefix: text, cells, clipped: true });
    assert.deepEqual(ui.fitText(text, cells, { ellipsis: true }), { prefix: text, cells, clipped: false });
    assert.deepEqual(ui.fitText(text + "Z", cells, { ellipsis: true }),
      { prefix: "\ufeff海", cells: 3, clipped: true });
  }
});

test("fitText validates Unicode, byte budget, options and lifetime", async t => {
  const ui = await screen(t), pane = ui.region();
  const full = "🌊".repeat(1 << 18);
  assert.deepEqual(ui.fitText(full, 2), { prefix: "🌊", cells: 2, clipped: true });
  for (const bad of [full + "a", "x\ud800", "\udc00", "a".repeat((1 << 20) + 1)])
    assert.throws(() => ui.fitText(bad, 0), RangeError);
  assert.throws(() => ui.fitText(null), TypeError);
  for (const bad of [-1, 0.5, "2", 0x100000000])
    assert.throws(() => pane.fitText("abc", bad), RangeError);
  assert.equal(ui.fitText("abc", 0xffffffff).cells, 3);
  assert.throws(() => pane.fitText("abc", 1, { ellipsis: 1 }), TypeError);
  ui.destroy();
  assert.throws(() => pane.fitText(""), /closed/);
});

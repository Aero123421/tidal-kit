import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Layer, Tidal } from "tidal-kit";
import { ImageDeck } from "tidal-kit/attachments";
import { TestScreen } from "tidal-kit/testing";

async function screen(t, width = 12, height = 4) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  return ui;
}

test("capture keeps original styled cells across resize, clips nested regions and preserves the destination cursor", async t => {
  const ui = await screen(t);
  const src = ui.region({ x: 2, y: 1, width: 7, height: 2 }).region({ x: 1 });
  src.text(1, 0, "A海e\u0301!", { fg: 0x123456, bg: 0xabcd12, attrs: Attr.italic });
  src.text(1, 1, "12345");
  src.setTextCursor(1, 0);
  ui.render();
  const layer = src.captureLayer({ x: 1, width: 88 });
  assert.ok(layer instanceof Layer && ui.supportsLayers && src.supportsLayers);
  assert.deepEqual(layer.bounds, { x: 4, y: 1, width: 5, height: 2 });
  assert.ok(Object.isFrozen(layer.bounds));
  assert.deepEqual([layer.width, layer.height], [5, 2]);
  assert.deepEqual(ui.textCursor, { x: 4, y: 1 });
  assert.equal(ui.render().length, 0);
  ui.resize(9, 3);
  ui.fill(0, 0, 9, 3, ".");
  const dest = ui.region({ x: 1, y: 1 }).region({ x: 1, width: 6 });
  dest.setTextCursor(3, 0);
  dest.drawLayer(layer, { x: 1 });
  assert.equal(ui.snapshot(), ".........\n...A海e\u0301!.\n...12345.");
  assert.deepEqual(ui.cellAt(4, 1), { text: "海", width: 2, fg: 0x123456, bg: 0xabcd12, attrs: Attr.italic });
  assert.deepEqual(ui.textCursor, { x: 5, y: 1 });
  ui.render();
  dest.drawLayer(layer, { x: 1 });
  assert.equal(ui.render().length, 0);
  ui.clear();
  ui.drawLayer(layer, { x: 1, y: 0, sourceX: 2, sourceY: 1, width: 2 });
  assert.equal(ui.snapshot().split("\n")[0], " 34      ");
});

test("layer crops never split glyphs, skip only plain spaces, and repair overwritten edges", async t => {
  const ui = await screen(t);
  ui.text(0, 0, "海B  \u0301C風", { bg: 0x112233 });
  const row = ui.captureLayer({ height: 1 });
  const clipped = ui.captureLayer({ x: 1, width: 6, height: 1 });
  ui.fill(0, 0, 12, 4, ".");
  ui.drawLayer(row, { width: 7, sourceX: 1, skipSpaces: true });
  ui.drawLayer(clipped, { y: 1 });
  ui.drawLayer(row, { y: 2, width: 1 });
  ui.text(1, 3, "月日");
  ui.drawLayer(row, { x: 2, y: 3, sourceX: 2, width: 2 });
  assert.equal(ui.snapshot(), ".B. \u0301C風.....\n.B  \u0301C.......\n............\n. B  .......");
  assert.equal(ui.cellAt(2, 1).bg, 0x112233);
  assert.notEqual(ui.cellAt(2, 0).bg, 0x112233);
});

test("empty captures and out-of-range crops are no-ops without crossing screens", async t => {
  const ui = await screen(t), other = await screen(t);
  ui.text(0, 0, "save");
  const src = ui.captureLayer();
  const empty = ui.region({ x: 11, y: 2 }).captureLayer({ x: 10 });
  assert.deepEqual(empty.bounds, { x: 12, y: 2, width: 0, height: 2 });
  ui.render();
  ui.drawLayer(empty);
  ui.drawLayer(src, { sourceX: 0xffffffff });
  ui.drawLayer(src, { sourceY: src.height });
  ui.region({ height: 0 }).drawLayer(src);
  for (const options of [{ x: -1 }, { sourceX: 0.1 }, { sourceY: 2 ** 32 }, { width: NaN }])
    assert.throws(() => ui.drawLayer(src, options), RangeError);
  assert.throws(() => ui.drawLayer(src, { skipSpaces: 1 }), TypeError);
  assert.throws(() => ui.captureLayer({ height: -1 }), RangeError);
  assert.throws(() => new Layer(), TypeError);
  assert.throws(() => ui.drawLayer({}), TypeError);
  assert.throws(() => other.drawLayer(src), /original screen/);
  assert.throws(() => other.region().drawLayer(empty), /original screen/);
  assert.equal(ui.render().length, 0);
});

test("layer handles survive Wasm growth and close once across parent teardown and reentry", async t => {
  const instantiate = WebAssembly.instantiate;
  let releases = 0;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: w } = await instantiate(...args);
    return { exports: { ...w,
      tidal_layer_capture(...args) {
        const ptr = w.tidal_layer_capture(...args);
        w.memory.grow(1);
        return ptr;
      },
      tidal_layer_destroy(ptr) { releases++; w.tidal_layer_destroy(ptr); },
    } };
  });
  const ui = await screen(t, 128, 64);
  ui.text(126, 63, "ok");
  const a = ui.captureLayer(), b = ui.captureLayer();
  ui.clear();
  ui.measure("x".repeat(1 << 20));
  ui.drawLayer(a, { sourceX: 126, sourceY: 63 });
  assert.equal(ui.cellAt(0, 0).text, "o");
  assert.throws(() => ui.drawLayer(a, { get x() { a.destroy(); return 0; } }), /closed/);
  a.destroy();
  assert.equal(releases, 1);
  assert.throws(() => ui.drawLayer(a), /closed/);
  assert.throws(() => ui.captureLayer({ get height() { ui.destroy(); return 1; } }), /closed/);
  assert.throws(() => ui.drawLayer(b), /closed/);
  assert.throws(() => b.width, /closed/);
  b.destroy();
  assert.equal(releases, 2);
});

test("capturing pending image cells fails without forcing a fallback", async t => {
  const deck = await ImageDeck.create({ mode: "kitty" });
  t.after(() => deck.destroy());
  deck.putRGB("tile", 96, 48, new Uint8Array(96 * 48 * 3).fill(255));
  const app = await TestScreen.create({ width: 14, height: 3, overlay: deck, draw(ui) {
    deck.draw(ui.region({ width: 12 }), "tile");
    assert.throws(() => ui.captureLayer(), /pending images/);
    assert.equal(ui.cellAt(4, 1), null);
    ui.captureLayer({ x: 12 }).destroy();
  } });
  try { assert.ok((await app.render()).imageBytes > 0); }
  finally { await app.close(); }
});

test("incomplete legacy exports cannot create unowned layers", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_layer_destroy: undefined, tidal_layer_capture: assert.fail } };
  });
  const ui = await screen(t);
  assert.equal(ui.region().supportsLayers, false);
  assert.throws(() => ui.captureLayer(), /matching/);
  assert.equal(ui.text(0, 0, "ok"), 2);
});

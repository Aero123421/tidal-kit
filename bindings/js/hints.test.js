import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Tidal } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const items = [
  { key: "Q", label: "Quit" },
  { key: "海", label: "潮位", priority: 2, compact: "" },
  { key: "e\u0301", label: "Edit", priority: 1, compact: "E" },
];

async function screen(t) {
  const ui = await Tidal.create(24, 3);
  t.after(() => ui.destroy());
  ui.fill(0, 0, 24, 3, ".");
  return ui;
}

test("hints preserve whole glyphs, prioritize short forms and measure without painting", async t => {
  const ui = await screen(t);
  ui.render();
  const narrow = ui.measureHints(6, items);
  assert.equal(narrow.shown, 2);
  assert.equal(narrow.width, 6);
  assert.deepEqual(narrow.spans, [
    { x: 0, width: 0, compact: false },
    { x: 0, width: 2, compact: true },
    { x: 3, width: 3, compact: true },
  ]);
  assert.deepEqual([-1, 0, 1, 2, 3, 4, 5, 6, .5].map(i => narrow.hit(i)),
    [null, 1, 1, null, 2, 2, 2, null, null]);
  assert.equal(ui.measureHints(1, items).shown, 0);
  assert.equal(ui.measureHints(1, [{ key: "Q", label: "Quit" }]).shown, 0);
  assert.equal(ui.measureHints(1, [{ key: "Q", label: "Quit", compact: "" }]).shown, 1);
  assert.equal(ui.measureHints(1, [{ key: "A" }, { key: "B" }]).hit(0), 0);
  assert.equal(ui.render().length, 0);
  assert.deepEqual(ui.hints(items, { width: 6 }), narrow);
  assert.equal(ui.snapshot().split("\n")[0], "海 e\u0301 E" + ".".repeat(18));
  const wide = ui.hints(items, { gap: 0xffffffff });
  assert.equal(wide.width, 23);
  assert.equal(wide.shown, 3);
  assert.deepEqual(ui.cellAt(0, 0), { text: "Q", width: 1, fg: 0xf2f1fc, bg: 0x0b0e18, attrs: Attr.bold });
  assert.deepEqual(ui.cellAt(2, 0), { text: "Q", width: 1, fg: 0x959fbc, bg: 0x0b0e18, attrs: 0 });
  assert.equal(ui.snapshot().split("\n")[0], "Q Quit  海 潮位  e\u0301 Edit ");
  assert.equal(narrow.hit(0), 1);
});

test("nested hints return local hits and pressed styles without changing geometry", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 2, width: 10 }).region({ x: 1, y: 1 });
  const options = { x: 1, width: 100, align: "right",
    key: { fg: 0x102030, bg: 0xfedcba, attrs: Attr.italic },
    label: { fg: 0xff8040, bg: 0x010101 } };
  const planned = pane.measureHints(8, items, options);
  assert.deepEqual(pane.hints(items, options), planned);
  assert.equal(planned.width, 7);
  assert.equal(planned.hit(0), null);
  assert.equal(planned.hit(1), 1);
  assert.equal(planned.hit(7), 2);
  assert.deepEqual(ui.snapshot().split("\n"), [
    ".".repeat(24), ".... 海  e\u0301 E" + ".".repeat(12), ".".repeat(24),
  ]);
  assert.deepEqual(ui.cellAt(5, 1), { text: "海", width: 2, fg: 0x102030, bg: 0xfedcba, attrs: Attr.italic });
  assert.equal(ui.cellAt(4, 1).bg, 0x010101);
  assert.equal(ui.cellAt(11, 1).fg, 0xff8040);
  ui.render();
  assert.deepEqual(pane.hints(items, { ...options, pressed: 2 }), planned);
  assert.equal(ui.cellAt(8, 1).attrs, 0);
  assert.equal(ui.cellAt(9, 1).attrs, Attr.italic | Attr.underline | Attr.reverse);
  assert.equal(ui.cellAt(10, 1).attrs, Attr.underline | Attr.reverse);
  assert.ok(ui.render().length > 0);
  pane.hints(items, { ...options, pressed: planned.hit(5) });
  assert.equal(ui.render().length, 0);
  ui.resize(2, 1);
  ui.render();
  assert.deepEqual(pane.hints(items), ui.measureHints(0, items));
  assert.deepEqual(ui.hints(items, { height: 0 }), ui.measureHints(0, items));
  assert.equal(ui.render().length, 0);
});

test("hint validation is atomic and borrowed inputs never alias scratch or surviving layouts", async t => {
  const ui = await screen(t);
  new LineEditor({ value: "x" }).draw(ui);
  ui.render();
  for (const bad of [{ align: "start" }, { gap: -1 }, { pressed: 3 }, { pressed: -1 },
    { pressed: 0.2 }, { key: { attrs: 64 } }, { label: { fg: -1 } }, { height: NaN }])
    assert.throws(() => ui.hints(items, bad), RangeError);
  for (const bad of [Array(65).fill(items[0]), [{ key: "K", priority: 256 }],
    [{ key: "K", label: "海".repeat(350000) }], [{ key: "K", compact: "x".repeat(1 << 20) }]])
    assert.throws(() => ui.hints(bad), RangeError);
  for (const bad of [null, {}, [{}], [{ key: "K", compact: null }], [{ key: "K", label: 1 }]])
    assert.throws(() => ui.hints(bad), TypeError);
  assert.throws(() => ui.measureHints(8193, items), RangeError);
  const full = ui.measureHints(8192, Array(64).fill({ key: "K" }));
  assert.equal(full.shown, 64);
  ui.measureHints(1, [{ key: "Q", label: "x".repeat((1 << 20) - 1), compact: "" }]);
  assert.equal(full.hit(63 * 3), 63);
  assert.deepEqual(ui.textCursor, { x: 1, y: 0 });
  assert.equal(ui.render().length, 0);
  ui.hints([], { y: 1 });
  assert.deepEqual(ui.textCursor, { x: 1, y: 0 });
  ui.hints([]);
  assert.equal(ui.textCursor, null);
  assert.equal(ui.snapshot().split("\n")[0], " ".repeat(24));
  const pane = ui.region({ x: 2 });
  assert.equal(pane.hints([{ get key() { ui.resize(1, 1); return "Z"; } }]).shown, 0);
  assert.throws(() => pane.hints([{ get label() { ui.destroy(); return ""; }, key: "X" }]), /closed/);
});

test("older Wasm modules allow ordinary drawing without hints", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_hints: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.region().hints(items), /matching/);
  assert.throws(() => ui.measureHints(10, items), /matching/);
  assert.equal(ui.text(0, 0, "ok"), 2);
});

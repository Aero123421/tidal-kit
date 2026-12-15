import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Tidal } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const items = [
  { key: "A", label: "Home" },
  { key: "海", label: "One\n二\ne\u0301\nLast", compact: "", priority: 2 },
  { key: "↑", label: "Up" },
  { key: "Q", label: "Quit" },
];
const pos = (item, line = 0) => ({ item, line });

async function screen(t, height = 6) {
  const ui = await Tidal.create(40, height);
  t.after(() => ui.destroy());
  return ui;
}

test("the guide pages through a tall caption and keeps its action on resize", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 3, y: 2, width: 20, height: 2 });
  assert.ok(ui.supportsHintGuide && pane.supportsHintGuide);
  ui.fill(0, 0, 40, 6, ".");
  ui.render();
  const home = pane.measureHintGuide(20, 2, items);
  assert.deepEqual(home, {
    first: pos(0), previous: pos(0), next: pos(1), pageUp: pos(0), pageDown: pos(1), last: pos(2),
    end: 1, count: 4, rows: 1, totalRows: 7, labelX: 4,
  });
  assert.equal(ui.measureHintGuide(20, 0, items).totalRows, home.totalRows);
  assert.equal(ui.render().length, 0);
  assert.deepEqual(pane.hintGuide(items, { width: 99, height: 99 }), home);
  assert.equal(ui.cellAt(3, 3).text, " "); // Unused rows are cleared.
  assert.equal(ui.cellAt(2, 2).text, ".");
  assert.equal(ui.cellAt(23, 2).text, ".");
  assert.equal(ui.cellAt(3, 4).text, ".");

  const top = pane.hintGuide(items, { first: home.next });
  assert.deepEqual(top.next, pos(1, 1));
  assert.deepEqual(top.pageDown, pos(1, 2));
  assert.equal(pane.cellAt(0, 0).text, "海");
  assert.equal(pane.cellAt(top.labelX, 1).text, "二");
  const bottom = pane.hintGuide(items, { first: top.pageDown });
  assert.equal(pane.cellAt(bottom.labelX, 0).text, "e\u0301");
  assert.deepEqual(bottom.previous, top.next);
  assert.deepEqual(bottom.pageUp, top.first);
  const end = pane.hintGuide(items, { first: bottom.pageDown });
  assert.deepEqual(end.first, home.last);
  assert.deepEqual(end.next, end.first);
  assert.deepEqual(end.pageUp, bottom.first);
  assert.deepEqual(ui.measureHintGuide(20, 2, items, { first: pos(0xffffffff, 0xffffffff) }), end);
  const narrow = ui.hintGuide(items, { width: 10, height: 5, first: bottom.first });
  assert.deepEqual(narrow.first, pos(1));
  assert.equal(narrow.labelX, 0);
  assert.equal(ui.cellAt(0, 1).text, "O");
  assert.equal(ui.measureHintGuide(10, 5, items, { gap: 1, minLabel: 7 }).labelX, 3);
});

test("the bar and guide share disabled indices across both mask words", async t => {
  const ui = await screen(t, 64);
  const hints = Array(64).fill({ key: "K", label: "Key" });
  const config = { theme: ui.themePreset("paper"), styles: {
    title: { fg: 0x234567, add: Attr.italic }, body: { bg: 0xffcccc },
  } };
  const system = ui.designSystem(config);
  const disabled = new Set([0, 31, 32, 63]);
  const bar = ui.measureHintBar(8192, 1, hints, { disabled });
  const plan = ui.measureHintGuide(40, 64, hints, { disabled, system: config });
  assert.deepEqual(ui.hintGuide(hints, { disabled: [...disabled], system }), plan);
  for (const i of [0, 1, 30, 31, 32, 33, 62, 63]) {
    const state = { disabled: disabled.has(i) };
    assert.equal(bar.slots[i].disabled, state.disabled);
    assert.deepEqual(ui.cellAt(0, i), { text: "K", width: 1, ...system.style("title", state) });
    assert.deepEqual(ui.cellAt(plan.labelX, i), { text: "K", width: 1, ...system.style("body", state) });
  }
});

test("guide validation leaves cells and cursor intact until a successful paint", async t => {
  const ui = await screen(t);
  new LineEditor({ value: "x" }).draw(ui, { y: 2 });
  ui.render();
  for (const options of [{ first: pos(-1) }, { first: pos(1, 0x100000000) }, { first: pos(1.5) },
    { first: pos(1, NaN) }, { gap: -1 }, { minLabel: 8193 }, { disabled: [4] }, { disabled: [-1] },
    { system: { styles: { title: { fg: -1 } } } }])
    assert.throws(() => ui.hintGuide(items, options), RangeError);
  for (const options of [null, { first: 1 }, { disabled: [0].values() }, { system: false }])
    assert.throws(() => ui.hintGuide(items, options), TypeError);
  assert.throws(() => ui.measureHintGuide(8193, 1, []), RangeError);
  assert.throws(() => ui.measureHintGuide(1, 8193, []), RangeError);
  assert.throws(() => ui.hintGuide(Array(65).fill(items[0])), RangeError);
  const compact = "海".repeat(349525);
  assert.equal(ui.measureHintGuide(8192, 8192, [{ key: "K", compact }]).count, 1);
  assert.throws(() => ui.hintGuide([{ key: "KK", compact }]), /1 MiB/);
  assert.equal(ui.render().length, 0);
  assert.deepEqual(ui.textCursor, { x: 1, y: 2 });
  assert.equal(ui.hintGuide([], { y: 2 }).rows, 0);
  assert.equal(ui.textCursor, null);
});

test("guide calls read user data before clipping and borrowing scratch", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 2, width: 20 });
  const layout = pane.hintGuide(items, { get first() { ui.resize(13, 2); return pos(0); } });
  assert.deepEqual(layout, ui.measureHintGuide(11, 2, items));
  assert.throws(() => pane.hintGuide([{ get key() { ui.destroy(); return "Z"; } }]), /closed/);
});

test("a core without guides still draws the shortcut bar", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_hint_guide: undefined } };
  });
  const ui = await screen(t);
  assert.equal(ui.supportsHintGuide, false);
  assert.equal(ui.region().supportsHintGuide, false);
  assert.throws(() => ui.measureHintGuide(10, 2, items), /matching tidal.wasm/);
  assert.throws(() => ui.region().hintGuide(items), /matching tidal.wasm/);
  assert.equal(ui.hintBar([{ key: "A" }]).shown, 1);
});

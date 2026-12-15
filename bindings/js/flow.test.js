import test from "node:test";
import assert from "node:assert/strict";
import { Tidal } from "tidal-kit";

async function screen(t) {
  const ui = await Tidal.create(32, 9);
  t.after(() => ui.destroy());
  return ui;
}

const rect = (x, y, width, height) => ({ x, y, width, height });
const hidden = rect(0, 0, 0, 0);

test("flow rewraps measured actions, compacts line gaps and keeps detached snapshots", async t => {
  const ui = await screen(t);
  ui.render();
  const actions = ["Text", "CSV", "JSON", "Markdown"].map(label => ({ width: ui.measure(label) + 2 }));
  const plan = (width, height) => ui.flow(rect(2, 3, width, height), actions, { align: "center", rowGap: 2 });
  const wide = plan(30, 5);
  assert.deepEqual(plan(17, 3), {
    height: 3, lines: 2, shown: 4, rowGap: 1,
    rects: [rect(4, 3, 6, 1), rect(11, 3, 5, 1), rect(2, 5, 6, 1), rect(9, 5, 10, 1)],
  });
  assert.deepEqual(plan(17, 1), {
    height: 1, lines: 1, shown: 2, rowGap: 0,
    rects: [rect(4, 3, 6, 1), rect(11, 3, 5, 1), hidden, hidden],
  });
  assert.deepEqual(wide, {
    height: 1, lines: 1, shown: 4, rowGap: 0,
    rects: [rect(2, 3, 6, 1), rect(9, 3, 5, 1), rect(15, 3, 6, 1), rect(22, 3, 10, 1)],
  });
  assert.equal(ui.render().length, 0);
});

test("flow preserves input indices when hiding, clipping and aligning mixed heights", async t => {
  const ui = await screen(t);
  const items = [[0, 1], [3, 2], [2, 0], [4, 1], [15, 3], [1, 1]].map(([width, height]) => ({ width, height }));
  const plan = height => ui.flow(rect(5, 2, 10, height), items, { gap: 1, rowGap: 2, align: "right" });
  const first = [hidden, rect(7, 2, 3, 2), hidden, rect(11, 2, 4, 1)];
  assert.deepEqual(plan(4), {
    height: 4, lines: 2, shown: 3, rowGap: 0, rects: [...first, rect(5, 4, 10, 2), hidden],
  });
  assert.deepEqual(plan(10), {
    height: 10, lines: 3, shown: 4, rowGap: 2, rects: [...first, rect(5, 6, 10, 3), rect(14, 11, 1, 1)],
  });
  const empty = { height: 0, lines: 0, shown: 0, rowGap: 0, rects: items.map(() => hidden) };
  assert.deepEqual(plan(0), empty);
  assert.deepEqual(ui.flow(ui.region({ width: 0 }), items), empty);
  assert.deepEqual(ui.flow(ui.region(), items.map(() => ({ width: 0 }))), empty);
});

test("flow accepts regions, reentrant width measurement and maximum cell coordinates", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 2, y: 3 });
  const plan = ui.flow(pane, [{ width: 2 }, {
    get width() { ui.measure("x".repeat(2048)); return ui.measure("保存"); },
  }]);
  assert.deepEqual(plan.rects, [rect(2, 3, 2, 1), rect(5, 3, 4, 1)]);
  const full = ui.flow(rect(8128, 8191, 64, 1), Array(64).fill({ width: 1 }), { gap: 0 });
  assert.equal(full.shown, 64);
  assert.deepEqual(full.rects[63], rect(8191, 8191, 1, 1));
  assert.deepEqual(ui.flow(rect(0, 0, 8192, 8192), [{ width: 8192, height: 8192 }],
    { gap: 8192, rowGap: 8192 }).rects, [rect(0, 0, 8192, 8192)]);
});

test("flow rejects invalid records, bounds and options and rechecks lifetime after getters", async t => {
  const ui = await screen(t);
  const bounds = ui.region();
  const flow = items => ui.flow(bounds, items);
  for (const bad of [null, {}, [null], [1], [[]], Array(1)])
    assert.throws(() => flow(bad), TypeError);
  for (const bad of [[], Array(65).fill({ width: 1 }), [{}], [{ width: "1" }], [{ width: 8193 }],
    [{ width: -1 }], [{ width: 1, height: 0.5 }], [{ width: 1, height: null }]])
    assert.throws(() => flow(bad), RangeError);
  for (const bad of [{ gap: -1 }, { rowGap: 8193 }, { align: "top" }])
    assert.throws(() => ui.flow(bounds, [{ width: 1 }], bad), RangeError);
  assert.throws(() => ui.flow(rect(0, 1, 2, 8192), [{ width: 1 }]), RangeError);
  assert.throws(() => flow([{ get width() { ui.destroy(); return 1; } }]), /closed/);
});

test("older Wasm modules allow ordinary drawing without flow", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_flow: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.flow(ui.region(), [{ width: 1 }]), /matching/);
  assert.equal(ui.text(0, 0, "ok"), 2);
});

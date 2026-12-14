import test from "node:test";
import assert from "node:assert/strict";
import { Scale, Tidal } from "tidal-kit";
import { TestScreen } from "tidal-kit/testing";

async function screen(t) {
  const ui = await Tidal.create(24, 6);
  t.after(() => ui.destroy());
  return ui;
}

test("chart axes project and pick reversed log and linear readings", async t => {
  const ui = await screen(t);
  const y = ui.region().scale(100, 1, -20, 60, "log");
  assert.ok(y instanceof Scale && Object.isFrozen(y));
  assert.equal(y.project(100), -20);
  assert.equal(y.invert(60), 1);
  assert.ok(Math.abs(y.project(10) - 20) < 1e-12);
  assert.ok(Math.abs(y.invert(20) - 10) < 1e-12);
  assert.deepEqual([...y.ticks(3)], [100, 10, 1]);
  assert.deepEqual([...y.ticks(7)], [100, 50, 20, 10, 5, 2, 1]);
  assert.deepEqual(y.ticks(), y.ticks(6));
  assert.deepEqual([...y.ticks(1)], [100]);
  assert.deepEqual([...y.ticks(0)], []);
  for (const n of [NaN, Infinity, -Infinity, 101, -21]) {
    assert.equal(y.project(n), null);
    assert.equal(y.invert(n), null);
  }
  assert.equal(y.project(0), null);
  const linear = ui.scale(0, 0.6, 5, 0);
  assert.deepEqual([...linear.ticks(4)], [0, 0.2, 0.4, 0.6]);
  assert.equal(linear.invert(0), 0.6);
  assert.equal(linear.project(0.3), 2.5);
  assert.equal(ui.scale(-Number.MAX_VALUE, Number.MAX_VALUE, 0, 10).project(0), 5);
  for (const kind of ["linear", "log"]) {
    const axis = ui.scale(1, 1 + Number.EPSILON, 3, 4, kind);
    assert.deepEqual([...axis.ticks(2)], [1, 1 + Number.EPSILON]);
    assert.equal(axis.invert(4), 1 + Number.EPSILON);
    assert.equal(axis.project(1), 3);
    const near = ui.scale(1e18 + 512, 1e18, 0, 4, kind);
    assert.equal(near.invert(3), 1e18 + 128);
    assert.ok(Math.abs(near.project(1e18 + 128) - 3) < 1e-14);
  }
});

test("batch projection preserves typed offsets, gaps, inputs and independent results", async t => {
  const ui = await screen(t);
  const axis = ui.scale(1, 3, 20, 0);
  for (const Type of [Float64Array, Float32Array]) {
    const samples = Type.of(0, 1, NaN, 2, -Infinity, 3, 7, 8).subarray(1, 7);
    const positions = axis.projectMany(samples);
    assert.deepEqual(positions, Float64Array.of(20, NaN, 10, NaN, 0, NaN));
    assert.deepEqual(axis.invertMany(positions), Float64Array.of(1, NaN, 2, NaN, 3, NaN));
    assert.deepEqual(samples, Type.of(1, NaN, 2, -Infinity, 3, 7));
    assert.equal(positions[0], 20);
  }
  assert.deepEqual(axis.projectMany([]), new Float64Array());
  const ticks = axis.ticks();
  const output = axis.projectMany(new Float64Array(1 << 20).fill(2));
  assert.equal(output.length, 1 << 20);
  assert.equal(output.at(-1), 10);
  ui.resize(50, 20);
  const values = [1, 2, 3];
  Object.defineProperty(values, 1, { get() {
    ui.scale(100, 1000, 1, 3, "log").ticks(256);
    return 2;
  } });
  assert.deepEqual(axis.projectMany(values), Float64Array.of(20, 10, 0));
  assert.deepEqual(ticks, axis.ticks());
  const nested = [1];
  Object.defineProperty(nested, 0, { get() { ui.destroy(); return 1; } });
  assert.throws(() => axis.invertMany(nested), /closed/);
  assert.throws(() => axis.project(1), /closed/);
  assert.throws(() => axis.ticks(), /closed/);
  assert.equal(output[0], 10);
});

test("invalid axes and data never coerce strings or discard missing samples", async t => {
  const ui = await screen(t);
  assert.throws(() => new Scale(), TypeError);
  for (const args of [[0, 0, 0, 1], [0, 1, 2, 2], [0, 1, 2, 3, "log"], [1, -1, 0, 1, "log"],
    [1, 2, 3, 4, "sqrt"], [NaN, 1, 0, 1], [0, 1, Infinity, 1], ["1", 2, 3, 4]])
    assert.throws(() => ui.scale(...args), RangeError);
  const x = ui.scale(0, 1000, 0, 40);
  for (const bad of ["2", null, [3]]) assert.throws(() => x.project(bad), TypeError);
  for (const bad of [["2"], [1, , 3], new Uint32Array(3)])
    assert.throws(() => x.projectMany(bad), TypeError);
  assert.throws(() => x.projectMany(new Array(1048577)), RangeError);
  assert.throws(() => x.ticks(-1), RangeError);
  assert.throws(() => x.ticks(2.5), RangeError);
  assert.deepEqual(x.ticks(0xffffffff), x.ticks(256));
  assert.ok(x.ticks(256).length <= 256);
});

test("a TestScreen can use the last painted axis between frames", async t => {
  let x;
  const app = await TestScreen.create({ width: 10, height: 1, draw(ui) {
    x = ui.scale(0, 100, 0, ui.width - 1);
    ui.text(x.project(100), 0, "X");
  } });
  t.after(() => app.close());
  assert.equal((await app.render()).rows[0], "         X");
  assert.equal(x.invert(9), 100);
  app.resize(5, 1);
  assert.equal((await app.render()).rows[0], "    X");
  assert.equal(x.invert(9), null);
});

test("legacy Wasm still supports ordinary drawing without scale exports", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_scale_map: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.scale(0, 1, 0, 1), /matching/);
  assert.equal(ui.text(0, 0, "ok"), 2);
});

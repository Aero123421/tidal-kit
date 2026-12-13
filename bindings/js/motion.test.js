import test from "node:test";
import assert from "node:assert/strict";
import { Bezier, Tidal, Transition } from "tidal-kit";

async function screen(t) {
  const ui = await Tidal.create(8, 1);
  t.after(() => ui.destroy());
  return ui;
}
const near = (a, b) => assert.ok(Math.abs(a - b) < 1e-12, `${a} ≠ ${b}`);

test("timing presets use x as elapsed progress, clamp the input and allow overshoot", async t => {
  const ui = await screen(t);
  near(ui.ease(0.5), 0.802403387584857);
  near(ui.ease(0.5, Bezier.easeIn), 0.3153568125725393);
  near(ui.ease(0.5, Bezier.easeOut), 0.6846431874274608);
  near(ui.ease(0.5, Bezier.easeInOut), 0.5);
  assert.equal(ui.ease(0.375, Bezier.linear), 0.375);
  assert.equal(ui.ease(0.6), ui.ease(0.6, Bezier.ease));
  const spring = new Bezier(0, 2, 1, 2);
  assert.deepEqual([spring.x1, spring.y1, spring.x2, spring.y2], [0, 2, 1, 2]);
  assert.equal(ui.ease(-4, spring), 0);
  assert.equal(ui.ease(3, spring), 1);
  near(ui.ease(0.5, spring), 1.625);
  // x=t³, y=t. The inverse must not simply evaluate y at elapsed progress.
  near(ui.ease(0.125, new Bezier(0, 1 / 3, 0, 2 / 3)), 0.5);
  const flat = new Bezier(1, 0, 0, 1);
  assert.ok(ui.ease(0.5 - Number.EPSILON, flat) < 0.5);
  assert.ok(ui.ease(0.5 + Number.EPSILON, flat) > 0.5);
});

test("same request preserves the timeline, retarget redirects from the current interpolated value", async t => {
  const ui = await screen(t), fill = ui.transition();
  assert.ok(fill instanceof Transition);
  assert.deepEqual(fill.sample(0), { value: 0, active: false });
  fill.retarget(1, 8, 2, Bezier.linear);
  fill.retarget(1.5, 8, 2, new Bezier(0, 0, 1, 1));
  assert.deepEqual(fill.sample(2), { value: 4, active: true });
  fill.retarget(2.5, -6, 1, Bezier.linear);
  assert.deepEqual(fill.sample(2.5), { value: 6, active: true });
  assert.deepEqual(fill.sample(3), { value: 0, active: true });
  assert.deepEqual(fill.sample(3.5), { value: -6, active: false });
  assert.deepEqual(fill.sample(2), { value: -6, active: false });
});

test("reduced motion and zero duration settle without replay", async t => {
  const ui = await screen(t), fade = ui.transition(10);
  fade.retarget(0, 20, 1);
  near(fade.sample(0.5).value, 10 + 10 * ui.ease(0.5));
  assert.deepEqual(fade.sample(0.5, true), { value: 20, active: false });
  fade.retarget(0.6, 20, 1);
  assert.deepEqual(fade.sample(0.7, false), { value: 20, active: false });
  fade.retarget(0.8, 0, 1);
  assert.ok(fade.sample(0.9).active);
  fade.retarget(1, 0, 0);
  assert.deepEqual(fade.sample(1), { value: 0, active: false });
});

test("invalid controls and times fail without changing the active transition", async t => {
  const ui = await screen(t);
  for (const controls of [[-1, 0, 1, 0], [1, 0, 2, 1], [1, NaN, 0, 1], [0, 1, 0, -65537]])
    assert.throws(() => new Bezier(...controls), RangeError);
  assert.throws(() => { Bezier.ease.y1 = 3; }, TypeError);
  assert.throws(() => new Transition(), /ui.transition/);
  assert.throws(() => ui.ease("1"), RangeError);
  assert.throws(() => ui.ease(0.5, {}), TypeError);
  assert.throws(() => ui.transition(1e101), RangeError);
  const t1 = ui.transition(-1e100);
  t1.retarget(0, 1e100, 1, Bezier.linear);
  for (const args of [[-1, 0, 1], [0, Infinity, 1], [0, 1e101, 0], [0, 1, -1], [0, 1, NaN]])
    assert.throws(() => t1.retarget(...args), RangeError);
  assert.throws(() => t1.retarget(0, 1, 1, null), TypeError);
  assert.throws(() => t1.sample(-1, true), RangeError);
  assert.throws(() => t1.sample(Infinity), RangeError);
  assert.throws(() => t1.sample(0.2, 1), TypeError);
  assert.deepEqual(t1.sample(0.5), { value: 0, active: true });
});

test("independent state survives scratch reuse and memory growth, curves outlive the screen", async t => {
  const instantiate = WebAssembly.instantiate;
  let memory;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const instance = await instantiate(...args);
    memory = instance.exports.memory;
    return instance;
  });
  const ui = await screen(t), a = ui.transition(), b = ui.transition(2);
  const curve = new Bezier(0.25, 0.1, 0.25, 1);
  a.retarget(0, 2, 1, curve);
  b.retarget(0, 0, 1, Bezier.linear);
  ui.measure("海".repeat(2000));
  memory.grow(1);
  near(a.sample(0.5).value, 2 * ui.ease(0.5));
  assert.deepEqual(b.sample(0.5), { value: 1, active: true });
  ui.destroy();
  assert.throws(() => a.sample(1), /closed/);
  assert.throws(() => b.retarget(1, 0, 1), /closed/);
  near((await screen(t)).ease(0.5, curve), 0.802403387584857);
});

test("older Wasm screens only require motion exports when used", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_ease: undefined, tidal_transition_sample: undefined } };
  });
  const ui = await screen(t);
  assert.equal(ui.measure("海"), 2);
  assert.throws(() => ui.ease(0.5), /matching/);
  assert.throws(() => ui.transition(), /matching/);
});

import test from "node:test";
import assert from "node:assert/strict";
import { Focus, PaneMap, Slider, Tidal, button, column, modal, view } from "tidal-kit";

const mouse = (kind, x, y, pixel) => ({ type: "mouse", kind, button: "left", x, y, pixel });
const key = (code, shift = false) => ({ type: "key", code, shift });
const near = (a, b) => assert.ok(Math.abs(a - b) < 1e-10, `${a} ≠ ${b}`);
async function screen(t) {
  const ui = await Tidal.create(32, 12);
  t.after(() => ui.destroy());
  return ui;
}

test("PaneMap projects the clipped, nested raster and keeps subcell precision", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 2, y: 4, width: 12, height: 6 }).region({ x: 2 });
  const map = pane.paneMap(40, 24, { y: 3, width: 80 });
  assert.ok(map instanceof PaneMap);
  assert.deepEqual(map.area, { x: 4, y: 7, width: 10, height: 3 });
  assert.deepEqual(map.pointer(mouse("move", 6, 8)), { x: 10, y: 12 });
  const px = { x: 60, y: 168, cellWidth: 10, cellHeight: 21 };
  const hit = map.pointer(mouse("press", 6, 8, px));
  near(hit.x, 8.2);
  near(hit.y, 172 / 21);
  const cell = map.project(hit.x, hit.y);
  near(cell.x, 60.5 / 10);
  near(cell.y, 168.5 / 21);
  for (const x of [-3, 0, 0.5, 19.7, 39.5, 40, 1e6]) {
    const p = map.project(x, 5);
    const local = map.unproject(p.x, p.y);
    near(local.x, x);
    near(local.y, 5);
  }
  assert.equal(map.unproject(14, 7, "inside"), null);
  assert.equal(map.pointer(mouse("move", 4, 10)), null);
  const last = map.pointer(mouse("move", 0, 11), "clamp");
  assert.equal(last.x, 0);
  assert.equal(Math.floor(last.y), map.height - 1);
  assert.equal(map.pointer({ ...mouse("release", 5, 8), cancelled: true }), null);
  assert.equal(map.pointer(mouse("move", 5, 8, px)), null); // inconsistent pixel/cell
  ui.resize(16, 10);
  assert.equal(map.pointer(mouse("press", 6, 8)), null);
  assert.deepEqual(map.project(0, 0), { x: 4, y: 7 });
});

test("PaneMap handles empty destinations, invalid coordinates and closed screens", async t => {
  const ui = await screen(t);
  assert.equal(ui.paneMap(1, 1, { x: ui.width }), null);
  for (const n of [0, -1, 65536, 0.5]) assert.throws(() => ui.paneMap(n, 1), RangeError);
  const map = ui.paneMap(65535, 1);
  assert.equal(map.width, 65535);
  assert.throws(() => map.project(NaN, 1), RangeError);
  assert.throws(() => map.unproject(1, 2 ** 41), RangeError);
  assert.throws(() => map.pointer(key("tab")), TypeError);
  assert.throws(() => map.unproject(0, 0, "unknown"), RangeError);
  assert.throws(() => { map.area.x = 1; }, TypeError);
  ui.destroy();
  assert.throws(() => map.project(0, 0), /closed/);
});

test("slider keyboard works before layout and uses integer steps and pages", async t => {
  const ui = await screen(t), s = ui.slider(101);
  assert.ok(s instanceof Slider);
  assert.equal(s.maximum, 101);
  assert.equal(s.page, 11);
  assert.equal(s.handle(key("left")), "ignored");
  for (const [code, shift, expected] of [
    ["up", false, 1], ["right", true, 12], ["page_down", false, 1], ["page_up", false, 12],
    ["down", false, 11], ["end", false, 101], ["left", true, 90], ["home", false, 0],
  ]) {
    assert.equal(s.handle(key(code, shift)), "changed");
    assert.equal(s.value, expected);
    assert.equal(s.fraction, expected / 101);
  }
  s.set(40);
  assert.equal(s.value, 40);
  assert.equal(ui.slider(2147483647, 0, 7).page, 7);
});

test("nested tracks paint and drag on both axes, preserving the exact value on a thumb click", async t => {
  const ui = await screen(t), s = ui.slider(100, 51);
  const track = ui.region({ x: 4, y: 1, width: 11, height: 1 });
  s.draw(track);
  assert.match(ui.snapshot(), /━━━━━●─────/);
  assert.equal(s.handle(mouse("press", 9, 1)), "preview");
  assert.equal(s.draw(track, { focused: false }), "ignored");
  assert.match(ui.snapshot(), /━━━━━◆─────/);
  assert.equal(s.handle(mouse("release", 9, 1)), "changed");
  assert.equal(s.value, 51);
  assert.equal(s.handle(mouse("press", 4, 1)), "preview");
  assert.equal(s.value, 0);
  assert.equal(s.handle(mouse("move", 9, 1)), "preview");
  assert.equal(s.value, 50);
  assert.equal(s.handle(mouse("release", 23, 8)), "changed");
  assert.equal(s.value, 100);
  s.draw(ui, { axis: "rows", x: 6, y: 1, width: 1, height: 11 });
  assert.equal(s.handle(mouse("press", 6, 11)), "preview");
  assert.equal(s.value, 0);
  s.handle(mouse("release", 6, 6));
  assert.equal(s.value, 50);
  for (const button of ["wheel_up", "wheel_right", "wheel_left", "wheel_down"])
    assert.equal(s.handle({ ...mouse("press", 6, 4), button }), "changed");
  assert.equal(s.value, 50);
  assert.equal(s.handle({ ...mouse("press", 5, 4), button: "wheel_up" }), "ignored");
});

test("single-cell subpixel travel and interruptions roll back the preview", async t => {
  const ui = await screen(t), s = ui.slider(7, 3);
  const cell = ui.region({ x: 1, y: 1, width: 1, height: 1 });
  const pixel = x => ({ x, y: 16, cellWidth: 8, cellHeight: 16 });
  s.sync(cell);
  assert.equal(s.handle(mouse("press", 1, 1)), "ignored");
  for (const stop of [
    () => s.handle(key("escape")), () => s.handle({ type: "focus", focused: false }),
    () => s.handle(mouse("move", 1, 1)), () => s.handle({ ...mouse("release", 1, 1), cancelled: true }),
    () => s.sync(cell, "rows"), () => s.draw(ui), () => s.cancel(),
  ]) {
    s.sync(cell);
    assert.equal(s.handle(mouse("press", 1, 1, pixel(8))), "preview");
    assert.equal(s.value, 0);
    assert.equal(s.handle(mouse("move", 1, 1, pixel(15))), "preview");
    assert.equal(s.value, 7);
    assert.equal(s.handle(key("left")), "ignored");
    assert.equal(s.dragging, true);
    assert.equal(stop(), "cancelled");
    assert.equal(s.dragging, false);
    assert.equal(s.value, 3);
    assert.equal(s.cancel(), "ignored");
  }
});

test("focus routes slider previews, Esc before modal dismissal, and Tab even with one target", async t => {
  const ui = await screen(t), s = ui.slider(10, 2), focus = new Focus();
  let dismissals = 0;
  const slider = view(s, { id: "volume", height: 1 });
  ui.draw(modal({ id: "edit", onDismiss() { dismissals++; } }, slider), { focus });
  const { x, y, width } = focus.bounds("volume");
  for (const code of ["escape", "tab"]) {
    assert.ok(focus.dispatch(mouse("press", x + width - 1, y)));
    assert.equal(focus.capturedId, "volume");
    assert.equal(s.value, 10);
    assert.ok(focus.dispatch(key(code)));
    assert.equal(focus.capturedId, undefined);
    assert.equal(s.value, 2);
    assert.equal(dismissals, 0);
  }
  focus.dispatch(key("escape"));
  assert.equal(dismissals, 1);
  ui.draw(column({}, slider, button("Save", { id: "save" })), { focus });
  focus.dispatch(key("right"));
  assert.equal(s.value, 3);
  focus.dispatch(mouse("press", 0, 0));
  focus.dispatch(key("tab"));
  assert.equal(focus.id, "save");
  assert.equal(s.value, 3);
  focus.dispatch(mouse("press", 0, 0));
  ui.draw(slider, { focus, width: 16 });
  assert.equal(focus.capturedId, undefined);
  assert.equal(s.value, 3);
});

test("invalid input is atomic and a resize or closed screen cannot strand a preview", async t => {
  const ui = await screen(t), other = await screen(t);
  for (const args of [[0], [-1], [1.5], [2 ** 31], [4, 5], [4, 0, 5]])
    assert.throws(() => ui.slider(...args), RangeError);
  const s = ui.slider(100, 42);
  s.sync(ui);
  s.handle(mouse("press", 0, 0));
  assert.throws(() => s.set(101), RangeError);
  assert.throws(() => s.sync(ui, "vertical"), RangeError);
  assert.throws(() => s.draw(ui, { focused: 1 }), TypeError);
  assert.throws(() => s.sync(other), /original screen/);
  assert.throws(() => s.handle(key("invalid")), RangeError);
  assert.ok(s.dragging);
  assert.equal(s.value, 0);
  ui.resize(16, 12);
  ui.resize(32, 12);
  assert.equal(s.dragging, false);
  assert.equal(s.value, 42);
  assert.equal(s.sync(ui), "cancelled");
  assert.equal(s.handle(mouse("release", 0, 0)), "ignored");
  s.handle(mouse("press", 0, 0));
  s.set(9);
  assert.equal(s.dragging, false);
  s.handle(mouse("press", 0, 0));
  ui.destroy();
  assert.equal(s.value, 9);
  assert.equal(s.dragging, false);
  assert.throws(() => s.set(2), /closed/);
});

test("older builds missing interaction exports still support other screen operations", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_slider_set: undefined, tidal_pane_pointer: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.slider(10), /matching/);
  assert.throws(() => ui.paneMap(10, 20), /matching/);
  assert.equal(ui.measure("海"), 2);
});

test("gestures deliver each click immediately and end a series after three releases", async t => {
  const ui = await screen(t);
  const g = ui.gesture();
  const region = ui.region({ x: 6, y: 2, width: 16, height: 8 }).region({ x: 1, y: 1 });
  assert.equal(g.sync(region), "ignored");
  assert.equal(g.handle(mouse("press", 6, 3), 0), "ignored");
  const start = 2 ** 32 + 12345;
  for (const [i, count] of [1, 2, 3, 1].entries()) {
    const now = start + 410 * i;
    assert.equal(g.handle(mouse("press", 7, 3), now), "pressed");
    assert.deepEqual([g.held, g.dragging, g.clicks], [true, false, count]);
    assert.equal(g.sync(region), "ignored");
    assert.equal(g.handle({ ...mouse("release", 7, 3), button: "none" }, now + 10), "clicked");
    assert.deepEqual([g.held, g.dragging, g.clicks], [false, false, count]);
  }
  assert.equal(g.handle(mouse("press", 7, 3), start), "pressed");
  assert.equal(g.clicks, 1);
  assert.equal(g.handle(mouse("release", 6, 3), start + 1), "released");
  assert.equal(g.clicks, 0);
  assert.equal(g.handle(mouse("press", 7, 3), start + 2), "pressed");
  assert.equal(g.handle({ ...mouse("move", 7, 3), button: "none" }, start + 3), "cancelled");
  assert.equal(g.handle(mouse("release", 7, 3), start + 4), "ignored");
});

test("gesture pixel slop and cancellation survive scratch growth and repeated resizes", async t => {
  const ui = await screen(t);
  const g = ui.gesture({ slopPx: 3, repeatMs: 0 });
  const px = (kind, offset) => mouse(kind, 6, 4, { x: 60 + offset, y: 85, cellWidth: 10, cellHeight: 21 });
  g.sync(ui);
  assert.equal(g.handle(px("press", 0), 1), "pressed");
  ui.text(0, 0, "ab海".repeat(50000));
  assert.equal(g.handle(px("move", 3), 2), "ignored");
  assert.equal(g.handle(px("move", 4), 3), "dragged");
  assert.ok(g.dragging);
  assert.equal(g.handle(px("release", 1), 4), "released");
  assert.equal(g.clicks, 0);
  assert.equal(g.handle(px("press", 0), 5), "pressed");
  assert.equal(g.handle(mouse("move", 6, 4), 6), "cancelled");
  assert.equal(g.handle(px("press", 0), 7), "pressed");
  assert.equal(g.handle({ ...px("release", 0), cancelled: true }, 8), "cancelled");
  assert.equal(g.handle(px("press", 0), 9), "pressed");
  ui.resize(10, 5);
  ui.resize(32, 12);
  assert.deepEqual([g.held, g.dragging, g.clicks], [false, false, 0]);
  assert.equal(g.sync(ui), "cancelled");
  assert.equal(g.handle(px("release", 0), 10), "ignored");
  assert.equal(g.sync(ui), "ignored");
  assert.equal(g.handle(px("press", 0), 11), "pressed");
  assert.equal(g.handle({ type: "focus", focused: false }, 12), "cancelled");
});

test("gesture rejects invalid input without weakening lifetime checks", async t => {
  const ui = await screen(t);
  for (const options of [false, [], null]) assert.throws(() => ui.gesture(options), TypeError);
  for (const options of [{ repeatMs: -1 }, { slopPx: 65536 }, { repeatMs: 2 ** 32 }])
    assert.throws(() => ui.gesture(options), RangeError);
  const g = ui.gesture();
  const foreign = await screen(t);
  assert.throws(() => g.sync(foreign.region({})), TypeError);
  g.sync(ui);
  g.handle(mouse("press", 1, 1), 4);
  for (const ms of [-1, Infinity, NaN, 1.5, 2 ** 53, 0n]) {
    assert.throws(() => g.handle(mouse("release", 1, 1), ms), RangeError);
    assert.ok(g.held);
  }
  assert.throws(() => g.handle(mouse("release", 1, 1, {
    x: 0, y: 0, cellWidth: 10, cellHeight: 21,
  }), 5), RangeError);
  assert.ok(g.held);
  g.cancelPointer();
  assert.equal(g.cancel(), "ignored");
  ui.destroy();
  assert.deepEqual([g.held, g.dragging, g.clicks], [false, false, 0]);
  assert.throws(() => g.sync(ui), /closed/);
});

test("paste and Alt shortcuts roll back a held slider before bubbling", async t => {
  const ui = await screen(t), slider = ui.slider(10, 3), focus = new Focus();
  ui.draw(view(slider, { id: "volume" }), { focus });
  for (const event of [{ type: "paste", text: "volume" }, { ...key("char"), text: "s", alt: true }]) {
    assert.ok(focus.dispatch(mouse("press", 31, 0)));
    assert.equal(slider.value, 10);
    assert.equal(focus.dispatch(event), false);
    assert.equal(slider.value, 3);
    assert.equal(focus.capturedId, undefined);
    assert.ok(focus.dispatch(mouse("release", 31, 0)));
    assert.equal(slider.value, 3);
  }
});

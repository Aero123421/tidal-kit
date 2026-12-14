import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Brush, Focus, Tidal, TracePlot, view } from "tidal-kit";

const mouse = (kind, x, y, pixel) => ({ type: "mouse", kind, x, y, button: "left", pixel });
const key = (code, shift = false) => ({ type: "key", code, shift });
const pixel = x => ({ x, y: 32, cellWidth: 8, cellHeight: 16 });

async function screen(t, w = 18, h = 5) {
  const ui = await Tidal.create(w, h);
  t.after(() => ui.destroy());
  return ui;
}

test("Braille traces preserve gaps, clipped crossings and typed subarray bounds", async t => {
  const ui = await screen(t, 1, 2);
  const data = Float32Array.of(-999, 1, NaN, 0, Infinity, 1, -Infinity, 999);
  const p = ui.trace(data.subarray(1, 7));
  assert.ok(p instanceof TracePlot);
  assert.equal(ui.snapshot(), "⠉\n⡀");
  assert.deepEqual(p.extent, { min: 0, max: 1 });
  assert.equal(p.count, 6);
  data.fill(0);
  ui.trace([1, 0, 1, NaN, 0, 1]);
  assert.equal(ui.snapshot(), "⣿\n⣿");
  const extent = { min: -1, max: 1 };
  ui.trace([-2, 2], { extent });
  assert.equal(ui.snapshot(), "⢸\n⡇");
  ui.trace([2, 3], { extent });
  assert.equal(ui.snapshot(), " \n ");
  assert.deepEqual(p.at(0, 0), { first: 0, end: 6 });
  assert.equal(p.valueAtDot(0), 1);
  assert.equal(p.valueAtDot(7), 0);
  assert.equal(p.valueAt(2), null);
  assert.equal(p.dot(2, NaN), null);
  assert.equal(p.dot(2, 2), null);
  const gaps = ui.trace([NaN, Infinity, -Infinity]);
  assert.equal(gaps.extent, null);
  assert.equal(gaps.valueAt(1), null);
  assert.deepEqual(gaps.at(0, 1), { first: 0, end: 3 });
  assert.equal(ui.trace([]).at(0, 0), null);
});

test("plot hits and inverse geometry use absolute cell and dot coordinates in nested regions", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 1, y: 1, width: 12 }).region({ x: 1, y: 1, height: 2 });
  ui.fill(0, 0, ui.width, ui.height, "#");
  for (const count of [1, 6, 10, 11, 13, 20, 157]) {
    const p = pane.trace(new Float32Array(count), { x: 1, width: 99 });
    assert.deepEqual(p.area, { x: 3, y: 2, width: 10, height: 2 });
    assert.equal(p.band(count), null);
    assert.equal(p.at(2, 2), null);
    assert.equal(p.at(3, 4), null);
    assert.equal(p.dotAt(6, 7), null);
    assert.equal(p.selection(null), null);
    assert.deepEqual(p.selection({ first: 0, end: 0xffffffff }), p.area);
    for (let i = 0; i < count; i++) {
      const point = p.dot(i, 0);
      const bucket = p.dotAt(point.x, point.y);
      assert.ok(bucket.first <= i && i < bucket.end);
      assert.equal(p.valueAtDot(point.y), 0);
      const band = p.band(i);
      const col = p.at(band.x, band.y);
      assert.ok(col.first <= i && i < col.end);
      assert.deepEqual(p.selection(bucket), band);
    }
  }
  assert.equal(ui.cellAt(2, 2).text, "#");
  assert.equal(ui.cellAt(13, 3).text, "#");
  const hidden = pane.trace([1, 2], { width: 0 });
  assert.equal(hidden.band(1), null);
  assert.equal(hidden.valueAt(2), null);
});

test("brush previews style whole columns and keep committed sample indices on other lanes", async t => {
  const ui = await screen(t), brush = new Brush();
  const pane = ui.region({ x: 3, y: 1, width: 10, height: 2 });
  const data = new Float32Array(100).fill(NaN);
  const style = { fg: 1, bg: 2, attrs: Attr.bold };
  const selected = { fg: 3, bg: 4, attrs: Attr.underline };
  assert.equal(brush.handle(key("home")), "ignored");
  assert.throws(() => brush.set({ first: 1, end: 3 }), /sync/);
  assert.equal(brush.sync(pane, data.length), null);
  brush.set({ first: 40, end: 200 });
  assert.deepEqual(brush.range, { first: 40, end: 100 });
  assert.equal(brush.handle(mouse("press", 5, 2)), "preview");
  assert.equal(brush.handle(mouse("move", 8, 4)), "preview");
  assert.deepEqual(brush.range, { first: 20, end: 60 });
  const plot = pane.trace(data, { style, selected, brush, highlight: { first: 0, end: 100 } });
  assert.deepEqual(plot.selection(brush.range), { x: 5, y: 1, width: 4, height: 2 });
  assert.deepEqual(ui.cellAt(4, 1), { text: " ", width: 1, ...style });
  assert.deepEqual(ui.cellAt(8, 2), { text: " ", width: 1, ...selected });
  ui.trace(data, { x: 3, y: 3, width: 10, highlight: brush.range });
  assert.equal(ui.cellAt(5, 3).attrs, Attr.reverse);
  assert.equal(brush.handle(mouse("release", 0, 0)), "changed");
  assert.deepEqual(brush.range, { first: 0, end: 30 });
  assert.equal(brush.cursor, 0);
  assert.equal(brush.handle(key("right")), "changed");
  assert.deepEqual(brush.range, { first: 29, end: 30 });
  brush.handle(key("page_up", true));
  assert.deepEqual(brush.range, { first: 19, end: 30 });
  assert.equal(brush.handle(key("enter")), "ignored");
  brush.set(null);
  assert.equal(brush.cursor, null);
});

test("subcell drag events use pixel halves and cancel on stale units or lost capture", async t => {
  const ui = await screen(t), brush = new Brush();
  const draw = () => ui.trace(new Float32Array(80), { brush, x: 2, y: 2, width: 4, height: 1 });
  draw();
  const press = mouse("press", 2, 2, pixel(20));
  assert.equal(brush.handle(press), "preview");
  assert.deepEqual(brush.range, { first: 10, end: 20 });
  assert.equal(brush.handle(mouse("release", 2, 2, pixel(19))), "changed");
  const saved = { first: 0, end: 20 };
  assert.deepEqual(brush.range, saved);
  for (const end of [mouse("release", 2, 2), key("escape"), { type: "focus", focused: false },
    { ...press, cancelled: true }, { ...press, kind: "release", cancelled: true }]) {
    brush.handle(press);
    draw();
    assert.equal(brush.dragging, true);
    assert.equal(brush.handle(end), "cancelled");
    assert.equal(brush.dragging, false);
    assert.deepEqual(brush.range, saved);
    assert.equal(brush.handle(mouse("release", 4, 2)), "ignored");
  }
  brush.handle(press);
  brush.handle(key("right"));
  assert.equal(brush.cursor, 19);
  assert.equal(brush.cancel(), "ignored");
  brush.handle(press);
  ui.resize(20, 6);
  assert.equal(brush.handle(mouse("release", 3, 2)), "cancelled");
  assert.equal(brush.cursor, 19);
  draw();
  brush.handle(press);
  assert.deepEqual(brush.sync(ui, 8), { first: 7, end: 8 });
  assert.equal(brush.dragging, false);
});

test("Focus cancels captured brushes when their controller is removed", async t => {
  const ui = await screen(t), focus = new Focus(), brush = new Brush();
  const control = {
    draw(grid, bounds) { grid.trace([4, 5, 6], { ...bounds, brush }); },
    handle(e) { return brush.handle(e) !== "ignored"; },
    cancelPointer() { brush.cancel(); },
  };
  ui.draw(view(control, { id: "lane" }), { focus });
  focus.dispatch(mouse("press", 0, 0));
  focus.dispatch(mouse("move", 17, 5));
  assert.deepEqual(brush.range, { first: 0, end: 3 });
  ui.draw(view(() => {}), { focus });
  assert.equal(brush.range, null);
  assert.equal(brush.dragging, false);
});

test("bad samples, styles, extents and pointer records never change a plot or preview", async t => {
  const ui = await screen(t), brush = new Brush();
  const samples = [3, 4, 5];
  ui.trace(samples, { brush });
  brush.handle(mouse("press", 0, 0));
  const preview = brush.range;
  ui.render();
  for (const bad of [new Float32Array(1048577), [3, "4"], [null], [1e200], new Uint32Array(2)])
    assert.throws(() => ui.trace(bad));
  for (const options of [
    { extent: { min: 2, max: 1 } }, { extent: {} }, { extent: { min: 1, max: Infinity } },
    { extent: { min: 0, max: 1e200 } }, { width: -1 }, { selected: { attrs: 64 } },
    { style: { fg: 0x1000000 } }, { selected: "bad" }, { highlight: { first: 10, end: 3 } }, { brush: {} },
  ]) assert.throws(() => ui.trace(samples, { brush, ...options }));
  assert.throws(() => brush.sync(ui, 1048577), RangeError);
  assert.throws(() => brush.set({ first: 1, end: -1 }), RangeError);
  for (const bad of [{ cellHeight: 0 }, { x: 65536 }, { x: 20 }, { y: -1 }])
    assert.throws(() => brush.handle(mouse("release", 0, 2, { ...pixel(0), ...bad })), RangeError);
  assert.deepEqual(brush.range, preview);
  assert.equal(brush.dragging, true);
  assert.equal(ui.render().length, 0);
});

test("maximum traces reuse aligned scratch and queries reacquire views after Wasm growth", async t => {
  const instantiate = WebAssembly.instantiate;
  let allocations = 0;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    const grow = fn => (...args) => {
      const result = fn(...args);
      api.memory.grow(1);
      return result;
    };
    return { exports: { ...api,
      tidal_alloc(n) { if (n > 1048576) allocations++; return api.tidal_alloc(n); },
      tidal_trace_draw: grow(api.tidal_trace_draw),
      tidal_trace_hit: grow(api.tidal_trace_hit),
      tidal_brush_event: grow(api.tidal_brush_event),
    } };
  });
  const ui = await screen(t), brush = new Brush();
  const data = new Float32Array(1048576);
  data[2] = 1;
  const p = ui.trace(data, { brush });
  assert.equal(ui.cellAt(0, 0).text, "⡇");
  brush.handle(key("end"));
  assert.equal(brush.cursor, data.length - 1);
  assert.equal(p.at(ui.width - 1, 0).end, data.length);
  ui.trace(data, { brush });
  ui.measure("a".repeat(1048576));
  ui.trace(data, { brush });
  assert.equal(allocations, 1);
  assert.throws(() => ui.measure("a".repeat(1048577)), RangeError);
});

test("user getters run before staging and a closed screen cannot strand a preview", async t => {
  const ui = await screen(t), other = await screen(t);
  const brush = new Brush();
  const p = ui.trace([3, 2, 1], { brush });
  brush.set({ first: 1, end: 2 });
  brush.handle(mouse("press", 0, 0));
  const values = [3, 2, 1];
  Object.defineProperty(values, "1", { get() {
    ui.trace(new Float32Array(400000));
    return p.at(0, 0).first;
  } });
  const next = ui.trace(values, { brush, selected: { get bg() { ui.measure("海"); return 237; } } });
  assert.deepEqual(next.extent, { min: 0, max: 3 });
  assert.equal(ui.cellAt(0, 0).bg, 237);
  assert.throws(() => ui.trace([1], { get style() { ui.destroy(); return {}; } }), /open screen/);
  assert.throws(() => p.at(0, 0), /closed/);
  assert.equal(brush.dragging, false);
  assert.deepEqual(brush.range, { first: 1, end: 2 });
  other.trace([1, 2, 3], { brush });
  assert.equal(brush.handle(mouse("release", 0, 0)), "ignored");
  assert.equal(brush.cursor, 1);
});

test("directional selections keep the active end across a window rebase", async t => {
  const ui = await screen(t), brush = new Brush();
  brush.sync(ui, 10);
  brush.setDirectional(2, 6, true);
  assert.equal(brush.cursor, 2);
  assert.equal(brush.handle(key("left", true)), "changed");
  assert.deepEqual(brush.range, { first: 1, end: 6 });
  assert.throws(() => brush.setDirectional(2, 6, 1), TypeError);
  assert.throws(() => brush.setDirectional(6, 2, false), RangeError);
  assert.equal(brush.cursor, 1);
  brush.setDirectional(5, 20, false);
  assert.equal(brush.cursor, 9);
  brush.setDirectional(5, 5, true);
  assert.equal(brush.range, null);
});

test("optional series and directional selection exports leave legacy operations available", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_series_nearest: undefined, tidal_series_points: undefined,
      tidal_brush_set_directional: undefined } };
  });
  const ui = await screen(t), brush = new Brush(), axis = ui.scale(0, 1, 0, 10);
  assert.equal(axis.project(0.5), 5);
  assert.throws(() => axis.nearest([1], 1), /matching/);
  assert.throws(() => axis.points(axis, [1], [1]), /matching/);
  brush.sync(ui, 10);
  brush.set({ first: 0, end: 4 });
  assert.throws(() => brush.setDirectional(0, 4, true), /matching/);
  assert.equal(brush.cursor, 3);
});

import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Tidal, button, themes } from "./index.js";
import { CanvasRenderer } from "./canvas.js";

test("switching between a terminal and multiple previews never shares a diff", async t => {
  const ui = await Tidal.create(32, 3);
  t.after(() => ui.destroy());
  const a = Symbol("preview"), b = Symbol("preview");
  ui.text(0, 0, "東京");
  const full = ui.render();
  assert.ok(full.length > 0);
  for (const destination of [a, b, undefined, b, a]) {
    assert.deepEqual(ui.render(destination), full);
    assert.equal(ui.render(destination).length, 0);
    for (const invalid of [null, 0, "preview", {}, Object(a)]) {
      assert.throws(() => ui.render(invalid), TypeError);
      assert.equal(ui.render(destination).length, 0);
    }
  }
  ui.text(4, 0, "!");
  const edit = ui.render(a);
  assert.ok(edit.length > 0 && edit.length < full.length);
  ui.invalidate();
  assert.deepEqual(ui.render(a), ui.render());
});

// Geometry and failure paths use blank frames without a DOM. Chromium
// checks the actual letterforms and pixel colors in playground/canvas_check.py.
function context(width, height) {
  return {
    canvas: { width, height }, fillText() {}, setTransform() {}, save() {}, restore() {},
    fillRect() { this.rects++; }, rects: 0,
  };
}

test("rejected frames do not consume a diff, and loss of context retires pointer hits", async t => {
  const ctx = context(80, 32);
  const ui = await Tidal.create(8, 2);
  t.after(() => ui.destroy());
  assert.throws(() => new CanvasRenderer(null), TypeError);
  assert.throws(() => new CanvasRenderer(ctx, { fontFamily: " " }), TypeError);
  for (const fontScale of [0, -1, 1.01, Infinity, NaN, ".8"]) {
    assert.throws(() => new CanvasRenderer(ctx, { fontScale }), RangeError);
  }
  assert.throws(() => new CanvasRenderer(ctx, { fg: 0x1000000 }), RangeError);
  const renderer = new CanvasRenderer(ctx);
  assert.equal(renderer.point(0, 0), null);
  for (const rows of [0, -1, 1.5, 3, "1"]) {
    assert.throws(() => renderer.present(ui, { rows }), RangeError);
  }
  assert.equal(ctx.rects, 0);
  ui.clear(0x14202e);
  const full = renderer.present(ui);
  assert.ok(full > 0 && ctx.rects > 0);
  const count = ctx.rects;
  assert.equal(renderer.present(ui), 0);
  assert.equal(ctx.rects, count);
  assert.deepEqual(renderer.point(79.9, 31.5),
    { x: 7, y: 1, pixel: { x: 79, y: 31, cellWidth: 10, cellHeight: 16 } });
  for (const p of [-1, NaN, Infinity, "0", 80]) {
    assert.equal(renderer.point(p, 0), null);
    assert.equal(renderer.point(0, p), null);
  }
  ctx.isContextLost = () => true;
  assert.equal(renderer.point(0, 0), null);
  assert.throws(() => renderer.present(ui), /unavailable/);
  ctx.isContextLost = () => false;
  assert.equal(renderer.present(ui), full);
  ctx.canvas.width = 7;
  assert.throws(() => renderer.present(ui), /smaller/);
  ctx.canvas.width = 80;
  assert.equal(renderer.present(ui, { rows: 1 }), full);
  assert.equal(renderer.point(0, 31).y, 0);
  assert.equal(renderer.present(ui), full);
  assert.equal(renderer.point(0, 31).y, 1);
  ui.destroy();
  assert.equal(renderer.point(1, 1), null);
});

test("frame invalidation during a draw forces a complete retry", async t => {
  const ctx = context(60, 32);
  const renderer = new CanvasRenderer(ctx);
  const ui = await Tidal.create(6, 2);
  t.after(() => ui.destroy());
  const full = renderer.present(ui);
  ui.clear(0x1e2530);
  const original = ctx.fillRect;
  ctx.fillRect = () => {
    assert.equal(renderer.point(1, 1), null);
    assert.throws(() => renderer.present(ui), /already/);
    renderer.invalidate();
  };
  assert.throws(() => renderer.present(ui), /changed during/);
  ctx.fillRect = original;
  assert.equal(renderer.point(0, 0), null);
  assert.ok(renderer.present(ui) >= full);
  assert.equal(renderer.present(ui), 0);
});

test("disabled high-contrast buttons retain text contrast after canvas attributes", async t => {
  const ui = await Tidal.create(1, 1), ctx = context(8, 16);
  t.after(() => ui.destroy());
  const paints = [];
  ctx.fillRect = () => paints.push(parseInt(ctx.fillStyle.slice(1), 16));
  const renderer = new CanvasRenderer(ctx);
  // A solid glyph samples the final ink without a DOM font or antialiasing.
  const control = button("█", { id: "off", disabled: true });
  for (const theme of [themes.highContrastDark, themes.highContrastLight]) {
    for (const mode of ["rgb", "indexed", "mono"]) {
      ui.setMode(mode);
      ui.draw(control, { theme });
      paints.length = 0;
      renderer.present(ui);
      assert.equal(paints.length, 2);
      if (mode === "mono") assert.ok(ui.cellAt(0, 0).attrs & Attr.dim);
      else assert.ok(ui.contrastRatio(paints[1], paints[0], "rgb") >= 7);
    }
  }
  ui.setMode("rgb");
  ui.draw(control);
  assert.ok(ui.cellAt(0, 0).attrs & Attr.dim);
});

test("terminal width guards never become canvas text or move the next glyph", async t => {
  const ui = await Tidal.create(6, 1), ctx = context(60, 16);
  t.after(() => ui.destroy());
  if (!globalThis.Path2D) {
    globalThis.Path2D = class { rect() {} };
    t.after(() => { delete globalThis.Path2D; });
  }
  const glyphs = [];
  let left;
  ctx.translate = x => { left = x; };
  ctx.clip = () => {};
  ctx.fillText = (ch, x, y, width) => glyphs.push([ch, left, width]);
  const screen = new CanvasRenderer(ctx);
  ui.text(1, 0, "✌︎🌊Z");
  // Include both encodings of an erase of one cell regardless of the
  // linked core's choice of terminal width guards.
  for (const erase of ["\x1b[X", "\x1b[1X"]) {
    const wire = new TextEncoder().encode("\x1b[1;2H" + erase + "✌︎\x1b[2X🌊Z");
    const render = t.mock.method(ui, "render", () => wire);
    assert.equal(screen.present(ui), wire.length);
    render.mock.restore();
    assert.deepEqual(glyphs, [["✌︎", 10, 10], ["🌊", 20, 20], ["Z", 40, 10]]);
    glyphs.length = 0;
  }
  assert.ok(screen.present(ui) > 0);
  assert.deepEqual(glyphs, [["✌︎", 10, 10], ["🌊", 20, 20], ["Z", 40, 10]]);
  glyphs.length = 0;
  ui.text(2, 0, "🎉");
  assert.ok(screen.present(ui) > 0);
  assert.deepEqual(glyphs, [["🎉", 20, 20]]);
});

import { test } from "node:test";
import assert from "node:assert/strict";
import { Tidal } from "tidal-kit";
import { ImageDeck } from "tidal-kit/attachments";

const blocks = " ▘▝▀▖▌▞▛▗▚▐▜▄▙▟█";
const white = 0xffffff;

async function deck(t, options) {
  const d = await ImageDeck.create({ mode: "cells", ...options });
  t.after(() => d.destroy());
  return d;
}

function source(d, width, height, color, id = "image") {
  const rgb = new Uint8Array(width * height * 3);
  for (let i = 0; i < width * height; i++) {
    const c = color(i % width, Math.floor(i / width));
    rgb[i * 3] = c >>> 16;
    rgb[i * 3 + 1] = c >>> 8;
    rgb[i * 3 + 2] = c;
  }
  d.putRGB(id, width, height, rgb);
}

function runs(d, cols = 1, rows = 1, x = 0, y = 0) {
  const result = [];
  const ui = {
    width: x + cols, height: y + rows,
    fill(left, top, width, height, ch, { fg, bg }) {
      assert.equal(height, 1);
      const mask = blocks.indexOf(ch);
      assert.ok(mask >= 0);
      const colors = [1, 2, 4, 8].map(bit => mask & bit ? fg : bg);
      result.push({ left, top, width, colors });
    },
  };
  assert.ok(d.draw(ui, "image", { x, y, cols, rows }));
  return result;
}

test("every two-color quadrant pattern survives, with single-column glyphs", async t => {
  const d = await deck(t);
  const ui = await Tidal.create(5, 5);
  t.after(() => ui.destroy());
  for (let mask = 0; mask < 16; mask++) {
    assert.equal(ui.measure(blocks[mask]), 1);
    const colors = [1, 2, 4, 8].map(bit => mask & bit ? 0 : white);
    source(d, 2, 4, (x, y) => colors[x + 2 * (y >> 1)]);
    assert.deepEqual(runs(d)[0].colors, colors);
  }
});

test("auto on a standard terminal fits the closest two RGB clusters", async t => {
  for (const [name, value] of Object.entries({ TERM: "xterm-256color", NO_COLOR: "", SSH_TTY: "tty" })) {
    const old = process.env[name];
    process.env[name] = value;
    t.after(() => { if (old === undefined) delete process.env[name]; else process.env[name] = old; });
  }
  const d = await deck(t, { mode: "auto" });
  assert.equal(d.mode, "cells");
  const colors = [0xf02010, 0x001020, 0xf42412, 0x021826];
  source(d, 2, 4, (x, y) => colors[x + 2 * (y >> 1)]);
  assert.deepEqual(runs(d)[0].colors, [0xf22211, 0x011423, 0xf22211, 0x011423]);
});

test("area reduction averages checkerboards and weights fractional edges", async t => {
  const d = await deck(t);
  source(d, 8, 16, (x, y) => (x + y) % 2 ? white : 0);
  assert.deepEqual(runs(d)[0].colors, Array(4).fill(0x808080));
  source(d, 3, 6, x => [0x101010, 0x161616, 0x1c1c1c][x]);
  assert.deepEqual(runs(d)[0].colors, [0x121212, 0x1a1a1a, 0x121212, 0x1a1a1a]);
});

test("thin dark and light strokes retain more contrast than a plain box filter", async t => {
  const d = await deck(t);
  for (const field of [white, 0]) {
    source(d, 16, 32, x => x === 1 ? white - field : field);
    const [tl, tr, bl, br] = runs(d)[0].colors;
    assert.deepEqual([tr, bl, br], [field, tl, field]);
    const contrast = Math.abs((field & 255) - (tl & 255));
    assert.ok(contrast > 32 && contrast < 128);
  }
});

test("letterboxed runs follow pane movement, resizing and thumbnail eviction", async t => {
  const matte = 0x223344, cyan = 0x00ffff;
  const d = await deck(t, { maxEntries: 1, maxVisible: 1, background: matte });
  source(d, 4, 4, () => cyan);
  for (const offset of [0, 3]) {
    const expected = [];
    for (let y = offset; y < offset + 2; y++) {
      for (const [x, width, c] of [[0, 2, matte], [2, 4, cyan], [6, 2, matte]]) {
        expected.push({ left: x + offset, top: y, width, colors: Array(4).fill(c) });
      }
    }
    assert.deepEqual(runs(d, 8, 2, offset, offset), expected);
  }
  assert.deepEqual(runs(d, 2, 1), [{ left: 0, top: 0, width: 2, colors: Array(4).fill(cyan) }]);
  source(d, 4, 4, () => 0, "other");
  assert.equal(d.draw({ width: 2, height: 1 }, "image"), false);
  source(d, 4, 4, () => white);
  assert.deepEqual(runs(d, 2, 1)[0].colors, Array(4).fill(white));
  assert.throws(() => runs(d, 1024, 1025), /cell count/);
});

test("repeated text updates leave quadrant previews unchanged in the ANSI diff", async t => {
  const d = await deck(t);
  const ui = await Tidal.create(80, 26);
  t.after(() => ui.destroy());
  source(d, 160, 96, (x, y) => (x + (y >> 1)) % 2 ? 0 : white);
  function redraw(log) {
    ui.clear();
    d.begin();
    d.draw(ui, "image", { cols: 80, rows: 24 });
    ui.text(1, 25, log);
    return new TextDecoder().decode(ui.render());
  }
  assert.match(redraw("one"), /[▚▞]/);
  assert.equal(redraw("one"), "");
  const diff = redraw("two");
  assert.match(diff, /two/);
  assert.doesNotMatch(diff, /[\u2580-\u259f]/);
});

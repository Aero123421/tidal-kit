// Measure the image-only stream sent by ImageDeck, using Review's two
// checked-in PNGs. No model, browser, terminal emulator, or network needed.
import { readFile } from "node:fs/promises";
import { strict as assert } from "node:assert";
import { ImageDeck } from "../bindings/js/attachments.js";
import { PixelSurface } from "../bindings/js/pixels.js";

const dimensions = [[120, 33], [140, 36], [190, 38]];
const options = { mode: "kitty", maxWidth: 1280, maxHeight: 960,
  maxBytes: 16 * 1024 * 1024, background: 0xf9f8f3 };
const surface = await PixelSurface.create(1, 1);
const assets = {};
try {
  for (const name of ["desktop", "mobile"]) {
    const png = await readFile(new URL("../examples/review/" + name + ".png", import.meta.url));
    surface.loadPNG(png);
    const { width, height } = surface;
    assets[name] = { width, height, original: surface.rgb() };
    if (name === "desktop") {
      surface.rect(1, 1, 18, 8, { color: 0xa12345 });
      assets[name].edit = surface.rgb();
    }
  }
} finally {
  surface.destroy();
}
async function run(width, height) {
  const deck = await ImageDeck.create(options);
  const { desktop, mobile } = assets;
  const sidebar = width >= 128 ? Math.min(38, Math.floor(width / 3)) : 0;
  const x = sidebar + 1, content = width - sidebar - 2, rows = height - 9;
  const ratio = desktop.width / desktop.height, next = mobile.width / mobile.height;
  const cols = Math.max(20, Math.min(content - 22, Math.round((content - 2) * ratio / (ratio + next))));
  const ui = { width, height };
  async function show() {
    deck.begin();
    assert.ok(deck.draw(ui, "desktop", { x, y: 5, cols, rows }));
    assert.ok(deck.draw(ui, "mobile", { x: x + cols + 2, y: 5, cols: content - cols - 2, rows }));
    let recorded = 0;
    const result = await deck.present(chunk => { recorded += chunk.length; });
    assert.equal(result.bytes, recorded);
    return result;
  }
  try {
    deck.putRGB("desktop", desktop.width, desktop.height, desktop.original);
    deck.putRGB("mobile", mobile.width, mobile.height, mobile.original);
    const first = await show();
    const idle = await show();
    assert.equal(idle.bytes, 0);
    deck.putRGB("desktop", desktop.width, desktop.height, desktop.edit);
    const change = await show();
    assert.equal(change.sent, 1);
    return { width, height, first, idleBytes: idle.bytes, change };
  } finally {
    await deck.close(() => {});
    await deck.destroy();
  }
}
const samples = [];
for (const [width, height] of dimensions) samples.push(await run(width, height));
console.log(JSON.stringify({ node: process.version, zlib: process.versions.zlib, samples }, null, 2));

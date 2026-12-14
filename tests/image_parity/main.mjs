import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Tidal } from "../../bindings/js/index.js";
import { PixelSurface, Transform } from "../../bindings/js/pixels.js";

const core = readFileSync(process.argv[2]);
const wasm = readFileSync(process.argv[3]);
const p = await PixelSurface.create(48, 32, wasm);
const path = p.path([
  ["move", 3, 3], ["line", 17, 3], ["quadratic", 23, 4, 19, 13],
  ["cubic", 17, 18, 2, 19, 3, 3], ["close"],
  ["move", 7, 7], ["line", 11, 7], ["line", 11, 10], ["line", 7, 10], ["close"],
], { tolerance: 0.125 });
const transform = new Transform().scale(1.5, 1.25).translate(4, 2);
const stroke = { transform, thickness: 1.75, color: 0xffdf97, opacity: 211 / 255 };
const bounds = path.bounds({ transform, thickness: 1.5 });
assert.ok(bounds.minY === 5 && bounds.contains(19, 5));
const q = path.nearest(19, 2.75, { transform });
assert.deepEqual([q.x, q.y, q.distance, q.t, q.segment], [19, 5.75, 3, 0.5, 0]);
const flipped = new Transform().scale(2, -4).translate(8, 12);
assert.deepEqual(flipped.vector(3, 5), { x: 6, y: -20 });
assert.deepEqual(flipped.inverse().point(14, -8), { x: 3, y: 5 });
p.clear(0x172330)
  .fillPath(path, { transform, rule: "evenodd", color: 0x64ced3, opacity: 178 / 255 })
  .strokePath(path, stroke);
process.stdout.write(Buffer.from([p.width, p.height, path.contains(17, 12, { transform }),
  path.contains(17, 12, { transform, rule: "nonzero" }), path.containsStroke(9, 6, stroke)]));
process.stdout.write(p.rgb());
path.destroy();

const view = p.viewport(20, 20);
const dest = p.layer(50, 26);
try {
  assert.deepEqual(view.pixelAt(2, 1), null);
  assert.deepEqual(view.pixelAt(10, 10), { x: 24, y: 16 });
  dest.clear(0x03172f).drawView(p, view, { x: 1, y: 2 });
  view.zoomAt(4, 10, 10).drag(2.5, -1.25).resize(22, 18);
  assert.deepEqual(view.pixelAt(11, 9), { x: 22, y: 16 });
  dest.drawView(p, view, { x: 24, y: 1, sampling: "nearest", opacity: 221 / 255 });
  dest.clip(42, 15, 7, 9, layer => {
    layer.drawView(p, view, { x: 39, y: 13, sampling: "linear", opacity: 197 / 255 });
  });
  process.stdout.write(dest.rgb());
} finally {
  dest.destroy();
}

const { gradientScene } = await import(process.argv[4]);
const { traceScene } = await import(process.argv[5]);
const { atlasScene } = await import(process.argv[6]);
process.stdout.write(await gradientScene(wasm));
process.stdout.write(await traceScene(wasm));
process.stdout.write(await atlasScene(wasm, readFileSync(0)));

p.resize(13, 7);
p.gradient(0, 0, 13, 7, { top: 0x123456, bottom: 0x341142 })
  .clip(2, 1, 9, 5, c => {
    c.rect(0, 2, 8, 5, { radius: 2, color: 0x20cf95, opacity: 170 / 255 });
    c.line(1, 6, 10, 0, { thickness: 1.5, color: 0xffcc66, opacity: 204 / 255 });
  })
  .circle(10, 4, 2, { color: 0x759bff, opacity: 180 / 255 })
  .pixel(12, 0, 0xff0099);
const rgb = p.rgb();
process.stdout.write(rgb);

for (const fit of ["contain", "stretch", "cover"]) {
  for (const mode of ["quadrants", "half", "mono", "auto"]) {
    const ui = await Tidal.create(10, 5, core);
    if (mode === "auto") assert(ui.setMode("mono"));
    const opts = { x: 2, y: 1, width: 12, height: 7, fit,
      mode: mode === "auto" ? "quadrants" : mode, background: 0x345678 };
    p.drawTo(ui, opts);
    process.stdout.write(ui.snapshot() + "\0");
    process.stdout.write(ui.render());
    process.stdout.write("\0");
    ui.drawRGB(13, 7, rgb, opts);
    assert.equal(ui.render().length, 0);
    ui.destroy();
  }
}
p.destroy();

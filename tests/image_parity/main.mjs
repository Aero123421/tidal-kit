import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Tidal } from "../../bindings/js/index.js";
import { PixelSurface } from "../../bindings/js/pixels.js";

const core = readFileSync(process.argv[2]);
const p = await PixelSurface.create(13, 7, readFileSync(process.argv[3]));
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

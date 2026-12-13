// Compile this client against the actual npm package. Match the same
// 48 x 32 reference bitmap as the shared and static native SDK tests.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import type { AppOptions } from "tidal-kit";
import { PixelSurface, Transform, type PathCommand, type VectorPath } from "tidal-kit/pixels";

const commands = [
  ["move", 3, 3], ["line", 17, 3], ["quadratic", 23, 4, 19, 13],
  ["cubic", 17, 18, 2, 19, 3, 3], ["close"],
  ["move", 7, 7], ["line", 11, 7], ["line", 11, 10], ["line", 7, 10], ["close"],
] as const satisfies readonly PathCommand[];

const surface = await PixelSurface.create(48, 32);
const path: VectorPath = surface.path(commands, { tolerance: 0.125 });
const transform = new Transform().scale(1.5, 1.25).translate(4, 2);
const stroke = { transform, thickness: 1.75, color: 0xffdf97, opacity: 211 / 255 };
surface.clear(0x172330)
  .fillPath(path, { transform, rule: "evenodd", color: 0x64ced3, opacity: 178 / 255 })
  .strokePath(path, stroke);
assert.equal(path.contains(17, 12, { transform }), false);
assert.equal(path.contains(17, 12, { transform, rule: "nonzero" }), true);
assert.equal(path.containsStroke(9, 6, stroke), true);
assert.equal(createHash("sha256").update(surface.rgb()).digest("hex"),
  "094569f334080fb6902f19cc2ab855c3368dbd0306baf267a2c2772b52e0436f");

// Check narrowing when the host has no pixel report and falls back to cells.
const app: AppOptions = {
  images: "auto", mouse: true, hover: true, mousePixels: "auto", measureCells: true,
  draw(_, frame) { if (frame.cellPixels) assert(frame.cellPixels.width > 0); },
  onEvent(event) {
    if (event.type === "mouse" && event.pixel) {
      const { x, y, cellWidth, cellHeight } = event.pixel;
      assert.equal(Math.floor(x / cellWidth), event.x);
      assert.equal(Math.floor(y / cellHeight), event.y);
    }
  },
};
assert.equal(app.mousePixels, "auto");
path.destroy();
surface.destroy();

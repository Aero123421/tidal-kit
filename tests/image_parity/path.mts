// Compile this client against the actual npm package. Match the same
// 48 x 32 reference bitmap as the shared and static native SDK tests.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import type { AppOptions } from "tidal-kit";
import { PixelSurface, Transform, type PathCommand, type VectorPath, type ImageViewport } from "tidal-kit/pixels";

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
const bounds = path.bounds({ transform, thickness: 1.5 });
assert.ok(bounds && bounds.minY === 5 && bounds.contains(19, 5));
const n = path.nearest(19, 2.75, { transform });
assert.ok(n);
assert.deepEqual([n.x, n.y, n.distance, n.t, n.segment], [19, 5.75, 3, 0.5, 0]);
const flipped = new Transform().scale(2, -4).translate(8, 12);
assert.deepEqual(flipped.vector(3, 5), { x: 6, y: -20 });
assert.deepEqual(flipped.inverse().point(14, -8), { x: 3, y: 5 });
assert.equal(createHash("sha256").update(surface.rgb()).digest("hex"),
  "094569f334080fb6902f19cc2ab855c3368dbd0306baf267a2c2772b52e0436f");

// Exercise the packaged declarations and the same viewport bitmap as the native clients.
const view: ImageViewport = surface.viewport(20, 20);
const dest = surface.layer(50, 26);
assert.equal(view.pixelAt(2, 1), null);
assert.deepEqual(view.pixelAt(10, 10), { x: 24, y: 16 });
dest.clear(0x03172f).drawView(surface, view, { x: 1, y: 2 });
assert.equal(dest.colorAt(0, 0), 0x03172f);
view.zoomAt(4, 10, 10).drag(2.5, -1.25).resize(22, 18);
assert.deepEqual(view.pixelAt(11, 9), { x: 22, y: 16 });
dest.drawView(surface, view, { x: 24, y: 1, sampling: "nearest", opacity: 221 / 255 });
dest.clip(42, 15, 7, 9, layer => {
  layer.drawView(surface, view, { x: 39, y: 13, sampling: "linear", opacity: 197 / 255 });
});
assert.equal(createHash("sha256").update(dest.rgb()).digest("hex"),
  "616000cddaff8a4ce1f09e950e481f2d22b90935c6b8a4985d65cf853f64e0eb");
dest.destroy();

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

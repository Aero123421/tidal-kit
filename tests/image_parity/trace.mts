// Run the same fixture directly in Node and after strict TypeScript compilation.
import { PixelSurface } from "tidal-kit/pixels";

export async function traceScene(wasm = new Uint8Array()) {
  const surface = await PixelSurface.create(36, 27, wasm);
  try {
    const sparse = [0, 7, NaN, 4, Infinity, -2, 9];
    const dense = new Float32Array(97).fill(1);
    dense[6] = 7;
    dense[81] = 6;
    dense[96] = 0;
    dense.fill(NaN, 32, 58);
    surface.clear(0x07101f);
    const options = { x: 2, y: 1, width: 32, height: 11, columns: 4, extent: { min: 0, max: 7 } };
    try {
      surface.trace(sparse, { ...options, thickness: 17 });
      throw new Error("Invalid stroke accepted");
    } catch (error) {
      if (!(error instanceof RangeError)) throw error;
    }
    const lanes = [surface.trace(sparse, options)];
    surface.clip(2, 15, 25, 11, c => {
      lanes.push(c.trace(dense, { ...options, y: 15, width: 28,
        thickness: 2.25, color: 0xe68047, opacity: 183 / 255 }));
    });
    const points = [];
    for (const [lane, values] of [sparse, dense].entries()) {
      for (const [i, v] of values.entries()) {
        const point = lanes[lane].point(i, v);
        if (point) points.push(4 * point.x, 4 * point.y);
        else points.push(255, 255);
      }
    }
    return new Uint8Array([...points, ...surface.rgb()]);
  } finally {
    surface.destroy();
  }
}

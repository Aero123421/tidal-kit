// Run unchanged in Node and after strict TypeScript compilation.
import { PixelSurface } from "tidal-kit/pixels";

export async function atlasScene(wasm = new Uint8Array(), atlas = new Uint8Array()) {
  const surface = await PixelSurface.create(48, 54, wasm);
  try {
    surface.clear(0);
    surface.setAtlas(atlas);
    const label = "海g月";
    const metrics = new DataView(new ArrayBuffer(3 * 32));
    for (const [row, size] of [16, 15, 16].entries()) {
      if (row === 2) surface.clearAtlas();
      const font = { size, bold: true, tracking: 0.375 };
      const m = surface.metrics(label, font);
      const advance = surface.text(2, row * 18, label, { ...font, color: 0xffffff });
      if (advance !== m.advance || surface.measure(label, font) !== m.advance)
        throw new Error("Draw and measure disagree");
      const fields = [m.advance, m.baseline, m.left, m.top, m.right, m.bottom];
      fields.forEach((v, i) => metrics.setFloat32(32 * row + 4 * i, v, true));
      metrics.setUint32(32 * row + 24, m.fallback, true);
      metrics.setUint32(32 * row + 28, m.missing, true);
    }
    return new Uint8Array([...new Uint8Array(metrics.buffer), ...surface.rgb()]);
  } finally {
    surface.destroy();
  }
}

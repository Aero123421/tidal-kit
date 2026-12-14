// This client runs both directly in Node and after strict TypeScript compilation.
import { Gradient, PixelSurface, Transform } from "tidal-kit/pixels";

export async function gradientScene(wasm = new Uint8Array()) {
  const stops = [
    { offset: 0, color: 0x123456 },
    { offset: 0.5, color: 0xd34e73, opacity: 192 / 255 },
    { offset: 0.5, color: 0x34dda0, opacity: 240 / 255 },
    { offset: 1, color: 0xff0022, opacity: 0 },
  ];
  const linear = new Gradient({ kind: "linear", spread: "repeat", from: [20, 14], to: [28, 14], stops });
  const radial = new Gradient({ kind: "radial", spread: "reflect", from: [20, 14], to: [28, 14], stops });
  const sweep = new Gradient({ kind: "sweep", spread: "pad", from: [20, 14], to: [28, 14], stops });
  const p = await PixelSurface.create(48, 32, wasm);
  const path = p.path([
    ["move", 3, 3], ["line", 17, 3], ["quadratic", 23, 4, 19, 13],
    ["cubic", 17, 18, 2, 19, 3, 3], ["close"],
    ["move", 7, 7], ["line", 11, 7], ["line", 11, 10], ["line", 7, 10], ["close"],
  ], { tolerance: 0.125 });
  try {
    const samples = [];
    for (const paint of [linear, radial, sweep]) {
      for (const [x, y] of [[20, 14], [24, 14], [14, 14], [20, 4], [30, 14]]) {
        const { color, opacity } = p.sampleGradient(paint, x, y);
        samples.push(color >>> 16, (color >>> 8) & 255, color & 255, Math.round(opacity * 255));
      }
    }
    const transform = new Transform().scale(1.5, 1.25).translate(4, 2);
    p.clear(0x0e1624).clip(10, 3, 29, 19, c => {
      c.paintRect(2, 4, 34, 23, { gradient: linear, radius: 7, opacity: 205 / 255 })
        .fillPath(path, { gradient: radial, transform, rule: "nonzero", opacity: 183 / 255 })
        .strokePath(path, { gradient: sweep, transform, thickness: 2.25, opacity: 229 / 255 });
    });
    const arcs = p.path([
      ["arc", 39, 23, 6, 6, 0, -Math.PI / 2], ["line", 39, 23], ["close"],
      ["arc", 35, 27, 10, 3, 0.25, 4.25], ["close"],
    ], { tolerance: 0.125 });
    try {
      p.fillPath(arcs, { gradient: sweep, rule: "evenodd", opacity: 199 / 255 })
        .strokePath(arcs, { thickness: 1.25, color: 0xffda86, opacity: 231 / 255 });
    } finally {
      arcs.destroy();
    }
    return new Uint8Array([...samples, ...p.rgb(), ...p.encodePNG()]);
  } finally {
    path.destroy();
    p.destroy();
  }
}

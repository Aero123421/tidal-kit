import { Brush, Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(12, 6, wasm);
  const sparse = ui.trace([0, 7, NaN, -1, 1], {
    x: 1, y: 1, width: 9, height: 2, extent: { min: 0, max: 7 }, highlight: { first: 2, end: 3 },
  });
  const data = new Float32Array([0, 1, 7, 2, NaN, 4, 4, Infinity, 3, 6, 7, 3, 1, 2, -Infinity, 6,
    5, 4, 2, 0, 7, 4, 5, 2, 1, 1, 3, 6, 7, NaN, 4, 0]);
  const brush = new Brush();
  const draw = () => ui.trace(data, { x: 4, y: 4, width: 11, height: 4, brush });
  const p = draw();
  const gap = sparse.band(2), point = sparse.dot(1, 7);
  const cell = p.at(6, 4), dot = p.dotAt(13, 16), peak = p.dot(10, data[10]);
  if (!gap || !point || !cell || !dot || !peak || p.area.width !== 8 || p.area.height !== 2 ||
      p.count !== 32 || p.extent?.min !== 0 || p.extent.max !== 7 || p.valueAt(4) !== 5.5 || p.valueAtDot(16) !== 7)
    throw new Error("Bad trace geometry");
  const geometry = [gap.x, gap.width, point.x, point.y, cell.first, cell.end,
                    dot.first, dot.end, peak.x, peak.y].join(",");

  const mods = { ctrl: false, alt: false, shift: false };
  const pixel = { cellWidth: 10, cellHeight: 16 };
  const steps = [
    () => brush.handle({ ...mods, type: "mouse", button: "left", kind: "press", x: 6, y: 4, pixel: { ...pixel, x: 65, y: 64 } }),
    () => brush.handle({ ...mods, type: "mouse", button: "left", kind: "move", x: 8, y: 2, pixel: { ...pixel, x: 80, y: 32 } }),
    () => brush.handle({ ...mods, type: "mouse", button: "left", kind: "release", x: 4, y: 4, pixel: { ...pixel, x: 40, y: 64 } }),
    () => brush.handle({ ...mods, type: "key", code: "end", text: "", shift: true }),
    () => brush.handle({ ...mods, type: "mouse", button: "left", kind: "press", x: 5, y: 4 }),
    () => brush.handle({ ...mods, type: "key", code: "escape", text: "" }),
  ];
  const frames = steps.flatMap(step => {
    const effect = ["ignored", "preview", "changed", "cancelled"].indexOf(step());
    const plot = draw(), range = brush.range, band = plot.selection(range);
    if (!range || !band) throw new Error("Missing selection");
    const state = [effect, range.first, range.end, brush.cursor, +brush.dragging, band.x, band.width];
    const frame = [state.join(","), ui.snapshot(), ui.render().slice()];
    draw();
    if (ui.render().length) throw new Error("Unexpected redraw");
    return frame;
  });
  ui.destroy();
  return [geometry, ...frames];
}

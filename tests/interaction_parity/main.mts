import { Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(12, 7, wasm);
  const pane = ui.paneMap(128, 32, { x: 3, y: 1, width: 8, height: 4 });
  const mods = { ctrl: false, alt: false, shift: false };
  const pixel = { x: 44, y: 34, cellWidth: 8, cellHeight: 16 };
  const hit = pane?.pointer({ ...mods, type: "mouse", button: "left", kind: "press", x: 5, y: 2, pixel });
  const edge = pane?.unproject(11, 0, "clamp");
  if (!pane || !hit || !edge || pane.unproject(11, 2, "inside")) throw new Error("Bad pane hit");
  const cell = pane.project(hit.x, hit.y);
  const geometry = [hit.x, hit.y, cell.x, cell.y, Math.floor(edge.x), Math.floor(edge.y)].join(",");

  const h = ui.slider(100, 25, 15), v = ui.slider(100, 25);
  const theme = { muted: 0x959fbc, edge: 0x303a55, surface: 0x24223d };
  const steps = [
    () => h.handle({ ...mods, type: "key", code: "right", text: "", shift: true }),
    () => h.handle({ ...mods, type: "mouse", button: "left", kind: "press", x: 5, y: 2, pixel }),
    () => h.handle({ ...mods, type: "mouse", button: "left", kind: "move", x: 5, y: 2, pixel: { ...pixel, x: 47 } }),
    () => h.handle({ ...mods, type: "key", code: "escape", text: "" }),
    () => v.handle({ ...mods, type: "mouse", button: "left", kind: "press", x: 1, y: 6 }),
    () => v.handle({ ...mods, type: "mouse", button: "left", kind: "release", x: 1, y: 0 }),
  ];
  const frames = steps.flatMap((step, i) => {
    const active = i < 4 ? h : v;
    const effect = ["ignored", "preview", "changed", "cancelled"].indexOf(step());
    h.draw(ui, { x: 3, y: 2, width: 11, height: 1, focused: active === h, theme });
    v.draw(ui, { x: 1, y: 1, width: 1, height: 8, axis: "rows", focused: active === v, theme });
    return [[effect, active.value, +active.dragging].join(","), ui.snapshot(), ui.render()];
  });
  frames.push(ui.renderInline(), ui.renderInline(), ui.render());
  ui.destroy();
  return [geometry, ...frames];
}

import { Attr, Tidal } from "tidal-kit";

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
  ui.clear(0x101820);
  const style = { fg: 0x90abc0, bg: 0x101820, attrs: Attr.dim };
  ui.text(8, 2, "NEXT", style);
  const child = ui.region({ x: 1, y: 1, width: 7, height: 4 }).region({ x: 1, y: 1, width: 20, height: 8 });
  if (child.text(0, 0, "A海e\u0301B🌊", style) !== 5) throw new Error("bad fit");
  child.text(2, 1, "👩‍💻x", style);
  frames.push(ui.snapshot(), ui.render());
  child.restyle({ x: 2, y: 0, width: 8, height: 2, bg: 0x407080, opacity: 128,
                  add: Attr.underline, remove: Attr.dim });
  frames.push(ui.render());
  child.restyle({ x: 1, y: 0, width: 1, height: 1, fg: 0xff0000 });
  frames.push(ui.render());
  for (const highContrast of [false, true]) {
    const t = ui.themeFromColors({ bg: 0xfaf3e8, fg: 0x414b60, accent: 0xee7400, highContrast });
    frames.push([t.bg, t.fg, t.muted, t.edge, t.accent, t.surface].join(","));
  }
  const bar = ui.hints([
    { key: "Ctrl+E", label: "export" },
    { key: "F2", label: "保存", compact: "", priority: 3 },
    { key: "?", label: "help", compact: "", priority: 2 },
  ], { x: 1, y: 5, width: 10, gap: 1, align: "right", pressed: 1 });
  if (bar.shown !== 2 || bar.hit(0) !== null || bar.hit(1) !== 1 || bar.hit(9) !== 2 ||
      !bar.spans[2].compact || bar.hit(8) !== null) throw new Error("Bad shortcut row");
  frames.push(ui.snapshot(), ui.render());
  const layer = ui.captureLayer({ x: 2, y: 2, width: 6, height: 2 });
  ui.clear(0x101820);
  ui.text(0, 1, "..海.....", style);
  ui.text(0, 4, "............", style);
  ui.drawLayer(layer, { x: 3, y: 1, width: 6, height: 2 });
  ui.drawLayer(layer, { x: 1, y: 4, width: 4, height: 2, sourceX: 2, skipSpaces: true });
  layer.destroy();
  frames.push(ui.snapshot(), ui.render());
  ui.clear(0x101820);
  const validation = { message: "重複", minInput: 6 };
  for (const [x, y, width] of [[2, 1, 10], [1, 4, 11]]) {
    const form = ui.formRow("名", { ...validation, status: "invalid", x, y, width, height: 2 });
    const measured = ui.measureFormRow(width, 2, "名", { ...validation, status: "invalid" });
    if (JSON.stringify(form) !== JSON.stringify(measured) || form.stacked !== (width === 10)) throw new Error("Bad form layout");
    ui.text(x + form.input.x, y + form.input.y, "Ada", style);
  }
  frames.push(ui.snapshot(), ui.render());

  ui.clear(0x101820);
  const strip = ui.region({ x: 1, y: 1, width: 10, height: 5 });
  const harbor = ui.themePreset("harbor");
  const actions = [{ key: "e\u0301", label: "編集" }, { key: "海", label: "Go", compact: "" }, { key: "?", label: "Help" }];
  for (const [top, height] of [[0, 4], [4, 1]]) {
    const layout = strip.hintBar(actions, {
      y: top, width: 20, height, variant: "toolbar", align: "center", wrap: true, padding: 0, separator: "·",
      theme: harbor, primary: 0, trailing: 1, hovered: 0, selected: 1, pressed: 2, disabled: [2],
      surface: { fg: harbor.muted, bg: harbor.bg, attrs: Attr.reverse },
      label: { fg: 0xabcdef, bg: 0x123456, attrs: Attr.italic },
      divider: ui.designStyle("keycap", { theme: harbor, focused: true }),
    });
    if (layout.background !== harbor.muted) throw new Error("Bad reversed background");
    if (layout.variant !== (top ? "keycaps" : "toolbar")) throw new Error("Bad hint variant");
    let hits = "";
    for (let y = 0; y < height; y++) {
      for (let x = 0; x < 10; x++) hits += layout.hit(x, y) ?? ".";
    }
    frames.push(hits);
  }
  for (const [i, label] of ["Play", "Pause"].entries()) {
    const playback = ui.hintBar([{ key: "P", label }, { key: "Q" }], { y: i * 6, height: 1, reserve: [7] });
    if (playback.hit(6, 0) !== (i ? 0 : null) || playback.hit(9, 0) !== 1) throw Error("Bad reserved width");
  }
  frames.push(ui.snapshot(), ui.render());
  ui.destroy();
  return [geometry, ...frames];
}

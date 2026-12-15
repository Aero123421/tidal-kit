import { Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(46, 7, wasm);
  const area = ui.region({ x: 3, y: 1, width: 55, height: 8 });
  // Match the native palette while preserving the separate JS defaults.
  const theme = { muted: 0x959fbc, edge: 0x303a55, surface: 0x24223d };
  const p = ui.picker(["east", "東京", "west", "東京", "京橋", "north"], { multiple: true });
  p.setChecked(5);
  const mods = { ctrl: false, alt: false, shift: false, text: "" };
  const steps = [
    () => p.handle({ ...mods, type: "key", code: "char", text: "京" }),
    () => p.handle({ ...mods, type: "key", code: "f2" }),
    () => p.handle({ ...mods, type: "key", code: "down", shift: true }),
    () => p.handle({ ...mods, type: "key", code: "down", shift: true }),
    () => p.handle({ ...mods, type: "key", code: "up", shift: true }),
    () => p.handle({ ...mods, type: "key", code: "char", text: "橋" }),
    () => {
      p.setReviewEnabled(true);
      return p.handle({ ...mods, type: "key", code: "f3" });
    },
    () => p.handle({ ...mods, type: "key", code: "f2" }),
    () => p.handle({ ...mods, type: "key", code: "down" }),
    () => p.handle({ ...mods, type: "key", code: "escape" }),
    () => p.handle({ ...mods, type: "key", code: "enter" }),
  ];
  const frames = steps.flatMap((step, i) => {
    const effect = step();
    if (effect.type !== (i === steps.length - 1 ? "confirmed" : "changed"))
      throw new Error("Unexpected picker effect");
    p.draw(area, { theme });
    if (p.confirmation !== "checked" || !p.canConfirm) throw new Error("Missing checked set");
    const indices = effect.type === "confirmed" ? effect.indices : p.checked;
    return [[p.count, p.selected, ...indices].join(","), ui.snapshot(), ui.render().slice()];
  });
  p.reset();
  const compact = ui.region({ x: 3, y: 1, width: 32, height: 1 });
  p.handle({ ...mods, type: "key", code: "char", text: "東" });
  p.draw(compact, { theme });
  p.handle({ ...mods, type: "key", code: "down" });
  const status = () => p.confirmation;
  if (p.selected !== 3 || status() !== "stale") throw new Error("Expected a stale compact preview");
  p.draw(compact, { theme });
  if (status() !== "current" || p.checked.length) throw new Error("Expected the current row");
  p.destroy();
  ui.destroy();
  return frames;
}

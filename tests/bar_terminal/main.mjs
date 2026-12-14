import { runApp } from "../../bindings/js/index.js";
import { PixelSurface } from "../../bindings/js/pixels.js";

const pixels = await PixelSurface.create(1, 1);
let state = "";
try {
  await runApp({
    images: "kitty",
    onEvent(e) { if (e.type === "key") state = e.text; },
    draw(ui) {
      ui.clear();
      const label = state === "u" ? "保存" : "Save";
      const items = [{ key: "S", label }, { key: "?", label: "Help" }];
      const bar = pixels.presentHintBar(ui, items, {
        x: 2, y: 1, width: ui.width - 4, height: 1,
        variant: "segmented", primary: 0, trailing: 1, pressed: 1,
      });
      if (bar.shown !== 2 || !ui.snapshot().includes(label)) throw Error("missing shortcut");
      if (bar.background !== ui.themePreset("default").surface) throw Error("wrong background");
      if (state === "m") ui.text(24, 1, "Menu");
    },
  });
} finally { pixels.destroy(); }

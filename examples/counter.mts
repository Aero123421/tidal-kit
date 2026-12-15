import { runApp, box, column, text, type InputEvent } from "../bindings/js/index.js";
const hints = ["Enter / click  +1       Esc  quit", "Enter +1 Esc", "Enter Esc", "Esc"];
let count = 0;
await runApp({
  mouse: true,
  draw(ui) {
    // The border and padding cost four cells on each axis.
    const framed = ui.width >= 37 && ui.height >= 7;
    const width = framed ? ui.width - 4 : ui.width;
    const fits = (s: string) => ui.measure(s) <= width;
    const label = [`カウント   ${count}`, String(count)].find(fits) ?? "…";
    const rows = [text(label, { fg: 0x69e1e5 }), text(hints.find(fits) ?? "")];
    ui.draw(framed ? box({ padding: 1, gap: 1 }, ...rows) : column({}, ...rows));
  },
  onEvent(e: InputEvent, { stop }) {
    if (e.type === "key" && e.code === "escape") stop();
    if (e.type === "key" && e.code === "enter") count++;
    if (e.type === "mouse" && e.kind === "press" && e.button === "left") count++;
  },
});

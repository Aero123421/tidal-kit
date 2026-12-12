import { runApp, box, text, type InputEvent } from "../bindings/js/index.js";
let count = 0;
await runApp({
  mouse: true,
  draw(ui) {
    ui.draw(box({ padding: 1, gap: 1 },
      text(`カウント   ${count}`, { fg: 0x69e1e5 }),
      text("Enter / click  +1       Esc  quit")));
  },
  onEvent(e: InputEvent, { stop }) {
    if (e.type === "key" && e.code === "escape") stop();
    if (e.type === "key" && e.code === "enter") count++;
    if (e.type === "mouse" && e.kind === "press" && e.button === "left") count++;
  },
});

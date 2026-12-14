import { runApp, Attr, box, row, column, text, progress, spacer } from "./index.js";

const bg = 0x0b101b, edge = 0x28344c, dim = 0x8496b7, mint = 0x6fe4c1;
const modes = [
  { name: "Undertow", fg: 0x74e5ff, cycles: 1.5, speed: 0.8 },
  { name: "Resonance", fg: 0xbb97ff, cycles: 3.0, speed: 1.4 },
  { name: "Harmonics", fg: 0xff9a86, cycles: 5.0, speed: 2.2 },
];
const tau = Math.PI * 2;

function scene(ui, time, mode, paused) {
  const w = ui.width, h = ui.height;
  const { fg, name, cycles, speed } = modes[mode];
  if (w < 50 || h < 16) {
    ui.draw(text("TIDAL   50 × 16 minimum    q quit", { fg, bg }));
    return;
  }

  // A composed header, meters and shortcuts. Direct drawing shares the same grid.
  ui.clear(bg);
  ui.draw(row({ bg, gap: 2 },
    text("/// TIDAL", { fg, attrs: Attr.bold }),
    text("Signal lab", { fg: dim }),
    spacer(),
    text(paused ? "Ⅱ  HOLD" : "●  LIVE", { fg: paused ? dim : mint }),
    text("ZIG / WASM", { fg: dim }),
  ), { x: 2, y: 1, width: w - 4, height: 1 });

  const phase = time * speed;
  const envelope = 0.68 + Math.sin(time * 1.3) * 0.22;
  const panelH = h - 10;
  ui.panel(2, 3, w - 4, panelH, { fg: edge, bg });
  ui.text(5, 3, ` 0${mode + 1}  ${name} `, { fg, bg });
  const width = (w - 10) * 2, height = (panelH - 2) * 4;
  const y0 = 16 + height / 2;
  for (let x = 5; x < w - 5; x += 5) {
    ui.text(x, Math.floor(y0 / 4), "·", { fg: edge, bg });
  }
  for (let layer = 2; layer >= 0; layer--) {
    const color = [fg, 0x4966a0, 0x293956][layer];
    let prev;
    for (let i = 0; i < width; i++) {
      const t = i / width;
      const wave = Math.sin(t * cycles * tau - phase + layer * 0.53)
        + Math.sin(t * 2.2 * cycles * tau + phase * 1.4) * 0.26;
      const y = Math.round(y0 + wave * envelope * height * 0.38 * Math.sin(Math.PI * t));
      if (i) ui.line(i + 9, prev, i + 10, y, color);
      prev = y;
    }
  }

  const meter = (label, n, color) => column({ flex: 1, gap: 1 },
    row({ height: 1 }, text(label, { fg: dim }), spacer(),
      text(Math.round(n * 100) + "%", { fg: color })),
    progress(n, { fg: color }),
  );
  ui.draw(box({ bg, border: edge, paddingX: 2 },
    row({ gap: 3 }, meter("Level", envelope, fg), meter("Rate", speed / 2.5, mint),
      meter("Phase", (phase / tau) % 1, 0xbb97ff)),
  ), { x: 2, y: h - 7, width: w - 4, height: 5 });
  ui.draw(text(`1 2 3  mode     space  ${paused ? "play" : "pause"}     q  quit`, { bg, fg: dim }),
    { x: 2, y: h - 1, width: w - 4, height: 1 });
}


let mode = 0, time = 0, paused;
await runApp({
  interruptPaste: true,
  fps: 30,
  focus: true,
  animating: () => !paused,
  mouse: true,
  draw(ui, { delta, reducedMotion }) {
    paused ??= reducedMotion;
    if (!paused) time += delta;
    scene(ui, time, mode, paused);
  },
  onEvent(event, { stop }) {
    if (event.type === "mouse" && event.kind === "press") {
      if (event.button === "left") paused = !paused;
      else if (event.button === "wheel_down") mode = (mode + 1) % 3;
      else if (event.button === "wheel_up") mode = (mode + 2) % 3;
    }
    if (event.type !== "key" || event.alt || event.ctrl) return;
    if (event.text === "q" || event.code === "escape") stop();
    else if (event.text === " ") paused = !paused;
    else if (event.code === "right") mode = (mode + 1) % 3;
    else if (event.code === "left") mode = (mode + 2) % 3;
    else if (/^[123]$/.test(event.text)) mode = Number(event.text) - 1;
  },
});

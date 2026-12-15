// The same paint() works with a Canvas 2D host via scene.blit(ctx).
import { Tidal, runApp } from "tidal-kit";
import { PixelSurface } from "tidal-kit/pixels";
import { isMain, previewArgs } from "./starter-preview.js";

const tones = [0x86ecfd, 0xffaf75, 0xe699fc];
export function paint(s, seconds, theme = 0) {
  const color = tones[theme], t = seconds * 0.8;
  s.gradient(0, 0, 640, 360, { top: 0x071226, bottom: 0x14102a })
    .glow(395, 122, 300, { color, opacity: 0.3 });
  for (let i = 0; i < 28; i++) {
    const p = i * 0.044;
    const x = 365 + 122 * Math.sin(t + 2 * p);
    const y = 170 + 61 * Math.cos(2 * t + 3 * p);
    s.border(x - 108, y - 108, 216, 216,
      { color, opacity: 0.24 + 0.62 * p, radius: 108, thickness: 1.3 });
  }
  s.glass(48, 98, 274, 164, { radius: 24, blur: 12, tint: 0x152139, opacity: 0.56 })
    .border(48, 98, 274, 164, { radius: 24, color, opacity: 0.53 });
  s.text(73, 129, "T I D A L    /    0" + (theme + 1), { color, size: 15, bold: true });
  s.text(71, 164, "Halo", { size: 56, bold: true, tracking: -1 });
}

export function drawControls(ui, theme, paused) {
  const y = ui.height - 1, wide = ui.width >= 42;
  const bg = 0x071226, label = { fg: 0xd0d9ea, bg };
  if (wide) ui.text(1, y, "Halo", label);

  // Reserve the same width for both states so the other keys stay put.
  const items = [
    { key: "Space", label: paused ? "play " : "pause", priority: 1 },
    { key: "Q", label: "quit", compact: "", priority: 2 },
  ];
  if (ui.width >= 22) items.unshift({ key: "1–3", label: "color " + (theme + 1), compact: "" });
  ui.hints(items, { x: wide ? 9 : 0, y, key: { fg: tones[theme], bg }, label });
}

export function createPlayer(s) {
  let theme = 0, time = 0, paused, visible = false;
  return {
    images: "auto", interruptPaste: true, focusedInput: true, focus: true,
    fps: 18, animating: () => visible && !paused,
    draw(ui, { delta, focused, reducedMotion = false }) {
      paused ??= reducedMotion;
      // Stop the frame timer while only the controls fit. Resize wakes the app.
      visible = ui.height > 2;
      ui.clear(0x071226);
      if (visible) {
        if (focused && !paused) time += Math.min(delta, 0.1);
        paint(s, time, theme);
        s.drawTo(ui, { height: ui.height - 2, monochrome: !!process.env.NO_COLOR });
      }
      drawControls(ui, theme, paused);
    },
    onEvent(event, { stop }) {
      if (event.type !== "key" || event.ctrl || event.alt) return;
      if (event.text?.toLowerCase() === "q" || event.code === "escape") stop();
      else if (event.text === " ") paused = !paused;
      else if (/^[123]$/.test(event.text)) theme = Number(event.text) - 1;
    },
  };
}

export async function start() {
  const { preview, width, height } = previewArgs(process.argv.slice(2), 96, 30);
  const s = await PixelSurface.create(640, 360);
  const app = createPlayer(s);
  try {
    if (process.argv.includes("--frame")) {
      if (process.stdout.isTTY) throw new Error("Redirect the RGB frame to a file");
      paint(s, 0);
      process.stdout.write("P6\n640 360\n255\n");
      process.stdout.write(s.rgb());
    } else if (preview || process.argv.includes("--snapshot")) {
      const ui = await Tidal.create(width, height);
      try {
        app.draw(ui, { delta: 0, focused: true });
        if (preview) return process.stdout.write(ui.snapshot());
        const bytes = ui.render().length;
        if (!bytes || ui.render().length) throw new Error("Invalid frame");
        console.log(JSON.stringify({ bytes, width: s.width, height: s.height }));
      } finally { ui.destroy(); }
    } else await runApp(app);
  } finally { s.destroy(); }
}

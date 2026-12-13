// The same paint() works with a Canvas 2D host via scene.blit(ctx).
import { Tidal, runApp } from "tidal-kit";
import { PixelSurface } from "tidal-kit/pixels";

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

export async function start() {
  const s = await PixelSurface.create(640, 360);
  let theme = 0, time = 0, paused = /^(1|on|true)$/i.test(process.env.TIDAL_REDUCED_MOTION ?? "");
  function draw(ui, { delta, focused }) {
    if (focused && !paused) time += Math.min(delta, 0.1);
    paint(s, time, theme);
    ui.clear(0x071226);
    if (ui.height > 2) s.drawTo(ui, { height: ui.height - 2, monochrome: !!process.env.NO_COLOR });
    ui.text(1, ui.height - 1, "Halo    1–3 color    Space " + (paused ? "play" : "pause") + "    Q quit",
      { fg: tones[theme], bg: 0x071226 });
  }
  try {
    if (process.argv.includes("--frame")) {
      if (process.stdout.isTTY) throw new Error("Redirect the RGB frame to a file");
      paint(s, 0);
      process.stdout.write("P6\n640 360\n255\n");
      process.stdout.write(s.rgb());
    } else if (process.argv.includes("--snapshot")) {
      const ui = await Tidal.create(96, 30);
      try {
        draw(ui, { delta: 0, focused: true });
        const bytes = ui.render().length;
        if (!bytes || ui.render().length) throw new Error("Invalid frame");
        console.log(JSON.stringify({ bytes, width: s.width, height: s.height }));
      } finally { ui.destroy(); }
    } else await runApp({
      images: "auto", interruptPaste: true,
      fps: 18, focus: true, draw, animating: () => !paused,
      onEvent(event, { stop }) {
        if (event.type !== "key" || event.ctrl || event.alt) return;
        if (event.text?.toLowerCase() === "q" || event.code === "escape") stop();
        else if (event.text === " ") paused = !paused;
        else if (/^[123]$/.test(event.text)) theme = Number(event.text) - 1;
      },
    });
  } finally { s.destroy(); }
}

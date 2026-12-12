import {
  Attr, box, button, column, createEffect, createMemo, createSignal, onCleanup,
  progress, render, row, spacer, text,
} from "tidal-kit-solid";

const bg = 0x0b111d, edge = 0x26354c, dim = 0x92a5ba, mint = 0x6be5c9;
const colors = [mint, 0x7cafff, 0xb699ff, 0xff99b8, 0xffc18a];
const reduced = /^(1|yes|true|on)$/i;
const still = reduced.test(process.env.REDUCE_MOTION) || reduced.test(process.env.TIDAL_REDUCED_MOTION);

await render(({ frame, stop, onInput, size }) => {
  const [level, setLevel] = createSignal(70);
  const [phase, setPhase] = createSignal(0);
  const [playing, setPlaying] = createSignal(!still);
  const active = createMemo(() => playing() && frame().focused);
  createEffect(() => {
    if (!active()) return;
    const timer = setInterval(() => setPhase(n => (n + 1) % 180), 50);
    onCleanup(() => clearInterval(timer));
  });
  const adjust = step => setLevel(n => Math.max(0, Math.min(100, n + step)));
  const toggle = () => setPlaying(p => !p);
  onInput(e => {
    if (e.type !== "key" || e.ctrl || e.alt) return;
    if (e.code === "escape" || e.text === "q") stop();
    if (e.text === "p") toggle();
    if (e.code === "left") adjust(-5);
    if (e.code === "right") adjust(5);
  });

  return () => {
    const { width, height } = size();
    if (width < 44 || height < 16) return text("44 × 16 minimum   q quit", { fg: mint, bg });
    const t = phase() * Math.PI / 90;
    const channels = colors.map((fg, i) => {
      const wave = 0.6 + 0.24 * Math.sin(t + i) + 0.16 * Math.cos(t * 3 - 0.5 * i);
      return row({ height: 1, gap: 2 },
        text("0" + (i + 1), { fg }),
        progress(wave * level() / 100, { flex: 1, fg }),
      );
    });
    return column({ paddingX: 2, paddingY: 1, gap: 1, bg },
      row({ height: 1 },
        text("TIDAL  /  SOLID", { fg: mint, attrs: Attr.bold }),
        spacer(), text(active() ? "● LIVE" : "Ⅱ HOLD", { fg: mint })),
      box({ border: edge, paddingX: 2, flex: 1, justify: "center" },
        row({ height: 1 }, text("Signal mix", { fg: dim }), spacer(),
          text(`Level ${level()}%`, { fg: mint })),
        ...channels),
      row({ gap: 2, height: 1 },
        button(playing() ? "Pause" : "Play", { id: "play", onActivate: toggle }),
        button("Lower", { id: "down", onActivate: () => adjust(-5) }),
        button("Raise", { id: "up", onActivate: () => adjust(5) })),
      text("← → level   p play/pause   Tab   q quit", { fg: dim }),
    );
  };
}, { mouse: true, focus: true });

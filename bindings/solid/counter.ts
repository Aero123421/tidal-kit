import { render, createSignal, button, box, text, type Setup } from "tidal-kit-solid";

const counter: Setup = ({ onInput, stop, size }) => {
  const [count, set] = createSignal(0);
  onInput(e => { if (e.type === "key" && e.text === "q") stop(); });
  return () => box({ paddingX: 1 },
    text(`Width ${size().width} / Clicks ${count()}`),
    button("Increment", { id: "add", onActivate: () => set(n => n + 1) }));
};

await render(counter, { mouse: true });

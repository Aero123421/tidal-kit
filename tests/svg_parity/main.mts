// Run the same client in Node and after strict TypeScript compilation.
import { Attr, Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(10, 2, wasm);
  try {
    const colors = { fg: 0x69e1e5, bg: 0x111827 };
    const attrs = Attr.bold | Attr.italic | Attr.underline;
    ui.text(1, 0, "<&>e\u0301海👩‍💻", { ...colors, attrs });
    ui.render();
    ui.text(1, 1, "██▌⢁", colors);
    const options = { vectorDots: true };
    const result = [ui.snapshotSvg(), ui.snapshotSvg(options), ui.render().slice()];
    ui.setMode("indexed");
    result.push(ui.snapshotSvg(options));
    ui.setMode("mono");
    result.push(ui.snapshotSvg(options), ui.render().slice());
    return result;
  } finally {
    ui.destroy();
  }
}

// Run unchanged in Node and after strict TypeScript compilation.
import { Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(12, 3, wasm);
  const style = { fg: 0x77ffcc, bg: 0x101520 };
  const text = "✓\x1b[2J\n名";
  try {
    ui.text(0, 0, "海 e\u0301", style);
    const packets = [
      ui.renderLive("update"),
      ui.renderLive("update"),
      ui.renderLive("log", { text }),
    ];

    ui.text(1, 2, "15%", style);
    packets.push(
      ui.renderLive("update", { plain: true }),
      ui.renderLive("clear", { plain: true }),
      ui.renderLive("log", { text, plain: true }),
      ui.renderLive("finish", { plain: true }),
      ui.renderLive("update"),
    );

    ui.resize(8, 1);
    ui.text(0, 0, "完了", style);
    packets.push(
      ui.renderLive("update"),
      ui.renderLive("clear"),
      ui.renderLive("clear"),
      ui.renderLive("finish"),
      ui.renderLive("clear"),
    );
    return packets;
  } finally {
    ui.destroy();
  }
}

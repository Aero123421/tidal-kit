import { TestScreen } from "tidal-kit/testing";

export async function run(wasm = new Uint8Array()) {
  const records = [];
  for (const inlineRows of [0, 2]) {
    let useJson = false, confirmed = false;
    const screen = await TestScreen.create({
      width: 16, height: 4, wasm, inlineRows, focusedInput: true,
      draw(ui) {
        ui.clear();
        ui.text(0, 0, useJson ? " CSV   *JSON" : "*CSV    JSON");
        ui.text(0, 1, (confirmed ? "Use " : "") + (useJson ? "東京.json" : "東京.csv"));
      },
      onEvent(event) {
        if (event.type === "key" && event.code === "right") useJson = true;
        if (event.type === "key" && event.code === "enter") confirmed = true;
        if (event.type === "mouse" && event.button === "left" && event.kind === "press" &&
            event.x === 1 && event.y === 0) useJson = false;
      },
    });
    // All reads here are 7-bit VT. Keep this file directly executable in Node
    // and type-check it against the package without DOM or Node declarations.
    const feed = (read = "") => screen.feed(Uint8Array.from(read, c => c.charCodeAt(0)));
    const snapshot = async () => records.push((await screen.render()).text);
    try {
      await snapshot();
      feed("\x1b[");
      feed("C");
      feed("\x1b[O\r\x1b[I");
      feed("\x1b[200~\r\x1b[201~");
      await snapshot();
      feed("\x1b[<0;2;1");
      screen.resize(14, 3);
      await snapshot();
      feed("M\r\n");
      feed("\x1b[<0;2;1m\r\n");
      await snapshot();
      feed("\x1b[<0;2;1M\x1b[<0;2;1m");
      await snapshot();
      feed("\r");
      await snapshot();
      feed("\x03\x1b[C");
      if (!screen.stopped || !confirmed) throw new Error("Expected a completed choice");
      records.push(useJson ? "JSON" : "CSV");
    } finally {
      await screen.close();
    }
  }
  return records;
}

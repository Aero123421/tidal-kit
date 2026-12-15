import { Attr, Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(14, 2, wasm);
  try {
    const first = ui.indexAnsiLine("!\t\x1b]0;hidden\x07\x1b[31mX\0E\x1b[32mRR\x1b[0mOR海 details\nskip");
    const second = ui.indexAnsiLine("\x1b[34m" + "x".repeat(12288) + "tail海");
    const hit = first.find("error海");
    if (!hit || first.find("hidden") || first.find("skip")) throw new Error("Visible text mismatch");
    const overlap = ui.indexAnsiLine("aba\x1b[31mba ABA");
    const initial = overlap.find("aba");
    const exact = overlap.find("aba", { caseSensitive: true, backward: true });
    const folded = overlap.find("aba", { backward: true });
    if (initial?.start !== 0 || initial.end !== 3 || exact?.start !== 2 || exact.end !== 5 ||
        folded?.start !== 6 || folded.end !== 9) throw new Error("Overlapping ANSI match mismatch");
    const highlight = { ...hit, fg: 0x123456, bg: 0xabcdef, attrs: Attr.bold };
    const n = first.draw(ui, { highlight, ellipsis: true });
    const m = second.draw(ui, { y: 1, colors: "foreground", scroll: second.width - 14 });
    for (const x of [5, 7, 10]) {
      const cell = ui.cellAt(x, 0);
      if (!cell || cell.fg !== highlight.fg || cell.bg !== highlight.bg || cell.attrs !== highlight.attrs)
        throw new Error("Wrong highlight");
    }
    const record = [first.width, hit.start, hit.end, n, second.width, m,
      ui.cellAt(4, 0)?.fg, ui.cellAt(7, 0)?.fg, ui.cellAt(0, 1)?.fg];
    return [record.join("|") + "\n" + ui.snapshot() + "\n"];
  } finally {
    ui.destroy();
  }
}

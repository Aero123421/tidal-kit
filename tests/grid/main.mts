// This client uses JS syntax so Node can run both the original and the
// strict TypeScript compiler's output through the same public API.
import { Tidal, themes } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(24, 5, wasm);
  const grid = ui.dataGrid({ rows: 0xffffffff, widths: [3, 6, 5, 4], frozen: 1 });
  const mods = { ctrl: false, shift: false, alt: false };
  const result = [];
  for (const [width, height] of [[24, 5], [11, 5], [3, 2]]) {
    ui.resize(width, height);
    let visits = "";
    grid.draw(ui, {
      x: 2, y: 1, width: 80, height: 12, focused: width !== 11, theme: themes.dusk,
      headers: ["ID", "Name", "Type", "N"],
      alignments: ["left", "left", "center", "right"],
      cell(row, col) {
        visits += row + ":" + col + " ";
        return ["7", "海e\u0301", "π", "42"][col];
      },
    });
    const cursor = grid.cursorBounds();
    if (!cursor) throw Error("no visible cursor");
    result.push(visits, [cursor.x, cursor.y, cursor.width, cursor.height].join(","), ui.snapshot(), ui.render().slice());
    if (width === 24) {
      const sort = grid.handle({ type: "mouse", kind: "press", button: "left", x: 19, y: 1, ...mods });
      if (sort.type !== "sort" || sort.column !== 3 || sort.order !== "ascending") throw Error("sort");
      grid.setSort(sort.column, sort.order);
      grid.handle({ type: "mouse", kind: "press", button: "left", x: 2, y: 2, ...mods });
      if (grid.handle({ type: "key", code: "enter", text: "", ...mods }).type !== "ignored")
        throw Error("stale activation");
      grid.select(0, 0);
      grid.handle({ type: "key", code: "end", text: "", ...mods, ctrl: true, shift: true });
    }
  }
  const hit = grid.handle({ type: "key", code: "enter", text: "", ...mods });
  if (hit.type !== "activate" || hit.row !== 0xfffffffe || hit.column !== 3) throw Error("activation");
  grid.destroy();
  ui.destroy();
  return result;
}

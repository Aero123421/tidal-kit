import { Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(85, 6, wasm);
  try {
    const area = ui.region({ x: 3, y: 1, width: 82, height: 5 });
    const diff = ui.diffView("--- a/x\n+++ b/海.zig\n@@ -42 +51,2 @@\n-old\n+新しい\n+more\n--- a/other\n+++ /dev/null\n@@ -90 +0,0 @@\n-last\n");
    diff.setSplit(true);
    const draw = () => diff.draw(area, { theme: "dusk" });
    draw();
    if (!diff.find("LAST") || diff.selectAt(43, 3) || diff.selectAt(10, 4))
      throw new Error("Unexpected selection");
    return [10, 65, null].flatMap(x => {
      if (!(x === null ? diff.find("LAST") : diff.selectAt(x, 3)))
        throw new Error("Expected a selection");
      draw();
      const row = diff.selectedRow;
      if (!row || row.index !== diff.info.selected) throw new Error("Missing selection");
      const meta = [row.index, row.hunk, row.kind, row.oldLine ?? 0, row.newLine ?? 0,
                    row.path, row.text];
      return [meta.join("|"), ui.snapshot(), ui.render().slice()];
    });
  } finally {
    ui.destroy();
  }
}

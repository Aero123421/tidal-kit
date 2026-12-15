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
    const toggle = () => diff.handle({ type: "key", code: "char", text: "t", shift: false, ctrl: false, alt: false });
    const steps = [() => diff.selectAt(10, 3), () => diff.selectAt(65, 3), toggle, toggle, () => diff.find("LAST")];
    return steps.flatMap((act, step) => {
      if (!act()) throw new Error("Expected a selection");
      draw();
      const row = diff.selectedRow;
      if (!row || row.index !== diff.info.selected) throw new Error("Missing selection");
      if (diff.pairedIndex !== (step < 4 ? 3 - row.index : null)) throw new Error("Unexpected pair");
      const meta = [row.index, row.hunk, row.kind, row.oldLine ?? 0, row.newLine ?? 0,
                    row.path, row.text];
      return [meta.join("|"), ui.snapshot(), ui.render().slice()];
    });
  } finally {
    ui.destroy();
  }
}

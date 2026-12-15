import { Attr, Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(40, 6, wasm);
  try {
    const system = ui.designSystem({
      theme: ui.themePreset("paper"), density: "spacious", gapCells: 4,
      styles: { title: { fg: 0x123456, opacity: 128, add: Attr.italic, remove: Attr.bold } },
    });
    const empty = { x: 0, y: 0, width: 0, height: 0 };
    const rect = (r = empty) => [r.x, r.y, r.width, r.height].join(",");
    const records = [3, 96].map(width => {
      const { inset, gap } = system.spacing(width);
      return [inset, gap].join(",");
    });
    for (const width of [79, 80, 96]) {
      const panes = system.split({ x: 3, y: 2, width, height: 8 });
      records.push([rect(panes.list), rect(panes.detail ?? empty)].join(","));
    }
    const inner = ui.workspacePanel({ x: 1, y: 0, width: 38, height: 6 }, "Files", system);
    records.push(rect(inner));
    ui.workspaceHeading(inner, { title: "Docs", context: "src/", meta: "1/2", inset: 0 }, system);
    const row = { label: "notes-東京テ\u3099モ-file.txt", meta: "4 B", match: { start: 9, end: 15 },
                  selected: true, focused: true };
    for (const [y, width] of [[2, 36], [3, 13], [4, 7]]) {
      const area = { x: 2, y, width, height: 1 };
      for (const r of [system.measureRow(area, row), ui.workspaceRow(area, row, system)]) {
        records.push([rect(r.label), rect(r.meta), r.labelCells, Number(r.clipped)].join(","));
      }
    }
    for (const x of [21, 22]) {
      ui.text(x, 4, "B", system.style("button", { pressed: true, focused: true, disabled: x === 22 }));
    }
    records.push(ui.snapshotSvg());
    const keys = [
      { key: "Ctrl+S", label: "Review the change" },
      { key: "↑↓", label: "次の区間を見る" },
      { key: "Space", label: "Resume the current job" },
      { key: "?", label: "Show controls" },
    ];
    const options = { system, disabled: [2] };
    const tiny = ui.measureHintGuide(8, 2, keys, options);
    const normal = ui.measureHintGuide(24, 4, keys, options);
    const shown = ui.hintGuide(keys, { x: 2, y: 1, width: 24, height: 4, ...options, first: normal.next });
    for (const g of [tiny, normal, shown]) {
      const points = [g.first, g.previous, g.next, g.pageUp, g.pageDown, g.last];
      records.push([...points.flatMap(p => [p.item, p.line]), g.end, g.count, g.rows, g.totalRows, g.labelX].join(","));
    }
    records.push(ui.snapshotSvg());

    ui.resize(84, 7);
    const facts = [
      Object.freeze({ text: "4 errors", short: "E 4", part: "danger", priority: 5, reserveCells: 12 }),
      Object.freeze({ text: "Cafe\u0301", part: "title", priority: 6, trailing: true }),
      Object.freeze({ text: "6 alerts", short: "W 6", part: "warning", priority: 5 }),
      { text: "位置 1/4", short: "1/4", priority: 10, trailing: true, reserveCells: 14 },
      { text: "7 skipped", priority: 5 },
    ];
    for (const y of [1, 6]) {
      ui.workspaceStatus({ x: 1, y, width: 3, height: 1 }, [{ text: "###" }], system);
    }
    for (const [i, width] of [1, 20, 36, 45, 80].entries()) {
      const area = { x: 2, y: i + 1, width, height: 2 };
      for (const slots of [system.measureStatus(area, facts), ui.workspaceStatus(area, facts, system)]) {
        records.push(slots.flatMap(s => [rect(s.bounds), ["hidden", "full", "short"].indexOf(s.form)]).join(","));
      }
    }
    records.push(ui.snapshotSvg());
    return records;
  } finally {
    ui.destroy();
  }
}

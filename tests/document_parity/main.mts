import { Attr, Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(14, 3, wasm);
  const doc = ui.document("Send now\r\nTo 海 e\u0301ast!!", 12);
  const anchor = doc.row(1)?.start;
  if (anchor === undefined) throw new Error("Missing scroll anchor");
  const [match] = doc.find("E", { start: anchor, limit: 1 });
  const selected = doc.selection(match.end, match.start);
  const result = [
    [anchor, match.start, match.end, selected.start, selected.end].join(","),
    doc.selectedText(match.end, match.start),
  ];
  doc.setSpans([{ start: 13, end: 16, fg: 0x00aadd, bg: 0, attrs: Attr.underline, tag: 0x89abcdef }]);
  const highlight = { ...match, fg: 0xffffff, bg: 0, attrs: Attr.reverse };

  const frames = [[12, 12], [6, 5]].flatMap(([width, clip]) => {
    doc.reflow(width);
    const first = doc.locate(anchor)?.row;
    if (first === undefined) throw new Error("Missing row");
    const hit = doc.hit(4, first);
    if (!hit) throw new Error("Missing link");
    const area = { x: 1, y: 1, width: clip, height: 2, first, fg: 0xffffff, bg: 0, highlight };
    const count = doc.draw(ui, area);
    const state = [doc.rows, first, hit.start, hit.end, hit.tag, count].join(",");
    const frame = [state, ui.snapshot(), ui.render().slice()];
    doc.draw(ui, area);
    if (ui.render().length) throw new Error("Unexpected redraw");
    return frame;
  });
  ui.destroy();
  return [...result, ...frames];
}

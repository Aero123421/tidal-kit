// Consumer checks for detached tree recording under strict, exact optionals.
import {
  Focus, ViewRecorder, button, column, text, type DesignPart, type Tidal,
  type ViewRecord, type ViewStats,
} from "tidal-kit";

declare const ui: Tidal;
const recorder = new ViewRecorder();
const focus = new Focus();
const tree = column({}, text("Ready", { part: "title" }), button("Save", { id: "save" }));
ui.draw(tree, { recorder, focus });
ui.region({ x: 2 }).draw(tree, { recorder });
const stats: ViewStats = recorder.stats;
const records: readonly ViewRecord[] = recorder.records;
const index = recorder.hit(2, 1) ?? recorder.pick(2, 1) ?? recorder.find("save");
if (index !== undefined) {
  const parent: number | undefined = recorder.parent(index);
  const child: number | undefined = recorder.firstChild(index);
  const next: number | undefined = recorder.nextSibling(index);
  const part: DesignPart | undefined = records[index]?.part;
  const width: number | undefined = records[index]?.content.width;
  // @ts-expect-error No application captions in the metadata.
  records[index]?.text;
}
// @ts-expect-error Detached snapshots are immutable.
stats.generation = 5;
// @ts-expect-error A preview geometry array is not a recorder.
ui.draw(tree, { recorder: ui.inspect(tree) });
recorder.reset();

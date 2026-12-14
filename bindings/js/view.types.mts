// Compile with --strict --noEmit. Focus requires stable IDs for input routing.
import { Focus, view, type Arrangement, type Tidal, type TrackSpec, type ViewController } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import type { LiveAction, LiveOptions, SnapshotSvgOptions } from "tidal-kit";
import type { TestScreen } from "tidal-kit/testing";

import { bindCanvasPointer, bindTextInput } from "tidal-kit/browser-input";
import { CanvasRenderer } from "tidal-kit/canvas";

declare const ui: Tidal, screen: TestScreen;
const svgOptions: SnapshotSvgOptions = { vectorDots: true };
const svg: string = ui.supportsSnapshotSvg ? ui.snapshotSvg(svgOptions) : ui.snapshot();
const screenSvg: string = screen.snapshotSvg();
// @ts-expect-error Vector dots are a boolean option.
ui.snapshotSvg({ vectorDots: 1 });
// @ts-expect-error TestScreen uses the same SVG options as Tidal.
screen.snapshotSvg({ mode: "mono" });

const action: LiveAction = "log";
const options: LiveOptions = { plain: true, text: "Ready" };
const frame: Uint8Array = ui.supportsLive ? ui.renderLive(action, options) : ui.render();
ui.renderLive();
// @ts-expect-error Unrecognized progress action.
ui.renderLive("draw");
// @ts-expect-error Plain output is a boolean choice.
ui.renderLive("finish", { plain: 1 });

declare const custom: ViewController;
view((screen, bounds) => screen.region(bounds).clear());
view({ draw(screen, bounds) { screen.region(bounds).clear(); } });
view({
  draw(screen, bounds) { screen.region(bounds).clear(); },
  handle(e) { return e.type === "key"; },
}, { id: "custom" });
view(custom, { focusable: false });
view(ui.document("read only", 10));
for (const editor of [new LineEditor(), ui.textArea(), ui.picker(["a"]), ui.slider(10)]) {
  view(editor, { id: "editor" });
  view(editor, { focusable: false });
  // @ts-expect-error Interactive controllers require a name.
  view(editor);
}
// @ts-expect-error Method inference must not hide an interactive controller.
view({ draw() {}, handle() { return true; } });
// @ts-expect-error Buttons made from painters still need a pointer target ID.
view(() => {}, { pointerOnly: true, focusable: false });
// @ts-expect-error A keyboard target needs an ID.
view(() => {}, { focusable: true });

declare const entry: HTMLTextAreaElement;
const focus = new Focus();
const detach = bindTextInput(entry, focus, () => {}, { clipboard: [new LineEditor(), ui.textArea()] });
// @ts-expect-error A control id can refer to a different editor after redraw.
bindTextInput(entry, focus, () => {}, { clipboard: ["id"] });
detach();
declare const canvas: HTMLCanvasElement;
const renderer = new CanvasRenderer(canvas.getContext("2d")!);
bindCanvasPointer(canvas, renderer, focus, () => {}, { hover: true })();

const draft = ui.textArea({ wrap: "word" });
const rows: number = draft.heightForWidth(ui.width, ui.height);
draft.wrap = "glyph";
draft.wrap = "prose";
const prose = ui.document("海辺。明日", 4, { wrap: "prose" });
prose.reflow(6, { wrap: "prose" });
ui.wrappedHeight(prose.text, 6, { wrap: prose.wrap });
ui.region().wrappedText(prose.text, { wrap: "prose" });
ui.textArea({ value: prose.text, wrap: "prose" });
draft.wrap = null;
// @ts-expect-error Disable soft wrapping with null.
draft.wrap = "none";
// @ts-expect-error The read-only wrapper always has a wrap mode.
ui.wrappedHeight("abc", 3, { wrap: null });

const tracks: readonly TrackSpec[] = [{ min: 8, max: 14, priority: 1 }, { weight: 2 }];
const panes: Arrangement = ui.arrange(ui.region(), "columns", 1, tracks);
if (panes.fits) ui.region(panes.rects[1]).clear();
// @ts-expect-error Geometry needs a complete rectangle.
ui.arrange({ width: 30, height: 4 }, "rows", 1, tracks);
// @ts-expect-error The axis must specify columns or rows.
ui.arrange(ui.region(), "vertical", 1, tracks);

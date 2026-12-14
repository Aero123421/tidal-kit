// Compile with --strict --noEmit. Focus requires stable IDs for input routing.
import { view, type Tidal, type ViewController } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

declare const ui: Tidal;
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

import { Focus } from "tidal-kit";
import { bindTextInput } from "tidal-kit/browser-input";
declare const entry: HTMLTextAreaElement;
const focus = new Focus();
const detach = bindTextInput(entry, focus, () => {}, { clipboard: [new LineEditor(), ui.textArea()] });
// @ts-expect-error A control id can refer to a different editor after redraw.
bindTextInput(entry, focus, () => {}, { clipboard: ["id"] });
detach();

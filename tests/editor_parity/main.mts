// Run the same client as JavaScript and after strict TypeScript compilation.
import { Attr, Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const screen = await Tidal.create(16, 5, wasm);
  const editor = screen.textArea({ value: "a海\r\n東京　大阪", maxBytes: 64 });
  // Match widgets.Theme.selected. The historical JS surface color differs.
  const box = { x: 2, y: 1, width: 12, height: 3, theme: { surface: 0x24223d } };
  function submission() {
    const value = editor.submission();
    if (editor.submissionState !== (value === null ? "rejected" : "ready"))
      throw new Error("Inconsistent submission state");
    return value === null ? "blocked" : "ready:" + value;
  }
  function frame() {
    const accepted = submission();
    editor.draw(screen, box);
    const s = editor.state;
    const cursor = screen.textCursor;
    if (!cursor) throw new Error("Missing text cursor");
    const state = [s.row, s.column, s.lineCount, s.selectionStart, s.selectionEnd, cursor.x, cursor.y];
    const frame = [accepted, state.join(","), editor.value, screen.snapshot(), screen.render().slice()];
    if (screen.render().length) throw new Error("Unchanged frame produced output");
    return frame;
  }

  editor.handle({ type: "key", code: "left", text: "", ctrl: true, shift: true, alt: false });
  if (editor.handle({ type: "paste", text: "bad", truncated: true }) !== "rejected")
    throw new Error("Truncated paste accepted");
  const result = frame();
  if (editor.handle({ type: "paste", text: "🚢\re\u0301\t42\r\nFin", truncated: false }) !== "edited")
    throw new Error("Complete paste failed");
  result.push(...frame());
  for (const shift of [false, true]) {
    editor.handle({ type: "key", code: "char", text: "z", ctrl: true, shift, alt: false });
    result.push(...frame());
  }

  editor.value = "abc\nabcdefghij";
  box.width = 5;
  box.height = 2;
  const mouse = { x: 2, y: 1, ctrl: false, shift: false, alt: false };
  editor.draw(screen, box);
  editor.handle({ ...mouse, type: "mouse", kind: "press", button: "left" });
  editor.draw(screen, box);
  editor.handle({ ...mouse, type: "mouse", kind: "release", button: "left" });
  editor.insert("Y");
  result.push(...frame());

  editor.value = "a海\r\ne\u0301\t東京";
  const hit = screen.find(editor.value, "E");
  if (!hit) throw new Error("Expected a folded match");
  editor.selectBytes(hit.end, hit.start);
  if (editor.selectedText !== "e\u0301") throw new Error("Split combining mark");
  result.push(...frame());
  editor.moveTo(0, 2, true);
  result.push(...frame());
  editor.value = "ks\n海Kſ\nkS";
  for (let i = 0; i < 2; i++) {
    if (!editor.find("ks", { backward: true, ignoreCase: true })) throw new Error("Missing previous match");
  }
  if (editor.modified) throw new Error("Search changed document");
  result.push(...frame());
  editor.insert("A");
  const writing = editor.revision;
  editor.insert("B");
  editor.markSaved(writing);
  if (!editor.modified) throw new Error("New edits incorrectly marked saved");
  result.push(...frame());
  editor.handle({ type: "key", code: "char", text: "z", ctrl: true, shift: false, alt: false });
  if (editor.modified || editor.revision !== writing) throw new Error("Undo did not restore saved revision");
  result.push(...frame());

  if (editor.wrap !== null) throw new Error("Unexpected default wrap");
  editor.wrap = "word";
  editor.value = "abc defg\r\n海\tZ";
  const saved = editor.revision;
  editor.selectBytes(13, 5);
  box.width = 6;
  box.height = 3;
  if (editor.wrap !== "word" || editor.heightForWidth(6) !== 3 || editor.heightForWidth(0) !== 0 ||
      editor.heightForWidth(6, 0) !== 0 || editor.heightForWidth(6, 2) !== 2)
    throw new Error("Incorrect word wrap height");
  result.push(...frame());
  if (editor.heightForWidth(12) !== 2) throw new Error("Incorrect wide height");
  editor.handle({ type: "key", code: "up", text: "", ctrl: false, shift: true, alt: false });
  result.push(...frame());
  editor.wrap = "glyph";
  result.push(...frame());
  editor.handle({ type: "key", code: "down", text: "", ctrl: false, shift: true, alt: false });
  result.push(...frame());
  box.width = 12;
  result.push(...frame());
  editor.wrap = null;
  if (editor.heightForWidth(6) !== 2 || editor.modified || editor.revision !== saved)
    throw new Error("Wrap changed logical state");

  const text = "a\r\n\u{1faea}क्षि";
  editor.value = text;
  editor.handle({ type: "key", code: "left", text: "", ctrl: false, shift: true, alt: false });
  result.push(...frame());
  editor.handle({ type: "key", code: "delete", text: "", ctrl: false, shift: false, alt: false });
  result.push(...frame());

  box.width = 4;
  editor.wrap = "prose";
  editor.value = "海か\u3099。明日";
  if (editor.wrap !== "prose" || editor.heightForWidth(4) !== 4)
    throw new Error("Incorrect prose wrap height");
  editor.selectBytes(9, 9);
  editor.handle({ type: "key", code: "left", text: "", ctrl: false, shift: true, alt: false });
  result.push(...frame());
  editor.handle({ type: "key", code: "delete", text: "", ctrl: false, shift: false, alt: false });
  result.push(...frame());

  const revision = editor.revision;
  if (editor.handle({ type: "paste", text: "bad", truncated: true }) !== "rejected")
    throw new Error("Truncated paste accepted");
  result.push(submission());
  editor.moveTo(0, 0, false);
  result.push(submission());
  editor.handle({ type: "paste", text: "", truncated: false });
  result.push(submission());
  if (!editor.acknowledgeRejection() || editor.acknowledgeRejection() ||
      editor.revision !== revision || !editor.modified)
    throw new Error("Keep did not preserve the draft");
  result.push(submission());
  editor.value = "";
  result.push(submission());

  result.push(...screen.graphemes(text));

  editor.value = "OK\n下書";
  editor.handle({ type: "key", code: "left", text: "", ctrl: false, shift: true, alt: false });
  const system = screen.designSystem({
    styles: { field: { bg: 0x335577, opacity: 128, add: Attr.underline } },
  });
  for (const disabled of [false, true, false]) {
    editor.draw(screen, { x: 2, y: 1, width: 12, height: 3, focused: true, disabled, system });
    result.push(screen.render().slice());
    if (screen.render().length) throw new Error("Unchanged styled frame produced output");
  }
  screen.destroy();
  return result;
}

import test from "node:test";
import assert from "node:assert/strict";
import { Focus, Tidal, column, modal, stack, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import { bindTextInput } from "tidal-kit/browser-input";

// This path also verifies that importing the bridge requires no document.
class Target extends EventTarget {
  value = "";
  localName = "textarea";
  emit(type, props = {}) {
    const event = Object.assign(new Event(type, { cancelable: true }), props);
    this.dispatchEvent(event);
    return event.defaultPrevented;
  }
  key(key, props) { return this.emit("keydown", { key, ...props }); }
  insert(data, inputType = "insertText", props) {
    const event = { inputType, data, ...props };
    if (!this.emit("beforeinput", event)) {
      this.value = data ?? "";
      this.emit("input", event);
    }
  }
}

async function setup(t, options) {
  const ui = await Tidal.create(30, 6), focus = new Focus(), target = new Target();
  const line = new LineEditor(), note = ui.textArea(), submissions = [];
  const form = () => column({}, view(line, {
    id: "line", height: 1, onSubmit() { submissions.push(line.value); },
  }), view(note, { id: "note" }));
  const paint = () => ui.draw(form(), { focus });
  paint();
  const detach = bindTextInput(target, focus, paint, options);
  t.after(() => { detach(); ui.destroy(); });
  return { ui, line, note, focus, paint, target, detach, submissions };
}

test("IME commits once in either order, retaining fullwidth text and suppressing composition Enter", async t => {
  const { line, note, focus, target, submissions } = await setup(t);
  for (const [id, editor] of [["line", line], ["note", note]]) {
    focus.focus(id);
    target.emit("compositionstart");
    target.insert("とう", "insertCompositionText", { isComposing: true });
    target.key("Enter", { isComposing: true });
    target.key("Enter", { keyCode: 229 });
    target.insert("東京", "insertFromComposition");
    assert.equal(editor.value, "");
    target.emit("compositionend", { data: "東京" });
    target.insert("東京");
    target.insert("東京", "insertFromComposition");
    target.key("Enter");
    target.insert(null, "insertLineBreak");
    assert.equal(editor.value, "東京");
    assert.equal(target.value, "");
    target.emit("compositionstart");
    target.emit("compositionend", { data: "Ａ" });
    target.key("Ａ");
    target.insert("Ａ");
    assert.equal(editor.value, "東京ＡＡ");
  }
  assert.deepEqual(submissions, []);
  focus.focus("line");
  assert.equal(target.key("Enter"), true);
  assert.deepEqual(submissions, ["東京ＡＡ"]);
});

test("stale preedit and final echoes cannot cross dialogs, editor swaps, selections, blur or detach", async t => {
  const { ui, line, note, focus, paint, target, detach } = await setup(t);
  const other = new LineEditor();
  for (const change of [
    () => focus.focus("note"),
    () => { focus.focus("note"); focus.focus("line"); },
    () => ui.draw(stack({}, modal({ id: "d" }, view(line, { id: "line" }))), { focus }),
    () => ui.draw(view(other, { id: "line" }), { focus }),
    () => { line.value = "draft"; },
    () => line.selectAll(),
    () => { target.emit("blur"); target.emit("focus"); },
    () => { focus.focus("note"); paint(); target.emit("compositionstart"); note.moveTo(0, 0); },
    detach,
  ]) {
    paint();
    focus.focus("line");
    target.emit("compositionstart");
    target.insert("て", "insertCompositionText", { isComposing: true });
    change();
    const before = [line.value, note.value, other.value];
    target.emit("compositionend", { data: "転" });
    target.insert("転");
    assert.deepEqual([line.value, note.value, other.value], before);
  }
});

test("editing commands, paste and browser undo affect editor state without trapping Tab or copy", async t => {
  const { focus, line, note, target, submissions } = await setup(t, { maxPasteBytes: 6 });
  const paste = text => target.emit("paste", { clipboardData: { getData: () => text } });
  target.insert("a");
  target.insert("👋");
  assert.equal(line.value, "a👋");
  assert.equal(target.key("ArrowLeft", { shiftKey: true }), true);
  assert.equal(line.selectedText, "👋");
  assert.equal(paste("日本語"), true);
  assert.equal(line.canSubmit, false);
  target.key("Enter");
  assert.deepEqual(submissions, []);
  assert.equal(line.selectedText, "👋");
  paste("日本");
  assert.equal(line.value, "a日本");
  target.key("z", { metaKey: true });
  assert.equal(line.value, "a👋");
  target.insert(null, "historyRedo");
  assert.equal(line.value, "a日本");
  target.key("a", { ctrlKey: true });
  target.insert("Q\nZ", "insertFromPaste");
  assert.equal(line.value, "Q Z");
  for (const key of ["Tab", "F2", "c", "x", "v"]) assert.equal(target.key(key, { ctrlKey: key.length === 1 }), false);
  focus.focus("note");
  paste("x\r\ny");
  assert.equal(note.value, "x\r\ny");
  target.insert(null, "deleteContentBackward");
  assert.equal(note.value, "x\r\n");
  target.key("Enter");
  assert.equal(note.value, "x\r\n\n");
});

test("the target is dedicated, reusable after unbinding and free from late cleanup", async t => {
  const { target, focus, line, detach, paint } = await setup(t);
  assert.throws(() => bindTextInput(target, focus, paint), /dedicated/);
  detach();
  target.value = "user text";
  assert.throws(() => bindTextInput(target, focus, paint), /dedicated/);
  assert.equal(target.value, "user text");
  target.value = "";
  assert.throws(() => bindTextInput(target, focus, paint, { maxPasteBytes: -1 }), RangeError);
  const again = bindTextInput(target, focus, paint);
  detach();
  target.insert("x");
  assert.equal(line.value, "x");
  again();
  target.insert("y");
  assert.equal(line.value, "x");
});

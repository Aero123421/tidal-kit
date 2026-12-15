import test from "node:test";
import assert from "node:assert/strict";
import { Focus, Tidal, button, column, modal, stack, view } from "tidal-kit";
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

test("ordinary beforeinput belongs to the original field, document and selection", async t => {
  const { ui, line, note, focus, paint, target } = await setup(t);
  for (const change of [
    () => focus.focus("note"),
    () => { focus.focus("note"); focus.focus("line"); },
    () => ui.draw(stack({}, modal({ id: "d" }, view(line, { id: "line" }))), { focus }),
    () => { line.value = "new"; },
    () => line.selectAll(),
    () => { target.emit("blur"); target.emit("focus"); },
    () => { focus.focus("note"); note.moveTo(0, 0); },
  ]) {
    for (const data of ["x", "🦀", "Cat"]) {
      line.value = "draft";
      paint();
      focus.focus("line");
      const event = { inputType: "insertText", data };
      assert.equal(target.emit("beforeinput", event), false);
      change();
      const before = [line.value, note.value];
      target.value = data;
      target.emit("input", event);
      assert.equal(target.value, "");
      assert.deepEqual([line.value, note.value], before);
    }
  }
  focus.focus("note");
  target.emit("beforeinput", { inputType: "insertText", data: "x" });
  note.moveTo(0, 0);
  target.emit("input", { inputType: "insertText", data: "x" });
  assert.equal(note.value, "");
  target.insert("x");
  assert.equal(note.value, "x");
});

test("a cancelled full preedit cannot resume as a plain insertion", async t => {
  const { line, note, focus, target } = await setup(t);
  line.value = "keep";
  for (const change of [() => line.selectAll(), () => focus.focus("note")]) {
    target.emit("compositionstart");
    target.insert("日", "insertCompositionText", { isComposing: true });
    change();
    target.emit("compositionend", { data: "日" });
    target.insert("日");
    assert.equal(line.value, "keep");
    assert.equal(note.value, "");
  }
});

test("composition echoes follow input order across turns and the next physical Enter stays usable", async t => {
  const { line, note, focus, target, submissions } = await setup(t);
  target.emit("compositionstart");
  target.insert("とう", "insertCompositionText", { isComposing: true });
  target.key("Enter", { isComposing: true });
  target.emit("compositionend", { data: "東京" });
  focus.focus("note");
  await new Promise(resolve => setImmediate(resolve));
  target.insert("東京");
  assert.equal(note.value, "");
  target.emit("keyup", { key: "Enter" });
  focus.focus("line");
  target.key("Enter");
  assert.deepEqual(submissions, ["東京"]);
  // Chromium delivers the final candidate before compositionend. A new
  // unkeyed insertion in that same textarea must still be accepted.
  target.emit("compositionstart");
  target.insert("Ａ", "insertCompositionText", { isComposing: true });
  target.emit("compositionend", { data: "Ａ" });
  target.insert("Ａ");
  assert.equal(line.value, "東京ＡＡ");
  target.emit("compositionstart");
  target.insert("日", "insertCompositionText", { isComposing: true });
  target.emit("compositionend", { data: "日" });
  focus.focus("note");
  target.insert("日");
  assert.equal(note.value, "");
  target.key("日");
  target.insert("日");
  assert.equal(note.value, "日");
});

test("routed edits and pointer selection cancel older multiline IME and beforeinput events", async t => {
  const { note, focus, target, paint } = await setup(t);
  const mouse = (kind, x) => focus.dispatch({ type: "mouse", button: "left", kind, x, y: 1 });
  for (const composing of [false, true]) {
    for (const change of [
      () => focus.dispatch({ type: "key", code: "home" }),
      () => focus.dispatch({ type: "key", code: "char", text: "q" }),
      () => { mouse("press", 1); mouse("release", 2); },
    ]) {
      note.value = "abc";
      paint();
      focus.focus("note");
      paint();
      const data = "日", edit = { inputType: "insertText", data };
      if (composing) {
        target.emit("compositionstart");
        target.insert(data, "insertCompositionText", { isComposing: true });
      } else target.emit("beforeinput", edit);
      change();
      paint();
      const revision = note.revision, selection = note.selectedText;
      if (composing) {
        target.emit("compositionend", { data });
        target.insert(data); // late echo
      } else target.emit("input", edit);
      assert.equal(note.revision, revision);
      assert.equal(note.selectedText, selection);
    }
  }
  // The next independent composition and a fresh repeated input still work.
  assert.equal(note.selectedText, "b");
  target.emit("compositionstart");
  target.insert("京", "insertCompositionText", { isComposing: true });
  target.emit("compositionend", { data: "京" });
  target.insert("京");
  assert.equal(note.value, "a京京c");
});

// A browser supplies a writable transfer only for its own clipboard events.
// Model those calls directly. EventTarget tests also cover untrusted events.
class ClipboardTarget extends Target {
  listeners = new Map();
  addEventListener(type, callback) {
    this.listeners.set(type, callback);
    super.addEventListener(type, callback);
  }
  removeEventListener(type, callback) {
    this.listeners.delete(type);
    super.removeEventListener(type, callback);
  }
  transfer(type, onWrite, props) {
    let content, prevented = false;
    this.listeners.get(type)?.({
      type, isTrusted: true, cancelable: true, stopPropagation() {},
      preventDefault() { prevented = true; },
      clipboardData: {
        setData(format, text) {
          if (format === "text/plain") content = text;
          onWrite?.();
        },
        getData(format) { return format === "text/plain" ? content : ""; },
      }, ...props,
    });
    return prevented ? content : undefined;
  }
}

test("browser copy and cut use only listed editors, preserve Unicode and support undo", async t => {
  const { focus, line, note, ui, target } = await setup(t);
  const entry = new ClipboardTarget();
  let edits = 0;
  const onEdit = () => edits++;
  const paint = () => ui.draw(column({},
    view(line, { id: "line", height: 1, onEdit }), view(note, { id: "note", onEdit })), { focus });
  assert.throws(() => bindTextInput(entry, focus, paint, { clipboard: true }), /array/);
  const detach = bindTextInput(entry, focus, paint, { clipboard: [line, note] });
  t.after(detach);
  for (const [id, editor, text] of [["line", line, "海🌊"], ["note", note, "京\r\n都"]]) {
    editor.value = text;
    paint();
    focus.focus(id);
    assert.equal(entry.transfer("cut"), undefined);
    entry.key("a", { metaKey: true });
    assert.equal(target.emit("copy"), false);
    assert.equal(entry.emit("cut", { clipboardData: { setData() { throw Error("untrusted"); } } }), false);
    assert.equal(entry.transfer("copy"), text);
    assert.equal(editor.selectedText, text);
    edits = 0;
    assert.equal(entry.transfer("cut"), text);
    assert.equal(editor.value, "");
    assert.equal(edits, 1);
    entry.key("z", { ctrlKey: true });
    assert.equal(editor.value, text);
    assert.equal(edits, 2);
  }
  detach();
  assert.equal(entry.transfer("cut"), undefined);
});

test("clipboard ignores IME, private editors, stale layouts and failed transfers", async t => {
  const { focus, line, note, ui, paint } = await setup(t);
  const entry = new ClipboardTarget();
  t.after(bindTextInput(entry, focus, paint, { clipboard: [line] }));
  line.value = "abc";
  note.value = "private";
  paint();
  line.selectAll();
  note.selectBytes(0, 7);
  focus.focus("note");
  assert.equal(entry.transfer("copy"), undefined);
  ui.draw(stack({}, modal({ id: "modal" }, view(note, { id: "line" }))), { focus });
  assert.equal(entry.transfer("cut"), undefined);
  assert.equal(note.value, "private");
  paint();
  focus.focus("line");
  for (const clipboardData of [null, { setData() { throw Error("denied"); } },
    { setData() {}, getData() { return ""; } }])
    assert.equal(entry.transfer("cut", undefined, { clipboardData }), undefined);
  entry.emit("compositionstart");
  assert.equal(entry.transfer("cut"), undefined);
  entry.emit("compositionend", { data: "" });
  for (const key of ["disabled", "readOnly"]) {
    entry[key] = true;
    assert.equal(entry.transfer("cut"), undefined);
    entry.key("Delete");
    entry[key] = false;
  }
  assert.equal(line.selectedText, "abc");
  entry.transfer("cut", () => line.select(1, 2));
  assert.equal(line.selectedText, "b");
  entry.transfer("cut", () => focus.focus("note"));
  assert.equal(note.value, "private");
  assert.equal(line.value, "abc");
  focus.focus("line");
  focus.invalidate();
  assert.equal(entry.transfer("cut"), undefined);
  paint();
  line.value = "new";
  line.selectAll();
  assert.equal(entry.transfer("copy"), undefined);
  paint();
  ui.destroy();
  assert.equal(entry.transfer("cut"), undefined);
  assert.equal(line.value, "new");
});

test("reflow keeps IME and beforeinput attached to the same logical selection", async t => {
  const { focus, note, paint, target } = await setup(t);
  note.value = "abc defg";
  note.selectBytes(4, 8);
  paint();
  focus.focus("note");
  target.emit("compositionstart");
  target.insert("とう", "insertCompositionText", { isComposing: true });
  note.wrap = "word";
  paint();
  target.emit("compositionend", { data: "東京" });
  target.insert("東京");
  assert.equal(note.value, "abc 東京");
  for (const move of [false, true]) {
    const edit = { inputType: "insertText", data: "!" };
    target.emit("beforeinput", edit);
    note.wrap = move ? null : "glyph";
    if (move) note.moveTo(0, 0);
    paint();
    target.emit("input", edit);
    assert.equal(note.value, "abc 東京!");
  }
});

test("a detached beforeinput cannot cross a textarea remount or erase a new selection", async t => {
  const { target, detach, line } = await setup(t);
  const edit = { inputType: "insertText", data: "old" };
  target.emit("beforeinput", edit);
  detach();
  const ui = await Tidal.create(24, 3), focus = new Focus(), next = ui.textArea({ value: "new" });
  next.selectBytes(0, 3);
  const paint = () => ui.draw(view(next, { id: "line" }), { focus });
  paint();
  const unbind = bindTextInput(target, focus, paint);
  t.after(() => { unbind(); ui.destroy(); });
  target.value = edit.data;
  target.emit("input", edit);
  assert.equal(target.value, "");
  assert.equal(line.value, "");
  assert.equal(next.selectedText, "new");
  target.insert("fresh");
  assert.equal(next.value, "fresh");
});

test("editor callbacks can synchronously unmount without a late redraw", async t => {
  for (const name of ["onSubmit", "onEdit"]) {
    const { ui, line, focus, target, detach } = await setup(t);
    detach();
    let draws = 0, closed = false;
    const unbind = bindTextInput(target, focus, () => { draws++; });
    ui.draw(view(line, { id: "field", [name]() {
      unbind();
      ui.destroy();
      closed = true;
    } }), { focus });
    if (name === "onSubmit") target.key("Enter");
    else target.insert("x");
    assert.ok(closed);
    assert.equal(draws, 0);
  }
});

test("synchronous remounts suppress a late IME echo without swallowing independent edits", async t => {
  const ui = await Tidal.create(24, 2);
  t.after(() => ui.destroy());
  for (const next of ["echo", "physical", "other", "composition", "later"]) {
    const entry = new Target(), first = new LineEditor(), second = new LineEditor();
    let detach;
    function mount(editor, onEdit) {
      const focus = new Focus();
      const paint = () => ui.draw(view(editor, { id: "input", onEdit }), { focus });
      paint();
      detach = bindTextInput(entry, focus, paint);
    }
    mount(first, () => { detach(); if (next !== "later") mount(second); });
    entry.emit("compositionstart");
    entry.insert(next === "echo" ? "とう" : "東京", "insertCompositionText", { isComposing: true });
    entry.emit("compositionend", { data: "東京" });
    assert.equal(first.value, "東京");
    await new Promise(resolve => setImmediate(resolve));
    if (next === "later") mount(second);
    if (next === "physical") entry.key("東");
    if (next === "composition") {
      entry.emit("compositionstart");
      entry.emit("compositionend", { data: "東京" });
    } else entry.insert(next === "other" ? "大阪" : "東京");
    assert.equal(second.value, next === "echo" ? "" : next === "other" ? "大阪" : "東京");
    if (next === "echo") {
      entry.insert("東京");
      assert.equal(second.value, "東京");
    }
    detach();
  }
});

test("an unhandled key redraws once to clear a hovered caption", async t => {
  const ui = await Tidal.create(12, 2), focus = new Focus({ buttonHover: true }), target = new Target();
  const actions = column({}, button("A", { id: "a" }), button("B", { id: "b" }));
  let draws = 0;
  const paint = () => {
    draws++;
    ui.draw(actions, { focus });
  };
  const detach = bindTextInput(target, focus, paint);
  t.after(() => { detach(); ui.destroy(); });
  paint();
  focus.dispatch({ type: "mouse", kind: "move", button: "none", x: 5, y: 1 });
  paint();
  assert.ok(ui.cellAt(5, 1).attrs);
  target.key("Escape");
  assert.equal(draws, 3);
  assert.equal(ui.cellAt(5, 1).attrs, 0);
  target.key("Escape");
  assert.equal(draws, 3);
});

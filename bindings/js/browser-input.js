// A dedicated textarea holds only the browser's current composition. The
// editor owns committed text, selection and history. No DOM work at import.
import { inputSequence, pasteStarts } from "./input.js";

const attached = new WeakMap();
const keys = new Map(Object.entries({
  Enter: "enter", Backspace: "backspace", Delete: "delete", Escape: "escape",
  ArrowLeft: "left", ArrowRight: "right", ArrowUp: "up", ArrowDown: "down",
  Home: "home", End: "end", PageUp: "page_up", PageDown: "page_down",
}));
const edits = new Map(Object.entries({
  insertLineBreak: "enter", insertParagraph: "enter",
  deleteContentBackward: "backspace", deleteContentForward: "delete",
  historyUndo: "z", historyRedo: "y",
}));

export function bindTextInput(target, focus, redraw, { maxPasteBytes = 65536 } = {}) {
  if (target?.localName !== "textarea" || target.value !== "" || attached.has(target))
    throw new TypeError("Expected a dedicated empty textarea with no existing binding");
  if (typeof focus?.dispatch !== "function" || typeof redraw !== "function")
    throw new TypeError("Expected Focus and a redraw callback");
  if (!Number.isInteger(maxPasteBytes) || maxPasteBytes < 0 || maxPasteBytes > 1048576)
    throw new RangeError("maxPasteBytes must be 0..1048576");

  let started, echo, timer, blurred = false;
  function send(event) {
    if (focus.dispatch(event)) redraw();
  }
  function paste(text, start) {
    if (!text) return;
    const truncated = text.length > maxPasteBytes || new TextEncoder().encode(text).length > maxPasteBytes;
    const event = { type: "paste", text: truncated ? "" : text, truncated };
    pasteStarts.set(event, start);
    send(event);
  }
  function key(code, text = "", ctrl = false, alt = false, shift = false) {
    send({ type: "key", code, text, ctrl, alt, shift });
  }
  function clearEcho() {
    clearTimeout(timer);
    echo = timer = undefined;
  }
  function composing(e) {
    return started !== undefined || e.isComposing || e.keyCode === 229;
  }
  function command(e) {
    e.preventDefault();
    e.stopPropagation();
  }
  function keydown(e) {
    if (blurred || e.defaultPrevented) return;
    // Let the native IME use Enter and arrows without bubbling to app shortcuts.
    if (composing(e)) { e.stopPropagation(); return; }
    if (echo !== undefined && e.key === "Enter") { command(e); return; }
    clearEcho();
    const ctrl = e.ctrlKey || e.metaKey;
    if (ctrl && !e.altKey && /^[azy]$/i.test(e.key)) {
      command(e);
      key("char", e.key.toLowerCase(), true, false, e.shiftKey);
    } else if (keys.has(e.key)) {
      command(e);
      key(keys.get(e.key), "", ctrl, e.altKey, e.shiftKey);
    }
  }
  function input(e) {
    const type = e.inputType;
    if (started !== undefined) return;
    const text = e.data ?? target.value;
    if (e.type === "input") target.value = "";
    if (blurred || e.defaultPrevented || e.isComposing) return;
    const edit = edits.get(type);
    // Only compositionend commits preedit text. Some engines follow it
    // with a final insertText, others deliver input before compositionend.
    if (type === "insertCompositionText" || type === "insertFromComposition" ||
        (echo !== undefined && (edit === "enter" || (type === "insertText" && text === echo)))) {
      if (e.cancelable) e.preventDefault();
      return;
    }
    // Virtual keyboards may send editing commands without a keydown.
    if (edit) {
      if (e.type === "beforeinput" && !e.cancelable) return;
      command(e);
      if (edit.length === 1) key("char", edit, true);
      else key(edit);
    } else if (e.type === "input" && text) {
      if (type === "insertText" && text.length === (text.codePointAt(0) > 65535 ? 2 : 1))
        key("char", text);
      else paste(text, inputSequence());
    }
  }
  const handlers = {
    keydown, beforeinput: input, input,
    focus() { blurred = false; },
    blur() { blurred = true; started = undefined; target.value = ""; },
    paste(e) {
      if (blurred || e.defaultPrevented || !e.clipboardData) return;
      command(e);
      if (!composing(e)) paste(e.clipboardData.getData("text/plain"), inputSequence());
    },
    compositionstart() { clearEcho(); started = inputSequence(); },
    compositionend(e) {
      const start = started;
      started = undefined;
      target.value = "";
      clearEcho();
      echo = e.data;
      timer = setTimeout(clearEcho, 0);
      if (!blurred && start !== undefined) paste(e.data, start);
    },
  };
  attached.set(target, handlers);
  for (const [type, handle] of Object.entries(handlers)) target.addEventListener(type, handle);
  return function detach() {
    if (attached.get(target) !== handlers) return;
    attached.delete(target);
    for (const [type, handle] of Object.entries(handlers)) target.removeEventListener(type, handle);
    clearEcho();
    target.value = "";
  };
}

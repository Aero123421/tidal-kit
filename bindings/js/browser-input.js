// A dedicated textarea holds only the browser's current composition. The
// editor owns committed text, selection and history. No DOM work at import.
import { clipboardEditor, inputSequence, tagInput } from "./input.js";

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

export function bindTextInput(target, focus, redraw, { maxPasteBytes = 65536, clipboard = [] } = {}) {
  if (target?.localName !== "textarea" || target.value !== "" || attached.has(target))
    throw new TypeError("Expected a dedicated empty textarea with no existing binding");
  if (typeof focus?.dispatch !== "function" || typeof redraw !== "function")
    throw new TypeError("Expected Focus and a redraw callback");
  if (!Number.isInteger(maxPasteBytes) || maxPasteBytes < 0 || maxPasteBytes > 1048576)
    throw new RangeError("maxPasteBytes must be 0..1048576");

  if (!Array.isArray(clipboard)) throw new TypeError("Expected an array of clipboard editors");
  const allowed = new WeakSet(clipboard);
  let started, preedit, echo, pending, confirming = false, blurred = false;
  function send(event, start) {
    const tag = start === undefined ? undefined : tagInput(event, start);
    if (!focus.dispatch(event)) return false;
    redraw();
    return tag?.committed;
  }
  function paste(text, start) {
    if (!text) return;
    const truncated = text.length > maxPasteBytes || new TextEncoder().encode(text).length > maxPasteBytes;
    return send({ type: "paste", text: truncated ? "" : text, truncated }, start);
  }
  function key(code, text = "", start, { ctrl = false, alt = false, shift = false } = {}) {
    send({ type: "key", code, text, ctrl, alt, shift }, start);
  }
  function composing(e) {
    return started !== undefined || e.isComposing || e.keyCode === 229;
  }
  function command(e) {
    e.preventDefault();
    e.stopPropagation();
  }
  function blocked() {
    return blurred || target.disabled || target.readOnly;
  }
  function copy(e) {
    if (!e.isTrusted || !e.cancelable || e.defaultPrevented || !e.clipboardData ||
        blocked() || composing(e) || target.value !== "") return;
    const start = inputSequence();
    const editor = focus[clipboardEditor]?.();
    if (!allowed.has(editor)) return;
    const text = editor.selectedText;
    if (!text) return;
    const data = e.clipboardData;
    try {
      data.setData("text/plain", text);
      // A read-only or protected transfer can silently discard writes.
      if (data.getData("text/plain") !== text) return;
    } catch {
      return;
    }
    command(e);
    // Delete through ordinary editing so undo, onEdit and changes to
    // selection, focus or document during the transfer are respected.
    if (e.type === "cut" && attached.get(target) === handlers && !blocked() &&
        focus[clipboardEditor]?.() === editor)
      key("delete", "", start);
  }
  function keydown(e) {
    if (blocked() || e.defaultPrevented) return;
    // Let the native IME use Enter and arrows without bubbling to app shortcuts.
    if (composing(e)) {
      if (e.key === "Enter") confirming = true;
      e.stopPropagation();
      return;
    }
    if (confirming && e.key === "Enter") { command(e); return; }
    confirming = false;
    pending = echo = undefined;
    const ctrl = e.ctrlKey || e.metaKey;
    if (ctrl && !e.altKey && /^[azy]$/i.test(e.key)) {
      command(e);
      key("char", e.key.toLowerCase(), undefined, { ctrl: true, shift: e.shiftKey });
    } else if (keys.has(e.key)) {
      command(e);
      key(keys.get(e.key), "", undefined, { ctrl, alt: e.altKey, shift: e.shiftKey });
    }
  }
  function input(e) {
    const type = e.inputType, before = e.type === "beforeinput";
    const text = e.data ?? target.value;
    if (started !== undefined) {
      if (!before && type === "insertCompositionText") preedit = text;
      return;
    }
    // A modal or selection can change between beforeinput and input.
    // Keep normal single-character key semantics, including on mobile.
    let start = before ? inputSequence() : pending;
    pending = undefined;
    if (!before) target.value = "";
    if (blocked() || start === null || e.defaultPrevented || e.isComposing) return;
    const edit = edits.get(type);
    if (type === "insertCompositionText" || type === "insertFromComposition" ||
        (confirming && edit === "enter")) {
      if (e.cancelable) e.preventDefault();
      return;
    }
    // If the browser delivers the final candidate after compositionend,
    // consume one matching unkeyed echo even across event loop turns.
    if (echo && type === "insertText" && text === echo.text) {
      if (!echo.after) {
        if (e.cancelable) e.preventDefault();
        if (!before || e.cancelable) echo = undefined;
        return;
      }
      // Even in engines that sent the complete preedit, do not let an
      // ambiguous unkeyed repeat land in a newly selected field.
      start = echo.after;
    }
    echo = undefined;
    if (before && (!edit || !e.cancelable)) {
      pending = start;
      return;
    }
    if (edit) {
      command(e);
      if (edit.length === 1) key("char", edit, start, { ctrl: true });
      else key(edit, "", start);
    } else if (text) {
      if (type === "insertText" && text.length === (text.codePointAt(0) > 65535 ? 2 : 1))
        key("char", text, start);
      else paste(text, start);
    }
  }
  const handlers = {
    keydown, beforeinput: input, input,
    keyup(e) { if (e.key === "Enter") confirming = false; },
    focus() { blurred = false; },
    blur() {
      blurred = true;
      confirming = false;
      if (pending !== undefined) pending = null;
      started = preedit = undefined;
      target.value = "";
    },
    paste(e) {
      if (blocked() || e.defaultPrevented || !e.clipboardData) return;
      command(e);
      echo = pending = undefined;
      if (!composing(e)) paste(e.clipboardData.getData("text/plain"), inputSequence());
    },
    compositionstart() {
      echo = pending = preedit = undefined;
      started = inputSequence();
    },
    compositionend(e) {
      const start = started;
      started = undefined;
      target.value = "";
      // Chromium already delivered the final preedit. A subsequent
      // identical insertText there is a legitimate new edit.
      const complete = preedit === e.data;
      preedit = undefined;
      const id = focus.id, modal = focus.modalId;
      const committed = !blocked() && start !== undefined && paste(e.data, start);
      const repeat = committed && complete && id === focus.id && modal === focus.modalId;
      echo = e.data && { text: e.data, after: repeat ? committed : 0 };
    },
  };
  if (clipboard.length) handlers.copy = handlers.cut = copy;
  attached.set(target, handlers);
  for (const [type, handle] of Object.entries(handlers)) target.addEventListener(type, handle);
  return function detach() {
    if (attached.get(target) !== handlers) return;
    attached.delete(target);
    for (const [type, handle] of Object.entries(handlers)) target.removeEventListener(type, handle);
    target.value = "";
  };
}

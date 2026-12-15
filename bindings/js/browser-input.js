// A dedicated textarea holds only the browser's current composition. The
// editor owns committed text, selection and history. No DOM work at import.
import { canvasWheels, passiveMoves, clipboardEditor, inputSequence, pointerFrame, pointerOwner, tagInput } from "./input.js";

const attached = new WeakMap();
// A host can detach in beforeinput and immediately reuse the same element.
// Remember only that an unfinished input must not reach the next editor.
const interrupted = new WeakSet();
// A synchronous remount may happen inside compositionend itself.
const remountEcho = new WeakMap();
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
  let started, preedit, confirming = false, blurred = false;
  let echo = remountEcho.get(target);
  remountEcho.delete(target);
  let pending = interrupted.delete(target) ? null : undefined;
  function send(event, start) {
    const tag = start === undefined ? undefined : tagInput(event, start);
    const revision = focus.hoverRevision;
    const handled = focus.dispatch(event);
    // onSubmit and onEdit can synchronously remove or replace this app.
    if ((handled || revision !== focus.hoverRevision) && attached.get(target) === handlers) redraw();
    return handled ? tag?.committed : false;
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
      // Install the guard before onEdit can detach and bind a different
      // editor. Only the same binding can accept an unkeyed repeat.
      const candidate = echo = e.data && { text: e.data, after: 0 };
      const committed = !blocked() && start !== undefined && paste(e.data, start);
      if (committed && complete && attached.get(target) === handlers &&
          id === focus.id && modal === focus.modalId) candidate.after = committed;
    },
  };
  if (clipboard.length) handlers.copy = handlers.cut = copy;
  attached.set(target, handlers);
  for (const [type, handle] of Object.entries(handlers)) target.addEventListener(type, handle);
  return function detach() {
    if (attached.get(target) !== handlers) return;
    attached.delete(target);
    if (pending !== undefined || started !== undefined) interrupted.add(target);
    if (echo) {
      // Carry only a one-shot duplicate guard, never the previous owner's
      // permission to repeat. Retain no candidate on an unbound element.
      remountEcho.set(target, { text: echo.text, after: 0 });
      queueMicrotask(() => remountEcho.delete(target));
      echo = undefined;
    }
    for (const [type, handle] of Object.entries(handlers)) target.removeEventListener(type, handle);
    target.value = "";
  };
}

// CSSOM exposes the transformed border box but untransformed padding,
// borders and used size. Scale each axis independently back to content.
function contentBox(canvas, host) {
  const rect = canvas.getBoundingClientRect();
  const css = host.getComputedStyle(canvas);
  const px = key => parseFloat(css[key]) || 0;
  const inset = side => px("border" + side + "Width") + px("padding" + side);
  const x = inset("Left"), y = inset("Top");
  const dx = x + inset("Right"), dy = y + inset("Bottom");
  const border = css.boxSizing === "border-box";
  const sx = dx ? rect.width / (px("width") + (border ? 0 : dx)) : 1;
  const sy = dy ? rect.height / (px("height") + (border ? 0 : dy)) : 1;
  return { left: rect.left + sx * x, top: rect.top + sy * y,
    width: rect.width - sx * dx, height: rect.height - sy * dy };
}

export function bindCanvasPointer(canvas, renderer, focus, redraw, { hover = false } = {}) {
  const host = canvas?.ownerDocument?.defaultView;
  if (!host || canvas.localName !== "canvas" || attached.has(canvas) ||
      typeof canvas.setPointerCapture !== "function")
    throw new TypeError("Expected a dedicated HTML canvas with no existing binding");
  if (typeof renderer?.[pointerFrame] !== "function" || typeof focus?.[pointerFrame] !== "function" ||
      typeof redraw !== "function") throw new TypeError("Expected a CanvasRenderer, Focus and redraw callback");
  if (typeof hover !== "boolean") throw new TypeError("Expected boolean hover");
  const frame = () => renderer[pointerFrame](canvas, focus);
  frame(); // Check the renderer's target even when attaching before the first paint.
  let held, pressing = false;

  function release() {
    const { id } = held;
    held = undefined;
    if (canvas.hasPointerCapture(id)) canvas.releasePointerCapture(id);
  }
  function cancel(paint = true) {
    if (!held) return;
    const { owner } = held;
    release();
    if (owner === focus[pointerOwner] && focus.cancelPointer() && paint &&
        attached.get(canvas) === handlers && frame()) redraw();
  }
  function leave() {
    if (hover && focus.clearHover() && attached.get(canvas) === handlers && frame()) redraw();
  }
  function route(e, kind, button) {
    const token = frame();
    if (!token || e.defaultPrevented || canvas.getAttribute("aria-disabled") === "true" ||
        (held && (held.token !== token || held.owner !== focus[pointerOwner]))) {
      cancel();
      leave();
      return;
    }
    const box = contentBox(canvas, host);
    if (!(box.width > 0 && box.height > 0) ||
        (held && (box.width !== held.width || box.height !== held.height))) {
      cancel();
      leave();
      return;
    }
    let x = (e.clientX - box.left) * canvas.width / box.width;
    let y = (e.clientY - box.top) * canvas.height / box.height;
    if (held && button === "left" && kind === "move") {
      x = Math.max(0, Math.min(x, canvas.width - 1));
      y = Math.max(0, Math.min(y, canvas.height - 1));
    }
    const point = renderer.point(x, y);
    if (!point) {
      if (kind === "release") cancel();
      leave();
      return;
    }
    if (kind === "release") release();
    const press = kind === "press" && button === "left";
    const event = { type: "mouse", kind, button, ...point,
      ctrl: !!(e.ctrlKey || e.metaKey), alt: !!e.altKey, shift: !!e.shiftKey };
    const wheel = e.type === "wheel";
    if (press) pressing = true;
    if (wheel) canvasWheels.add(event);
    const revision = focus.hoverRevision;
    let handled;
    try {
      handled = focus.dispatch(event);
    } finally {
      if (wheel) canvasWheels.delete(event);
      if (press) pressing = false;
    }
    // A wheel can disarm a release button even when the page scrolls.
    const disarmed = wheel && held && held.owner !== focus[pointerOwner];
    if (disarmed) release();
    const changed = revision !== focus.hoverRevision;
    if (!handled) {
      if ((disarmed || changed) && attached.get(canvas) === handlers) redraw();
      return;
    }
    e.preventDefault();
    e.stopPropagation();
    if (attached.get(canvas) !== handlers) return;
    if (!changed && passiveMoves.has(event)) return;
    if (press && focus[pointerOwner]) {
      const id = e.pointerId;
      held = { id, owner: focus[pointerOwner], token, width: box.width, height: box.height };
      try {
        canvas.setPointerCapture(id);
      } catch {
        cancel();
        return;
      }
    }
    redraw();
  }
  function lost(e) {
    if (held && held.id === e.pointerId) cancel();
  }
  const blur = () => { cancel(); leave(); };
  const handlers = {
    pointerdown(e) {
      if (pressing || !e.isPrimary || e.button !== 0) return;
      // A fresh press can follow a release lost while the host was hidden.
      if (held?.id === e.pointerId) cancel();
      if (!held && attached.get(canvas) === handlers) route(e, "press", "left");
    },
    pointermove(e) {
      if (held) {
        if (e.pointerId !== held.id) return;
        if (!(e.buttons & 1)) cancel();
        else route(e, "move", "left");
      } else if (hover && e.isPrimary && !e.buttons) route(e, "move", "none");
      else if (e.isPrimary && e.buttons) leave();
    },
    pointerup(e) {
      if (!held || held.id !== e.pointerId) return;
      if (e.button !== 0) cancel();
      else route(e, "release", "left");
    },
    pointerleave(e) { if (e.isPrimary) leave(); },
    pointercancel(e) { lost(e); if (e.isPrimary) leave(); },
    lostpointercapture: lost, blur,
    contextlost() { cancel(false); if (hover) focus.clearHover(); },
    wheel(e) {
      if (!e.cancelable || e.ctrlKey || e.metaKey || (!e.deltaX && !e.deltaY)) return;
      const horizontal = Math.abs(e.deltaX) > Math.abs(e.deltaY);
      route(e, "press", horizontal ? (e.deltaX > 0 ? "wheel_right" : "wheel_left")
                                  : (e.deltaY > 0 ? "wheel_down" : "wheel_up"));
    },
  };
  attached.set(canvas, handlers);
  for (const [type, handle] of Object.entries(handlers))
    canvas.addEventListener(type, handle, type === "wheel" ? { passive: false } : false);
  host.addEventListener("blur", blur);
  return function detach() {
    if (attached.get(canvas) !== handlers) return;
    attached.delete(canvas);
    host.removeEventListener("blur", blur);
    for (const [type, handle] of Object.entries(handlers)) canvas.removeEventListener(type, handle);
    // A press handler can unmount after Focus takes capture but before
    // setPointerCapture. Cancel while the control is still available.
    if (hover) focus.clearHover();
    if (pressing) focus.cancelPointer();
    else cancel(false);
  };
}

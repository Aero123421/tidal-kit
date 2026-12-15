// Shared by the Node decoder, headless input and portable control events.
export const codes = [
  "char", "enter", "tab", "escape", "backspace", "up", "down", "left", "right",
  "home", "end", "page_up", "page_down", "insert", "delete", "f1", "f2", "f3",
  "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
];
export const buttons = ["left", "middle", "right", "none", "wheel_up", "wheel_down", "wheel_left", "wheel_right"];
export const kinds = ["press", "release", "move"];

// Inline prompts share one height limit and coordinate policy in runApp
// and TestScreen. Apply the limit even to the initial Wasm allocation.
export function rowLimit(inlineRows = 0, options) {
  if (!Number.isInteger(inlineRows) || inlineRows < 0 || inlineRows > 8192)
    throw new RangeError("inlineRows must be an integer in 0..8192");
  if (inlineRows && options && (options.mouse || options.hover || options.overlay ||
      options.images === "kitty" || (options.mousePixels ?? "off") !== "off"))
    throw new RangeError("inlineRows cannot use mouse tracking, Kitty images or overlays");
  return inlineRows || Infinity;
}

// Logical order across input chunks and independent focus routers. Keep the
// public event shape unchanged and retain neither events nor their targets.
let sequence = 0;
export function inputSequence() { return ++sequence; }
// Private ownership tags for terminal paste and presses, browser composition and beforeinput.
export const inputStarts = new WeakMap();
export const createDecoder = Symbol("createDecoder");
// Internal route for a browser clipboard event. A control ID alone does
// not distinguish different documents or modal scopes.
export const clipboardEditor = Symbol("clipboardEditor");
// The browser bridge must match a canvas, its last presentation and the
// exact gesture still held by Focus. IDs can survive a cancelled drag.
export const pointerFrame = Symbol("pointerFrame");
export const pointerOwner = Symbol("pointerOwner");
// A modal can block the controls below it without claiming the page's wheel.
// Keep this distinction private to synchronous canvas dispatch.
export const canvasWheels = new WeakSet();
export const passiveMoves = new WeakSet();
export function tagInput(event, start, received) {
  const tag = { start, received, committed: 0 };
  inputStarts.set(event, tag);
  return tag;
}
// Apply once at receipt, before a resize can queue input. Only follow a
// physical drag that started in this focus interval. Untagged pastes are
// atomic; tagged input can also arrive after a browser composition finishes.
export function focusedInputGate(enabled = false) {
  if (typeof enabled !== "boolean") throw new TypeError("Expected boolean focusedInput");
  if (!enabled) return;
  let held = 0, resumed = 0;
  return {
    cancel() { held = 0; },
    accepts(event, focused) {
      if (event.type === "focus") {
        if (!event.focused) held = 0;
        else if (!focused) resumed = inputSequence();
        return true;
      }
      if (event.type === "key") return focused;
      if (event.type === "paste") {
        const origin = inputStarts.get(event);
        if (focused && !origin?.blurred && !(origin?.start < resumed)) return true;
        if (origin) origin.stale = true;
        return false;
      }
      if (event.type !== "mouse") return true;
      if (!focused) return false;
      const { kind, button } = event;
      const bit = button === "left" ? 1 : button === "middle" ? 2 : button === "right" ? 4 : 0;
      if (kind === "move" && button === "none") held = 0; // lost release
      if (!bit && !(kind === "release" && button === "none")) return true;
      if (kind === "press") {
        held |= bit;
        return true;
      }
      if (kind === "release") {
        const match = button === "none" ? held : held & bit;
        held &= ~match;
        return match !== 0;
      }
      return !!(held & bit);
    },
  };
}

// Observe a rejected promise before throwing through the host's synchronous
// error path. Otherwise the orphan rejection can interrupt terminal cleanup.
export function syncResult(value, callback) {
  if (typeof value?.then === "function") {
    Promise.resolve(value).catch(() => {});
    throw new TypeError(callback + " must be synchronous");
  }
  return value;
}

// Run user cleanup with a live screen, even if the session failed. Preserve
// the first error while still attempting to release the native resources.
export function disposeScreen(ui, onDispose, completed) {
  try {
    syncResult(onDispose?.(ui), "onDispose");
  } catch (error) {
    if (completed) {
      completed = false;
      throw error;
    }
  } finally {
    try { ui.destroy(); }
    catch (error) { if (completed) throw error; }
  }
}

// A draw may precede queued focus events or belong to an app that only
// forwards keys. Suppress focus visuals without reordering input.
export const blurredFrames = new WeakSet();
// Preserve the keyboard owner's viewport while its caret is hidden.
export const retainCaretSpace = Symbol("retainCaretSpace");
// The optional line editor shares the screen's field styling without a
// dependency from the core entry point back to the line editor.
export const lineEditors = new WeakSet();
export const restyleField = Symbol("restyleField");
export const editorSystem = Symbol("editorSystem");

// The host owns the clock. A draw can request just one continuation, shared
// by all animated controls. A saved callback cannot restart an idle session.
export function drawFrame(ui, draw, frame, running) {
  const { focused, reducedMotion } = frame;
  let requested = 0;
  frame.requestFrame = (fps = 60) => {
    if (!running?.()) return false;
    if (!Number.isInteger(fps) || fps < 1 || fps > 240)
      throw new RangeError("requestFrame fps must be 1..240");
    if (!focused || reducedMotion) return false;
    requested = Math.max(requested, fps);
    return true;
  };
  try {
    if (!focused) blurredFrames.add(ui);
    syncResult(draw(ui, frame), "draw");
    return running() ? requested : 0;
  } finally {
    if (!focused) blurredFrames.delete(ui);
    running = undefined;
  }
}

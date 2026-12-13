// Shared by the Node decoder, headless input and portable control events.
export const codes = [
  "char", "enter", "tab", "escape", "backspace", "up", "down", "left", "right",
  "home", "end", "page_up", "page_down", "insert", "delete", "f1", "f2", "f3",
  "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
];
export const buttons = ["left", "middle", "right", "none", "wheel_up", "wheel_down", "wheel_left", "wheel_right"];
export const kinds = ["press", "release", "move"];

// Logical order across input chunks and independent focus routers. Keep the
// public event shape unchanged and retain neither events nor their targets.
let sequence = 0;
export function inputSequence() { return ++sequence; }
export const pasteStarts = new WeakMap();

// Observe a rejected promise before throwing through the host's synchronous
// error path. Otherwise the orphan rejection can interrupt terminal cleanup.
export function syncResult(value, callback) {
  if (typeof value?.then === "function") {
    Promise.resolve(value).catch(() => {});
    throw new TypeError(callback + " must be synchronous");
  }
  return value;
}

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
    syncResult(draw(ui, frame), "draw");
    return running() ? requested : 0;
  } finally {
    running = undefined;
  }
}

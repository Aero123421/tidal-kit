// Node resolves the "solid-js" entry to its SSR implementation. All reactive
// primitives here must share Solid's client graph, including those used by apps.
import { batch, createReaction, createRoot, createSignal, onCleanup, untrack } from "solid-js/dist/solid.js";
import { Focus, runApp } from "tidal-kit";

export {
  batch, createEffect, createMemo, createSignal, onCleanup, onMount, untrack,
} from "solid-js/dist/solid.js";
export {
  Attr, Viewport, box, button, column, defaultTheme, grid, modal, progress, row, spacer, stack, text, themes, view, virtualList,
} from "tidal-kit";

const noop = () => {};

// Publish clock values, never the host frame itself. A retained request
// cannot schedule work after this draw, even in a custom host.
function clockFrame({ time = 0, delta = 0, focused = true, cellPixels, reducedMotion = false, requestFrame } = {}) {
  const value = { time, delta, focused, reducedMotion,
    requestFrame(fps = 60) {
      return focused && !reducedMotion && !!requestFrame?.(fps);
    },
  };
  if (cellPixels) value.cellPixels = cellPixels;
  return { value: Object.freeze(value), end() { requestFrame = undefined; } };
}

function sync(result, callback) {
  if (typeof result?.then === "function") {
    Promise.resolve(result).catch(() => {});
    throw new TypeError(callback + " must be synchronous");
  }
  return result;
}

/** A reactive root on a caller-owned Tidal surface. Owns no timer or stream. */
export function mount(ui, setup, controls = {}, initialFrame) {
  return attach(ui, setup, controls, initialFrame);
}

function attach(ui, setup, { stop = noop, redraw = noop }, initialFrame) {
  const focus = new Focus();
  const listeners = new Set();
  let dirty = true, painting = false, closed = false, dispose;
  let publishingClock = false;
  function check() {
    if (closed) throw new Error("Solid view is disposed");
  }
  function invalidate() {
    if (dirty || closed) return;
    dirty = true;
    if (!painting) redraw();
  }
  function onInput(fn) {
    check();
    listeners.add(fn);
    const remove = () => { listeners.delete(fn); };
    onCleanup(remove);
    return remove;
  }
  function close() {
    if (closed) return;
    closed = true;
    listeners.clear();
    // Cancel previews before component cleanup releases their controllers.
    try { focus.reset(); }
    finally { dispose?.(); }
  }
  const first = clockFrame(initialFrame);
  try {
    const root = createRoot(cleanup => {
      dispose = cleanup;
      const [size, resize] = createSignal({ width: ui.width, height: ui.height });
      const [frame, tick] = createSignal(first.value);
      const view = sync(setup({ size, frame, focus, stop, onInput, redraw: invalidate }), "Solid setup");
      if (typeof view !== "function") throw new TypeError("Setup must return a function producing a Tidal tree");
      const pending = { ui, tree: () => untrack(view) };
      // Invalidate once, then wait for the host's next frame before tracking
      // again. This also tracks signals read lazily by virtual row painters.
      const track = createReaction(() => {
        // Clock changes go straight to paint, where Focus checks the held
        // button against the new hit map. Other signals must block input now.
        if (!publishingClock) focus.invalidate(pending);
        invalidate();
      });
      const sameSize = () => ui.width === size().width && ui.height === size().height;
      function draw(next, hover) {
        check();
        const current = next && clockFrame(next);
        painting = true;
        try {
          if (next?.focused === false && focus.cancelPointer()) dirty = true;
          if (hover && sameSize()) dispatch(hover);
          publishingClock = !!next && next.focused !== false && sameSize();
          batch(() => {
            const { width, height } = ui;
            if (!sameSize()) {
              resize({ width, height });
              if (!next && frame().cellPixels) {
                const { cellPixels, ...rest } = frame();
                tick(Object.freeze(rest));
              }
              dirty = true;
            }
            if (current) tick(current.value);
          });
          publishingClock = false;
          // A deck needs its placements on every frame, including idle redraws.
          if (dirty || focus.hasViews) {
            track(() => ui.draw(sync(view(), "Solid view"), { focus }));
            dirty = false;
          }
        } catch (error) {
          focus.invalidate();
          throw error;
        } finally {
          publishingClock = false;
          current?.end();
          painting = false;
        }
      }
      function dispatch(event) {
        check();
        const pressed = focus.pressedId;
        // Painting here would route events to unshown controls and could race
        // an in-flight overlay write.
        if (publishingClock || !sameSize()) focus.invalidate();
        batch(() => {
          const handled = focus.dispatch(event);
          if (handled || pressed !== focus.pressedId) invalidate();
          if (handled) return;
          for (const fn of [...listeners]) {
            if (listeners.has(fn)) sync(fn(event), "onInput callbacks");
          }
        });
      }
      return { draw, dispatch, dispose: close };
    });
    root.draw();
    first.end();
    return root;
  } catch (error) {
    first.end();
    close();
    throw error;
  }
}

/** Use Tidal's Node session for input decoding, terminal restoration and pacing. */
export async function render(setup, options = {}) {
  let root, hover, held = false;
  try {
    await runApp({
      ...options,
      draw(ui, frame) {
        if (!root) root = attach(ui, setup, frame, frame);
        else root.draw(frame, hover);
        hover = undefined;
      },
      onEvent(event) {
        // Coalesce ordinary hover. The first buttonless motion after a press
        // must end the gesture even if another event precedes the next draw.
        const mouse = event.type === "mouse";
        const motion = mouse && event.kind === "move" && event.button === "none";
        hover = options.hover && motion && !held ? event : undefined;
        if (mouse && event.kind === "press" && event.button === "left") held = true;
        if (motion || (event.type === "focus" && !event.focused) ||
            (mouse && event.kind === "release" && (event.button === "left" || event.button === "none"))) held = false;
        if (!hover) root?.dispatch(event);
      },
    });
  } finally {
    root?.dispose();
  }
}

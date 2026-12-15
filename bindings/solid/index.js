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

// Keep the route outside the root's closure. A saved Focus or dispatch
// function must not keep the host, painter or borrowed screen after teardown.
function bindControls(focus, route) {
  const handle = focus.dispatch.bind(focus);
  focus.dispatch = event => route?.(event, false) ?? false;
  return { handle, detach() { route = undefined; } };
}

function attach(ui, setup, { stop = noop, redraw = noop, recorder }, initialFrame) {
  const focus = new Focus();
  // A borrowed screen can resize away and back between frames, clearing
  // the cells and retiring every hit even when width and height match.
  let sizeRevision = ui.sizeRevision;
  let paintedId, paintedPress;
  const listeners = new Set();
  let dirty = true, painting = false, closed = false, dispose, controls;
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
    controls?.detach();
    listeners.clear();
    // Cancel previews before component cleanup releases their controllers.
    try { focus.reset(); }
    catch (error) {
      try { dispose?.(); } catch { /* preserve cancellation failure */ }
      throw error;
    }
    dispose?.();
  }
  const first = clockFrame(initialFrame);
  try {
    focus._windowFocus?.(initialFrame?.focused);
    const root = createRoot(cleanup => {
      dispose = cleanup;
      const [size, resize] = createSignal({ width: ui.width, height: ui.height });
      const [frame, tick] = createSignal(first.value);
      // Preserve the actual Focus for browser ownership checks. Route its
      // events through the same signal batch as root.dispatch.
      const sameSize = () => ui.sizeRevision === sizeRevision && ui.width === size().width && ui.height === size().height;
      controls = bindControls(focus, dispatch);
      const view = sync(setup({ ui, size, frame, focus, stop, onInput, redraw: invalidate }), "Solid setup");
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
      function draw(next, hover) {
        check();
        const current = next && clockFrame(next);
        painting = true;
        try {
          const focused = next?.focused;
          if (focus._windowFocus?.(focused) ?? (focused === false && focus.cancelPointer())) dirty = true;
          if (hover && sameSize()) dispatch(hover);
          publishingClock = !!next && next.focused !== false && sameSize();
          batch(() => {
            const { width, height } = ui;
            if (!sameSize()) {
              sizeRevision = ui.sizeRevision;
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
          if (dirty || focus._needsPaint || focus.hasViews || paintedId !== focus.id || paintedPress !== focus.pressedId) {
            track(() => ui.draw(sync(view(), "Solid view"), { focus, recorder }));
            paintedId = focus.id;
            paintedPress = focus.pressedId;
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
      function dispatch(event, bubble = true) {
        check();
        const pressed = focus.pressedId, captured = focus.capturedId;
        // Painting here would route events to unshown controls and could race
        // an in-flight overlay write.
        if (publishingClock || !sameSize()) focus.invalidate();
        let handled;
        batch(() => {
          handled = controls.handle(event);
          if (handled || event.type === "focus" || pressed !== focus.pressedId || captured !== focus.capturedId) invalidate();
          if (handled || !bubble) return;
          for (const fn of [...listeners]) {
            if (listeners.has(fn)) sync(fn(event), "onInput callbacks");
          }
        });
        return !closed && handled;
      }
      return { get focus() { return focus; }, draw, dispatch(event) { dispatch(event); }, dispose: close };
    });
    root.draw();
    first.end();
    return root;
  } catch (error) {
    first.end();
    try { close(); } catch { /* preserve setup or initial draw error */ }
    throw error;
  }
}

/** Use Tidal's Node session for input decoding, terminal restoration and pacing. */
export async function render(setup, options = {}) {
  const { onDispose, recorder, ...settings } = options;
  if (onDispose !== undefined && typeof onDispose !== "function") throw new TypeError("Expected onDispose(ui)");
  let root, hover, held = false;
  try {
    await runApp({
      ...settings,
      onDispose(ui) {
        // Component cleanup must still be able to use screen-owned controls.
        try { root?.dispose(); }
        catch (error) {
          try { Promise.resolve(onDispose?.(ui)).catch(noop); } catch { /* preserve the first error */ }
          throw error;
        }
        return onDispose?.(ui);
      },
      draw(ui, frame) {
        if (!root) root = attach(ui, setup, { stop: frame.stop, redraw: frame.redraw, recorder }, frame);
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

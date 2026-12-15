import {
  Children, createContext, createElement as h, useContext, useLayoutEffect, useRef, useSyncExternalStore,
} from "react";
import { runApp, Focus } from "tidal-kit";
import { createHost, hostTree } from "./host.js";

export { Attr, defaultTheme, themes } from "tidal-kit";
export const Box = props => h("tk-box", props);
export const Row = props => h("tk-row", props);
export const Column = props => h("tk-column", props);
export const Grid = props => h("tk-grid", props);
export const Button = props => h("tk-button", props);
export const Stack = props => h("tk-stack", props);
export const Modal = props => h("tk-modal", props);
export const Text = props => props.gradient === undefined
  ? h("tk-text", props) : h(GradientText, props);
export const Spacer = props => h("tk-spacer", props);
export const View = props => h("tk-view", props);
export const Progress = props => h("tk-progress", props);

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
const idle = () => noop;
const initial = clockFrame().value;
const Session = createContext(null);
function useSession() {
  const value = useContext(Session);
  if (!value) throw new Error("Render inside Tidal Kit's render() or createRoot()");
  return value;
}
let graphemes;
function interpolate(stops, fraction) {
  const n = fraction * (stops.length - 1);
  const index = Math.min(stops.length - 2, Math.floor(n));
  const a = stops[index], b = stops[index + 1];
  const t = n - index;
  let rgb = 0;
  for (let shift = 0; shift <= 16; shift += 8) {
    const av = (a >> shift) & 255, bv = (b >> shift) & 255;
    rgb |= Math.round(av + (bv - av) * t) << shift;
  }
  return rgb;
}
function GradientText({ children, gradient, align, ...options }) {
  const { measure } = useSession();
  const { width } = useSize();
  if (!Array.isArray(gradient) || gradient.length < 2 || gradient.length > 256 ||
      !gradient.every(c => Number.isInteger(c) && c >= 0 && c <= 0xffffff)) {
    throw new RangeError("Expected 2..256 gradient colors in 0xRRGGBB");
  }
  const value = Children.toArray(children).map(part => {
    if (!["string", "number", "bigint"].includes(typeof part))
      throw new TypeError("A gradient accepts only text and numbers");
    return String(part);
  }).join("");
  if (value.length > 1048576) throw new RangeError("Text exceeds 1 MiB");
  graphemes ??= new Intl.Segmenter("ja", { granularity: "grapheme" });
  const parts = [];
  let cells = 0;
  for (const { segment } of graphemes.segment(value)) {
    const n = measure(segment);
    if (cells + n > width) break;
    cells += n;
    parts.push(segment);
  }
  const props = { height: 1, ...options, justify: align === "right" ? "end" : align };
  if (options.width === undefined && options.flex === undefined && (!align || align === "left"))
    props.width = cells;
  return h(Row, props, parts.map((glyph, key) =>
    h("tk-text", { key, part: options.part, fg: interpolate(gradient, key / Math.max(1, parts.length - 1)) }, glyph)));
}
export function useApp() {
  return useSession().controls;
}
export function useSize() {
  const size = useSession().size;
  return useSyncExternalStore(size.subscribe, size.get);
}
export function useFrame(enabled = true) {
  const clock = useSession().clock;
  // A late commit may wake a host before passive subscriptions run.
  // Publish demand at commit so the next tick cannot be lost.
  const automatic = enabled && enabled !== "manual";
  useLayoutEffect(() => automatic ? clock.observe() : undefined, [automatic, clock]);
  return useSyncExternalStore(enabled ? clock.subscribe : idle, enabled ? clock.get : () => initial);
}
export function useReducedMotion() {
  const clock = useSession().clock;
  return useSyncExternalStore(clock.subscribe, () => clock.get().reducedMotion);
}
export function useInput(callback, enabled = true) {
  const { listeners } = useSession();
  const current = useRef(callback);
  useLayoutEffect(() => { current.current = callback; });
  useLayoutEffect(() => {
    if (!enabled) return;
    const listener = event => current.current(event);
    listeners.add(listener);
    return () => { listeners.delete(listener); };
  }, [listeners, enabled]);
}
export function useKey(callback, enabled = true) {
  useInput(event => { if (event.type === "key") return callback(event); }, enabled);
}
const symbols = {
  dots: [..."⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"],
  wave: [..."▁▂▃▄▅▆▇█▇▆▅▄▃▂"],
  ascii: ["|", "/", "-", "\\"],
};
/** Build at most one viewport of rows. Parent controls scroll position. */
export function VirtualList({ itemCount, start = 0, rows, renderItem, ...options }) {
  const { height } = useSize();
  for (const value of [itemCount, start, rows]) {
    if (!Number.isSafeInteger(value) || value < 0) throw new RangeError("Invalid list dimensions");
  }
  const limit = Math.min(height, rows);
  const children = [];
  const end = Math.min(itemCount, start + limit);
  for (let i = start; i < end; i++) {
    children.push(h(Column, { key: i, height: 1 }, renderItem(i)));
  }
  return h(Column, { ...options, height: limit }, children);
}
export function Spinner({ variant = "dots", active = true, interval = 90, ...options }) {
  const reduced = useReducedMotion();
  const { time } = useFrame(active && !reduced);
  if (!Object.hasOwn(symbols, variant)) throw new TypeError("Unknown spinner variant");
  if (!Number.isFinite(interval) || interval < 1) throw new RangeError("interval must be at least 1 ms");
  const glyphs = symbols[variant];
  return h(Text, options, glyphs[Math.floor(time * 1000 / interval) % glyphs.length]);
}

function store(value) {
  const listeners = new Set();
  let active = 0;
  return {
    get: () => value,
    get active() { return active > 0; },
    observe() {
      active++;
      return () => { active--; };
    },
    subscribe(fn) {
      listeners.add(fn);
      return () => { listeners.delete(fn); };
    },
    publish(next) {
      value = Object.freeze(next);
      for (const fn of [...listeners]) fn();
    },
  };
}

// Keep the route outside the root's closure. A saved Focus or dispatch
// function must not keep the host, painter or borrowed screen after teardown.
function bindControls(focus, route) {
  const handle = focus.dispatch.bind(focus);
  focus.dispatch = event => route?.(event, false) ?? false;
  return { handle, detach() { route = undefined; } };
}

function attach(ui, { stop = noop, redraw = noop, recorder }) {
  let dirty = true, closed = false, painting = false, failure;
  let publishingClock = false;
  const listeners = new Set();
  const focus = new Focus();
  // A borrowed screen can resize away and back between frames, clearing
  // the cells and retiring every hit even when width and height match.
  let sizeRevision = ui.sizeRevision;
  let paintedId, paintedPress;
  // Browser bridges need the real Focus (including ownership checks), but
  // control callbacks must commit through the reconciler, as in root.dispatch.
  const controls = bindControls(focus, dispatch);
  const pending = { ui, tree: () => hostTree(root) };
  const size = store(Object.freeze({ width: ui.width, height: ui.height }));
  const clock = store(initial);
  const session = {
    controls: Object.freeze({ ui, focus, stop, redraw }), listeners, size, clock, measure: s => ui.measure(s),
  };
  function requestPaint() {
    dirty = true;
    if (!closed && !painting) redraw();
  }
  const root = {
    children: [],
    dirty() {
      // A clock commit goes straight to paint. Let Focus compare the new
      // hit map with the held button. Queued commits must block input now.
      if (!publishingClock) focus.invalidate(pending);
      requestPaint();
    },
  };
  function check() {
    if (failure) throw failure;
    if (closed) throw new Error("Root is unmounted");
  }
  const host = createHost(root, reason => {
    failure ??= reason instanceof Error ? reason : new Error(String(reason));
    root.dirty();
  });

  const sameSize = () => ui.sizeRevision === sizeRevision && ui.width === size.get().width && ui.height === size.get().height;
  function windowFocus(frame) {
    const focused = frame?.focused;
    if (focus._windowFocus?.(focused) ?? (focused === false && focus.cancelPointer())) dirty = true;
  }
  function refresh(frame) {
    const { width, height } = ui;
    const resized = !sameSize();
    if (resized) {
      sizeRevision = ui.sizeRevision;
      dirty = true;
    }
    if (frame || resized) {
      host.sync(() => {
        if (resized) size.publish({ width, height });
        if (frame) clock.publish(frame.value);
        else if (clock.get().cellPixels) {
          const { cellPixels, ...rest } = clock.get();
          clock.publish(rest);
        }
      });
    }
  }
  function paint() {
    check();
    // Custom views may read mutable controllers and reserve image placements
    // between overlay.begin() and overlay.prepare(), even on a clean commit.
    if (!dirty && !focus._needsPaint && !focus.hasViews && paintedId === focus.id && paintedPress === focus.pressedId) return;
    ui.draw(hostTree(root), { focus, recorder });
    paintedId = focus.id;
    paintedPress = focus.pressedId;
    dirty = false;
  }
  function dispatch(event, bubble = true) {
    check();
    const pressed = focus.pressedId, captured = focus.capturedId;
    // Input may arrive during an asynchronous overlay write. Never paint here.
    if (publishingClock || !sameSize()) focus.invalidate();
    let handled;
    host.sync(() => {
      handled = controls.handle(event);
      // An unrelated shortcut can disarm a held button and still belong to the app.
      if (handled || event.type === "focus" || pressed !== focus.pressedId || captured !== focus.capturedId) requestPaint();
      if (handled || !bubble) return;
      for (const listener of [...listeners]) {
        if (!listeners.has(listener)) continue;
        const result = listener(event);
        if (typeof result?.then === "function") {
          Promise.resolve(result).catch(() => {});
          throw new TypeError("useInput and useKey callbacks must be synchronous");
        }
      }
    });
    if (!bubble && closed) return false;
    check();
    return handled;
  }
  return {
    get focus() { return focus; },
    get clockActive() { return !closed && clock.active; },
    render(element, frame) {
      check();
      const current = frame && clockFrame(frame);
      painting = true;
      try {
        windowFocus(frame);
        refresh(current);
        host.update(h(Session.Provider, { value: session }, element));
        paint();
      } finally {
        current?.end();
        painting = false;
      }
    },
    draw(frame, hover) {
      check();
      const current = frame && clockFrame(frame);
      painting = true;
      try {
        windowFocus(frame);
        if (hover && sameSize()) dispatch(hover);
        // An asynchronous commit can wake us before useSyncExternalStore
        // has subscribed. Deliver this tick to newly mounted children too.
        if (dirty && frame) host.flushEffects();
        publishingClock = !!frame && frame.focused !== false && sameSize();
        refresh(current);
        publishingClock = false;
        paint();
      } catch (error) {
        focus.invalidate();
        throw error;
      } finally {
        publishingClock = false;
        current?.end();
        painting = false;
      }
    },
    dispatch(event) { dispatch(event); },
    unmount() {
      if (closed) return;
      closed = true;
      controls.detach();
      listeners.clear();
      // Cancel previews before component cleanup releases their controllers.
      const previous = failure;
      try { focus.reset(); }
      finally { host.unmount(); }
      // React reports effect cleanup errors to the host, not to unmount().
      if (!previous && failure) throw failure;
    },
  };
}

/** A caller-owned surface for tests, embedded views, and custom transports. */
export function createRoot(ui, controls = {}) {
  return attach(ui, controls);
}

/** Node owns the terminal. With no explicit fps the clock runs only while observed. */
export async function render(element, options = {}) {
  const { fps, animating, onDispose, recorder, ...settings } = options;
  if (animating !== undefined && typeof animating !== "function")
    throw new TypeError("Expected an animating() function");
  if (onDispose !== undefined && typeof onDispose !== "function") throw new TypeError("Expected onDispose(ui)");
  let root, hover, held = false;
  try {
    await runApp({
      ...settings, fps: fps ?? 24,
      animating: () => (fps !== undefined || root?.clockActive) && (animating?.() ?? true),
      onDispose(ui) {
        // Component cleanup must still be able to use screen-owned controls.
        try { root?.unmount(); }
        catch (error) {
          try { Promise.resolve(onDispose?.(ui)).catch(noop); } catch { /* preserve the first error */ }
          throw error;
        }
        return onDispose?.(ui);
      },
      draw(ui, frame) {
        if (!root) {
          root = createRoot(ui, { stop: frame.stop, redraw: frame.redraw, recorder });
          root.render(element, frame);
        } else root.draw(frame, hover);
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
    root?.unmount();
  }
}
export const App = Object.freeze({ render });

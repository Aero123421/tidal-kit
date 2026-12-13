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

// Publish just the clock and optional geometry. Session controls stay separate.
function clockFrame({ time, delta, focused, cellPixels }) {
  const value = { time, delta, focused: focused ?? true };
  if (cellPixels) value.cellPixels = cellPixels;
  return value;
}
const idle = () => noop;
const initial = Object.freeze({ time: 0, delta: 0, focused: true });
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
    h("tk-text", { key, fg: interpolate(gradient, key / Math.max(1, parts.length - 1)) }, glyph)));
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
  return useSyncExternalStore(enabled ? clock.subscribe : idle, enabled ? clock.get : () => initial);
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
  const { time } = useFrame(active);
  if (!Object.hasOwn(symbols, variant)) throw new TypeError("Unknown spinner variant");
  if (!Number.isFinite(interval) || interval < 1) throw new RangeError("interval must be at least 1 ms");
  const glyphs = symbols[variant];
  return h(Text, options, glyphs[Math.floor(time * 1000 / interval) % glyphs.length]);
}

function store(value, onActivity = noop) {
  const listeners = new Set();
  return {
    get: () => value,
    subscribe(fn) {
      listeners.add(fn);
      if (listeners.size === 1) onActivity(true);
      return () => {
        if (listeners.delete(fn) && listeners.size === 0) onActivity(false);
      };
    },
    publish(next) {
      value = Object.freeze(next);
      for (const fn of [...listeners]) fn();
    },
  };
}

function attach(ui, { stop = noop, redraw = noop, onClock = noop }) {
  let dirty = true, closed = false, painting = false, failure;
  let publishingClock = false;
  const listeners = new Set();
  const focus = new Focus();
  const size = store(Object.freeze({ width: ui.width, height: ui.height }));
  const clock = store(initial, onClock);
  const session = {
    controls: Object.freeze({ stop, redraw }), listeners, size, clock, measure: s => ui.measure(s),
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
      if (!publishingClock) focus.invalidate();
      requestPaint();
    },
  };
  function check() {
    if (failure) throw failure;
    if (closed) throw new Error("Root is unmounted");
  }
  const host = createHost(root, reason => {
    failure = reason instanceof Error ? reason : new Error(String(reason));
    root.dirty();
  });

  const sameSize = () => ui.width === size.get().width && ui.height === size.get().height;
  function refresh(frame) {
    const { width, height } = ui;
    const resized = !sameSize();
    if (resized) dirty = true;
    if (frame || resized) {
      host.sync(() => {
        if (resized) size.publish({ width, height });
        if (frame) clock.publish(clockFrame(frame));
        else if (clock.get().cellPixels) clock.publish(clockFrame({ ...clock.get(), cellPixels: undefined }));
      });
    }
  }
  function paint() {
    check();
    // Custom views may read mutable controllers and reserve image placements
    // between overlay.begin() and overlay.prepare(), even on a clean commit.
    if (!dirty && !focus.hasViews) return;
    ui.draw(hostTree(root), { focus });
    dirty = false;
  }
  function dispatch(event) {
    check();
    const pressed = focus.pressedId;
    // Input may arrive during an asynchronous overlay write. Never paint here.
    if (publishingClock || !sameSize()) focus.invalidate();
    host.sync(() => {
      const handled = focus.dispatch(event);
      // An unrelated shortcut can disarm a held button and still belong to the app.
      if (handled || pressed !== focus.pressedId) requestPaint();
      if (handled) return;
      for (const listener of [...listeners]) {
        if (!listeners.has(listener)) continue;
        const result = listener(event);
        if (typeof result?.then === "function") {
          Promise.resolve(result).catch(() => {});
          throw new TypeError("useInput and useKey callbacks must be synchronous");
        }
      }
    });
    check();
  }
  return {
    render(element, frame) {
      check();
      painting = true;
      try {
        refresh(frame);
        host.update(h(Session.Provider, { value: session }, element));
        paint();
      } finally {
        painting = false;
      }
    },
    draw(frame, hover) {
      check();
      painting = true;
      try {
        if (hover && sameSize()) dispatch(hover);
        publishingClock = !!frame && frame.focused !== false && sameSize();
        refresh(frame);
        publishingClock = false;
        paint();
      } catch (error) {
        focus.invalidate();
        throw error;
      } finally {
        publishingClock = false;
        painting = false;
      }
    },
    dispatch,
    unmount() {
      if (closed) return;
      closed = true;
      listeners.clear();
      // Cancel previews before component cleanup releases their controllers.
      try { focus.reset(); }
      finally { host.unmount(); }
    },
  };
}

/** A caller-owned surface for tests, embedded views, and custom transports. */
export function createRoot(ui, controls = {}) {
  return attach(ui, { stop: controls.stop, redraw: controls.redraw });
}

/** Node owns the terminal. With no explicit fps the clock runs only while observed. */
export async function render(element, options = {}) {
  const { fps, animating, ...settings } = options;
  if (animating !== undefined && typeof animating !== "function")
    throw new TypeError("Expected an animating() function");
  let root, hover, observed = false;
  try {
    await runApp({
      ...settings, fps: fps ?? 24,
      animating: () => (fps !== undefined || observed) && (animating?.() ?? true),
      draw(ui, frame) {
        if (!root) {
          root = attach(ui, {
            stop: frame.stop,
            redraw: frame.redraw,
            onClock(active) { observed = active; },
          });
          root.render(element, frame);
        } else root.draw(frame, hover);
        hover = undefined;
      },
      onEvent(event) {
        // A hover-driven commit can invalidate the hit map before the next
        // key or click. Keep only trailing unpressed motion for the next draw.
        hover = options.hover && event.type === "mouse" && event.kind === "move" &&
          event.button === "none" ? event : undefined;
        if (!hover) root?.dispatch(event);
      },
    });
  } finally {
    root?.unmount();
  }
}
export const App = Object.freeze({ render });

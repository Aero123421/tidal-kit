import { PixelSurface } from "../../bindings/js/pixels.js";
import { createDial, day, wrap } from "./dial.mjs";
import { clock, draw, layout } from "./view.mjs";

export function parseClock(value) {
  if (typeof value !== "string" || !/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(value)) return null;
  return Number(value.slice(0, 2)) * 60 + Number(value.slice(3));
}

// Signed shortest distance on a clock, including across the midnight seam.
const distance = (a, b) => wrap(a - b + day / 2) - day / 2;
const inside = (r, x, y) => x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height;

export async function quietHours({ start = "22:30", end = "07:15" } = {}) {
  const initial = [parseClock(start), parseClock(end)];
  if (initial.includes(null)) throw Error("Use a time from 00:00 to 23:59.");
  if (initial[0] === initial[1]) throw Error("Start and end must differ.");
  const surface = await PixelSurface.create(1, 1);
  const face = createDial(surface);
  const state = { times: initial.slice(), focus: 0, typed: "", pasteError: false };
  let boxes, gesture, held, accepted, footer, currentLayout;
  let focused = true;

  function cancel() {
    if (held?.before) state.times = held.before;
    held = undefined;
    gesture?.cancel();
  }

  function paint(ui) {
    gesture ??= ui.gesture({ repeatMs: 0 });
    const next = layout(ui);
    if (gesture.sync(ui) === "cancelled" || (held?.before &&
        (boxes.dial.width !== next?.dial?.width || boxes.dial.height !== next?.dial?.height))) cancel();
    boxes = next;
    const { width, height } = ui;
    currentLayout = () => width === ui.width && height === ui.height;
    footer = ui.height - 1;
    draw(ui, state, boxes, face);
  }

  function key(action, stop, fine = false) {
    if (action === "escape") {
      if (state.typed || state.pasteError) {
        state.typed = "";
        state.pasteError = false;
      }
      else stop();
      return;
    }
    if (action === "q") return stop();
    if (!boxes || held) return;
    if (action === "r") {
      state.pasteError = false;
      state.times = initial.slice();
      state.typed = "";
      state.focus = 0;
    } else if (/^\d$/.test(action)) {
      state.pasteError = false;
      if (state.typed.length === 4) state.typed = "";
      state.typed += action;
      if (state.typed.length === 4) {
        const value = parseClock(state.typed.slice(0, 2) + ":" + state.typed.slice(2));
        if (value !== null) {
          state.times[state.focus] = value;
          state.typed = "";
        }
      }
    } else if (action === "backspace") state.typed = state.typed.slice(0, -1);
    else if (!state.typed && !state.pasteError) {
      if (action === "tab") state.focus = 1 - state.focus;
      else if (action === " ") state.times.reverse();
      else if (action === "enter") {
        const [a, b] = state.times;
        if (a === b) return;
        accepted = { start: clock(a), end: clock(b), durationMinutes: wrap(b - a), overnight: b < a };
        stop();
      } else {
        const step = fine ? 1 : 5;
        const delta = { left: -step, right: step, up: 60, down: -60 }[action];
        if (delta) state.times[state.focus] = wrap(state.times[state.focus] + delta);
      }
    }
  }

  function drag(event) {
    const p = boxes.dial.pointer(event, true);
    if (p === null) return;
    const step = event.shift ? 1 : 5;
    const offset = distance(p, held.anchor);
    state.times[state.focus] = wrap(held.value + step * Math.round(offset / step));
  }

  function press(event) {
    const { x, y } = event;
    if (y === footer) return { hint: boxes.hint(x) };
    if (state.typed || state.pasteError) return {};
    const field = boxes.fields.findIndex(r => inside(r, x, y));
    if (field >= 0) {
      state.focus = field;
      return {};
    }
    const p = boxes.dial?.pointer(event, false);
    if (p == null) return {};
    const before = state.times.slice();
    const d = before.map(t => Math.abs(distance(p, t)));
    // Overlapping thumbs belong to the selected field. Keep a grab offset so
    // pressing the edge of a thumb never rounds a precisely typed value.
    const { grab } = boxes.dial;
    if (Math.max(...d) > grab) state.focus = d[0] <= d[1] ? 0 : 1;
    const step = event.shift ? 1 : 5;
    if (d[state.focus] > grab) state.times[state.focus] = wrap(step * Math.round(p / step));
    return { before, anchor: p, value: state.times[state.focus] };
  }

  function onEvent(event, { stop }) {
    if (event.type === "focus") {
      focused = event.focused;
      if (!focused) cancel();
      return;
    }
    if (!focused || !currentLayout?.()) return;
    if (held && (event.type === "key" || event.type === "paste")) {
      cancel();
      // A pending click must never consume a paste or confirm on a late release.
      if (event.code === "enter" || event.code === "escape") return;
    }
    if (event.type === "key") {
      if (!event.ctrl && !event.alt) key(event.code === "char" ? event.text : event.code, stop, event.shift);
    } else if (event.type === "paste" && boxes) {
      // Validate the entire clipboard before touching either endpoint.
      const values = event.text.trim().split(/\s*[-–]\s*/).map(s =>
        parseClock(s.replace(/^(\d\d)(\d\d)$/, "$1:$2")));
      state.typed = "";
      state.pasteError = event.truncated || values.length > 2 || values.includes(null);
      if (!state.pasteError) {
        if (values.length === 1) state.times[state.focus] = values[0];
        else state.times = values;
      }
    } else if (event.type === "mouse" && boxes) {
      const effect = gesture.handle(event, Math.floor(performance.now()));
      if (effect === "cancelled") cancel();
      else if (effect === "pressed") held = press(event);
      else if (effect === "dragged" && held?.before) drag(event);
      else if (effect === "clicked" || effect === "released") {
        if (held?.before && effect === "released") drag(event);
        const hint = held?.hint;
        held = undefined;
        if (effect === "clicked" && hint && event.y === footer && boxes.hint(event.x) === hint) key(hint, stop);
      }
    }
  }
  return { draw: paint, onEvent, mouse: true, focus: true, interruptPaste: true,
    maxRedrawFps: 30, get accepted() { return accepted; }, destroy: () => face.destroy() };
}

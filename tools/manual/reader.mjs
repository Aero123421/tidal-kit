import { Viewport } from "../../bindings/js/index.js";
import { article } from "./article.mjs";
import { geometry, paint } from "./view.mjs";

const cycle = (n, size) => (n + size) % size;

// Highlight the most specific term found in the body. A path or language
// qualifier may have contributed to the result without occurring in the text.
function matches(doc, query) {
  for (const word of query.trim().split(/\s+/).sort((a, b) => b.length - a.length)) {
    for (const spelling of new Set([word, word.normalize("NFKC")])) {
      // Compatibility characters can expand beyond the original input limit.
      const size = Buffer.byteLength(spelling);
      if (size < 3 || size > 512) continue;
      const hits = doc.find(spelling);
      if (hits.length) return hits;
    }
  }
  return [];
}

export function reader(manual, initial = "") {
  const list = new Viewport(), back = [];
  const state = { back, list, results: manual.search(initial), editing: false, first: 0, match: -1, link: -1 };
  let boxes, sameSize, current, saved, anchor, picked, focused = true, tracking = true;
  let term = initial, active = state.results[0];

  function position() {
    return { term, entry: active, start: anchor, match: state.match, tracking, link: state.link };
  }

  function select(entry, start, match = -1, track = true) {
    active = entry;
    anchor = start;
    tracking = track;
    current = false;
    state.page?.doc.destroy();
    state.page = null;
    state.match = match;
    state.link = -1;
    state.first = 0;
    list.fit(state.results.length, boxes?.rows ?? 0);
    if (entry) list.select(state.results.indexOf(entry));
  }

  function restore(place) {
    state.editing = false;
    state.field.value = term = place.term;
    state.results = manual.search(term);
    select(place.entry, place.start, place.match, place.tracking);
    state.link = place.link ?? -1;
  }

  function follow(target) {
    if (!target) return;
    if (back.length === 32) back.shift();
    back.push({ ...position(), link: -1 });
    restore({ term: "", entry: target });
  }

  function reveal(range) {
    const row = state.page.doc.locate(range.start).row;
    const height = boxes.body.height;
    if (row < state.first || row >= state.first + height)
      state.first = Math.max(0, Math.min(row - Math.min(3, height - 1), state.page.doc.rows - height));
  }

  function draw(ui) {
    state.field ??= ui.textArea({ maxBytes: 512, value: initial, wrap: null });
    const { width, height } = ui;
    boxes = geometry(ui, state.editing);
    list.fit(state.results.length, boxes?.rows ?? 0);
    const body = boxes?.body;
    if (body && active) {
      if (!state.page) {
        state.page = article(ui, manual, active, body.width);
        // A section can quote its own location deep in an example.
        state.page.hits = manual.locate(term) ? [] : matches(state.page.doc, term);
        if (state.match < 0 && state.page.hits.length) state.match = 0;
      }
      const { doc, hits } = state.page;
      if (doc.width !== body.width) {
        anchor ??= doc.row(state.first)?.start;
        doc.reflow(body.width);
      }
      if (anchor !== undefined) state.first = doc.locate(anchor)?.row ?? 0;
      state.first = Math.min(state.first, Math.max(0, doc.rows - body.height));
      if (state.link >= 0) reveal(state.page.links[state.link]);
      else if (tracking && hits[state.match]) reveal(hits[state.match]);
      // Never round the same anchor to a new row start on every resize.
      anchor ??= doc.row(state.first)?.start;
    }
    state.entry = active;
    paint(ui, boxes, state);
    sameSize = () => width === ui.width && height === ui.height;
    current = true;
  }

  function scroll(delta) {
    if (!state.page || !boxes.body) return;
    const first = Math.max(0, Math.min(state.page.doc.rows - boxes.body.height, state.first + delta));
    if (first === state.first) return;
    state.first = first;
    state.link = -1;
    tracking = false;
    anchor = state.page.doc.row(state.first)?.start;
    current = false;
  }

  function jump(key, step) {
    if (!state.page || !boxes.body) return;
    const items = key === "link" ? state.page.links : state.page.hits;
    if (!items.length) return;
    tracking = key === "match";
    if (tracking) state.link = -1;
    if (key === "link" && state.link < 0) {
      const at = state.page.doc.row(state.first).start;
      const next = items.findIndex(item => item.start >= at);
      state.link = cycle((next < 0 ? 0 : next) - Number(step < 0), items.length);
    } else state[key] = cycle(state[key] + step, items.length);
    reveal(items[state[key]]);
    anchor = state.page.doc.row(state.first).start;
    current = false;
  }

  function edit() {
    if (state.editing) return;
    saved = position();
    state.editing = true;
    state.field.selectBytes(0, Buffer.byteLength(term));
    current = false;
  }

  function search(event) {
    state.field.handle(event);
    if (!state.field.canSubmit || state.field.value === term) return;
    term = state.field.value;
    state.results = manual.search(term);
    select(state.results[0]);
  }

  function navigate(event) {
    if (!list.handle(event)) return;
    const item = state.results[list.selected];
    if (item !== active) select(item);
  }

  function pointer(event) {
    if (state.editing && (event.kind !== "press" || event.cancelled || event.y === 0)) {
      if (current && sameSize()) state.field.handle(event);
      else state.field.cancelPointer();
      return;
    }
    if (event.kind !== "press" || event.cancelled || !sameSize()) return;
    const { x, y, button } = event;
    if (x < 0 || x >= boxes.w || y < 0 || y >= boxes.h) return;
    if (y === 0 && button === "left" && current) return edit();
    if (y === 0 || y === boxes.h - 1) return;
    const index = boxes.sidebar && x < boxes.sidebar.width;
    // Wheel ticks may share one frame. A click must hit a painted target.
    if (button === "wheel_up" || button === "wheel_down") {
      if (index) return navigate(event);
      return scroll(button === "wheel_up" ? -3 : 3);
    }
    if (button !== "left" || !current || !state.field.canSubmit) return;
    if (index) {
      const row = Math.floor((y - 1) / boxes.stride);
      const item = state.results[list.first + row];
      if (!item || row >= list.rows) return;
      state.field.cancelPointer();
      state.editing = false;
      select(item);
    } else if (state.page && !state.editing) {
      const b = boxes.body;
      if (y < b.y || x < b.x || x >= b.x + b.width) return;
      const tag = state.page.doc.hit(x - b.x, state.first + y - b.y)?.tag;
      if (tag) follow(state.page.links[tag - 1].target);
    }
  }

  function onEvent(e, { stop }) {
    if (e.type === "focus") {
      focused = e.focused;
      if (!focused) state.field?.cancelPointer();
      return;
    }
    if (!focused) return;
    if (!boxes) {
      if (e.type === "key" && (e.code === "escape" || e.text === "q")) stop();
      return;
    }
    if (e.type === "mouse") return pointer(e);
    if (e.type === "paste") {
      edit();
      const text = e.text.trim();
      return search({ ...e, text: manual.locate(text) ? text : text.replace(/\s+/g, " ") });
    }
    if (e.type !== "key") return;
    if (e.code === "escape") {
      if (state.editing) return restore(saved);
      if (state.link >= 0) { state.link = -1; return; }
      if (back.length) return restore(back.pop());
      if (term) return restore({ term: "", entry: manual.entries[0] });
      return stop();
    }
    if (e.code === "up" || e.code === "down" || (state.editing && e.code.startsWith("page_"))) {
      return navigate(e);
    }
    if (state.editing) {
      if (e.code === "enter") {
        if (active && state.field.canSubmit) {
          state.field.cancelPointer();
          state.editing = false;
          current = false;
        }
      } else if (e.code !== "tab") search(e);
      return;
    }
    if (e.ctrl || e.alt) return;
    switch (e.code) {
      case "tab": return jump("link", e.shift ? -1 : 1);
      case "enter": return follow(state.page?.links[state.link]?.target);
      case "page_up": return scroll(1 - (boxes.body?.height ?? 1));
      case "page_down": return scroll((boxes.body?.height ?? 1) - 1);
      case "home": return scroll(-Infinity);
      case "end": return scroll(Infinity);
      case "backspace": case "left": if (back.length) restore(back.pop()); return;
    }
    if (e.text === "q") return stop();
    if (e.text === "/") return edit();
    if (e.text === "n" || e.text === "N") return jump("match", e.text === "n" ? 1 : -1);
    if (e.text === "j" || e.text === "k") return scroll(e.text === "j" ? 1 : -1);
    if (e.text === "p" && active && current && sameSize() && boxes.body) {
      picked = active;
      stop();
    }
  }
  return { draw, onEvent, mouse: true, focus: true, interruptPaste: true, get picked() { return picked; } };
}

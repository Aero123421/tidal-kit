// Single-line text, selection and bounded history. No filesystem, terminal
// ownership or clipboard side effects. Offsets are always UTF-16 boundaries.
import { Attr, Region, defaultTheme } from "./index.js";
import { inputSequence, pasteStarts } from "./input.js";

const utf8 = new TextEncoder();
const MAX_LINE = 65536;
const MAX_COPY = 16384;
const ascii = /^[\x20-\x7e]*$/;
const invalid = /[\ud800-\udfff]/u;
const controls = /[\x00-\x1f\x7f-\x9f\u2028\u2029]/;
let graphemes, words;

function limit(n, name, max, min = 0) {
  if (!Number.isSafeInteger(n) || n < min || n > max) throw new RangeError(name);
  return n;
}

function bytes(s) {
  return ascii.test(s) ? s.length : utf8.encode(s).length;
}

function errorFor(s, cap) {
  if (typeof s !== "string") throw new TypeError("Expected text");
  if (s.length > cap) return "too_long";
  if (controls.test(s)) return "control";
  if (invalid.test(s)) return "unicode";
  return bytes(s) > cap ? "too_long" : null;
}

function checked(s, cap) {
  const err = errorFor(s, cap);
  if (err) throw new RangeError("Invalid single line (" + err + ")");
  return s;
}

function segments(s) {
  if (ascii.test(s)) return null;
  graphemes ??= new Intl.Segmenter(undefined, { granularity: "grapheme" });
  return graphemes.segment(s);
}

function next(s, parts, i) {
  if (i >= s.length) return s.length;
  if (!parts) return i + 1;
  const part = parts.containing(i);
  return part.index + part.segment.length;
}

function prev(parts, i) {
  return !i ? 0 : parts ? parts.containing(i - 1).index : i - 1;
}

function snap(s, parts, i) {
  // Edits may fuse two adjacent clusters (e.g. inserting a ZWJ).
  return i > 0 && i < s.length && parts ? next(s, parts, i - 1) : i;
}

function word(s, i, right) {
  words ??= new Intl.Segmenter(undefined, { granularity: "word" });
  const parts = words.segment(s);
  while (right ? i < s.length : i > 0) {
    const p = parts.containing(right ? i : i - 1);
    i = right ? p.index + p.segment.length : p.index;
    if (p.isWordLike) break;
  }
  return i;
}

function layout(ui, s, parts, cursor, left, width, focus) {
  const span = (from, to) => !parts || (to === from + 1 && s.charCodeAt(from) < 128)
    ? 1 : Math.max(1, ui.measure(s.slice(from, to)));
  // Walk at most one viewport back from the caret. Keep the previous origin
  // while it still fits. A blank caret takes one column at the end of a line.
  const current = cursor < s.length ? span(cursor, next(s, parts, cursor)) : 0;
  let room = width - (current > width ? width : current || Number(focus));
  if (cursor < left) left = 0;
  let start = cursor;
  while (start > left && room > 0) {
    const at = prev(parts, start);
    room -= span(at, start);
    if (room < 0) break;
    start = at;
  }
  const cells = [];
  let col = 0, at = start;
  while (at < s.length && col < width) {
    const end = next(s, parts, at), count = span(at, end);
    if (col + count > width) break;
    cells.push({ at, end, col, count });
    col += count;
    at = end;
  }
  if (focus && at === cursor && col < width) cells.push({ at, end: at, col, count: 1 });
  return { start, end: at, clipped: at < s.length && col < width, cells };
}

export class LineEditor {
  #max;
  #depth;
  #past = [];
  #future = [];
  #s = "";
  #cursor = 0;
  #cursorToken = Symbol();
  #anchor = 0;
  #parts;
  #layout;
  #left = 0;
  #bounds;
  #drag;
  #error = null;
  #rejected = false;
  #inputKey;
  #revision = 0n;
  #pasteBarrier = 0;

  constructor({ value = "", maxBytes = 8192, historyLimit = 64 } = {}) {
    this.#max = limit(maxBytes, "maxBytes", MAX_LINE, 1);
    this.#depth = Math.min(limit(historyLimit, "historyLimit", 256), Math.floor(1048576 / this.#max));
    this.value = value;
  }
  get value() { return this.#s; }
  get inputKey() { return this.#inputKey; }
  get revision() { return this.#revision; }
  set value(s) {
    checked(s, this.#max);
    this.#restore({ s, anchor: s.length, cursor: s.length });
    this.#inputKey = Symbol();
    this.clearHistory();
  }
  get cursor() { return this.#cursor; }
  get anchor() { return this.#anchor; }
  get lastError() { return this.#error; }
  get canSubmit() { return !this.#rejected; }
  get selectedText() {
    return this.#s.slice(Math.min(this.#anchor, this.#cursor), Math.max(this.#anchor, this.#cursor));
  }

  select(anchor, cursor = anchor) {
    for (const i of [anchor, cursor]) {
      limit(i, "selection", this.#s.length);
      if (snap(this.#s, this.#parts, i) !== i) throw new RangeError("Expected grapheme boundary");
    }
    this.cancelPointer();
    this.#anchor = anchor;
    this.#cursor = cursor;
    this.#pasteBarrier = inputSequence();
    this.#error = null;
  }
  selectAll() { this.select(0, this.#s.length); }
  clearHistory() { this.#past.length = this.#future.length = 0; }
  #save(stack) {
    if (!this.#depth) return;
    if (stack.length >= this.#depth) stack.shift();
    stack.push({ s: this.#s, cursor: this.#cursor, anchor: this.#anchor });
  }
  #restore({ s, cursor, anchor }) {
    this.#revision++;
    this.#pasteBarrier = inputSequence();
    this.#s = s;
    this.#parts = segments(s);
    this.#cursor = snap(s, this.#parts, cursor);
    this.#anchor = cursor === anchor ? this.#cursor : anchor;
    this.#layout = this.#bounds = undefined;
    this.#left = 0;
    this.cancelPointer();
    this.#error = null;
    this.#rejected = false;
  }
  undo() {
    if (!this.#past.length) return false;
    this.#save(this.#future);
    this.#restore(this.#past.pop());
    return true;
  }
  redo() {
    if (!this.#future.length) return false;
    this.#save(this.#past);
    this.#restore(this.#future.pop());
    return true;
  }

  #reject(reason) {
    this.#error = reason;
    this.#rejected = true;
    return false;
  }
  #replace(from, to, text) {
    const error = errorFor(text, this.#max);
    if (error) return this.#reject(error);
    const s = this.#s.slice(0, from) + text + this.#s.slice(to);
    if (s.length > this.#max || bytes(s) > this.#max) return this.#reject("too_long");
    const caret = from + text.length;
    // Replacing a selection with itself commits an edit and ends redo.
    // Backspace at the beginning and Delete at the end do neither.
    if (from === to && !text.length) {
      this.select(caret);
      return true;
    }
    this.#save(this.#past);
    this.#future.length = 0;
    this.#restore({ s, cursor: caret, anchor: caret });
    return true;
  }
  insert(text) {
    return this.#replace(Math.min(this.#cursor, this.#anchor), Math.max(this.#cursor, this.#anchor), text);
  }
  #step(right, byWord) {
    if (!byWord) return right ? next(this.#s, this.#parts, this.#cursor) : prev(this.#parts, this.#cursor);
    const i = word(this.#s, this.#cursor, right);
    // A word boundary can be inside a grapheme. Always snap outward so
    // Ctrl+Left and Ctrl+Backspace cannot get stuck on the same cluster.
    if (!right && this.#parts && i < this.#s.length) return this.#parts.containing(i).index;
    return snap(this.#s, this.#parts, i);
  }
  #erase(right, byWord) {
    if (this.#cursor !== this.#anchor) return this.insert("");
    const target = this.#step(right, byWord);
    this.#replace(Math.min(this.#cursor, target), Math.max(this.#cursor, target), "");
  }
  cancelPointer() { this.#drag = undefined; }
  #mouse(e) {
    const box = this.#bounds;
    const release = e.kind === "release";
    if (!box || (e.button !== "left" && !(release && e.button === "none"))) return false;
    const col = e.x - box.x;
    if (e.kind === "press") {
      this.cancelPointer();
      if (e.y !== box.y || col < 0 || col >= box.width) return false;
    } else {
      const drag = this.#drag;
      if (!drag || (!release && e.kind !== "move")) return false;
      if (release || e.cancelled) this.cancelPointer();
      // A redraw may scroll the caret into view, changing the glyph
      // under a stationary pointer. Only remap an actual movement.
      const inside = col >= 0 && col < box.width && e.y === box.y;
      if (e.cancelled || (drag.x === e.x && drag.y === e.y && (inside || release))) return true;
    }
    const row = this.#layout;
    let i = row.end;
    if (e.y < box.y) i = 0;
    else if (e.y > box.y) i = this.#s.length;
    else if (col < 0) i = prev(this.#parts, row.start);
    else if (col >= box.width) {
      // An exact fit already ends at the right edge. Only step past
      // row.end when the next glyph is clipped by that edge.
      if (row.clipped && this.#s) i = next(this.#s, this.#parts, row.end);
    } else {
      for (const cell of row.cells) {
        if (col >= cell.col + cell.count) continue;
        i = 2 * (col - cell.col) < cell.count ? cell.at : cell.end;
        break;
      }
    }
    if (!this.#s) i = 0;
    this.select(e.kind === "press" && !e.shift ? i : this.#anchor, i);
    if (!release) this.#drag = { x: e.x, y: e.y };
    return true;
  }

  handle(event) {
    if (event.type === "mouse") return this.#mouse(event);
    // A terminal paste may span a document, selection or history change.
    if (event.type === "paste" && (pasteStarts.get(event) ?? Infinity) < this.#pasteBarrier) return true;
    this.cancelPointer();
    if (event.type === "focus") return false;
    this.#error = null;
    if (event.type === "paste") {
      if (event.truncated) this.#reject("truncated");
      else if (event.text.length > 2 * this.#max) this.#reject("too_long");
      else if (event.text) this.insert(event.text.replace(/\r\n|[\r\n\t\u2028\u2029]/g, " "));
      return true;
    }
    if (event.type !== "key") return false;
    const { ctrl, alt, shift, code, text } = event;
    if (code === "char" && !ctrl && !alt) {
      if (text) this.insert(text);
      return true;
    }
    let at;
    if (code === "home") at = 0;
    else if (code === "end") at = this.#s.length;
    else if (code === "left" || code === "right") {
      const right = code === "right";
      if (!shift && this.#anchor !== this.#cursor)
        at = (right ? Math.max : Math.min)(this.#anchor, this.#cursor);
      else at = this.#step(right, ctrl || alt);
    } else if (code === "backspace" || code === "delete") {
      this.#erase(code === "delete", ctrl || alt);
      return true;
    } else if (code === "char" && ctrl && !alt) {
      switch (text.toLowerCase()) {
        case "a": this.selectAll(); return true;
        case "w": this.#erase(false, true); return true;
        case "z": shift ? this.redo() : this.undo(); return true;
        case "y": this.redo(); return true;
        default: return false;
      }
    } else return false;
    this.select(shift ? this.#anchor : at, at);
    return true;
  }

  draw(ui, { x = 0, y = 0, width = Math.max(0, ui.width - x), focused = true,
    theme = defaultTheme, style, fg = style?.fg ?? theme.fg ?? defaultTheme.fg,
    bg = style?.bg ?? theme.bg ?? defaultTheme.bg, selectionFg, selectionBg,
    cursorFg, cursorBg, placeholder = "", placeholderFg } = {}) {
    limit(x, "x", 8192);
    limit(y, "y", 8192);
    limit(width, "width", 8192);
    width = Math.min(width, ui.width - x);
    if (width <= 0 || y >= ui.height) {
      ui._editorCursor?.(this.#cursorToken);
      this.#bounds = undefined;
      this.cancelPointer();
      return;
    }
    const empty = !this.#s;
    const s = empty ? checked(placeholder, MAX_LINE) : this.#s;
    let row = this.#layout;
    // Painting is local to the region; input always comes from the screen.
    const left = x + (ui instanceof Region ? ui.x : 0);
    const top = y + (ui instanceof Region ? ui.y : 0);
    const box = this.#bounds;
    if (box && (box.x !== left || box.y !== top || box.width !== width || (row.focus && !focused)))
      this.cancelPointer();
    if (!row || row.owner.deref() !== ui || row.width !== width || row.focus !== focused ||
        row.s !== s || row.cursor !== this.#cursor) {
      // On blur the caret gives its cell back to the text. Refit from
      // the beginning so an exact-width value never loses its first glyph.
      const left = row?.width === width && row.focus === focused ? this.#left : 0;
      row = layout(ui, s, empty ? segments(s) : this.#parts, this.#cursor, left, width, focused);
      Object.assign(row, { owner: new WeakRef(ui), width, focus: focused, s, cursor: this.#cursor });
      this.#layout = row;
      this.#left = row.start;
    }
    this.#bounds = { x: left, y: top, width };
    ui.fill(x, y, width, 1, " ", { fg, bg });
    const lo = Math.min(this.#cursor, this.#anchor), hi = Math.max(this.#cursor, this.#anchor);
    const themed = theme !== defaultTheme;
    const accent = themed ? theme.accent ?? fg : fg;
    const hint = placeholderFg ?? (themed ? theme.muted ?? fg : 0x858894);
    const normal = { fg: empty ? hint : fg, bg };
    const selected = { fg: selectionFg ?? (themed ? accent : 0x0b0e18),
      bg: selectionBg ?? (themed ? theme.surface ?? bg : 0xa8cce6), attrs: Attr.underline };
    // A selected caret needs reverse video even with custom colors, or
    // it disappears into the underlined selection in monochrome.
    const caret = cursorFg === undefined && cursorBg === undefined
      ? { fg: accent, bg, attrs: Attr.reverse }
      : lo !== hi
        ? { fg: cursorBg ?? fg, bg: cursorFg ?? bg, attrs: Attr.reverse | Attr.underline }
        : { fg: cursorFg ?? bg, bg: cursorBg ?? fg, attrs: Attr.underline };
    // Batch adjacent graphemes with the same style. Only visible text is sent.
    const { cells } = row;
    let caretX;
    for (let i = 0; i < cells.length;) {
      const from = i, cell = cells[i];
      const underCaret = focused && cell.at === this.#cursor;
      if (underCaret) caretX = x + cell.col;
      const active = cell.at >= lo && cell.at < hi;
      let last = cell;
      i++;
      if (!underCaret) {
        while (i < cells.length) {
          const c = cells[i];
          if (focused && c.at === this.#cursor || active !== (c.at >= lo && c.at < hi)) break;
          last = c;
          i++;
        }
      }
      const style = underCaret ? (active ? { ...caret, attrs: caret.attrs | Attr.underline } : caret) : active ? selected : normal;
      const value = s.slice(cell.at, last.end) || " ";
      const maxWidth = last.col + last.count - cell.col;
      // A bounded Zig glyph and Intl.Segmenter may disagree at unusual
      // joiners. Preserve the measured positions used for pointer selection.
      if (last !== cell && !ascii.test(value) && ui.measure(value) !== maxWidth) {
        for (let j = from; j < i; j++) {
          const c = cells[j];
          ui.text(x + c.col, y, s.slice(c.at, c.end), { ...style, maxWidth: c.count });
        }
      } else ui.text(x + cell.col, y, value, { ...style, maxWidth });
    }
    ui._editorCursor?.(this.#cursorToken, caretX, y);
  }
}

function payload(text) {
  if (typeof text !== "string") throw new TypeError("Expected clipboard text");
  if (!text.length) throw new RangeError("Empty clipboard text");
  if (text.length > MAX_COPY || bytes(text) > MAX_COPY) throw new RangeError("Clipboard exceeds 16 KiB");
  if (invalid.test(text) || /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]/.test(text))
    throw new RangeError("Invalid clipboard text");
  return text;
}

// The host always supplies the destination. This module never writes to a TTY.
export async function copyText(text, write) {
  if (typeof write !== "function") throw new TypeError("Expected a clipboard writer");
  await write(payload(text));
}

export function osc52(text) {
  const data = utf8.encode(payload(text));
  const encoded = btoa(String.fromCharCode(...data));
  return utf8.encode("\x1b]52;c;" + encoded + "\x1b\\");
}

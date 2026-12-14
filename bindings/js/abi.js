// Internal ABI records shared by the cell and optional pixel modules.
// All words are little-endian, including when the host is not.
export const MAX = 1 << 20;
export const FG = 0xf2f1fc;
export const BG = 0x0b0e18;
export const ACCENT = 0x69e1e5;
export const encoder = new TextEncoder();
export function uint(n, name, max = 0x7fffffff) {
  if (!Number.isInteger(n) || n < 0 || n > max)
    throw new RangeError(`${name} must be an integer in 0..${max}`);
  return n;
}

export const rgb = n => uint(n, "color", 0xffffff);
export const flags = n => uint(n, "attrs", 63);

export function popupEnum(value, choices) {
  const i = choices.indexOf(value);
  if (i < 0) throw new RangeError("Expected " + choices.join(", "));
  return i;
}

export function writeWords(data, offset, words) {
  for (let i = 0; i < words.length; i++) data.setUint32(offset + i * 4, words[i], true);
}

export function readRect(data, offset = 0) {
  return { x: data.getUint32(offset, true), y: data.getUint32(offset + 4, true),
    width: data.getUint32(offset + 8, true), height: data.getUint32(offset + 12, true) };
}

export const defaultTheme = Object.freeze({
  fg: FG, bg: BG, accent: ACCENT, muted: 0x929fb9, surface: 0x1a2339,
  edge: 0x37415a, attrs: 0,
});

export function palette(parent, overrides) {
  if (!overrides) return parent;
  if (overrides === defaultTheme) return defaultTheme;
  const result = { ...parent };
  for (const name of ["fg", "bg", "accent", "muted", "surface", "edge"]) {
    const color = overrides[name];
    if (color !== undefined) result[name] = rgb(color);
  }
  const attrs = overrides.attrs;
  if (attrs !== undefined) result.attrs = flags(attrs);
  return result;
}

const hintOptionsBytes = 120, hintLayoutBytes = 32, hintPlacementBytes = 88;
const hintVariants = ["minimal", "keycaps", "segmented", "floating", "toolbar"];

// Match widgets.Theme when only some colors are supplied. The older JS
// view API keeps its existing defaultTheme.
const designDefaults = { ...defaultTheme, muted: 0x959fbc, edge: 0x303a55, surface: 0x24223d };

export function designTheme(theme) {
  if (theme === undefined) return;
  if (!theme || typeof theme !== "object" || Array.isArray(theme)) throw new TypeError("Expected a theme");
  const { bg, fg, muted, edge, accent, surface } = palette(designDefaults, theme);
  return [bg, fg, muted, edge, accent, surface];
}

export function hintRows(items, count, separator) {
  let units = separator?.length ?? 0;
  if (units > MAX) throw new RangeError("Hint text exceeds 1 MiB");
  const rows = Array.from({ length: count }, (_, i) => {
    const { key, label = "", compact, priority = 0 } = items[i];
    if (typeof key !== "string" || typeof label !== "string" ||
        (compact !== undefined && typeof compact !== "string"))
      throw new TypeError("Expected hint text");
    units += key.length + label.length + (compact?.length ?? 0);
    if (units > MAX) throw new RangeError("Hint text exceeds 1 MiB");
    return { key, label, compact, priority: uint(priority, "priority", 255) };
  });
  return { rows, capacity: Math.min(MAX, units * 3) };
}

export function packHints(data, pool, table, rows, separatorOffset, separator) {
  let used = 0;
  function pack(offset, value) {
    const { read, written } = encoder.encodeInto(value ?? "", pool.subarray(used));
    if (read !== (value?.length ?? 0)) throw new RangeError("UTF-8 hint text exceeds 1 MiB");
    // A missing compact label forbids shortening. Empty allows a bare key.
    data.setUint32(offset, value === undefined ? 0 : pool.byteOffset + used, true);
    data.setUint32(offset + 4, written, true);
    used += written;
  }
  rows.forEach(({ key, label, compact, priority }, i) => {
    const offset = table + i * 28;
    pack(offset, key);
    pack(offset + 8, label);
    pack(offset + 16, compact);
    data.setUint32(offset + 24, priority, true);
  });
  if (separatorOffset !== undefined) pack(separatorOffset, separator);
}

class HintBarLayout {
  constructor(data, count, shown) {
    this.shown = shown;
    this.frame = readRect(data);
    this.variant = hintVariants[data.getUint32(16, true)];
    this.gap = data.getUint32(20, true);
    this.padding = data.getUint32(24, true);
    this.background = data.getUint32(28, true);
    this.slots = [];
    for (let i = 0; i < count; i++) {
      const offset = hintLayoutBytes + i * hintPlacementBytes;
      this.slots.push({
        bounds: readRect(data, offset), cap: readRect(data, offset + 16), key: readRect(data, offset + 32),
        label: readRect(data, offset + 48), separator: readRect(data, offset + 64),
        compact: !!data.getUint32(offset + 80, true), disabled: !!data.getUint32(offset + 84, true),
      });
    }
  }
  hit(x, y) {
    if (!Number.isInteger(x) || !Number.isInteger(y)) return null;
    const i = this.slots.findIndex(({ bounds: b, disabled }) => !disabled &&
      x >= b.x && y >= b.y && x < b.x + b.width && y < b.y + b.height);
    return i < 0 ? null : i;
  }
}

export function hintStyle(style = {}, fg, attrs, background = BG) {
  if (!style || typeof style !== "object" || Array.isArray(style)) throw new TypeError("Expected a hint style");
  const { fg: ink = fg, bg = background, attrs: mask = attrs } = style;
  return [rgb(ink), rgb(bg), flags(mask)];
}

// Share the method key only. Each Tidal class owns its own implementation.
export const hintBarBridge = Symbol("presentHintBar");

// Snapshot all caller-owned data before resolving bounds or reserving scratch.
export function prepareHintBar(items, options) {
  if (!Array.isArray(items)) throw new TypeError("Expected a hint array");
  if (!options || typeof options !== "object" || Array.isArray(options)) throw new TypeError("Expected hint bar options");
  const count = uint(items.length, "hint count", 64);
  const { variant = "minimal", align = "left", gap = 2, padding, wrap = false, separator, reserve = [],
    primary, trailing, hovered, selected, focused, pressed, disabled = [], theme, key, label, surface, divider } = options;
  if (typeof wrap !== "boolean") throw new TypeError("Expected boolean wrap");
  if (separator !== undefined && typeof separator !== "string") throw new TypeError("Expected a separator string");
  if (!Array.isArray(reserve)) throw new TypeError("Expected an array of reserved widths");
  const length = uint(reserve.length, "reserve length", count);
  const widths = Array.from({ length }, (_, i) => uint(reserve[i], "reserved width", 8192));
  const colors = designTheme(theme);
  const index = (i, name) => i == null ? 0 : uint(i, name, count - 1) + 1;
  if (!Array.isArray(disabled) && !(disabled instanceof Set))
    throw new TypeError("Expected an array or Set of disabled indices");
  const mask = [0, 0];
  for (const i of disabled) {
    uint(i, "disabled index", count - 1);
    mask[i >>> 5] |= 1 << (i & 31);
  }
  const overrides = [key, label, surface, divider];
  const styleMask = overrides.reduce((bits, style, i) => style === undefined ? bits : bits | (1 << i), 0);
  const config = [popupEnum(variant, hintVariants), popupEnum(align, ["left", "center", "right"]),
    uint(gap, "gap", 8192), padding === undefined ? 0 : uint(padding, "padding", 8192) + 1, Number(wrap),
    index(hovered, "hovered"), index(selected, "selected"), index(focused, "focused"), index(pressed, "pressed"),
    ...mask, styleMask];
  for (const style of overrides) config.push(...hintStyle(style, colors?.[1] ?? FG, 0, colors?.[0] ?? BG));
  config.push(index(primary, "primary"), index(trailing, "trailing"));
  const { rows, capacity } = hintRows(items, count, separator);
  // Rect, options (including separator), theme, items, reserved widths, layout, slots, UTF-8.
  const resultBytes = hintLayoutBytes + count * hintPlacementBytes;
  const inputBytes = 16 + hintOptionsBytes + 24 + 28 * count + 4 * widths.length;
  const bytes = inputBytes + resultBytes + capacity;
  return { bytes, count, config, colors, rows, separator, widths, inputBytes, resultBytes, capacity };
}

export function packHintBar(memory, rect, r, bar) {
  const { count, config, colors, rows, separator, widths, inputBytes, resultBytes, capacity } = bar;
  const opts = rect + 16, palettePtr = opts + hintOptionsBytes, table = palettePtr + 24;
  const out = rect + inputBytes, slots = out + hintLayoutBytes;
  const data = new DataView(memory.buffer);
  writeWords(data, rect, [r.x, r.y, r.width, r.height]);
  writeWords(data, opts, config);
  const reservePtr = table + 28 * count;
  writeWords(data, opts + 112, [widths.length ? reservePtr : 0, widths.length]);
  writeWords(data, reservePtr, widths);
  if (colors) writeWords(data, palettePtr, colors);
  const pool = new Uint8Array(memory.buffer, out + resultBytes, capacity);
  packHints(data, pool, table, rows, opts + 104, separator);
  return [table, count, opts, colors ? palettePtr : 0, slots, out];
}

export function readHintBar(memory, rect, bar, shown) {
  if (shown > bar.count) throw new Error("Tidal hint bar layout failed");
  const data = new DataView(memory.buffer, rect + bar.inputBytes, bar.resultBytes);
  return new HintBarLayout(data, bar.count, shown);
}

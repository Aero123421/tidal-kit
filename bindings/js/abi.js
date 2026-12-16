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

// Only internally owned RGB snapshots have a stable revision. Plain
// drawRGB callers may modify their arrays between any two draws.
export const imageVersions = new WeakMap();

function disabledMask(disabled, count) {
  if (!Array.isArray(disabled) && !(disabled instanceof Set))
    throw new TypeError("Expected an array or Set of disabled indices");
  const mask = [0, 0];
  for (const i of disabled) {
    uint(i, "disabled index", count - 1);
    mask[i >>> 5] |= 1 << (i & 31);
  }
  return mask;
}

// Snapshot all caller-owned data before resolving bounds or reserving scratch.
export function prepareHintBar(items, options) {
  if (!Array.isArray(items)) throw new TypeError("Expected a hint array");
  if (!options || typeof options !== "object" || Array.isArray(options)) throw new TypeError("Expected hint bar options");
  const count = uint(items.length, "hint count", 64);
  const { variant = "minimal", align = "left", gap = 2, keepGap = false, padding, wrap = false, separator, reserve = [],
    primary, trailing, hovered, selected, focused, pressed, disabled = [], theme, key, label, surface, divider } = options;
  if (typeof wrap !== "boolean") throw new TypeError("Expected boolean wrap");
  if (typeof keepGap !== "boolean") throw new TypeError("Expected boolean keepGap");
  if (separator !== undefined && typeof separator !== "string") throw new TypeError("Expected a separator string");
  if (!Array.isArray(reserve)) throw new TypeError("Expected an array of reserved widths");
  const length = uint(reserve.length, "reserve length", count);
  const widths = Array.from({ length }, (_, i) => uint(reserve[i], "reserved width", 8192));
  const colors = designTheme(theme);
  const index = (i, name) => i == null ? 0 : uint(i, name, count - 1) + 1;
  const mask = disabledMask(disabled, count);
  const overrides = [key, label, surface, divider];
  const styleMask = overrides.reduce((bits, style, i) => style === undefined ? bits : bits | (1 << i), 0);
  const config = [popupEnum(variant, hintVariants), popupEnum(align, ["left", "center", "right"]),
    uint(gap, "gap", 8192), padding === undefined ? 0 : uint(padding, "padding", 8192) + 1, Number(wrap),
    index(hovered, "hovered"), index(selected, "selected"), index(focused, "focused"), index(pressed, "pressed"),
    ...mask, styleMask | (keepGap ? 16 : 0)];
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

// Optional workspace ABI. Normalize before borrowing scratch space so a
// getter that draws, resizes, or closes a screen cannot invalidate a view.
const designParts = ["body", "title", "secondary", "accent", "rule", "row", "marker",
  "lineNumber", "match", "success", "warning", "danger", "field", "button", "tab", "header", "footer"];
const designStates = ["hovered", "selected", "focused", "pressed", "disabled"];
const densities = ["regular", "compact", "spacious"];
const automatic = 0xffffffff;
const axis = 8192;

function record(value, name) {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new TypeError("Expected " + name);
  return value;
}

function bit(value, name) {
  if (value === undefined) return 0;
  if (typeof value !== "boolean") throw new TypeError("Expected boolean " + name);
  return Number(value);
}

export function designState(options) {
  record(options, "design state");
  let result = 0;
  for (let i = 0; i < designStates.length; i++) result |= bit(options[designStates[i]], designStates[i]) << i;
  return result;
}

export function designPart(part) { return popupEnum(part, designParts); }

export function prepareSystem(options, defaultColors) {
  const { theme, density = "regular", insetCells, gapCells, styles = {} } = record(options, "design system options");
  const [bg, fg, muted, edge, accent, surface] = designTheme(theme === undefined ? defaultColors() : theme);
  const resolved = Object.freeze({ bg, fg, muted, edge, accent, surface, attrs: 0 });
  const mask = 1 | ((insetCells !== undefined) << 1) | ((gapCells !== undefined) << 2);
  const header = [popupEnum(density, densities), mask, bg, fg, muted, edge, accent, surface,
    insetCells === undefined ? 0 : uint(insetCells, "insetCells", axis),
    gapCells === undefined ? 0 : uint(gapCells, "gapCells", axis)];
  const patches = [], copy = {};
  for (const [name, patch] of Object.entries(record(styles, "styles by part"))) {
    const part = designPart(name);
    const { fg, bg, opacity = 255, add = 0, remove = 0 } = record(patch, "part patch");
    patches.push(part, fg === undefined ? automatic : rgb(fg), bg === undefined ? automatic : rgb(bg),
      uint(opacity, "opacity", 255), flags(add), flags(remove));
    const normalized = { opacity, add, remove };
    if (fg !== undefined) normalized.fg = fg;
    if (bg !== undefined) normalized.bg = bg;
    copy[name] = Object.freeze(normalized);
  }
  const values = { theme: resolved, density, styles: Object.freeze(copy) };
  if (insetCells !== undefined) values.insetCells = insetCells;
  if (gapCells !== undefined) values.gapCells = gapCells;
  return { header, patches, values };
}

export function workspaceBounds(area) {
  const { x, y, width, height } = record(area, "absolute workspace bounds");
  return { x: uint(x, "x", axis), y: uint(y, "y", axis), width: uint(width, "width", axis - x),
    height: uint(height, "height", axis - y) };
}

export function workspaceOptions(options) {
  const { breakpoint = 80, minimum = 30, maximum = 52, percent = 40, detailOnly } =
    record(options, "workspace options");
  return [uint(breakpoint, "breakpoint", axis), uint(minimum, "minimum", axis),
    uint(maximum, "maximum", axis), uint(percent, "percent", 100), bit(detailOnly, "detailOnly")];
}

export function workspaceHeading(heading) {
  const { title, context = "", meta = "", inset } = record(heading, "workspace heading");
  return { strings: [title, context, meta], words: [inset === undefined ? automatic : uint(inset, "inset", axis)] };
}

export function workspaceRow(row) {
  const { label, meta = "", strong, minimum = 12, match } = record(row, "workspace row");
  const { start, end } = match == null ? { start: 0, end: 0 } : record(match, "UTF-8 match range");
  return { strings: [label, meta], words: [designState(row), bit(strong, "strong"),
    uint(minimum, "minimum", axis), uint(start, "match.start", MAX), uint(end, "match.end", MAX)] };
}

export function workspaceStatus(facts) {
  if (!Array.isArray(facts)) throw new TypeError("Expected an array of status facts");
  const count = uint(facts.length, "status count", 64);
  const strings = [], status = [];
  for (let i = 0; i < count; i++) {
    const { text, short = "", part = "secondary", priority = 0, trailing, reserveCells = 0 } =
      record(facts[i], "status fact");
    for (const value of [text, short]) {
      if (typeof value !== "string") throw new TypeError("Expected status text");
      if (value.length > MAX || /[\ud800-\udfff]/u.test(value))
        throw new RangeError("Expected well-formed status text up to 1 MiB");
      strings.push(value);
    }
    status.push([designPart(part), uint(priority, "priority", 255),
      bit(trailing, "trailing"), uint(reserveCells, "reserveCells", axis)]);
  }
  return { strings, status };
}

function packSystem(data, system, table, header, patches) {
  writeWords(data, system, header);
  writeWords(data, system + 40, [patches.length ? table : 0, patches.length / 6]);
  writeWords(data, table, patches);
}

// One aligned frame: system, rect, arguments, output, patches, UTF-8 pool.
// Status uses one 32-byte argument and one 20-byte output per fact.
export function packWorkspace({ header, patches }, memory, reserve, area, { strings = [], words = [], status } = {}) {
  let units = 0;
  for (const value of strings) {
    if (typeof value !== "string") throw new TypeError("Expected workspace text");
    units += value.length;
    if (units > MAX) throw new RangeError("Workspace text exceeds 1 MiB");
  }
  const argsBytes = status ? status.length * 32 : 36;
  const resultBytes = status ? status.length * 20 : 40;
  const poolStart = 64 + argsBytes + resultBytes + 4 * patches.length;
  const capacity = Math.min(MAX, units * 3);
  const system = reserve(Math.ceil((poolStart + capacity) / 4));
  const box = system + 48, options = box + 16, out = options + argsBytes, table = out + resultBytes;
  const data = new DataView(memory.buffer);
  packSystem(data, system, table, header, patches);
  if (area) writeWords(data, box, [area.x, area.y, area.width, area.height]);
  let offset = options;
  if (strings.length) {
    const pool = new Uint8Array(memory.buffer, system + poolStart, capacity);
    let used = 0;
    for (let i = 0; i < strings.length; i++) {
      const value = strings[i];
      const { read, written } = encoder.encodeInto(value, pool.subarray(used));
      if (read !== value.length) throw new RangeError("Workspace text exceeds 1 MiB of UTF-8");
      writeWords(data, offset, [pool.byteOffset + used, written]);
      offset += 8;
      used += written;
      // Each status record starts with two string pairs, then four scalar fields.
      if (status && (i & 1)) {
        writeWords(data, offset, status[i >>> 1]);
        offset += 16;
      }
    }
  }
  writeWords(data, offset, words);
  return { system, data, box, options, out };
}

// Full captions share the bar's UTF-8 records, including unused compact text.
export function prepareHintGuide(items, options) {
  if (!Array.isArray(items)) throw new TypeError("Expected a hint array");
  const count = uint(items.length, "hint count", 64);
  const { first = { item: 0, line: 0 }, gap = 0, minLabel = 0, disabled = [], system } = record(options, "hint guide options");
  const { item, line } = record(first, "guide position");
  const config = [uint(item, "first.item", 0xffffffff), uint(line, "first.line", 0xffffffff),
    uint(gap, "gap", axis), uint(minLabel, "minLabel", axis), ...disabledMask(disabled, count)];
  return { ...hintRows(items, count), config, system };
}

export function packHintGuide(memory, reserve, area, { rows, capacity, config }, design) {
  // Rect, options, 6 position pairs + 5 metrics, hints, optional system and patches, UTF-8.
  const bytes = 16 + 24 + 68 + rows.length * 28 + (design ? 48 + design.patches.length * 4 : 0);
  const box = reserve(Math.ceil((bytes + capacity) / 4));
  const options = box + 16, out = options + 24, items = out + 68;
  const system = design ? items + rows.length * 28 : 0;
  const data = new DataView(memory.buffer);
  writeWords(data, box, [area.x, area.y, area.width, area.height]);
  writeWords(data, options, config);
  if (design) packSystem(data, system, system + 48, design.header, design.patches);
  packHints(data, new Uint8Array(memory.buffer, box + bytes, capacity), items, rows);
  return { box, system, items, options, out };
}

export function readHintGuide(memory, out) {
  const data = new DataView(memory.buffer, out, 68);
  const word = i => data.getUint32(i * 4, true);
  const position = i => ({ item: word(i), line: word(i + 1) });
  return { first: position(0), previous: position(2), next: position(4),
    pageUp: position(6), pageDown: position(8), last: position(10),
    end: word(12), count: word(13), rows: word(14), totalRows: word(15), labelX: word(16) };
}

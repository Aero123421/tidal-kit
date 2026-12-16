import { MAX, FG, BG, ACCENT, encoder, uint, rgb, flags, popupEnum, writeWords, readRect,
  defaultTheme, palette, designTheme, hintRows, hintStyle, packHints, hintBarBridge, imageVersions,
  prepareHintBar, packHintBar, readHintBar, designPart, designState, prepareSystem, packWorkspace, workspaceBounds,
  workspaceOptions, workspaceHeading, workspaceRow, workspaceStatus, prepareHintGuide, packHintGuide, readHintGuide } from "./abi.js";
export { defaultTheme };
import { codes, buttons, kinds, syncResult, disposeScreen, rowLimit, inputSequence, inputStarts, createDecoder,
  blurredFrames, retainCaretSpace, editorSystem, restyleField, lineEditors, canvasWheels, passiveMoves,
  clipboardEditor, pointerFrame, pointerOwner } from "./input.js";
import { submitBatch } from "./batch.js";
import { DataGrid, createDataGrid } from "./data-grid.js";
import { DiffView, createDiffView } from "./diff-view.js";
import { TextArea, createTextArea, areaLayout, wrapMode } from "./text-area.js";
import { Picker, createPicker, inspectPickerConfirmation } from "./picker.js";
export { DataGrid, DiffView, Picker, TextArea };
// The same ABIv1 drawing core is used by the Zig and native clients.
const snapshotDecoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const key = Symbol("Tidal");
const liveActions = ["update", "log", "finish", "clear"];
let defaultModule;

export const Attr = Object.freeze({
  bold: 1, dim: 2, italic: 4, underline: 8, reverse: 16, strike: 32,
});

const popupSides = ["below", "above", "right", "left"];
// OKLCH's conversion and gamut helpers define nonfinite behavior in Zig.
// Reject JS coercion but preserve all numeric inputs for the shared core.
function oklchNumber(value) {
  if (typeof value !== "number") throw new TypeError("Expected a numeric OKLCH component");
  return value;
}

function colorMode(mode) {
  const value = ["rgb", "indexed", "mono"].indexOf(mode);
  if (value < 0) throw new RangeError("Expected rgb, indexed or mono");
  return value;
}

function ansiColors(colors) {
  const mode = ["all", "foreground", "plain"].indexOf(colors);
  if (mode < 0) throw new RangeError("Expected all, foreground or plain");
  return mode;
}

function ansiOptions(options) {
  if (!options || typeof options !== "object" || Array.isArray(options))
    throw new TypeError("Expected ANSI line options");
  return options;
}

function imageBounds(bounds = {}) {
  if (!bounds || typeof bounds !== "object" || Array.isArray(bounds))
    throw new TypeError("Expected image bounds");
  return bounds;
}

function checkUnicodeText(value) {
  if (typeof value !== "string") throw new TypeError("Expected text");
  if (value.length > MAX) throw new RangeError("Text exceeds 1 MiB");
  if (/[\ud800-\udfff]/u.test(value)) throw new RangeError("Expected well-formed Unicode text");
}

function checkSize(w, h) {
  if (!uint(w, "width", 8192) || !uint(h, "height", 8192) || w * h > MAX)
    throw new RangeError("Expected a nonempty grid with at most 1,048,576 cells");
}

async function loadDefault() {
  const url = new URL("./tidal.wasm", import.meta.url);
  if (url.protocol === "file:" && typeof process !== "undefined" && process.versions?.node) {
    const { readFile } = await import("node:fs/promises");
    return WebAssembly.compile(await readFile(url));
  }
  const response = await fetch(url);
  if (!response.ok) throw new Error(`tidal.wasm: HTTP ${response.status}`);
  return WebAssembly.compile(await response.arrayBuffer());
}

async function instantiateCore(wasm) {
  // Share compiled code only. Each screen or search index owns its memory.
  const compiled = wasm === undefined
    ? await (defaultModule ??= loadDefault().catch(e => { defaultModule = undefined; throw e; }))
    : wasm instanceof WebAssembly.Module ? wasm : await WebAssembly.compile(wasm);
  const { exports } = await WebAssembly.instantiate(compiled, {});
  if (exports.tidal_version?.() !== 1 || !(exports.memory instanceof WebAssembly.Memory))
    throw new Error("Expected Tidal ABI v1 with exported memory");
  return exports;
}

let inputCore, inputContext, inputRevision, screenMode, screenScratch, regionScreen, regionHints, regionHintBar, regionForm;
let paintWorkspace, regionHintGuide;
export class Tidal {
  static {
    inputCore = ui => ui.#wasm;
    paintWorkspace = (ui, ...args) => ui.#paintWorkspace(...args);
    regionForm = (ui, area, label, options) => ui.#formRow(area, label, options);
    regionHintBar = (ui, area, items, options = {}) => ui.#hintBar(area, prepareHintBar(items, options), options);
    regionHintGuide = (ui, area, items, options) => ui.#hintGuide(area, items, options);
    regionHints = (ui, area, items, options) => ui.#hints(area, items, options);
    screenMode = ui => ui.#mode;
    inputContext = ui => ui.#ptr;
    inputRevision = ui => ui.#revision;
    screenScratch = (ui, count) => {
      ui.#open();
      return ui.#words(count);
    };
  }
  #wasm;
  #ptr;
  #width;
  #height;
  #scratch = 0;
  #capacity = 0;
  #mode = "rgb";
  #destination;
  #editorCursor;
  #imageVersion;
  #owned = new Set();
  #revision = 0;

  static async create(width, height, wasm) {
    checkSize(width, height);
    return new Tidal(key, await instantiateCore(wasm), width, height);
  }

  constructor(token, wasm, width, height) {
    if (token !== key) throw new TypeError("Use Tidal.create(width, height)");
    this.#wasm = wasm;
    this.#ptr = wasm.tidal_create(width, height) >>> 0;
    if (!this.#ptr) throw new Error("Tidal grid allocation failed");
    this.#width = width;
    this.#height = height;
  }

  get width() { return this.#width; }
  get height() { return this.#height; }
  get sizeRevision() { return this.#ptr ? this.#revision : undefined; }
  get supportsDrawRGB() { return typeof this.#wasm?.tidal_draw_rgb === "function"; }
  get supportsSnapshotSvg() { return typeof this.#wasm?.tidal_snapshot_svg === "function"; }
  get supportsLive() { return typeof this.#wasm?.tidal_render_live === "function"; }
  get supportsRestyle() { return typeof this.#wasm?.tidal_restyle === "function"; }
  get supportsHintBar() { return typeof this.#wasm?.tidal_hint_bar === "function"; }
  get supportsHintGuide() { return typeof this.#wasm?.tidal_hint_guide === "function"; }
  get supportsDesign() {
    return typeof this.#wasm?.tidal_theme_preset === "function" && typeof this.#wasm?.tidal_design_style === "function";
  }
  get supportsWorkspace() {
    const w = this.#wasm;
    return !!(w?.tidal_theme_preset && w.tidal_system_style && w.tidal_system_spacing &&
      w.tidal_workspace_split && w.tidal_workspace_panel && w.tidal_workspace_heading && w.tidal_workspace_row);
  }
  get supportsLayers() {
    const w = this.#wasm;
    return !!(w?.tidal_layer_capture && w.tidal_layer_draw && w.tidal_layer_destroy);
  }

  [createDecoder](factory, emit, limit) {
    this.#open();
    return factory(this.#wasm, emit, limit);
  }

  // Shared Node and TestScreen bridge. Keep the plain browser path free of
  // the optional pixel transport, including when no ImageDeck was supplied.
  async _deckPanes(deck) {
    if (!globalThis.process?.versions?.node) throw new Error("ImageDeck requires Node.js");
    const { deckPanes } = await import("./image-panes.js");
    this.#open();
    return deckPanes(deck, this.#wasm, this.#ptr, this.#mode === "mono", () => !!this.#ptr);
  }

  #open() {
    if (!this.#ptr) throw new Error("Tidal screen is closed");
  }

  destroy() {
    if (!this.#ptr) return;
    for (const release of this.#owned) release();
    if (this.#scratch) this.#wasm.tidal_free(this.#scratch, this.#capacity);
    this.#wasm.tidal_destroy(this.#ptr);
    this.#ptr = 0;
    this.#wasm = undefined;
  }

  // Text input and snapshot output are synchronous and never overlap.
  // A series uses two input doubles and up to one 24-byte point per
  // sample. Never cache a view across memory.grow.
  #reserve(needed) {
    if (this.#capacity >= needed) return true;
    const capacity = Math.max(256, needed, Math.min(MAX, 2 * this.#capacity));
    const ptr = this.#wasm.tidal_alloc(capacity) >>> 0;
    if (!ptr) return false;
    if (this.#scratch) this.#wasm.tidal_free(this.#scratch, this.#capacity);
    this.#scratch = ptr;
    this.#capacity = capacity;
    return true;
  }

  #encode(value, prefix = 0) {
    if (typeof value !== "string") throw new TypeError("Expected text");
    if (value.length > MAX) throw new RangeError("Text exceeds 1 MiB");
    if (!this.#reserve(prefix + Math.min(MAX, value.length * 3))) throw new Error("Tidal text allocation failed");
    const target = new Uint8Array(this.#wasm.memory.buffer, this.#scratch + prefix,
      Math.min(MAX, this.#capacity - prefix));
    const { read, written } = encoder.encodeInto(value, target);
    if (read !== value.length) throw new RangeError("UTF-8 text exceeds 1 MiB");
    return written;
  }

  #words(count) {
    if (!this.#reserve(count * 4 + 3)) throw new Error("Tidal scratch allocation failed");
    return Math.ceil(this.#scratch / 4) * 4;
  }

  #ansiBytes(value) {
    if (!(value instanceof Uint8Array)) return this.#encode(value);
    if (value.length > MAX) throw new RangeError("ANSI line exceeds 1 MiB");
    if (!this.#reserve(value.length)) throw new Error("Tidal text allocation failed");
    new Uint8Array(this.#wasm.memory.buffer, this.#scratch, value.length).set(value);
    return value.length;
  }

  get supportsIndexedAnsiLine() {
    const w = this.#wasm;
    return !!(w?.tidal_ansi_index_create && w.tidal_ansi_index_destroy && w.tidal_ansi_index_width &&
      w.tidal_ansi_index_find && w.tidal_ansi_index_draw);
  }

  indexAnsiLine(value, options = {}) {
    const { tabStop = 4 } = ansiOptions(options);
    this.#open();
    if (!this.supportsIndexedAnsiLine) throw new Error("indexAnsiLine requires a matching tidal.wasm");
    uint(tabStop, "tabStop", 255);
    const length = this.#ansiBytes(value);
    return new IndexedAnsiLine(key, this.#controlOwner("IndexedAnsiLine"), this.#scratch, length, tabStop);
  }

  ansiWidth(value, { tabStop = 4 } = {}) {
    this.#open();
    if (!this.#wasm.tidal_ansi_width) throw new Error("ansiWidth requires a matching tidal.wasm");
    const length = this.#ansiBytes(value);
    const width = this.#wasm.tidal_ansi_width(this.#scratch, length, uint(tabStop, "tabStop", 255));
    if (width === -1) throw new Error("Tidal ANSI measurement failed");
    return width;
  }

  ansiLine(x, y, value, { fg = FG, bg = BG, attrs = 0, maxWidth = this.width,
    scroll = 0, tabStop = 4, colors = "all" } = {}) {
    this.#open();
    if (!this.#wasm.tidal_ansi_line) throw new Error("ansiLine requires a matching tidal.wasm");
    const mode = ansiColors(colors);
    const length = this.#ansiBytes(value);
    const width = this.#wasm.tidal_ansi_line(this.#ptr, uint(x, "x"), uint(y, "y"),
      uint(maxWidth, "maxWidth"), this.#scratch, length, rgb(fg), rgb(bg), flags(attrs),
      uint(scroll, "scroll", 0xffffffff), uint(tabStop, "tabStop", 255), mode);
    if (width === -1) throw new Error("Tidal ANSI drawing failed");
    this.#coverEditor(x, y, width, 1);
    return width;
  }

  cellAt(x, y) {
    this.#open();
    if (!this.#wasm.tidal_cell_at) throw new Error("cellAt requires a matching tidal.wasm");
    if (!Number.isInteger(x) || !Number.isInteger(y) ||
        x < 0 || y < 0 || x >= this.width || y >= this.height) return null;
    const ptr = this.#words(14);
    if (!this.#wasm.tidal_cell_at(this.#ptr, x, y, ptr)) return null;
    const data = new DataView(this.#wasm.memory.buffer, ptr, 56);
    let text = "";
    for (let offset = 0; offset < 40; offset += 4) {
      const cp = data.getUint32(offset, true);
      if (!cp) break;
      text += String.fromCodePoint(cp);
    }
    return { text, width: data.getUint32(40, true), fg: data.getUint32(44, true),
      bg: data.getUint32(48, true), attrs: data.getUint32(52, true) };
  }

  get textCursor() {
    this.#open();
    if (!this.#wasm.tidal_text_cursor) throw new Error("textCursor requires a matching tidal.wasm");
    const ptr = this.#words(2);
    if (!this.#wasm.tidal_text_cursor(this.#ptr, ptr)) return null;
    const data = new DataView(this.#wasm.memory.buffer, ptr, 8);
    return { x: data.getUint32(0, true), y: data.getUint32(4, true) };
  }

  setTextCursor(x, y) {
    this.#open();
    if (!this.#wasm.tidal_set_text_cursor) throw new Error("setTextCursor requires a matching tidal.wasm");
    if (!this.#wasm.tidal_set_text_cursor(this.#ptr, uint(x, "x"), uint(y, "y"), 1))
      throw new RangeError("Text cursor outside screen");
    this.#editorCursor = undefined;
  }

  clearTextCursor() {
    this.#open();
    if (!this.#wasm.tidal_set_text_cursor) throw new Error("clearTextCursor requires a matching tidal.wasm");
    this.#wasm.tidal_set_text_cursor(this.#ptr, 0, 0, 0);
    this.#editorCursor = undefined;
  }

  // A clipped or inactive editor can relinquish only its own anchor. Keep
  // an opaque token here so we never retain an editor or its text history.
  _editorCursor(owner, x, y) {
    if (!this.#wasm?.tidal_set_text_cursor) return;
    if (x === undefined) {
      // The frame driver passes no owner on terminal blur.
      if (this.#editorCursor && (!owner || this.#editorCursor.owner === owner))
        this.clearTextCursor();
    } else if (this.#wasm._tidal_set_editor_cursor) {
      // The renderer sees the exact cells touched by sparse layers, lines
      // and clipped glyphs. Manual setTextCursor anchors stay independent.
      if (!this.#wasm._tidal_set_editor_cursor(this.#ptr, x, y, 1))
        throw new RangeError("Editor cursor must be on a visible glyph");
      this.#editorCursor = { owner };
    } else {
      this.setTextCursor(x, y);
      // Painting over the continuation of a wide caret also erases its lead.
      const width = this.#wasm.tidal_cell_at ? this.cellAt(x, y)?.width : 1;
      this.#editorCursor = { owner, x, y, width: width || 1 };
    }
  }

  measure(value) {
    this.#open();
    const length = this.#encode(value);
    return length ? this.#wasm.tidal_width(this.#scratch, length) >>> 0 : 0;
  }

  graphemes(value) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_grapheme_ends) throw new Error("graphemes requires a matching tidal.wasm");
    checkUnicodeText(value);
    if (!value.length) return [];
    // Each cluster uses at least one UTF-16 unit. Reserve one output word
    // per unit before the encoded input and make a single call to Wasm.
    const prefix = 4 * value.length, length = this.#encode(value, prefix);
    const count = w.tidal_grapheme_ends(this.#scratch + prefix, length, this.#scratch, value.length) >>> 0;
    if (count > value.length) throw new Error("Tidal grapheme segmentation failed");
    const ends = new DataView(w.memory.buffer, this.#scratch, count * 4);
    const result = new Array(count);
    // Convert UTF-8 offsets in one pass. Slice the original string to keep
    // leading U+FEFF and all combining marks without decoding per cluster.
    let bytes = 0, index = 0;
    for (let i = 0; i < count; i++) {
      const start = index, end = ends.getUint32(4 * i, true);
      while (bytes < end) {
        const cp = value.codePointAt(index);
        bytes += cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4;
        index += cp > 0xffff ? 2 : 1;
      }
      result[i] = value.slice(start, index);
    }
    return result;
  }

  fitText(value, limit = this.width, { ellipsis = false } = {}) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_fit_text) throw new Error("fitText requires a matching tidal.wasm");
    uint(limit, "limit", 0xffffffff);
    if (typeof ellipsis !== "boolean") throw new TypeError("Expected a boolean ellipsis");
    checkUnicodeText(value);
    // Leave space for two aligned output words before the UTF-8 input.
    const length = this.#encode(value, 11);
    const out = Math.ceil(this.#scratch / 4) * 4;
    const input = this.#scratch + 11;
    if (!w.tidal_fit_text(input, length, limit, Number(ellipsis), out))
      throw new Error("Tidal text fitting failed");
    const data = new DataView(w.memory.buffer, out, 8);
    const bytes = data.getUint32(0, true), cells = data.getUint32(4, true);
    if (bytes > length || cells > limit) throw new Error("Invalid Tidal text fit");
    // Preserve a leading U+FEFF even when the result is a partial string.
    const clipped = bytes < length;
    const prefix = clipped ? snapshotDecoder.decode(new Uint8Array(w.memory.buffer, input, bytes)) : value;
    return { prefix, cells, clipped };
  }

  fittedWidth(value, limit = this.width) {
    this.#open();
    uint(limit, "limit");
    const length = this.#encode(value);
    if (!length || !limit) return 0;
    if (this.#wasm.tidal_fitted_width)
      return this.#wasm.tidal_fitted_width(this.#scratch, length, limit) >>> 0;
    // Older modules can still measure whole strings. Approximate the
    // clipped prefix only on overflow, using the host's glyph boundaries.
    const total = this.#wasm.tidal_width(this.#scratch, length) >>> 0;
    if (total <= limit || /^[ -~]*$/.test(value)) return Math.min(total, limit);
    let used = 0;
    for (const { segment } of new Intl.Segmenter().segment(value)) {
      const width = this.measure(segment);
      if (used + width > limit) break;
      used += width;
    }
    return used;
  }

  wrappedHeight(value, width = this.width, { maxRows = 0xffffffff, wrap = "word" } = {}) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_wrapped_height) throw new Error("wrappedHeight requires a matching tidal.wasm");
    const length = this.#encode(value);
    const rows = w.tidal_wrapped_height(this.#scratch, length, uint(width, "width", 8192),
      uint(maxRows, "maxRows", 0xffffffff), wrapMode(wrap));
    if (rows === -1) throw new Error("Tidal wrapped text measurement failed. Check for a matching tidal.wasm.");
    return rows;
  }

  wrappedText(value, { x, y, width, height, offset = 0, wrap = "word",
    fg = FG, bg = BG, attrs = 0 } = {}) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_wrapped_text) throw new Error("wrappedText requires a matching tidal.wasm");
    const r = cellRect(this, { x, y, width, height });
    // Allow up to three bytes of padding before the aligned four-word rect.
    const length = this.#encode(value, 19);
    const ptr = Math.ceil(this.#scratch / 4) * 4;
    const rect = new DataView(w.memory.buffer, ptr, 16);
    rect.setUint32(0, r.x, true);
    rect.setUint32(4, r.y, true);
    rect.setUint32(8, r.width, true);
    rect.setUint32(12, r.height, true);
    const rows = w.tidal_wrapped_text(this.#ptr, ptr, this.#scratch + 19, length,
      uint(offset, "offset", 0xffffffff), wrapMode(wrap), rgb(fg), rgb(bg), flags(attrs));
    if (rows === -1) throw new Error("Tidal wrapped text drawing failed. Check for a matching tidal.wasm.");
    return rows;
  }

  find(label, query) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_find) throw new Error("find requires a matching tidal.wasm");
    const limit = searchSize(label, LABEL_BYTES);
    const size = limit + SEARCH_HEADER + 3;
    const keep = size <= MAX && this.#reserve(size);
    const ptr = keep ? this.#scratch : w.tidal_alloc(size) >>> 0;
    if (!ptr) throw new Error("Tidal search allocation failed");
    try {
      const bytes = new Uint8Array(w.memory.buffer);
      const scratch = Math.ceil(ptr / 4) * 4;
      const data = scratch + SEARCH_HEADER;
      const length = writeSearch(bytes, data, label, limit);
      return searchHit(w, bytes, scratch, data, length, query);
    } finally {
      if (!keep) w.tidal_free(ptr, size);
    }
  }

  excerpt(label, hit, limit = this.width) {
    return this.#excerpt(label, hit, uint(limit, "limit", 8192));
  }

  drawExcerpt(label, hit, { x, y, width, height, fg = FG, bg = BG, attrs = 0, highlight = {} } = {}) {
    if (!highlight || typeof highlight !== "object" || Array.isArray(highlight))
      throw new TypeError("Expected a highlight style");
    flags(attrs);
    const { fg: ink = bg, bg: paper = fg, attrs: emphasis = attrs | Attr.bold } = highlight;
    const r = cellRect(this, { x, y, width, height });
    const styles = [r.x, r.y, r.width, r.height,
      rgb(fg), rgb(bg), attrs, rgb(ink), rgb(paper), flags(emphasis)];
    const result = this.#excerpt(label, hit, r.width, styles);
    if (r.height) this.#coverEditor(r.x, r.y, result.cells, 1);
    return result;
  }

  #excerpt(label, { start, end }, limit, paint) {
    this.#open();
    const w = this.#wasm;
    if (paint ? !w.tidal_draw_excerpt : !w.tidal_excerpt)
      throw new Error((paint ? "drawExcerpt" : "excerpt") + " requires a matching tidal.wasm");
    uint(start, "start", MAX);
    uint(end, "end", MAX);
    const capacity = searchSize(label, MAX);
    // Optional rectangle and two styles, ten output words, then the source.
    this.#open();
    const extra = paint ? paint.length : 0;
    const ptr = this.#words(extra + 10 + Math.ceil(capacity / 4));
    if (paint) writeWords(new DataView(w.memory.buffer), ptr, paint);
    const out = ptr + 4 * extra;
    const input = out + 40;
    const length = writeSearch(new Uint8Array(w.memory.buffer), input, label, capacity);
    const ok = paint
      ? w.tidal_draw_excerpt(this.#ptr, ptr, input, length, start, end, ptr + 16, ptr + 28, out)
      : w.tidal_excerpt(input, length, start, end, limit, out);
    if (!ok) throw new RangeError("Expected valid UTF-8 and a nonempty byte range in the label");
    return readExcerpt(w.memory.buffer, out, new Uint8Array(w.memory.buffer, input, length));
  }

  resize(width, height) {
    this.#open();
    checkSize(width, height);
    if (width === this.width && height === this.height) return;
    if (!this.#wasm.tidal_resize(this.#ptr, width, height))
      throw new Error("Tidal resize failed");
    this.#editorCursor = undefined;
    this.#width = width;
    this.#height = height;
    this.#revision++;
  }

  static [editorSystem](area, theme, requested, focused, disabled) {
    if (typeof focused !== "boolean") throw new TypeError("Expected boolean focused");
    if (typeof disabled !== "boolean") throw new TypeError("Expected boolean disabled");
    if (requested === undefined) return;
    // ViewBounds passes both the resolved system and its own palette.
    if (theme !== undefined && (!systemConfig.has(requested) || requested.theme !== theme))
      throw new TypeError("Use either system or theme for an editor");
    return area.designSystem(requested);
  }

  static [restyleField](area, bounds, disabled, theme, system) {
    if (!area.supportsRestyle) return;
    if (disabled) {
      const ui = area instanceof Region ? regionScreen(area) : area;
      const colors = system?.theme ?? palette(defaultTheme, theme);
      area.restyle({ ...bounds, add: disabledAttrs(ui, colors, !!system) });
    }
    if (system?.styles.field) area.restyle({ ...system.styles.field, ...bounds });
  }

  #controlOwner(kind) {
    this.#open();
    return {
      ui: this,
      wasm: this.#wasm, ctx: this.#ptr, owned: this.#owned, eventWords, syncResult,
      inputSequence, inputStarts,
      revision: () => this.#revision,
      coverEditor: (x, y, width, height) => this.#coverEditor(x, y, width, height),
      words: values => {
        this.#open();
        const ptr = this.#words(values.length);
        writeWords(new DataView(this.#wasm.memory.buffer), ptr, values);
        return ptr;
      },
      scratch: n => { this.#open(); return this.#words(n); },
      theme: value => palette(defaultTheme, value),
      bounds: (area, options) => {
        if (area !== this && (!(area instanceof Region) || regionScreen(area) !== this))
          throw new TypeError(kind + " requires its original screen or a region of it");
        return cellRect(area, options);
      },
      // Both editors own a native scroll position and caret. Read user
      // options before borrowing scratch for either ABI.
      drawEditor(area, options, cursorToken, draw, drawStyled) {
        const { focused = true, theme, system: requested, disabled = false } = options;
        const system = Tidal[editorSystem](this.ui, theme, requested, focused, disabled);
        const styled = system && drawStyled;
        const colors = styled ? undefined : this.theme(system?.theme ?? theme);
        const r = this.bounds(area, options);
        const active = focused && !disabled;
        if (styled) {
          const state = designState({ focused, disabled });
          const frame = workspaceFrame(system, r);
          this.ui._editorCursor(cursorToken);
          if (!drawStyled(frame.box, frame.system, state)) throw new Error("Cannot draw styled " + kind);
        } else {
          const ptr = this.words([r.x, r.y, r.width, r.height,
            colors.bg, colors.fg, colors.muted, colors.edge, colors.accent, colors.surface]);
          this.ui._editorCursor(cursorToken);
          if (!draw(ptr, Number(active), ptr + 16)) throw new Error("Cannot draw " + kind);
          Tidal[restyleField](this.ui, r, disabled, colors, kind === "TextArea" ? system : undefined);
        }
        const cursor = active && this.ui.textCursor;
        if (cursor && cursor.x >= r.x && cursor.x < r.x + r.width && cursor.y >= r.y && cursor.y < r.y + r.height)
          this.ui._editorCursor(cursorToken, cursor.x, cursor.y);
      },
    };
  }

  dataGrid(options) {
    return createDataGrid(this.#controlOwner("DataGrid"), options);
  }

  diffView(patch) {
    return createDiffView(this.#controlOwner("DiffView"), patch);
  }

  textArea(options) {
    return createTextArea(this.#controlOwner("TextArea"), options);
  }

  picker(labels, options) {
    return createPicker(this.#controlOwner("Picker"), labels, options);
  }

  ease(progress, curve = Bezier.ease) {
    const ptr = motionScratch(this);
    const w = this.#wasm;
    if (!w.tidal_ease) throw new Error("Easing requires a matching tidal.wasm");
    new Uint8Array(w.memory.buffer, ptr, 32).set(curveBytes(curve));
    if (!Number.isFinite(progress) || !w.tidal_ease(ptr, progress, ptr + 32))
      throw new RangeError("Invalid easing progress");
    return new DataView(w.memory.buffer, ptr + 32, 8).getFloat64(0, true);
  }

  transition(initial = 0) {
    this.#open();
    return new Transition(key, this, initial);
  }

  slider(maximum, value = 0, page = 0) {
    this.#open();
    return new Slider(key, this, maximum, value, page);
  }

  gesture(options = {}) {
    if (!options || typeof options !== "object" || Array.isArray(options))
      throw new TypeError("Expected gesture options");
    const { repeatMs = 400, slopPx = 3 } = options;
    this.#open();
    return new Gesture(key, this, repeatMs, slopPx);
  }

  paneMap(width, height, bounds) {
    const area = cellRect(this, imageBounds(bounds));
    this.#open();
    if (!uint(width, "width", 65535) || !uint(height, "height", 65535))
      throw new RangeError("Expected a nonempty raster");
    return area.width && area.height ? new PaneMap(key, this, area, width, height) : null;
  }

  scale(domainStart, domainEnd, rangeStart, rangeEnd, kind = "linear") {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_scale_init || !w.tidal_scale_project || !w.tidal_scale_invert ||
        !w.tidal_scale_ticks || !w.tidal_scale_map)
      throw new Error("Scale requires a matching tidal.wasm");
    const endpoints = [domainStart, domainEnd, rangeStart, rangeEnd];
    if (!endpoints.every(Number.isFinite)) throw new RangeError("Expected finite scale endpoints");
    const ptr = Math.ceil(this.#words(11) / 8) * 8;
    const mode = ["linear", "log"].indexOf(kind);
    if (mode < 0 || !w.tidal_scale_init(ptr, mode, ...endpoints))
      throw new RangeError("Expected distinct endpoints and a linear or positive-domain log scale");
    return new Scale(key, this, ptr);
  }

  trace(values, options) { return drawTrace(this, this, values, options); }

  document(text, width = this.width, { wrap = "word" } = {}) {
    const owner = this.#controlOwner("TextDocument");
    if (typeof text !== "string") throw new TypeError("Expected document text");
    if (text.length > MAX) throw new RangeError("Text exceeds 1 MiB");
    if (/[\ud800-\udfff]/u.test(text)) throw new RangeError("Invalid Unicode text");
    const size = this.#encode(text);
    return new TextDocument(key, owner, this.#scratch, size, width, wrap);
  }

  region(bounds) {
    this.#open();
    return new Region(key, this, cellRect(this, bounds));
  }

  clear(bg = BG) {
    this.#open();
    this.#wasm.tidal_clear(this.#ptr, rgb(bg));
    this.#editorCursor = undefined;
  }

  formRow(label, options) { return this.#formRow(this, label, options); }
  measureFormRow(width, height, label, options) {
    return this.#formRow(null, label, options,
      { x: 0, y: 0, width: uint(width, "width", 8192), height: uint(height, "height", 8192) });
  }

  #formRow(area, label, options = {}, measured) {
    if (!options || typeof options !== "object" || Array.isArray(options)) throw new TypeError("Expected form options");
    const { message = "", labelWidth = 0, minInput = 0, status = "normal", reserveMessage = false, theme } = options;
    if (typeof label !== "string" || typeof message !== "string") throw new TypeError("Expected label and message strings");
    const units = label.length + message.length;
    if (units > MAX) throw new RangeError("Form text exceeds 1 MiB");
    if (/[\ud800-\udfff]/u.test(label) || /[\ud800-\udfff]/u.test(message)) throw new RangeError("Invalid Unicode form text");
    if (typeof reserveMessage !== "boolean") throw new TypeError("Expected boolean reserveMessage");
    if (theme !== undefined && (!theme || typeof theme !== "object" || Array.isArray(theme)))
      throw new TypeError("Expected a form theme");
    const colors = theme && palette(defaultTheme, theme);
    const config = [uint(labelWidth, "labelWidth", 0xffffffff), uint(minInput, "minInput", 0xffffffff),
      popupEnum(status, ["normal", "pending", "valid", "invalid"]), Number(reserveMessage)];
    const r = measured ?? cellRect(area, options);
    this.#open();
    const wasm = this.#wasm;
    if (!wasm.tidal_form_row) throw new Error("formRow requires a matching tidal.wasm");

    // One scratch allocation: area, options, theme, layout and both strings.
    const capacity = Math.min(MAX, units * 3);
    const rect = this.#words(4 + 4 + 6 + 20 + Math.ceil(capacity / 4));
    const opts = rect + 16, style = opts + 16, out = style + 24, text = out + 80;
    const data = new DataView(wasm.memory.buffer);
    writeWords(data, rect, [r.x, r.y, r.width, r.height]);
    writeWords(data, opts, config);
    if (colors) writeWords(data, style, [colors.bg, colors.fg, colors.muted, colors.edge, colors.accent, colors.surface]);
    const pool = new Uint8Array(wasm.memory.buffer, text, capacity);
    const a = encoder.encodeInto(label, pool), b = encoder.encodeInto(message, pool.subarray(a.written));
    if (a.read + b.read !== units) throw new RangeError("UTF-8 form text exceeds 1 MiB");
    if (!wasm.tidal_form_row(area ? this.#ptr : 0, rect, text, a.written, text + a.written, b.written,
        opts, colors ? style : 0, out)) throw new Error("Tidal form layout failed");
    const result = new DataView(wasm.memory.buffer, out, 80);
    const input = readRect(result, 16), help = readRect(result, 32);
    const stacked = !!result.getUint32(68, true);
    if (area && input.width) {
      // The native painter clears the prefix and any separate help row.
      this.#coverEditor(r.x, r.y, stacked ? r.width : input.x, 1);
      if (help.y) this.#coverEditor(r.x, r.y + help.y, r.width, 1);
    }
    return { label: readRect(result), input, message: help, marker: readRect(result, 48),
      height: result.getUint32(64, true), stacked, labelClipped: !!result.getUint32(72, true),
      messageClipped: !!result.getUint32(76, true) };
  }

  shortcuts(entries) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_key_caption || !w.tidal_caption_valid)
      throw new Error("shortcuts requires a matching tidal.wasm");
    if (!Array.isArray(entries)) throw new TypeError("Expected a shortcut array");
    const count = uint(entries.length, "shortcut count", 64);
    if (!count) throw new RangeError("Expected at least one shortcut");
    const hints = [], disabled = [], actions = [], keys = new Map();
    let bytes = 0;
    for (let i = 0; i < count; i++) {
      const entry = entries[i];
      if (!entry || typeof entry !== "object" || Array.isArray(entry))
        throw new TypeError("Expected a shortcut entry");
      const { id, key, caption, label = "", compact, priority = 0, pointer = true, disabled: off = false } = entry;
      if (typeof pointer !== "boolean" || typeof off !== "boolean")
        throw new TypeError("Expected boolean pointer and disabled flags");
      if ((id === undefined) !== (key === undefined) ||
          (id !== undefined && !(typeof id === "string" && id.length) && !Number.isSafeInteger(id)))
        throw new TypeError("Provide both a key and a shortcut ID (nonempty string or safe integer), or neither");
      let name = caption;
      if (key !== undefined) {
        const chord = shortcutChord(key);
        if (!chord) throw new RangeError("Invalid shortcut key");
        // Read the key's getters before borrowing the screen's scratch.
        this.#open();
        const ptr = this.#words(6);
        const n = w.tidal_key_caption(...chord, ptr, 24) >>> 0;
        if (!n || n > 24) throw new RangeError("Invalid shortcut key");
        if (name === undefined) name = snapshotDecoder.decode(new Uint8Array(w.memory.buffer, ptr, n));
        const token = chord.join(":");
        if (keys.has(token)) throw new RangeError("Duplicate shortcut key");
        keys.set(token, off ? null : id);
      }
      this.#open();
      checkUnicodeText(name);
      const size = this.#encode(name);
      if (!w.tidal_caption_valid(this.#scratch, size)) throw new RangeError("Expected a visible shortcut caption");
      bytes += size;
      for (const text of [label, compact === undefined ? "" : compact]) {
        checkUnicodeText(text);
        bytes += this.#encode(text);
      }
      if (bytes > MAX) throw new RangeError("UTF-8 hint text exceeds 1 MiB");
      hints.push(Object.freeze({ key: name, label, compact, priority: uint(priority, "priority", 255) }));
      if (off) disabled.push(i);
      actions.push(pointer && !off && id !== undefined ? id : null);
    }
    return shortcutTable(Object.freeze(hints), Object.freeze(disabled), actions, keys);
  }

  hintBar(items, options) { return regionHintBar(this, this, items, options); }
  measureHintBar(width, height, items, options = {}) {
    return this.#hintBar(null, prepareHintBar(items, options), {
      x: 0, y: 0, width: uint(width, "width", 8192), height: uint(height, "height", 8192),
    });
  }

  static [hintBarBridge](area, bar, bounds, paint) {
    const ui = area instanceof Region ? regionScreen(area) : area;
    if (!(ui instanceof Tidal)) throw new TypeError("Expected a Tidal screen or Region");
    return ui.#hintBar(area, bar, bounds, paint);
  }

  #hintBar(area, bar, bounds, paint) {
    const r = area ? cellRect(area, bounds) : bounds;
    this.#open();
    const wasm = this.#wasm;
    if (!wasm.tidal_hint_bar) throw new Error("hintBar requires a matching tidal.wasm");

    const rect = this.#words(Math.ceil(bar.bytes / 4));
    const args = packHintBar(wasm.memory, rect, r, bar);
    const shown = wasm.tidal_hint_bar(area ? this.#ptr : 0, rect, ...args) >>> 0;
    const result = readHintBar(wasm.memory, rect, bar, shown);
    if (area) this.#coverEditor(r.x, r.y, r.width, result.frame.height);
    if (paint && result.shown && wasm.tidal_overlay_size && wasm.tidal_overlay_rgb) {
      // The painter clears full rows, including space outside the aligned frame.
      this.#overlayBar({ ...r, height: result.frame.height }, result, paint);
    }
    return result;
  }

  hintGuide(items, options) { return this.#hintGuide(this, items, options); }
  measureHintGuide(width, height, items, options) {
    return this.#hintGuide(null, items, options, {
      x: 0, y: 0, width: uint(width, "width", 8192), height: uint(height, "height", 8192),
    });
  }
  #hintGuide(area, items, options = {}, measured) {
    this.#open();
    if (!this.supportsHintGuide) throw new Error("hintGuide requires a matching tidal.wasm");
    const guide = prepareHintGuide(items, options);
    const design = guide.system === undefined ? undefined : systemConfig.get(this.designSystem(guide.system));
    const r = measured ?? cellRect(area, options);
    this.#open();
    const wasm = this.#wasm;
    const frame = packHintGuide(wasm.memory, n => this.#words(n), r, guide, design);
    if (!wasm.tidal_hint_guide(area ? this.#ptr : 0, frame.box, frame.system, frame.items,
        guide.rows.length, frame.options, frame.out)) throw new RangeError("Invalid hint guide");
    const result = readHintGuide(wasm.memory, frame.out);
    if (area) this.#coverEditor(r.x, r.y, r.width, r.height);
    return result;
  }

  #overlayBar(r, layout, paint) {
    const wasm = this.#wasm;
    const rect = this.#words(8); // Already reserved by the cell pass.
    writeWords(new DataView(wasm.memory.buffer), rect, [r.x, r.y, r.width, r.height]);
    if (wasm.tidal_overlay_size(this.#ptr, rect, rect + 16) !== 1) return;
    const data = new DataView(wasm.memory.buffer, rect + 16, 16);
    const width = data.getUint32(0, true), height = data.getUint32(4, true);
    const cw = data.getUint32(8, true), ch = data.getUint32(12, true);
    if (!cw || !ch || width !== r.width * cw || height !== r.height * ch) return;
    const bytes = paint(width, height, cw, ch, layout);
    if (!bytes || bytes.length !== width * height * 3) return;
    // Reuse scratch for small bars. A larger reservation may move the rect.
    const n = bytes.length;
    const keep = n + 19 <= MAX && this.#reserve(n + 19);
    const area = keep ? this.#words(4) : rect;
    const ptr = keep ? area + 16 : wasm.tidal_alloc(n) >>> 0;
    if (!ptr) return;
    try {
      if (area !== rect) writeWords(new DataView(wasm.memory.buffer), area, [r.x, r.y, r.width, r.height]);
      new Uint8Array(wasm.memory.buffer, ptr, n).set(bytes);
      wasm.tidal_overlay_rgb(this.#ptr, area, ptr, n, width, height, layout.background);
    } finally {
      if (!keep) wasm.tidal_free(ptr, n);
    }
  }

  hints(items, options) { return this.#hints(this, items, options); }
  measureHints(width, items, options) { return this.#hints(uint(width, "width", 8192), items, options); }

  #hints(area, items, { x, y, width, height, gap = 2, align = "left", pressed,
    key, label } = {}) {
    // Snapshot getters before clipping or borrowing the shared scratch space.
    if (!Array.isArray(items)) throw new TypeError("Expected a hint array");
    const count = uint(items.length, "hint count", 64);
    const style = [uint(gap, "gap", 0xffffffff), popupEnum(align, ["left", "center", "right"]),
      pressed == null ? 0 : uint(pressed, "pressed", count - 1) + 1,
      ...hintStyle(key, FG, Attr.bold), ...hintStyle(label, 0x959fbc, 0)];
    const { rows, capacity } = hintRows(items, count);
    const measure = typeof area === "number";
    const r = measure ? { x: 0, y: 0, width: area, height: 1 } : cellRect(area, { x, y, width, height });
    this.#open();
    const wasm = this.#wasm;
    if (!wasm.tidal_hints) throw new Error("hints requires a matching tidal.wasm");

    // One rect, style, 7-word item records, 3-word spans and UTF-8 pool.
    const rect = this.#words(4 + 9 + count * 10 + Math.ceil(capacity / 4));
    const styles = rect + 16, table = styles + 36, out = table + 28 * count;
    const pool = new Uint8Array(wasm.memory.buffer, out + 12 * count, capacity);
    const data = new DataView(wasm.memory.buffer);
    writeWords(data, rect, [r.x, r.y, r.width, r.height]);
    writeWords(data, styles, style);
    packHints(data, pool, table, rows);
    const shown = wasm.tidal_hints(measure ? 0 : this.#ptr, rect, table, count, styles, out) >>> 0;
    if (shown > count) throw new Error("Tidal hint layout failed");
    if (!measure && r.height) this.#coverEditor(r.x, r.y, r.width, 1);
    return new HintLayout(new DataView(wasm.memory.buffer, out, count * 12), count, shown);
  }

  captureLayer(bounds) {
    const r = cellRect(this, bounds);
    const owner = this.#controlOwner("Layer");
    if (!this.supportsLayers) throw new Error("captureLayer requires a matching tidal.wasm");
    return new Layer(key, owner, r);
  }
  drawLayer(layer, options) { paintLayer(layer, this, options); }

  restyle(options) { restyleCells(this, this, options); }

  fill(x, y, width, height, ch = " ", { fg = FG, bg = BG, attrs = 0 } = {}) {
    this.#open();
    if (typeof ch !== "string" || !ch || ch.length !== (ch.codePointAt(0) > 65535 ? 2 : 1))
      throw new TypeError("fill expects a single code point");
    this.#wasm.tidal_fill(this.#ptr, uint(x,"x"), uint(y,"y"), uint(width,"width"),
      uint(height,"height"), ch.codePointAt(0), rgb(fg), rgb(bg), flags(attrs));
    this.#coverEditor(x, y, width, height);
  }

  // Legacy Wasm fallback for rectangular overpainting.
  #coverEditor(x, y, width, height) {
    const c = this.#editorCursor;
    if (c?.width && width && c.x + c.width > x && c.x < x + width && c.y >= y && c.y < y + height)
      this.clearTextCursor();
  }

  text(x, y, value, { fg = FG, bg = BG, attrs = 0, maxWidth = this.width } = {}) {
    this.#open();
    const length = this.#encode(value);
    const width = length ? this.#wasm.tidal_text(this.#ptr, uint(x,"x"), uint(y,"y"),
      uint(maxWidth,"maxWidth"), this.#scratch, length, rgb(fg), rgb(bg), flags(attrs)) >>> 0 : 0;
    this.#coverEditor(x, y, width, 1);
    return width;
  }

  panel(x, y, width, height, { fg = ACCENT, bg = BG } = {}) {
    this.#open();
    this.#wasm.tidal_panel(this.#ptr, uint(x,"x"), uint(y,"y"),
      uint(width,"width"), uint(height,"height"), rgb(fg), rgb(bg));
    this.#coverEditor(x, y, width, height);
  }

  line(x0, y0, x1, y1, fg = ACCENT) {
    this.#open();
    this.#wasm.tidal_line(this.#ptr, uint(x0,"x0"), uint(y0,"y0"),
      uint(x1,"x1"), uint(y1,"y1"), rgb(fg));
  }

  progress(x, y, width, value, { fg = ACCENT, bg = BG } = {}) {
    this.#open();
    if (!Number.isFinite(value)) throw new RangeError("Expected a finite fraction");
    this.#wasm.tidal_progress(this.#ptr, uint(x,"x"), uint(y,"y"), uint(width,"width"),
      Math.round(Math.max(0, Math.min(1, value)) * 1000), rgb(fg), rgb(bg));
    this.#coverEditor(x, y, width, 1);
  }

  arrange({ x, y, width, height }, axis, gap, tracks) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_arrange) throw new Error("arrange requires a matching tidal.wasm");
    const direction = popupEnum(axis, ["columns", "rows"]);
    uint(gap, "gap", 8192);
    if (!Array.isArray(tracks)) throw new TypeError("Expected a track array");
    const count = uint(tracks.length, "track count", 64);
    if (!count) throw new RangeError("Expected at least one track");
    // Read every getter before borrowing shared scratch. A track may itself use the screen.
    const input = [uint(x, "x", 8192), uint(y, "y", 8192),
      uint(width, "width", 8192), uint(height, "height", 8192)];
    for (let i = 0; i < count; i++) {
      const spec = tracks[i];
      if (!spec || typeof spec !== "object" || Array.isArray(spec))
        throw new TypeError("Expected a track object");
      const { min = 1, max = 0, weight = 1, priority = 0 } = spec;
      input.push(uint(min, "min", 8192), uint(max, "max", 8192),
        uint(weight, "weight", 65535), uint(priority, "priority", 255));
    }
    this.#open();
    // Bounds + specs, then rectangles + summary. Each record is four u32s.
    const bytes = 16 * (count + 1);
    const ptr = this.#words(8 * (count + 1));
    writeWords(new DataView(w.memory.buffer, ptr, bytes), 0, input);
    const output = ptr + bytes;
    if (!w.tidal_arrange(ptr, direction, gap, ptr + 16, count, output, output + 16 * count))
      throw new RangeError("Bounds must end within 8192 cells and nonzero maxima must be at least the minima");
    const data = new DataView(w.memory.buffer, output, bytes);
    const info = 16 * count;
    return { rects: Array.from({ length: count }, (_, i) => readRect(data, i * 16)),
      fits: !!data.getUint32(info, true), shown: data.getUint32(info + 4, true),
      gap: data.getUint32(info + 8, true), spare: data.getUint32(info + 12, true) };
  }

  flow({ x, y, width, height }, items, { gap = 1, rowGap = 0, align = "left" } = {}) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_flow) throw new Error("flow requires a matching tidal.wasm");
    const alignment = popupEnum(align, ["left", "center", "right"]);
    uint(gap, "gap", 8192);
    uint(rowGap, "rowGap", 8192);
    if (!Array.isArray(items)) throw new TypeError("Expected a flow item array");
    const count = uint(items.length, "item count", 64);
    if (!count) throw new RangeError("Expected at least one flow item");
    const input = [uint(x, "x", 8192), uint(y, "y", 8192),
      uint(width, "width", 8192), uint(height, "height", 8192)];
    // A size getter may measure text, reuse scratch or close the screen.
    for (let i = 0; i < count; i++) {
      const item = items[i];
      if (!item || typeof item !== "object" || Array.isArray(item))
        throw new TypeError("Expected a flow item object");
      const { width, height = 1 } = item;
      input.push(uint(width, "item width", 8192), uint(height, "item height", 8192));
    }
    this.#open();
    // Bounds and size pairs, then one rectangle per item and a four-word result.
    const ptr = this.#words(input.length + 4 * (count + 1));
    writeWords(new DataView(w.memory.buffer, ptr, input.length * 4), 0, input);
    const output = ptr + input.length * 4;
    const info = 16 * count;
    if (!w.tidal_flow(ptr, gap, rowGap, alignment, ptr + 16, count, output, output + info))
      throw new RangeError("Bounds must end within 8192 cells");
    const data = new DataView(w.memory.buffer, output, info + 16);
    return { rects: Array.from({ length: count }, (_, i) => readRect(data, i * 16)),
      height: data.getUint32(info, true), lines: data.getUint32(info + 4, true),
      shown: data.getUint32(info + 8, true), rowGap: data.getUint32(info + 12, true) };
  }

  tiles({ x, y, width, height }, count, { minWidth, minHeight, gapX = 0, gapY = 0,
    maxColumns = 0, maxRows = 0, first = 0, reveal = 0xffffffff }) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_tiles_layout || !w.tidal_tiles_rect || !w.tidal_tiles_hit || !w.tidal_tiles_step)
      throw new Error("Tiles requires a matching tidal.wasm");
    uint(count, "count", 0xffffffff);
    uint(first, "first", 0xffffffff);
    uint(reveal, "reveal", 0xffffffff);
    const args = [x, y, width, height, minWidth, minHeight, gapX, gapY, maxColumns, maxRows];
    for (const n of args) uint(n, "tile dimension", 8192);
    // Four bounds words, six options and the eleven-word layout snapshot.
    const ptr = this.#words(21);
    writeWords(new DataView(w.memory.buffer, ptr, 40), 0, args);
    if (!w.tidal_tiles_layout(ptr, count, ptr + 16, first, reveal, ptr + 40))
      throw new RangeError("Tiles require positive minima and bounds ending within 8192 cells");
    return new Tiles(key, this, ptr + 40);
  }

  placePopup(bounds, anchor, { width, height, side = "below", align = "start",
    gap = 0, policy = "flip" }) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_place_popup) throw new Error("placePopup requires a matching tidal.wasm");
    const { x, y, width: aw = 1, height: ah = 1 } = anchor;
    const args = [
      bounds.x, bounds.y, bounds.width, bounds.height, x, y, aw, ah,
      width, height, popupEnum(side, popupSides), popupEnum(align, ["start", "center", "end"]),
      gap, popupEnum(policy, ["flip", "around", "fixed"]),
    ];
    this.#open();
    const ptr = this.#words(19);
    const data = new DataView(w.memory.buffer, ptr, 76);
    args.forEach((v, i) => data.setUint32(4 * i, uint(v, "popup dimension", 8192), true));
    if (!w.tidal_place_popup(ptr, ptr + 16, ptr + 32, ptr + 56))
      throw new RangeError("Popup bounds and anchor must end within 8192 cells");
    const area = { x: data.getUint32(56, true), y: data.getUint32(60, true),
      width: data.getUint32(64, true), height: data.getUint32(68, true) };
    return area.width && area.height ? { area, side: popupSides[data.getUint32(72, true)] } : null;
  }

  measureImage(bounds) {
    const { x = 0, y = 0, width = this.width, height = this.height } = imageBounds(bounds);
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_measure_image) throw new Error("measureImage requires a matching tidal.wasm");
    uint(x, "x"); uint(y, "y"); uint(width, "width"); uint(height, "height");
    // Five aligned u32s. Copy out before another draw can reuse the buffer.
    const ptr = this.#words(5);
    if (!w.tidal_measure_image(this.#ptr, x, y, width, height, ptr)) return null;
    const data = new DataView(w.memory.buffer, ptr, 20);
    const kind = ["cells", "estimated", "measured"][data.getUint32(16, true)];
    if (!kind) throw new Error("Unknown image target");
    return {
      width: data.getUint32(0, true), height: data.getUint32(4, true),
      rasterWidth: data.getUint32(8, true), rasterHeight: data.getUint32(12, true), kind,
    };
  }

  // A single Wasm call paints the entire clipped image. RGB and text share
  // the small transfer buffer. Large photos never expand the retained scratch.
  drawRGB(srcWidth, srcHeight, bytes, {
    x = 0, y = 0, width = this.width, height = this.height,
    fit = "contain", mode = "quadrants", background = 0,
  } = {}) {
    this.#open();
    if (!this.supportsDrawRGB) throw new Error("drawRGB requires a matching tidal.wasm");
    if (!uint(srcWidth, "srcWidth", 8192) || !uint(srcHeight, "srcHeight", 8192) ||
        srcWidth * srcHeight > 16777216)
      throw new RangeError("Expected a nonempty image with at most 16,777,216 pixels");
    const n = srcWidth * srcHeight * 3;
    if (!(bytes instanceof Uint8Array || bytes instanceof Uint8ClampedArray))
      throw new TypeError("Expected RGB24 bytes");
    if (bytes.byteLength !== n) throw new RangeError("RGB24 length mismatch");
    uint(x, "x"); uint(y, "y"); uint(width, "width"); uint(height, "height");
    rgb(background);
    const sizing = ["contain", "stretch", "cover"].indexOf(fit);
    const encoding = ["quadrants", "half", "mono"].indexOf(mode);
    if (sizing < 0) throw new RangeError("Unknown image fit");
    if (encoding < 0) throw new RangeError("Unknown image mode");
    if (!width || !height || x >= this.width || y >= this.height) return;

    const wasm = this.#wasm;
    // Let the queue keep the first large RGB input until all widgets
    // have painted. Most frames never need its fallback cell rendering.
    const version = n >= 256 * 1024 && imageVersions.get(bytes);
    const reuse = version === this.#imageVersion;
    const staged = version && wasm._tidal_images_input?.(this.#ptr, n, Number(reuse)) >>> 0;
    const keep = !staged && n <= MAX && this.#reserve(n);
    const ptr = staged || (keep ? this.#scratch : wasm.tidal_alloc(n) >>> 0);
    if (!ptr) throw new Error("Tidal RGB allocation failed");
    try {
      if (!staged || !reuse) {
        if (staged) this.#imageVersion = undefined;
        new Uint8Array(wasm.memory.buffer, ptr, n).set(bytes);
        if (staged) this.#imageVersion = version;
      }
      if (!wasm.tidal_draw_rgb(this.#ptr, x, y, width, height, ptr, n, srcWidth, srcHeight,
                              sizing, encoding, background))
        throw new Error("Tidal RGB draw failed");
    } finally {
      if (!keep && !staged) wasm.tidal_free(ptr, n);
    }
  }

  draw(node, options = {}) {
    this.#open();
    try { paintTree(this, node, options); }
    catch (error) {
      // A partially drawn tree must never become an input surface.
      if (options?.focus instanceof Focus) options.focus._sync([]);
      throw error;
    }
  }

  /** Compute visible geometry without touching the current frame or focus. */
  inspect(node, options = {}) {
    this.#open();
    const trace = [];
    paintTree(this, node, options, trace);
    return trace;
  }

  batch(records) {
    this.#open();
    submitBatch(this.#wasm, this.#ptr, records);
  }

  setMode(mode) {
    this.#open();
    const value = colorMode(mode);
    if (!this.#wasm.tidal_set_mode) return mode === "rgb";
    if (!this.#wasm.tidal_set_mode(this.#ptr, value)) return false;
    this.#mode = mode;
    return true;
  }

  themeFromColors({ bg, fg, accent, highContrast = false }) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_theme_from_colors) throw new Error("themeFromColors requires a matching tidal.wasm");
    if (typeof highContrast !== "boolean") throw new TypeError("Expected boolean highContrast");
    const ptr = this.#words(6);
    if (!w.tidal_theme_from_colors(rgb(bg), rgb(fg), rgb(accent), Number(highContrast), ptr))
      throw new RangeError("Cannot meet the requested contrast with this background in RGB and indexed color");
    return readTheme(w, ptr);
  }

  themePreset(name) {
    const preset = popupEnum(name, themePresets);
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_theme_preset) throw new Error("themePreset requires a matching tidal.wasm");
    const ptr = this.#words(6);
    if (!w.tidal_theme_preset(preset, ptr)) throw new Error("Tidal theme preset failed");
    return readTheme(w, ptr);
  }

  designStyle(role, options = {}) {
    if (!options || typeof options !== "object" || Array.isArray(options)) throw new TypeError("Expected design options");
    const id = popupEnum(role, designRoles);
    const colors = designTheme(options.theme);
    const state = designState(options);
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_design_style) throw new Error("designStyle requires a matching tidal.wasm");
    const ptr = this.#words(9);
    if (colors) writeWords(new DataView(w.memory.buffer), ptr, colors);
    if (!w.tidal_design_style(colors ? ptr : 0, id, state, ptr + 24)) throw new Error("Tidal design style failed");
    const data = new DataView(w.memory.buffer, ptr + 24, 12);
    return { fg: data.getUint32(0, true), bg: data.getUint32(4, true), attrs: data.getUint32(8, true) };
  }

  #defaultSystem;
  designSystem(options) {
    this.#open();
    if (!this.supportsWorkspace) throw new Error("designSystem requires a matching tidal.wasm");
    if (options === undefined) return this.#defaultSystem ??= new DesignSystem(key, this, {});
    if (systemConfig.get(options)?.ui === this) return options;
    const system = new DesignSystem(key, this, options);
    this.#open();
    return system;
  }

  workspacePanel(bounds, title, system) {
    return this.#paintWorkspace(this, bounds, "panel", { strings: [title] }, system);
  }
  workspaceHeading(bounds, heading, system) {
    this.#paintWorkspace(this, bounds, "heading", workspaceHeading(heading), system);
  }
  workspaceRow(bounds, row, system) {
    return this.#paintWorkspace(this, bounds, "row", workspaceRow(row), system);
  }
  workspaceStatus(bounds, facts, system) {
    return this.#paintWorkspace(this, bounds, "status", workspaceStatus(facts), system);
  }
  #paintWorkspace(parent, bounds, kind, args, config) {
    const system = this.designSystem(config);
    const area = cellRect(parent, bounds);
    this.#open();
    const frame = workspaceFrame(system, area, args);
    const { box, system: ptr, options, data, out } = frame;
    let result;
    if (kind === "panel") {
      const text = data.getUint32(options, true), len = data.getUint32(options + 4, true);
      if (!this.#wasm.tidal_workspace_panel(this.#ptr, box, ptr, text, len, out))
        throw new RangeError("Invalid workspace panel title");
      result = readRect(data, out);
    } else if (kind === "heading") {
      if (!this.#wasm.tidal_workspace_heading(this.#ptr, box, ptr, options))
        throw new RangeError("Invalid workspace heading");
    } else if (kind === "status") {
      result = runWorkspaceStatus(frame, this.#ptr, args.status.length);
    } else {
      result = runWorkspaceRow(frame, this.#ptr);
    }
    this.#coverEditor(area.x, area.y, area.width, kind === "panel" ? area.height : Math.min(area.height, 1));
    return result;
  }

  oklchFromRGB(color) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_oklch_from_rgb) throw new Error("oklchFromRGB requires a matching tidal.wasm");
    const ptr = Math.ceil(this.#words(7) / 8) * 8;
    if (!w.tidal_oklch_from_rgb(rgb(color), ptr)) throw new Error("Tidal OKLCH conversion failed");
    const out = new DataView(w.memory.buffer, ptr, 24);
    return { l: out.getFloat64(0, true), c: out.getFloat64(8, true), h: out.getFloat64(16, true) };
  }

  oklchToRGB({ l, c, h }) {
    this.#open();
    if (!this.#wasm.tidal_oklch_to_rgb) throw new Error("oklchToRGB requires a matching tidal.wasm");
    return this.#wasm.tidal_oklch_to_rgb(oklchNumber(l), oklchNumber(c), oklchNumber(h));
  }

  oklchInGamut({ l, c, h }) {
    this.#open();
    if (!this.#wasm.tidal_oklch_in_gamut) throw new Error("oklchInGamut requires a matching tidal.wasm");
    return !!this.#wasm.tidal_oklch_in_gamut(oklchNumber(l), oklchNumber(c), oklchNumber(h));
  }

  oklchMaxChroma(l, h) {
    this.#open();
    if (!this.#wasm.tidal_oklch_max_chroma) throw new Error("oklchMaxChroma requires a matching tidal.wasm");
    return this.#wasm.tidal_oklch_max_chroma(oklchNumber(l), oklchNumber(h));
  }

  indexedColor(color) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_indexed_color) throw new Error("indexedColor requires a matching tidal.wasm");
    const ptr = this.#words(2);
    if (!w.tidal_indexed_color(rgb(color), ptr)) throw new Error("Tidal indexed color lookup failed");
    const out = new DataView(w.memory.buffer, ptr, 8);
    return { index: out.getUint32(0, true), color: out.getUint32(4, true) };
  }

  contrastRatio(a, b, mode = this.#mode) {
    this.#open();
    if (!this.#wasm.tidal_contrast_ratio) throw new Error("contrastRatio requires a matching tidal.wasm");
    return this.#wasm.tidal_contrast_ratio(rgb(a), rgb(b), colorMode(mode)) || null;
  }

  ink(bg, dark = 0, light = 0xffffff, mode = this.#mode) {
    this.#open();
    if (!this.#wasm.tidal_color_ink) throw new Error("ink requires a matching tidal.wasm");
    return this.#wasm.tidal_color_ink(rgb(bg), rgb(dark), rgb(light), colorMode(mode));
  }

  colorScale(stops, size) {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_color_scale) throw new Error("colorScale requires a matching tidal.wasm");
    if (!Array.isArray(stops) && !(stops instanceof Uint32Array))
      throw new TypeError("Expected an array of RGB stops");
    const count = uint(stops.length, "stop count", 256);
    if (!count || !uint(size, "size", 65536)) throw new RangeError("Expected nonempty stops and scale");
    // Read user values before borrowing memory. Return an independent palette.
    const colors = Array.from({ length: count }, (_, i) => rgb(stops[i]));
    this.#open();
    const ptr = this.#words(count + size), out = ptr + 4 * count;
    const inputs = new DataView(w.memory.buffer, ptr, 4 * count);
    colors.forEach((color, i) => inputs.setUint32(4 * i, color, true));
    if (!w.tidal_color_scale(ptr, count, out, size)) throw new Error("Tidal color scale failed");
    const samples = new DataView(w.memory.buffer, out, 4 * size);
    const palette = new Uint32Array(size);
    for (let i = 0; i < size; i++) palette[i] = samples.getUint32(4 * i, true);
    return palette;
  }

  invalidate() {
    this.#open();
    this.#wasm.tidal_invalidate(this.#ptr);
  }

  /** Plain cell preview. Does not commit a diff. */
  snapshot() {
    this.#open();
    const w = this.#wasm;
    if (!w.tidal_snapshot) throw new Error("snapshot requires Tidal Wasm 1.2.0 or later");
    // Up to ten UTF-8 scalars per cell plus row separators. With enough
    // space, the core can encode immediately without a separate length pass.
    const limit = this.#width * this.#height * 40 + this.#height - 1;
    if (limit <= MAX) this.#reserve(limit);
    return this.#readSnapshot((out, capacity) => w.tidal_snapshot(this.#ptr, out, capacity), limit);
  }

  /** Standalone SVG in the current output mode, with optional vector Braille. */
  snapshotSvg(options = {}) {
    if (!options || typeof options !== "object" || Array.isArray(options))
      throw new TypeError("Expected SVG snapshot options");
    const { vectorDots = false } = options;
    if (typeof vectorDots !== "boolean") throw new TypeError("Expected boolean vectorDots");
    this.#open();
    if (!this.supportsSnapshotSvg) throw new Error("snapshotSvg requires a matching tidal.wasm with tidal_snapshot_svg");
    const w = this.#wasm;
    return this.#readSnapshot((out, capacity) => w.tidal_snapshot_svg(this.#ptr, Number(vectorDots), out, capacity),
      64 * 1024 * 1024, "Tidal SVG snapshot failed (64 MiB maximum)");
  }

  #readSnapshot(copy, limit, failure = "Tidal snapshot failed") {
    const w = this.#wasm;
    const n = copy(this.#scratch, this.#capacity) >>> 0;
    if (n > limit) throw new Error(failure);
    if (!n) return "";
    if (n <= this.#capacity)
      return snapshotDecoder.decode(new Uint8Array(w.memory.buffer, this.#scratch, n));

    // A short destination is untouched. Retry at the exact size, retaining
    // only small allocations even after an unusually large frame.
    const keep = n <= MAX && this.#reserve(n);
    const ptr = keep ? this.#scratch : w.tidal_alloc(n) >>> 0;
    if (!ptr) throw new Error("Tidal snapshot allocation failed");
    try {
      const written = copy(ptr, n) >>> 0;
      if (written > limit) throw new Error(failure);
      if (written !== n) throw new Error("Tidal snapshot size changed");
      return snapshotDecoder.decode(new Uint8Array(w.memory.buffer, ptr, n));
    } finally {
      if (!keep) w.tidal_free(ptr, n);
    }
  }

  render(destination) {
    return this.#render(destination, false);
  }

  renderInline(destination) {
    return this.#render(destination, true);
  }

  renderLive(action = "update", options = {}) {
    const code = liveActions.indexOf(action);
    if (code < 0) throw new RangeError("Expected update, log, finish or clear");
    if (!options || typeof options !== "object" || Array.isArray(options))
      throw new TypeError("Expected live render options");
    const { plain = false, text = "" } = options;
    if (typeof plain !== "boolean") throw new TypeError("plain must be a boolean");
    if (typeof text !== "string") throw new TypeError("Expected log text");
    if (action !== "log" && text) throw new RangeError("Only log accepts text");
    this.#open();
    if (!this.supportsLive) throw new Error("renderLive requires a matching tidal.wasm");
    const length = text ? this.#encode(text) : 0;
    return this.#frame(this.#wasm.tidal_render_live(this.#ptr, code, Number(plain), this.#scratch, length));
  }

  #render(destination, relative) {
    this.#open();
    const render = relative ? this.#wasm.tidal_render_inline : this.#wasm.tidal_render;
    if (!render) throw new Error("Inline rendering requires a matching tidal.wasm");
    if (destination !== this.#destination) {
      if (destination !== undefined && typeof destination !== "symbol")
        throw new TypeError("Expected a symbol identifying the output destination");
      // One native diff baseline, even when a preview and a terminal take
      // turns. Retain a token only, never a canvas, window or output stream.
      this.invalidate();
      this.#destination = destination;
    }
    return this.#frame(render(this.#ptr));
  }

  #frame(result) {
    const length = result >>> 0;
    if (length === 0xffffffff) throw new Error("Tidal render failed");
    if (!length) return new Uint8Array(0);
    const ptr = this.#wasm.tidal_output(this.#ptr) >>> 0;
    if (!ptr) throw new Error("Missing Tidal frame");
    // stdout may retain this buffer across resize, render and destroy.
    return new Uint8Array(this.#wasm.memory.buffer, ptr, length).slice();
  }
}

const themePresets = ["default", "dusk", "highContrastDark", "highContrastLight", "paper", "harbor"];
const designRoles = ["text", "muted", "accent", "border", "surface", "control", "keycap", "selection", "progress"];
const systemConfig = new WeakMap();

function workspaceFrame(system, area, args) {
  const config = systemConfig.get(system);
  const wasm = inputCore(config.ui);
  if (!wasm) throw new Error("Tidal screen is closed");
  return { wasm, ...packWorkspace(config, wasm.memory, count => screenScratch(config.ui, count), area, args) };
}

function runWorkspaceRow({ wasm, system, box, options, out, data }, ctx) {
  if (!wasm.tidal_workspace_row(ctx, box, system, options, out))
    throw new RangeError("Invalid workspace row or UTF-8 match range");
  return { label: readRect(data, out), meta: readRect(data, out + 16),
    labelCells: data.getUint32(out + 32, true), clipped: !!data.getUint32(out + 36, true) };
}

function runWorkspaceStatus({ wasm, system, box, options, out }, ctx, count) {
  if (!wasm.tidal_workspace_status) throw new Error("workspaceStatus requires a matching tidal.wasm");
  if (!wasm.tidal_workspace_status(ctx, box, system, options, count, out))
    throw new RangeError("Expected visible, single-line workspace status text");
  const data = new DataView(wasm.memory.buffer, out, count * 20);
  const forms = ["hidden", "full", "short"];
  return Array.from({ length: count }, (_, i) => ({
    bounds: readRect(data, i * 20), form: forms[data.getUint32(i * 20 + 16, true)],
  }));
}

export class DesignSystem {
  constructor(token, ui, options) {
    if (token !== key) throw new TypeError("Use ui.designSystem(options)");
    const { header, patches, values } = prepareSystem(options, () => ui.themePreset("harbor"));
    systemConfig.set(this, { ui, header, patches });
    Object.assign(this, values);
    Object.freeze(this);
  }
  style(part, state = {}) {
    const id = designPart(part), bits = designState(state);
    const { wasm, system, data, out } = workspaceFrame(this);
    if (!wasm.tidal_system_style(system, id, bits, out)) throw new Error("Tidal system style failed");
    return { fg: data.getUint32(out, true), bg: data.getUint32(out + 4, true), attrs: data.getUint32(out + 8, true) };
  }
  spacing(width) {
    uint(width, "width", 8192);
    const { wasm, system, data, out } = workspaceFrame(this);
    if (!wasm.tidal_system_spacing(system, width, out)) throw new Error("Tidal system spacing failed");
    return { inset: data.getUint32(out, true), gap: data.getUint32(out + 4, true) };
  }
  split(area, options = {}) {
    const { wasm, system, box, options: args, data, out } =
      workspaceFrame(this, workspaceBounds(area), { words: workspaceOptions(options) });
    if (!wasm.tidal_workspace_split(box, system, args, out)) throw new RangeError("Invalid workspace split bounds");
    return { list: readRect(data, out), detail: data.getUint32(out + 32, true) ? readRect(data, out + 16) : null };
  }
  measureStatus(area, facts) {
    const args = workspaceStatus(facts);
    return runWorkspaceStatus(workspaceFrame(this, workspaceBounds(area), args), 0, args.status.length);
  }
  measureRow(area, row) {
    return runWorkspaceRow(workspaceFrame(this, workspaceBounds(area), workspaceRow(row)), 0);
  }
}

function readTheme(w, ptr) {
  const out = new DataView(w.memory.buffer, ptr, 24);
  return Object.freeze({
    bg: out.getUint32(0, true), fg: out.getUint32(4, true), muted: out.getUint32(8, true),
    edge: out.getUint32(12, true), accent: out.getUint32(16, true), surface: out.getUint32(20, true),
    attrs: 0,
  });
}

// Use the exact decoded key, including reported case and every modifier.
function shortcutChord(key) {
  if (!key || typeof key !== "object" || Array.isArray(key)) return;
  const { code, text = "", ctrl = false, alt = false, shift = false } = key;
  const index = codes.indexOf(code);
  if (index < 0 || typeof text !== "string" || typeof ctrl !== "boolean" ||
      typeof alt !== "boolean" || typeof shift !== "boolean") return;
  const cp = text.codePointAt(0) ?? 0;
  if (code === "char" ? text.length !== (cp > 0xffff ? 2 : 1) : text !== "") return;
  return [index, cp, Number(ctrl) | (Number(alt) << 1) | (Number(shift) << 2)];
}

// No reference to the originating screen or the caller's mutable entries.
// Pointer targets belong to each draw, while keys are independent of width.
function shortcutTable(hints, disabled, actions, keys) {
  return Object.freeze({
    hints, disabled,
    matchUnhandled(event) {
      if (event?.type !== "key") return null;
      const chord = shortcutChord(event);
      return chord ? keys.get(chord.join(":")) ?? null : null;
    },
    draw(area, options = {}) {
      if (!options || typeof options !== "object" || Array.isArray(options))
        throw new TypeError("Expected hint bar options");
      if (options.disabled !== undefined) throw new TypeError("Set disabled on the shortcut entries");
      const bar = area.hintBar(hints, { ...options, disabled });
      const visible = bar.slots.map(({ bounds, disabled }, i) =>
        bounds.width && bounds.height && !disabled ? actions[i] : null);
      bar.actionAt = index => Number.isInteger(index) && index >= 0 && index < visible.length ? visible[index] : null;
      return bar;
    },
  });
}

class HintLayout {
  constructor(data, count, shown) {
    this.shown = shown;
    this.width = 0;
    this.spans = [];
    let left;
    for (let i = 0; i < count * 12; i += 12) {
      const x = data.getUint32(i, true), width = data.getUint32(i + 4, true);
      this.spans.push({ x, width, compact: !!data.getUint32(i + 8, true) });
      if (width) this.width = x + width - (left ??= x);
    }
  }
  hit(column) {
    if (!Number.isInteger(column)) return null;
    const i = this.spans.findIndex(s => column >= s.x && column < s.x + s.width);
    return i < 0 ? null : i;
  }
}

// Resolve nested coordinates once. Every operation still clips to the live
// screen, so a borrowed pane can safely outlive a terminal shrink.
function cellRect(parent, { x = 0, y = 0, width = parent.width, height = parent.height } = {}) {
  const left = Math.min(uint(x, "x"), parent.width);
  const top = Math.min(uint(y, "y"), parent.height);
  return {
    x: left + (parent instanceof Region ? parent.x : 0),
    y: top + (parent instanceof Region ? parent.y : 0),
    width: Math.min(uint(width, "width"), parent.width - left),
    height: Math.min(uint(height, "height"), parent.height - top),
  };
}

// Read user options before borrowing any pointers. The area may have
// resized, or even closed, while evaluating a property.
function restyleCells(ui, area, { x, y, width, height, fg, bg, opacity = 255, add = 0, remove = 0 } = {}) {
  const wasm = inputCore(ui);
  if (!wasm) throw new Error("Tidal screen is closed");
  if (!wasm.tidal_restyle) throw new Error("restyle requires a matching tidal.wasm");
  const r = cellRect(area, { x, y, width, height });
  const ink = fg === undefined ? 0xffffffff : rgb(fg);
  const paper = bg === undefined ? 0xffffffff : rgb(bg);
  uint(opacity, "opacity", 255);
  flags(add);
  flags(remove);
  if (!r.width || !r.height) return;
  const ptr = screenScratch(ui, 4);
  writeWords(new DataView(wasm.memory.buffer), ptr, [r.x, r.y, r.width, r.height]);
  if (!wasm.tidal_restyle(inputContext(ui), ptr, ink, paper, opacity, add, remove))
    throw new Error("Tidal restyle failed");
}

const screenRGB = Tidal.prototype.drawRGB;

export class Region {
  static { regionScreen = region => region.#ui; }
  #ui;
  #box;
  constructor(token, ui, box) {
    if (token !== key) throw new TypeError("Use ui.region(bounds)");
    this.#ui = ui;
    this.#box = box;
  }
  get x() { return this.#box.x; }
  get y() { return this.#box.y; }
  get width() { return Math.max(0, Math.min(this.#box.width, this.#ui.width - this.x)); }
  get height() { return Math.max(0, Math.min(this.#box.height, this.#ui.height - this.y)); }
  get supportsDrawRGB() { return this.#ui.supportsDrawRGB; }
  get supportsRestyle() { return this.#ui.supportsRestyle; }
  get supportsHintBar() { return this.#ui.supportsHintBar; }
  get supportsHintGuide() { return this.#ui.supportsHintGuide; }
  get supportsDesign() { return this.#ui.supportsDesign; }
  get supportsWorkspace() { return this.#ui.supportsWorkspace; }
  designSystem(options) { return this.#ui.designSystem(options); }
  workspacePanel(bounds, title, system) {
    return paintWorkspace(this.#ui, this, bounds, "panel", { strings: [title] }, system);
  }
  workspaceHeading(bounds, heading, system) {
    paintWorkspace(this.#ui, this, bounds, "heading", workspaceHeading(heading), system);
  }
  workspaceStatus(bounds, facts, system) {
    return paintWorkspace(this.#ui, this, bounds, "status", workspaceStatus(facts), system);
  }
  workspaceRow(bounds, row, system) {
    return paintWorkspace(this.#ui, this, bounds, "row", workspaceRow(row), system);
  }
  get supportsLayers() { return this.#ui.supportsLayers; }
  captureLayer(bounds) { return this.#ui.captureLayer(cellRect(this, bounds)); }
  drawLayer(layer, options) { paintLayer(layer, this, options); }
  formRow(label, options) { return regionForm(this.#ui, this, label, options); }
  measureFormRow(width, height, label, options) { return this.#ui.measureFormRow(width, height, label, options); }
  hintBar(items, options) { return regionHintBar(this.#ui, this, items, options); }
  measureHintBar(width, height, items, options) { return this.#ui.measureHintBar(width, height, items, options); }
  hintGuide(items, options) { return regionHintGuide(this.#ui, this, items, options); }
  measureHintGuide(width, height, items, options) { return this.#ui.measureHintGuide(width, height, items, options); }
  themePreset(name) { return this.#ui.themePreset(name); }
  designStyle(role, options) { return this.#ui.designStyle(role, options); }
  hints(items, options) { return regionHints(this.#ui, this, items, options); }
  measureHints(width, items, options) { return this.#ui.measureHints(width, items, options); }
  restyle(options) { restyleCells(this.#ui, this, options); }
  region(bounds) { return new Region(key, this.#ui, cellRect(this, bounds)); }
  measure(value) { return this.#ui.measure(value); }
  graphemes(value) { return this.#ui.graphemes(value); }
  fitText(value, limit = this.width, options) { return this.#ui.fitText(value, limit, options); }
  fittedWidth(value, limit = this.width) { return this.#ui.fittedWidth(value, limit); }
  paneMap(width, height, bounds) { return this.#ui.paneMap(width, height, cellRect(this, imageBounds(bounds))); }
  scale(...args) { return this.#ui.scale(...args); }
  trace(values, options) { return drawTrace(this.#ui, this, values, options); }
  colorScale(stops, size) { return this.#ui.colorScale(stops, size); }
  themeFromColors(options) { return this.#ui.themeFromColors(options); }
  oklchFromRGB(color) { return this.#ui.oklchFromRGB(color); }
  oklchToRGB(color) { return this.#ui.oklchToRGB(color); }
  oklchInGamut(color) { return this.#ui.oklchInGamut(color); }
  oklchMaxChroma(l, h) { return this.#ui.oklchMaxChroma(l, h); }
  indexedColor(color) { return this.#ui.indexedColor(color); }
  contrastRatio(a, b, mode) { return this.#ui.contrastRatio(a, b, mode); }
  ink(bg, dark, light, mode) { return this.#ui.ink(bg, dark, light, mode); }
  wrappedHeight(value, width = this.width, options) { return this.#ui.wrappedHeight(value, width, options); }
  wrappedText(value, options = {}) {
    return this.#ui.wrappedText(value, { ...options, ...cellRect(this, options) });
  }
  drawExcerpt(label, hit, options = {}) {
    const { fg, bg, attrs, highlight } = options;
    return this.#ui.drawExcerpt(label, hit, { fg, bg, attrs, highlight, ...cellRect(this, options) });
  }
  excerpt(label, hit, limit = this.width) { return this.#ui.excerpt(label, hit, limit); }
  find(label, query) { return this.#ui.find(label, query); }
  get supportsIndexedAnsiLine() { return this.#ui.supportsIndexedAnsiLine; }
  indexAnsiLine(value, options) { return this.#ui.indexAnsiLine(value, options); }
  ansiWidth(value, options) { return this.#ui.ansiWidth(value, options); }
  ansiLine(x, y, value, { maxWidth = this.width, ...options } = {}) {
    const r = cellRect(this, { x, y, width: maxWidth, height: 1 });
    return this.#ui.ansiLine(r.x, r.y, value, { ...options, maxWidth: r.height ? r.width : 0 });
  }
  #contains(x, y) {
    return Number.isInteger(x) && Number.isInteger(y) &&
      x >= 0 && x < this.width && y >= 0 && y < this.height;
  }
  cellAt(x, y) {
    return this.#contains(x, y) ? this.#ui.cellAt(this.x + x, this.y + y) : null;
  }
  get textCursor() {
    const c = this.#ui.textCursor;
    if (!c || !this.#contains(c.x - this.x, c.y - this.y)) return null;
    return { x: c.x - this.x, y: c.y - this.y };
  }
  setTextCursor(x, y) {
    if (!this.#contains(x, y)) throw new RangeError("Text cursor outside region");
    this.#ui.setTextCursor(this.x + x, this.y + y);
  }
  clearTextCursor() {
    if (this.textCursor) this.#ui.clearTextCursor();
  }
  _editorCursor(owner, x, y) {
    if (x === undefined) this.#ui._editorCursor(owner);
    else if (this.#contains(x, y)) this.#ui._editorCursor(owner, this.x + x, this.y + y);
  }
  clear(bg = BG) {
    this.#ui.fill(this.x, this.y, this.width, this.height, " ", { fg: 0xffffff, bg });
    if (inputCore(this.#ui).tidal_text_cursor) this.clearTextCursor();
  }
  fill(x, y, width, height, ch, style) {
    const r = cellRect(this, { x, y, width, height });
    this.#ui.fill(r.x, r.y, r.width, r.height, ch, style);
  }
  text(x, y, value, { maxWidth = this.width, ...style } = {}) {
    const r = cellRect(this, { x, y, width: maxWidth, height: 1 });
    return this.#ui.text(r.x, r.y, value, { ...style, maxWidth: r.height ? r.width : 0 });
  }
  panel(x, y, width, height, colors) {
    const r = cellRect(this, { x, y, width, height });
    this.#ui.panel(r.x, r.y, r.width, r.height, colors);
  }
  progress(x, y, width, value, colors) {
    const r = cellRect(this, { x, y, width, height: 1 });
    this.#ui.progress(r.x, r.y, r.height ? r.width : 0, value, colors);
  }
  line(x0, y0, x1, y1, fg) {
    uint(x0, "x0"); uint(y0, "y0"); uint(x1, "x1"); uint(y1, "y1");
    const right = this.width * 2 - 1, bottom = this.height * 4 - 1;
    if (Math.min(x0, x1) > right || Math.min(y0, y1) > bottom) return;
    // Clip the segment in Braille dots. Clamping each endpoint separately
    // would turn an entirely off-screen line into a mark in the corner.
    let start = 0, end = 1;
    if (x0 > right) start = (x0 - right) / (x0 - x1);
    if (y0 > bottom) start = Math.max(start, (y0 - bottom) / (y0 - y1));
    if (x1 > right) end = (right - x0) / (x1 - x0);
    if (y1 > bottom) end = Math.min(end, (bottom - y0) / (y1 - y0));
    if (start > end) return;
    const x = t => 2 * this.x + Math.round(x0 + t * (x1 - x0));
    const y = t => 4 * this.y + Math.round(y0 + t * (y1 - y0));
    this.#ui.line(x(start), y(start), x(end), y(end), fg);
  }
  drawRGB(width, height, bytes, options = {}) {
    screenRGB.call(this.#ui, width, height, bytes, { ...options, ...cellRect(this, options) });
  }
  measureImage(bounds) { return this.#ui.measureImage(cellRect(this, imageBounds(bounds))); }
  // Tree layout stays on the original grid. Painter bounds, focus and
  // inspection results all retain their usual absolute screen coordinates.
  draw(node, options = {}) {
    this.#ui.draw(node, { ...options, ...cellRect(this, options) });
  }
  inspect(node, options = {}) {
    return this.#ui.inspect(node, { ...options, ...cellRect(this, options) });
  }
}

const LABEL_BYTES = 64 * MAX, QUERY_BYTES = 512;
const SEARCH_HEADER = QUERY_BYTES + 8; // Query followed by two aligned hit offsets.
const littleEndian = new Uint8Array(Uint32Array.of(1).buffer)[0] === 1;

function searchSize(value, limit) {
  if (typeof value !== "string" && !(value instanceof Uint8Array))
    throw new TypeError("Expected a string or UTF-8 bytes");
  if (value.length > limit) throw new RangeError("Search byte limit exceeded");
  if (typeof value !== "string") return value.length;
  if (/[\ud800-\udfff]/u.test(value)) throw new RangeError("Invalid Unicode text");
  return Math.min(limit, value.length * 3);
}

function writeSearch(bytes, at, value, limit) {
  const target = bytes.subarray(at, at + limit);
  if (typeof value !== "string") {
    target.set(value);
    return value.length;
  }
  const { read, written } = encoder.encodeInto(value, target);
  if (read !== value.length) throw new RangeError("Search byte limit exceeded");
  return written;
}

function searchHit(w, bytes, scratch, label, length, query) {
  const n = writeSearch(bytes, scratch, query, searchSize(query, QUERY_BYTES));
  const out = scratch + QUERY_BYTES;
  return readHit(w, out, w.tidal_find(label, length, scratch, n, out));
}

function readExcerpt(buffer, out, source) {
  const data = new DataView(buffer, out, 40);
  const start = data.getUint32(0, true), end = data.getUint32(4, true);
  const hitStart = data.getUint32(8, true), hitEnd = data.getUint32(12, true);
  const highlightStart = data.getUint32(16, true), highlightEnd = data.getUint32(20, true);
  const cells = data.getUint32(24, true);
  const leading = !!data.getUint32(28, true), trailing = !!data.getUint32(32, true);
  const fullHit = !!data.getUint32(36, true);
  const before = snapshotDecoder.decode(source.subarray(start, hitStart));
  const match = snapshotDecoder.decode(source.subarray(hitStart, hitEnd));
  const after = snapshotDecoder.decode(source.subarray(hitEnd, end));
  const line = (before + match + after).replace(/\r\n?|\n/g, "↵").replace(/\t/g, "⇥");
  const text = (leading ? "…" : "") + line + (trailing ? "…" : "");
  return { start, end, hitStart, hitEnd, highlightStart, highlightEnd, cells,
    leading, trailing, fullHit, before, match, after, text };
}

function readHit(w, out, result) {
  if (result === -1) throw new RangeError("Invalid UTF-8 query");
  if (!result) return null;
  const hit = new DataView(w.memory.buffer, out, 8);
  return { start: hit.getUint32(0, true), end: hit.getUint32(4, true) };
}

// The immutable line and its checkpoints stay in the screen's Wasm instance.
// Public positions are terminal columns, including tabs and wide glyphs.
export class IndexedAnsiLine {
  #owner;
  #ptr;
  #width;

  constructor(token, owner, input, length, tabStop) {
    if (token !== key) throw new TypeError("Use ui.indexAnsiLine(value)");
    const { wasm } = owner;
    this.#ptr = wasm.tidal_ansi_index_create(input, length, tabStop) >>> 0;
    if (!this.#ptr) throw new Error("Cannot create indexed ANSI line");
    this.#width = wasm.tidal_ansi_index_width(this.#ptr);
    if (this.#width === -1) {
      wasm.tidal_ansi_index_destroy(this.#ptr);
      throw new Error("Cannot measure indexed ANSI line");
    }
    this.#owner = owner;
    owner.owned.add(this.#release);
  }

  #release = () => {
    if (!this.#owner) return;
    this.#owner.owned.delete(this.#release);
    this.#owner.wasm.tidal_ansi_index_destroy(this.#ptr);
    this.#owner = undefined;
    this.#ptr = 0;
  };
  destroy() { this.#release(); }
  #open() {
    if (!this.#owner) throw new Error("IndexedAnsiLine is closed");
    return this.#owner;
  }

  get width() { this.#open(); return this.#width; }

  find(query, options = {}) {
    const { caseSensitive = false, backward = false } = ansiOptions(options);
    if (typeof caseSensitive !== "boolean" || typeof backward !== "boolean")
      throw new TypeError("Expected boolean caseSensitive and backward");
    const { wasm, scratch } = this.#open();
    if ((caseSensitive || backward) && !wasm.tidal_ansi_index_find_ex)
      throw new Error("IndexedAnsiLine.find with caseSensitive or backward requires a matching tidal.wasm");
    const limit = searchSize(query, QUERY_BYTES);
    const ptr = scratch(SEARCH_HEADER / 4);
    const n = writeSearch(new Uint8Array(wasm.memory.buffer), ptr, query, limit);
    const out = ptr + QUERY_BYTES;
    this.#open();
    const flags = (backward ? 1 : 0) | (caseSensitive ? 0 : 2);
    return readHit(wasm, out, wasm.tidal_ansi_index_find_ex
      ? wasm.tidal_ansi_index_find_ex(this.#ptr, ptr, n, flags, out)
      : wasm.tidal_ansi_index_find(this.#ptr, ptr, n, out));
  }

  draw(area, options = {}) {
    const { x, y, width, height, maxWidth, style, fg = style?.fg ?? FG,
      bg = style?.bg ?? BG, attrs = style?.attrs ?? 0, scroll = 0, colors = "all",
      ellipsis = false, highlight, tabStop } = ansiOptions(options);
    if (tabStop !== undefined) throw new TypeError("Set tabStop when indexing the ANSI line");
    if (typeof ellipsis !== "boolean") throw new TypeError("Expected boolean ellipsis");
    const mode = ansiColors(colors);
    rgb(fg); rgb(bg); flags(attrs);
    uint(scroll, "scroll", 0xffffffff);
    let mark;
    if (highlight != null) {
      const { start, end, fg: ink = bg, bg: paper = fg, attrs: bits = 0 } = highlight;
      mark = [uint(start, "start", this.#width), uint(end, "end", this.#width), rgb(ink), rgb(paper), flags(bits)];
      if (start > end) throw new RangeError("Invalid ANSI highlight range");
    }
    const owner = this.#open();
    const r = owner.bounds(area, { x, y, width, height });
    const cells = Math.min(r.height ? r.width : 0, maxWidth === undefined ? r.width : uint(maxWidth, "maxWidth"));
    this.#open();
    const ptr = mark ? owner.words(mark) : 0;
    const n = owner.wasm.tidal_ansi_index_draw(owner.ctx, this.#ptr, r.x, r.y, cells,
      fg, bg, attrs, scroll, mode, Number(ellipsis), ptr);
    if (n === -1) throw new RangeError("Invalid indexed ANSI line draw");
    owner.coverEditor(r.x, r.y, n, 1);
    return n;
  }
}

const docOps = ["create", "destroy", "data", "rows", "reflow", "row", "locate", "hit",
  "set_spans", "selection", "find", "draw"];

function docSpan(span, size, foreground = FG, background = BG) {
  const { start, end, fg = foreground, bg = background, attrs = 0, tag = 0 } = span;
  return [uint(start, "start", size), uint(end, "end", size), rgb(fg), rgb(bg), flags(attrs), uint(tag, "tag", 0xffffffff)];
}

// Layer handles never cross Wasm instances or escape through public fields.
let paintLayer;
export class Layer {
  #owner;
  #ptr;
  #bounds;

  static {
    paintLayer = (layer, area, options) => {
      if (!(layer instanceof Layer)) throw new TypeError("Expected a Layer");
      layer.#draw(area, options);
    };
  }

  constructor(token, owner, r) {
    if (token !== key) throw new TypeError("Use ui.captureLayer(bounds)");
    const { wasm } = owner;
    const ptr = owner.scratch(8);
    writeWords(new DataView(wasm.memory.buffer), ptr, [r.x, r.y, r.width, r.height]);
    this.#ptr = wasm.tidal_layer_capture(owner.ctx, ptr, ptr + 16) >>> 0;
    if (!this.#ptr) throw new Error("Cannot capture layer. Check for pending images or insufficient memory.");
    // Capturing a large rectangle can grow memory.
    const out = new DataView(wasm.memory.buffer, ptr + 16, 16);
    this.#bounds = Object.freeze({ x: out.getUint32(0, true), y: out.getUint32(4, true),
      width: out.getUint32(8, true), height: out.getUint32(12, true) });
    this.#owner = owner;
    owner.owned.add(this.#release);
  }

  #release = () => {
    const owner = this.#owner;
    if (!owner) return;
    this.#owner = undefined;
    owner.owned.delete(this.#release);
    owner.wasm.tidal_layer_destroy(this.#ptr);
    this.#ptr = 0;
  };
  destroy() { this.#release(); }

  #open() {
    if (!this.#owner) throw new Error("Layer is closed");
    return this.#owner;
  }
  get bounds() { this.#open(); return this.#bounds; }
  get width() { return this.bounds.width; }
  get height() { return this.bounds.height; }

  #draw(area, { x, y, width, height, sourceX = 0, sourceY = 0, skipSpaces = false } = {}) {
    uint(sourceX, "sourceX", 0xffffffff);
    uint(sourceY, "sourceY", 0xffffffff);
    if (typeof skipSpaces !== "boolean") throw new TypeError("Expected boolean skipSpaces");
    const owner = this.#open();
    const r = owner.bounds(area, { x, y, width, height });
    this.#open();
    const ptr = owner.words([r.x, r.y, r.width, r.height]);
    if (!owner.wasm.tidal_layer_draw(this.#ptr, owner.ctx, ptr, sourceX, sourceY, Number(skipSpaces)))
      throw new Error("Tidal layer draw failed");
  }
}

/** Indexed immutable UTF-8. Drawing and reflow share the screen's Wasm instance. */
export class TextDocument {
  #owner;
  #ptr;
  #size;
  #width;
  #wrap;

  constructor(token, owner, input, size, width, wrap) {
    if (token !== key) throw new TypeError("Use ui.document(text, width)");
    const { wasm } = owner;
    if (docOps.some(op => typeof wasm["tidal_document_" + op] !== "function"))
      throw new Error("TextDocument requires a matching tidal.wasm");
    this.#ptr = wasm.tidal_document_create(input, size, uint(width, "width", 8192), wrapMode(wrap)) >>> 0;
    if (!this.#ptr) throw new Error("Could not create TextDocument. Check memory and use a matching tidal.wasm.");
    this.#owner = owner;
    this.#size = size;
    this.#width = width;
    this.#wrap = wrap;
    owner.owned.add(this.#release);
  }

  #release = () => {
    if (!this.#owner) return;
    this.#owner.owned.delete(this.#release);
    this.#owner.wasm.tidal_document_destroy(this.#ptr);
    this.#owner = undefined;
    this.#ptr = 0;
  };
  destroy() { this.#release(); }
  #open() {
    if (!this.#owner) throw new Error("TextDocument is closed");
    return this.#owner;
  }

  get byteLength() { this.#open(); return this.#size; }
  get width() { this.#open(); return this.#width; }
  get wrap() { this.#open(); return this.#wrap; }
  get text() { return this.#slice(0, this.#size); }
  get rows() {
    const count = this.#open().wasm.tidal_document_rows(this.#ptr);
    if (count === -1) throw new Error("Cannot read document rows");
    return count;
  }
  reflow(width, { wrap = this.#wrap } = {}) {
    const { wasm } = this.#open();
    const count = wasm.tidal_document_reflow(this.#ptr, uint(width, "width", 8192), wrapMode(wrap));
    if (count === -1) throw new Error("Cannot reflow document. Check memory and use a matching tidal.wasm.");
    this.#width = width;
    this.#wrap = wrap;
    return count;
  }

  #query(op, ...args) {
    const { wasm, scratch } = this.#open();
    const ptr = scratch(3);
    const result = wasm["tidal_document_" + op](this.#ptr, ...args, ptr);
    if (!result && op !== "selection") return null;
    if (result !== 1) throw new RangeError("Expected a UTF-8 byte offset on a code point boundary");
    const out = new DataView(wasm.memory.buffer, ptr, 12);
    const start = out.getUint32(0, true), end = out.getUint32(4, true);
    if (op === "locate") return { row: start, column: end };
    if (op === "row") return { start, end, next: out.getUint32(8, true) };
    if (op === "hit") return { start, end, tag: out.getUint32(8, true) };
    return { start, end };
  }
  row(row) { return this.#query("row", uint(row, "row", 0xffffffff)); }
  locate(offset) { return this.#query("locate", uint(offset, "offset", this.#size)); }
  hit(column, row) {
    return this.#query("hit", uint(column, "column", 0xffffffff), uint(row, "row", 0xffffffff));
  }
  selection(anchor, cursor) { return this.#selection(anchor, cursor); }
  #selection(anchor, cursor) {
    return this.#query("selection", uint(anchor, "anchor", this.#size), uint(cursor, "cursor", this.#size));
  }
  #slice(start, end) {
    const { wasm } = this.#open();
    if (start === end) return "";
    const ptr = wasm.tidal_document_data(this.#ptr) >>> 0;
    if (!ptr) throw new Error("Cannot read document text");
    return snapshotDecoder.decode(new Uint8Array(wasm.memory.buffer, ptr + start, end - start));
  }
  selectedText(anchor, cursor) {
    const { start, end } = this.#selection(anchor, cursor);
    return this.#slice(start, end);
  }

  setSpans(spans) {
    this.#open();
    if (!Array.isArray(spans)) throw new TypeError("Expected an array of document spans");
    const count = uint(spans.length, "span count", 65536);
    // Read user getters before touching shared scratch. A getter can draw,
    // grow memory or even destroy this screen.
    const packed = new Uint8Array(count * 24);
    const view = new DataView(packed.buffer);
    for (let i = 0; i < count; i++) writeWords(view, i * 24, docSpan(spans[i], this.#size));
    const { wasm, scratch } = this.#open();
    // Don't retain a 1.5 MiB maximum span table on every screen.
    const temporary = packed.length > MAX;
    const raw = temporary ? wasm.tidal_alloc(packed.length + 3) >>> 0 : scratch(count * 6);
    if (!raw) throw new Error("Cannot allocate document spans");
    const ptr = Math.ceil(raw / 4) * 4;
    try {
      new Uint8Array(wasm.memory.buffer, ptr, packed.length).set(packed);
      if (!wasm.tidal_document_set_spans(this.#ptr, ptr, count))
        throw new RangeError("Expected sorted, nonempty, non-overlapping UTF-8 spans");
    } finally {
      if (temporary) wasm.tidal_free(raw, packed.length + 3);
    }
  }

  find(query, { start = 0, limit = 4096 } = {}) {
    const { wasm, scratch } = this.#open();
    uint(start, "start", this.#size);
    uint(limit, "limit", 4096);
    if (typeof query !== "string") throw new TypeError("Expected a document search string");
    const n = searchSize(query, QUERY_BYTES);
    const ptr = scratch(QUERY_BYTES / 4 + 2 * limit);
    const length = writeSearch(new Uint8Array(wasm.memory.buffer), ptr, query, n);
    const out = ptr + QUERY_BYTES;
    const count = wasm.tidal_document_find(this.#ptr, ptr, length, start, out, limit);
    if (count === -1) throw new RangeError("Expected a UTF-8 search start on a code point boundary");
    const data = new DataView(wasm.memory.buffer, out, count * 8);
    const hits = [];
    for (let i = 0; i < count * 8; i += 8)
      hits.push({ start: data.getUint32(i, true), end: data.getUint32(i + 4, true) });
    return hits;
  }

  draw(area, { x, y, width, height, first = 0, style, fg = style?.fg ?? FG,
    bg = style?.bg ?? BG, attrs = style?.attrs ?? 0, highlight } = {}) {
    uint(first, "first", 0xffffffff);
    rgb(fg); rgb(bg); flags(attrs);
    const mark = highlight === undefined ? undefined : docSpan(highlight, this.#size, bg, fg);
    const owner = this.#open();
    const r = owner.bounds(area, { x, y, width, height });
    this.#open();
    const ptr = owner.scratch(10);
    const data = new DataView(owner.wasm.memory.buffer, ptr, 40);
    writeWords(data, 0, [r.x, r.y, r.width, r.height]);
    if (mark) writeWords(data, 16, mark);
    const rows = owner.wasm.tidal_document_draw(this.#ptr, owner.ctx, ptr, first, fg, bg, attrs, mark ? ptr + 16 : 0);
    if (rows === -1) throw new RangeError("Invalid document draw or highlight range");
    return rows;
  }
}

/** Packed UTF-8 labels. No screen, terminal or per-record Wasm calls. */
export class FilterIndex {
  #wasm;
  #bytes;
  #view;
  #data;
  #offsets;
  #used = 0;
  #count = 0;

  static async create(labels = [], wasm) {
    if (typeof labels === "string") throw new TypeError("Expected an iterable of labels");
    const w = await instantiateCore(wasm);
    if (!w.tidal_filter || !w.tidal_find) throw new Error("FilterIndex requires a matching tidal.wasm");
    const index = new FilterIndex(key, w);
    for (const label of labels) index.append(label);
    return index;
  }

  constructor(token, wasm) {
    if (token !== key) throw new TypeError("Use FilterIndex.create()");
    this.#wasm = wasm;
    this.#data = this.#offsets = wasm.memory.buffer.byteLength + SEARCH_HEADER;
    this.#reserve(0, 0, 0);
  }

  get length() { return this.#count; }

  #open() {
    if (!this.#wasm) throw new Error("Filter index is closed");
  }

  // This private instance calls only the allocation-free find/filter exports.
  // Own the pages after the initial memory, never mix with Zig's allocator:
  // [query + hit][label bytes][count + 1 LE offsets][temporary LE results].
  // Growing the byte area moves only offsets. Refresh views on every grow.
  #reserve(size, count, capacity) {
    const room = this.#offsets - this.#data;
    const next = size <= room ? this.#offsets :
      this.#data + Math.min(LABEL_BYTES, Math.max(1024, room * 2, Math.ceil(size / 4) * 4));
    const output = next + (count + 1) * 4;
    const end = output + capacity * 4;
    if (!this.#bytes || end > this.#bytes.length) {
      const { memory } = this.#wasm;
      memory.grow(Math.ceil((end - memory.buffer.byteLength) / 65536));
      this.#bytes = new Uint8Array(memory.buffer);
      this.#view = new DataView(memory.buffer);
    }
    if (next !== this.#offsets) {
      this.#bytes.copyWithin(next, this.#offsets, this.#offsets + (this.#count + 1) * 4);
      this.#offsets = next;
    }
    return output;
  }

  append(label) {
    this.#open();
    if (this.#count >= MAX) throw new RangeError("Too many filter labels");
    const limit = searchSize(label, LABEL_BYTES - this.#used);
    this.#reserve(this.#used + limit, this.#count + 1, 0);
    this.#used += writeSearch(this.#bytes, this.#data + this.#used, label, limit);
    this.#view.setUint32(this.#offsets + (this.#count + 1) * 4, this.#used, true);
    return this.#count++;
  }

  clear() {
    this.#open();
    this.#used = this.#count = 0;
  }

  find(row, query) {
    this.#open();
    if (!Number.isInteger(row) || row < 0 || row >= this.#count)
      throw new RangeError("Row outside filter index");
    const p = this.#offsets + row * 4;
    const from = this.#view.getUint32(p, true), to = this.#view.getUint32(p + 4, true);
    return searchHit(this.#wasm, this.#bytes, this.#data - SEARCH_HEADER,
      this.#data + from, to - from, query);
  }

  filter(query, first = 0) { return this.#run(query, first); }

  filterInto(query, output, first = 0) {
    if (!(output instanceof Uint32Array)) throw new TypeError("Expected a Uint32Array");
    return this.#run(query, first, output);
  }

  #run(query, first, output) {
    this.#open();
    if (!Number.isInteger(first) || first < 0 || first > this.#count)
      throw new RangeError("First row outside filter index");
    if (first && !this.#wasm.tidal_filter_from)
      throw new Error("Suffix filtering requires a matching tidal.wasm");
    const cap = Math.min(this.#count - first, output?.length ?? this.#count);
    const ptr = this.#reserve(this.#used, this.#count, cap);
    const q = this.#data - SEARCH_HEADER;
    const n = writeSearch(this.#bytes, q, query, searchSize(query, QUERY_BYTES));
    const total = first
      ? this.#wasm.tidal_filter_from(this.#data, this.#used, this.#offsets, this.#count,
        first, q, n, ptr, cap)
      : this.#wasm.tidal_filter(this.#data, this.#used, this.#offsets, this.#count,
        q, n, ptr, cap);
    if (total === -1) throw new RangeError("Invalid UTF-8 query");
    const count = Math.min(total, cap);
    const dest = output ?? new Uint32Array(count);
    if (littleEndian) Uint32Array.prototype.set.call(dest, new Uint32Array(this.#bytes.buffer, ptr, count));
    else for (let i = 0; i < count; i++) dest[i] = this.#view.getUint32(ptr + 4 * i, true);
    return output ? total : dest;
  }

  destroy() {
    this.#bytes = this.#view = this.#wasm = undefined;
    this.#used = this.#count = 0;
  }
}

// Layout: fixed sizes first, then divide remaining cells by flex weights.
// Text has intrinsic width in a row. Text and progress occupy one line in a column.
export const text = (value, options = {}) => ({ kind: "text", value, options });
export const progress = (value, options = {}) => ({ kind: "progress", value, options });
export const spacer = (flex = 1) => ({ kind: "spacer", options: { flex } });
export const row = (options, ...children) => ({ kind: "row", options, children });
export const column = (options, ...children) => ({ kind: "column", options, children });
export const box = (options, ...children) => ({ kind: "box", options, children });

// ABI event words are little-endian even on a big-endian host.
function eventWords(event) {
  const mods = (event.ctrl ? 1 : 0) | (event.alt ? 2 : 0) | (event.shift ? 4 : 0);
  switch (event.type) {
    case "key": return [1, codes.indexOf(event.code), event.text?.codePointAt(0) ?? 0, mods, 0, 0];
    case "mouse": return [2, buttons.indexOf(event.button), kinds.indexOf(event.kind), mods,
      uint(event.x, "x"), uint(event.y, "y")];
    case "focus": return [3, 0, event.focused ? 1 : 0, 0, 0, 0];
    case "paste": return [4, 0, 0, 0, 0, 0];
    default: throw new TypeError("Unknown input event");
  }
}

// Encode immutable controls once, without binding them to one Wasm instance.
let curveBytes;
export class Bezier {
  #bytes = new Uint8Array(32);
  static { curveBytes = curve => curve.#bytes; }

  constructor(x1, y1, x2, y2) {
    if (!Number.isFinite(x1) || x1 < 0 || x1 > 1 || !Number.isFinite(x2) || x2 < 0 || x2 > 1 ||
        !Number.isFinite(y1) || Math.abs(y1) > 65536 || !Number.isFinite(y2) || Math.abs(y2) > 65536)
      throw new RangeError("Invalid Bezier timing controls");
    this.x1 = x1;
    this.y1 = y1;
    this.x2 = x2;
    this.y2 = y2;
    const data = new DataView(this.#bytes.buffer);
    data.setFloat64(0, x1, true);
    data.setFloat64(8, y1, true);
    data.setFloat64(16, x2, true);
    data.setFloat64(24, y2, true);
    Object.freeze(this);
  }

  static linear = new Bezier(0, 0, 1, 1);
  static ease = new Bezier(0.25, 0.1, 0.25, 1);
  static easeIn = new Bezier(0.42, 0, 1, 1);
  static easeOut = new Bezier(0, 0, 0.58, 1);
  static easeInOut = new Bezier(0.42, 0, 0.58, 1);
}
Object.freeze(Bezier);

// 64-byte state followed by a curve or sampled value. Align f64 storage.
function motionScratch(ui) {
  return Math.ceil(screenScratch(ui, 25) / 8) * 8;
}

export class Transition {
  #screen;
  #state = new Uint8Array(64);

  constructor(token, ui, initial) {
    if (token !== key) throw new TypeError("Use ui.transition(initial)");
    const w = inputCore(ui);
    if (!w?.tidal_transition_init || !w.tidal_transition_retarget || !w.tidal_transition_sample)
      throw new Error("Transition requires a matching tidal.wasm");
    const ptr = motionScratch(ui);
    if (!Number.isFinite(initial) || !w.tidal_transition_init(ptr, initial))
      throw new RangeError("Invalid initial transition value");
    this.#screen = ui;
    this.#state.set(new Uint8Array(w.memory.buffer, ptr, 64));
  }

  retarget(now, target, duration, curve = Bezier.ease) {
    const ptr = motionScratch(this.#screen), w = inputCore(this.#screen);
    const state = new Uint8Array(w.memory.buffer, ptr, 64);
    state.set(this.#state);
    new Uint8Array(w.memory.buffer, ptr + 64, 32).set(curveBytes(curve));
    if (!Number.isFinite(now) || !Number.isFinite(target) || !Number.isFinite(duration) ||
        !w.tidal_transition_retarget(ptr, now, target, duration, ptr + 64))
      throw new RangeError("Invalid transition time, target or duration");
    this.#state.set(state);
  }

  sample(now, reducedMotion = false) {
    if (typeof reducedMotion !== "boolean") throw new TypeError("Expected boolean reducedMotion");
    if (!Number.isFinite(now)) throw new RangeError("Invalid transition time");
    const ptr = motionScratch(this.#screen), w = inputCore(this.#screen);
    const state = new Uint8Array(w.memory.buffer, ptr, 64);
    state.set(this.#state);
    const active = w.tidal_transition_sample(ptr, now, reducedMotion, ptr + 64);
    if (active !== 0 && active !== 1) throw new RangeError("Invalid transition time");
    this.#state.set(state);
    return { value: new DataView(w.memory.buffer, ptr + 64, 8).getFloat64(0, true), active: !!active };
  }
}

// Pointer-aware controls add the optional absolute pixel record after the
// standard six event words. Resolve getters before borrowing Wasm scratch.
function pointerWords(input) {
  const words = eventWords(input);
  const pixel = input.type === "mouse" && input.pixel;
  if (pixel) words.push(...[pixel.x, pixel.y, pixel.cellWidth, pixel.cellHeight].map(n => uint(n, "pixel", 65535)));
  return words;
}

const paneModes = ["free", "inside", "clamp"];

/** Map a stretched raster to its final, clipped terminal rectangle. */
export class PaneMap {
  #screen;
  #revision;

  constructor(token, ui, area, width, height) {
    if (token !== key) throw new TypeError("Use ui.paneMap(width, height)");
    const w = inputCore(ui);
    if (!w?.tidal_pane_project || !w.tidal_pane_unproject || !w.tidal_pane_pointer)
      throw new Error("PaneMap requires a matching tidal.wasm");
    this.#screen = ui;
    this.#revision = inputRevision(ui);
    this.area = Object.freeze(area);
    this.width = width;
    this.height = height;
    Object.freeze(this);
  }

  #query(op, x, y, mode, words) {
    const m = paneModes.indexOf(mode);
    if (m < 0) throw new RangeError("Expected free, inside or clamp");
    if (!Number.isFinite(x) || !Number.isFinite(y) || Math.abs(x) > 2 ** 40 || Math.abs(y) > 2 ** 40)
      throw new RangeError("Invalid pane coordinates");
    // Map, six event words, four optional pixel words, aligned f64 pair.
    const ui = this.#screen, ptr = Math.ceil(screenScratch(ui, 21) / 8) * 8;
    const w = inputCore(ui), data = new DataView(w.memory.buffer, ptr, 80);
    const a = this.area;
    writeWords(data, 0, [a.x, a.y, a.width, a.height, this.width, this.height]);
    if (words) writeWords(data, 24, words);
    const ok = words ? w.tidal_pane_pointer(ptr, ptr + 24, words.length > 6 ? ptr + 48 : 0, m, ptr + 64)
      : op === "project" ? w.tidal_pane_project(ptr, x, y, ptr + 64)
      : w.tidal_pane_unproject(ptr, x, y, m, ptr + 64);
    if (!ok) return null;
    return { x: data.getFloat64(64, true), y: data.getFloat64(72, true) };
  }

  project(x, y) { return this.#query("project", x, y, "free"); }
  unproject(x, y, mode = "free") { return this.#query("unproject", x, y, mode); }
  pointer(event, mode = "inside") {
    const input = { ...event };
    if (input.type !== "mouse") throw new TypeError("Expected a mouse event");
    if (input.cancelled) return null;
    const words = pointerWords(input);
    if (inputRevision(this.#screen) !== this.#revision) return null;
    return this.#query("pointer", 0, 0, mode, words);
  }
}

const gestureEffects = ["ignored", "pressed", "dragged", "clicked", "released", "cancelled"];
const gestureOps = ["init", "sync", "event", "cancel"];

/** One target, including all presses of a multiple click. No timer or Wasm allocation is retained. */
export class Gesture {
  #screen;
  #revision;
  #state = new Uint8Array(80);
  #words = new DataView(this.#state.buffer);

  constructor(token, ui, repeatMs, slopPx) {
    if (token !== key) throw new TypeError("Use ui.gesture(options)");
    const w = inputCore(ui);
    if (gestureOps.some(op => !w?.["tidal_gesture_" + op]))
      throw new Error("Gesture requires a matching tidal.wasm");
    this.#screen = ui;
    this.#revision = inputRevision(ui);
    const ptr = screenScratch(ui, 20);
    if (!w.tidal_gesture_init(ptr, uint(repeatMs, "repeatMs", 0xffffffff), uint(slopPx, "slopPx", 65535)))
      throw new RangeError("Invalid gesture options");
    this.#accept(ptr, 0);
  }

  #current() { return !!inputCore(this.#screen) && this.#revision === inputRevision(this.#screen); }
  get held() { return this.#current() && !!this.#words.getUint32(24, true); }
  get dragging() { return this.#current() && !!this.#words.getUint32(28, true); }
  get clicks() { return this.#current() ? this.#words.getUint32(32, true) : 0; }

  #stage(words) {
    const ui = this.#screen, ptr = screenScratch(ui, 30), w = inputCore(ui);
    new Uint8Array(w.memory.buffer, ptr, 80).set(this.#state);
    if (words) writeWords(new DataView(w.memory.buffer, ptr + 80, 40), 0, words);
    return { w, ptr };
  }

  #accept(ptr, result) {
    if (!gestureEffects[result]) throw new RangeError("Invalid gesture input");
    this.#state.set(new Uint8Array(inputCore(this.#screen).memory.buffer, ptr, 80));
    return gestureEffects[result];
  }

  sync(area) {
    const ui = this.#screen;
    if (area !== ui && (!(area instanceof Region) || regionScreen(area) !== ui))
      throw new TypeError("Gesture requires its original screen or a region of it");
    const r = cellRect(area);
    const { w, ptr } = this.#stage([r.x, r.y, r.width, r.height]);
    // Resizing away and back also breaks the sequence, even if the box matches.
    const cancelled = this.#current() ? 0 : w.tidal_gesture_cancel(ptr);
    const result = this.#accept(ptr, w.tidal_gesture_sync(ptr, ptr + 80));
    this.#revision = inputRevision(ui);
    return cancelled ? "cancelled" : result;
  }

  cancel() {
    if (!inputCore(this.#screen)) return "ignored";
    const { w, ptr } = this.#stage();
    return this.#accept(ptr, w.tidal_gesture_cancel(ptr));
  }
  cancelPointer() { this.cancel(); }

  handle(event, nowMs) {
    const time = BigInt(uint(nowMs, "nowMs", Number.MAX_SAFE_INTEGER));
    const input = { ...event };
    if (input.type === "mouse" && input.cancelled) return this.cancel();
    const words = pointerWords(input);
    if (!this.#current()) return this.cancel();
    const { w, ptr } = this.#stage(words);
    return this.#accept(ptr, w.tidal_gesture_event(ptr, ptr + 80, words.length > 6 ? ptr + 104 : 0, time));
  }
}

const dragEffects = ["ignored", "preview", "changed", "cancelled"];
const sliderOps = ["init", "set", "sync", "draw", "event", "cancel"];

/** One step slider. All persistent state is local to JS. */
export class Slider {
  #screen;
  #revision;
  #state = new Uint8Array(48);
  #words = new DataView(this.#state.buffer);
  #committed;

  constructor(token, ui, maximum, value, page) {
    if (token !== key) throw new TypeError("Use ui.slider(maximum, value, page)");
    const w = inputCore(ui);
    if (sliderOps.some(op => !w?.["tidal_slider_" + op])) throw new Error("Slider requires a matching tidal.wasm");
    this.#screen = ui;
    this.#revision = inputRevision(ui);
    const ptr = screenScratch(ui, 12);
    if (!w.tidal_slider_init(ptr, uint(maximum, "maximum"), uint(value, "value"), uint(page, "page")))
      throw new RangeError("Invalid slider maximum, value or page");
    this.#accept(ptr, 0);
  }

  get maximum() { return this.#words.getUint32(16, true); }
  get value() { return this.dragging ? this.#words.getUint32(20, true) : this.#committed; }
  get page() { return this.#words.getUint32(24, true); }
  get fraction() { return this.value / this.maximum; }
  get dragging() {
    return !!this.#words.getUint32(32, true) && !!inputCore(this.#screen) && this.#revision === inputRevision(this.#screen);
  }

  #stage(words) {
    const ui = this.#screen, ptr = screenScratch(ui, 22);
    const w = inputCore(ui);
    new Uint8Array(w.memory.buffer, ptr, 48).set(this.#state);
    // Even a resize back to identical geometry interrupts a capture.
    if (this.#revision !== inputRevision(ui)) w.tidal_slider_cancel(ptr);
    if (words) writeWords(new DataView(w.memory.buffer, ptr + 48, 40), 0, words);
    return { w, ptr };
  }

  #accept(ptr, n, layout = false) {
    if (!dragEffects[n]) throw new RangeError("Invalid slider input");
    const ui = this.#screen;
    const interrupted = this.#words.getUint32(32, true) && this.#revision !== inputRevision(ui);
    this.#state.set(new Uint8Array(inputCore(ui).memory.buffer, ptr, 48));
    if (layout) this.#revision = inputRevision(ui);
    if (!this.dragging) this.#committed = this.#words.getUint32(20, true);
    return interrupted && !n ? "cancelled" : dragEffects[n];
  }

  set(value) {
    const { w, ptr } = this.#stage();
    if (!w.tidal_slider_set(ptr, uint(value, "value"))) throw new RangeError("Invalid slider value");
    this.#accept(ptr, 0);
  }

  #layout(area, options, axis, focused) {
    const ui = this.#screen;
    if (area !== ui && (!(area instanceof Region) || regionScreen(area) !== ui))
      throw new TypeError("Slider requires its original screen or a region of it");
    if (axis !== "columns" && axis !== "rows") throw new RangeError("Invalid slider axis");
    const colors = options && palette(defaultTheme, options.theme);
    const r = cellRect(area, options);
    const words = [r.x, r.y, r.width, r.height];
    if (colors) words.push(colors.bg, colors.fg, colors.muted, colors.edge, colors.accent, colors.surface);
    const { w, ptr } = this.#stage(words);
    const result = colors
      ? w.tidal_slider_draw(ptr, inputContext(ui), ptr + 48, axis === "rows", focused, ptr + 64)
      : w.tidal_slider_sync(ptr, ptr + 48, axis === "rows");
    return this.#accept(ptr, result, true);
  }

  sync(area, axis = "columns") { return this.#layout(area, undefined, axis); }
  draw(area, options = {}) {
    const { axis = "columns", focused = true } = options;
    if (typeof options !== "object" || Array.isArray(options)) throw new TypeError("Expected slider options");
    if (typeof focused !== "boolean") throw new TypeError("Expected boolean focused");
    return this.#layout(area, options, axis, focused);
  }
  cancel() {
    if (!this.#words.getUint32(32, true) || !inputCore(this.#screen)) return "ignored";
    const { w, ptr } = this.#stage();
    return this.#accept(ptr, w.tidal_slider_cancel(ptr));
  }
  cancelPointer() { this.cancel(); }
  handle(event) {
    const input = { ...event };
    if (input.type === "mouse" && input.cancelled) return this.cancel();
    const words = pointerWords(input);
    if (input.type === "mouse" && this.#revision !== inputRevision(this.#screen)) return this.cancel();
    const { w, ptr } = this.#stage(words);
    return this.#accept(ptr, w.tidal_slider_event(ptr, ptr + 48, words.length > 6 ? ptr + 72 : 0));
  }
}

const traceOps = ["draw", "hit", "band", "dot", "value"];
const brushOps = ["sync", "set", "event", "cancel"];
let stageBrush, acceptBrush;

function traceRange(range) {
  if (range === null) return [0, 0];
  const { first, end } = range;
  uint(first, "first", 0xffffffff);
  uint(end, "end", 0xffffffff);
  if (first > end) throw new RangeError("Expected first <= end");
  return [first, end];
}

function traceStyle(style) {
  if (!style || typeof style !== "object" || Array.isArray(style)) throw new TypeError("Expected a trace style");
  const { fg = ACCENT, bg = BG, attrs = 0 } = style;
  return [rgb(fg), rgb(bg), flags(attrs)];
}

function numericSamples(values, Type) {
  if (ArrayBuffer.isView(values) && (values instanceof Float32Array || values instanceof Type)) {
    const Source = values instanceof Float32Array ? Float32Array : Type;
    const count = uint(values.length, "samples", MAX);
    return new Source(values.buffer, values.byteOffset, count);
  }
  if (!Array.isArray(values)) throw new TypeError(Type === Float32Array
    ? "Expected number[] or Float32Array" : "Expected number[], Float32Array or Float64Array");
  // Resolve array getters before borrowing Wasm memory. Typed arrays avoid this copy.
  const samples = new Type(uint(values.length, "samples", MAX));
  for (let i = 0; i < samples.length; i++) {
    const value = values[i];
    if (typeof value !== "number") throw new TypeError("Expected numeric samples");
    samples[i] = value;
    if (Number.isFinite(value) && !Number.isFinite(samples[i])) throw new RangeError("Sample exceeds float32");
  }
  return samples;
}

function scaleInput(w, ptr, samples) {
  if (littleEndian) new Float64Array(w.memory.buffer, ptr, samples.length).set(samples);
  else {
    const view = new DataView(w.memory.buffer, ptr, samples.length * 8);
    for (let i = 0; i < samples.length; i++) view.setFloat64(8 * i, samples[i], true);
  }
}

function scaleOutput(w, ptr, count) {
  if (littleEndian) return new Float64Array(w.memory.buffer, ptr, count).slice();
  const output = new Float64Array(count), data = new DataView(w.memory.buffer, ptr, count * 8);
  for (let i = 0; i < count; i++) output[i] = data.getFloat64(i * 8, true);
  return output;
}

/** Pure axis geometry. Store only the 40-byte ABI record across calls. */
export class Scale {
  #screen;
  #state;
  constructor(token, ui, ptr) {
    if (token !== key) throw new TypeError("Use ui.scale(domainStart, domainEnd, rangeStart, rangeEnd)");
    this.#screen = ui;
    this.#state = new Uint8Array(inputCore(ui).memory.buffer, ptr, 40).slice();
    Object.freeze(this);
  }

  #stage(count, extra = 0) {
    // One aligned record followed by doubles. Amortize growth
    // above the screen's usual 1 MiB scratch buffer for streaming data.
    const capacity = count > MAX / 8 ? 2 ** Math.ceil(Math.log2(count)) : count;
    const ptr = Math.ceil(screenScratch(this.#screen, 11 + 2 * (capacity + extra)) / 8) * 8;
    new Uint8Array(inputCore(this.#screen).memory.buffer, ptr, 40).set(this.#state);
    return ptr;
  }

  #scalar(value, inverse) {
    if (typeof value !== "number") throw new TypeError("Expected a numeric scale input");
    const ptr = this.#stage(1), w = inputCore(this.#screen);
    const map = inverse ? w.tidal_scale_invert : w.tidal_scale_project;
    if (!map(ptr, value, ptr + 40)) return null;
    return new DataView(w.memory.buffer, ptr + 40, 8).getFloat64(0, true);
  }

  project(value) { return this.#scalar(value, false); }
  invert(position) { return this.#scalar(position, true); }

  ticks(capacity = 6) {
    const cap = Math.min(256, uint(capacity, "capacity", 0xffffffff));
    const ptr = this.#stage(cap), w = inputCore(this.#screen);
    const n = w.tidal_scale_ticks(ptr, ptr + 40, cap) >>> 0;
    if (n > cap) throw new Error("Scale tick generation failed");
    return scaleOutput(w, ptr + 40, n);
  }

  #many(values, inverse) {
    const samples = numericSamples(values, Float64Array), count = samples.length;
    const ptr = this.#stage(count), data = ptr + 40, w = inputCore(this.#screen);
    // The native map may overwrite its input. Only pass our private copy.
    scaleInput(w, data, samples);
    if (!w.tidal_scale_map(ptr, data, data, count, inverse)) throw new Error("Scale mapping failed");
    return scaleOutput(w, data, count);
  }

  projectMany(values) { return this.#many(values, 0); }
  invertMany(positions) { return this.#many(positions, 1); }

  nearest(xs, position) {
    if (typeof position !== "number") throw new TypeError("Expected a numeric position");
    const x = numericSamples(xs, Float64Array);
    const ptr = this.#stage(x.length), w = inputCore(this.#screen);
    if (!w.tidal_series_nearest) throw new Error("nearest requires a matching tidal.wasm");
    scaleInput(w, ptr + 40, x);
    const i = w.tidal_series_nearest(ptr, ptr + 40, x.length, position) >>> 0;
    if (i > x.length) throw new RangeError("Expected finite nondecreasing x values");
    return i === x.length ? null : i;
  }

  points(yScale, xs, ys) {
    if (!(yScale instanceof Scale) || yScale.#screen !== this.#screen)
      throw new TypeError("Expected a y scale from the same screen");
    const x = numericSamples(xs, Float64Array), y = numericSamples(ys, Float64Array);
    const count = x.length;
    if (y.length !== count) throw new RangeError("Expected equal x and y sample counts");
    // Reserve for typical terminal widths first. The API reports the full
    // point count, so a wider plot needs at most one retry after growth.
    let capacity = Math.min(count, 1024);
    for (let attempt = 0; attempt < 2; attempt++) {
      const ptr = this.#stage(count * 2, 5 + 3 * capacity), w = inputCore(this.#screen);
      if (!w.tidal_series_points) throw new Error("points requires a matching tidal.wasm");
      const xp = ptr + 80, yp = xp + 8 * count, out = yp + 8 * count;
      new Uint8Array(w.memory.buffer, ptr + 40, 40).set(yScale.#state);
      scaleInput(w, xp, x);
      scaleInput(w, yp, y);
      const n = w.tidal_series_points(ptr, ptr + 40, xp, yp, count, out, capacity) >>> 0;
      if (n > count) throw new RangeError("Expected finite nondecreasing x values");
      if (n > capacity) {
        capacity = Math.min(count, 2 ** Math.ceil(Math.log2(n)));
        continue;
      }
      const view = new DataView(w.memory.buffer, out, n * 24), points = new Array(n);
      for (let i = 0; i < n; i++) {
        const at = 24 * i;
        points[i] = { x: view.getFloat64(at, true), y: view.getFloat64(at + 8, true),
          index: view.getUint32(at + 16, true), move: !!view.getUint32(at + 20, true) };
      }
      return points;
    }
    throw new Error("Series changed during projection");
  }
}

function drawTrace(ui, area, values, { x, y, width, height, extent = null, style = {},
  selected = { attrs: Attr.reverse }, highlight = null, brush } = {}) {
  const options = [...traceStyle(style), ...traceStyle(selected), ...traceRange(highlight), Number(extent !== null)];
  const { min, max } = extent ?? { min: 0, max: 0 };
  if (extent !== null && (!Number.isFinite(min) || !Number.isFinite(max) || min > max ||
      !Number.isFinite(Math.fround(min)) || !Number.isFinite(Math.fround(max))))
    throw new RangeError("Expected finite float32 trace bounds with min <= max");
  const samples = numericSamples(values, Float32Array);
  const r = cellRect(area, { x, y, width, height });
  const w = inputCore(ui);
  if (traceOps.some(op => !w?.["tidal_trace_" + op]))
    throw new Error("Trace requires an open screen with a matching tidal.wasm");
  // Rect, options, optional brush, output plot, then aligned f32 samples.
  // Round large buffers up to avoid reallocating for each appended sample.
  const count = uint(samples.length, "samples", MAX);
  const capacity = count > MAX / 4 ? 2 ** Math.ceil(Math.log2(count)) : count;
  const ptr = screenScratch(ui, 39 + capacity);
  const data = new DataView(w.memory.buffer, ptr, 156 + 4 * count);
  writeWords(data, 0, [r.x, r.y, r.width, r.height]);
  writeWords(data, 16, options);
  data.setFloat32(52, min, true);
  data.setFloat32(56, max, true);
  if (littleEndian) new Float32Array(w.memory.buffer, ptr + 156, count).set(samples);
  else for (let i = 0; i < count; i++) data.setFloat32(156 + 4 * i, samples[i], true);
  if (brush !== undefined) stageBrush(brush, ui, ptr + 60);
  if (!w.tidal_trace_draw(inputContext(ui), ptr, ptr + 156, count, ptr + 16, brush === undefined ? 0 : ptr + 60, ptr + 124))
    throw new RangeError("Invalid trace");
  if (brush !== undefined) acceptBrush(brush, ui, ptr + 60);
  return new TracePlot(key, ui, ptr + 124);
}

/** Absolute geometry of one page. Retain no view into shared Wasm scratch. */
export class Tiles {
  #screen;
  #state;
  constructor(token, ui, ptr) {
    if (token !== key) throw new TypeError("Use ui.tiles(area, count, options)");
    this.#screen = ui;
    this.#state = new Uint8Array(inputCore(ui).memory.buffer, ptr, 44).slice();
    const data = new DataView(this.#state.buffer);
    this.area = Object.freeze(readRect(data));
    this.count = data.getUint32(16, true);
    this.first = data.getUint32(20, true);
    this.end = data.getUint32(24, true);
    this.columns = data.getUint32(28, true);
    this.rows = data.getUint32(32, true);
    this.gapX = data.getUint32(36, true);
    this.gapY = data.getUint32(40, true);
    Object.freeze(this);
  }

  #query(op, a, b) {
    const ptr = screenScratch(this.#screen, 15), w = inputCore(this.#screen);
    if (!Number.isInteger(a) || a < 0 || a > 0xffffffff ||
        !Number.isInteger(b) || b < 0 || b > 0xffffffff) return null;
    new Uint8Array(w.memory.buffer, ptr, 44).set(this.#state);
    if (op === "rect") {
      if (!w.tidal_tiles_rect(ptr, a, ptr + 44)) return null;
      return readRect(new DataView(w.memory.buffer, ptr + 44, 16));
    }
    const index = (op === "hit" ? w.tidal_tiles_hit(ptr, a, b) : w.tidal_tiles_step(ptr, a, b)) >>> 0;
    return index === 0xffffffff ? null : index;
  }

  rect(index) { return this.#query("rect", index, 0); }
  hit(x, y) { return this.#query("hit", x, y); }
  step(index, code) { return this.#query("step", index, codes.indexOf(code)); }
}

/** Geometry only. Samples can be reused as soon as trace() returns. */
export class TracePlot {
  #screen;
  #state;
  constructor(token, ui, ptr) {
    if (token !== key) throw new TypeError("Use ui.trace(samples)");
    this.#screen = ui;
    this.#state = new Uint8Array(inputCore(ui).memory.buffer, ptr, 32).slice();
    const data = new DataView(this.#state.buffer);
    this.area = Object.freeze(readRect(data));
    this.count = data.getUint32(16, true);
    this.extent = data.getUint32(20, true)
      ? Object.freeze({ min: data.getFloat32(24, true), max: data.getFloat32(28, true) }) : null;
    Object.freeze(this);
  }
  #query(op, ...args) {
    const w = inputCore(this.#screen), ptr = screenScratch(this.#screen, 12);
    new Uint8Array(w.memory.buffer, ptr, 32).set(this.#state);
    if (!w["tidal_trace_" + op](ptr, ...args, ptr + 32)) return null;
    const data = new DataView(w.memory.buffer, ptr + 32, 16);
    if (op === "value") return data.getFloat32(0, true);
    if (op === "band") return readRect(data);
    const a = data.getUint32(0, true), b = data.getUint32(4, true);
    return op === "hit" ? { first: a, end: b } : { x: a, y: b };
  }
  at(x, y) { return this.#query("hit", uint(x, "x"), uint(y, "y"), 0); }
  dotAt(x, y) { return this.#query("hit", uint(x, "x"), uint(y, "y"), 1); }
  band(index) { return this.#query("band", uint(index, "index"), index + 1); }
  selection(range) { return this.#query("band", ...traceRange(range)); }
  dot(index, value) {
    if (typeof value !== "number") throw new TypeError("Expected a numeric sample");
    return this.#query("dot", uint(index, "index"), value);
  }
  valueAt(y) { return this.#query("value", uint(y, "y"), 0); }
  valueAtDot(y) { return this.#query("value", uint(y, "y"), 1); }
}

/** One chronological selection. Keep the committed record when a preview
 * is in flight so a closed screen cannot strand or commit a drag. */
export class Brush {
  #screen;
  #revision;
  #committed = new Uint8Array(64);
  #preview;
  static {
    stageBrush = (brush, ui, ptr) => brush.#stage(ui, ptr);
    acceptBrush = (brush, ui, ptr) => brush.#accept(ui, ptr, true);
  }
  #current(ui = this.#screen) {
    return this.#preview && ui === this.#screen && inputCore(ui) && inputRevision(ui) === this.#revision
      ? this.#preview : this.#committed;
  }
  get range() {
    const data = new DataView(this.#current().buffer);
    const first = data.getUint32(0, true), end = data.getUint32(4, true);
    return first === end ? null : { first, end };
  }
  get cursor() {
    const data = new DataView(this.#current().buffer);
    return data.getUint32(4, true) ? data.getUint32(8, true) : null;
  }
  get dragging() { return this.#current() !== this.#committed; }

  #stage(ui, ptr) {
    const w = inputCore(ui);
    if (brushOps.some(op => !w["tidal_brush_" + op])) throw new Error("Brush requires a matching tidal.wasm");
    new Uint8Array(w.memory.buffer, ptr, 64).set(this.#current(ui));
  }
  #accept(ui, ptr, layout = false) {
    const bytes = new Uint8Array(inputCore(ui).memory.buffer, ptr, 64);
    if (new DataView(bytes.buffer, ptr, 64).getUint32(12, true)) {
      (this.#preview ??= new Uint8Array(64)).set(bytes);
    } else {
      this.#preview = undefined;
      this.#committed.set(bytes);
    }
    if (layout) {
      this.#screen = ui;
      this.#revision = inputRevision(ui);
    }
  }
  #prepare(ui, words) {
    if (!ui) throw new Error("Call trace or sync before setting a brush");
    const w = inputCore(ui), ptr = screenScratch(ui, 26);
    this.#stage(ui, ptr);
    if (words) writeWords(new DataView(w.memory.buffer, ptr + 64, 40), 0, words);
    return { w, ptr };
  }
  sync(area, count) {
    const ui = area instanceof Region ? regionScreen(area) : area;
    if (!(ui instanceof Tidal)) throw new TypeError("Expected a screen or region");
    const r = cellRect(area);
    uint(count, "samples", MAX);
    const { w, ptr } = this.#prepare(ui, [r.x, r.y, r.width, r.height]);
    if (!w.tidal_brush_sync(ptr, ptr + 64, count)) throw new RangeError("Invalid brush geometry");
    this.#accept(ui, ptr, true);
    return this.range;
  }
  set(range) { this.setDirectional(...traceRange(range), false); }
  setDirectional(first, end, reverse) {
    uint(first, "first", 0xffffffff);
    uint(end, "end", 0xffffffff);
    if (typeof reverse !== "boolean") throw new TypeError("Expected boolean reverse");
    const ui = this.#screen;
    const { w, ptr } = this.#prepare(ui);
    if (reverse && !w.tidal_brush_set_directional)
      throw new Error("Reverse brush selection requires a matching tidal.wasm");
    const ok = reverse ? w.tidal_brush_set_directional(ptr, first, end, 1) : w.tidal_brush_set(ptr, first, end);
    if (!ok) throw new RangeError("Invalid brush range");
    this.#accept(ui, ptr);
  }
  #result(ui, ptr, result) {
    if (!dragEffects[result]) throw new RangeError("Invalid brush event");
    this.#accept(ui, ptr);
    return dragEffects[result];
  }
  cancel() {
    if (!this.#preview) return "ignored";
    const ui = this.#screen;
    if (this.#current() !== this.#preview) { this.#preview = undefined; return "cancelled"; }
    const { w, ptr } = this.#prepare(ui);
    return this.#result(ui, ptr, w.tidal_brush_cancel(ptr));
  }
  cancelPointer() { this.cancel(); }
  handle(event) {
    const input = { ...event };
    if (input.type === "mouse" && input.cancelled) return this.cancel();
    const words = pointerWords(input);
    const ui = this.#screen;
    if (!ui || !inputCore(ui) || inputRevision(ui) !== this.#revision) return this.cancel();
    const { w, ptr } = this.#prepare(ui, words);
    return this.#result(ui, ptr, w.tidal_brush_event(ptr, ptr + 64, words.length > 6 ? ptr + 88 : 0));
  }
}

/** A movable divider. Only the 48-byte state persists between calls. */
export class Split {
  #state = new Uint8Array(48);
  #words = new DataView(this.#state.buffer);
  #screen;
  get position() { return this.#words.getUint32(0, true); }
  set position(value) {
    uint(value, "position", 9999);
    this.#state.fill(0);
    this.#words.setUint32(0, value, true);
    this.#screen = undefined;
  }
  get dragging() { return this.#words.getUint32(4, true) !== 0; }

  layout(area, { axis = "columns", minFirst = 1, minSecond = 1,
                 initialPercent = 50, narrow = "first" } = {}) {
    const ui = area instanceof Region ? regionScreen(area) : area;
    if (!(ui instanceof Tidal)) throw new TypeError("Expected a screen or region");
    const w = inputCore(ui);
    if (!w?.tidal_split_layout || !w.tidal_split_event)
      throw new Error("Split requires an open screen with a matching tidal.wasm");
    if (!["columns", "rows"].includes(axis) || !["first", "second"].includes(narrow))
      throw new RangeError("Invalid split axis or narrow pane");
    uint(minFirst, "minFirst", 8192);
    uint(minSecond, "minSecond", 8192);
    uint(initialPercent, "initialPercent", 99);
    const areaWords = [area.x ?? 0, area.y ?? 0, area.width, area.height];
    const ptr = screenScratch(ui, 28);
    // State, area (or event), three output rectangles. No retained Wasm views.
    const bytes = new Uint8Array(w.memory.buffer, ptr, 112);
    const view = new DataView(w.memory.buffer, ptr, 112);
    bytes.set(this.#state);
    const changed = this.#screen?.deref() !== ui;
    if (changed && this.dragging) {
      // The old terminal cannot deliver the release to the new screen.
      bytes.fill(0, 48, 72);
      view.setUint32(48, 3, true); // focus loss
      w.tidal_split_event(ptr, ptr + 48, false);
    }
    areaWords.forEach((v, i) => view.setUint32(48 + 4 * i, v, true));
    if (!w.tidal_split_layout(ptr, ptr + 48, axis === "rows", minFirst, minSecond,
                              initialPercent, narrow === "second", ptr + 64))
      throw new RangeError("Invalid split layout");
    this.#state.set(bytes.subarray(0, 48));
    if (changed) this.#screen = new WeakRef(ui);
    const pane = offset => new Region(key, ui, {
      x: view.getUint32(offset, true), y: view.getUint32(offset + 4, true),
      width: view.getUint32(offset + 8, true), height: view.getUint32(offset + 12, true),
    });
    return { first: pane(64), divider: pane(80), second: pane(96) };
  }

  handle(event, focused = false) {
    if (typeof focused !== "boolean") throw new TypeError("Expected boolean focused");
    const ui = this.#screen?.deref();
    if (!ui || !inputCore(ui)) return false;
    if (event.type === "mouse" && event.cancelled) {
      if (!this.dragging) return false;
      event = { type: "key", code: "escape" };
    }
    const words = eventWords(event);
    const w = inputCore(ui), ptr = screenScratch(ui, 28);
    const bytes = new Uint8Array(w.memory.buffer, ptr, 48);
    const view = new DataView(w.memory.buffer, ptr + 48, 24);
    bytes.set(this.#state);
    words.forEach((v, i) => view.setUint32(i * 4, v, true));
    const result = w.tidal_split_event(ptr, ptr + 48, focused) >>> 0;
    if (result > 1) throw new RangeError("Invalid split event");
    this.#state.set(bytes);
    return result === 1;
  }

  cancelPointer() {
    if (this.dragging) this.handle({ type: "key", code: "escape" });
  }
}

let active = false;

/** Exclusive Node TTY session. Exits on Ctrl+C, stop(), EOF or termination signals. */
export async function runApp(options) {
  // A cancelled launch needs neither an interactive TTY nor a Wasm instance.
  if (options?.signal instanceof AbortSignal && options.signal.aborted) return;
  const host = globalThis.process;
  if (!host?.versions?.node) throw new Error("runApp requires a Node.js terminal. Use Tidal.create() in a browser.");
  if (active) throw new Error("A Tidal app already owns the terminal");
  const { onDispose } = options;
  if (onDispose !== undefined && typeof onDispose !== "function") throw new TypeError("Expected onDispose(ui)");
  active = true;
  let ui, completed = false;
  try {
    const { runSession } = await import("./app.js");
    const { terminal = "stdio" } = options;
    if (terminal !== "stdio" && terminal !== "stderr") throw new RangeError("Unknown terminal");
    const { stdin } = host;
    const stdout = terminal === "stderr" ? host.stderr : host.stdout;
    if (!stdin.isTTY || !stdin.readable || stdin.readableEncoding || !stdout.isTTY || !stdout.writable)
      throw new Error("Expected an interactive terminal with byte input");
    // A newly opened PTY can start at 0 × 0. runSession waits for a real
    // size before dispatching the first draw.
    const rows = Math.min(stdout.rows || 1, rowLimit(options.inlineRows));
    ui = await Tidal.create(stdout.columns || 1, rows, options.wasm);
    await runSession(ui, inputCore(ui), options, host, inputContext(ui), stdout);
    completed = true;
  } finally {
    try { if (ui) disposeScreen(ui, onDispose, completed); }
    finally { active = false; }
  }
}

export const grid = (options, ...children) => ({ kind: "grid", options, children });
export const stack = (options, ...children) => ({ kind: "stack", options, children });
export const modal = (options, ...children) => ({ kind: "modal", options, children });
export const button = (value, options) => ({ kind: "button", value, options });
/** A synchronous application-owned drawing callback or draw/handle controller. */
export function view(painter, options = {}) {
  if (typeof painter !== "function" && typeof painter?.draw !== "function")
    throw new TypeError("Expected a view painter or an object with draw(ui, bounds)");
  const interactive = typeof painter.handle === "function";
  return { kind: "view", painter, options: { focusable: interactive, ...options } };
}
export const virtualList = (options, item) => ({ kind: "virtual", options, item });

// Keep the existing JS default. The other palettes mirror widgets.Theme,
// where the background for controls is called "selected".
export const themes = Object.freeze({
  default: defaultTheme,
  dusk: Object.freeze({
    fg: 0xe5e8f4, bg: 0x101321, accent: 0xffc18f, muted: 0x9da8ca,
    surface: 0x252c45, edge: 0x343e59, attrs: 0,
  }),
  highContrastDark: Object.freeze({
    fg: 0xffffff, bg: 0x000000, accent: 0x7cfff6, muted: 0xbcd6ed,
    surface: 0x101528, edge: 0x626e79, attrs: 0,
  }),
  highContrastLight: Object.freeze({
    fg: 0x081420, bg: 0xffffff, accent: 0x001756, muted: 0x30184a,
    surface: 0xe5f0ff, edge: 0x72798a, attrs: 0,
  }),
});

// Measure once for painting, popup anchoring and input. Alignment uses
// the full string even when the last glyph cannot fit in the remaining cell.
function textSpan(ui, rec) {
  if (rec.label) return rec.label;
  const button = rec.node.kind === "button";
  const value = rec.node.value;
  const width = ui.measure(value);
  const align = button ? "center" : rec.node.options.align;
  const extra = Math.max(0, rec.w - width);
  const pad = align === "right" ? extra : align === "center" ? Math.floor(extra / 2) : 0;
  const w = width > rec.w ? ui.fittedWidth(value, rec.w) : width;
  const span = { x: rec.x + pad, y: rec.y + (button ? Math.floor(rec.h / 2) : 0), w, h: 1 };
  if (button) {
    span.id = rec.node.options.id;
    span.value = value;
    span.truncated = w < width;
  }
  return rec.label = span;
}

// Preserve the legacy empty-label target. A nonempty caption needs a
// complete non-space glyph, even if padding or half a wide glyph survives.
function labelVisible(ui, rec, exposed) {
  const value = rec.node.value;
  if (value === "") return true;
  const { x, y, w } = textSpan(ui, rec);
  if (!w) return false;
  const ascii = /^[ -~]+$/.test(value);
  function visible(left, right) {
    for (let start = left; start < right;) {
      if (!exposed(x + start, y)) { start++; continue; }
      if (ascii) return true;
      let end = start + 1;
      while (end < right && exposed(x + end, y)) end++;
      // Snap the exposed interval inward at both edges.
      const first = start && ui.fittedWidth(value, start) < start ? start + 1 : start;
      const last = end === right ? right : ui.fittedWidth(value, end);
      if (first < last) return true;
      start = end;
    }
    return false;
  }
  if (!/\s/.test(value)) return visible(0, w);
  let at = 0, col = 0;
  for (const match of value.matchAll(/\S+/gu)) {
    if (match.index > at) col += ascii ? match.index - at : ui.measure(value.slice(at, match.index));
    if (col >= w) break;
    const end = Math.min(w, col + (ascii ? match[0].length : ui.measure(match[0])));
    if (visible(col, end)) return true;
    if (end === w) break;
    col = end;
    at = match.index + match[0].length;
  }
  return false;
}

// Shared paint order for the final hit map and same-frame popup anchors.
function hitRect(ui, rec) {
  const { node } = rec;
  if (rec.disabled || rec.fill || node.kind === "button" || node.options.focusable ||
      (node.kind === "virtual" && node.options.pointer) ||
      node.kind === "box" || node.kind === "modal" || node.kind === "view") return rec;
  if (node.kind === "text") return textSpan(ui, rec);
  if (node.kind === "progress") return { ...rec, h: 1 };
  return null;
}

function interactiveNode(node) {
  return node.kind === "button" || node.options.focusable || (node.kind === "view" && node.options.pointerOnly);
}

function popupAnchor(ctx, id, bounds) {
  const records = ctx.records ?? ctx.layers;
  if (!records) return;
  const index = records.findLastIndex(r => r.parentDialog === ctx.front &&
    r.node.options.id === id && interactiveNode(r.node));
  const target = records[index];
  if (!target || target.disabled) return;
  const x = Math.max(target.x, bounds.x), y = Math.max(target.y, bounds.y);
  const w = Math.min(target.x + target.w, bounds.x + bounds.width) - x;
  const h = Math.min(target.y + target.h, bounds.y + bounds.height) - y;
  if (w <= 0 || h <= 0) return;
  // Only overlapping paint needs a mask, sized to this control. A passive
  // child still belongs to its interactive ancestor. No replay of painters.
  let covered;
  for (let i = index + 1; i < records.length; i++) {
    const rec = records[i];
    if (!covered && rec.owner === index) continue;
    const r = hitRect(ctx.ui, rec);
    if (!r) continue;
    const left = Math.max(x, r.x), right = Math.min(x + w, r.x + r.w);
    const top = Math.max(y, r.y), bottom = Math.min(y + h, r.y + r.h);
    if (left >= right || top >= bottom) continue;
    covered ??= new Uint8Array(w * h);
    for (let row = top; row < bottom; row++) {
      const start = (row - y) * w - x;
      covered.fill(rec.owner === index ? 0 : 1, start + left, start + right);
    }
  }
  if (covered && !covered.includes(0)) return;
  if (target.node.kind === "button" && !labelVisible(ctx.ui, target, (col, row) =>
    col >= x && col < x + w && row >= y && row < y + h && !covered?.[(row - y) * w + col - x])) return;
  return { x, y, width: w, height: h };
}

function noMods(e) { return !e.alt && !e.ctrl; }

// A viewport can be scrolled or refitted between the draw and the next
// pointer report. Route clicks using only the last painted row identities.
const listBindings = new WeakMap();
const paintingLists = new WeakSet();

function checkListChange(view) {
  if (paintingLists.has(view)) throw new Error("Cannot change Viewport during a virtualList draw");
}

function detachList(view) {
  checkListChange(view);
  listBindings.set(view, null);
}

function layoutFrame(ui) {
  return { screen: new WeakRef(ui), revision: inputRevision(ui), painted: false };
}
function layoutLive(frame) {
  const ui = frame.screen.deref();
  return ui && inputCore(ui) && inputRevision(ui) === frame.revision;
}
function listLive(list) {
  return list && layoutLive(list.frame);
}
function listCurrent(list) {
  return listBindings.get(list.view) === list && !list.stale &&
    (list.keyFirst ?? list.first) === list.view.first && listLive(list);
}

// Release buttons may be rebuilt every frame. Check the painted identity,
// not handler or node object identity, and reject stale virtual rows.
function liveButton(rec) {
  const { ui, revision, id, label } = rec.release;
  const { node } = rec;
  return inputCore(ui) && inputRevision(ui) === revision &&
    node.options.id === id && node.value === label && !node.options.disabled &&
    node.options.activateOn === "release" && (!rec.rowList || listCurrent(rec.rowList));
}

function livePointer(rec) {
  const { ui, revision } = rec.pointerFrame;
  return inputCore(ui) && inputRevision(ui) === revision && rec.node.options.pointerOnly === true &&
    !rec.node.options.disabled && (!rec.rowList || listCurrent(rec.rowList));
}

function sameControl(prior, next) {
  const before = prior?.node, after = next?.node;
  return prior?.inputKey === next?.inputKey && prior?.inputFrame?.ui === next?.inputFrame?.ui &&
    (before === after || (before && after && before.options.id === after.options.id &&
      before.kind === after.kind && (before.painter === after.painter ||
        (typeof before.painter === "function" && typeof after.painter === "function"))));
}

function sameBounds(a, b) {
  return a.x === b.x && a.y === b.y && a.w === b.w && a.h === b.h;
}

// A single-line editor and a native TextArea expose different edit effects.
// Avoid copying a whole multiline document on every key.
function handleView(node, event) {
  const { painter, options } = node;
  const line = options.onEdit && !(painter instanceof TextArea) && typeof painter.inputKey === "symbol";
  const before = line ? painter.value : undefined;
  const result = syncResult(painter.handle(event), "handle");
  if (options.onEdit && (line ? painter.value !== before : result === "edited"))
    syncResult(options.onEdit(), "onEdit");
  if (event.type === "key" && event.code === "enter" && noMods(event) && !event.shift &&
      result === false && options.onSubmit && typeof painter.canSubmit === "boolean") {
    if (painter.canSubmit) syncResult(options.onSubmit(), "onSubmit");
    return true;
  }
  return result;
}

function staleArea(rec) {
  return rec.areaLayout !== undefined && rec.node.painter[areaLayout] !== rec.areaLayout;
}

function liveInput(rec, pointer = false) {
  const { ui, revision } = rec.inputFrame;
  return inputCore(ui) && inputRevision(ui) === revision &&
    rec.node.painter.inputKey === rec.inputKey && (!pointer || !staleArea(rec));
}

// Recheck the pending layout without painting, reserving images, changing
// scroll positions or replacing the last displayed hit map. Only the same
// visible editor may accept edits before the next paint. Buttons and global
// shortcuts always wait for a real frame.
function pendingEditor({ ui, tree }, active) {
  const ctx = { ui, records: [], probe: true };
  const root = syncResult(tree(), "pending tree");
  const { bounds, parent } = active.inputFrame;
  visit(ctx, root, bounds.x, bounds.y, bounds.width, bounds.height, parent, 0);
  if (ctx.front?.scope !== active.parentDialog?.scope) return;
  const id = active.node.options.id;
  let owner;
  for (const rec of ctx.records) {
    if (rec.parentDialog !== ctx.front || rec.node.options.id !== id) continue;
    if (owner || rec.disabled || rec.rowList || rec.node.kind !== "view" || rec.node.options.pointerOnly ||
        !rec.node.options.focusable || rec.node.painter !== active.node.painter || rec.node.options.onEvent ||
        rec.node.painter.inputKey !== active.inputKey) return;
    owner = rec;
  }
  if (owner && popupAnchor(ctx, id, bounds)) return owner.node;
}

function currentRow(rec) {
  return !rec.rowList || (listCurrent(rec.rowList) && rec.rowList.first === rec.rowList.view.first);
}

// The focus ring already accounts for modality, occlusion and pointer-only
// targets. Directional moves also require a usable painted identity.
function navigable(rec) {
  return rec && rec.w && rec.h && !rec.unreadable && !rec.node.options.disabled &&
    !rec.node.options.pointerOnly && (!rec.inputKey || liveInput(rec)) &&
    currentRow(rec);
}

// Only detached, immutable snapshots go in this map. Layout scratch, including
// references to painters, stays local to the current paintTree call.
const recordings = new WeakMap();
const noRecords = Object.freeze([]);
function emptyRecording(generation, failed = false) {
  return { records: noRecords, stats: Object.freeze({ generation, seen: 0, controls: 0, clipped: 0, disabled: 0, failed }) };
}

function covers(box, x, y) {
  return box && x >= box.x && x < box.x + box.width && y >= box.y && y < box.y + box.height;
}

/** Observe one draw without rerunning the tree or retaining its text or callbacks.
 * The caller supplies stable, non-sensitive string IDs. All queries return
 * indices into records for the last recorded draw, independent of later input. */
export class ViewRecorder {
  constructor() { recordings.set(this, emptyRecording(0)); }
  get records() { return recordings.get(this).records; }
  get stats() { return recordings.get(this).stats; }
  reset() { recordings.set(this, emptyRecording(this.stats.generation)); }

  find(id) {
    if (typeof id !== "string") return;
    const records = this.records;
    const active = records.find(r => r.id === id && !r.blocked && !r.hidden);
    return (active ?? records.find(r => r.id === id))?.index;
  }

  hit(x, y) {
    if (!Number.isInteger(x) || !Number.isInteger(y)) return;
    const records = this.records;
    // The first covering layer wins, even if it intentionally blocks input.
    for (let i = records.length - 1; i >= 0; i--) {
      const r = records[i];
      if (covers(r.clip, x, y)) return r.target;
    }
  }

  pick(x, y) {
    if (!Number.isInteger(x) || !Number.isInteger(y)) return;
    const target = this.hit(x, y);
    if (target !== undefined) return target;
    const records = this.records;
    for (let i = records.length - 1; i >= 0; i--) {
      const r = records[i];
      if (!r.blocked && !r.hidden && covers(r.outer, x, y)) return i;
    }
  }

  parent(i) { return this.records[i]?.parent; }
  firstChild(i) {
    if (Number.isInteger(i) && this.records[i + 1]?.parent === i) return i + 1;
  }
  nextSibling(i) {
    const records = this.records;
    if (!Number.isInteger(i) || !records[i]) return;
    for (let j = i + 1; j < records.length; j++) {
      if (records[j].depth <= records[i].depth)
        return records[j].parent === records[i].parent ? j : undefined;
    }
  }
}

function beginRecording(ui, recorder) {
  const previous = recordings.get(recorder);
  if (!previous) throw new TypeError("Expected a ViewRecorder");
  // Fail closed before any application code. A throw, resize, disposal,
  // nested draw or explicit reset cannot publish a partial or stale tree.
  const attempt = emptyRecording(previous.stats.generation + 1, true);
  recordings.set(recorder, attempt);
  return { recorder, attempt, revision: inputRevision(ui), records: [], path: [], byNode: new Map() };
}

const recordedKinds = new Set(["box", "column", "row", "grid", "stack", "modal", "virtual",
  "text", "progress", "button", "view", "spacer"]);
const constraintNames = ["width", "height", "basis", "flex", "gap", "padding", "paddingX", "paddingY",
  "lineGap", "lineSize", "columns", "minColumnWidth", "rowHeight"];

// Read optional metadata without executing additional application getters.
function ownValue(o, name) { return Object.getOwnPropertyDescriptor(o, name)?.value; }
function snapshotRect({ x, y, w, h }) { return Object.freeze({ x, y, width: w, height: h }); }
const noCells = snapshotRect({ x: 0, y: 0, w: 0, h: 0 });

function recordNode(ctx, node, depth, disabled, rec) {
  const { records, path, byNode } = ctx.recording;
  const kind = ownValue(node, "kind"), o = ownValue(node, "options");
  const index = records.length, parent = path[depth - 1];
  path[depth] = index;
  const ancestor = records[parent];
  const outer = rec ? snapshotRect(rec) : noCells;
  const constraints = {};
  const id = o && ownValue(o, "id");
  const control = kind === "button" || !!(o && (ownValue(o, "focusable") ||
    (kind === "view" && ownValue(o, "pointerOnly")) || (kind === "virtual" && ownValue(o, "pointer"))));
  if (o) {
    for (const key of constraintNames) {
      const v = ownValue(o, key);
      if (Number.isFinite(v)) constraints[key] = v;
    }
    if (typeof ownValue(o, "wrap") === "boolean") constraints.wrap = ownValue(o, "wrap");
  }
  const item = {
    index, parent, depth, scope: kind === "modal" ? index : ancestor?.scope,
    kind: recordedKinds.has(kind) ? kind : "unknown", id: typeof id === "string" ? id : undefined,
    outer, content: outer, constraints: Object.freeze(constraints),
    hidden: !outer.width || !outer.height, disabled: !!disabled, control,
    focused: false, captured: false, pressed: false, pointer: false,
    focusable: control && !(o && ownValue(o, "pointerOnly")) && (kind !== "virtual" || !!ownValue(o, "focusable")),
  };
  records.push(item);
  if (rec) byNode.set(rec, item);
  if (kind === "button" && ctx.records) item.caption = "hidden";
  if (item.hidden) {
    item.reason = ancestor && (!ancestor.content.width || !ancestor.content.height) ?
      ancestor.reason : ancestor ? "track" : "empty";
    return;
  }
  if (rec.system) {
    if (kind === "text") {
      const part = o && ownValue(o, "part");
      item.part = typeof part === "string" ? part : "body";
    }
    else if (kind === "button") item.part = "button";
    else if (kind === "box" || kind === "modal") item.part = "rule";
    else if (kind !== "view" && kind !== "progress") item.part = "body";
  }
  if (constraints.width > rec.w || constraints.height > rec.h) item.reason = "track";
  const label = ownValue(node, "value");
  if ((kind === "button" || kind === "text") && typeof label === "string") {
    item.textCells = ctx.ui.measure(label);
    if (item.textCells > rec.w) item.reason = kind === "button" ? "caption" : "text";
  }
  if (item.part === "rule" && rec.w >= 7 && rec.h >= 2 && o) {
    const title = ownValue(o, "title");
    if (typeof title === "string" && title.length) {
      item.part = "title";
      item.textCells = ctx.ui.measure(title);
      if (item.textCells > rec.w - 6) item.reason = "text";
    }
  }
}

function recordContent(ctx, rec, x, y, w, h) {
  const item = ctx.recording.byNode.get(rec);
  item.content = snapshotRect({ x: Math.min(x, rec.x + rec.w), y: Math.min(y, rec.y + rec.h),
    w: Math.max(0, w), h: Math.max(0, h) });
  if (w <= 0 || h <= 0)
    item.reason = (item.kind === "box" || item.kind === "modal") && (rec.w <= 2 || rec.h <= 2)
      ? "border" : "padding";
}

function finishRecording(ctx, focus) {
  const { ui, recording } = ctx;
  const { recorder, attempt, byNode, records, revision } = recording;
  if (!inputCore(ui) || revision !== inputRevision(ui)) return;
  const stats = { ...attempt.stats, seen: records.length, failed: false };
  const scope = byNode.get(ctx.front)?.index;
  if (focus) recordTargets(focus, ctx);
  const sample = inputCore(ui).tidal_cell_at;
  for (const [rec, item] of byNode) {
    if (!sample || item.hidden || item.scope !== scope) continue;
    const x = rec.label?.x ?? rec.x + (item.part === "title" ? 3 : 0);
    const y = rec.label?.y ?? rec.y;
    if (x >= rec.x + rec.w) continue;
    const cell = ui.cellAt(x, y);
    if (cell) {
      const { fg, bg, attrs } = cell;
      if (Number.isInteger(fg) && Number.isInteger(bg) && Number.isInteger(attrs))
        item.style = Object.freeze({ fg, bg, attrs });
    }
  }
  for (const item of records) {
    item.blocked = item.scope !== scope;
    item.clipped = item.reason !== undefined;
    if (item.clipped) stats.clipped++;
    if (item.disabled) stats.disabled++;
    if (item.control) stats.controls++;
    Object.freeze(item);
  }
  if (recordings.get(recorder) === attempt && inputCore(ui) && revision === inputRevision(ui))
    recordings.set(recorder, { records: Object.freeze(records), stats: Object.freeze(stats) });
}

let recordTargets;

/** Keyboard and mouse dispatch for one tree. Active dialogs isolate input. */
export class Focus {
  #buttonHover;
  #hover;
  #hoverRevision = 0;

  constructor({ buttonHover = false } = {}) {
    if (typeof buttonHover !== "boolean") throw new TypeError("buttonHover must be a boolean");
    this.#buttonHover = buttonHover;
  }

  get buttonHover() { return this.#buttonHover; }
  get hoverRevision() { return this.#hoverRevision; }

  clearHover() {
    if (!this.#hover) return false;
    this.#hover = undefined;
    this.#hoverRevision++;
    return true;
  }

  #hoverButton(rec, x, y) {
    if (!rec || rec.node.kind !== "button" || rec === this.#active || rec.unreadable ||
        !rec.label?.w || rec.node.options.disabled || !currentRow(rec) ||
        rec.label.value !== rec.node.value || rec.label.id !== rec.node.options.id ||
        !Number.isInteger(x) || !Number.isInteger(y)) return this.clearHover();
    if (rec !== this.#hover?.target) {
      this.#hoverRevision++;
      this.#hover = { target: rec, x, y };
    } else {
      this.#hover.x = x;
      this.#hover.y = y;
    }
  }

  #remapHover() {
    const { target: old, x, y } = this.#hover;
    const next = this.#targets[this.#cell(x, y) - 1];
    if (!next || next === this.#active || next.node.kind !== "button" || next.unreadable ||
        !next.label?.w || old.label.id !== next.label.id || old.label.value !== next.label.value ||
        !!old.release !== !!next.release || !!old.pointerFrame !== !!next.pointerFrame ||
        !sameBounds(old, next) || old.rowPath !== next.rowPath ||
        old.rowList?.view !== next.rowList?.view || !currentRow(next)) return this.clearHover();
    this.#hover.target = next;
    next.hovered = true;
  }

  #windowFocused = true;
  #lastBlur = 0;
  #layout;
  #nodes = [];
  #active;
  #changed = 0;
  #replaced = 0;
  #history = new Map();
  #dialog;
  #cells = new Int32Array(0);
  #stride = 0;
  #left = 0;
  #top = 0;
  #targets = [];
  #pending = false;
  #retired = false;
  #pendingTree;
  #stalePick = false;
  #views = false;
  #capture;
  #cancelled = false;
  static {
    // Copy target indices only. Snapshot the same owner and blocker order
    // used by #cells, without a second allocation proportional to grid area.
    recordTargets = (focus, ctx) => {
      const { byNode } = ctx.recording;
      if (focus.#layout !== ctx.layout || focus.#pending || focus.#stale()) return;
      for (const [rec, item] of byNode) {
        const target = focus.#targets[rec.target - 1];
        if (!target) continue;
        if (!target.unreadable && !staleArea(target)) item.target = byNode.get(target)?.index;
        if (rec !== target) continue;
        item.focused = rec === ctx.focused;
        item.captured = rec === focus.#capture?.target;
        item.pressed = item.captured && !!rec.armed;
        item.control = true;
        item.pointer = !!rec.visible && item.target !== undefined;
        if (!rec.visible) {
          item.hidden = true;
          item.reason = "covered";
        }
        if (item.kind === "button") {
          if (rec.visible && !rec.unreadable && rec.label?.w) item.caption = focus.#paintedCaption(rec);
          if (rec.unreadable) item.reason ??= "caption";
          if (item.caption === "partial") item.reason ??= "covered";
        }
      }
    };
  }
  #stale() {
    return this.#layout && (!this.#layout.painted || !layoutLive(this.#layout));
  }
  get capturedId() {
    const rec = this.#capture?.target;
    if (rec && !staleArea(rec) && (!this.#layout || layoutLive(this.#layout))) return rec.node.options.id;
  }
  get pressedId() {
    const rec = this.#capture?.target;
    return rec?.armed && liveButton(rec) ? rec.release.id : undefined;
  }

  // A host can lose capture without receiving a terminal blur event.
  cancelPointer() { return this.#cancelPointer(); }

  #cancelPointer() {
    if (!this.#capture) return false;
    const { node } = this.#capture.target;
    this.#capture = undefined;
    // Ignore the remainder of a cancelled stream, including over a new
    // modal that happens to reuse the old control's ID.
    this.#cancelled = true;
    try {
      syncResult(node.painter?.cancelPointer?.(), "cancelPointer");
    } finally {
      syncResult(node.options.onPointerCancel?.(), "onPointerCancel");
    }
    return true;
  }

  #detachLists() {
    for (const { list } of this.#targets) {
      if (list && listBindings.get(list.view) === list) listBindings.set(list.view, null);
    }
  }

  /** Detach the tree without painting over a borrowed surface. */
  reset() {
    this.clearHover();
    this.#detachLists();
    this.#layout = undefined;
    this.#targets = [];
    this.#nodes = [];
    this.#active = this.#dialog = undefined;
    this.#history.clear();
    this.#stride = 0;
    this.#cells = new Int32Array(0);
    this.#views = this.#pending = this.#retired = this.#stalePick = false;
    this.#pendingTree = undefined;
    this.#replaced = this.#changed = inputSequence();
    // Clear routing before invoking user callbacks. Keep ignoring the
    // interrupted drag until release or a fresh press.
    this.#cancelPointer();
  }

  get hasViews() { return this.#views; }
  get _needsPaint() { return this.#pending; }
  get id() { return this.#active?.node.options.id; }
  get modalId() { return this.#dialog?.node.options.id; }

  [pointerFrame](ui, presented) {
    const frame = this.#layout;
    return this.#windowFocused && !this.#pending && frame?.screen.deref() === ui &&
      frame.painted && frame.painted <= presented && layoutLive(frame);
  }

  get [pointerOwner]() {
    if (this.#capture) return this.#capture.token ??= Symbol();
  }

  [clipboardEditor]() {
    const rec = this.#active;
    if (this.#windowFocused && rec?.inputKey && !this.#pending && !this.#stale() && navigable(rec))
      return rec.node.painter;
  }

  /** Clipped layout rectangle of a visible control from the last draw. */
  bounds(id = this.id) {
    if (this.#layout && !layoutLive(this.#layout)) return;
    const rec = id === this.id ? this.#active : this.#targets.find(it => it.visible && it.node.options.id === id);
    if (rec) return { x: rec.x, y: rec.y, width: rec.w, height: rec.h };
  }

  #cell(x, y) {
    x -= this.#left;
    y -= this.#top;
    return x >= 0 && x < this.#stride && y >= 0 ? this.#cells[y * this.#stride + x] : 0;
  }

  hit(x, y) {
    if (this.#pending || this.#stale() || !Number.isInteger(x) || !Number.isInteger(y)) return;
    const target = this.#targets[this.#cell(x, y) - 1];
    if (target && !target.unreadable && !staleArea(target)) return target.node.options.id;
  }

  // Reuse the whole-glyph check from routing. Only a full caption needs
  // a scan of the remaining cells, including spaces in the source string.
  buttonCaption(id) {
    if (this.#pending || this.#stale() || typeof id !== "string") return "hidden";
    const rec = this.#targets.find(item => item.label?.id === id);
    if (!rec?.visible || rec.unreadable || !rec.label.w || !currentRow(rec) ||
        rec.node.kind !== "button" || rec.node.options.disabled ||
        rec.node.options.id !== id || rec.node.value !== rec.label.value)
      return "hidden";
    return this.#paintedCaption(rec);
  }

  #paintedCaption(rec) {
    const { x, y, w, truncated } = rec.label;
    if (truncated) return "partial";
    for (let col = x; col < x + w; col++)
      if (!this.#over(rec, col, y)) return "partial";
    return "full";
  }

  #over(rec, x, y) {
    return Number.isInteger(x) && Number.isInteger(y) && this.#cell(x, y) === rec.target;
  }

  #remapButton(rec) {
    const { target: old, startX, startY, x, y } = this.#capture;
    if (!rec.release || !liveButton(rec) ||
        rec.release.ui !== old.release.ui || rec.release.revision !== old.release.revision ||
        rec.release.id !== old.release.id || rec.release.label !== old.release.label ||
        !sameBounds(rec, old) ||
        rec.rowList?.view !== old.rowList?.view || rec.rowList?.first !== old.rowList?.first ||
        !this.#over(rec, startX, startY)) return false;
    rec.armed = this.#over(rec, x, y);
    // A move outside is reversible. An overlay covering the held cell is not.
    return rec.armed || !old.armed;
  }

  #dismiss(dialog) {
    this.#cancelPointer();
    if (this.#dialog === dialog && !dialog.disabled && dialog.node.options.onDismiss) {
      // A dismissal can remove the whole layer. Do not route later input
      // from this packet to its controls while the next draw is pending.
      this.invalidate();
      syncResult(dialog.node.options.onDismiss(), "onDismiss");
    }
    return true;
  }

  /** Suppress stale actions. Reactive hosts can supply a fresh tree to
   * validate a continuous edit while the previous layout is on screen. */
  invalidate(current) {
    this.clearHover();
    const allow = !this.#pending || this.#pendingTree;
    this.#pending = !!(this.#dialog || this.#stride);
    // An explicit retirement ends the old input stream. Supplying a
    // pending tree instead allows edits to continue on the same control.
    if (current === undefined && this.#pending) this.#retired = true;
    this.#pendingTree = allow && this.#pending && this.#active?.inputKey ? current : undefined;
    if (this.#capture?.target.release || this.#capture?.target.pointerFrame) this.#cancelPointer();
  }

  #editPending(event) {
    const state = this.#pendingTree;
    if (!state) return;
    const owner = this.#active;
    if (event.type === "mouse" && event.kind === "move" && event.button === "none") return;
    // A rejected activation, move to another field or intervening pointer
    // gesture ends continuity until the next successfully painted frame.
    this.#pendingTree = null; // Reentrant invalidate() replaces this sentinel.
    if (!owner?.inputKey || owner.node.options.onEvent || this.#stalePick ||
        this.#capture || owner.rowList || owner.inputFrame.ui !== state.ui || !liveInput(owner)) return;
    if (event.type !== "paste" && !(event.type === "key" &&
        ["char", "backspace", "delete", "left", "right", "up", "down", "home", "end", "enter"].includes(event.code))) return;
    const next = pendingEditor(state, owner);
    if (!next || this.#active !== owner || this.#pendingTree !== null || !liveInput(owner)) return;
    // A newly added submit handler cannot accept an earlier Enter.
    if (event.code === "enter" && next.options.onSubmit && !owner.node.options.onSubmit) return;
    this.#pendingTree = state;
    handleView(next, event);
  }

  #select(item) {
    if (!item || this.#stale()) return false;
    if (this.#active !== item) {
      this.clearHover();
      this.#changed = inputSequence();
      this.#pendingTree = undefined;
      this.#active = item;
      this.#cancelPointer();
    }
    return true;
  }

  focus(id) {
    return this.#select(this.#nodes.find(it => it.node.options.id === id));
  }

  #neighbor(code) {
    const horizontal = code === "left" || code === "right";
    if (!horizontal && code !== "up" && code !== "down") return;
    const src = this.#active;
    if (this.#pending || this.#stale() || !navigable(src)) return;

    // Project rectangles onto the direction of travel and the cross axis.
    const forward = code === "right" || code === "down";
    const edge = horizontal ? src.x + (forward ? src.w : 0) : src.y + (forward ? src.h : 0);
    const start = horizontal ? src.y : src.x;
    const end = start + (horizontal ? src.h : src.w);
    let best, aligned, distance, offset;
    for (const rec of this.#nodes) {
      const pos = horizontal ? rec.x : rec.y;
      const gap = forward ? pos - edge : edge - pos - (horizontal ? rec.w : rec.h);
      if (gap < 0 || !navigable(rec)) continue;
      const a = horizontal ? rec.y : rec.x;
      const b = a + (horizontal ? rec.h : rec.w);
      const overlap = a < end && b > start;
      const cross = Math.max(0, a - end, start - b);
      const d = gap * gap + cross * cross;
      const delta = Math.abs(a + b - start - end);
      if (!best || (overlap !== aligned ? overlap : d < distance || (d === distance && delta < offset))) {
        best = rec;
        aligned = overlap;
        distance = d;
        offset = delta;
      }
    }
    return best;
  }

  neighbor(code) { return this.#neighbor(code)?.node.options.id; }
  moveFocus(code) { return this.#select(this.#neighbor(code)); }

  next(reverse = false) {
    const n = this.#nodes.length;
    if (!n) return false;
    const i = this.#active ? this.#nodes.indexOf(this.#active) : reverse ? 0 : -1;
    return this.#select(this.#nodes[(i + (reverse ? n - 1 : 1)) % n]);
  }

  // Retained hosts may supply focus through frames without a corresponding
  // event. An ordinary redraw must never implicitly restore window focus.
  _windowFocus(focused) {
    if (focused === undefined || focused === this.#windowFocused) return false;
    this.#windowFocused = focused;
    this.#changed = inputSequence();
    if (!focused) {
      this.clearHover();
      this.#lastBlur = this.#changed;
      this.#cancelPointer();
    }
    // Retained hosts must repaint both transitions, even without capture.
    return true;
  }

  /** Returns true when handled. A modal consumes even unmatched keys. */
  dispatch(event) {
    const motion = this.#buttonHover && event.type === "mouse" && event.kind === "move" && event.button === "none";
    if (this.#hover && !motion && event.type !== "focus") this.clearHover();
    const origin = inputStarts.get(event);
    if (event.type === "focus") this._windowFocus(event.focused);
    else if ((!this.#windowFocused || origin?.blurred) && (this.#stride || this.#dialog)) {
      // Keep cancellation available to the host. Passive roots still expose
      // raw input. A wheel over a control may change the next Enter target.
      if (event.type === "key" && ((event.ctrl && !event.alt && !event.shift && event.text === "c") ||
          (noMods(event) && event.code === "escape"))) return false;
      if (event.type === "mouse" && event.kind === "press") {
        if (event.button === "left") this.#cancelled = true;
        else if (!this.#dialog && event.button?.startsWith("wheel_") && !this.#cell(event.x, event.y)) return false;
      }
      if (origin && event.type === "paste") origin.stale = true;
      return true;
    }
    const lastBlur = this.#lastBlur;
    // A borrowed host may dispatch after resize or destruction, before a
    // new tree exists. Keep the preferred ID, never run old actions.
    if (this.#stale()) {
      this.clearHover();
      if (event.type === "mouse" && event.kind === "press" && event.button === "left")
        this.#cancelled = true;
      this.#cancelPointer();
      return event.type !== "focus";
    }
    // A button requires one uninterrupted left-button gesture. Custom
    // controllers retain their own policies for keys and other buttons.
    const held = this.#capture?.target;
    // Buttonless motion ends a lost hold, then hit-tests as ordinary hover.
    // A release with no button is instead a valid end to a left drag.
    if (held && (staleArea(held) || (event.type === "mouse" && event.kind === "move" && event.button === "none")))
      this.#cancelPointer();
    else if (held?.pointerFrame && (!livePointer(held) || (this.#active?.inputKey && !liveInput(this.#active))))
      this.#cancelPointer();
    else if (held?.release && (!liveButton(held) || event.type === "key" || event.type === "paste" ||
        (event.type === "mouse" && event.button !== "left" &&
          !(event.kind === "release" && event.button === "none"))))
      this.#cancelPointer();
    // A terminal read can span redraws before its next report starts.
    // Earlier Tabs may move focus, but a repaint must not retarget that
    // report. Once started, even a temporary owner change invalidates it.
    if (origin && (this.#retired || origin.received < this.#replaced || origin.start < this.#changed)) {
      origin.stale = true;
      return true;
    }
    // Paste and app shortcuts interrupt a slider preview before their
    // handlers run. A delayed mouse-up must not commit the old preview.
    if ((event.type === "paste" || (event.type === "key" && event.alt)) &&
        this.#capture?.target.node.painter instanceof Slider) this.#cancelPointer();
    const mouse = event.type === "mouse";
    const clicked = mouse && event.kind === "press" && event.button === "left";
    const released = mouse && event.kind === "release" &&
      (event.button === "left" || event.button === "none");
    if (released && event.cancelled) {
      // No hit test or mouse-up callback. A control may commit on release.
      const consumed = !!this.#capture || this.#cancelled || !!this.#dialog;
      this.#cancelPointer();
      return consumed;
    }
    const dragging = released || (mouse && event.kind === "move" && event.button === "left");
    if (clicked || (released && this.#pending)) this.#cancelPointer();
    if (this.#stale() || lastBlur !== this.#lastBlur) return event.type !== "focus";
    if (clicked) this.#cancelled = false;
    if (dragging && this.#cancelled) {
      if (released) this.#cancelled = false;
      return true;
    }
    if (this.#pending) {
      if (clicked) this.#cancelled = true;
      this.#editPending(event);
      return event.type !== "focus";
    }
    if (this.#stalePick && (mouse || (event.type === "key" && event.code === "enter"))) return true;
    const dialog = this.#dialog;
    if (clicked && dialog?.node.options.dismissOnOutsidePress &&
        (event.x < dialog.x || event.x >= dialog.x + dialog.w ||
         event.y < dialog.y || event.y >= dialog.y + dialog.h)) {
      // Even a synchronous dismissal must not send this drag or release to
      // the newly exposed layer.
      this.#cancelled = true;
      return this.#dismiss(dialog);
    }
    let dismiss;
    if (event.type === "key" && noMods(event)) {
      // A slider grab is a reversible preview. Escape cancels only the
      // preview first. Tab also cancels when the slider is the sole target.
      const captured = this.#capture?.target.node.painter;
      if (captured instanceof Slider && (event.code === "tab" || event.code === "escape")) {
        const preview = captured.dragging;
        this.#cancelPointer();
        if (preview && event.code === "escape") return true;
      }
      // Escape returns to search even if a review row is still held.
      // Cancellation callbacks may replace the focused control.
      if (event.code === "escape" && !event.shift && captured instanceof Picker &&
          this.#capture.target === this.#active && captured.reviewing) {
        const active = this.#active;
        this.#cancelPointer();
        if (active !== this.#active || this.#pending || this.#stale() || lastBlur !== this.#lastBlur) return true;
      }
      if (!this.#active && this.#nodes.length && (event.code === "enter" || (event.code === "char" && event.text === " "))) return true;
      if (event.code === "tab") return this.next(event.shift) || !!this.#dialog;
      if (event.code === "escape") dismiss = this.#dialog;
    }
    const owner = dragging && this.#capture?.target;
    if (owner?.release) {
      this.#capture.x = event.x;
      this.#capture.y = event.y;
      owner.armed = this.#over(owner, event.x, event.y);
    }
    let current = owner || this.#active;
    const canvasWheel = mouse && canvasWheels.has(event);
    // Give the focused controller a chance to cancel its own editor or
    // selection. During a drag, route Escape directly to cancellation.
    if (dismiss && (this.#capture || !current?.node.painter?.handle)) current = undefined;
    if (released) this.#capture = undefined;
    if (mouse && !owner) {
      const cell = this.#cell(event.x, event.y);
      current = this.#targets[cell - 1];
      if (motion) {
        this.#hoverButton(current, event.x, event.y);
        // Modal and disabled targets can consume motion without invoking
        // any handler. The browser need only redraw a changed caption.
        if (!held && (cell === -1 || dialog || current?.unreadable) &&
            (!current || (current.node.kind === "button" && !current.node.options.onEvent)))
          passiveMoves.add(event);
      }
      if (cell === -1) return !canvasWheel;
    }
    if (current) {
      const o = current.node.options;
      // A narrow button may still show focus on its background. Keep the
      // focus order, but never invoke its actions or scoped shortcuts blind.
      // A row button also loses its keyboard identity when its page or
      // data changes. Pointer reports keep using the painted row map.
      if (current.unreadable ||
          (event.type === "key" && current.node.kind === "button" && !currentRow(current))) {
        if (canvasWheel) return false;
        if (clicked) {
          if (!current.pointerFrame) this.#select(current);
          this.#cancelled = true;
        }
        return mouse || (event.type === "key" && (event.code === "enter" || event.text === " ")) ||
          (!!dialog && event.type !== "focus");
      }
      // Replacing a document retires its callbacks and hit boxes. A bare
      // editor can still receive fresh programmatic keys and complete pastes.
      if (current.inputKey && !liveInput(current, mouse) && (mouse || o.onEvent || o.onEdit ||
          o.onActivate || o.onSubmit || !current.node.painter.inputKey || !inputCore(current.inputFrame.ui))) {
        if (clicked) this.#cancelled = true;
        this.#cancelPointer();
        if (owner && released) syncResult(current.node.painter.cancelPointer?.(), "cancelPointer");
        return true;
      }
      // A keyboard list can own its gestures through onEvent without
      // opting into automatic selection, wheel movement or activation.
      const list = current.customPointer ? undefined : current.list;
      const wheel = list && mouse && event.kind === "press" &&
        (event.button === "wheel_up" || event.button === "wheel_down");
      if (clicked && current.rowList && !listCurrent(current.rowList)) {
        // The old row cannot confirm a new result. A pointer-only list
        // leaves a separate query field live for editing and navigation.
        this.#cancelled = true;
        if (!noMods(event) || event.shift) return true;
        current.rowList.blocked = true;
        if (list && !o.focusable && !this.#active?.rowList && listLive(list)) this.#stalePick = true;
        else this.invalidate();
        return true;
      }
      if (current.pointerFrame && !livePointer(current)) {
        if (clicked) this.#cancelled = true;
        return true;
      }
      if (clicked) {
        if (list) {
          const row = event.y - list.y;
          if (row < 0 || row >= list.rows || event.x < list.x || event.x >= list.x + list.w) return true;
          list.view.select(list.first + row);
        }
        if (!list || o.focusable) {
          if (!current.pointerFrame) this.#select(current);
          if (o.capturePointer && !current.release) this.#capture = { target: current };
        }
      }
      // A handler may synchronously redraw or invalidate its own control.
      const targets = this.#targets, ownerSequence = this.#changed;
      const selected = wheel && list.view.selected;
      if (syncResult(o.onEvent?.(event), "onEvent") === true || this.#pending || targets !== this.#targets ||
          this.#stale() ||
          lastBlur !== this.#lastBlur || (current.pointerFrame && ownerSequence !== this.#changed) ||
          (o.onEvent && current.inputKey && !liveInput(current, mouse))) {
        if (this.#stale()) this.#cancelPointer();
        if (owner && released) syncResult(current.node.painter?.cancelPointer?.(), "cancelPointer");
        return true;
      }
      if (wheel) {
        if (list.view.selected === selected) list.view.handle(event);
        return true;
      }
      if (clicked && current.rowList && !listCurrent(current.rowList)) return true;
      // A diff click selects the painted side of a pair before activation.
      // Dividers and blank cells must never activate the previous selection.
      if (clicked && current.node.painter instanceof DiffView) {
        if (!current.node.painter.selectAt(event.x, event.y)) return true;
        if (o.onActivate) current.diffSelection = current.node.painter.info.selected;
      }
      if (current.node.kind === "view" && current.node.painter.handle) {
        // Record the owner before invoking handle so even a synchronous
        // redraw can revoke or remap it. Only keep an accepted press.
        const tentative = clicked && !current.release && o.capturePointer === undefined &&
            (current.pointerFrame || this.#active === current)
          ? (this.#capture = { target: current }) : undefined;
        let handled = false;
        try {
          const painter = current.node.painter;
          // Escape collapses a multiline selection first. With no selection
          // it belongs to the enclosing dialog or the application.
          const editor = painter instanceof TextArea;
          // Native wheel input also cancels selection drags and changes cursor
          // following. Leave a fitting editor untouched on an embedded page.
          if (canvasWheel && editor && (event.button === "wheel_up" || event.button === "wheel_down") &&
              inputCore(current.inputFrame.ui).tidal_textarea_height &&
              painter.heightForWidth(current.w, current.h + 1) <= current.h) return false;
          const before = editor && event.type === "key" && event.code === "escape" ? painter.state : undefined;
          const result = handleView(current.node, event);
          if (painter instanceof Picker) {
            // Only the picker may authorize Enter. Escape bubbles from
            // search, but returning from review consumes it as a change.
            if (result.type === "chosen" || result.type === "confirmed")
              syncResult(o.onActivate?.(), "onActivate");
            handled = result.type !== "cancelled" && (result.type !== "ignored" ||
              (event.type === "key" && event.code === "enter"));
          } else if (painter instanceof Slider) {
            handled = result !== "ignored";
            if (result === "cancelled" && this.#capture?.target === current) this.#cancelPointer();
          } else handled = editor ? result !== "ignored" &&
            (!before || before.selectionStart !== before.selectionEnd) : result === true;
        } finally {
          if (!handled && tentative && this.#capture === tentative) this.#capture = undefined;
        }
        if (this.#stale()) { this.#cancelPointer(); return true; }
        if (handled || this.#pending || targets !== this.#targets || lastBlur !== this.#lastBlur) return true;
      }
      // A footer action owns its pointer gesture, never the keyboard.
      if (current.pointerFrame && (ownerSequence !== this.#changed || !livePointer(current))) return true;
      const eligible = current.pointerFrame || this.#active === current;
      if (clicked && current.release) {
        // An onEvent handler may consume the press or move focus instead.
        if (eligible && liveButton(current)) {
          const { x, y } = event;
          this.#capture = { target: current, startX: x, startY: y, x, y };
          current.armed = true;
        }
        return true;
      }
      const commit = released && owner?.release && current.armed && eligible && liveButton(current);
      const activate = clicked || commit || (event.type === "key" && noMods(event) && !event.shift
        && (event.code === "enter" || (event.code === "char" && event.text === " ")));
      if (activate && current.node.kind === "virtual") {
        if (clicked && current.customPointer) return true;
        if (current.viewport ? current.viewport.activationIndex === null : !current.rows) return true;
      }
      if (activate && o.onActivate && !(current.node.painter instanceof Picker)) {
        // Navigation and search update the controller immediately. Confirm
        // only the row this frame displayed as selected or hit-tested.
        if (current.node.painter instanceof DiffView &&
            (current.diffSelection == null || current.diffSelection !== current.node.painter.info.selected)) return true;
        syncResult(o.onActivate(), "onActivate");
        return true;
      }
      if (clicked || owner) return true;
    }
    if (dismiss) return this.#dismiss(dismiss);
    return !canvasWheel && !!this.#dialog && event.type !== "focus";
  }

  // A stack may keep several sibling dialogs mounted. Remember each open
  // scope's last control, including the base layer, but never a closed dialog.
  _sync(records, ui, frame, clippedIds, recording) {
    const previousLayout = this.#layout;
    this.#layout = frame?.layout;
    let dialog, open;
    this.#views = false;
    for (const rec of records) {
      if (rec.node.kind === "modal") {
        (open ??= new Set()).add(rec.scope);
        dialog = rec;
      }
      if (rec.node.kind === "view") this.#views = true;
    }
    const previous = this.#dialog?.scope;
    const sameScope = previous === dialog?.scope;
    // A temporary collapse has no active target but must not overwrite
    // the saved control ID. The base layer uses the undefined scope.
    const history = this.#history;
    if (this.id !== undefined) history.set(previous, this.id);
    if (this.#dialog) {
      for (const scope of history.keys()) {
        if (scope !== undefined && !open?.has(scope)) history.delete(scope);
      }
    }
    const goal = history.get(dialog?.scope);
    this.#dialog = dialog;
    this.#stride = 0;
    this.#detachLists();
    const targets = this.#targets = [];
    const seen = new Set();
    let blocks = false;
    for (const rec of records) {
      const o = rec.node.options;
      if (rec.parentDialog !== dialog || rec.node.kind === "modal") continue;
      if (rec.disabled) {
        blocks = true;
        rec.target = -1;
      } else if (interactiveNode(rec.node) || rec.list) {
        if (typeof o.id !== "string" || !o.id || seen.has(o.id))
          throw new TypeError("Focusable controls need unique nonempty string ids");
        if (o.capturePointer !== undefined && typeof o.capturePointer !== "boolean")
          throw new TypeError("capturePointer must be a boolean");
        seen.add(o.id);
        if (rec.node.kind === "view" && typeof rec.node.painter.handle === "function" &&
            typeof rec.node.painter.inputKey === "symbol") {
          rec.inputKey = rec.node.painter.inputKey;
          if (rec.node.painter instanceof TextArea) rec.areaLayout = rec.node.painter[areaLayout];
          rec.inputFrame = frame;
        }
        if (o.pointerOnly && (rec.node.kind === "button" || rec.node.kind === "view")) rec.pointerFrame = frame;
        if ((rec.node.kind === "button" || rec.pointerFrame) && o.activateOn === "release")
          rec.release = { ui, revision: inputRevision(ui), id: o.id, label: rec.node.value };
        rec.target = targets.push(rec);
        if (rec.list) {
          rec.list.focus = new WeakRef(this);
          rec.list.id = o.id;
        }
      } else rec.target = records[rec.owner]?.target ?? 0;
    }
    // Flatten the paint order once. A positive cell identifies its control,
    // -1 consumes input and zero leaves the event for the application.
    // Descendants are clipped to the root. A small embedded control needs
    // a hit map only for its own cells, even on a much larger screen.
    if (targets.length || blocks) {
      const root = records[0];
      this.#left = root.x;
      this.#top = root.y;
      const n = root.w * root.h;
      if (this.#cells.length !== n) this.#cells = new Int32Array(n);
      else this.#cells.fill(0);
      const cells = this.#cells, stride = this.#stride = root.w;
      for (const rec of records) {
        const rect = hitRect(ui, rec);
        if (!rect) continue;
        if (recording) recording.byNode.get(rec).clip = snapshotRect(rect);
        for (let y = rect.y; y < rect.y + rect.h; y++) {
          const start = (y - root.y) * stride + rect.x - root.x;
          cells.fill(rec.target ?? 0, start, start + rect.w);
        }
      }
      for (let i = 0; i < n; i++) {
        if (cells[i] <= 0) continue;
        const target = targets[cells[i] - 1];
        if (target.visible) continue;
        target.visible = true;
        if (target.node.kind === "button")
          target.unreadable = !labelVisible(ui, target, (x, y) => this.#over(target, x, y));
        if (target.rowList) target.rowList.visible = true;
      }
    }
    // A sibling can cover just the selected row or split its only wide
    // glyph. Check the final map without replaying row factories. Composite
    // rows own their own semantics and need at least one exposed list cell.
    for (const rec of targets) {
      const list = rec.list;
      if (!list || !list.visible) continue;
      list.exposed = new Uint8Array(list.rows);
      const exposed = (x, y) => targets[this.#cell(x, y) - 1]?.rowList === list;
      for (let i = 0; i < list.rows; i++) {
        const label = rec.rowLabels && records[rec.rowLabels[i]];
        if (label && label.node.value !== "") {
          if (labelVisible(ui, label, exposed)) list.exposed[i] = 1;
        } else {
          for (let x = list.x; x < list.x + list.w; x++) {
            if (exposed(x, list.y + i)) { list.exposed[i] = 1; break; }
          }
        }
      }
    }
    this.#nodes = targets.filter(rec => rec.visible && !rec.pointerFrame && (!rec.list || rec.node.options.focusable));
    this.#pending = false;
    this.#pendingTree = undefined;
    this.#stalePick = false;
    const prior = this.#active;
    // Losing the last row of a dialog must not turn Cancel into Delete.
    // Only layout clipping suspends a mounted target. Removal, disabling
    // and an intentional overlay keep their normal fallback behavior.
    const suspended = goal !== undefined && !seen.has(goal) && !!clippedIds?.get(dialog)?.has(goal);
    if (suspended && recording) {
      // Only identify the clipped target in this scope. Its ID may also
      // occur behind a modal. Never sample application getters for a trace.
      const scope = recording.byNode.get(dialog)?.index;
      const item = recording.records.find(r => r.scope === scope && r.id === goal &&
        r.hidden && r.focusable && !r.disabled);
      if (item) item.focusSuspended = true;
    }
    this.#active = suspended ? undefined :
      this.#nodes.find(rec => rec.node.options.id === goal) ?? this.#nodes[0];
    const sameOwner = sameScope && previousLayout?.screen.deref() === ui && sameControl(prior, this.#active);
    // Include reports begun while waiting for this draw, even if the
    // replacement reused every ID, coordinate and visible pixel.
    if (!sameOwner || this.#retired) this.#replaced = this.#changed = inputSequence();
    this.#retired = false;
    if (this.#hover) {
      if (!sameOwner || previousLayout.revision !== frame.revision || !previousLayout.painted ||
          !this.#windowFocused || blurredFrames.has(ui)) this.clearHover();
      else this.#remapHover();
    }
    // Preserve the keyboard owner and its dialog history while inactive.
    if (!this.#windowFocused || blurredFrames.has(ui)) {
      if (this.#active?.inputKey) this.#active.retainCaretSpace = true;
      this.#cancelPointer();
      return;
    }
    if (this.#capture) {
      const old = this.#capture.target;
      // A pointer-only action has an independent target. Both it and
      // its keyboard owner must survive repaint in the same scope.
      const next = old.pointerFrame
        ? targets.find(rec => rec.visible && rec.pointerFrame && sameControl(old, rec) &&
            rec.pointerFrame.ui === old.pointerFrame.ui && livePointer(old) && sameBounds(old, rec))
        : this.#active;
      if (sameOwner && next && !next.unreadable && previousLayout.revision === frame.revision &&
          old.areaLayout === next.areaLayout && old.node.options.capturePointer === next.node.options.capturePointer &&
          (!(next.node.painter instanceof Slider) || (next.node.painter.dragging && sameBounds(old, next))) &&
          (old.release ? this.#remapButton(next) : !next.release))
        this.#capture.target = next;
      else this.#cancelPointer();
    }
    return this.#active;
  }
}

/** Fixed-height rows. Navigation and resize keep the selected item on screen. */
export class Viewport {
  #count = 0;
  #rows = 0;
  #first = 0;
  #selected = 0;
  get first() { return this.#first; }
  get selected() { return this.#selected; }
  get rows() { return this.#rows; }
  get count() { return this.#count; }

  get activationIndex() {
    const list = listBindings.get(this);
    if (!this.count || !this.rows || !list?.frame.painted || !listLive(list) || list.blocked) return null;
    if (list.routed && !list.visible) return null;
    // Keyboard navigation may jump beyond the painted page or follow a
    // filter change. Only judge rows belonging to this painted data.
    const row = this.selected - list.first;
    if (list.exposed && !list.stale && list.exposed[row] === 0) return null;
    return this.selected;
  }

  fit(count, rows) {
    checkListChange(this);
    uint(count, "count");
    uint(rows, "rows");
    const list = listBindings.get(this);
    if (list) list.stale = true;
    this.#count = count;
    this.#rows = rows;
    this.select(this.selected);
  }

  select(index) {
    checkListChange(this);
    this.#selected = Math.min(uint(index, "index"), Math.max(this.count - 1, 0));
    const page = Math.max(1, this.rows);
    this.#first = Math.max(0, Math.min(this.count - page, this.selected,
      Math.max(this.first, this.selected - page + 1)));
  }

  place(index, row) {
    const offset = Math.min(uint(row, "row"), Math.max(0, this.rows - 1));
    this.select(index);
    this.#first = Math.max(0, Math.min(this.count - Math.max(1, this.rows), this.selected - offset));
  }

  handle(event) {
    checkListChange(this);
    let delta;
    const list = listBindings.get(this);
    if (event.type === "mouse" && event.kind === "press") {
      if (list === null || (list?.routed && (!list.focus || !listLive(list) ||
          list.focus.deref()?.hit(event.x, event.y) !== list.id))) return false;
      if (list?.stale) {
        if (event.button === "left" && noMods(event) && !event.shift &&
            event.x >= list.x && event.x < list.x + list.w && event.y >= list.y && event.y < list.y + list.h)
          list.blocked = true;
        if (list.routed) return false;
      }
      if (event.button === "wheel_up") delta = -3;
      if (event.button === "wheel_down") delta = 3;
    } else if (event.type === "key" && noMods(event)) {
      switch (event.code) {
        case "home": delta = -this.selected; break;
        case "end": delta = this.count; break;
        case "up": delta = -1; break;
        case "down": delta = 1; break;
        case "page_up": delta = -this.rows; break;
        case "page_down": delta = this.rows; break;
      }
    }
    if (delta === undefined) return false;
    // Moving the cursor does not change which records are still on screen.
    const keyboard = event.type === "key" && list && listCurrent(list);
    this.select(Math.max(0, Math.min(this.count, this.selected + delta)));
    if (keyboard) list.keyFirst = this.first;
    return true;
  }
}

function checkPalette(options) {
  if (options.system !== undefined && options.theme !== undefined)
    throw new TypeError("Use either system or theme at each level");
}

function paintTree(ui, node, options, trace) {
  const ctx = { ui, trace };
  try {
    paintLayout(ctx, node, options);
  } finally {
    if (ctx.viewports) for (const view of ctx.viewports) paintingLists.delete(view);
  }
}

function paintLayout(ctx, node, options) {
  const { ui, trace } = ctx;
  const recorder = trace ? undefined : options.recorder;
  const recording = recorder === undefined ? undefined : beginRecording(ui, recorder);
  let { x = 0, y = 0, width = ui.width, height = ui.height, theme, system, focus } = options;
  uint(x,"x"); uint(y,"y"); uint(width,"width"); uint(height,"height");
  const w = Math.min(width, ui.width - x), h = Math.min(height, ui.height - y);
  if (system !== undefined) {
    checkPalette({ system, theme });
    system = ui.designSystem(system);
  }
  const base = system?.theme ?? palette(defaultTheme, theme);
  if (focus && !(focus instanceof Focus)) throw new TypeError("Expected a Focus controller");
  // Focus needs one deferred pass to select a visible control after layout.
  // Plain paint and inspection can resolve anchors without a second traversal.
  ctx.records = focus && !trace ? [] : null;
  if (ctx.records && focus.buttonHover) ctx.rowPath = "";
  if (recording) ctx.recording = recording;
  if (ctx.records) ctx.layout = layoutFrame(ui);
  const parent = { style: base, theme: base, edge: theme === defaultTheme ? undefined : theme?.edge };
  if (system) {
    parent.system = system;
    parent.style = system.style("body");
    parent.edge = base.edge;
  }
  if (w > 0 && h > 0) {
    // Clear the full allocation even if the root requests a smaller size.
    let bg = parent.style.bg;
    if (node.options.system !== undefined) {
      checkPalette(node.options);
      ctx.rootSystem = ui.designSystem(node.options.system);
      bg = ctx.rootSystem.style("body").bg;
    }
    if (!trace) ui.fill(x, y, w, h, " ", { bg: node.options.bg ?? node.options.theme?.bg ?? bg });
    visit(ctx, node, x, y, w, h, parent, 0);
  } else if (!trace) clipped(ctx, node, {}, 0);
  if (ctx.records) {
    ctx.focused = focus._sync(ctx.records, ui, {
      ui, revision: inputRevision(ui), bounds: { x, y, width: w, height: h }, parent,
      layout: ctx.layout,
    }, ctx.clippedIds, recording);
    for (const rec of ctx.records) if (rec.w && rec.h) paint(ctx, rec, rec === ctx.focused);
  }
  // Even a later sibling's painter may fail after all rows were laid out.
  if (ctx.layout) ctx.layout.painted = inputSequence();
  if (recording) finishRecording(ctx, focus);
}

function disabledAttrs(ui, { bg, surface, muted }, styled = false) {
  // Native system fields choose the cue from the palette even in mono.
  if (!styled && screenMode(ui) === "mono") return Attr.dim;
  // Preserve contrast even if a caller copied a generated theme. The
  // built-in high-contrast palettes also work on older Wasm.
  if (!inputCore(ui).tidal_contrast_ratio) {
    const high = (bg === themes.highContrastDark.bg && muted === themes.highContrastDark.muted) ||
      (bg === themes.highContrastLight.bg && muted === themes.highContrastLight.muted);
    return high ? Attr.italic : Attr.dim;
  }
  for (const mode of ["rgb", "indexed"]) {
    if (ui.contrastRatio(muted, bg, mode) < 7 || ui.contrastRatio(muted, surface, mode) < 7) return Attr.dim;
  }
  return Attr.italic;
}

// Preserve separate title, surface and border patches. An explicit background
// or border replaces the final color, including after translucent patches.
function panelSystem(ui, rec, focused) {
  const { system, theme, node, disabled, overrides } = rec;
  const border = focused ? theme.accent : node.options.border;
  const bg = overrides?.bg;
  if (bg === undefined && border === undefined && !disabled) return system;
  const styles = { ...system.styles };
  if (bg !== undefined) {
    const body = system.style("body");
    styles.body = { ...styles.body, fg: body.fg, bg, opacity: 255 };
  }
  if (bg !== undefined || border !== undefined) {
    const rule = system.style("rule");
    styles.rule = { ...styles.rule, fg: border ?? rule.fg, bg: bg ?? rule.bg, opacity: 255 };
  }
  if (bg !== undefined || disabled) {
    const title = system.style("title", { disabled });
    styles.title = { fg: title.fg, bg: bg ?? title.bg, add: title.attrs, remove: 63 };
  }
  return ui.designSystem({ theme, density: system.density, styles });
}

function systemButton(rec, focused, hovered = false) {
  const { system, disabled, overrides } = rec;
  const pressed = !!rec.armed;
  const base = system.style("button", { disabled, focused, pressed, hovered });
  if (!overrides) return base;
  // Match legacy button overrides while retaining the interaction cues.
  const active = focused || disabled || pressed;
  return {
    fg: active ? base.fg : overrides.fg ?? base.fg,
    bg: rec.node.options.bg ?? base.bg,
    attrs: active ? base.attrs | flags(overrides.attrs ?? 0) : overrides.attrs ?? base.attrs,
  };
}

function paint(ctx, rec, focused) {
  const { ui } = ctx;
  const { node, x, y, w, h, style, theme } = rec;
  const o = node.options;
  if (node.kind === "modal" || node.kind === "box") {
    if (rec.system)
      ui.workspacePanel({ x, y, width: w, height: h }, o.title ?? "", panelSystem(ui, rec, focused));
    else ui.panel(x, y, w, h, { fg: focused ? theme.accent : o.border ?? rec.edge ?? theme.accent, bg: style.bg });
    return;
  }
  if (node.kind === "button") {
    let label;
    if (rec.system) label = systemButton(rec, focused);
    else {
      const fg = rec.disabled ? theme.muted : focused ? theme.accent : style.fg;
      const bg = o.bg ?? (focused && rec.edge !== undefined ? theme.bg : theme.surface);
      // Reverse also leaves a visible cursor on terminals without color.
      let attrs = focused ? Attr.reverse | Attr.bold
        : rec.disabled ? flags(style.attrs) | disabledAttrs(ui, theme) : style.attrs;
      if (rec.armed) attrs = flags(attrs) | Attr.underline;
      label = { fg, bg, attrs };
    }
    ui.fill(x, y, w, h, " ", label);
    if (rec.hovered) {
      label = rec.system ? systemButton(rec, false, true)
        : { ...label, attrs: o.attrs ?? (flags(label.attrs) | Attr.underline) };
    }
    const span = textSpan(ui, rec);
    ui.text(span.x, span.y, node.value, { ...label, maxWidth: span.w });
    return;
  }
  if (rec.fill || node.kind === "view") ui.fill(x, y, w, h, " ", style);
  if (node.kind === "view") {
    const bounds = { x, y, width: w, height: h, focused, disabled: rec.disabled, theme, style };
    if (rec.system) bounds.system = rec.system;
    if (rec.retainCaretSpace) bounds[retainCaretSpace] = true;
    const painter = node.painter;
    const result = typeof painter === "function" ? painter(ui, bounds) : painter.draw(ui, bounds);
    syncResult(result, "A view painter");
    if (ctx.records && painter instanceof DiffView && o.onActivate) rec.diffSelection = painter.info.selected;
    if (ctx.recording) {
      // Capture now: a later painter can reuse or destroy the controller.
      const state = inspectPickerConfirmation(painter);
      if (state) {
        const item = ctx.recording.byNode.get(rec);
        item.confirmation = state;
        if (state === "tooSmall") item.reason ??= "minimum";
        if (state === "unreadable") item.reason ??= "caption";
      }
    }
    // Built-in editors apply their own patches even when drawn directly.
    // A second opacity blend would change the resolved colors.
    if (painter instanceof TextArea || lineEditors.has(painter)) return;
    if (rec.disabled && ui.supportsRestyle &&
        (typeof painter.inputKey === "symbol" || painter instanceof Slider))
      ui.restyle({ x, y, width: w, height: h, add: disabledAttrs(ui, theme) });
    const field = rec.system?.styles.field;
    if (field && typeof painter.inputKey === "symbol" && typeof painter.canSubmit === "boolean")
      ui.restyle({ ...field, x, y, width: w, height: 1 });
    return;
  }
  if (node.kind === "text") {
    const pad = o.align ? textSpan(ui, rec).x - x : 0;
    ui.text(x + pad, y, node.value, { ...style, attrs: focused ? style.attrs | Attr.reverse : style.attrs, maxWidth: w - pad });
  } else if (node.kind === "progress") {
    ui.progress(x, y, w, node.value, rec.edge === undefined ? style :
      { fg: o.fg ?? theme.accent, bg: o.bg ?? rec.edge });
  }
}

function registerDialog(ctx, rec) {
  const { dismissOnOutsidePress } = rec.node.options;
  if (dismissOnOutsidePress !== undefined && typeof dismissOnOutsidePress !== "boolean")
    throw new TypeError("dismissOnOutsidePress must be a boolean");
  // Quoting each ID keeps paths unambiguous even with embedded slashes.
  rec.scope = (rec.parentDialog?.scope ?? "") + JSON.stringify(rec.node.options.id ?? "");
  ctx.front = rec;
}

// Clipping removes cells, never a mounted dialog's input scope. Follow only
// static children in paint order, without measuring, painting or creating rows.
function clipped(ctx, node, parent, depth, disabled = parent.disabled) {
  if (depth > 128) throw new RangeError("Layout exceeds 128 levels");
  checkPalette(node.options);
  disabled ||= node.options.disabled;
  if (node.kind === "virtual" && !ctx.trace && !ctx.probe && node.options.viewport instanceof Viewport)
    detachList(node.options.viewport);
  if (node.kind === "modal") {
    parent = { node, x: 0, y: 0, w: 0, h: 0, disabled,
      parentDialog: parent.node?.kind === "modal" ? parent : parent.parentDialog };
    registerDialog(ctx, parent);
    ctx.records?.push(parent);
  } else if (ctx.records && !ctx.probe && !disabled && !node.options.pointerOnly && node.options.id &&
             (node.kind === "button" || node.options.focusable)) {
    const dialog = parent.node?.kind === "modal" ? parent : parent.parentDialog;
    const scopes = ctx.clippedIds ??= new Map();
    if (!scopes.has(dialog)) scopes.set(dialog, new Set());
    scopes.get(dialog).add(node.options.id);
  }
  if (ctx.recording) recordNode(ctx, node, depth, disabled, node.kind === "modal" ? parent : undefined);
  if (node.children) for (const child of node.children) clipped(ctx, child, parent, depth + 1, disabled);
}

function visit(ctx, node, x, y, w, h, parent, depth) {
  if (depth > 128) throw new RangeError("Layout exceeds 128 levels");
  const o = node.options;
  if (node.kind === "virtual" && !ctx.trace && !ctx.probe && o.viewport instanceof Viewport)
    detachList(o.viewport);
  if ((node.kind === "button" || node.kind === "view") && o.pointerOnly !== undefined && typeof o.pointerOnly !== "boolean")
    throw new TypeError("pointerOnly must be a boolean");
  if ((node.kind === "button" || (node.kind === "view" && o.pointerOnly)) &&
      o.activateOn !== undefined && o.activateOn !== "press" && o.activateOn !== "release")
    throw new TypeError("activateOn must be press or release");
  if (o.width !== undefined) w = Math.min(w, uint(o.width,"width"));
  if (o.height !== undefined) h = Math.min(h, uint(o.height,"height"));
  if (!w || !h) return clipped(ctx, node, parent, depth);
  if (ctx.trace) ctx.trace.push({ kind: node.kind, id: o.id, depth, x, y, width: w, height: h });
  if (node.kind === "spacer") {
    if (ctx.recording) recordNode(ctx, node, depth, parent.disabled, { x, y, w, h });
    return;
  }
  checkPalette(o);
  let system;
  if (o.system !== undefined)
    system = depth === 0 && ctx.rootSystem ? ctx.rootSystem : ctx.ui.designSystem(o.system);
  else if (o.theme === undefined) system = parent.system;
  const theme = system?.theme ?? palette(parent.theme, o.theme);
  const disabled = !!(parent.disabled || o.disabled);
  let inherited = parent.style;
  let overrides;
  if (system) {
    if (o.system !== undefined) inherited = system.style("body");
    else overrides = parent.overrides;
    // Track only explicit inks. A semantic part replaces the inherited body
    // defaults while respecting local and ancestor style overrides.
    if (o.fg !== undefined || o.bg !== undefined || o.attrs !== undefined)
      overrides = { fg: o.fg ?? overrides?.fg, bg: o.bg ?? overrides?.bg, attrs: o.attrs ?? overrides?.attrs };
    if (node.kind === "text" && (o.part !== undefined || disabled))
      inherited = system.style(o.part ?? "body", { disabled });
  } else if (parent.system) inherited = theme;
  const style = { fg: overrides?.fg ?? o.fg ?? o.theme?.fg ?? inherited.fg,
                  bg: overrides?.bg ?? o.bg ?? o.theme?.bg ?? inherited.bg,
                  attrs: overrides?.attrs ?? o.attrs ?? o.theme?.attrs ?? inherited.attrs };
  const rec = { node, x, y, w, h, style, theme, disabled,
    // An explicit edge opts into the widget palette. Keep legacy layouts
    // with only fg/bg overrides and the default theme byte-for-byte stable.
    edge: o.theme === defaultTheme ? undefined : o.theme?.edge ?? parent.edge,
    fill: parent.style.bg !== style.bg || o.bg !== undefined || o.theme?.bg !== undefined,
    parentDialog: parent.node?.kind === "modal" ? parent : parent.parentDialog,
    rowList: node.kind === "modal" ? undefined : parent.rowList };
  if (system) {
    rec.system = system;
    rec.overrides = overrides;
    rec.edge = theme.edge;
    if (o.system !== undefined) rec.fill = true;
  }
  if (node.kind === "button" && ctx.rowPath) rec.rowPath = ctx.rowPath;
  if (node.kind === "modal") registerDialog(ctx, rec);
  if (ctx.recording) recordNode(ctx, node, depth, disabled, rec);
  const records = ctx.records ?? ctx.layers;
  if (records) {
    if (node.kind === "text" && parent.list) (parent.rowLabels ??= [])[y - parent.list.y] = records.length;
    const control = interactiveNode(node) || (node.kind === "virtual" && o.pointer);
    rec.owner = control || rec.disabled || node.kind === "modal" ? records.length : parent.owner;
    records.push(rec);
  }
  if (!ctx.records && !ctx.trace) paint(ctx, rec, false);
  if (["text", "button", "progress", "view"].includes(node.kind)) return;

  if (node.kind === "box" || node.kind === "modal") {
    x++; y++; w -= 2; h -= 2;
  }
  const px = uint(o.paddingX ?? o.padding ?? 0, "paddingX");
  const py = uint(o.paddingY ?? o.padding ?? 0, "paddingY");
  x += px; y += py; w -= px * 2; h -= py * 2;
  if (ctx.recording) recordContent(ctx, rec, x, y, w, h);
  // Flex and grid can stop placing children as soon as they run out of
  // room. Keep any dialogs in that unplaced suffix, in the same order.
  let placed = 0;
  const remaining = () => {
    for (; placed < (node.children?.length ?? 0); placed++)
      clipped(ctx, node.children[placed], rec, depth + 1);
  };
  if (w <= 0 || h <= 0) return remaining();
  const place = (child, dx, dy, dw, dh) => {
    placed++;
    const width = Math.min(w - dx, dw), height = Math.min(h - dy, dh);
    if (width > 0 && height > 0) visit(ctx, child, x + dx, y + dy, width, height, rec, depth + 1);
    else clipped(ctx, child, rec, depth + 1);
  };
  const gap = uint(o.gap ?? 0, "gap");
  switch (node.kind) {
    case "stack": {
      // Only stacks can overlap. A plain paint or inspection can discard
      // earlier layers as soon as it leaves the outermost stack.
      const previous = ctx.layers;
      if (!ctx.records && !previous) ctx.layers = [];
      for (const child of node.children) {
        const co = child.options;
        const isModal = child.kind === "modal";
        if (isModal && co.anchor !== undefined) {
          const bounds = { x, y, width: w, height: h };
          const target = typeof co.anchor === "string"
            ? popupAnchor(ctx, co.anchor, bounds) ?? { x, y, width: 0, height: 0 }
            : co.anchor;
          const popup = ctx.ui.placePopup(bounds, target,
            { ...co.placement, width: co.width ?? 52, height: co.height ?? 9 });
          if (popup) {
            const area = popup.area;
            place(child, area.x - x, area.y - y, area.width, area.height);
          } else place(child, 0, 0, 0, 0);
          continue;
        }
        const cw = Math.min(w, uint(co.width ?? (isModal ? 52 : w), "width"));
        const ch = Math.min(h, uint(co.height ?? (isModal ? 9 : h), "height"));
        const dx = uint(co.x ?? (isModal ? Math.floor((w - cw) / 2) : 0), "x");
        const dy = uint(co.y ?? (isModal ? Math.floor((h - ch) / 2) : 0), "y");
        // Keep a positioned dialog inside the stack on shrink. Dropping the
        // dialog would silently hand keyboard and pointer input to its parent.
        if (isModal) place(child, Math.min(dx, w - cw), Math.min(dy, h - ch), cw, ch);
        else place(child, dx, dy, cw, ch);
      }
      ctx.layers = previous;
      break;
    }
    case "virtual": {
      const count = uint(o.count, "count"), rows = Math.min(count, h);
      const view = o.viewport;
      if (ctx.records) {
        rec.viewport = view;
        rec.rows = rows;
        rec.customPointer = o.pointer === false;
      }
      if (o.pointer !== undefined && typeof o.pointer !== "boolean") throw new TypeError("pointer must be a boolean");
      if (o.pointer && !view) throw new TypeError("A pointer list needs a viewport");
      if (view && !(view instanceof Viewport)) throw new TypeError("Expected a Viewport");
      // Inspecting a different size never changes the real scroll position.
      let first = Math.min(count - rows, uint(o.first ?? 0, "first"));
      let selected = -1;
      if (view) {
        if (!ctx.trace && !ctx.probe) view.fit(count, h);
        selected = Math.min(view.selected, count - 1);
        first = Math.max(0, Math.min(count - rows, selected, Math.max(view.first, selected - h + 1)));
        // Both keyboard and pointer routes need the final row visibility
        // map, including when the application handles pointer input itself.
        const routed = !!(ctx.records && (o.pointer || o.focusable));
        if (ctx.probe && routed) {
          rec.rowList = true;
        } else if (!ctx.trace && !ctx.probe) {
          const frame = ctx.layout ??= layoutFrame(ctx.ui);
          const list = { view, first, rows, x, y, w, h, frame, routed, blocked: rec.disabled };
          // Focus defers painting until all rows and siblings are laid out.
          // Keep the row identities fixed through that second pass too.
          (ctx.viewports ??= []).push(view);
          paintingLists.add(view);
          listBindings.set(view, list);
          if (routed) rec.rowList = rec.list = list;
        }
      }
      if (ctx.recording) ctx.recording.byNode.get(rec).virtual = Object.freeze({ first, rows, count, selected });
      // Even an unrouted list can reuse a button ID at the same cell.
      const path = ctx.rowPath;
      for (let i = 0; i < rows; i++) {
        if (path !== undefined) ctx.rowPath = path + "/" + (first + i);
        place(syncResult(node.item(first + i, first + i === selected, w), "virtualList item"), 0, i, w, 1);
      }
      ctx.rowPath = path;
      break;
    }
    case "grid": {
      const min = uint(o.minColumnWidth ?? 1, "minColumnWidth");
      const max = uint(o.columns ?? (o.minColumnWidth === undefined ? 1 : 8192), "columns", 8192);
      if (!min || !max) throw new RangeError("Grid sizes must be positive");
      const cols = Math.min(max, Math.max(1, Math.floor((w + gap) / (min + gap))));
      if (ctx.recording) ctx.recording.byNode.get(rec).columns = cols;
      const rows = Math.ceil(node.children.length / cols);
      if (!rows) break;
      const freeW = w - (cols - 1) * gap;
      const freeH = Math.max(rows, h - (rows - 1) * gap);
      const rowH = o.rowHeight === undefined ? undefined : uint(o.rowHeight, "rowHeight");
      if (rowH === 0) throw new RangeError("rowHeight must be positive");
      for (let i = 0; i < node.children.length; i++) {
        const r = Math.floor(i / cols), c = i % cols;
        const top = rowH ? rowH * r : Math.floor(freeH * r / rows);
        const dy = top + gap * r;
        if (dy >= h) break;
        const left = Math.floor(freeW * c / cols);
        place(node.children[i], left + gap * c, dy,
          Math.floor(freeW * (c + 1) / cols) - left, rowH ?? Math.floor(freeH * (r + 1) / rows) - top);
      }
      break;
    }
    case "row": case "column": case "box": case "modal":
      flexLayout(ctx.ui, node, w, h, gap, place);
      break;
    default: throw new TypeError("Unsupported layout node");
  }
  remaining();
}

// A basis reserves cells before flex distribution. A wrapped line receives
// its own free space and independent weight sum, including the final line.
function flexLayout(ui, node, w, h, gap, place) {
  const o = node.options, horizontal = node.kind === "row";
  const main = horizontal ? w : h, cross = horizontal ? h : w;
  const lineGap = uint(o.lineGap ?? gap, "lineGap");
  const lineSize = o.lineSize === undefined ? undefined : uint(o.lineSize, "lineSize");
  if (lineSize === 0) throw new RangeError("lineSize must be positive");
  const line = [];
  let used = 0, weight = 0, extent = 1, offset = 0;
  function flush() {
    let free = Math.max(0, main - used), pos = 0;
    if (!weight && o.justify === "center") pos = Math.floor(free / 2);
    if (!weight && o.justify === "end") pos = free;
    const size = o.wrap ? lineSize ?? extent : cross;
    for (const item of line) {
      if (pos >= main) break;
      const add = item.flex ? Math.floor(free * item.flex / weight) : 0;
      weight -= item.flex;
      free -= add;
      const n = Math.min(main - pos, item.base + add);
      const available = Math.min(size, cross - offset);
      const depth = Math.min(available, item.cross ?? available);
      const room = available - depth;
      const delta = o.alignItems === "center" ? Math.floor(room / 2) : o.alignItems === "end" ? room : 0;
      const at = offset + delta;
      if (horizontal) place(item.child, pos, at, n, depth);
      else place(item.child, at, pos, depth, n);
      pos += n + gap;
    }
    offset += size + lineGap;
    line.length = used = weight = 0;
    extent = 1;
  }
  for (const child of node.children) {
    const co = child.options;
    const fixed = horizontal ? co.width : co.height;
    let base = fixed ?? co.basis;
    const label = child.kind === "text" || child.kind === "button";
    if (base === undefined && (o.wrap || co.flex === undefined)) {
      if (label) base = horizontal ? ui.measure(child.value) + (child.kind === "button" ? 2 : 0) : 1;
      else if (!horizontal && child.kind === "progress") base = 1;
    }
    const flex = fixed === undefined ? uint(co.flex ?? (base === undefined ? 1 : 0), "flex", 65535) : 0;
    base = uint(base ?? 0, "basis");
    if (o.wrap && line.length && used + gap + base > main) {
      flush();
      if (offset >= cross) return;
    }
    let other = horizontal ? co.height : co.width;
    if (other !== undefined) other = uint(other, "cross size");
    else if (o.wrap && !horizontal && label && lineSize === undefined) other = ui.measure(child.value) + (child.kind === "button" ? 2 : 0);
    extent = Math.max(extent, other ?? 1);
    used += base + (line.length ? gap : 0);
    weight += flex;
    line.push({ child, base, flex, cross: other });
  }
  if (line.length) flush();
}

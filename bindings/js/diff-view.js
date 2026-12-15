// Row text and paths are counted UTF-8 slices owned by Zig. Never retain a
// pointer or a view of shared scratch across calls that might grow memory.
import { encoder, MAX } from "./abi.js";

const token = Symbol("DiffView");
const operations = ["create", "destroy", "set_split", "select_row", "select_at", "find",
  "clear_match", "event", "draw", "draw_dusk", "get_info", "get_row"];
const kinds = [null, "header", "context", "added", "removed", "note"];
const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const patchLimit = 8 << 20;

function withText(owner, value, apply, limit = Infinity) {
  if (typeof value !== "string") throw new TypeError("Expected a string");
  if (value.length > limit) throw new RangeError("Patch exceeds 8 MiB");
  if (/[\ud800-\udfff]/u.test(value)) throw new RangeError("Expected valid Unicode");
  if (!value.length) return apply(0, 0);
  // Encode directly in Wasm. Release large buffers after the synchronous call.
  const { wasm } = owner;
  const size = Math.min(limit, value.length * 3);
  const large = size > MAX;
  const ptr = large ? wasm.tidal_alloc(size) >>> 0 : owner.scratch(Math.ceil(size / 4));
  if (!ptr) throw new Error("DiffView allocation failed");
  try {
    const bytes = new Uint8Array(wasm.memory.buffer, ptr, size);
    const { read, written } = encoder.encodeInto(value, bytes);
    if (read !== value.length) throw new RangeError("Patch exceeds 8 MiB");
    return apply(ptr, written);
  } finally {
    if (large) wasm.tidal_free(ptr, size);
  }
}

function flag(value) {
  if (typeof value !== "boolean") throw new TypeError("Expected a boolean");
  return Number(value);
}

function rowNumber(index) {
  return Number.isInteger(index) && index >= 0 && index < 0xffffffff ? index + 1 : 0;
}

export function createDiffView(owner, patch) {
  return new DiffView(token, owner, patch);
}

export class DiffView {
  #owner;
  #ptr;
  #revision;

  constructor(key, owner, patch) {
    if (key !== token) throw new TypeError("Use ui.diffView(patch)");
    const { wasm } = owner;
    if (!operations.every(op => typeof wasm["tidal_diff_" + op] === "function"))
      throw new Error("DiffView requires a matching tidal.wasm");
    this.#ptr = withText(owner, patch, wasm.tidal_diff_create, patchLimit) >>> 0;
    if (!this.#ptr) throw new Error("Cannot create DiffView. Check the unified patch and its size limits.");
    this.#owner = owner;
    owner.owned.add(this.#release);
  }

  #release = () => {
    if (!this.#owner) return;
    const { owned, wasm } = this.#owner;
    this.#owner = undefined;
    owned.delete(this.#release);
    wasm.tidal_diff_destroy(this.#ptr);
    this.#ptr = 0;
  };

  destroy() { this.#release(); }

  #open() {
    if (!this.#owner) throw new Error("DiffView is closed");
    return this.#owner;
  }

  get info() {
    const { wasm, scratch } = this.#open();
    const ptr = scratch(9);
    if (!wasm.tidal_diff_get_info(this.#ptr, ptr)) throw new Error("Cannot read DiffView info");
    const data = new DataView(wasm.memory.buffer, ptr, 36);
    const word = i => data.getUint32(i * 4, true);
    return Object.freeze({
      files: word(0), hunks: word(1), additions: word(2), deletions: word(3), rows: word(4),
      selected: word(5) ? word(5) - 1 : null, hunk: word(6) ? word(6) - 1 : null,
      split: !!word(7), offset: word(8),
    });
  }

  row(index) {
    const { wasm, scratch } = this.#open();
    const ptr = scratch(8);
    if (!wasm.tidal_diff_get_row(this.#ptr, rowNumber(index), ptr)) return null;
    const data = new DataView(wasm.memory.buffer, ptr, 32);
    const word = i => data.getUint32(i * 4, true);
    const text = i => decoder.decode(new Uint8Array(data.buffer, word(i), word(i + 2)));
    return Object.freeze({
      index, kind: kinds[word(4)], text: text(0), path: text(1), hunk: word(5) - 1,
      oldLine: word(6) || null, newLine: word(7) || null,
    });
  }

  get pairedIndex() {
    const { wasm } = this.#open();
    const lookup = wasm.tidal_diff_paired_row;
    if (!lookup) throw new Error("DiffView.pairedIndex needs the matching tidal.wasm");
    const result = lookup(this.#ptr);
    return result ? result - 1 : null;
  }

  get selectedRow() {
    const { selected } = this.info;
    return selected === null ? null : this.row(selected);
  }

  setSplit(enabled) {
    if (!this.#open().wasm.tidal_diff_set_split(this.#ptr, flag(enabled)))
      throw new Error("Cannot change DiffView layout");
  }

  selectRow(index) {
    return !!this.#open().wasm.tidal_diff_select_row(this.#ptr, rowNumber(index));
  }

  selectAt(x, y) {
    const { wasm, revision, ui } = this.#open();
    if (this.#revision !== revision() || !Number.isInteger(x) || !Number.isInteger(y) ||
        x < 0 || y < 0 || x >= ui.width || y >= ui.height) return false;
    return !!wasm.tidal_diff_select_at(this.#ptr, x, y);
  }

  find(query, backwards = false) {
    const owner = this.#open(), direction = flag(backwards);
    const result = withText(owner, query, (ptr, length) =>
      owner.wasm.tidal_diff_find(this.#ptr, ptr, length, direction));
    if (result === -1) throw new RangeError("Invalid DiffView query");
    return !!result;
  }

  clearMatch() {
    this.#open().wasm.tidal_diff_clear_match(this.#ptr);
  }

  handle(event) {
    const input = this.#open().eventWords(event);
    const { wasm, words } = this.#open();
    const result = wasm.tidal_diff_event(this.#ptr, words(input));
    if (result === -1) throw new RangeError("Invalid DiffView event");
    return !!result;
  }

  draw(area, options = {}) {
    const owner = this.#open();
    this.#revision = undefined;
    const theme = options.theme;
    if (theme !== undefined && theme !== "dusk" && (!theme || typeof theme !== "object"))
      throw new TypeError("Expected a theme or 'dusk'");
    const colors = theme === "dusk" ? null : owner.theme(theme);
    const { x, y, width, height } = owner.bounds(area, options);
    // Theme and bounds getters can close either the diff or its screen.
    const { wasm, words, ctx } = this.#open();
    const rect = [x, y, width, height];
    if (colors) rect.push(colors.bg, colors.fg, colors.muted, colors.edge, colors.accent, colors.surface);
    const ptr = words(rect);
    const ok = colors ? wasm.tidal_diff_draw(this.#ptr, ctx, ptr, ptr + 16)
      : wasm.tidal_diff_draw_dusk(this.#ptr, ctx, ptr);
    if (!ok) throw new Error("Cannot draw DiffView");
    this.#revision = owner.revision();
  }
}

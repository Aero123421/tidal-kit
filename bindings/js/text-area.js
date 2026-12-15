// A Wasm editor lives on its creating screen. The screen's scratch buffer
// may be relocated on any call, so retain neither pointers nor borrowed views.
const areaToken = Symbol("TextArea");
// Shared Wasm wrap codes. Only editable text supports horizontal scrolling.
const wrapModes = ["word", "glyph", null, "prose"];
export function wrapMode(value, editable = false) {
  const mode = wrapModes.indexOf(value);
  if (mode < 0 || (!editable && value === null))
    throw new RangeError(editable ? "Expected word, glyph, prose or null for TextArea wrap" :
      "Expected word, glyph or prose wrapping");
  return mode;
}

// Pointer geometry can expire without changing the document or invalidating
// the selection targeted by an in-flight paste or browser composition.
export const areaLayout = Symbol("TextArea layout");
const areaEncoder = new TextEncoder();
const areaDecoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const areaEffects = ["ignored", "moved", "edited", "rejected"];
const areaLimit = 1 << 20;
const unpaired = /[\ud800-\udfff]/u;

function areaInput(owner, text, limit) {
  if (typeof text !== "string") throw new TypeError("Expected TextArea text");
  if (text.length > limit || unpaired.test(text)) return;
  const size = Math.min(limit, text.length * 3);
  const ptr = owner.scratch(Math.ceil(size / 4));
  const bytes = new Uint8Array(owner.wasm.memory.buffer, ptr, size);
  const { read, written } = areaEncoder.encodeInto(text, bytes);
  if (read === text.length) return [ptr, written];
}

export function createTextArea(owner, options) {
  return new TextArea(areaToken, owner, options);
}

export class TextArea {
  #inputKey = Symbol();
  get inputKey() { return this.#inputKey; }
  #owner;
  #ptr;
  #limit;
  #screenRevision;
  #layout = 0;
  get [areaLayout]() { return this.#layout; }
  #pasteBarrier = 0;
  #rejected = false;
  #cursor = Symbol();

  constructor(token, owner, { value = "", maxBytes = 65536, wrap = null } = {}) {
    if (token !== areaToken) throw new TypeError("Use ui.textArea({ value })");
    if (!Number.isInteger(maxBytes) || maxBytes < 1 || maxBytes > areaLimit)
      throw new RangeError("maxBytes must be an integer in 1..1048576");
    if (!["create", "destroy", "set", "insert", "text", "state", "event", "paste", "draw"]
      .every(op => typeof owner.wasm["tidal_textarea_" + op] === "function"))
      throw new Error("TextArea requires a matching tidal.wasm");
    const data = areaInput(owner, value, maxBytes);
    this.#ptr = data && owner.wasm.tidal_textarea_create(...data, maxBytes) >>> 0;
    if (!this.#ptr) throw new RangeError("Could not create TextArea. Check text, byte limit and memory.");
    this.#owner = owner;
    this.#limit = maxBytes;
    try {
      if (wrap !== null) this.wrap = wrap;
      owner.owned.add(this.#release);
    } catch (error) {
      this.#release();
      throw error;
    }
  }

  #release = () => {
    const owner = this.#owner;
    if (!owner) return;
    owner.ui._editorCursor(this.#cursor);
    owner.owned.delete(this.#release);
    owner.wasm.tidal_textarea_destroy(this.#ptr);
    this.#ptr = 0;
    this.#inputKey = undefined;
    this.#owner = undefined;
  };

  destroy() { this.#release(); }

  #open() {
    if (!this.#owner) throw new Error("TextArea is closed");
    return this.#owner;
  }

  get supportsStyled() {
    return !!(this.#owner?.ui.supportsWorkspace && this.#owner.wasm.tidal_textarea_draw_styled);
  }

  get wrap() {
    const { wasm } = this.#open();
    if (!wasm.tidal_textarea_wrap) throw new Error("TextArea wrap requires a matching tidal.wasm");
    const mode = wrapModes[wasm.tidal_textarea_wrap(this.#ptr)];
    if (mode === undefined) throw new Error("Cannot read TextArea wrap");
    return mode;
  }

  set wrap(value) {
    const { wasm, ui } = this.#open();
    const mode = wrapMode(value, true);
    if (!wasm.tidal_textarea_set_wrap) throw new Error("TextArea wrap requires a matching tidal.wasm");
    if (this.wrap === value) return;
    if (wasm.tidal_textarea_set_wrap(this.#ptr, mode) !== 1)
      throw new Error("Cannot set TextArea wrap. Check available memory and use a matching tidal.wasm.");
    this.#layout++;
    this.#screenRevision = undefined;
    ui._editorCursor(this.#cursor);
  }

  heightForWidth(width, maxRows = 0xffffffff) {
    const { wasm } = this.#open();
    if (!wasm.tidal_textarea_height) throw new Error("heightForWidth requires a matching tidal.wasm");
    if (!Number.isInteger(width) || width < 0 || width > 8192)
      throw new RangeError("Expected width in 0..8192");
    if (!Number.isInteger(maxRows) || maxRows < 0 || maxRows > 0xffffffff)
      throw new RangeError("Expected maxRows in 0..4294967295");
    const rows = wasm.tidal_textarea_height(this.#ptr, width, maxRows);
    if (rows < 0 || rows === 0xffffffff) throw new Error("Cannot measure TextArea height");
    return rows;
  }

  get state() {
    const { wasm, scratch } = this.#open();
    const ptr = scratch(5);
    if (!wasm.tidal_textarea_state(this.#ptr, ptr)) throw new Error("Cannot read TextArea state");
    const view = new DataView(wasm.memory.buffer, ptr, 20);
    return { row: view.getUint32(0, true), column: view.getUint32(4, true), lineCount: view.getUint32(8, true),
      selectionStart: view.getUint32(12, true), selectionEnd: view.getUint32(16, true) };
  }

  #read(op) {
    const { wasm, scratch } = this.#open();
    if (!wasm[op]) throw new Error("Reading selected text requires a matching tidal.wasm");
    const n = wasm[op](this.#ptr, 0, 0) >>> 0;
    if (n > this.#limit) throw new Error("Invalid TextArea length");
    if (!n) return "";
    const ptr = scratch(Math.ceil(n / 4));
    if (wasm[op](this.#ptr, ptr, n) !== n) throw new Error("Cannot read TextArea value");
    return areaDecoder.decode(new Uint8Array(wasm.memory.buffer, ptr, n));
  }
  get value() { return this.#read("tidal_textarea_text"); }
  get selectedText() { return this.#read("tidal_textarea_selected"); }
  set value(text) {
    this.#change("tidal_textarea_set", text);
    this.#inputKey = Symbol();
  }
  insert(text) { this.#change("tidal_textarea_insert", text); }

  // JS delivers whole pastes and can reject keys before calling Wasm.
  // Track those same edit effects even on older binaries.
  get submissionState() {
    this.#open();
    return this.#rejected ? "rejected" : "ready";
  }
  get canSubmit() { return !!this.#owner && !this.#rejected; }
  submission() { return this.submissionState === "ready" ? this.value : null; }
  acknowledgeRejection() {
    this.#open();
    const rejected = this.#rejected;
    this.#rejected = false;
    return rejected;
  }

  get revision() {
    const { wasm } = this.#open();
    if (!wasm.tidal_textarea_revision) throw new Error("revision requires a matching tidal.wasm");
    const token = wasm.tidal_textarea_revision(this.#ptr);
    if (!token) throw new Error("Cannot read TextArea revision");
    return BigInt.asUintN(64, token);
  }

  get modified() {
    const { wasm } = this.#open();
    if (!wasm.tidal_textarea_modified) throw new Error("modified requires a matching tidal.wasm");
    const result = wasm.tidal_textarea_modified(this.#ptr);
    if (result !== 0 && result !== 1) throw new Error("Cannot read TextArea modified state");
    return result === 1;
  }

  markSaved(revision = this.revision) {
    const { wasm } = this.#open();
    if (!wasm.tidal_textarea_mark_saved) throw new Error("markSaved requires a matching tidal.wasm");
    if (typeof revision !== "bigint") throw new TypeError("Expected a bigint revision");
    return revision > 0n && revision <= 0xffffffffffffffffn &&
      !!wasm.tidal_textarea_mark_saved(this.#ptr, revision);
  }

  find(query, { backward = false, ignoreCase = false, wrap = true } = {}) {
    const owner = this.#open();
    if (!owner.wasm.tidal_textarea_find) throw new Error("find requires a matching tidal.wasm");
    if (typeof backward !== "boolean" || typeof ignoreCase !== "boolean" || typeof wrap !== "boolean")
      throw new TypeError("Expected boolean backward, ignoreCase and wrap");
    const flags = (backward ? 1 : 0) | (ignoreCase ? 2 : 0) | (wrap ? 0 : 4);
    const data = areaInput(owner, query, 512);
    const result = data && owner.wasm.tidal_textarea_find(this.#ptr, ...data, flags);
    if (result !== 0 && result !== 1) throw new RangeError("Expected a Unicode query of at most 512 UTF-8 bytes");
    if (result) this.#pasteBarrier = owner.inputSequence();
    return result === 1;
  }

  selectBytes(anchor, cursor = anchor) {
    const { wasm } = this.#open();
    if (!wasm.tidal_textarea_select) throw new Error("selectBytes requires a matching tidal.wasm");
    if (!Number.isInteger(anchor) || anchor < 0 || anchor > this.#limit ||
        !Number.isInteger(cursor) || cursor < 0 || cursor > this.#limit ||
        !wasm.tidal_textarea_select(this.#ptr, anchor, cursor))
      throw new RangeError("Expected UTF-8 byte offsets on code point boundaries");
    this.#pasteBarrier = this.#owner.inputSequence();
  }

  moveTo(row, column, extend = false) {
    const { wasm } = this.#open();
    if (!wasm.tidal_textarea_move_to) throw new Error("moveTo requires a matching tidal.wasm");
    if (typeof extend !== "boolean") throw new TypeError("Expected boolean extend");
    if (!Number.isSafeInteger(row) || row < 0 || !Number.isSafeInteger(column) || column < 0)
      throw new RangeError("Expected nonnegative row and cell column");
    if (!wasm.tidal_textarea_move_to(this.#ptr, Math.min(row, 0xffffffff), Math.min(column, 0xffffffff), Number(extend)))
      throw new Error("Cannot move TextArea cursor");
    this.#pasteBarrier = this.#owner.inputSequence();
  }

  #change(op, text) {
    const owner = this.#open();
    const data = areaInput(owner, text, this.#limit);
    if (!data || !owner.wasm[op](this.#ptr, ...data))
      throw new RangeError("TextArea rejected text. Check Unicode, control characters and byte limit.");
    this.#pasteBarrier = owner.inputSequence();
    if (text.length || op === "tidal_textarea_set") this.#rejected = false;
  }

  cancelPaste() {
    const owner = this.#open();
    // Node assembles paste chunks outside the native editor. Invalidate
    // only deliveries that began before this call, even on older Wasm.
    this.#pasteBarrier = owner.inputSequence();
    owner.wasm.tidal_textarea_cancel_paste?.(this.#ptr);
  }

  // Cancel the native gesture without extending the selection to a guessed
  // release cell. This does not dispatch a focus change to the application.
  cancelPointer() {
    if (this.#owner) this.#event([3, 0, 0, 0, 0, 0]);
  }

  #event(words) {
    const owner = this.#open();
    return owner.wasm.tidal_textarea_event(this.#ptr, owner.words(words));
  }

  handle(event) {
    // Focus.dispatch exposes consumption, not the native edit effect. Keep
    // rejection visible across navigation, focus changes and redraws.
    const effect = this.#handle(event);
    if (effect === "rejected") this.#rejected = true;
    if (effect === "edited") this.#rejected = false;
    return effect;
  }

  #handle(event) {
    const input = { ...event };
    const owner = this.#open();
    const tag = owner.inputStarts.get(event);
    if (tag?.start < this.#pasteBarrier) {
      tag.stale = true;
      return "ignored";
    }
    let result;
    if (input.type === "paste") {
      const data = input.truncated ? undefined : areaInput(owner, input.text, this.#limit);
      result = owner.wasm.tidal_textarea_paste(this.#ptr, ...(data ?? [0, 0]), Number(!data));
    } else {
      if (input.type === "mouse" && (input.cancelled || this.#screenRevision !== owner.revision())) {
        this.cancelPointer();
        return "ignored";
      }
      if (input.type === "key" && input.code === "char") {
        const s = input.text;
        if (typeof s !== "string" || unpaired.test(s) || s.length !== (s.codePointAt(0) > 65535 ? 2 : 1))
          return "rejected";
      }
      result = this.#event(owner.eventWords(input));
    }
    const effect = areaEffects[result];
    if (!effect) throw new RangeError("Invalid TextArea event");
    // Routed keys and clicks can also move a pending paste or IME edit
    // to a new selection. A fresh edit may follow this exact commit.
    if (effect === "moved" || effect === "edited") this.#pasteBarrier = owner.inputSequence();
    if (tag && effect === "edited") tag.committed = this.#pasteBarrier;
    return effect;
  }

  draw(area, options = {}) {
    const owner = this.#open();
    if (this.#screenRevision !== undefined && this.#screenRevision !== owner.revision()) this.cancelPointer();
    owner.drawEditor(area, options, this.#cursor,
      (rect, focused, colors) => this.#open().wasm.tidal_textarea_draw(this.#ptr, owner.ctx, rect, focused, colors),
      owner.wasm.tidal_textarea_draw_styled && ((rect, system, state) =>
        this.#open().wasm.tidal_textarea_draw_styled(this.#ptr, owner.ctx, rect, system, state)));
    this.#screenRevision = owner.revision();
  }
}

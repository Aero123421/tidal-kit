// The creating screen owns the Wasm instance and releases any remaining
// pickers. No borrowed label strings, event buffers or result views survive.
const pickerToken = Symbol("Picker");
const pickerEncoder = new TextEncoder();
const pickerDecoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const pickerInvalid = /[\ud800-\udfff]/u;
const pickerLimit = 131072, pickerBytes = 16 << 20, pickerQuery = 1024;
const pickerEffects = ["ignored", "changed", "cancelled", "rejected"];
const confirmations = [undefined, "current", "checked", "pendingPaste", "rejected",
  "tooSmall", "stale", "noMatches", "unreadable"];
const pickerOps = ["destroy", "count", "selected", "query", "reset", "event", "draw"];
const pickerMultiOps = ["create_multi", "checked", "is_checked", "set_checked"];

function packPicker(owner, labels, create) {
  if (typeof labels === "string") throw new TypeError("Expected an iterable of labels");
  const items = [];
  let units = 0;
  for (const label of labels) {
    if (items.length === pickerLimit) throw new RangeError("Too many picker labels");
    if (typeof label !== "string") throw new TypeError("Expected string labels");
    units += label.length + 1;
    if (units > pickerBytes) throw new RangeError("Picker labels exceed 16 MiB");
    if (label.includes("\0") || pickerInvalid.test(label)) throw new RangeError("Invalid picker label");
    items.push(label);
  }
  // Do not hold a view while iterating application code. It can resize
  // memory or destroy the screen. Only small inputs stay in screen scratch.
  const capacity = Math.min(pickerBytes, units * 3);
  const large = capacity > 1 << 20;
  const scratch = owner.scratch(large ? 0 : Math.ceil(capacity / 4));
  const ptr = large ? owner.wasm.tidal_alloc(capacity) >>> 0 : scratch;
  if (!ptr) throw new Error("Picker label allocation failed");
  try {
    const text = items.length ? items.join("\0") + "\0" : "";
    const bytes = new Uint8Array(owner.wasm.memory.buffer, ptr, capacity);
    const { read, written } = pickerEncoder.encodeInto(text, bytes);
    if (read !== text.length) throw new RangeError("Picker labels exceed 16 MiB");
    const handle = create(ptr, written) >>> 0;
    if (!handle) throw new Error("Picker allocation failed");
    return handle;
  } finally {
    if (large) owner.wasm.tidal_free(ptr, capacity);
  }
}

export function createPicker(owner, labels, options) {
  return new Picker(pickerToken, owner, labels, options);
}

// The recorder checks the private brand without probing a custom painter.
export let inspectPickerConfirmation;

export class Picker {
  #owner;
  #ptr;
  #multiple;
  #revision;
  #cursor = Symbol();

  constructor(token, owner, labels, { multiple = false } = {}) {
    if (token !== pickerToken) throw new TypeError("Use ui.picker(labels)");
    if (typeof multiple !== "boolean") throw new TypeError("Expected boolean multiple");
    const ops = multiple ? pickerMultiOps : ["create"];
    if (![...pickerOps, ...ops].every(op => typeof owner.wasm["tidal_picker_" + op] === "function"))
      throw new Error("Picker requires a matching tidal.wasm");
    const create = multiple ? owner.wasm.tidal_picker_create_multi : owner.wasm.tidal_picker_create;
    this.#ptr = packPicker(owner, labels, create);
    this.#owner = owner;
    this.#multiple = multiple;
    owner.owned.add(this.#release);
  }

  #release = () => {
    const owner = this.#owner;
    if (!owner) return;
    owner.ui._editorCursor(this.#cursor);
    owner.owned.delete(this.#release);
    owner.wasm.tidal_picker_destroy(this.#ptr);
    this.#ptr = 0;
    this.#owner = undefined;
  };

  destroy() { this.#release(); }

  #open(multi = false) {
    if (!this.#owner) throw new Error("Picker is closed");
    if (multi && !this.#multiple) throw new TypeError("Checks require multiple: true");
    return this.#owner;
  }

  get supportsStyled() {
    return !!(this.#owner?.ui.supportsWorkspace && this.#owner.wasm.tidal_picker_draw_styled);
  }
  get supportsConfirmation() {
    return typeof this.#owner?.wasm.tidal_picker_confirmation === "function";
  }

  static {
    inspectPickerConfirmation = picker => {
      if (!(#owner in picker) || !picker.#owner) return;
      const owner = picker.#owner;
      const check = owner.wasm.tidal_picker_confirmation;
      if (typeof check !== "function") return;
      // Match handle(): the native picker only learns of a resize on draw.
      if (picker.#revision !== undefined && picker.#revision !== owner.revision()) return "stale";
      const n = check(picker.#ptr);
      if (!Number.isInteger(n) || n < 1 || n >= confirmations.length)
        throw new Error("Invalid picker confirmation");
      return confirmations[n];
    };
  }
  get confirmation() {
    this.#open();
    const state = inspectPickerConfirmation(this);
    if (!state) throw new Error("Picker confirmation requires a matching tidal.wasm");
    return state;
  }
  get canConfirm() {
    const state = this.confirmation;
    return state === "current" || state === "checked";
  }
  get multiple() { return this.#multiple; }
  get count() { return this.#open().wasm.tidal_picker_count(this.#ptr); }
  get selected() {
    const n = this.#open().wasm.tidal_picker_selected(this.#ptr);
    return n ? n - 1 : null;
  }
  get query() {
    const { wasm, scratch } = this.#open();
    const ptr = scratch(pickerQuery / 4);
    const n = wasm.tidal_picker_query(this.#ptr, ptr, pickerQuery) >>> 0;
    if (n > pickerQuery) throw new Error("Cannot read picker query");
    return pickerDecoder.decode(new Uint8Array(wasm.memory.buffer, ptr, n));
  }

  get reviewing() {
    const { wasm } = this.#open();
    return this.#multiple && wasm.tidal_picker_reviewing?.(this.#ptr) === 1;
  }
  setReviewEnabled(enabled) {
    const { wasm } = this.#open(true);
    if (typeof enabled !== "boolean") throw new TypeError("Expected boolean enabled");
    if (!wasm.tidal_picker_set_review_enabled || !wasm.tidal_picker_reviewing) {
      if (enabled) throw new Error("Picker review requires a matching tidal.wasm");
      return;
    }
    if (!wasm.tidal_picker_set_review_enabled(this.#ptr, Number(enabled)))
      throw new Error("Cannot change picker review mode");
  }

  get checkedCount() {
    const n = this.#open(true).wasm.tidal_picker_checked(this.#ptr, 0, 0) >>> 0;
    if (n > pickerLimit) throw new Error("Cannot count checked labels");
    return n;
  }
  get checked() {
    const n = this.checkedCount;
    if (!n) return [];
    const { wasm, scratch } = this.#owner;
    const ptr = scratch(n);
    if (wasm.tidal_picker_checked(this.#ptr, ptr, n) !== n) throw new Error("Cannot read checked labels");
    const data = new DataView(wasm.memory.buffer, ptr, n * 4);
    const result = new Array(n);
    for (let i = 0; i < n; i++) result[i] = data.getUint32(i * 4, true);
    return result;
  }
  isChecked(index) {
    const { wasm } = this.#open(true);
    if (!Number.isInteger(index) || index < 0 || index >= pickerLimit) throw new RangeError("Invalid picker index");
    const value = wasm.tidal_picker_is_checked(this.#ptr, index);
    if (value !== 0 && value !== 1) throw new RangeError("Invalid picker index");
    return !!value;
  }
  setChecked(index, checked = true) {
    const { wasm } = this.#open(true);
    if (typeof checked !== "boolean") throw new TypeError("Expected boolean checked");
    if (!Number.isInteger(index) || index < 0 || index >= pickerLimit ||
        !wasm.tidal_picker_set_checked(this.#ptr, index, Number(checked))) throw new RangeError("Invalid picker index");
  }
  reset() {
    const owner = this.#open();
    owner.ui._editorCursor(this.#cursor);
    owner.wasm.tidal_picker_reset(this.#ptr);
  }

  #event(words) {
    const owner = this.#open();
    return owner.wasm.tidal_picker_event(this.#ptr, owner.words(words));
  }
  cancelPointer() {
    if (this.#owner) this.#event([3, 0, 0, 0, 0, 0]);
  }

  #paste(text, truncated) {
    if (typeof text !== "string") throw new TypeError("Expected paste text");
    const bytes = truncated || text.length > pickerQuery || pickerInvalid.test(text)
      ? null : pickerEncoder.encode(text);
    // Send an invalid UTF-8 byte on truncation so the native rejection
    // persists through navigation of the caret and a following Enter.
    this.#event([4, 0, 0, 0, 0, 0]);
    for (const byte of bytes && bytes.length <= pickerQuery ? bytes : [255])
      this.#event([5, 0, byte, 0, 0, 0]);
    return this.#event([6, 0, 0, 0, 0, 0]);
  }

  handle(event) {
    const input = { ...event };
    const owner = this.#open();
    const stale = owner.revision() !== this.#revision;
    if (input.type === "mouse" && (input.cancelled || stale)) {
      this.cancelPointer();
      return { type: "ignored" };
    }
    // Before the first draw, headless keyboard selection is valid. After
    // resize, wait for the new layout before committing or changing checks.
    if (stale && this.#revision !== undefined && input.type === "key") {
      const toggle = input.code === "tab" || input.code === "f2" ||
        (input.ctrl && input.code === "char" && (input.text === "t" || input.text === "T"));
      const extend = input.shift && ["up", "down", "page_up", "page_down"].includes(input.code);
      if (input.code === "enter" || (this.#multiple && (toggle || extend))) return { type: "ignored" };
    }
    let n;
    if (input.type === "paste") n = this.#paste(input.text, input.truncated);
    else if (input.type === "key" && input.code === "char" &&
        (typeof input.text !== "string" || pickerInvalid.test(input.text) ||
          input.text.length !== (input.text.codePointAt(0) > 65535 ? 2 : 1)))
      n = this.#paste("", true);
    else n = this.#event(owner.eventWords(input));
    if (pickerEffects[n]) return { type: pickerEffects[n] };
    if (n === 4 + pickerLimit && this.#multiple) return { type: "confirmed", indices: this.checked };
    if (n >= 4 && n < 4 + pickerLimit && !this.#multiple) return { type: "chosen", index: n - 4 };
    throw new RangeError("Invalid Picker event");
  }

  draw(area, options = {}) {
    const owner = this.#open();
    if (this.#revision !== undefined && this.#revision !== owner.revision()) this.cancelPointer();
    owner.drawEditor(area, options, this.#cursor,
      (rect, focused, colors) => this.#open().wasm.tidal_picker_draw(this.#ptr, owner.ctx, rect, focused, colors),
      owner.wasm.tidal_picker_draw_styled && ((rect, system, state) =>
        this.#open().wasm.tidal_picker_draw_styled(this.#ptr, owner.ctx, rect, system, state)));
    this.#revision = owner.revision();
  }
}

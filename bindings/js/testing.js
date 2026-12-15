// A manually stepped Node host. No process state, TTY or timers.
import { kittyDecks } from "./fit-kitty.js";
import { Tidal } from "./index.js";
import { decoder } from "./app.js";
import { codes, createDecoder, disposeScreen, drawFrame, rowLimit, syncResult, focusedInputGate,
  inputSequence, inputStarts } from "./input.js";

const token = Symbol();
function heightWithin(height, maxRows) {
  return Number.isInteger(height) ? Math.min(height, maxRows) : height;
}
function sync(result) {
  syncResult(result, "TestScreen draw and event callbacks");
}

export class TestScreen {
  #ui;
  #app;
  #busy = false;
  #closed = false;
  #stopped = false;
  #dirty = true;
  #focused = true;
  #gate;
  #parser;
  // The decoder carries the frame at ESC through a partial mouse report.
  // A repaint with identical output and ownership keeps the report valid.
  #painted;
  #visible = 0;
  #held;
  #discard;
  #read;
  #time = 0;
  #running = () => !this.stopped;
  #controls = Object.freeze({
    stop: () => { this.#stopped = true; },
    redraw: () => { this.#dirty = true; },
  });

  static async create(options) {
    const { width = 80, height = 24, mode = "rgb", wasm, draw, onDispose, overlay, reducedMotion = false } = options;
    if (typeof reducedMotion !== "boolean") throw new TypeError("Expected boolean reducedMotion");
    if (typeof draw !== "function") throw new TypeError("Expected draw(ui, frame)");
    if (onDispose !== undefined && typeof onDispose !== "function") throw new TypeError("Expected onDispose(ui)");
    if (overlay && (typeof overlay.present !== "function" || typeof overlay.close !== "function"))
      throw new TypeError("Expected an overlay with present and close");
    const { inlineRows = 0, maxPasteBytes = 65536 } = options;
    if (!Number.isInteger(maxPasteBytes) || maxPasteBytes < 0 || maxPasteBytes > 1048576)
      throw new RangeError("maxPasteBytes must be 0..1048576");
    const gate = focusedInputGate(options.focusedInput);
    const maxRows = rowLimit(inlineRows, options);
    const ui = await Tidal.create(width, heightWithin(height, maxRows), wasm);
    try {
      ui.setMode(mode);
      const panes = kittyDecks.has(overlay) && await ui._deckPanes(overlay);
      return new TestScreen(token, ui, { ...options, inlineRows, maxRows, maxPasteBytes, reducedMotion, overlay: panes || overlay }, gate);
    } catch (err) {
      ui.destroy();
      throw err;
    }
  }

  constructor(t, ui, app, gate) {
    if (t !== token) throw new TypeError("Use TestScreen.create()");
    this.#ui = ui;
    this.#app = app;
    this.#gate = gate;
  }
  get stopped() { return this.#stopped || this.#closed; }
  get pending() { return !this.stopped && this.#dirty; }
  cellAt(x, y) {
    this.#check();
    return this.#ui.cellAt(x, y);
  }
  snapshotSvg(options) {
    this.#check();
    return this.#ui.snapshotSvg(options);
  }
  get textCursor() {
    this.#check();
    const cursor = this.#ui.textCursor;
    return this.#app.inlineRows && cursor?.y ? null : cursor;
  }
  #check() {
    if (this.stopped) throw new Error("TestScreen stopped");
    if (this.#busy) throw new Error("TestScreen is busy. Await the current frame first.");
  }
  resize(width, height) {
    this.#check();
    const revision = this.#ui.sizeRevision;
    this.#ui.resize(width, heightWithin(height, this.#app.maxRows));
    if (this.#ui.sizeRevision === revision) return this.#invalidate();
    this.#discard ??= "cancelled";
    try { this.#cancelHold(); }
    finally {
      this.#gate?.cancel();
      this.#invalidate();
    }
  }
  #invalidate() {
    this.#dirty = true;
    this.#ui.invalidate();
    this.#app.overlay?.invalidate?.();
  }
  dispatch(event) {
    this.#check();
    this.#busy = true;
    try { this.#deliver(event); }
    finally { this.#busy = false; }
  }
  #deliver(event) {
    if (this.#app.inlineRows && event.type === "mouse") return;
    if ((this.#app.quitOnCtrlC ?? true) && event.type === "key" && event.ctrl &&
        !event.alt && !event.shift && event.text === "c") return this.#controls.stop();
    if (this.#gate && !this.#gate.accepts(event, this.#focused)) return;
    if (this.#held && event.type === "mouse" && event.kind === "release" &&
        (event.button === "left" || event.button === "none")) this.#held = undefined;
    if (event.type === "focus") {
      if (!this.#read && event.focused !== this.#focused) this.#visible++;
      this.#focused = event.focused;
      if (event.focused) this.#invalidate();
      else if (this.#held) {
        this.#held = undefined;
        this.#discard = "cancelled";
      }
    }
    this.#dirty = true;
    const { onEvent } = this.#app;
    sync(onEvent?.(event, this.#controls));
  }
  #cancelHold() {
    const held = this.#held;
    this.#held = undefined;
    if (!held) return;
    const event = { ...held, kind: "release", cancelled: true };
    if (this.#read) this.#deliver(event);
    else this.dispatch(event);
  }
  #decoded(event, layout, visible) {
    if (this.stopped) return;
    const read = this.#read, origin = inputStarts.get(event);
    // Focus marks a paste stale during dispatch. Suppress only immediately
    // adjacent plain Enter reports from this same terminal read.
    if (event.type === "key" && event.code === "enter") {
      if (read.stale || (read.paste?.stale && !event.ctrl && !event.alt && !event.shift)) return;
    }
    read.paste = event.type === "paste" ? origin : undefined;
    if (event.type !== "mouse") return this.#deliver(event);
    if (this.#app.inlineRows) return;

    const left = event.button === "left";
    const press = left && event.kind === "press";
    const release = event.kind === "release" && (left || event.button === "none");
    const stale = layout === undefined || layout !== this.#ui.sizeRevision;
    if (press) {
      read.stale = stale || visible !== this.#visible;
      this.#discard = read.stale ? "unseen" : undefined;
      if (read.stale) this.#cancelHold();
    }
    if (release && this.#discard === "unseen") {
      read.stale = true;
      this.#discard = "cancelled";
      return;
    }
    if (stale || (this.#discard && (left || (release && !this.#gate)))) return;
    if (this.#held && event.kind === "move" && event.button === "none") {
      this.#held = undefined;
      this.#discard = "cancelled";
    }
    if (left && !release && (press || this.#held) && (!this.#gate || this.#focused)) this.#held = { ...event };
    this.#deliver(event);
    // The same cells can now belong to another editor or dialog.
    if (origin?.stale) {
      this.#held = undefined;
      read.stale = true;
      this.#discard = "unseen";
    }
  }
  feed(bytes) {
    this.#check();
    if (!(bytes instanceof Uint8Array)) throw new TypeError("Expected Uint8Array input");
    this.#decode(bytes);
  }
  timeout() {
    this.#check();
    if (this.#parser) this.#decode();
  }
  #decode(bytes) {
    this.#busy = true;
    try {
      this.#parser ??= this.#ui[createDecoder](decoder, this.#decoded.bind(this), this.#app.maxPasteBytes);
      this.#read = { layout: this.#painted, visible: this.#visible, received: inputSequence() };
      if (bytes) this.#parser.feedPart(bytes, 0, () => this.stopped, this.#read);
      else this.#parser.timeout();
    } finally {
      this.#read = undefined;
      this.#busy = false;
    }
  }
  press(key, { ctrl = false, shift = false, alt = false } = {}) {
    if (typeof key !== "string") throw new TypeError("Expected a key");
    const char = key.length <= 2 && [...key].length === 1 && !/^[\ud800-\udfff]$/u.test(key);
    if (!char && (key === "char" || !codes.includes(key)))
      throw new RangeError("Expected a named key or one Unicode scalar");
    this.dispatch({ type: "key", code: char ? "char" : key, text: char ? key : "", ctrl, shift, alt });
  }
  paste(text, truncated = false) {
    if (typeof text !== "string") throw new TypeError("Expected paste text");
    this.dispatch({ type: "paste", text, truncated });
  }
  async render(delta = 0) {
    this.#check();
    if (!Number.isFinite(delta) || delta < 0 || !Number.isFinite(this.#time + delta))
      throw new RangeError("Expected a finite nonnegative delta in seconds");
    this.#busy = true;
    this.#dirty = false;
    const ui = this.#ui, { draw, overlay, reducedMotion } = this.#app;
    const time = this.#time + delta;
    try {
      sync(overlay?.begin?.());
      const frame = { ...this.#controls, focused: this.#focused, reducedMotion, delta, time };
      const requestedFps = drawFrame(ui, draw, frame, this.#running);
      sync(overlay?.prepare?.(ui));
      if (!this.#focused) ui._editorCursor();
      const ansi = this.#app.inlineRows ? ui.renderInline() : ui.render();
      const text = ui.snapshot();
      let imageBytes = 0;
      if (!this.stopped) await overlay?.present(async bytes => { imageBytes += bytes.byteLength; });
      this.#painted = ui.sizeRevision;
      if (ansi.length) this.#visible++;
      this.#time = time;
      if (requestedFps) this.#dirty = true;
      return { text, rows: text.split("\n"), ansi, imageBytes, time, requestedFps };
    } catch (err) {
      this.#painted = undefined;
      this.#invalidate();
      throw err;
    } finally {
      this.#busy = false;
    }
  }
  async close() {
    if (this.#closed) return;
    if (this.#busy) throw new Error("Await the current frame before closing");
    this.#closed = true;
    this.#parser?.destroy();
    this.#parser = undefined;
    const { overlay, onDispose } = this.#app;
    this.#app = null;
    let completed = false;
    try {
      await overlay?.close(async () => {});
      completed = true;
    } finally {
      disposeScreen(this.#ui, onDispose, completed);
    }
  }
}

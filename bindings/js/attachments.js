import { imageVersions } from "./abi.js";
import { rasterize } from "./image-cells.js";
import { cellDecks, fitKitty, kittyDecks, localGraphics } from "./fit-kitty.js";
import { Region, Tidal } from "./index.js";
import { kittyFrame } from "./image-panes.js";
import * as events from "node:events";
import { Worker } from "node:worker_threads";
import { PixelSurface, KittyPresenter } from "./pixels.js";

const MiB = 1024 * 1024;
function check(n, limit, field, min = 1) {
  if (!Number.isSafeInteger(n) || n < min || n > limit) throw new RangeError(field);
  return n;
}
function key(id) {
  if (typeof id !== "string" || !id.length || id.length > 256) throw new TypeError("Invalid attachment ID");
}
function same(a, b) {
  return a && b && a.seq === b.seq && a.x === b.x && a.y === b.y && a.cols === b.cols && a.rows === b.rows;
}
const token = Symbol("ImageDeck");

// Bit order is upper left, upper right, lower left, lower right. Tidal's
// width table gives all sixteen glyphs one column, including both diagonals.
const blocks = " ▘▝▀▖▌▞▛▗▚▐▜▄▙▟█";
const previewLimit = 2 * MiB;

function paintCells(ui, data, x, y, cols, rows) {
  const style = { fg: 0, bg: 0 };
  let at = 0;
  for (let row = 0; row < rows; row++) {
    const end = at + 2 * cols;
    while (at < end) {
      const start = at, glyph = data[at], bg = data[at + 1];
      do { at += 2; } while (at < end && data[at] === glyph && data[at + 1] === bg);
      style.fg = glyph & 0xffffff;
      style.bg = bg;
      ui.fill(x + cols - (end - start) / 2, y + row, (at - start) / 2, 1, blocks[glyph >>> 24], style);
    }
  }
}

// Store RGB thumbnails and bounded cell previews. The worker and one waiting slot bound
// producer pressure independently of the number of submissions per second.
export class ImageDeck {
  #cache = new Map();
  #bytes = 0;
  #seq = 0;
  #config;
  #worker;
  #input;
  #stop = new Int32Array(new SharedArrayBuffer(4));
  #backlog;
  #active;
  #waiting;
  #disposed = false;
  #sixel;
  #mode;
  #slots = [];
  #previews = [];
  #filtering;
  #spare;
  #redraw;
  #dirty = true;
  #desired = [];
  #busy = false;
  #epoch = 0;
  #stats = { evictions: 0, superseded: 0, decoded: 0, reused: 0, sent: 0, bytes: 0 };

  static async create({ mode = "auto", maxEntries = 12, maxBytes = 8 * MiB,
    maxWidth = 960, maxHeight = 720, maxInputBytes = 16 * MiB, allowTall = false,
    background = 0xffffff, maxVisible = 3, compression = true, progressive = true, cellWidth = 8, cellHeight = 16 } = {}) {
    if (!["auto", "cells", "mono", "kitty", "sixel"].includes(mode)) throw new RangeError("mode");
    if (typeof allowTall !== "boolean") throw new TypeError("allowTall");
    if (typeof compression !== "boolean") throw new TypeError("compression");
    if (typeof progressive !== "boolean") throw new TypeError("progressive");
    check(maxEntries, 1024, "maxEntries");
    check(maxBytes, 256 * MiB, "maxBytes", 3);
    check(maxWidth, 8192, "maxWidth");
    check(maxHeight, 8192, "maxHeight");
    check(maxWidth * maxHeight, 8388608, "maxPixels");
    check(maxInputBytes, 16 * MiB, "maxInputBytes");
    check(background, 0xffffff, "background", 0);
    check(maxVisible, 8, "maxVisible");
    if (mode === "auto") mode = process.env.NO_COLOR || process.env.TERM === "dumb" ? "mono"
      : process.stdout.isTTY && localGraphics(process.env) ? "kitty" : "cells";
    const sixel = mode === "sixel" ? new (await import("./sixel.js")).SixelPresenter(
      check(cellWidth, 256, "cellWidth"), check(cellHeight, 256, "cellHeight")) : undefined;
    const deck = new ImageDeck(token, mode, { maxEntries, maxBytes, maxWidth,
      maxHeight, maxInputBytes, allowTall, background, maxVisible, compression, progressive });
    deck.#sixel = sixel;
    return deck;
  }
  constructor(k, mode, config) {
    if (k !== token) throw new TypeError("Use ImageDeck.create()");
    this.#mode = mode;
    this.#config = config;
    if (mode === "cells") cellDecks.add(this);
    if (mode === "kitty") kittyDecks.set(this, {
      compression: config.compression, limit: config.maxVisible, stats: this.#stats,
    });
  }
  #assertOpen() {
    if (this.#disposed) throw new Error("ImageDeck closed");
  }
  get mode() { return this.#mode; }
  get ids() { return [...this.#cache.keys()]; }
  get stats() {
    return { ...this.#stats, entries: this.#cache.size, cachedBytes: this.#bytes,
      pending: Number(!!this.#active) + Number(!!this.#waiting) };
  }
  digest(id) {
    return this.#cache.get(id)?.digest;
  }
  info(id) {
    const item = this.#cache.get(id);
    return item && { width: item.width, height: item.height, bytes: item.rgb.byteLength };
  }
  #commit(id, seq, { rgb, width, height, digest, ready }, adopt = false) {
    const cfg = this.#config;
    if (rgb.byteLength > cfg.maxBytes) throw new RangeError("Thumbnail exceeds maxBytes");
    // Repeated notifications for the same file must not retransmit a full raster.
    const old = this.#cache.get(id);
    if (old && old.width === width && old.height === height &&
        Buffer.compare(old.rgb, new Uint8Array(rgb.buffer, rgb.byteOffset, rgb.byteLength)) === 0) {
      this.#cache.delete(id);
      old.digest = digest;
      this.#cache.set(id, old);
      return;
    }
    // A resize or another paint may have retired the layout while the
    // worker ran. Only replace an existing, visible, equal-size preview.
    const replace = ready && this.#previews.some(p => p.seq === old?.seq && p.visible &&
      p.cols === ready.cols && p.rows === ready.rows);
    let recycled, spare;
    const retire = name => {
      const entry = this.#cache.get(name);
      if (!entry) return;
      if (entry.rgb.byteLength === rgb.byteLength && !entry.immutable &&
          !this.#desired.some(t => t.item === entry))
        recycled = entry.rgb;
      if (entry.rgb !== rgb && entry.immutable &&
          (this.#mode === "kitty" || entry.rgb.buffer instanceof SharedArrayBuffer))
        spare = entry.rgb;
      this.#bytes -= entry.rgb.byteLength;
      this.#forgetPreview(entry);
      this.#cache.delete(name);
    };
    retire(id);
    while (this.#cache.size >= cfg.maxEntries || this.#bytes + rgb.byteLength > cfg.maxBytes) {
      const oldest = this.#cache.keys().next().value;
      retire(oldest);
      this.#stats.evictions++;
    }
    const owned = adopt ? rgb : recycled ?? new Uint8Array(rgb.byteLength);
    if (!adopt) owned.set(rgb);
    // Large worker results are immutable. Verified history keys can share
    // their bytes and upload token, but each still pays the full cache cost.
    // Mutable storage always gets a new identity when recycled.
    if (this.#mode === "kitty" && (!adopt || !imageVersions.has(owned))) imageVersions.set(owned, Symbol());
    this.#cache.set(id, { width, height, rgb: owned, seq, digest, immutable: adopt });
    this.#bytes += rgb.byteLength;
    if (replace) this.#previews.unshift({ id, seq, ...ready, visible: false, draft: false });
    // A pinned history key may share the pixels. A manual frame can also
    // outlive every cache key between draw() and present(). Detaching the
    // backing store is safe only after both have let go of the pixels.
    if (spare && !this.#desired.some(t => t.item.rgb === spare)) {
      for (const entry of this.#cache.values()) if (entry.rgb === spare) return;
      this.#spare = new WeakRef(spare.buffer);
    }
  }
  putRGB(id, width, height, bytes) {
    this.#assertOpen();
    key(id);
    check(width, this.#config.maxWidth, "width");
    check(height, this.#config.maxHeight, "height");
    if (!(bytes instanceof Uint8Array || bytes instanceof Uint8ClampedArray) ||
        bytes.byteLength !== width * height * 3) throw new TypeError("Expected packed RGB24");
    if (bytes.byteLength > this.#config.maxBytes) throw new RangeError("Image exceeds maxBytes");
    this.#commit(id, ++this.#seq, { width, height, rgb: bytes });
    if (this.#active?.id === id) this.#cancel(this.#active);
    if (this.#waiting?.id === id) this.#cancel(this.#waiting);
  }
  #cancel(job) {
    if (!job || job.cancelled) return;
    job.cancelled = true;
    job.unsubscribe?.();
    this.#stats.superseded++;
    if (job === this.#active) Atomics.store(this.#stop, 0, 1);
    if (job === this.#waiting) this.#waiting = undefined;
    job.resolve(false);
  }
  async loadPNG(id, bytes, {sha256, latest = false, transfer = false, signal} = {}) {
    if (sha256 !== undefined && (typeof sha256 !== "string" || !/^[0-9a-f]{64}$/i.test(sha256)))
      throw new TypeError("Expected 64 hexadecimal SHA-256 digits");
    if (typeof latest !== "boolean" || typeof transfer !== "boolean")
      throw new TypeError("latest and transfer must be booleans");
    if (signal !== undefined && !(signal instanceof AbortSignal)) throw new TypeError("Expected an AbortSignal");
    this.#assertOpen();
    key(id);
    if (!(bytes instanceof Uint8Array)) throw new TypeError("Expected PNG bytes");
    const n = bytes.byteLength;
    if (!n || n > this.#config.maxInputBytes)
      throw new RangeError(`PNG byte length ${n} outside 1..${this.#config.maxInputBytes}`);
    if (signal?.aborted) return false;
    let input;
    if (transfer) {
      // Never detach adjacent slices, pooled Node buffers or shared memory.
      const buffer = bytes.buffer;
      if (!(buffer instanceof ArrayBuffer) || buffer.byteLength !== n || bytes.byteOffset !== 0)
        throw new TypeError("transfer requires a whole, transferable ArrayBuffer");
      input = new Uint8Array(structuredClone(buffer, {transfer: [buffer]}));
      if (buffer.byteLength !== 0) throw new TypeError("Expected a transferable ArrayBuffer");
    } else {
      // Snapshot mutable input once. Swap the two staging buffers only when
      // the worker has stopped reading the previous one.
      if (!this.#backlog || this.#backlog.byteLength < n) {
        // Consecutive screenshots often differ by only a few encoded bytes.
        // Keep small inputs small, and grow larger slots in 64 KiB increments.
        const capacity = n < 65536 ? n : Math.ceil(n / 65536) * 65536;
        this.#backlog = new SharedArrayBuffer(Math.min(capacity, this.#config.maxInputBytes));
      }
      input = new Uint8Array(this.#backlog, 0, n);
      input.set(bytes);
    }
    return new Promise((resolve, reject) => {
      this.#cancel(this.#waiting);
      if (latest && this.#active?.latest) this.#cancel(this.#active);
      const job = this.#waiting = { id, seq: ++this.#seq, input, transfer, latest,
        sha256: sha256?.toLowerCase(), resolve, reject };
      if (signal) {
        const cancel = () => this.#cancel(job);
        if (events.addAbortListener) {
          const subscription = events.addAbortListener(signal, cancel);
          job.unsubscribe = () => subscription[Symbol.dispose]();
        } else {
          // Node 20.0 through 20.4.
          signal.addEventListener("abort", cancel, {once: true});
          job.unsubscribe = () => signal.removeEventListener("abort", cancel);
        }
      }
      this.#dispatch();
    });
  }
  // A pin only selects a candidate. The worker still hashes the copied input
  // and rejects mismatches before reporting an unchanged PNG.
  #candidate({id, sha256}) {
    const current = this.#cache.get(id);
    if (!sha256 || current?.digest === sha256) return current;
    for (const entry of this.#cache.values()) {
      if (entry.digest === sha256) return entry;
    }
  }
  #dispatch() {
    if (this.#active || this.#disposed) return;
    // Let one visible thumbnail finish between background decodes. Keep
    // both PNG slots available even when the worker is filtering cells.
    this.#refine();
    if (!this.#waiting) return;
    const job = this.#active = this.#waiting;
    this.#waiting = undefined;
    if (!job.transfer) {
      this.#backlog = this.#input;
      this.#input = job.input.buffer;
    }
    if (this.#filtering) {
      if (job.latest) Atomics.store(this.#stop, 0, 1);
      return;
    }
    this.#start();
  }
  #start() {
    const job = this.#active;
    if (job.cancelled) return this.#complete({});
    try {
      if (!this.#worker) {
        const w = this.#worker = new Worker(new URL("./image-worker.js", import.meta.url), { execArgv: [] });
        w.on("message", message => {
          if (this.#worker !== w) return;
          w.unref();
          if (this.#filtering) this.#refined(message);
          else this.#complete(message);
        });
        const failed = error => {
          if (this.#worker !== w) return;
          this.#worker = undefined;
          if (this.#filtering) this.#refined({ error: error.message });
          else if (this.#active) this.#complete({ error: error.message });
        };
        w.on("error", failed);
        w.on("exit", () => failed(new Error("Image worker exited")));
      }
      Atomics.store(this.#stop, 0, 0);
      this.#send(job, this.#candidate(job)?.digest);
    } catch (error) {
      this.#worker?.unref();
      this.#complete({ error: error.message });
    }
  }
  #send(job, previous) {
    const bytes = job.input;
    const cells = this.#mode === "cells" && this.#config.progressive;
    // A live slot can keep its last complete picture until the next one
    // is ready. Avoid sending two ANSI frames for every screenshot.
    const prior = cells && this.#redraw && !job.latest &&
      this.#previews.find(p => p.id === job.id && p.visible && !p.draft);
    const layout = prior ? {cols: prior.cols, rows: prior.rows} : undefined;
    const spare = this.#spare?.deref();
    const transfer = job.transfer ? [bytes.buffer] : [];
    // Hand back at most one retired buffer on an existing request. Cell
    // refinement uses shared storage and finishes before the next decode.
    if (spare instanceof ArrayBuffer) {
      this.#spare = undefined;
      transfer.push(spare);
    }
    this.#worker.ref();
    this.#worker.postMessage({bytes, cells, layout, options: this.#config, sha256: job.sha256,
      previous, spare, stop: this.#stop}, transfer);
  }
  #complete(message) {
    const job = this.#active;
    this.#active = undefined;
    if (job.cancelled) return this.#dispatch();
    try {
      if (message.unchanged) {
        // Recheck after the worker round trip. Evicted buffers can be recycled.
        const entry = this.#candidate(job);
        if (entry?.digest !== message.digest) {
          // Decode the owned input before releasing the waiting slot.
          if (job.transfer) job.input = message.bytes;
          this.#send(job);
          this.#active = job;
          return;
        }
        if (job.sha256 && entry !== this.#cache.get(job.id)) {
          this.#commit(job.id, job.seq, entry, entry.immutable);
        } else {
          this.#cache.delete(job.id);
          this.#cache.set(job.id, entry);
        }
        this.#stats.reused++;
        job.resolve(true);
      } else {
        if (message.error) throw Object.assign(new Error(message.error), message.code ? {code: message.code} : {});
        // The new view may wrap the borrowed block under a different JS
        // identity. Revoke the loan before publishing even an equal frame.
        this.#spare = undefined;
        this.#commit(job.id, job.seq, message, message.owned);
        this.#stats.decoded++;
        job.resolve(true);
      }
    } catch (err) { job.reject(err); }
    job.unsubscribe?.();
    this.#dispatch();
  }
  remove(id) {
    if (this.#active?.id === id) this.#cancel(this.#active);
    if (this.#waiting?.id === id) this.#cancel(this.#waiting);
    const entry = this.#cache.get(id);
    if (!entry) return false;
    this.#bytes -= entry.rgb.byteLength;
    this.#forgetPreview(entry);
    return this.#cache.delete(id);
  }
  begin({redraw} = {}) {
    this.#assertOpen();
    if (this.#busy) throw new Error("ImageDeck busy");
    if (redraw !== undefined && typeof redraw !== "function") throw new TypeError("Expected redraw callback");
    this.#redraw = this.#config.progressive ? redraw : undefined;
    for (const p of this.#previews) p.visible = false;
    this.#desired.length = 0;
    const host = kittyDecks.get(this);
    if (host) host.mode = undefined;
    this.#sixel?.begin();
  }
  prepare(ui) {
    this.#assertOpen();
    if (this.#busy) throw new Error("ImageDeck busy");
    if (this.#filtering && !this.#filtering.visible) Atomics.store(this.#stop, 0, 1);
    this.#refine();
    this.#sixel?.prepare(ui, this.#desired, this.#dirty);
  }
  invalidate() {
    this.#dirty = true;
    const host = kittyDecks.get(this);
    if (host) host.dirty = true;
    this.#epoch++;
  }
  #forgetPreview(item) {
    if (this.#previews.length)
      this.#previews = this.#previews.filter(p => p.seq !== item.seq);
    if (this.#filtering?.seq === item.seq) Atomics.store(this.#stop, 0, 1);
  }
  #preview(id, item, cols, rows) {
    check(cols * rows, 1048576, "cell count");
    const list = this.#previews;
    const index = list.findIndex(p => p.seq === item.seq && p.cols === cols && p.rows === rows);
    if (index >= 0) {
      if (index > 0) list.unshift(list.splice(index, 1)[0]);
      const entry = list[0];
      // A snapshot taken during an interactive resize still gets exact cells.
      if (entry.draft && (!this.#redraw || !this.#worker || entry.failed)) {
        entry.data = rasterize(item, cols, rows, this.#config.background);
        entry.draft = false;
      }
      entry.visible = true;
      return entry.data;
    }
    const size = cols * rows * 8;
    let bytes = size;
    for (const p of list) bytes += p.data.byteLength;
    // Leave room to return from zoom without resampling every source
    // pixel again. Both layouts share the same total byte budget.
    while (list.length && (list.length >= 2 * this.#config.maxVisible || bytes > previewLimit)) {
      // Do not evict another visible preview and create a redraw loop when
      // an application exceeds the preview cache's byte or entry budget.
      if (list.at(-1).visible && this.#redraw)
        return rasterize(item, cols, rows, this.#config.background);
      bytes -= list.pop().data.byteLength;
    }
    const draft = !!this.#redraw && !!this.#worker && size <= previewLimit &&
      item.rgb.buffer instanceof SharedArrayBuffer;
    const data = rasterize(item, cols, rows, this.#config.background, draft);
    if (size <= previewLimit)
      list.unshift({id, seq: item.seq, cols, rows, data, draft, visible: true});
    return data;
  }
  // Refinement borrows a read-only thumbnail in the decoder worker.
  // Navigation has priority over the full coverage filter.
  #refine() {
    if (!this.#worker || !this.#redraw || this.#filtering || this.#active || this.#waiting?.latest) return;
    const p = this.#previews.find(p => p.visible && p.draft && !p.failed);
    if (!p) return;
    const item = this.#cache.get(p.id);
    if (item?.seq !== p.seq) return;
    this.#filtering = p;
    Atomics.store(this.#stop, 0, 0);
    this.#worker.ref();
    try {
      this.#worker.postMessage({preview: {item, cols: p.cols, rows: p.rows,
        background: this.#config.background}, stop: this.#stop});
    } catch {
      this.#worker.unref();
      this.#filtering = undefined;
      p.failed = true;
      queueMicrotask(() => {
        if (p.visible && this.#previews.includes(p)) this.#redraw?.();
      });
    }
  }
  #refined({data, error}) {
    const p = this.#filtering;
    this.#filtering = undefined;
    // A different sequence or geometry owns its own cache entry. Never
    // paint, wake or pin the retired frame after removal or eviction.
    let wake = false;
    if (p.draft && this.#previews.includes(p) && (data || error)) {
      if (data) { p.data = data; p.draft = false; }
      else p.failed = true;
      wake = p.visible;
    }
    if (this.#active) this.#start();
    else this.#dispatch();
    if (wake) this.#redraw?.();
  }
  draw(ui, id, { x = 0, y = 0, cols = ui.width - x, rows = ui.height - y } = {}) {
    this.#assertOpen();
    if (this.#busy) throw new Error("ImageDeck busy");
    const item = this.#cache.get(id);
    if (!item) return false;
    check(x, ui.width - 1, "x", 0);
    check(y, ui.height - 1, "y", 0);
    check(cols, ui.width - x, "cols");
    check(rows, ui.height - y, "rows");
    const host = kittyDecks.get(this);
    const mode = host?.mode ?? this.#mode;
    if (host?.mode) {
      if (!host.remaining) throw new RangeError("Too many visible image panes");
      host.remaining--;
    }
    if (mode === "panes") {
      // Stage the RGB at its actual paint position. Later text, panels and
      // dialogs participate in exactly the same clipping as drawRGB.
      const paint = ui instanceof Region ? Region.prototype.drawRGB : Tidal.prototype.drawRGB;
      paint.call(ui, item.width, item.height, item.rgb,
        { x, y, width: cols, height: rows, background: this.#config.background });
      return true;
    }
    if (mode === "cells") {
      paintCells(ui, this.#preview(id, item, cols, rows), x, y, cols, rows);
      return true;
    }
    if (mode === "mono") {
      const lines = PixelSurface._monoRows(item, cols, rows, this.#config.background);
      const style = {fg: 0xffffff, bg: 0};
      for (let i = 0; i < rows; i++) ui.text(x, y + i, lines[i], style);
      return true;
    }
    if (this.#desired.length >= this.#config.maxVisible) throw new RangeError("Too many visible image panes");
    // Terminal graphics placements always use absolute coordinates.
    const originY = ui instanceof Region ? ui.y : 0;
    if (ui instanceof Region) { x += ui.x; y += originY; }
    if (this.#sixel) {
      this.#sixel.place(this.#desired, item, { x, y, cols, rows }, originY + ui.height);
      return true;
    }
    const { w, h } = fitKitty(item.width, item.height, cols, rows);
    this.#desired.push({ item, seq: item.seq, cols: w, rows: h,
      x: x + Math.floor((cols - w) / 2), y: y + Math.floor((rows - h) / 2) });
    return true;
  }
  async #presentKitty(desired, write, total) {
    for (let i = 0; i < Math.max(desired.length, this.#slots.length); i++) {
      const slot = this.#slots[i] ??= {
        presenter: new KittyPresenter({ compression: this.#config.compression, synchronized: false }),
      };
      const target = desired[i];
      if (!target && !slot.last && !this.#dirty) continue;
      if (!this.#dirty && same(slot.last, target)) continue;
      if (this.#dirty) slot.presenter.invalidate();
      if (target) {
        const { item, ...placement } = target;
        // Never hold a thumbnail through the previous frame's layout.
        const result = await slot.presenter.presentRGB(item.width, item.height, item.rgb, placement, write);
        slot.last = result.deferred ? {} : placement;
        for (const k of Object.keys(total)) total[k] += result[k];
      } else {
        const result = await slot.presenter.close(write);
        slot.last = undefined;
        total.deleted += result.deleted;
        total.bytes += result.bytes;
      }
    }
    this.#slots.length = desired.length;
  }
  async present(write) {
    this.#assertOpen();
    if (this.#busy) throw new Error("ImageDeck busy");
    this.#busy = true;
    const epoch = this.#epoch;
    const total = { sent: 0, deleted: 0, bytes: 0, compressed: 0 };
    try {
      const desired = this.#desired;
      if (this.#sixel) {
        await this.#sixel.present(desired, this.#dirty, write, total);
      } else if (this.#mode === "kitty") {
        total.bytes = await kittyFrame(write, send => this.#presentKitty(desired, send, total));
      }
      this.#stats.sent += total.sent;
      this.#stats.bytes += total.bytes;
      this.#dirty = epoch !== this.#epoch;
      return total;
    } catch (err) {
      this.invalidate();
      throw err;
    } finally {
      this.#desired.length = 0;
      this.#busy = false;
    }
  }
  async close(write) {
    if (this.#busy) throw new Error("ImageDeck busy");
    if (this.#disposed) return;
    this.begin();
    await this.present(write);
  }
  async destroy() {
    if (this.#busy) throw new Error("ImageDeck busy");
    if (this.#disposed) return;
    if (this.#slots.length) await this.close(() => {});
    this.#disposed = true;
    this.#cache.clear();
    this.#previews.length = 0;
    this.#redraw = this.#filtering = undefined;
    this.#bytes = 0;
    this.#desired.length = 0;
    this.#cancel(this.#waiting);
    this.#cancel(this.#active);
    this.#active = undefined;
    this.#input = this.#backlog = this.#spare = undefined;
    const w = this.#worker;
    this.#worker = undefined;
    await w?.terminate();
  }
}

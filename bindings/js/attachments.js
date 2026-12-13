import { fitKitty, kittyDecks, localGraphics } from "./fit-kitty.js";
import { Region, Tidal } from "./index.js";
import { kittyFrame } from "./image-panes.js";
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
const partitions = [1, 2, 4, 8, 3, 5, 9];
const previewLimit = 2 * MiB;

// Box filter with exact fractional pixel coverage. In these integer units
// each output sample covers width * height units, even at non-integral zoom.
function sample(item, w, h, x, y, background, points, at) {
  if (x < 0 || y < 0 || x >= w || y >= h) {
    points[at] = background >>> 16;
    points[at + 1] = background >>> 8 & 255;
    points[at + 2] = background & 255;
    return;
  }
  const { width, height, rgb } = item;
  const x0 = x * width, y0 = y * height, x1 = x0 + width, y1 = y0 + height;
  const left = Math.floor(x0 / w), right = Math.ceil(x1 / w);
  const top = Math.floor(y0 / h), bottom = Math.ceil(y1 / h);
  let r = 0, g = 0, b = 0, moment = 0;
  let lo = 256, hi = -1, dark = 0, light = 0;
  for (let j = top; j < bottom; j++) {
    const dy = Math.min(y1, (j + 1) * h) - Math.max(y0, j * h);
    let p = (j * width + left) * 3;
    for (let i = left; i < right; i++, p += 3) {
      const dx = Math.min(x1, (i + 1) * w) - Math.max(x0, i * w);
      const weight = dx * dy;
      const luma = (54 * rgb[p] + 183 * rgb[p + 1] + 19 * rgb[p + 2]) / 256;
      r += rgb[p] * weight;
      g += rgb[p + 1] * weight;
      b += rgb[p + 2] * weight;
      moment += weight * luma * luma;
      if (luma < lo) { lo = luma; dark = p; }
      if (luma > hi) { hi = luma; light = p; }
    }
  }
  const area = width * height;
  r /= area; g /= area; b /= area;
  // Give a thin stroke on a flat field a little extra contrast. The gain
  // vanishes at equal coverage, preserving the mean of a checkerboard.
  const range = hi - lo;
  if (range >= 24 && area > w * h) {
    const mean = (54 * r + 183 * g + 19 * b) / 256;
    const sigma = Math.sqrt(Math.max(0, moment / area - mean * mean));
    const bias = (2 * mean - lo - hi) / range;
    const edge = bias > 0 ? dark : light;
    const gain = Math.min(0.16, Math.abs(bias) * sigma * 0.65 / range);
    r += (rgb[edge] - r) * gain;
    g += (rgb[edge + 1] - g) * gain;
    b += (rgb[edge + 2] - b) * gain;
  }
  points[at] = Math.round(r);
  points[at + 1] = Math.round(g);
  points[at + 2] = Math.round(b);
}

function average(r, g, b, n) {
  return Math.round(r / n) << 16 | Math.round(g / n) << 8 | Math.round(b / n);
}

// Seven distinct two-color partitions, ignoring foreground/background swaps.
// Maximizing between-group variance minimizes squared RGB reconstruction error.
function fit(p, data, at, background) {
  const r = p[0] + p[3] + p[6] + p[9];
  const g = p[1] + p[4] + p[7] + p[10];
  const b = p[2] + p[5] + p[8] + p[11];
  let best = 0, mask = 0, fg = 0, bg = 0;
  for (let i = 0; i < 7; i++) {
    const single = i < 4, n = single ? 1 : 2;
    const j = (single ? i : i - 3) * 3;
    const a = p[j] + (single ? 0 : p[0]);
    const c = p[j + 1] + (single ? 0 : p[1]);
    const d = p[j + 2] + (single ? 0 : p[2]);
    const dr = 4 * a - n * r, dg = 4 * c - n * g, db = 4 * d - n * b;
    const score = (dr * dr + dg * dg + db * db) * (single ? 4 : 3);
    if (score <= best) continue;
    best = score;
    mask = partitions[i];
    fg = average(a, c, d, n);
    bg = average(r - a, g - c, b - d, 4 - n);
  }
  if (mask === 0) fg = bg = average(r, g, b, 4);
  else if (fg === background) {
    mask ^= 15;
    fg = bg;
    bg = background;
  }
  data[at] = mask << 24 | fg;
  data[at + 1] = bg;
}

function rasterize(item, cols, rows, background) {
  check(cols * rows, 1048576, "cell count");
  // Terminal cells are twice as tall as wide. Keep an extreme aspect
  // ratio visible by fitting to at least one quadrant along each axis.
  const w = Math.max(1, Math.min(cols * 2, Math.round(rows * 4 * item.width / item.height)));
  const h = Math.max(1, Math.min(rows * 2, Math.round(cols * item.height / item.width)));
  const left = Math.floor((cols * 2 - w) / 2), top = Math.floor((rows * 2 - h) / 2);
  const data = new Uint32Array(cols * rows * 2);
  const points = new Uint8Array(12);
  let at = 0;
  for (let y = -top; y < 2 * rows - top; y += 2) {
    for (let x = -left; x < 2 * cols - left; x += 2) {
      sample(item, w, h, x, y, background, points, 0);
      sample(item, w, h, x + 1, y, background, points, 3);
      sample(item, w, h, x, y + 1, background, points, 6);
      sample(item, w, h, x + 1, y + 1, background, points, 9);
      fit(points, data, at, background);
      at += 2;
    }
  }
  return data;
}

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
  #backlog;
  #active;
  #waiting;
  #disposed = false;
  #surface;
  #sixel;
  #uploaded;
  #mode;
  #slots = [];
  #previews = [];
  #dirty = true;
  #desired = [];
  #busy = false;
  #epoch = 0;
  #stats = { evictions: 0, superseded: 0, decoded: 0, reused: 0, sent: 0, bytes: 0 };

  static async create({ mode = "auto", maxEntries = 12, maxBytes = 8 * MiB,
    maxWidth = 960, maxHeight = 720, maxInputBytes = 16 * MiB, allowTall = false,
    background = 0xffffff, maxVisible = 3, compression = true, cellWidth = 8, cellHeight = 16 } = {}) {
    if (!["auto", "cells", "mono", "kitty", "sixel"].includes(mode)) throw new RangeError("mode");
    if (typeof allowTall !== "boolean") throw new TypeError("allowTall");
    if (typeof compression !== "boolean") throw new TypeError("compression");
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
    const surface = mode === "cells" || sixel ? undefined : await PixelSurface.create(1, 1);
    const deck = new ImageDeck(token, surface, mode, { maxEntries, maxBytes, maxWidth,
      maxHeight, maxInputBytes, allowTall, background, maxVisible, compression });
    deck.#sixel = sixel;
    return deck;
  }
  constructor(k, surface, mode, config) {
    if (k !== token) throw new TypeError("Use ImageDeck.create()");
    this.#surface = surface;
    this.#mode = mode;
    this.#config = config;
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
  #commit(id, seq, { rgb, width, height, digest }) {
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
    let recycled;
    const retire = name => {
      const entry = this.#cache.get(name);
      if (!entry) return;
      if (entry.rgb.byteLength === rgb.byteLength && !this.#desired.some(t => t.item === entry))
        recycled = entry.rgb;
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
    const owned = recycled ?? new Uint8Array(rgb.byteLength);
    owned.set(rgb);
    this.#cache.set(id, { width, height, rgb: owned, seq, digest });
    this.#bytes += rgb.byteLength;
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
    if (this.#active?.id === id) this.#active.cancelled = true;
    if (this.#waiting?.id === id) this.#dropWaiting();
  }
  #dropWaiting() {
    if (!this.#waiting) return;
    this.#stats.superseded++;
    this.#waiting.resolve(false);
    this.#waiting = undefined;
  }
  async loadPNG(id, bytes, {sha256} = {}) {
    if (sha256 !== undefined && (typeof sha256 !== "string" || !/^[0-9a-f]{64}$/i.test(sha256)))
      throw new TypeError("Expected 64 hexadecimal SHA-256 digits");
    this.#assertOpen();
    key(id);
    if (!(bytes instanceof Uint8Array)) throw new TypeError("Expected PNG bytes");
    if (!bytes.byteLength || bytes.byteLength > this.#config.maxInputBytes)
      throw new RangeError(`PNG byte length ${bytes.byteLength} outside 1..${this.#config.maxInputBytes}`);
    // The running worker alone reads #input. Copy queued frames into a
    // separate buffer, replacing in place rather than allocating per event.
    let copy = bytes;
    if (this.#active) {
      if (!this.#backlog || this.#backlog.length < bytes.length)
        this.#backlog = new Uint8Array(bytes.length);
      copy = this.#backlog.subarray(0, bytes.length);
      copy.set(bytes);
    }
    return new Promise((resolve, reject) => {
      this.#dropWaiting();
      this.#waiting = { id, seq: ++this.#seq, copy, sha256: sha256?.toLowerCase(), resolve, reject };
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
    if (this.#active || !this.#waiting || this.#disposed) return;
    const job = this.#active = this.#waiting;
    this.#waiting = undefined;
    try {
      if (!this.#worker) {
        const w = this.#worker = new Worker(new URL("./image-worker.js", import.meta.url), { execArgv: [] });
        w.on("message", message => {
          if (this.#worker !== w) return;
          w.unref();
          this.#complete(message);
        });
        const failed = error => {
          if (this.#worker !== w) return;
          this.#worker = undefined;
          if (this.#active) this.#complete({ error: error.message });
        };
        w.on("error", failed);
        w.on("exit", () => failed(new Error("Image worker exited")));
      }
      this.#worker.ref();
      const n = job.copy.length;
      if (!this.#input || this.#input.byteLength < n) this.#input = new SharedArrayBuffer(n);
      const bytes = new Uint8Array(this.#input, 0, n);
      bytes.set(job.copy);
      job.copy = undefined;
      job.input = bytes;
      this.#worker.postMessage({ bytes, options: this.#config, sha256: job.sha256, previous: this.#candidate(job)?.digest });
    } catch (error) {
      this.#worker?.unref();
      this.#complete({ error: error.message });
    }
  }
  #complete(message) {
    const job = this.#active;
    this.#active = undefined;
    try {
      if (job.cancelled) {
        this.#stats.superseded++;
        job.resolve(false);
      } else if (message.unchanged) {
        // Recheck after the worker round trip. Evicted buffers can be recycled.
        const entry = this.#candidate(job);
        if (entry?.digest !== message.digest) {
          // Decode the owned input before releasing the waiting slot.
          this.#worker.ref();
          this.#worker.postMessage({bytes: job.input, options: this.#config, sha256: job.sha256});
          this.#active = job;
          return;
        }
        if (job.sha256 && entry !== this.#cache.get(job.id)) {
          this.#commit(job.id, job.seq, entry);
        } else {
          this.#cache.delete(job.id);
          this.#cache.set(job.id, entry);
        }
        this.#stats.reused++;
        job.resolve(true);
      } else {
        if (message.error) throw Object.assign(new Error(message.error), message.code ? {code: message.code} : {});
        this.#commit(job.id, job.seq, message);
        this.#stats.decoded++;
        job.resolve(true);
      }
    } catch (err) { job.reject(err); }
    this.#dispatch();
  }
  remove(id) {
    if (this.#active?.id === id) this.#active.cancelled = true;
    if (this.#waiting?.id === id) this.#dropWaiting();
    const entry = this.#cache.get(id);
    if (!entry) return false;
    this.#bytes -= entry.rgb.byteLength;
    this.#forgetPreview(entry);
    return this.#cache.delete(id);
  }
  begin() {
    this.#assertOpen();
    if (this.#busy) throw new Error("ImageDeck busy");
    this.#desired.length = 0;
    const host = kittyDecks.get(this);
    if (host) host.mode = undefined;
    this.#sixel?.begin();
  }
  prepare(ui) {
    this.#assertOpen();
    if (this.#busy) throw new Error("ImageDeck busy");
    this.#sixel?.prepare(ui, this.#desired, this.#dirty);
  }
  invalidate() {
    this.#dirty = true;
    const host = kittyDecks.get(this);
    if (host) host.dirty = true;
    this.#epoch++;
  }
  #upload(item) {
    const s = this.#surface;
    if (this.#uploaded === item.seq) return s;
    this.#uploaded = undefined;
    s.resize(item.width, item.height);
    s.writeRGB(item.rgb);
    this.#uploaded = item.seq;
    return s;
  }
  #forgetPreview(item) {
    if (this.#previews.length)
      this.#previews = this.#previews.filter(p => p.seq !== item.seq);
  }
  #preview(item, cols, rows) {
    // Cache only packed cell data. Moving a pane does not change its samples.
    const list = this.#previews;
    const index = list.findIndex(p => p.seq === item.seq && p.cols === cols && p.rows === rows);
    if (index >= 0) {
      if (index > 0) list.unshift(list.splice(index, 1)[0]);
      return list[0].data;
    }
    const data = rasterize(item, cols, rows, this.#config.background);
    if (data.byteLength <= previewLimit) {
      let bytes = data.byteLength;
      for (const p of list) bytes += p.data.byteLength;
      while (list.length >= this.#config.maxVisible || bytes > previewLimit)
        bytes -= list.pop().data.byteLength;
      list.unshift({ seq: item.seq, cols, rows, data });
    }
    return data;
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
      paintCells(ui, this.#preview(item, cols, rows), x, y, cols, rows);
      return true;
    }
    if (mode === "mono") {
      this.#upload(item).drawTo(ui, { x, y, width: cols, height: rows,
        background: this.#config.background, monochrome: true });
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
        const result = await slot.presenter.present(this.#upload(item), placement, write);
        slot.last = placement;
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
    this.#bytes = 0;
    this.#desired.length = 0;
    this.#dropWaiting();
    this.#active?.resolve(false);
    this.#active = undefined;
    this.#input = this.#backlog = undefined;
    this.#surface?.destroy();
    const w = this.#worker;
    this.#worker = undefined;
    await w?.terminate();
  }
}

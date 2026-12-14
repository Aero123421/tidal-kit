// SIXEL overlay for a known compatible terminal. Nothing in auto mode probes
// the terminal or selects this protocol. One DCS per visible region.
import { setImmediate as yieldLoop } from "node:timers/promises";
import { imageFrame, paneBatch } from "./image-panes.js";

const ST = "\x1b\\";
const maxArea = 1536 * 1024;
const cup = (x, y) => "\x1b[" + (y + 1) + ";" + (x + 1) + "H";
const sameRect = (a, b) => b && a.x === b.x && a.y === b.y && a.w === b.w && a.h === b.h;
const same = (a, b) => sameRect(a, b) && a.regions?.length === b.regions?.length &&
  (!a.regions || a.regions.every((r, i) => sameRect(r, b.regions[i])));
const overlap = (a, b) => a.x < b.x + b.cols && b.x < a.x + a.cols &&
  a.y < b.y + b.rows && b.y < a.y + a.rows;

// Area filter in source coordinates. The display never needs to expand a
// thumbnail. Yield during large resizes so input can still reach runApp.
async function resize({ width, height, rgb }, w, h) {
  if (width === w && height === h) return rgb;
  const out = new Uint8Array(3 * w * h);
  const area = width * height;
  let at = 0, deadline = performance.now() + 5;
  for (let y = 0; y < h; y++) {
    const y0 = y * height, y1 = y0 + height;
    const top = Math.floor(y0 / h), bottom = Math.ceil(y1 / h);
    for (let x = 0; x < w; x++) {
      const x0 = x * width, x1 = x0 + width;
      const left = Math.floor(x0 / w), right = Math.ceil(x1 / w);
      let r = 0, g = 0, b = 0;
      for (let sy = top; sy < bottom; sy++) {
        const dy = Math.min(y1, (sy + 1) * h) - Math.max(y0, sy * h);
        let index = (sy * width + left) * 3;
        for (let sx = left; sx < right; sx++, index += 3) {
          const weight = dy * (Math.min(x1, (sx + 1) * w) - Math.max(x0, sx * w));
          r += weight * rgb[index];
          g += weight * rgb[index + 1];
          b += weight * rgb[index + 2];
        }
      }
      out[at++] = Math.round(r / area);
      out[at++] = Math.round(g / area);
      out[at++] = Math.round(b / area);
    }
    if (performance.now() > deadline) {
      await yieldLoop();
      deadline = performance.now() + 5;
    }
  }
  return out;
}

const bin = (rgb, i) => (rgb[i] >> 3) * 1024 + (rgb[i + 1] >> 3) * 32 + (rgb[i + 2] >> 3);

// Preserve small palettes, otherwise run weighted median cut over a fixed
// RGB555 histogram. Each final register holds the mean of the original RGBs.
async function quantize(rgb) {
  const indices = new Uint8Array(rgb.length / 3);
  const palette = [];
  const exact = new Map();
  for (let i = 0; i < rgb.length; i += 3) {
    const color = rgb[i] << 16 | rgb[i + 1] << 8 | rgb[i + 2];
    let index = exact.get(color);
    if (index === undefined) {
      if (palette.length === 256) break;
      index = palette.length;
      palette.push([rgb[i], rgb[i + 1], rgb[i + 2]]);
      exact.set(color, index);
    }
    indices[i / 3] = index;
    if (i + 3 === rgb.length) return { palette, indices };
    if (i && i % 393216 === 0) await yieldLoop();
  }

  const count = new Uint32Array(32768), bins = new Uint16Array(32768);
  const sums = new Uint32Array(32768 * 3);
  let used = 0;
  for (let i = 0; i < rgb.length; i += 3) {
    const k = bin(rgb, i);
    if (!count[k]++) bins[used++] = k;
    sums[k * 3] += rgb[i];
    sums[k * 3 + 1] += rgb[i + 1];
    sums[k * 3 + 2] += rgb[i + 2];
    if (i && i % 393216 === 0) await yieldLoop();
  }
  function box(start, end) {
    let pixels = 0, axis = 0, range = 0;
    for (const shift of [5, 10, 0]) {
      let min = 31, max = 0;
      for (let i = start; i < end; i++) {
        const k = bins[i], n = k >> shift & 31;
        if (shift === 5) pixels += count[k];
        if (n < min) min = n;
        if (n > max) max = n;
      }
      if (max - min > range) { range = max - min; axis = shift; }
    }
    return { start, end, axis, pixels, score: Math.sqrt(pixels) * range * range };
  }
  const boxes = [box(0, used)], weights = new Uint32Array(32);
  for (let n = 1; n < Math.min(256, used); n++) {
    let best = 0;
    for (let i = 1; i < n; i++) if (boxes[i].score > boxes[best].score) best = i;
    const { start, end, axis, pixels } = boxes[best];
    weights.fill(0);
    for (let i = start; i < end; i++) weights[bins[i] >> axis & 31] += count[bins[i]];
    // Select the nonempty split nearest half the population.
    let offset = 0, threshold = 0, delta = pixels;
    for (let i = 0; i < 31; i++) {
      offset += weights[i];
      const d = Math.abs(pixels - 2 * offset);
      if (d < delta) { delta = d; threshold = i; }
    }
    let mid = start;
    for (let i = start; i < end; i++) {
      const k = bins[i];
      if ((k >> axis & 31) <= threshold) {
        bins[i] = bins[mid];
        bins[mid++] = k;
      }
    }
    boxes[best] = box(start, mid);
    boxes.push(box(mid, end));
    if ((n & 63) === 0) await yieldLoop();
  }
  palette.length = 0;
  const map = new Uint8Array(32768);
  for (const { start, end, pixels } of boxes) {
    let r = 0, g = 0, b = 0;
    for (let i = start; i < end; i++) {
      const k = bins[i];
      map[k] = palette.length;
      r += sums[k * 3];
      g += sums[k * 3 + 1];
      b += sums[k * 3 + 2];
    }
    palette.push([r / pixels, g / pixels, b / pixels]);
  }
  for (let i = 0; i < rgb.length; i += 3) indices[i / 3] = map[bin(rgb, i)];
  return { palette, indices };
}

function run(bits, length) {
  const char = String.fromCharCode(63 + bits);
  let out = "";
  while (length > 255) { out += "!255" + char; length -= 255; }
  return out + (length < 4 ? char.repeat(length) : "!" + length + char);
}

// Quantize once, including the covered parts of the original pane. Moving
// an overlay must not change the palette of the pixels that remain visible.
async function encode(pane, emit) {
  const { palette, indices } = await quantize(await resize(pane.item, pane.w, pane.h));
  let colors = "";
  for (let k = 0; k < palette.length; k++)
    colors += "#" + k + ";2;" + palette[k].map(c => Math.round(c * 100 / 255)).join(";");
  const work = {
    colors, indices, stride: pane.w, deadline: performance.now() + 5,
    masks: new Uint8Array(pane.w * palette.length),
    next: new Uint16Array(pane.w * palette.length),
    first: new Uint16Array(palette.length), last: new Uint16Array(palette.length),
  };
  for (const region of pane.regions ?? [pane]) await encodeRegion(region, work, emit);
}

// Sparse per-color column lists for one six-row band. Draining a band
// clears its masks, so even disjoint cuts can reuse the same workspace.
async function encodeRegion({ x, y, w, h, offset = 0 }, work, emit) {
  const { colors, indices, stride, masks, next, first, last } = work;
  let out = cup(x, y) + '\x1bP0;1;0q"1;1;' + w + ";" + h + colors;
  for (let row = 0; row < h; row += 6) {
    if (row) out += "-";
    const height = Math.min(6, h - row);
    first.fill(0);
    for (let col = 0; col < w; col++) {
      for (let j = 0; j < height; j++) {
        const k = indices[offset + (row + j) * stride + col], p = k * w + col;
        if (!masks[p]) {
          if (first[k]) next[k * w + last[k]] = col + 1;
          else first[k] = col + 1;
          last[k] = col;
          next[p] = 0;
        }
        masks[p] |= 1 << j;
      }
    }
    let start = true;
    for (let k = 0; k < first.length; k++) {
      if (!first[k]) continue;
      out += (start ? "#" : "$#") + k;
      start = false;
      let at = 0, length = 0, bits = 0;
      for (let col = first[k] - 1; col >= 0; col = next[k * w + col] - 1) {
        const p = k * w + col;
        if (length && (at !== col || masks[p] !== bits)) {
          out += run(bits, length);
          length = 0;
        }
        if (at !== col) out += run(0, col - at);
        bits = masks[p];
        masks[p] = 0;
        at = col + 1;
        length++;
      }
      out += run(bits, length);
    }
    if (out.length >= 8192) { await emit(out); out = ""; }
    if (performance.now() > work.deadline) {
      await yieldLoop();
      work.deadline = performance.now() + 5;
    }
  }
  await emit(out + ST);
}

// A SIXEL device has no placement IDs. A move must restore the old region
// before the next image is drawn. prepare() lets the regular ANSI renderer
// do that without erasing freshly rendered text underneath a vacated panel.
export class SixelPresenter {
  #cw;
  #ch;
  #last = [];
  #prepared = false;
  #repair = false;
  constructor(cw, ch) { this.#cw = cw; this.#ch = ch; }
  begin() { this.#prepared = false; }
  place(desired, item, box, screenRows) {
    const cw = this.#cw, ch = this.#ch;
    const width = box.cols * cw;
    // Leave headroom at the bottom for terminals that advance by a full
    // six-row band even when its last scanlines are transparent.
    const height = Math.max(1, Math.min(box.rows * ch, (screenRows - box.y) * ch - 6));
    const scale = Math.min(1, width / item.width, height / item.height,
      2048 / Math.max(item.width, item.height), Math.sqrt(maxArea / (item.width * item.height)));
    const w = Math.max(1, Math.floor(scale * item.width));
    const h = Math.max(1, Math.floor(scale * item.height));
    const cols = Math.ceil(w / cw), rows = Math.ceil(h / ch);
    const x = box.x + Math.floor((box.cols - cols) / 2);
    const y = box.y + Math.floor((Math.ceil(height / ch) - rows) / 2);
    const pane = { x, y, cols, rows, w, h, item, seq: item.seq };
    if (desired.some(other => overlap(pane, other))) throw new RangeError("Overlapping SIXEL panes");
    desired.push(pane);
  }
  #moved(desired) {
    return this.#last.some((old, i) => !same(old, desired[i]));
  }
  prepare(ui, desired, dirty) {
    if (this.#last.length && (dirty || this.#repair || this.#moved(desired))) {
      ui.invalidate();
      this.#prepared = true;
    }
  }
  async present(desired, dirty, write, stats, repainted = false) {
    const emit = async text => {
      for (let i = 0; i < text.length; i += 16384) {
        const chunk = Buffer.from(text.slice(i, i + 16384), "ascii");
        if (await write(chunk) === false) throw new Error("SIXEL writer returned false. Await drain before resolving");
        stats.bytes += chunk.length;
      }
    };
    const redraw = dirty || this.#prepared || this.#repair || this.#moved(desired);
    try {
      if (this.#repair) await emit(ST);
      if (redraw && this.#last.length) {
        if (!this.#prepared) {
          for (const pane of this.#last) for (const { x, y, rows, cols } of pane.regions ?? [pane]) {
            let erase = "";
            for (let j = 0; j < rows; j++) erase += cup(x, y + j) + "\x1b[" + cols + "X";
            await emit(erase);
          }
        }
        stats.deleted = this.#last.length;
        this.#last.length = 0;
      }
      for (let i = 0; i < desired.length; i++) {
        if (!redraw && !repainted && desired[i].seq === this.#last[i]?.seq) continue;
        const { item, ...placement } = desired[i];
        this.#last[i] = placement;
        await encode(desired[i], emit);
        stats.sent++;
      }
      if (stats.sent || (stats.deleted && !this.#prepared)) await emit("\x1b[H");
      this.#repair = false;
    } catch (err) {
      this.#repair = true;
      throw err;
    } finally {
      this.#prepared = false;
    }
  }
}

// Wasm supplies disjoint cell rectangles local to the logical picture.
// Snapshot both the absolute cursor positions and the source pixel offsets
// before the shared metadata buffer is reused for another picture.
function visibleRegions(box, cell, info, count) {
  if (!count) return; // Fully visible.
  const regions = [];
  for (let i = 0; i < count; i++) {
    const p = 28 + 16 * i;
    const left = info.getUint32(p, true), top = info.getUint32(p + 4, true);
    const cols = info.getUint32(p + 8, true), rows = info.getUint32(p + 12, true);
    if (!cols || !rows || left + cols > box.cols || top + rows > box.rows)
      throw new RangeError("Invalid SIXEL clip");
    const region = {
      x: box.x + left, y: box.y + top, cols, rows,
      w: cols * cell.width, h: rows * cell.height,
      offset: (top * cell.height * box.cols + left) * cell.width,
    };
    if (regions.some(other => overlap(region, other))) throw new RangeError("Overlapping SIXEL clips");
    regions.push(region);
  }
  return regions;
}

// runApp serializes draws and writes. The core already fitted each pane
// to physical pixels, so skip the standalone thumbnail layout.
export function sixelPanes(wasm, ctx, cell, live) {
  const presenter = new SixelPresenter(cell.width, cell.height);
  const desired = [];
  let used = 0, dirty = false;
  const batch = paneBatch(wasm, ctx, { live, exact: true }, (_, box, w, h, rgb, info, count) => {
    if (w !== box.cols * cell.width || h !== box.rows * cell.height)
      throw new RangeError("SIXEL pane does not match the cell dimensions");
    const regions = visibleRegions(box, cell, info, count);
    const prev = desired[used];
    // A caller may reuse and mutate the same source between frames. Compare
    // the final pixels and retain only owned copies for asynchronous writes.
    let item = prev?.item;
    if (!item || item.rgb.length !== rgb.length) {
      item = { width: w, height: h, rgb: Buffer.from(rgb), seq: Symbol() };
    } else if (item.width !== w || !item.rgb.equals(rgb)) {
      item.rgb.set(rgb);
      item = { width: w, height: h, rgb: item.rgb, seq: Symbol() };
    }
    desired[used++] = { ...box, w, h, item, seq: item.seq, regions };
  });

  function send(write, repainted) {
    const stats = { sent: 0, deleted: 0, bytes: 0 };
    return imageFrame(write, emit => presenter.present(desired, false, emit, stats, repainted), "SIXEL");
  }

  return {
    begin(width, height) {
      used = 0;
      presenter.begin();
      batch.begin(width, height);
    },
    prepare(ui) {
      batch.prepare();
      desired.length = used;
      presenter.prepare(ui, desired, dirty);
      dirty = false;
    },
    invalidate() { dirty = true; },
    present(write) {
      // A full ANSI refresh or a glyph repair can erase unchanged pixels.
      return send(write, desired.length && live() && wasm._tidal_images_repainted(ctx));
    },
    close(write) {
      batch.end();
      desired.length = 0;
      presenter.begin();
      return send(write, false);
    },
  };
}

// Optional Tidal Pixels ABI. The ordinary text renderer never imports this file.
import { Tidal, Region } from "./index.js";
import { hintBarBridge, prepareHintBar, packHintBar, readHintBar, readRect } from "./abi.js";

// Only the core method may borrow a private Wasm view, never a custom host.
const drawRGB = Tidal.prototype.drawRGB;
const presentBar = Tidal[hintBarBridge];
const regionRGB = Region.prototype.drawRGB;
const token = Symbol("PixelSurface");
const encoder = new TextEncoder();
const maxPixels = 8388608;
const maxText = 4096;
let modulePromise;
let readSurface;

function real(value, label, min = -1048576, max = 1048576) {
  if (!Number.isFinite(value) || value < min || value > max)
    throw new RangeError(`${label} must be a finite number in ${min}..${max}`);
  return value;
}
function integer(value, label, min, max) {
  if (!Number.isInteger(value)) throw new RangeError(`${label} must be an integer`);
  return real(value, label, min, max);
}
function dimensions(width, height) {
  integer(width, "width", 1, 8192);
  integer(height, "height", 1, 8192);
  if (width * height > maxPixels) throw new RangeError("Surface exceeds 8,388,608 pixels");
}
const rgb = n => integer(n, "color", 0, 0xffffff);
const alpha = v => Math.round(real(v, "opacity", 0, 1) * 255);
const pos = v => real(v, "position");
const length = v => real(v, "length", 0);
const imageId = v => integer(v, "image id", 1, 0xffffffff);

function font({ size = 16, bold = false, tracking = 0 }) {
  if (typeof bold !== "boolean") throw new TypeError("bold must be a boolean");
  return [real(size, "size", 1, 256), Number(bold), real(tracking, "tracking", -64, 64)];
}
// See tidal_pixels.h. Only size/format/animation failures have a checked
// IHDR. Read the staged bytes, even when the caller supplied shared memory.
function pngFailure(status, memory, ptr, size, flags) {
  if (status === 1) return new Error("Invalid PNG load options");
  if (status === 2) return new Error("Invalid PNG data");
  if (status === 6) return new Error("Insufficient memory for PNG");
  if (size < 33 || ![3, 4, 5].includes(status)) return new Error("Could not load PNG");
  const header = new DataView(memory.buffer, ptr, 33);
  const width = header.getUint32(16), height = header.getUint32(20);
  const image = `PNG ${width}×${height}`;
  if (status === 4) {
    if (flags === 2) return new RangeError(`${image} exceeds 8192 px per axis or 8,388,608 pixels at original size`);
    if (width > 8192) return new RangeError(`${image} exceeds 8192 px width`);
    if (height > 32768) return new RangeError(`${image} exceeds 32768 px height`);
    if (width * height > 16777216) return new RangeError(`${image} exceeds 16,777,216 pixels`);
    if (!flags && height > 8192)
      return new RangeError(`${image} exceeds 8192 px height (set allowTall to true)`);
    return new RangeError(`${image} exceeds source limits`);
  }
  if (status === 5) return new Error(`${image} is animated (APNG not supported)`);
  const depth = header.getUint8(24), color = header.getUint8(25);
  if (depth !== 8) return new Error(`${image} uses unsupported ${depth}-bit samples (expected 8-bit)`);
  if (![0, 2, 3, 4, 6].includes(color)) return new Error(`${image} uses unsupported color type ${color}`);
  if (header.getUint8(26) || header.getUint8(27))
    return new Error(`${image} uses unsupported compression or filtering`);
  if (header.getUint8(28)) return new Error(`${image} uses unsupported interlacing`);
  return new Error(`${image} has an unsupported critical chunk`);
}

async function defaultModule() {
  const url = new URL("./pixel.wasm", import.meta.url);
  if (url.protocol === "file:" && typeof process !== "undefined" && process.versions?.node) {
    const { readFile } = await import("node:fs/promises");
    return WebAssembly.compile(await readFile(url));
  }
  const response = await fetch(url);
  if (!response.ok) throw new Error(`pixel.wasm: HTTP ${response.status}`);
  return WebAssembly.compile(await response.arrayBuffer());
}

const pathKinds = ["move", "line", "quadratic", "cubic", "close", "arc"];
const pathSizes = [2, 2, 4, 6, 0, 6];
const pathOps = ["path_create", "path_destroy", "fill_path", "stroke_path", "path_contains", "path_contains_stroke"];
const strokeWidth = v => {
  if (Math.fround(real(v, "thickness", 0, 16384)) === 0) throw new RangeError("Expected positive thickness");
  return v;
};
function fillRule(rule) {
  if (rule === "evenodd") return 0;
  if (rule === "nonzero") return 1;
  throw new RangeError('Expected fill rule "evenodd" or "nonzero"');
}
function encodePath(commands) {
  if (!Array.isArray(commands)) throw new TypeError("Expected path commands");
  const count = integer(commands.length, "path command count", 1, 1024);
  // Finish reading caller-owned data before borrowing any Wasm storage.
  const data = new DataView(new ArrayBuffer(28 * count));
  for (let i = 0; i < count; i++) {
    const command = commands[i];
    const kind = Array.isArray(command) ? pathKinds.indexOf(command[0]) : -1;
    if (kind < 0 || command.length !== pathSizes[kind] + 1)
      throw new TypeError(`Invalid path command at index ${i}`);
    const base = i * 28;
    data.setUint32(base, kind, true);
    for (let j = 1; j <= pathSizes[kind]; j++)
      data.setFloat32(base + j * 4, pos(command[j]), true);
    if (pathKinds[kind] === "arc") {
      // Validate what Wasm sees, including radii that round to zero.
      if (data.getFloat32(base + 12, true) <= 0 || data.getFloat32(base + 16, true) <= 0)
        throw new RangeError("Arc radii must be positive");
      if (Math.abs(data.getFloat32(base + 24, true)) > Math.fround(2 * Math.PI))
        throw new RangeError("Arc sweep cannot exceed one full turn");
    }
  }
  return new Uint8Array(data.buffer);
}

// tidal_gradient has a 28-byte header and 16 fixed-size stop slots.
const gradientSize = 28 + 16 * 12;
function gradientPoint(point) {
  if (!Array.isArray(point) || point.length !== 2) throw new TypeError("Expected [x, y]");
  return Object.freeze([pos(point[0]), pos(point[1])]);
}
let gradientBytes;
export class Gradient {
  #bytes = new Uint8Array(gradientSize);
  static {
    gradientBytes = gradient => {
      if (!gradient || typeof gradient !== "object" || !(#bytes in gradient))
        throw new TypeError("Expected a Gradient");
      return gradient.#bytes;
    };
  }

  constructor({ kind = "linear", spread = "pad", from, to, stops }) {
    const mode = ["linear", "radial", "sweep"].indexOf(kind);
    const wrap = ["pad", "repeat", "reflect"].indexOf(spread);
    if (mode < 0) throw new RangeError("Expected linear, radial or sweep gradient");
    if (wrap < 0) throw new RangeError("Expected pad, repeat or reflect spread");
    from = gradientPoint(from);
    to = gradientPoint(to);
    if (Math.fround(from[0]) === Math.fround(to[0]) && Math.fround(from[1]) === Math.fround(to[1]))
      throw new RangeError("Gradient endpoints must differ at float32 precision");
    if (!Array.isArray(stops)) throw new TypeError("Expected gradient stops");
    const count = integer(stops.length, "gradient stop count", 2, 16);
    const view = new DataView(this.#bytes.buffer);
    view.setUint32(0, mode, true);
    view.setUint32(4, wrap, true);
    view.setUint32(8, count, true);
    [...from, ...to].forEach((v, i) => view.setFloat32(12 + i * 4, v, true));
    const copy = [];
    for (let i = 0; i < count; i++) {
      const { offset, color, opacity = 1 } = stops[i];
      const base = 28 + i * 12;
      view.setFloat32(base, real(offset, "stop offset", 0, 1), true);
      if (i && offset < copy[i - 1].offset) throw new RangeError("Gradient stops must be nondecreasing");
      view.setUint32(base + 4, rgb(color), true);
      view.setUint32(base + 8, alpha(opacity), true);
      copy.push(Object.freeze({ offset, color, opacity }));
    }
    Object.assign(this, { kind, spread, from, to, stops: Object.freeze(copy) });
    Object.freeze(this);
  }
}

let transformBytes, releasePath, queryPath, measurePath;
export class Transform {
  #bytes = new Uint8Array(24);
  static { transformBytes = transform => transform.#bytes; }

  constructor(a = 1, b = 0, c = 0, d = 1, tx = 0, ty = 0) {
    const view = new DataView(this.#bytes.buffer);
    [a, b, c, d, tx, ty].forEach((v, i) => view.setFloat32(i * 4, real(v, "coefficient"), true));
    Object.assign(this, { a, b, c, d, tx, ty });
    Object.freeze(this);
  }
  // Apply this matrix first, then the next operation in device space.
  followedBy(next) {
    if (!(next instanceof Transform)) throw new TypeError("Expected a Transform");
    const { a, b, c, d, tx, ty } = next;
    return new Transform(
      a * this.a + c * this.b, b * this.a + d * this.b,
      a * this.c + c * this.d, b * this.c + d * this.d,
      a * this.tx + c * this.ty + tx, b * this.tx + d * this.ty + ty);
  }
  translate(x, y) { return this.followedBy(new Transform(1, 0, 0, 1, pos(x), pos(y))); }
  scale(x, y = x) { return this.followedBy(new Transform(real(x, "scale"), 0, 0, real(y, "scale"))); }
  rotate(radians) {
    const c = Math.cos(real(radians, "angle")), s = Math.sin(radians);
    return this.followedBy(new Transform(c, s, -s, c));
  }
  // Use the same f32 coefficients as the staged matrix, without needing
  // a pixel surface. Keep the public composition API in JS precision.
  #coefficients() {
    return [this.a, this.b, this.c, this.d, this.tx, this.ty].map(Math.fround);
  }
  point(x, y) {
    const [a, b, c, d, tx, ty] = this.#coefficients();
    const f = Math.fround;
    x = f(pos(x));
    y = f(pos(y));
    // Path vertices round each operation. Displacements and inverse
    // coefficients below accumulate in double precision instead.
    const px = f(f(a * x) + f(c * y)), py = f(f(b * x) + f(d * y));
    return { x: pos(f(px + tx)), y: pos(f(py + ty)) };
  }
  vector(dx, dy) {
    const [a, b, c, d] = this.#coefficients();
    dx = Math.fround(pos(dx));
    dy = Math.fround(pos(dy));
    return { x: pos(Math.fround(a * dx + c * dy)), y: pos(Math.fround(b * dx + d * dy)) };
  }
  inverse() {
    const [a, b, c, d, tx, ty] = this.#coefficients();
    const det = a * d - b * c;
    if (det === 0) throw new RangeError("Singular transform");
    const inverse = new Transform(...[
      d / det, -b / det, -c / det, a / det,
      (c * ty - d * tx) / det, (b * tx - a * ty) / det,
    ].map(Math.fround));
    if (inverse.a * inverse.d === inverse.b * inverse.c)
      throw new RangeError("Inverse loses rank in float32");
    return inverse;
  }
}

export class VectorPath {
  #surface;
  constructor(key, surface) {
    if (key !== token) throw new TypeError("Use surface.path(commands)");
    this.#surface = surface;
  }
  destroy() {
    if (this.#surface) releasePath(this.#surface, this);
    this.#surface = undefined;
  }
  contains(x, y, { transform, rule = "evenodd" } = {}) {
    return queryPath(this.#surface, this, "tidal_pixels_path_contains", transform, fillRule(rule), pos(x), pos(y));
  }
  containsStroke(x, y, { transform, thickness = 1 } = {}) {
    return queryPath(this.#surface, this, "tidal_pixels_path_contains_stroke", transform, strokeWidth(thickness), pos(x), pos(y));
  }
  bounds({ transform, thickness = 0 } = {}) {
    const out = measurePath(this.#surface, this, "tidal_pixels_path_bounds", transform,
      thickness === 0 ? 0 : strokeWidth(thickness));
    if (!out) return null;
    return Object.freeze({
      minX: out.getFloat64(0, true), minY: out.getFloat64(8, true),
      maxX: out.getFloat64(16, true), maxY: out.getFloat64(24, true),
      contains(x, y) {
        return Number.isFinite(x) && Number.isFinite(y) &&
          this.minX <= x && x <= this.maxX && this.minY <= y && y <= this.maxY;
      },
    });
  }
  nearest(x, y, { transform } = {}) {
    const out = measurePath(this.#surface, this, "tidal_pixels_path_nearest", transform, pos(x), pos(y));
    if (!out) return null;
    return {
      x: out.getFloat32(0, true), y: out.getFloat32(4, true),
      distance: out.getFloat64(8, true), t: out.getFloat64(16, true), segment: out.getUint32(24, true),
    };
  }
}

// tidal_image_view: four u32 dimensions and three f64 values. Keep only
// owned JS bytes between calls. Wasm scratch also holds two output doubles.
const viewOps = ["init", "resize", "reset", "move_to", "drag", "zoom_at", "scale", "project", "unproject", "pixel_at"];
const targetAxis = n => integer(n, "viewport dimension", 1, 65535);
let prepareGeometry, readViewport;
export class ImageViewport {
  #surface;
  #bytes = new Uint8Array(40);
  #state = new DataView(this.#bytes.buffer);
  static {
    readViewport = view => ({ owner: view.#surface, bytes: view.#bytes, state: view.#state });
  }
  constructor(key, surface, sw, sh, width, height) {
    if (key !== token) throw new TypeError("Use surface.viewport(width, height)");
    this.#surface = surface;
    this.#update("init", sw, sh, targetAxis(width), targetAxis(height));
  }
  get sourceWidth() { return this.#state.getUint32(0, true); }
  get sourceHeight() { return this.#state.getUint32(4, true); }
  get width() { return this.#state.getUint32(8, true); }
  get height() { return this.#state.getUint32(12, true); }
  get centerX() { return this.#state.getFloat64(16, true); }
  get centerY() { return this.#state.getFloat64(24, true); }
  get zoom() { return this.#state.getFloat64(32, true); }
  get scale() {
    const { api, ptr } = prepareGeometry(this.#surface, this.#bytes);
    return api.tidal_pixels_view_scale(ptr);
  }
  #update(op, ...args) {
    const { api, ptr } = prepareGeometry(this.#surface, this.#bytes);
    if (!api["tidal_pixels_view_" + op](ptr, ...args)) throw new RangeError("Invalid viewport geometry");
    this.#bytes.set(new Uint8Array(api.memory.buffer, ptr, 40));
    return this;
  }
  resize(width, height) { return this.#update("resize", targetAxis(width), targetAxis(height)); }
  reset() { return this.#update("reset"); }
  moveTo(x, y) { return this.#update("move_to", pos(x), pos(y)); }
  drag(dx, dy) { return this.#update("drag", pos(dx), pos(dy)); }
  zoomAt(zoom, x, y) { return this.#update("zoom_at", real(zoom, "zoom"), pos(x), pos(y)); }

  #point(op, x, y) {
    pos(x);
    pos(y);
    const { api, ptr } = prepareGeometry(this.#surface, this.#bytes);
    const status = api["tidal_pixels_view_" + op](ptr, x, y, ptr + 40);
    if (status === 0 && op === "pixel_at") return null;
    if (status !== 1) throw new RangeError("Invalid viewport point");
    const out = new DataView(api.memory.buffer, ptr + 40, 16);
    return op === "pixel_at"
      ? { x: out.getUint32(0, true), y: out.getUint32(4, true) }
      : { x: out.getFloat64(0, true), y: out.getFloat64(8, true) };
  }
  project(x, y) { return this.#point("project", x, y); }
  unproject(x, y) { return this.#point("unproject", x, y); }
  pixelAt(x, y) { return this.#point("pixel_at", x, y); }
}

// Snapshot only the 32-byte tidal_pixels_plot. Use the same scratch as
// ImageViewport for a query, and reacquire memory after the Wasm call.
export class PixelTrace {
  #surface;
  #bytes;
  constructor(key, surface, bytes) {
    if (key !== token) throw new TypeError("Use surface.trace(values, options)");
    this.#surface = surface;
    this.#bytes = bytes;
  }
  point(index, value) {
    integer(index, "index", 0, 0xffffffff);
    if (typeof value !== "number") throw new TypeError("Expected a numeric sample");
    const { api, ptr } = prepareGeometry(this.#surface, this.#bytes);
    if (!api.tidal_pixels_trace_point(ptr, index, value, ptr + 32)) return null;
    const out = new DataView(api.memory.buffer, ptr + 32, 8);
    return { x: out.getFloat32(0, true), y: out.getFloat32(4, true) };
  }
}

const pixelLittleEndian = new Uint8Array(Uint32Array.of(1).buffer)[0] === 1;
function pixelSamples(values) {
  const typed = values instanceof Float32Array && ArrayBuffer.isView(values);
  if (!typed && !Array.isArray(values)) throw new TypeError("Expected number[] or Float32Array");
  const count = integer(values.length, "samples", 0, 1048576);
  if (typed) return new Float32Array(values.buffer, values.byteOffset, count);
  // Array getters can trigger a nested draw. Resolve them before staging.
  const samples = new Float32Array(count);
  for (let i = 0; i < count; i++) {
    const value = values[i];
    if (typeof value !== "number") throw new TypeError("Expected numeric samples");
    samples[i] = value;
    if (Number.isFinite(value) && !Number.isFinite(samples[i])) throw new RangeError("Sample exceeds float32");
  }
  return samples;
}

function sameRect(a, b) {
  return a.x === b.x && a.y === b.y && a.width === b.width && a.height === b.height;
}

function sameBar(a, b) {
  return a.variant === b.variant && a.shown === b.shown && a.gap === b.gap && a.padding === b.padding &&
    a.background === b.background && sameRect(a.frame, b.frame) && a.slots.every((s, i) => {
      const t = b.slots[i];
      return s.compact === t.compact && s.disabled === t.disabled && sameRect(s.bounds, t.bounds) &&
        sameRect(s.cap, t.cap) && sameRect(s.key, t.key) && sameRect(s.label, t.label) && sameRect(s.separator, t.separator);
    });
}

class PixelAllocationError extends Error {}

class PixelHintBarLayout {
  constructor(cells, area, clip, cellWidth, cellHeight) {
    this.cells = cells;
    this.area = area;
    this.clip = clip;
    this.cellWidth = cellWidth;
    this.cellHeight = cellHeight;
  }
  rect({ x, y, width, height }) {
    const w = Math.floor(this.area.width / this.cellWidth), h = Math.floor(this.area.height / this.cellHeight);
    integer(x, "column", 0, w);
    integer(y, "row", 0, h);
    integer(width, "columns", 0, w - x);
    integer(height, "rows", 0, h - y);
    return { x: this.area.x + x * this.cellWidth, y: this.area.y + y * this.cellHeight,
      width: width * this.cellWidth, height: height * this.cellHeight };
  }
  hit(x, y) {
    const { area, clip } = this;
    if (!Number.isInteger(x) || !Number.isInteger(y) || x < clip.x || y < clip.y ||
        x >= clip.x + clip.width || y >= clip.y + clip.height) return null;
    return this.cells.hit(Math.floor((x - area.x) / this.cellWidth), Math.floor((y - area.y) / this.cellHeight));
  }
}

export class PixelSurface {
  #api;
  #ptr;
  #width;
  #height;
  #depth = 0;
  #image;
  #paths = new Map();

  // Private to this module. Only read these bytes during synchronous capture.
  static {
    prepareGeometry = (surface, bytes) => {
      const input = surface.#input(56);
      if (bytes) input.set(bytes);
      return { api: surface.#api, ptr: input.byteOffset };
    };
    releasePath = (surface, path) => {
      const ptr = surface.#paths.get(path);
      if (ptr) {
        surface.#api.tidal_pixels_path_destroy(ptr);
        surface.#paths.delete(path);
      }
    };
    queryPath = (surface, path, op, transform, style, x, y) => {
      if (!surface) throw new Error("Path is closed");
      const ptr = surface.#path(path);
      const hit = surface.#api[op](ptr, surface.#transform(transform), style, x, y);
      if (hit < 0) throw new RangeError("Invalid transformed path geometry");
      return hit === 1;
    };
    measurePath = (surface, path, op, transform, ...args) => {
      if (!surface) throw new Error("Path is closed");
      const ptr = surface.#path(path);
      const api = surface.#api;
      if (typeof api[op] !== "function") throw new Error("Path measurements require a matching pixel.wasm");
      // One allocation for the optional 24-byte matrix and 32-byte output.
      // Reacquire memory after the call, which may grow it.
      const matrix = transform === undefined ? null : transformBytes(transform);
      const { ptr: scratch } = prepareGeometry(surface, matrix);
      const out = scratch + 24;
      const status = api[op](ptr, matrix ? scratch : 0, ...args, out);
      if (status === 0) return null;
      if (status !== 1) throw new RangeError("Invalid transformed path geometry");
      return new DataView(api.memory.buffer, out, 32);
    };
    readSurface = surface => ({
      width: surface.#width, height: surface.#height, bytes: surface.#view(),
    });
  }

  static async create(width, height, wasm) {
    dimensions(width, height);
    const module = wasm === undefined
      ? await (modulePromise ??= defaultModule().catch(e => { modulePromise = undefined; throw e; }))
      : wasm instanceof WebAssembly.Module ? wasm : await WebAssembly.compile(wasm);
    const { exports: api } = await WebAssembly.instantiate(module, {});
    if (api.tidal_pixels_version?.() !== 1 || !(api.memory instanceof WebAssembly.Memory))
      throw new Error("Expected Tidal Pixels ABI 1");
    return new PixelSurface(token, api, width, height);
  }
  constructor(key, api, width, height) {
    if (key !== token) throw new TypeError("Use PixelSurface.create(width, height)");
    this.#api = api;
    this.#ptr = api.tidal_pixels_create(width, height) >>> 0;
    if (!this.#ptr) throw new Error("Could not allocate pixel surface");
    this.#width = width;
    this.#height = height;
  }
  get width() { return this.#width; }
  get height() { return this.#height; }
  #open() {
    if (!this.#ptr) throw new Error("Pixel surface is closed");
  }
  #outsideClip() {
    if (this.#depth) throw new Error("Operation unavailable inside a clip");
  }
  destroy() {
    if (!this.#ptr) return;
    this.#outsideClip();
    for (const path of this.#paths.keys()) releasePath(this, path);
    this.#api.tidal_pixels_destroy(this.#ptr);
    this.#ptr = 0;
    this.#api = undefined;
    this.#image = undefined;
  }
  resize(width, height) { this.#resize(width, height); }
  #resize(width, height) {
    this.#open();
    this.#outsideClip();
    dimensions(width, height);
    if (width === this.#width && height === this.#height) return;
    if (!this.#api.tidal_pixels_resize(this.#ptr, width, height))
      throw new PixelAllocationError("Could not resize pixel surface");
    this.#width = width;
    this.#height = height;
    this.#image = undefined;
  }
  #draw(op, ...args) {
    this.#open();
    if (!this.#api[op](this.#ptr, ...args)) throw new Error(`${op} rejected the draw request`);
    return this;
  }
  clear(color = 0) {
    return this.#draw("tidal_pixels_clear", rgb(color));
  }
  pixel(x, y, color, opacity = 1) {
    return this.#draw("tidal_pixels_pixel", integer(x, "x", -1048576, 1048576),
      integer(y, "y", -1048576, 1048576), rgb(color), alpha(opacity));
  }
  rect(x, y, w, h, { radius = 0, color = 0xffffff, opacity = 1 } = {}) {
    return this.#draw("tidal_pixels_rect", pos(x), pos(y), length(w), length(h),
      length(radius), rgb(color), alpha(opacity));
  }
  border(x, y, w, h, { radius = 0, thickness = 1, color = 0xffffff, opacity = 1 } = {}) {
    return this.#draw("tidal_pixels_border", pos(x), pos(y), length(w), length(h),
      length(radius), length(thickness), rgb(color), alpha(opacity));
  }
  gradient(x, y, w, h, { radius = 0, top, bottom, opacity = 1 }) {
    return this.#draw("tidal_pixels_gradient", pos(x), pos(y), length(w), length(h),
      length(radius), rgb(top), rgb(bottom), alpha(opacity));
  }
  #gradientInput(op, gradient, transform) {
    this.#open();
    if (typeof this.#api[op] !== "function") throw new Error("Gradients require a matching pixel.wasm");
    const bytes = gradientBytes(gradient);
    const matrix = transform === undefined ? null : transformBytes(transform);
    // A second #input call could overwrite the paint. Stage it alongside
    // a 24-byte transform or sample output in one allocation.
    const input = this.#input(gradientSize + 24);
    input.set(bytes);
    if (matrix) input.set(matrix, gradientSize);
    return input.byteOffset;
  }
  sampleGradient(gradient, x, y) {
    pos(x);
    pos(y);
    const op = "tidal_pixels_sample_gradient";
    const paint = this.#gradientInput(op, gradient);
    const out = paint + gradientSize;
    if (!this.#api[op](paint, x, y, out)) throw new Error("Could not sample gradient");
    const sample = new DataView(this.#api.memory.buffer, out, 8);
    return { color: sample.getUint32(0, true), opacity: sample.getUint32(4, true) / 255 };
  }
  paintRect(x, y, w, h, { gradient, radius = 0, opacity = 1 }) {
    const op = "tidal_pixels_paint_rect";
    const amount = alpha(opacity);
    return this.#draw(op, pos(x), pos(y), length(w), length(h), length(radius),
      this.#gradientInput(op, gradient), amount);
  }
  shadow(x, y, w, h, { radius = 0, blur = 12, color = 0, opacity = 0.45 } = {}) {
    return this.#draw("tidal_pixels_shadow", pos(x), pos(y), length(w), length(h),
      length(radius), real(blur,"blur",0,256), rgb(color), alpha(opacity));
  }
  glass(x, y, w, h, { radius = 0, blur = 12, tint = 0xffffff, opacity = 0.15 } = {}) {
    return this.#draw("tidal_pixels_glass", pos(x), pos(y), length(w), length(h),
      length(radius), integer(blur, "blur", 0, 256), rgb(tint), alpha(opacity));
  }
  circle(x, y, radius, { color = 0xffffff, opacity = 1 } = {}) {
    return this.#draw("tidal_pixels_circle", pos(x), pos(y), length(radius),
      rgb(color), alpha(opacity));
  }
  glow(x, y, radius, { color = 0xffffff, opacity = 1 } = {}) {
    return this.#draw("tidal_pixels_glow", pos(x), pos(y), length(radius),
      rgb(color), alpha(opacity));
  }
  line(x0, y0, x1, y1, { thickness = 1, color = 0xffffff, opacity = 1 } = {}) {
    return this.#draw("tidal_pixels_line", pos(x0), pos(y0), pos(x1), pos(y1),
      length(thickness), rgb(color), alpha(opacity));
  }
  trace(values, { extent, x = 0, y = 0, width = this.#width, height = this.#height,
    columns = 0, color = 0x69e1e5, thickness = 1.75, opacity = 1 } = {}) {
    this.#open();
    if (!this.#api.tidal_pixels_trace || !this.#api.tidal_pixels_trace_point)
      throw new Error("Trace requires a matching pixel.wasm");
    integer(x, "x", 0, 8191);
    integer(y, "y", 0, 8191);
    integer(width, "width", 1, 8192 - x);
    integer(height, "height", 1, 8192 - y);
    integer(columns, "columns", 0, 8192);
    rgb(color);
    const amount = alpha(opacity);
    if (!Math.fround(real(thickness, "thickness", 0, 16)))
      throw new RangeError("Trace thickness must be positive");
    const { min, max } = extent ?? {};
    if (!Number.isFinite(min) || !Number.isFinite(max) || min > max ||
        !Number.isFinite(Math.fround(min)) || !Number.isFinite(Math.fround(max)))
      throw new RangeError("Expected finite float32 trace bounds with min <= max");
    const samples = pixelSamples(values);
    const count = integer(samples.length, "samples", 0, 1048576);
    const bytes = new Uint8Array(32), plot = new DataView(bytes.buffer);
    [x, y, width, height, columns, count].forEach((n, i) => plot.setUint32(i * 4, n, true));
    plot.setFloat32(24, min, true);
    plot.setFloat32(28, max, true);
    // Reuse staging for growing signals. The ABI requires aligned floats.
    const capacity = count ? 2 ** Math.ceil(Math.log2(count)) : 0;
    const input = this.#input(35 + 4 * capacity);
    const ptr = Math.ceil(input.byteOffset / 4) * 4;
    input.set(bytes, ptr - input.byteOffset);
    if (pixelLittleEndian) new Float32Array(input.buffer, ptr + 32, count).set(samples);
    else {
      const data = new DataView(input.buffer, ptr + 32, 4 * count);
      for (let i = 0; i < count; i++) data.setFloat32(4 * i, samples[i], true);
    }
    this.#draw("tidal_pixels_trace", ptr, ptr + 32, thickness, color, amount);
    return new PixelTrace(token, this, bytes);
  }
  path(commands, { tolerance = 0.2 } = {}) {
    this.#open();
    if (pathOps.some(op => typeof this.#api["tidal_pixels_" + op] !== "function"))
      throw new Error("This pixel.wasm does not support paths. Use the matching Tidal Pixels build.");
    real(tolerance, "tolerance", 0.001, 4096);
    const bytes = encodePath(commands);
    const input = this.#input(bytes.length);
    input.set(bytes);
    const ptr = this.#api.tidal_pixels_path_create(input.byteOffset, bytes.length / 28, tolerance) >>> 0;
    if (!ptr) throw new Error("Could not compile path. Check contour order, complexity and available memory.");
    const path = new VectorPath(token, this);
    this.#paths.set(path, ptr);
    return path;
  }
  #path(path) {
    this.#open();
    const ptr = this.#paths.get(path);
    if (!ptr) throw new Error("Path is closed or belongs to another pixel surface");
    return ptr;
  }
  #transform(transform) {
    if (transform === undefined) return 0;
    const bytes = transformBytes(transform);
    const input = this.#input(bytes.length);
    input.set(bytes);
    return input.byteOffset;
  }
  #paintPath(path, transform, stroke, style, color, gradient, opacity) {
    const ptr = this.#path(path);
    const amount = alpha(opacity);
    if (gradient === undefined) {
      const solid = rgb(color === undefined ? 0xffffff : color);
      return this.#draw(stroke ? "tidal_pixels_stroke_path" : "tidal_pixels_fill_path",
        ptr, this.#transform(transform), style, solid, amount);
    }
    if (color !== undefined) throw new TypeError("Choose color or gradient");
    const op = stroke ? "tidal_pixels_stroke_gradient" : "tidal_pixels_fill_gradient";
    const paint = this.#gradientInput(op, gradient, transform);
    return this.#draw(op, ptr, transform === undefined ? 0 : paint + gradientSize, style, paint, amount);
  }
  fillPath(path, { transform, rule = "evenodd", color, gradient, opacity = 1 } = {}) {
    return this.#paintPath(path, transform, false, fillRule(rule), color, gradient, opacity);
  }
  strokePath(path, { transform, thickness = 1, color, gradient, opacity = 1 } = {}) {
    return this.#paintPath(path, transform, true, strokeWidth(thickness), color, gradient, opacity);
  }
  clip(x, y, w, h, draw) {
    if (typeof draw !== "function") throw new TypeError("Expected a synchronous drawing callback");
    if (this.#depth === 32) throw new RangeError("Maximum clip depth is 32");
    this.#draw("tidal_pixels_push_clip", pos(x), pos(y), length(w), length(h));
    this.#depth++;
    try {
      const result = draw(this);
      if (typeof result?.then === "function") {
        Promise.resolve(result).catch(() => {});
        throw new TypeError("Clip callback must be synchronous");
      }
    } finally {
      this.#depth--;
      this.#draw("tidal_pixels_pop_clip");
    }
    return this;
  }

  // Transfer pointers and views stay private. Never retain a TypedArray
  // across calls that could grow the instance's linear memory.
  #input(n) {
    this.#open();
    const ptr = this.#api.tidal_pixels_input(this.#ptr, n) >>> 0;
    if (!ptr) throw new PixelAllocationError("Could not allocate pixel input buffer");
    return new Uint8Array(this.#api.memory.buffer, ptr, n);
  }
  get supportsHintBar() { return typeof this.#api?.tidal_pixels_hint_bar === "function"; }
  hintBar(items, options = {}) {
    const bar = prepareHintBar(items, options);
    const { x = 0, y = 0, width, height, cellWidth = 10, cellHeight = 24 } = options;
    this.#open();
    if (!this.#api.tidal_pixels_hint_bar) throw new Error("hintBar requires a matching pixel.wasm");
    integer(cellWidth, "cellWidth", 1, 8192);
    integer(cellHeight, "cellHeight", 1, 8192);
    integer(x, "x", 0, 8192);
    integer(y, "y", 0, 8192);
    const area = { x, y,
      width: integer(width === undefined ? Math.max(0, this.width - x) : width, "width", 0, 8192 - x),
      height: integer(height === undefined ? Math.max(0, this.height - y) : height, "height", 0, 8192 - y) };
    return this.#hintBar(area, bar, cellWidth, cellHeight);
  }
  presentHintBar(ui, items, options = {}) {
    const bar = prepareHintBar(items, options);
    const { x, y, width, height } = options;
    this.#open();
    const paint = this.#depth || !this.#api.tidal_pixels_hint_bar ? null : (w, h, cw, ch, layout) => {
      if (w > 8192 || h > 8192 || w * h > maxPixels) return null;
      // Only the optional high-resolution pass can fail softly. Cell validation
      // and closed targets still report errors before any pixel work starts.
      try {
        this.#resize(w, h);
        const area = { x: 0, y: 0, width: w, height: h };
        const layer = this.#hintBar(area, bar, cw, ch);
        if (layer && sameRect(layer.clip, area) && sameBar(layout, layer.cells)) return this.#view();
      } catch (error) {
        if (!(error instanceof PixelAllocationError)) throw error;
      }
      return null;
    };
    return presentBar(ui, bar, { x, y, width, height }, paint);
  }
  #hintBar(area, bar, cellWidth, cellHeight) {
    // The staging buffer can be byte-aligned. Reserve the clip alongside all
    // shared bar records so a second input request cannot invalidate them.
    const clip = Math.ceil(this.#input(3 + 16 + bar.bytes).byteOffset / 4) * 4;
    const rect = clip + 16, api = this.#api;
    const args = packHintBar(api.memory, rect, area, bar);
    const shown = api.tidal_pixels_hint_bar(this.#ptr, rect, cellWidth, cellHeight, ...args, clip) >>> 0;
    if (shown === 0xfffffffe) return null; // TIDAL_PIXELS_USE_CELLS
    const cells = readHintBar(api.memory, rect, bar, shown);
    return new PixelHintBarLayout(cells, area, readRect(new DataView(api.memory.buffer, clip, 16)), cellWidth, cellHeight);
  }
  #atlas(bytes) {
    this.#open();
    if (typeof this.#api.tidal_pixels_set_atlas !== "function" || typeof this.#api.tidal_pixels_metrics !== "function")
      throw new Error("Font atlases require a matching pixel.wasm");
    let ptr = 0, size = 0;
    if (bytes !== null) {
      size = integer(bytes.byteLength, "font atlas length (16 MiB max)", 1, 16 * 1024 * 1024);
      const input = this.#input(size);
      input.set(bytes);
      ptr = input.byteOffset;
    }
    if (!this.#api.tidal_pixels_set_atlas(this.#ptr, ptr, size))
      throw new Error("Could not install pixel font atlas");
    return this;
  }
  setAtlas(bytes) {
    if (!(bytes instanceof Uint8Array) || !ArrayBuffer.isView(bytes))
      throw new TypeError("Expected font atlas bytes as a Uint8Array");
    return this.#atlas(bytes);
  }
  clearAtlas() { return this.#atlas(null); }
  #encode(value, extra = 0) {
    if (typeof value !== "string") throw new TypeError("Expected a string");
    if (value.length > maxText) throw new RangeError("Expected at most 4096 UTF-8 bytes");
    const bytes = this.#input(maxText + extra);
    const { read, written } = encoder.encodeInto(value, bytes);
    if (read !== value.length || written > maxText) throw new RangeError("Expected at most 4096 UTF-8 bytes");
    return [bytes.byteOffset, written];
  }
  #measure(value, style, details) {
    const args = font(style);
    this.#open();
    if (typeof this.#api.tidal_pixels_metrics !== "function") {
      // Older ABI 1 modules have only the built-in font.
      if (details) throw new Error("Text metrics require a matching pixel.wasm");
      const n = this.#api.tidal_pixels_measure(...this.#encode(value), ...args);
      if (n < 0) throw new Error("Cannot measure text");
      return n;
    }
    // Reserve aligned output alongside the string. Read it after any memory growth.
    const [ptr, length] = this.#encode(value, 32 + 3);
    const out = Math.ceil((ptr + length) / 4) * 4;
    if (!this.#api.tidal_pixels_metrics(this.#ptr, ptr, length, ...args, out))
      throw new Error("Cannot measure text");
    const data = new DataView(this.#api.memory.buffer, out, 32);
    const advance = data.getFloat32(0, true);
    if (!details) return advance;
    return Object.freeze({
      advance, baseline: data.getFloat32(4, true),
      left: data.getFloat32(8, true), top: data.getFloat32(12, true),
      right: data.getFloat32(16, true), bottom: data.getFloat32(20, true),
      fallback: data.getUint32(24, true), missing: data.getUint32(28, true),
    });
  }
  measure(value, style = {}) { return this.#measure(value, style, false); }
  metrics(value, style = {}) { return this.#measure(value, style, true); }
  text(x, y, value, style = {}) {
    pos(x);
    pos(y);
    const args = [...font(style), rgb(style.color ?? 0xffffff), alpha(style.opacity ?? 1)];
    const data = this.#encode(value);
    const n = this.#api.tidal_pixels_text(this.#ptr, x, y, ...data, ...args);
    if (n < 0) throw new Error("Cannot draw text");
    return n;
  }
  #view() {
    this.#open();
    const ptr = this.#api.tidal_pixels_data(this.#ptr) >>> 0;
    return new Uint8Array(this.#api.memory.buffer, ptr, 3 * this.#width * this.#height);
  }
  rgb() { return this.#view().slice(); }
  colorAt(x, y) {
    this.#open();
    integer(x, "x", 0, this.#width - 1);
    integer(y, "y", 0, this.#height - 1);
    const bytes = this.#view();
    const i = 3 * (x + y * this.#width);
    return (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
  }
  copyRGB(output) {
    const pixels = this.#view();
    if (!(output instanceof Uint8Array || output instanceof Uint8ClampedArray) ||
        output.byteLength !== pixels.byteLength) throw new RangeError("RGB24 output length mismatch");
    output.set(pixels);
    return output;
  }
  writeRGB(bytes) {
    this.#outsideClip();
    if (!(bytes instanceof Uint8Array) && !(bytes instanceof Uint8ClampedArray))
      throw new TypeError("Expected RGB24 bytes");
    const view = this.#view();
    if (bytes.byteLength !== view.byteLength) throw new RangeError("RGB24 length mismatch");
    view.set(bytes);
    return this;
  }
  loadPNG(bytes, { maxWidth = 1280, maxHeight = 960, background = 0xffffff, allowTall = false } = {}) {
    this.#open();
    this.#outsideClip();
    dimensions(maxWidth, maxHeight);
    if (typeof allowTall !== "boolean") throw new TypeError("allowTall must be a boolean");
    return this.#loadPNG(bytes, maxWidth, maxHeight, background, Number(allowTall));
  }
  loadPNGExact(bytes, { background = 0xffffff } = {}) {
    this.#open();
    this.#outsideClip();
    return this.#loadPNG(bytes, 0, 0, background, 2); // TIDAL_PNG_EXACT
  }
  // Only ImageDeck's worker owns this flag. Never invoke application code
  // or yield to other surface operations with an in-flight Wasm decoder.
  _loadPNGInterruptible(bytes, {maxWidth, maxHeight, background, allowTall}, stop) {
    this.#open();
    this.#outsideClip();
    dimensions(maxWidth, maxHeight);
    if (!(stop instanceof Int32Array) || !stop.length) throw new TypeError("Expected a cancellation flag");
    return this.#loadPNG(bytes, maxWidth, maxHeight, background, Number(allowTall), stop);
  }
  #loadPNG(bytes, maxWidth, maxHeight, background, flags, stop) {
    rgb(background);
    if (!(bytes instanceof Uint8Array) && !(bytes instanceof Uint8ClampedArray))
      throw new TypeError("Expected PNG bytes");
    if (!bytes.byteLength || bytes.byteLength > 16 * 1024 * 1024)
      throw new RangeError(`PNG input length ${bytes.byteLength} bytes outside 1..16,777,216 bytes (16 MiB max)`);
    if (typeof this.#api.tidal_pixels_load_png !== "function")
      throw new Error("This pixel.wasm does not support PNG. Use the matching Tidal Pixels build.");
    const input = this.#input(bytes.byteLength);
    input.set(bytes);
    const ptr = input.byteOffset, size = input.length;
    const load = this.#api.tidal_pixels_load_png_status;
    if (stop && this.#api._tidal_pixels_png_start && this.#api._tidal_pixels_png_step) {
      if (Atomics.load(stop, 0)) return false;
      let status = this.#api._tidal_pixels_png_start(this.#ptr, size, maxWidth, maxHeight, background, flags);
      while (status === 7) {
        const cancel = Atomics.load(stop, 0);
        status = this.#api._tidal_pixels_png_step(this.#ptr, cancel);
        if (cancel) return false;
      }
      if (status) throw pngFailure(status, this.#api.memory, ptr, size, flags);
    } else if (typeof load === "function") {
      const status = load(this.#ptr, ptr, size, maxWidth, maxHeight, background, flags);
      if (status) throw pngFailure(status, this.#api.memory, ptr, size, flags);
    } else {
      // Older ABI 1 modules still support the original operation.
      if (flags) throw new Error("Use the matching pixel.wasm for this PNG operation");
      if (!this.#api.tidal_pixels_load_png(this.#ptr, ptr, size, maxWidth, maxHeight, background))
        throw new Error("Could not load PNG");
    }
    this.#width = this.#api.tidal_pixels_width(this.#ptr);
    this.#height = this.#api.tidal_pixels_height(this.#ptr);
    this.#image = undefined;
    return this;
  }
  layer(width, height) {
    this.#open();
    dimensions(width, height);
    return new PixelSurface(token, this.#api, width, height);
  }
  viewport(width, height) {
    this.#open();
    if (viewOps.some(op => typeof this.#api["tidal_pixels_view_" + op] !== "function"))
      throw new Error("This pixel.wasm does not support viewports. Use the matching Tidal Pixels build.");
    return new ImageViewport(token, this, this.#width, this.#height, width, height);
  }
  drawView(source, view, { x = 0, y = 0, sampling = "auto", opacity = 1 } = {}) {
    if (!(source instanceof PixelSurface)) throw new TypeError("Expected a PixelSurface");
    if (!(view instanceof ImageViewport)) throw new TypeError("Expected an ImageViewport");
    if (source === this) throw new RangeError("Source and destination must be distinct surfaces");
    integer(x, "x", -1048576, 1048576);
    integer(y, "y", -1048576, 1048576);
    const mode = ["auto", "nearest", "linear"].indexOf(sampling);
    if (mode < 0) throw new RangeError("Unknown image sampling mode");
    const amount = alpha(opacity);
    const { owner, state, bytes } = readViewport(view);
    owner.#open();
    source.#open();
    this.#open();
    if (source.#width !== state.getUint32(0, true) || source.#height !== state.getUint32(4, true))
      throw new RangeError("Source dimensions do not match the viewport");
    if (typeof this.#api.tidal_pixels_draw_view !== "function")
      throw new Error("This pixel.wasm does not support viewport drawing. Use the matching Tidal Pixels build.");

    // A layer shares this memory. A separately created surface needs one
    // temporary copy in the destination instance, even for a clipped draw.
    const copy = source.#api === this.#api ? null : new PixelSurface(token, this.#api, source.#width, source.#height);
    try {
      if (copy) copy.#view().set(source.#view());
      const input = this.#input(bytes.length);
      input.set(bytes);
      return this.#draw("tidal_pixels_draw_view", (copy ?? source).#ptr, input.byteOffset, x, y, mode, amount);
    } finally {
      copy?.destroy();
    }
  }
  composite(source, x, y, w, h, { radius = 0, opacity = 1 } = {}) {
    if (!(source instanceof PixelSurface)) throw new TypeError("Expected a PixelSurface");
    source.#open();
    const args = [pos(x), pos(y), length(w), length(h), length(radius), alpha(opacity)];
    // Only a distinct layer in the same instance can be read directly.
    // Preserve the snapshot for overlapping self-copies.
    const direct = source !== this && source.#api === this.#api;
    const input = direct ? source.#view() : this.#input(source.#width * source.#height * 3);
    if (!direct) input.set(source.#view());
    return this.#draw("tidal_pixels_composite", input.byteOffset, input.length,
      source.#width, source.#height, ...args);
  }
  mask(bytes, width, height, x, y, { color = 0xffffff, opacity = 1 } = {}) {
    dimensions(width, height);
    if (!(bytes instanceof Uint8Array) && !(bytes instanceof Uint8ClampedArray))
      throw new TypeError("Expected 8-bit coverage bytes");
    if (bytes.byteLength !== width * height) throw new RangeError("Mask length mismatch");
    integer(x, "x", -1048576, 1048576);
    integer(y, "y", -1048576, 1048576);
    const tint = rgb(color), amount = alpha(opacity);
    const input = this.#input(bytes.byteLength);
    input.set(bytes);
    return this.#draw("tidal_pixels_mask", input.byteOffset, input.length,
      width, height, x, y, tint, amount);
  }
  blit(context, x = 0, y = 0) {
    this.#open();
    integer(x, "x", -1048576, 1048576);
    integer(y, "y", -1048576, 1048576);
    const image = this.#image ??= context.createImageData(this.#width, this.#height);
    const dest = image.data;
    const bytes = this.#view();
    if (dest.length !== bytes.length / 3 * 4) throw new RangeError("Invalid image data");
    for (let i = 0, j = 0; i < bytes.length;) {
      dest[j++] = bytes[i++];
      dest[j++] = bytes[i++];
      dest[j++] = bytes[i++];
      dest[j++] = 255;
    }
    context.putImageData(image, x, y);
    return this;
  }
  #output(len, format = "Kitty graphics") {
    if (!len) throw new Error(`Could not encode ${format}`);
    const ptr = this.#api.tidal_pixels_output(this.#ptr) >>> 0;
    if (!ptr) throw new Error(`Missing ${format}`);
    return new Uint8Array(this.#api.memory.buffer, ptr, len >>> 0).slice();
  }
  encodePNG() {
    this.#open();
    if (typeof this.#api.tidal_pixels_encode_png !== "function")
      throw new Error("PNG export requires a matching pixel.wasm");
    return this.#output(this.#api.tidal_pixels_encode_png(this.#ptr), "PNG");
  }
  kitty(id, cols, rows) {
    this.#open();
    dimensions(cols, rows);
    return this.#output(this.#api.tidal_pixels_kitty(this.#ptr, imageId(id), cols, rows));
  }
  removeKitty(id) {
    this.#open();
    return this.#output(this.#api.tidal_pixels_remove_kitty(this.#ptr, imageId(id)));
  }

  // Preserve half blocks for existing callers. Custom fill/text hosts and
  // older Wasm builds keep the original JS half-block and luminance paths.
  drawTo(ui, { x = 0, y = 0, width, height, fit = "contain", background = 0,
               mode = "half", monochrome = false } = {}) {
    this.#open();
    integer(x, "x", 0, 8192);
    integer(y, "y", 0, 8192);
    rgb(background);
    if (typeof monochrome !== "boolean") throw new TypeError("monochrome must be boolean");
    if (!["contain", "cover", "stretch"].includes(fit)) throw new RangeError("Unknown image fit");
    if (!["quadrants", "half", "mono"].includes(mode)) throw new RangeError("Unknown image mode");
    if (monochrome) mode = "mono";
    const region = ui instanceof Region;
    const cols = integer(ui.width, "columns", region ? 0 : 1, 8192);
    const rows = integer(ui.height, "rows", region ? 0 : 1, 8192);
    const w = integer(width ?? Math.max(0, cols - x), "width", 0, 8192);
    const h = integer(height ?? Math.max(0, rows - y), "height", 0, 8192);
    const nx = Math.min(w, cols - x), ny = Math.min(h, rows - y);
    if (nx <= 0 || ny <= 0) return this;
    const sw = this.#width, sh = this.#height;
    if ((region || ui instanceof Tidal) && ui.supportsDrawRGB) {
      (region ? regionRGB : drawRGB).call(ui, sw, sh, this.#view(), { x, y, width: w, height: h, fit, background, mode });
      return this;
    }
    if (mode === "quadrants") throw new Error("Quadrants require a Tidal screen with drawRGB support");
    PixelSurface.#paintBlocks(ui, x, y, nx, ny, sw, sh, this.#view(), fit, background, mode, this);
    return this;
  }

  // ImageDeck already owns RGB. Sample only the requested cells and finish
  // reading the cache before a custom host can run its first text callback.
  static _monoRows({width, height, rgb}, cols, rows, background) {
    const result = [];
    PixelSurface.#paintBlocks({text: (_, y, line) => { result[y] = line; }},
      0, 0, cols, rows, width, height, rgb, "contain", background, "mono");
    return result;
  }

  static #paintBlocks(ui, x, y, nx, ny, sw, sh, bytes, fit, background, mode, surface) {
    // Match Image.sample in src/image.zig, fitting to the visible rectangle.
    const sx = nx / sw, sy = (2 * ny) / sh;
    const scale = fit === "contain" ? Math.min(sx, sy) : Math.max(sx, sy);
    const axis = (size, source) => {
      if (fit === "stretch") return pos => Math.floor(pos * source / size);
      if (scale * source <= 1)
        return pos => pos === Math.floor((size - 1) / 2) ? Math.floor(source / 2) : -1;
      return pos => Math.floor((pos + 0.5 - size / 2) / scale + source / 2);
    };
    const sourceX = axis(nx, sw), sourceY = axis(2 * ny, sh);
    // Custom hosts can allocate another layer during text/fill, detaching
    // the old buffer. Resume only if this surface still has the same size.
    const refresh = () => {
      if (!surface) return;
      surface.#open();
      if (surface.#width !== sw || surface.#height !== sh) throw new Error("Pixel surface resized during drawTo");
      if (!bytes.byteLength) bytes = surface.#view();
    };
    const sample = (px, py) => {
      if (px < 0 || py < 0 || px >= sw || py >= sh) return background;
      const i = (py * sw + px) * 3;
      return (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
    };
    const ramp = " .:-=+*#%@";
    const luma = rgb => (rgb >> 16) * 54 + ((rgb >> 8) & 255) * 183 + (rgb & 255) * 19;
    const style = { fg: 0, bg: 0 };
    for (let row = 0; row < ny; row++) {
      const py = sourceY(2 * row), qy = sourceY(2 * row + 1);
      if (mode === "mono") {
        let line = "";
        for (let col = 0; col < nx; col++) {
          const px = sourceX(col);
          const sum = luma(sample(px, py)) + luma(sample(px, qy));
          line += ramp[Math.floor(sum * ramp.length / 131072)];
        }
        ui.text(x, y + row, line);
        refresh();
        continue;
      }
      let start = 0;
      for (let col = 0; col < nx; col++) {
        const px = sourceX(col);
        const fg = sample(px, py), bg = sample(px, qy);
        if (col && (style.fg !== fg || style.bg !== bg)) {
          ui.fill(x + start, y + row, col - start, 1, "▀", style);
          refresh();
          start = col;
        }
        style.fg = fg;
        style.bg = bg;
      }
      ui.fill(x + start, y + row, nx - start, 1, "▀", style);
      refresh();
    }
  }
}

// Incremental Kitty transport. Each presenter owns a single placement, an
// exact snapshot and at most 16 × 16 tile IDs, regardless of frame count.
const maxAxis = 16, idRange = maxAxis * maxAxis;
const maxFirst = 0xffffffff - idRange + 1;
const reservations = new Set();
const yieldKitty = new WeakMap();
let nextId = 0x544a0000;

function reserve(requested) {
  // Reserve the entire range, including tiles a later resize might need.
  function overlaps(first) {
    for (const id of reservations) if (Math.abs(first - id) < idRange) return true;
    return false;
  }
  let id = requested;
  if (id === undefined) {
    const start = nextId;
    do {
      id = nextId;
      nextId = id + idRange > maxFirst ? idRange : id + idRange;
      if (!overlaps(id)) break;
      if (nextId === start) throw new RangeError("No free Kitty image IDs");
    } while (true);
  } else if (overlaps(id)) {
    throw new RangeError("Kitty image ID range already reserved");
  }
  reservations.add(id);
  return id;
}

// Derive both grids from the same integer units. Coprime sizes give one
// unsplit span, rather than introducing seams at fractional cell edges.
function spans(cells, pixels, target) {
  let units = cells, n = pixels;
  while (n) [units, n] = [n, units % n];
  const count = Math.min(maxAxis, units, Math.ceil(cells / target));
  return Array.from({ length: count }, (_, i) => {
    const start = Math.floor(i * units / count);
    const size = Math.floor((i + 1) * units / count) - start;
    return { cell: start * cells / units, cells: size * cells / units,
      pixel: start * pixels / units, pixels: size * pixels / units };
  });
}

function placement({ x = 0, y = 0, cols, rows }) {
  integer(x, "column", 0, 8191);
  integer(y, "row", 0, 8191);
  integer(cols, "columns", 1, 8192 - x);
  integer(rows, "rows", 1, 8192 - y);
  if (cols * rows > 1048576) throw new RangeError("Placement exceeds 1,048,576 cells");
  return { x, y, cols, rows };
}

function layout({ width, height }, { x, y, cols, rows }) {
  const tiles = [];
  const xs = spans(cols, width, 14);
  for (const b of spans(rows, height, 7)) {
    for (const a of xs) {
      tiles.push({
        index: tiles.length, col: x + a.cell + 1, row: y + b.cell + 1,
        cols: a.cells, rows: b.cells, width: a.pixels, height: b.pixels,
        offset: (b.pixel * width + a.pixel) * 3, stride: width * 3,
      });
    }
  }
  return { x, y, cols, rows, width, height, tiles, across: xs.length };
}

function sameLayout(last, { width, height }, { x, y, cols, rows }) {
  return last && last.width === width && last.height === height &&
    last.x === x && last.y === y && last.cols === cols && last.rows === rows;
}

// Skip entire matching row bands, then compare only the differing scanlines.
// This keeps a one-line change cheap even on a large capture. A full repaint
// usually identifies all changed tiles on the first line of each band.
function changes({ tiles, across }, src, prev) {
  const B = globalThis.Buffer;
  const view = typeof B?.prototype?.compare === "function"
    ? B.from(src.buffer, src.byteOffset, src.byteLength) : null;
  const equal = view
    ? (a, b) => view.compare(prev, a, b, a, b) === 0
    : (a, b) => {
      for (let i = a; i < b; i++) if (src[i] !== prev[i]) return false;
      return true;
    };
  let dirty;
  for (let base = 0; base < tiles.length; base += across) {
    const { offset, height, stride } = tiles[base];
    if (equal(offset, offset + height * stride)) continue;
    dirty ??= new Uint8Array(tiles.length);
    let remaining = across;
    for (let y = 0; y < height && remaining; y++) {
      const start = offset + y * stride;
      if (equal(start, start + stride)) continue;
      for (let i = base; i < base + across; i++) {
        if (dirty[i]) continue;
        const tile = tiles[i];
        const from = tile.offset + y * stride;
        if (equal(from, from + tile.width * 3)) continue;
        dirty[i] = 1;
        remaining--;
      }
    }
  }
  return dirty ? tiles.filter((_, index) => dirty[index]) : [];
}

const packetSize = 3072; // 4096 bytes after Base64, no intermediate padding
const parallelTiles = 3;
const stageLimit = 1024 * 1024;
const streamBlock = 64 * 1024;
const st = "\x1b\\";
const syncBegin = "\x1b[?2026h", syncEnd = "\x1b[?2026l";

function base64(bytes) {
  if (typeof bytes.toBase64 === "function") return bytes.toBase64();
  if (typeof globalThis.Buffer?.from === "function")
    return globalThis.Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("base64");
  return btoa(String.fromCharCode(...bytes));
}

// Copy a logical slice of a strided tile into contiguous, reusable storage.
function gather(tile, frame, scratch, start, length) {
  const stride = tile.width * 3;
  let offset = start % stride;
  let row = tile.offset + Math.floor(start / stride) * tile.stride;
  let cursor = 0;
  while (cursor < length) {
    const n = Math.min(length - cursor, stride - offset);
    scratch.set(frame.subarray(row + offset, row + offset + n), cursor);
    row += tile.stride;
    cursor += n;
    offset = 0;
  }
  return scratch.subarray(0, length);
}

// A tile can span the entire screenshot when the dimensions are coprime.
// Feed the compressor bounded blocks even for a non-contiguous rectangle.
// Pipeline owns cancellation of both ends if an asynchronous writer fails.
async function deflateStream(zlib, tile, frame, size, consume) {
  const { pipeline } = await import("node:stream/promises");
  function* input() {
    for (let offset = 0; offset < size; offset += streamBlock) {
      const length = Math.min(streamBlock, size - offset);
      if (tile.stride === tile.width * 3) {
        yield frame.subarray(tile.offset + offset, tile.offset + offset + length);
      } else {
        // zlib may still own the preceding block. Never mutate queued input.
        yield gather(tile, frame, new Uint8Array(length), offset, length);
      }
    }
  }
  await pipeline(input(), zlib.createDeflate({ level: 1 }), async output => {
    for await (const chunk of output) await consume(chunk);
  });
}

async function prepareTile(tile, frame, scratch, zlib) {
  const size = tile.width * tile.height * 3;
  let source = tile.stride === tile.width * 3
    ? frame.subarray(tile.offset, tile.offset + size) : null;
  let compressed = false, length = size;
  if (zlib && size >= 64) {
    let candidate, bytes = 0;
    if (size <= stageLimit) {
      source ??= gather(tile, frame, scratch, 0, size);
      candidate = await new Promise((resolve, reject) => {
        zlib.deflate(source, { level: 1, chunkSize: Math.min(size, streamBlock) },
          (err, result) => err ? reject(err) : resolve(result));
      });
      bytes = candidate.length;
    } else {
      // Measure before committing to o=z. Keep the compressed result if it
      // fits, otherwise count only. No source-sized deflate allocation.
      await deflateStream(zlib, tile, frame, size, chunk => {
        if (bytes + chunk.length <= stageLimit) scratch.set(chunk, bytes);
        bytes += chunk.length;
      });
      if (bytes <= stageLimit) candidate = scratch.subarray(0, bytes);
    }
    // Include the four extra control characters and Base64 padding.
    if (Math.ceil(bytes / 3) + 1 < size / 3) {
      source = candidate;
      compressed = true;
      length = bytes;
    }
  }
  return { source, compressed, length };
}

// Use at most three libuv workers, leaving room in the default pool for
// file I/O. Strided inputs share the existing 1 MiB staging limit. Wait
// for every reader before scratch or the snapshot can be reused on error.
async function prepareTiles(tiles, start, frame, scratch, zlib) {
  const jobs = [];
  let used = 0;
  for (let i = start; i < tiles.length && jobs.length < parallelTiles; i++) {
    const tile = tiles[i], size = tile.width * tile.height * 3;
    if (jobs.length && used + size > stageLimit) break;
    jobs.push(prepareTile(tile, frame, scratch?.subarray(used), zlib));
    used += size;
  }
  return (await Promise.allSettled(jobs)).map(result => {
    if (result.status === "rejected") throw result.reason;
    return result.value;
  });
}

async function sendTile(tile, id, frame, scratch, zlib, emit, prepared) {
  const { source, compressed, length } = prepared ?? await prepareTile(tile, frame, scratch, zlib);
  const size = tile.width * tile.height * 3;
  const header = `\x1b[${tile.row};${tile.col}H\x1b_Ga=T,f=24,s=${tile.width},v=${tile.height},` +
    `i=${id},p=1,c=${tile.cols},r=${tile.rows},C=1,` + (compressed ? "o=z," : "");
  function packet(begin, data) {
    const prefix = begin === 0 ? header : "\x1b_G";
    return emit(`${prefix}q=2,m=${begin + data.length < length ? 1 : 0};${base64(data)}${st}`);
  }
  if (compressed && !source) {
    // Large compressed output that still saves bytes. Re-encode the frozen
    // RGB snapshot directly into one in-flight packet, observing backpressure.
    let sent = 0, used = 0;
    await deflateStream(zlib, tile, frame, size, async chunk => {
      if (sent + used + chunk.length > length) throw new Error("Inconsistent zlib length");
      for (let start = 0; start < chunk.length;) {
        const n = Math.min(packetSize - used, chunk.length - start);
        scratch.set(chunk.subarray(start, start + n), used);
        used += n;
        start += n;
        if (used === packetSize) {
          await packet(sent, scratch.subarray(0, used));
          sent += used;
          used = 0;
        }
      }
    });
    if (sent + used !== length) throw new Error("Inconsistent zlib length");
    if (used) await packet(sent, scratch.subarray(0, used));
    return true;
  }
  for (let begin = 0; begin < length; begin += packetSize) {
    const end = Math.min(begin + packetSize, length);
    const data = source ? source.subarray(begin, end)
      : gather(tile, frame, scratch, begin, end - begin);
    await packet(begin, data);
  }
  return compressed;
}

// Local visible cell rectangles, split on the same boundaries as the RGB
// tiles. Undefined means the full tile, an empty list means fully hidden.
function tileClips({ x, y, cols, rows, width, height, tiles }, visible) {
  if (!visible?.length) return;
  if (!(visible instanceof Uint32Array) || visible.length > 64 || visible.length % 4 ||
      width % cols || height % rows) throw new RangeError("Invalid Kitty clip geometry");
  for (let i = 0; i < visible.length; i += 4) {
    const left = visible[i], top = visible[i + 1], w = visible[i + 2], h = visible[i + 3];
    if (!w || !h || left + w > cols || top + h > rows) throw new RangeError("Invalid Kitty clip");
    for (let j = 0; j < i; j += 4) {
      if (left < visible[j] + visible[j + 2] && visible[j] < left + w &&
          top < visible[j + 1] + visible[j + 3] && visible[j + 1] < top + h)
        throw new RangeError("Overlapping Kitty clips");
    }
  }
  const result = [];
  for (const t of tiles) {
    const tx = t.col - x - 1, ty = t.row - y - 1;
    const parts = [];
    let area = 0;
    for (let i = 0; i < visible.length; i += 4) {
      const left = Math.max(tx, visible[i]), top = Math.max(ty, visible[i + 1]);
      const w = Math.min(tx + t.cols, visible[i] + visible[i + 2]) - left;
      const h = Math.min(ty + t.rows, visible[i + 1] + visible[i + 3]) - top;
      if (w <= 0 || h <= 0) continue;
      area += w * h;
      parts.push(left - tx, top - ty, w, h);
    }
    if (area !== t.cols * t.rows) result[t.index] = parts;
  }
  return result.length ? result : undefined;
}

function sameClip(a, b) {
  return a === b || (a && b && a.length === b.length && a.every((v, i) => v === b[i]));
}

// Lowercase i drops placements only. Keep the image in the terminal for
// subsequent crops. At most 16 placements per tile fit in one small write.
function replacePlacements(tile, id, parts = [0, 0, tile.cols, tile.rows]) {
  const dx = tile.width / tile.cols, dy = tile.height / tile.rows;
  let commands = `\x1b_Ga=d,d=i,i=${id},q=2;${st}`;
  for (let i = 0; i < parts.length; i += 4) {
    const x = parts[i], y = parts[i + 1], w = parts[i + 2], h = parts[i + 3];
    commands += `\x1b[${tile.row + y};${tile.col + x}H\x1b_Ga=p,i=${id},p=${i / 4 + 1},` +
      `x=${x * dx},y=${y * dy},w=${w * dx},h=${h * dy},c=${w},r=${h},C=1,q=2;${st}`;
  }
  return commands;
}

export class KittyPresenter {
  #preferred;
  #first;
  #maxPixels;
  #compression;
  #synchronized;
  #layout;
  #clips;
  #frame;
  #scratch;
  #owned = 0;
  #deferred;
  #prepared;
  #busy = false;
  #repair = false;

  // Only the Node image bridge can arrange a follow-up frame. A custom
  // overlay using the session writer directly still sends a complete frame.
  static _interruptible(write, input) {
    yieldKitty.set(write, input);
  }

  constructor({ firstId, maxPixels: limit = maxPixels, compression = false, synchronized = true } = {}) {
    if (typeof compression !== "boolean" || typeof synchronized !== "boolean")
      throw new TypeError("compression and synchronized must be booleans");
    if (compression && !(typeof process !== "undefined" && process.versions?.node))
      throw new Error("Kitty compression requires node:zlib");
    if (firstId !== undefined) this.#preferred = integer(firstId, "firstId", 1, maxFirst);
    this.#maxPixels = integer(limit, "maxPixels", 1, maxPixels);
    this.#compression = compression;
    this.#synchronized = synchronized;
  }

  // No Wasm view escapes this synchronous operation, even if write() mutates
  // the original surface. Compare actual RGB bytes, without hash collisions.
  #capture(src, box, visible) {
    if (src.width * src.height > this.#maxPixels)
      throw new RangeError("Kitty frame exceeds maxPixels");
    const full = this.#repair || !sameLayout(this.#layout, src, box);
    const next = full ? layout(src, box) : this.#layout;
    const clips = tileClips(next, visible);
    const previous = full ? undefined : this.#clips;
    let pending = full ? next.tiles : changes(next, src.bytes, this.#frame);
    const changed = pending.length > 0;
    if (changed) this.#prepared = undefined;
    // The snapshot contains even the tiles that never reached the terminal.
    // Finish those first, using the newest pixels even under continuous input.
    if (!full && this.#deferred)
      pending = [...this.#deferred, ...pending.filter(t => !this.#deferred.has(t))];
    let moved;
    if (!full && (previous || clips)) {
      const uploads = new Set(pending);
      moved = next.tiles.filter(t => !uploads.has(t) && !sameClip(previous?.[t.index], clips?.[t.index]));
    }
    if (!pending.length) {
      this.#clips = clips;
      return { full, pending, moved };
    }

    let needed = 0;
    for (const t of pending) {
      const size = t.width * t.height * 3;
      if (this.#compression && size > stageLimit) needed = stageLimit;
      else if (t.stride !== t.width * 3)
        needed = Math.max(needed, this.#compression ? size : Math.min(size, packetSize));
    }
    if (this.#compression)
      needed = Math.min(stageLimit, src.bytes.length, needed * Math.min(parallelTiles, pending.length));
    const scratch = needed > (this.#scratch?.length ?? 0) ? new Uint8Array(needed) : this.#scratch;
    const frame = this.#frame?.length === src.bytes.length ? this.#frame : new Uint8Array(src.bytes.length);
    this.#first ??= reserve(this.#preferred);
    if (changed) frame.set(src.bytes);
    this.#frame = frame;
    this.#scratch = scratch;
    this.#layout = next;
    this.#clips = clips;
    return { full, pending, moved, previous };
  }

  invalidate() {
    if (this.#first !== undefined) this.#repair = true;
  }

  async present(surface, box, write) {
    return this.#run(write, () => {
      if (!(surface instanceof PixelSurface)) throw new TypeError("Expected a PixelSurface");
      const bounds = placement(box);
      return this.#capture(readSurface(surface), bounds);
    });
  }

  // Also used by the Node image bridge. No pixel.wasm instantiation, upload
  // or second rasterization is needed for a source already in RGB24.
  async presentRGB(width, height, bytes, box, write) {
    return this._presentRGB(width, height, bytes, box, write);
  }

  // The private Node bridge passes a packed copy of the renderer's clips.
  async _presentRGB(width, height, bytes, box, write, visible) {
    return this.#run(write, () => {
      dimensions(width, height);
      if (!(bytes instanceof Uint8Array || bytes instanceof Uint8ClampedArray))
        throw new TypeError("Expected RGB24 bytes");
      if (bytes.byteLength !== width * height * 3) throw new RangeError("RGB24 length mismatch");
      return this.#capture({ width, height, bytes }, placement(box), visible);
    });
  }

  async close(write) {
    return this.#run(write, null);
  }

  async #run(write, capture) {
    if (this.#busy) throw new Error("Kitty presenter busy: await the previous operation");
    if (typeof write !== "function") throw new TypeError("Expected a Kitty byte writer");
    this.#busy = true;
    try {
      const { full, pending, moved, previous } = capture ? capture() : { full: true, pending: [] };
      const stats = { tiles: capture ? this.#layout.tiles.length : 0, sent: 0,
        deleted: 0, compressed: 0, bytes: 0 };
      const changed = pending.length || moved?.length;
      if (!full && !changed) return stats;
      if (this.#first === undefined) return stats;

      const emit = async text => {
        const bytes = encoder.encode(text);
        const length = bytes.length;
        if (await write(bytes) === false)
          throw new Error("Kitty writer returned false: await drain before resolving");
        stats.bytes += length;
      };
      try {
        const repair = this.#repair;
        this.#repair = false;
        // A previous writer may have failed after any byte, even within APC.
        if (repair) await emit(st + (this.#synchronized ? syncEnd : ""));
        const sync = this.#synchronized && changed;
        const zlib = this.#compression && pending.length ? await import("node:zlib") : null;
        if (sync) await emit(syncBegin);
        if (full) {
          for (let i = 0; i < this.#owned; i++) {
            await emit(`\x1b_Ga=d,d=I,i=${this.#first + i},q=2;${st}`);
            stats.deleted++;
          }
          this.#owned = 0;
        }
        const input = yieldKitty.get(write);
        const missing = this.#deferred;
        this.#deferred = undefined;
        let batch = this.#prepared;
        this.#prepared = undefined;
        for (const tile of pending) {
          // If input arrived while zlib was preparing the first tile,
          // let the grid paint before starting the APC. On a fast link,
          // finish at least one tile on resumption. Never yield inside
          // a packet chain.
          const waiting = input?.ready();
          let pause = stats.sent && waiting;
          if (!pause && zlib && !batch?.length) {
            batch = await prepareTiles(pending, stats.sent, this.#frame, this.#scratch, zlib);
            pause = !waiting && (stats.sent || !missing) && input?.ready();
          }
          if (!pause && input) {
            const bytes = batch?.[0].length ?? tile.width * tile.height * 3;
            pause = input.hold(4 * Math.ceil(bytes / 3));
          }
          if (pause) {
            // Reuse the bounded batch only while the complete RGB snapshot
            // and layout match. A new capture invalidates both together.
            if (batch?.length) this.#prepared = batch;
            stats.deferred = true;
            this.#deferred = new Set(pending.slice(stats.sent));
            // Don't leave obsolete image data covering newly exposed cells.
            for (const stale of this.#deferred) {
              if (stale.index >= this.#owned || missing?.has(stale)) continue;
              await emit(`\x1b_Ga=d,d=I,i=${this.#first + stale.index},q=2;${st}`);
              stats.deleted++;
            }
            break;
          }
          this.#owned = Math.max(this.#owned, tile.index + 1);
          const before = stats.bytes, started = input && performance.now();
          const compressed = await sendTile(tile, this.#first + tile.index, this.#frame,
            this.#scratch, zlib, emit, batch?.shift());
          input?.transferred(stats.bytes - before, performance.now() - started);
          if (compressed) stats.compressed++;
          stats.sent++;
          if (previous?.[tile.index] || this.#clips?.[tile.index])
            await emit(replacePlacements(tile, this.#first + tile.index, this.#clips?.[tile.index]));
        }
        if (moved) {
          for (const tile of moved)
            await emit(replacePlacements(tile, this.#first + tile.index, this.#clips?.[tile.index]));
        }
        if (changed && stats.bytes) await emit("\x1b[H" + (sync ? syncEnd : ""));
      } catch (err) {
        this.#repair = true;
        throw err;
      }
      if (!capture) {
        reservations.delete(this.#first);
        this.#first = this.#frame = this.#layout = this.#clips = this.#scratch = this.#prepared = undefined;
        this.#repair = false;
      }
      return stats;
    } finally {
      this.#busy = false;
    }
  }
}

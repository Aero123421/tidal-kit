// Canvas host for Tidal's own incremental output. Full-screen frames use
// absolute cursor positions, style changes and UTF-8. No terminal emulation.
import { Attr, Tidal } from "./index.js";
import { inputSequence, pointerFrame } from "./input.js";

const decoder = new TextDecoder("utf-8", { fatal: true });
const attributes = [0, Attr.bold, Attr.dim, Attr.italic, Attr.underline, 0, 0, Attr.reverse, 0, Attr.strike];
const quadrants = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14];
const dots = [1, 2, 4, 64, 8, 16, 32, 128];
const box = new Map(Array.from("─│┌┐└┘├┤┬┴┼╴╵╶╷",
  (ch, i) => [ch, [5, 10, 12, 9, 6, 3, 14, 11, 13, 7, 15, 1, 2, 4, 8][i]]));

function rgb(n) {
  if (!Number.isInteger(n) || n < 0 || n > 0xffffff) throw new RangeError("Expected a 24-bit color");
  return n;
}

function css(color) {
  return "#" + color.toString(16).padStart(6, "0");
}

function indexed(n) {
  // The Zig renderer uses the fixed cube and gray ramp (indices 16..255).
  if (n >= 232) return (8 + 10 * (n - 232)) * 0x010101;
  const channel = v => v ? 55 + 40 * v : 0;
  const k = n - 16;
  return channel(Math.floor(k / 36)) << 16 | channel(Math.floor(k / 6) % 6) << 8 | channel(k % 6);
}

function sgr(style, parameters, options) {
  for (let i = 0; i < parameters.length; i++) {
    const code = parameters[i];
    if (code === 0) {
      style.fg = options.fg;
      style.bg = options.bg;
      style.attrs = 0;
    } else if (code === 38 || code === 48) {
      const kind = parameters[++i];
      if (kind !== 2 && kind !== 5) throw new Error("Unknown Tidal color encoding");
      style[code === 38 ? "fg" : "bg"] = kind === 5 ? indexed(parameters[++i]) :
        parameters[++i] << 16 | parameters[++i] << 8 | parameters[++i];
    } else if (attributes[code]) style.attrs |= attributes[code];
    else throw new Error("Unknown Tidal text attribute");
  }
}

function mix(fg, bg, amount) {
  let color = 0;
  for (let shift = 0; shift <= 16; shift += 8) {
    const a = (bg >> shift) & 255, b = (fg >> shift) & 255;
    color |= Math.round(a + (b - a) * amount) << shift;
  }
  return color;
}

// Integer edges keep touching cells and subcells opaque under fractional zoom.
function block(ctx, cp, x, y, w, h, ink, paper) {
  if (cp === 0x2580) ctx.fillRect(x, y, w, Math.round(h / 2));
  else if (cp <= 0x2588) {
    const top = Math.round(h * (0x2588 - cp) / 8);
    ctx.fillRect(x, y + top, w, h - top);
  } else if (cp <= 0x258f) ctx.fillRect(x, y, Math.round(w * (0x2590 - cp) / 8), h);
  else if (cp === 0x2590 || cp === 0x2595) {
    const left = Math.round(w * (cp === 0x2590 ? 0.5 : 0.875));
    ctx.fillRect(x + left, y, w - left, h);
  } else if (cp === 0x2594) ctx.fillRect(x, y, w, Math.round(h / 8));
  else if (cp < 0x2594) {
    ctx.fillStyle = css(mix(ink, paper, (cp - 0x2590) / 4));
    ctx.fillRect(x, y, w, h);
    ctx.fillStyle = css(ink);
  } else {
    const left = Math.round(w / 2), top = Math.round(h / 2);
    const mask = quadrants[cp - 0x2596];
    if (mask & 1) ctx.fillRect(x, y, left, top);
    if (mask & 2) ctx.fillRect(x + left, y, w - left, top);
    if (mask & 4) ctx.fillRect(x, y + top, left, h - top);
    if (mask & 8) ctx.fillRect(x + left, y + top, w - left, h - top);
  }
}

function braille(ctx, cp, x, y, w, h) {
  for (let i = 0; i < 8; i++) {
    if (!(cp & dots[i])) continue;
    const col = i >> 2, row = i & 3;
    const sx = Math.round(w * (col + .2) / 2), sy = Math.round(h * (row + .2) / 4);
    const ex = Math.round(w * (col + .8) / 2), ey = Math.round(h * (row + .8) / 4);
    ctx.fillRect(x + sx, y + sy, ex - sx, ey - sy);
  }
}

function lines(ctx, mask, x, y, w, h, thickness) {
  const t = Math.min(thickness, w, h);
  const u = Math.floor((w - t) / 2), v = Math.floor((h - t) / 2);
  const left = mask & 1 ? 0 : u, top = mask & 2 ? 0 : v;
  if (mask & 5) ctx.fillRect(x + left, y + v, (mask & 4 ? w : u + t) - left, t);
  if (mask & 10) ctx.fillRect(x + u, y + top, t, (mask & 8 ? h : v + t) - top);
}

function glyph(ctx, ch, x, y, w, h, paths) {
  ctx.save();
  try {
    ctx.translate(x, y);
    // maxWidth alone does not confine italic overhang or fallback fonts.
    const key = w + ":" + h;
    let path = paths.get(key);
    if (!path) {
      path = new Path2D();
      path.rect(0, 0, w, h);
      paths.set(key, path);
    }
    ctx.clip(path);
    ctx.fillText(ch, w / 2, h * .54, w);
  } finally {
    ctx.restore();
  }
}

function paint(ctx, frame, bytes, options) {
  const { ui, columns, rows, width, height } = frame;
  const dy = height / rows;
  // Multiply before dividing. Rounding 7 * (115 / 14), for example, would
  // place the 8th cell one pixel to the left of its pointer boundary.
  const edge = col => Math.round(col * width / columns);
  const thickness = Math.max(1, Math.round(dy / 18));
  const face = Math.max(1, Math.round(options.fontScale * dy)) + "px " + options.fontFamily;
  const paths = new Map();
  const style = { fg: options.fg, bg: options.bg, attrs: 0 };
  let x = 0, y = 0, font = -1;
  ctx.setTransform(1, 0, 0, 1, 0, 0);
  ctx.globalAlpha = 1;
  ctx.globalCompositeOperation = "source-over";
  ctx.filter = "none";
  ctx.shadowColor = "transparent";
  ctx.direction = "ltr";
  ctx.textBaseline = "middle";
  ctx.textAlign = "center";
  const text = decoder.decode(bytes);
  for (const match of text.matchAll(/\x1b\[([0-9;]*)([HmX])|([^\x1b]+)/g)) {
    // Tidal emits ECH immediately before a glyph of uncertain terminal
    // width. Canvas paints the full cell background with the glyph.
    if (match[2] === "X") continue;
    if (match[2]) {
      const params = match[1].split(";").map(Number);
      if (match[2] === "H") {
        y = params[0] - 1;
        x = params[1] - 1;
      } else sgr(style, params, options);
      continue;
    }
    if (y >= rows) continue;
    const { attrs } = style;
    const paper = attrs & Attr.reverse ? style.fg : style.bg;
    const color = attrs & Attr.reverse ? style.bg : style.fg;
    const ink = attrs & Attr.dim ? mix(color, paper, .6) : color;
    const back = css(paper), front = css(ink);
    const next = attrs & (Attr.bold | Attr.italic);
    if (font !== next) {
      font = next;
      ctx.font = (font & Attr.italic ? "italic " : "") + (font & Attr.bold ? "bold " : "") + face;
    }
    const run = match[3], start = edge(x), top = Math.round(y * height / rows);
    const h = Math.round((y + 1) * height / rows) - top;
    const plain = /^[\x20-\x7e\u2500-\u259f\u2800-\u28ff]+$/.test(run);
    if (plain) {
      ctx.fillStyle = back;
      ctx.fillRect(start, top, edge(x + run.length) - start, h);
      ctx.fillStyle = front;
    }
    for (let i = 0; i < run.length;) {
      const left = edge(x);
      let ch;
      if (plain) {
        ch = run[i++];
        x++;
      } else {
        // Re-segmenting the run can join independent cells, e.g. two
        // Hangul jamo. Only the current grid knows their original boundaries.
        const cell = ui.cellAt(x, y);
        if (!cell?.width || !cell.text || !run.startsWith(cell.text, i))
          throw new Error("The canvas no longer matches the rendered grid");
        ch = cell.text;
        i += ch.length;
        x += cell.width;
        ctx.fillStyle = back;
        ctx.fillRect(left, top, edge(x) - left, h);
        ctx.fillStyle = front;
      }
      if (ch === " ") continue;
      const cp = ch.length === 1 ? ch.charCodeAt(0) : 0;
      const w = edge(x) - left;
      if (cp >= 0x2580 && cp < 0x25a0) block(ctx, cp, left, top, w, h, ink, paper);
      else if (cp >= 0x2800 && cp < 0x2900) braille(ctx, cp, left, top, w, h);
      else if (box.has(ch)) lines(ctx, box.get(ch), left, top, w, h, thickness);
      else glyph(ctx, ch, left, top, w, h, paths);
    }
    const end = edge(x);
    if (attrs & Attr.underline) ctx.fillRect(start, top + Math.max(0, h - 2 * thickness), end - start, thickness);
    if (attrs & Attr.strike) ctx.fillRect(start, top + Math.floor((h - thickness) / 2), end - start, thickness);
  }
}

function coordinate(pixel, count, extent) {
  // Invert round(index * extent / count), including exact half-pixel ties.
  return Math.ceil((Math.floor(pixel) + .5) * count / extent) - 1;
}

/** One dedicated Canvas 2D context. The host owns the backing dimensions. */
export class CanvasRenderer {
  #ctx;
  #options;
  #frame;
  #token = Symbol();
  #presented;
  #busy = false;

  constructor(context, { fontFamily = 'ui-monospace, "DejaVu Sans Mono", monospace',
                          fontScale = .75, fg = 0xf2f1fc, bg = 0x0b0e18 } = {}) {
    if (!context?.canvas || typeof context.fillText !== "function")
      throw new TypeError("Expected a Canvas 2D context");
    if (typeof fontFamily !== "string" || !fontFamily.trim()) throw new TypeError("Expected a font family");
    if (!Number.isFinite(fontScale) || fontScale <= 0 || fontScale > 1)
      throw new RangeError("fontScale must be in (0, 1]");
    this.#ctx = context;
    this.#options = { fontFamily, fontScale, fg: rgb(fg), bg: rgb(bg) };
  }

  /** After a font load, restored context or same-size backing store reset. */
  invalidate() {
    this.#token = Symbol();
    this.#frame = undefined;
  }

  /** Consume a synchronous Tidal frame, returning its ANSI byte count. */
  present(ui, { rows = ui.height } = {}) {
    if (this.#busy) throw new Error("Canvas presentation is already in progress");
    if (!(ui instanceof Tidal)) throw new TypeError("Expected a Tidal screen");
    const ctx = this.#ctx;
    const { width, height } = ctx.canvas;
    const columns = ui.width, revision = ui.sizeRevision;
    if (!Number.isInteger(rows) || rows <= 0 || rows > ui.height)
      throw new RangeError("Expected a positive number of visible rows within the screen");
    if (width < columns || height < rows || ctx.isContextLost?.()) {
      this.invalidate();
      throw new Error("Canvas is unavailable or smaller than the visible grid");
    }
    const last = this.#frame;
    if (!last || last.ui !== ui || last.revision !== revision || last.rows !== rows ||
        last.width !== width || last.height !== height) this.invalidate();
    const token = this.#token;
    this.#busy = true;
    try {
      // A new tree can have identical pixels but different pointer targets.
      this.#presented = inputSequence();
      const bytes = ui.render(token);
      if (!bytes.length) return 0;
      const frame = { ui, revision, columns, rows, width, height };
      ctx.save();
      try {
        paint(ctx, frame, bytes, this.#options);
      } finally {
        ctx.restore();
      }
      if (token !== this.#token || ui.sizeRevision !== revision || ctx.isContextLost?.() ||
          ctx.canvas.width !== width || ctx.canvas.height !== height)
        throw new Error("Canvas changed during presentation");
      this.#frame = frame;
      return bytes.length;
    } catch (err) {
      this.invalidate();
      throw err;
    } finally {
      this.#busy = false;
    }
  }

  [pointerFrame](canvas, focus) {
    if (canvas !== this.#ctx.canvas) throw new TypeError("Expected the renderer’s own canvas");
    if (this.#frame && focus[pointerFrame](this.#frame.ui, this.#presented) && this.point(0, 0))
      return this.#token;
  }

  /** Map backing pixels in the last successful frame to a Tidal mouse point. */
  point(x, y) {
    const frame = this.#frame;
    const { canvas } = this.#ctx;
    if (!frame || this.#ctx.isContextLost?.() || this.#busy ||
        canvas.width !== frame.width || canvas.height !== frame.height ||
        frame.ui.sizeRevision !== frame.revision ||
        !Number.isFinite(x) || !Number.isFinite(y) || x < 0 || y < 0 || x >= frame.width || y >= frame.height)
      return null;
    const { columns, rows, width, height } = frame;
    const point = { x: coordinate(x, columns, width), y: coordinate(y, rows, height) };
    if (width <= 65536 && height <= 65536 && width % columns === 0 && height % rows === 0 &&
        width / columns <= 65535 && height / rows <= 65535) {
      point.pixel = { x: Math.floor(x), y: Math.floor(y), cellWidth: width / columns, cellHeight: height / rows };
    }
    return point;
  }
}

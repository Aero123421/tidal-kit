const partitions = [1, 2, 4, 8, 3, 5, 9];

// Box filter with exact fractional pixel coverage. In these integer units
// each output sample covers width * height units, even at non-integral zoom.
function sample(item, w, h, x, y, background, points, at, stop) {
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
    // A single quadrant in a tiny pane can cover millions of source
    // pixels. Release the worker for navigation even within that sample.
    if (stop && (j & 15) === 0 && Atomics.load(stop, 0)) return;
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

// During a live resize, bound the first pass by terminal cells. Sample
// the centers of four equal subrectangles of each quadrant. The worker
// then integrates the original pixels at exactly the same geometry.
function draftSample(item, w, h, x, y, background, points, at) {
  if (x < 0 || y < 0 || x >= w || y >= h)
    return sample(item, w, h, x, y, background, points, at);
  const {width, height, rgb} = item;
  const left = Math.floor((x + .25) * width / w) * 3;
  const right = Math.floor((x + .75) * width / w) * 3;
  const top = Math.floor((y + .25) * height / h) * width * 3;
  const bottom = Math.floor((y + .75) * height / h) * width * 3;
  for (let i = 0; i < 3; i++)
    points[at + i] = (rgb[top + left + i] + rgb[top + right + i] +
      rgb[bottom + left + i] + rgb[bottom + right + i] + 2) >> 2;
}

export function rasterize(item, cols, rows, background, draft = false, stop) {
  const read = draft ? draftSample : sample;
  // Terminal cells are twice as tall as wide. Keep an extreme aspect
  // ratio visible by fitting to at least one quadrant along each axis.
  const w = Math.max(1, Math.min(cols * 2, Math.round(rows * 4 * item.width / item.height)));
  const h = Math.max(1, Math.min(rows * 2, Math.round(cols * item.height / item.width)));
  const left = Math.floor((cols * 2 - w) / 2), top = Math.floor((rows * 2 - h) / 2);
  const data = new Uint32Array(cols * rows * 2);
  const points = new Uint8Array(12);
  let at = 0;
  for (let y = -top; y < 2 * rows - top; y += 2) {
    if (stop && Atomics.load(stop, 0)) return;
    for (let x = -left; x < 2 * cols - left; x += 2) {
      read(item, w, h, x, y, background, points, 0, stop);
      read(item, w, h, x + 1, y, background, points, 3, stop);
      read(item, w, h, x, y + 1, background, points, 6, stop);
      read(item, w, h, x + 1, y + 1, background, points, 9, stop);
      if (stop && Atomics.load(stop, 0)) return;
      fit(points, data, at, background);
      at += 2;
    }
  }
  return data;
}

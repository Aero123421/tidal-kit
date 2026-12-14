import { Gradient } from "../../bindings/js/pixels.js";

export const day = 24 * 60;
export const wrap = minutes => ((minutes % day) + day) % day;
export const paper = 0x111421, ink = 0xf6f4ee, muted = 0xb7bdd4;
export const colors = [0xa69aff, 0xffb26f];
const turn = 2 * Math.PI;
const angle = minutes => turn * (minutes / day - 0.25);

// Use one geometry for the raster, pointer hit tests, and drag offsets.
export function dialGeometry(ui, area) {
  const metrics = ui.measureImage(area);
  const cells = metrics.kind === "cells";
  const width = cells ? 4 * area.width : metrics.rasterWidth;
  const height = cells ? 8 * area.height : metrics.rasterHeight;
  const map = ui.paneMap(width, height, area);
  const x = width / 2, y = height / 2, size = Math.min(width, height);
  const radius = size * 0.405;
  const handle = size * (cells ? 0.062 : 0.046);
  // Include the rim in the angular grab area. Cell-mode knobs are wider.
  const grab = Math.ceil(Math.asin(handle * 1.12 / radius) * day / turn);
  function at(minutes, distance = radius) {
    const a = angle(minutes);
    return [x + distance * Math.cos(a), y + distance * Math.sin(a)];
  }
  function pointer(event, dragging) {
    const p = map.pointer(event, dragging ? "free" : "inside");
    if (!p) return null;
    const dx = p.x - x, dy = p.y - y;
    const r = Math.hypot(dx, dy);
    if (r < size * 0.12 || (!dragging && Math.abs(r - radius) > size * 0.09)) return null;
    return wrap((Math.atan2(dy, dx) / turn + 0.25) * day);
  }
  return { width, height, cells, size, radius, handle, grab, x, y, at, pointer };
}

function arc(surface, g, start, length, style) {
  const path = surface.path([["arc", g.x, g.y, g.radius, g.radius, angle(start), length / day * turn]]);
  try {
    surface.strokePath(path, style);
  } finally {
    path.destroy();
  }
}

function watchFace(surface, g) {
  const { size, x, y, at, cells } = g;
  surface.clear(paper);
  arc(surface, g, 0, day, { color: 0x353c58, thickness: size * (cells ? 0.088 : 0.06) });
  if (!cells && size >= 144) {
    for (let i = 0; i < 96; ++i) {
      const major = i % 4 === 0;
      surface.line(...at(i * 15, size * 0.451), ...at(i * 15, size * (major ? 0.479 : 0.462)),
        { thickness: size * (major ? 0.0046 : 0.0032), color: major ? muted : 0x555d7c });
    }
    for (let h = 0; h < 24; h += size < 280 ? 6 : 3) {
      const style = { size: Math.round(size * 0.045), bold: h % 6 === 0 };
      const [cx, cy] = at(h * 60, size * 0.304);
      const label = String(h).padStart(2, "0");
      surface.text(cx - surface.measure(label, style) / 2, cy - style.size / 2, label,
        { ...style, color: style.bold ? ink : muted });
    }
  }
  // The inset is cut from the same ground so no opacity accumulates on redraw.
  const r = size * (cells ? 0.155 : 0.106);
  surface.circle(x - r * 0.15, y, r, { color: 0xffe6bc });
  surface.circle(x + r * 0.35, y - r * 0.36, r * 0.91, { color: paper });
  if (!cells) {
    for (const [dx, dy, scale] of [[0.78, -0.57, 0.185], [0.2, -1.16, 0.09], [1.19, 0, 0.085]]) {
      const cx = x + r * dx, cy = y + r * dy, s = r * scale;
      const star = surface.path([["move", cx, cy - s], ["line", cx + s * 0.22, cy - s * 0.22],
        ["line", cx + s, cy], ["line", cx + s * 0.22, cy + s * 0.22], ["line", cx, cy + s],
        ["line", cx - s * 0.22, cy + s * 0.22], ["line", cx - s, cy], ["line", cx - s * 0.22, cy - s * 0.22], ["close"]]);
      try { surface.fillPath(star, { color: 0xffe6bc }); } finally { star.destroy(); }
    }
  }
}

// Cache the static face and redraw only the arc and handles during a drag.
export function createDial(surface) {
  const face = surface.layer(1, 1);
  let cached;
  function render(g, times, focus) {
    const { width, height, x, y, size, at, cells } = g;
    surface.resize(width, height);
    surface.composite(face, 0, 0, width, height);
    const length = wrap(times[1] - times[0]);
    if (length) {
      // Place the seam halfway through the unselected interval, even across midnight.
      const gap = (day - length) / 2;
      const gradient = new Gradient({
        kind: "sweep", from: [x, y], to: at(times[0] - gap),
        stops: [
          { offset: gap / day, color: colors[0] },
          { offset: 0.5, color: 0xf295bc },
          { offset: 1 - gap / day, color: colors[1] },
        ],
      });
      arc(surface, g, times[0], length, { gradient, thickness: size * (cells ? 0.088 : 0.06) });
    }
    const { handle } = g;
    for (const i of [1 - focus, focus]) {
      const p = at(times[i]);
      surface.circle(...p, handle * 1.12, { color: paper });
      surface.circle(...p, handle * 0.97, { color: i === focus ? ink : colors[i] });
      surface.circle(...p, handle * 0.66, { color: paper });
      if (i === focus) surface.circle(...p, handle * 0.42, { color: colors[i] });
    }
  }
  function draw(ui, area, g, times, focus) {
    const { width, height, cells, size, at } = g;
    if (width !== face.width || height !== face.height || cached?.cells !== cells) {
      cached = null;
      face.resize(width, height);
      watchFace(face, g);
    }
    if (!cached || times[0] !== cached.start || times[1] !== cached.end || focus !== cached.focus) {
      render(g, times, focus);
      cached = { start: times[0], end: times[1], focus, cells };
    }
    surface.drawTo(ui, { ...area, mode: "quadrants", fit: "stretch" });
    // When a pixel font would become a smudge, keep the hour marks as text.
    if (cells && size >= 120) {
      for (const hour of [0, 6, 12, 18]) {
        const [px, py] = at(hour * 60, size * 0.27);
        ui.text(area.x + Math.round(px / 4) - 1, area.y + Math.floor(py / 8),
          String(hour).padStart(2, "0"), { bg: paper, fg: muted });
      }
    }
  }
  return { draw, destroy() { face.destroy(); surface.destroy(); } };
}

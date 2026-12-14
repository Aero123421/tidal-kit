import { Attr } from "../../bindings/js/index.js";
import { colors, dialGeometry, ink, muted, paper, wrap } from "./dial.mjs";

const two = n => String(n).padStart(2, "0");
export const clock = minutes => two(Math.floor(minutes / 60)) + ":" + two(minutes % 60);

// Two adjacent background cells make one square. This avoids the seams
// that some terminal fonts leave between half blocks after a partial update.
const font = {
  0: [7, 5, 5, 5, 7], 1: [2, 6, 2, 2, 7], 2: [7, 1, 7, 4, 7], 3: [7, 1, 7, 1, 7],
  4: [5, 5, 7, 1, 1], 5: [7, 4, 7, 1, 7], 6: [7, 4, 7, 5, 7], 7: [7, 1, 3, 2, 2],
  8: [7, 5, 7, 5, 7], 9: [7, 5, 7, 1, 7], ":": [0, 1, 0, 1, 0], "_": [0, 0, 0, 0, 7],
};
function digits(ui, x, y, label, color) {
  for (const c of label) {
    for (let bit = c === ":" ? 1 : 4; bit; bit >>= 1) {
      for (const [row, mask] of font[c].entries()) {
        if (mask & bit) ui.fill(x, y + row, 2, 1, " ", { bg: color });
      }
      x += 2;
    }
    x++;
  }
}

const actions = [
  { key: "Tab", label: "Switch", compact: "", priority: 9, action: "tab" },
  { key: "←→", label: "5 min", compact: "", priority: 7, action: "right" },
  { key: "↑↓", label: "1 hour", compact: "", priority: 6, action: "up" },
  { key: "0–9", label: "Type HHMM", compact: "Type", priority: 5 },
  { key: "Space", label: "Invert", priority: 4, action: " " },
  { key: "r", label: "Reset", priority: 2, action: "r" },
  { key: "Esc", label: "Cancel", compact: "", priority: 8, action: "escape" },
  { key: "Enter", label: "Print", compact: "", priority: 10, action: "enter" },
];
const editing = [
  { key: "0–9", label: "Type HHMM", compact: "", priority: 8 },
  { key: "Backspace", label: "Erase", compact: "", priority: 7, action: "backspace" },
  { key: "Esc", label: "Discard edit", compact: "", priority: 10, action: "escape" },
];

export function layout(ui) {
  const w = ui.width, h = ui.height;
  if (w < 18 || h < 5) return null;
  const height = Math.min(h - 1, 34);
  const mono = ui.contrastRatio(ink, paper) === null;
  const width = Math.min(w, 34 + 2 * height + 6);
  const bounds = { x: (w - width) >> 1, y: (h - height - 1) >> 1, width, height };
  const show = height >= 10 && !mono;
  const tracks = ui.arrange(bounds, "columns", 2, [
    { min: 21, priority: 1, weight: 2 }, { min: 23, max: 34 },
  ]);
  const area = show && tracks.shown === 2 ? tracks.rects[0] : null;
  const dial = area ? dialGeometry(ui, area) : null;
  const right = area ? tracks.rects[1] : bounds;
  const size = Math.min(right.width, 32);
  const big = size >= 32 && height >= 21 && !mono;
  const inset = size >= 20 ? 1 : 0;
  const x = right.x + ((right.width - size) >> 1) + inset;
  const extent = size - 2 * inset;
  const block = big ? 21 : Math.min(11, height);
  const y = right.y + ((height - block) >> 1);
  const rows = big ? [3, 11] : [Math.floor(block / 3), Math.floor(2 * block / 3)];
  const fields = rows.map(offset => ({ x, y: y + offset, width: extent, height: big ? 7 : 1 }));
  return { area, dial, fields, big, x, y, extent, block };
}

export function draw(ui, state, boxes, face) {
  ui.clear(paper);
  const text = (x, y, value, fg = ink, attrs = 0) => ui.text(x, y, value, { bg: paper, fg, attrs });
  if (!boxes) {
    const message = ui.width >= 16 ? "Resize to 18 x 5" : "18 x 5";
    if (ui.width >= 6) text(0, 0, message, muted);
    if (ui.height >= 2 && ui.width >= 8) text(0, 1, "Esc quit");
    return;
  }
  const { area, dial, fields, big, x, y, extent, block } = boxes;
  const { times, focus, typed } = state;
  if (dial) face.draw(ui, area, dial, times, focus);
  const right = (row, value, fg = muted) => text(x + extent - value.length, row, value, fg);
  text(x, y, "Quiet hours", ink, Attr.bold);
  if (extent >= 19) right(y, "Daily");
  for (const [i, name] of ["Start", "End"].entries()) {
    const active = focus === i;
    const row = fields[i].y;
    const digits4 = typed.padEnd(4, "_");
    const value = active && typed ? digits4.slice(0, 2) + ":" + digits4.slice(2) : clock(times[i]);
    const label = !i || times[1] >= times[0] ? name : extent >= 23 ? "End · next day" : "End +1d";
    text(x, row, (active ? "› " : "  ") + label, colors[i], active ? Attr.bold : 0);
    right(row, value, active ? ink : muted);
    if (big) digits(ui, x, row + 2, value, colors[i]);
  }
  const length = wrap(times[1] - times[0]);
  const duration = Math.floor(length / 60) + " h " + two(length % 60) + " min";
  const row = y + block - 1;
  const error = state.pasteError ? "Invalid paste" : typed.length === 4 ? "Invalid time" :
    !typed && !length ? "Times must differ" : "";
  if (error) text(x, row, error, 0xff9e8d, Attr.bold);
  else if (typed) text(x, row, "Type HHMM", muted);
  else if (extent >= 22) {
    text(x, row, "Duration", muted);
    right(row, duration, ink);
  } else text(x, row, duration);
  const items = state.pasteError ? [editing[0], editing[2]] : typed ? editing :
    length ? actions : actions.slice(0, -1);
  const hints = ui.hints(items, { y: ui.height - 1, align: "center", gap: 2,
    key: { bg: 0x1c2032, fg: ink, attrs: Attr.bold }, label: { bg: 0x1c2032, fg: muted } });
  boxes.hint = col => {
    const index = hints.hit(col);
    const action = items[index]?.action;
    if (action === "right" && col === hints.spans[index].x) return "left";
    if (action === "up" && col === hints.spans[index].x + 1) return "down";
    return action;
  };
}

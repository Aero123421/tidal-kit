// Brand built-in Kitty overlays without touching custom overlay properties.
export const kittyDecks = new WeakMap();
export const cellDecks = new WeakSet();

// A runSession writer can pass through a custom overlay to an ImageDeck.
export const gridPending = new WeakMap();

function indirect(e) {
  return e.TMUX || e.STY || e.ZELLIJ || e.SSH_CLIENT || e.SSH_TTY || e.SSH_CONNECTION;
}

// Terminal colors do not affect pointer reports. Only auto-detect a
// zero-based origin in a direct Kitty window, never from TERM alone.
export function localKitty(e) {
  return !!e.KITTY_WINDOW_ID && e.TERM === "xterm-kitty" && !indirect(e);
}

// Automatic image protocols are restricted to known local terminals.
export function localGraphics(e) {
  if (e.NO_COLOR || indirect(e) ||
      /^(tmux|screen|linux$|dumb$)/i.test(e.TERM || "")) return false;
  return !!(e.KITTY_WINDOW_ID || /^xterm-(kitty|ghostty)$/i.test(e.TERM) || /^(kitty|ghostty)$/i.test(e.TERM_PROGRAM));
}

// Only ImageDeck owns the choice of letterbox size. The lower-level
// KittyPresenter always uses the caller's exact requested placement.
// Mirror spans() in pixels.js without allocating a layout for each candidate.
// Keep the axis limit (16) and the cell targets (14 × 7) aligned with it.
function largestSpan(cells, pixels, target) {
  let units = cells, n = pixels;
  while (n) [units, n] = [n, units % n];
  const count = Math.min(16, units, Math.ceil(cells / target));
  return Math.ceil(units / count) * (pixels / units);
}

function worstTile(width, height, w, h) {
  return 3 * largestSpan(w, width, 14) * largestSpan(h, height, 7);
}

export function fitKitty(width, height, cols, rows) {
  const w = Math.max(1, Math.min(cols, Math.round(2 * rows * width / height)));
  const h = Math.max(1, Math.min(rows, Math.round(cols * height / (2 * width))));
  let best = { w, h };
  if (width % w === 0 && height % h === 0) return best;
  const original = worstTile(width, height, w, h);
  if (original <= 512 * 1024) return best;

  // Search at most eight boxes. Limit shrinkage on either axis to 4%,
  // and any additional aspect error to half a percentage point.
  const error = (x, y) => Math.abs(x * height / (2 * y * width) - 1);
  const limit = Math.min(.015, error(w, h) + .005);
  let bytes = original;
  for (let y = h; y >= Math.max(h - 1, h * .96); y--) {
    for (let x = w; x >= Math.max(w - 3, w * .96); x--) {
      if (error(x, y) > limit) continue;
      const candidate = worstTile(width, height, x, y);
      if (candidate * 2 > original || candidate >= bytes) continue;
      best = { w: x, h: y };
      bytes = candidate;
    }
  }
  return best;
}

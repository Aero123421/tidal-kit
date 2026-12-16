// node bench/image-input.mjs [cells|kitty] [--full]  (Node 20.15+ for crc32)
// Fixed-deadline keyboard input. "Visible" means rendered to a counting
// sink, excluding terminal I/O. No PNG promise is awaited in a key handler.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { setImmediate as yieldTurn, setTimeout as sleep } from "node:timers/promises";
import { constants, crc32, deflateSync } from "node:zlib";
import { ImageDeck } from "../bindings/js/attachments.js";
import { PixelSurface } from "../bindings/js/pixels.js";
import { TestScreen } from "../bindings/js/testing.js";

const mode = process.argv[2] ?? "cells";
const full = process.argv[3] === "--full";
if (process.argv.length > (full ? 4 : 3) || !["cells", "kitty"].includes(mode))
  throw new Error("Usage: node bench/image-input.mjs [cells|kitty] [--full]");
const width = 3840, height = 2160, periodMs = 8, bursts = 20, perBurst = 6;
const limits = { mode, maxEntries: 3, maxBytes: (full ? 72 : 5) * 1024 * 1024,
  maxWidth: full ? width : 960, maxHeight: full ? height : 540, maxVisible: 1 };
const now = () => performance.now();
function summary(values) {
  if (!values.length) return { count: 0 };
  values.sort((a, b) => a - b);
  const at = p => Number(values[Math.ceil(values.length * p) - 1].toFixed(3));
  return { count: values.length, p50: at(.5), p95: at(.95), p99: at(.99), max: at(1) };
}

function chunk(name, bytes) {
  const b = Buffer.alloc(bytes.length + 12);
  b.writeUInt32BE(bytes.length);
  b.write(name, 4);
  b.set(bytes, 8);
  b.writeUInt32BE(crc32(b.subarray(4, -4)), b.length - 4);
  return b;
}

// Tile an actual screenshot. Give every selection a different top stripe
// without recompressing a whole 4K image in the event loop. A full flush
// allows the independent body to follow each of the prepared prefixes.
async function fixture() {
  const source = await PixelSurface.create(1, 1);
  source.loadPNGExact(readFileSync(new URL("../examples/review/desktop.png", import.meta.url)));
  const stride = width * 3 + 1, rows = 16, body = Buffer.alloc(stride * (height - rows));
  const rgb = source.rgb(), line = source.width * 3;
  for (let y = 0; y < height - rows; y++) {
    const start = y % source.height * line;
    body.fill(rgb.subarray(start, start + line), y * stride + 1, (y + 1) * stride);
  }
  source.destroy();
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width);
  header.writeUInt32BE(height, 4);
  header.set([8, 2], 8);
  const compressed = deflateSync(body);
  const shared = chunk("IDAT", compressed.subarray(2, -4));
  const tail = compressed.readUInt32BE(compressed.length - 4);
  const stripe = Buffer.alloc(rows * stride);
  const prefixes = [];
  for (let i = 0; i < bursts * perBurst; i++) {
    for (let y = 0; y < rows; y++)
      stripe.fill(Buffer.of(i * 71, i * 23, i * 47), y * stride + 1, (y + 1) * stride);
    const head = deflateSync(stripe);
    const sum = head.readUInt32BE(head.length - 4);
    // Adler-32 concatenation for the complete zlib stream.
    const delta = (sum & 65535) - 1, trailer = Buffer.alloc(4);
    trailer.writeUInt16BE(((sum >>> 16) + (tail >>> 16) + (delta + 65521) * body.length) % 65521);
    trailer.writeUInt16BE((65521 + delta + (tail & 65535)) % 65521, 2);
    const start = chunk("IDAT", deflateSync(stripe, { finishFlush: constants.Z_FULL_FLUSH }));
    prefixes.push({ start, end: chunk("IDAT", trailer) });
  }
  // The caller reuses one buffer as soon as loadPNG returns. Match the
  // right edges of variable-length stripes so the body never moves.
  const space = Math.max(...prefixes.map(p => p.start.length));
  const base = Buffer.concat([Buffer.from("89504e470d0a1a0a", "hex"), chunk("IHDR", header)]);
  const end = chunk("IEND", Buffer.alloc(0));
  const trailerSize = prefixes[0].end.length + end.length;
  const png = Buffer.alloc(base.length + space + shared.length + trailerSize);
  png.set(shared, base.length + space);
  png.set(end, png.length - end.length);
  return i => {
    const { start, end: trailer } = prefixes[i];
    const view = png.subarray(space - start.length);
    view.set(base);
    view.set(start, base.length);
    view.set(trailer, view.length - trailerSize);
    return view;
  };
}

const png = await fixture();
const expected = Array.from({ length: bursts }, (_, i) =>
  createHash("sha256").update(png((i + 1) * perBurst - 1)).digest("hex"));
const deck = await ImageDeck.create(limits);
const lag = [], feedback = [], selection = [], loading = [], visible = [], zoom = [], submit = [];
const next = Buffer.from("\x1b[B"), key = Buffer.from("a"), enlarge = Buffer.from("z");
let selected = 0, drawn = 0, ready = false, large = false, keys = 0, stale = 0, dropped = 0;
let peakPending = 0, peakBytes = 0, peakEntries = 0, ansiBytes = 0, imageBytes = 0;
let due, requested, failure;
const screen = await TestScreen.create({ width: 120, height: 40, overlay: deck,
  onEvent(event) {
    keys++;
    if (event.code === "down") {
      requested = due;
      ready = false;
      const id = String(++selected);
      const bytes = png(selected - 1), at = now();
      const result = deck.loadPNG(id, bytes, { latest: true });
      submit.push(now() - at);
      result.then(ok => {
        if (!ok) {
          dropped++;
          if (id === String(selected)) failure = new Error("Latest selection dropped");
        } else if (id !== String(selected)) stale++;
        else ready = true;
      }, error => { failure = error; });
    } else if (event.text === "z") large = !large;
    else assert.equal(event.text, "a");
  },
  draw(ui) {
    ui.clear();
    ui.text(0, 0, `Selection ${selected}   Key ${keys}   ${large ? "Zoom" : "Preview"}`);
    drawn = ready ? selected : 0;
    if (drawn) assert.ok(deck.draw(ui, String(drawn), { y: 1,
      cols: large ? 120 : 80, rows: large ? 39 : 24 }));
  },
});

try {
  await screen.render();
  const startRSS = process.memoryUsage.rss();
  let peakRSS = startRSS;
  const start = now();
  due = start;
  for (let burst = 1; burst <= bursts; burst++) {
    const final = burst * perBurst;
    // Select every third key, type until the last selection paints, then
    // zoom in and out. Only the final selection is guaranteed a dwell.
    let tail = 0;
    for (let tick = 0; tail < 3; tick++) {
      // Keep overdue events in the sample, including keys delayed by paint.
      due += periodMs;
      if (due <= now()) await yieldTurn();
      while (now() < due) await sleep(Math.ceil(due - now()));
      if (failure) throw failure;
      const move = selected < final && tick % 3 === 0;
      const bytes = move ? next : tail ? enlarge : key;
      const waiting = !ready;
      const at = now();
      screen.feed(bytes);
      const frame = await screen.render();
      const end = now();
      lag.push(at - due);
      feedback.push(end - due);
      if (move) selection.push(end - due);
      else if (waiting) loading.push(end - due);
      if (tail) zoom.push(end - due);
      assert.ok(frame.ansi.length);
      ansiBytes += frame.ansi.length;
      imageBytes += frame.imageBytes;
      if (drawn === final) {
        if (!tail) {
          visible.push(end - requested);
          assert.equal(deck.digest(String(selected)), expected[burst - 1]);
        }
        tail++;
      }
      const { pending, entries, cachedBytes } = deck.stats;
      peakPending = Math.max(peakPending, pending);
      peakEntries = Math.max(peakEntries, entries);
      peakBytes = Math.max(peakBytes, cachedBytes);
      peakRSS = Math.max(peakRSS, process.memoryUsage.rss());
      if (now() - start > 120000) throw new Error("Image load did not finish in 120 seconds");
    }
  }
  assert.equal(selected, bursts * perBurst);
  assert.equal(keys, feedback.length);
  assert.equal(deck.stats.pending, 0);
  assert.equal(dropped, deck.stats.superseded);
  assert.ok(peakPending <= 2 && peakEntries <= limits.maxEntries && peakBytes <= limits.maxBytes);
  assert.equal(visible.length, bursts);
  assert.equal(!!imageBytes, mode === "kitty");
  console.log(JSON.stringify({ node: process.version, limits, width, height, pngBytes: png(0).length,
    periodMs, bursts, perBurst, elapsedMs: Math.round(now() - start),
    ms: { dispatchLag: summary(lag), dueToFeedback: summary(feedback),
      submit: summary(submit), selectionToFeedback: summary(selection), duringLoad: summary(loading),
      lastSelectionToVisible: summary(visible), zoom: summary(zoom) },
    selected, staleCommits: stale, dropped, peakPending, peakEntries, peakBytes, startRSS, peakRSS,
    processPeakRSS: process.resourceUsage().maxRSS * 1024, ansiBytes, imageBytes, stats: deck.stats }, null, 2));
} finally {
  await screen.close();
  await deck.destroy();
}

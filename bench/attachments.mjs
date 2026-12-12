// node bench/attachments.mjs [screenshot.png] > report.json
// Requires Node 20.15+ for zlib.crc32 when generating the default fixture.
// Each case runs in a fresh process. Only byte counts go to the output sink.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, statSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { fileURLToPath } from "node:url";
import * as zlib from "node:zlib";
import { Tidal } from "../bindings/js/index.js";
import { ImageDeck } from "../bindings/js/attachments.js";
import { KittyPresenter, PixelSurface } from "../bindings/js/pixels.js";

const width = 800, height = 480;
const place = { cols: 80, rows: 24 };
const firstId = 0x54494400;
const textSteps = 1000, edits = 100, sequentialLoads = 1024;
const ms = n => Number(n.toFixed(4));
const sample = list => {
  const sorted = list.slice().sort((a, b) => a - b);
  const percentile = p => ms(sorted[Math.ceil(sorted.length * p) - 1]);
  return { count: list.length, totalMs: ms(list.reduce((a, b) => a + b, 0)),
    medianMs: percentile(0.5), p95Ms: percentile(0.95) };
};

// Exercise the same decoder even without an external fixture. Write a small
// deterministic RGB PNG, with one unfiltered scanline per raster row.
async function syntheticPNG() {
  function chunk(name, body) {
    const b = Buffer.alloc(body.length + 12);
    b.writeUInt32BE(body.length);
    b.write(name, 4);
    b.set(body, 8);
    b.writeUInt32BE(zlib.crc32(b.subarray(4, -4)), b.length - 4);
    return b;
  }
  const surface = await PixelSurface.create(width, height);
  try {
    surface.clear(0xf8f7f3).rect(0, 0, width, 54, { color: 0x242522 });
    surface.text(22, 12, "Checks", { color: 0xffffff, size: 24, bold: true });
    for (let i = 0; i < 12; i++) {
      const y = 68 + i * 34;
      surface.text(22, y, `${i + 1}    screenshot-${i + 1}.png`, { size: 16, color: 0x242522 });
      surface.rect(300, y + 4, 40 + (i * 79 % 380), 12, { color: 0x356875 });
      surface.text(726, y, "PASS", { size: 15, color: 0x326948 });
    }
    const rgb = surface.rgb(), stride = width * 3;
    const scan = Buffer.alloc((stride + 1) * height);
    for (let y = 0; y < height; y++)
      scan.set(rgb.subarray(y * stride, (y + 1) * stride), y * (stride + 1) + 1);
    const header = Buffer.alloc(13);
    header.writeUInt32BE(width);
    header.writeUInt32BE(height, 4);
    header.set([8, 2], 8);
    return Buffer.concat([Buffer.from("89504e470d0a1a0a", "hex"), chunk("IHDR", header),
      chunk("IDAT", zlib.deflateSync(scan)), chunk("IEND", Buffer.alloc(0))]);
  } finally {
    surface.destroy();
  }
}

function textUpdate(ui, step) {
  const y = ui.height - 2;
  ui.text(1, y, `Review   ${String(step).padStart(4, "0")} / ${textSteps}   検証中`);
  ui.progress(1, y + 1, ui.width - 2, step / textSteps);
  const bytes = ui.render().length;
  assert.ok(bytes > 0);
  return bytes;
}

async function idle(ui, present) {
  let textBytes = 0, imageBytes = 0;
  const start = performance.now();
  for (let i = 1; i <= textSteps; i++) {
    textBytes += textUpdate(ui, i);
    const out = await present();
    assert.equal(out.sent, 0);
    imageBytes += out.bytes;
  }
  const elapsedMs = ms(performance.now() - start);
  assert.equal(imageBytes, 0);
  return { steps: textSteps, textBytes, imageBytes, elapsedMs };
}

async function transport(png, mode) {
  const surface = await PixelSurface.create(1, 1);
  const ui = await Tidal.create(place.cols, place.rows + 2);
  const panel = mode === "fullFrame" ? null
    : new KittyPresenter({ firstId, compression: mode === "compressed" });
  let wire = 0;
  const write = bytes => { wire += bytes.byteLength; };
  async function present() {
    const before = wire;
    if (!panel) {
      const payload = surface.kitty(firstId, place.cols, place.rows);
      write(payload);
      return { tiles: 1, sent: 1, compressed: 0, bytes: payload.length };
    }
    const stats = await panel.present(surface, place, write);
    assert.equal(stats.bytes, wire - before);
    return stats;
  }
  try {
    const start = performance.now();
    surface.loadPNG(png, { maxWidth: width, maxHeight: height });
    const decodeMs = ms(performance.now() - start);
    if (surface.width !== width || surface.height !== height) {
      const layer = await PixelSurface.create(width, height);
      try {
        const w = surface.width, h = surface.height;
        layer.clear(0xffffff).composite(surface, Math.floor((width - w) / 2),
          Math.floor((height - h) / 2), w, h);
        surface.resize(width, height);
        surface.writeRGB(layer.rgb());
      } finally { layer.destroy(); }
    }
    ui.clear();
    ui.render();
    const begin = performance.now();
    const first = { ...await present(), elapsedMs: ms(performance.now() - begin) };
    assert.equal(first.sent, panel ? 24 : 1);
    // The full-frame API has no state. Count it on image updates only.
    const textOnly = panel ? await idle(ui, present) : null;
    const original = surface.rgb();
    let bytes = 0, compressed = 0;
    const times = [];
    for (let i = 0; i < edits; i++) {
      // Visit all 6 × 4 tiles in order. Toggle one badge wholly inside each.
      const x = 32 + 130 * (i % 6), y = 28 + 120 * (Math.floor(i / 6) % 4);
      const pos = 3 * (y * width + x);
      const base = original[pos] << 16 | original[pos + 1] << 8 | original[pos + 2];
      surface.rect(x, y, 18, 8, { color: Math.floor(i / 24) % 2 ? base : base ^ 0xffffff });
      const at = performance.now();
      const update = await present();
      times.push(performance.now() - at);
      assert.equal(update.sent, 1);
      bytes += update.bytes;
      compressed += update.compressed;
    }
    assert.equal(wire, first.bytes + bytes);
    const partial = { ...sample(times), bytes, compressed,
      meanBytes: bytes / edits, combinedFirstAndEditsBytes: wire };
    const before = wire;
    if (panel) assert.equal((await panel.close(write)).deleted, 24);
    else write(surface.removeKitty(firstId));
    return { decodeMs, first, textOnly, partial, cleanupBytes: wire - before };
  } finally {
    if (panel) await panel.close(write);
    surface.destroy();
    ui.destroy();
  }
}

async function stress(png) {
  const limits = { mode: "kitty", maxWidth: 400, maxHeight: 240, maxBytes: 1152000,
    maxEntries: 6, compression: true, maxVisible: 3 };
  const deck = await ImageDeck.create(limits);
  const ui = await Tidal.create(120, 14);
  let peakEntries = 0, peakCachedBytes = 0, peakPending = 0;
  function check() {
    const { entries, cachedBytes, pending } = deck.stats;
    assert.ok(entries <= limits.maxEntries && cachedBytes <= limits.maxBytes && pending <= 2);
    peakEntries = Math.max(peakEntries, entries);
    peakCachedBytes = Math.max(peakCachedBytes, cachedBytes);
    peakPending = Math.max(peakPending, pending);
  }
  let wire = 0;
  const write = bytes => { wire += bytes.byteLength; };
  const rss = [];
  const times = [];
  try {
    // Keep the text UI updating while the same PNG is decoded under new IDs.
    ui.clear();
    ui.render();
    const intervals = [];
    let previous = performance.now(), textBytes = 0;
    const timer = setInterval(() => {
      const now = performance.now();
      intervals.push(now - previous);
      previous = now;
      textBytes += textUpdate(ui, intervals.length);
    }, 16);
    try {
      for (let i = 0; i < sequentialLoads; i++) {
        const at = performance.now();
        assert.equal(await deck.loadPNG(`seq-${i}`, png), true);
        times.push(performance.now() - at);
        check();
        if ((i + 1) % 128 === 0) rss.push({ loads: i + 1, rssBytes: process.memoryUsage.rss() });
      }
    } finally {
      clearInterval(timer);
    }
    assert.ok(textBytes > 0);
    const heartbeat = { periodMs: 16, textBytes, intervals: sample(intervals), maxIntervalMs: ms(Math.max(...intervals)) };
    const thumbnail = deck.info(`seq-${sequentialLoads - 1}`);
    const retained = Math.min(limits.maxEntries, Math.floor(limits.maxBytes / thumbnail.bytes));
    assert.equal(deck.stats.entries, retained);
    assert.equal(deck.stats.cachedBytes, retained * thumbnail.bytes);
    assert.equal(deck.stats.evictions, times.length - retained);
    const sequential = { ...sample(times), coldWorkerMs: ms(times[0]), rss, heartbeat, ...deck.stats };
    const burstStart = performance.now();
    const jobs = Array.from({ length: 128 }, (_, i) => {
      const job = deck.loadPNG(`burst-${i}`, png);
      check();
      return job;
    });
    const results = await Promise.all(jobs);
    const accepted = results.filter(Boolean).length;
    check();
    assert.ok(accepted > 0 && accepted <= 2 && results.at(-1));
    assert.ok(deck.info("burst-127"));
    assert.equal(deck.stats.superseded, jobs.length - accepted);
    assert.equal(deck.stats.pending, 0);
    const burst = { submitted: jobs.length, accepted, superseded: deck.stats.superseded,
      elapsedMs: ms(performance.now() - burstStart), newestPresent: true };
    ui.clear();
    ui.render();
    const visible = deck.ids.slice(-3);
    async function show() {
      deck.begin();
      for (const [i, id] of visible.entries())
        assert.ok(deck.draw(ui, id, { x: i * 40, cols: 40, rows: 12 }));
      return deck.present(write);
    }
    const first = await show();
    assert.equal(first.bytes, wire);
    const textOnly = await idle(ui, show);
    assert.equal(first.bytes, wire);
    await deck.close(write);
    const cleanupBytes = wire - first.bytes;
    assert.ok(cleanupBytes > 0);
    return { limits, thumbnail, sequential, burst, peakEntries, peakCachedBytes, peakPending,
      visible: visible.length, first, textOnly, cleanupBytes };
  } finally {
    await deck.close(write);
    await deck.destroy();
    ui.destroy();
    assert.equal(deck.stats.cachedBytes, 0);
  }
}

const cases = ["fullFrame", "rawTiles", "compressed", "imageDeck"];
if (process.argv[2] === "--case") {
  const mode = process.argv[3];
  assert.ok(cases.includes(mode));
  const png = readFileSync(0);
  const startRssBytes = process.memoryUsage.rss();
  const result = mode === "imageDeck" ? await stress(png) : await transport(png, mode);
  result.memory = { startRssBytes, endRssBytes: process.memoryUsage.rss(),
    peakRssKiB: process.resourceUsage().maxRSS };
  console.log(JSON.stringify(result));
} else {
  if (process.argv.length > 3) throw Error("Usage: node bench/attachments.mjs [screenshot.png]");
  const file = process.argv[2];
  if (file && statSync(file).size > 16 * 1024 * 1024) throw RangeError("PNG exceeds 16 MiB");
  const png = file ? readFileSync(file) : await syntheticPNG();
  const report = {
    version: JSON.parse(readFileSync(new URL("../bindings/js/package.json", import.meta.url))).version,
    environment: { node: process.version, platform: process.platform, arch: process.arch,
      zlib: process.versions.zlib },
    input: { kind: file ? "local PNG" : "generated PNG", bytes: png.length,
      width: png.readUInt32BE(16), height: png.readUInt32BE(20),
      sha256: createHash("sha256").update(png).digest("hex") },
    setup: { width, height, ...place, textSteps, edits, badgePixels: [18, 8] },
    notes: [
      "One fresh process per case. RSS includes Node, Wasm, workers, output buffers and allocator overhead.",
      "Counting sink only. No terminal parsing, screen rendering or network I/O. Timings are one run.",
      "First and partial timings include image encoding and dispatch. Text-only includes the ANSI grid update.",
      "fullFrame encodes only first and changed images with PixelSurface.kitty. No idle baseline is assumed.",
      "rawTiles and compressed use KittyPresenter. The latter attempts async zlib level 1 per eligible tile.",
      "ImageDeck reuses one PNG under unique IDs, then holds three thumbnails while the text changes.",
      "Heartbeat measures intervals between scheduled ANSI updates during worker decoding, excluding the terminal.",
    ],
  };
  for (const mode of cases) {
    const child = spawnSync(process.execPath, [fileURLToPath(import.meta.url), "--case", mode],
      { input: png, timeout: 120000 });
    if (child.error) throw child.error;
    if (child.status !== 0) throw Error(`${mode} failed: ${child.stderr.toString()}`);
    report[mode] = JSON.parse(child.stdout);
  }
  const { rawTiles, compressed } = report;
  assert.equal(rawTiles.textOnly.textBytes, compressed.textOnly.textBytes);
  assert.ok(compressed.first.bytes <= rawTiles.first.bytes);
  assert.ok(compressed.partial.bytes <= rawTiles.partial.bytes);
  console.log(JSON.stringify(report, null, 2));
}

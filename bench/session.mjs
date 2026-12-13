// node bench/session.mjs --seconds 120 > reports/session-2.0.0.json
// node bench/session.mjs --seconds 15 --timings > frames.ms
// Keep long runs bounded. No saved frames, image buffers, timing arrays or
// log files grow with duration. Avoid catching up in bursts after a slow frame.
import assert from "node:assert/strict";
import { once } from "node:events";
import { readFileSync } from "node:fs";
import { createHistogram, performance } from "node:perf_hooks";
import { setTimeout as sleep } from "node:timers/promises";
import { Tidal } from "../bindings/js/index.js";
import { ImageDeck } from "../bindings/js/attachments.js";
import { SessionView, Transcript } from "../bindings/js/session.js";

const args = process.argv.slice(2);
const timings = args.at(-1) === "--timings";
if (timings) args.pop();
if (args.length && (args.length !== 2 || args[0] !== "--seconds" || !/^[1-9]\d{0,7}$/.test(args[1])))
  throw new Error("Usage: node bench/session.mjs [--seconds N] [--timings] (1..31536000)");
const seconds = Number(args[1] ?? 120);
if (seconds > 31536000) throw new RangeError("--seconds must be 1..31536000");

const fps = 30, period = 1000 / fps, cycle = 32;
const grids = [[132, 40], [168, 50], [92, 32], [112, 36]];
const transcriptLimits = { maxEntries: 512, maxBytes: 48 * 1024, maxEntryBytes: 8192 };
const imageLimits = { mode: "kitty", maxEntries: 3, maxBytes: 1024 * 1024,
  maxWidth: 400, maxHeight: 260, maxVisible: 1 };
const files = ["desktop.png", "mobile.png"];
const round = n => Number(n.toFixed(3));
const fixtures = files.map(f => readFileSync(new URL("../examples/review/" + f, import.meta.url)));
const startMemory = process.memoryUsage();
const log = new Transcript(transcriptLimits);
const deck = await ImageDeck.create(imageLimits);
const ui = await Tidal.create(...grids[0]);
const view = new SessionView(log, { deck, title: "画面レビュー",
  imageLabel: n => files[(n - 1) % files.length] });

const hist = { all: createHistogram(), text: createHistogram(), png: createHistogram() };
function summary(h) {
  const ms = n => round(n / 1e6);
  return h.count ? { count: h.count, mean: ms(h.mean), p50: ms(h.percentile(50)),
    p95: ms(h.percentile(95)), p99: ms(h.percentile(99)), max: ms(h.max) } : { count: 0 };
}
const traffic = { textBytes: 0, imageBytes: 0, uploadedTiles: 0, compressedTiles: 0,
  deletedTiles: 0, framesWithUploads: 0, stableFrames: 0, stableImageBytes: 0 };
let wire = 0;
function write(chunk) { wire += chunk.byteLength; }
let frames = 0, missed = 0, searches = 0, folds = 0, resizes = 0, zooms = 0;
let peakEntries = 0, peakBytes = 0, peakCachedBytes = 0;
const samples = [];
const key = text => view.handle({ type: "key", code: "char", text });

function event(i, image) {
  const turn = Math.floor(i / 8), id = "reply-" + turn, tool = "tool-" + turn;
  switch (i % 8) {
    case 0:
      view.handle({ type: "key", code: "escape" });
      view.follow();
      log.push({ agent: "ユーザー", text: "狭い画面でも操作部を押しやすくしてください。" +
        "画像と説明文の順序を確認し、変更箇所を教えてください。", image });
      break;
    case 1:
      log.push({ agent: "設計", id, state: "running", text: "## 確認項目\n- 画像の縦横比" });
      break;
    case 2:
      log.push({ id, state: "done", delta: "\n- **購入ボタン**の余白\n- `gap` と行間の調整" });
      break;
    case 3:
      log.push({ agent: "Browser", kind: "tool", id: tool, state: "running",
        title: "画面幅の計測", text: "viewport " + (image % 2 ? "1280 × 820" : "390 × 790") });
      break;
    case 4:
      log.push({ id: tool, state: "done", delta: "\n計測完了。スクリーンショットを保存しました。", image });
      view.toggle();
      folds++;
      break;
    case 5:
      log.push({ agent: "修正", kind: "diff", title: "layout.css",
        text: "--- a/layout.css\n+++ b/layout.css\n@@ -11,3 +11,3 @@\n .actions {\n-  gap: 4px;\n+  gap: 12px;\n }" });
      break;
    case 6:
      log.push({ agent: "レビュー", text: "確認 " + (turn + 1) +
        " 回目。**操作部の余白**を広げました。\n> 次の画像で配置を比較します。" });
      break;
    case 7:
      assert.ok(view.find("狭い画面", -1));
      assert.equal(view.selected.image, image);
      searches++;
      break;
  }
}

function checkBounds() {
  const s = deck.stats;
  assert.ok(log.length <= transcriptLimits.maxEntries && log.bytes <= transcriptLimits.maxBytes);
  assert.ok(s.entries <= imageLimits.maxEntries && s.cachedBytes <= imageLimits.maxBytes);
  assert.equal(s.pending, 0);
  peakEntries = Math.max(peakEntries, log.length);
  peakBytes = Math.max(peakBytes, log.bytes);
  peakCachedBytes = Math.max(peakCachedBytes, s.cachedBytes);
}
function sample() {
  let bytes = 0;
  for (let i = 0; i < log.length; i++) {
    const entry = log.at(i);
    bytes += entry.bytes;
    assert.equal(log.indexOf(entry.seq), i);
    if (entry.id) assert.equal(log.get(entry.id), entry);
  }
  assert.equal(bytes, log.bytes);
  assert.equal(deck.ids.reduce((sum, id) => sum + deck.info(id).bytes, 0), deck.stats.cachedBytes);
  const { rss, heapUsed, external, arrayBuffers } = process.memoryUsage();
  samples.push({ seconds: round((performance.now() - start) / 1000), frames,
    rss, heapUsed, external, arrayBuffers, retainedEntries: log.length, transcriptBytes: bytes,
    cachedImageBytes: deck.stats.cachedBytes, evictedEntries: log.evicted });
}

const cpu = process.cpuUsage(), start = performance.now(), end = start + 1000 * seconds;
let next = start, nextSample = 1;
try {
  while (true) {
    const wait = Math.min(next, end) - performance.now();
    if (wait > 0) await sleep(Math.ceil(wait));
    const before = performance.now();
    if (before >= end) break;

    const phase = frames % cycle, batch = Math.floor(frames / cycle);
    // Wrap the public numeric image ID well after its entry has expired.
    const image = 1 + batch % 65536;
    if (phase === 0) {
      assert.ok(await deck.loadPNG(String(image), fixtures[batch % fixtures.length]));
      view.image = image;
      if (batch && batch % 4 === 0) {
        ui.resize(...grids[++resizes % grids.length]);
        ui.invalidate();
        deck.invalidate();
      }
    }
    event(frames, image);
    const zoom = phase === 26 || phase === 30;
    if (zoom) { assert.ok(key("z")); zooms++; }

    deck.begin();
    view.draw(ui);
    deck.prepare(ui);
    traffic.textBytes += ui.render().length;
    const packet = await deck.present(write);
    traffic.imageBytes += packet.bytes;
    traffic.uploadedTiles += packet.sent;
    traffic.compressedTiles += packet.compressed;
    traffic.deletedTiles += packet.deleted;
    if (packet.sent) traffic.framesWithUploads++;
    if (phase !== 0 && !zoom) {
      traffic.stableFrames++;
      traffic.stableImageBytes += packet.bytes;
      assert.equal(packet.bytes, 0, "unchanged image placement unexpectedly sent data");
    }
    const elapsed = Math.max(1, Math.round((performance.now() - before) * 1e6));
    if (timings && !process.stdout.write((elapsed / 1e6).toFixed(6) + "\n"))
      await once(process.stdout, "drain");
    hist.all.record(elapsed);
    if (!phase) hist.png.record(elapsed);
    else if (!zoom) hist.text.record(elapsed);
    frames++;
    checkBounds();
    const now = performance.now();
    if (nextSample < 12 && now >= start + nextSample * (end - start) / 12) {
      sample();
      nextSample++;
    }
    next += period;
    while (next < now && next < end) { next += period; missed++; }
  }
  const elapsed = (performance.now() - start) / 1000;
  const used = process.cpuUsage(cpu);
  sample();
  assert.ok(frames > 0 && traffic.textBytes > 0 && traffic.uploadedTiles > 0);
  assert.equal(wire, traffic.imageBytes);
  assert.equal(deck.stats.decoded, Math.ceil(frames / cycle));
  assert.equal(deck.stats.sent, traffic.uploadedTiles);
  assert.equal(deck.stats.bytes, wire);
  assert.equal(deck.stats.evictions, deck.stats.decoded - deck.stats.entries);
  assert.equal(log.at(-1).seq, log.length + log.evicted);
  if (frames >= 1024) assert.ok(log.evicted > 0);
  const imageDeck = deck.stats;
  await deck.close(write);
  traffic.cleanupBytes = wire - traffic.imageBytes;
  await deck.destroy();
  assert.equal(deck.stats.cachedBytes, 0);
  const report = {
    version: JSON.parse(readFileSync(new URL("../bindings/js/package.json", import.meta.url))).version,
    environment: { node: process.version, platform: process.platform, arch: process.arch, zlib: process.versions.zlib },
    setup: { requestedSeconds: seconds, targetFps: fps, grids, imageCycleFrames: cycle,
      pngFiles: files, transcriptLimits, imageLimits },
    notes: [
      "Paced SessionView + Transcript + Tidal + ImageDeck with a counting sink. No terminal or network I/O.",
      "Synthetic Japanese conversation, streamed replies, folded tools, unified diffs, search, zoom and resize.",
      "New PNG every 32 frames including when a narrow viewport hides the preview. The worker decodes one at a time.",
      "Work times include drawing and encoding, excluding pacing sleep. Text frames exclude PNG loads and zoom.",
      "Stable frames include hidden previews. Image bytes exclude cleanup. CPU includes worker usage.",
      "Memory samples in bytes include normal GC fluctuations. RSS includes Node, worker, Wasm and native allocators.",
      "Configured transcript and image-cache limits are checked each frame. RSS is measured, not a process limit.",
    ],
    run: { seconds: round(elapsed), frames, fps: round(frames / elapsed), missedFrameSlots: missed,
      cpuSeconds: round((used.user + used.system) / 1e6),
      recordsPerSecond: round(log.version / elapsed), searches, folds, resizes, zooms },
    workMs: { all: summary(hist.all), text: summary(hist.text), png: summary(hist.png) },
    transcript: { writes: log.version, retained: log.length, evicted: log.evicted, bytes: log.bytes, peakEntries, peakBytes },
    imageDeck: { ...imageDeck, peakCachedBytes, cachedBytesAfterDestroy: deck.stats.cachedBytes },
    traffic,
    memory: { start: startMemory, peakRssKiB: process.resourceUsage().maxRSS, samples },
  };
  if (!timings) console.log(JSON.stringify(report, null, 2));
} finally {
  await deck.destroy();
  ui.destroy();
}

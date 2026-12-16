// node bench/captures.mjs
// Distinct history records can point to identical, already verified screenshots.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { ImageDeck } from "../bindings/js/attachments.js";
import { CaptureStore } from "../bindings/js/captures.js";
import { Tidal } from "../bindings/js/index.js";

const hash = bytes => createHash("sha256").update(bytes).digest("hex");
const files = ["desktop", "mobile"].map(name => {
  const bytes = readFileSync(new URL(`../examples/review/${name}.png`, import.meta.url));
  return { name, bytes, sha256: hash(bytes) };
});
const options = { mode: "cells", maxEntries: 3, maxBytes: 1024 * 1024, maxWidth: 400, maxHeight: 260 };
const rounds = 60;
const expected = new Map();

async function client(pinned) {
  const deck = await ImageDeck.create(options);
  const store = new CaptureStore(deck, { maxEntries: 4 });
  const ui = await Tidal.create(44, 14);
  const times = [];
  const keys = [];
  return {
    async load(i) {
      const slot = i % files.length;
      const { bytes, name, sha256 } = files[slot];
      const { imageKey } = store.reserve(slot + 1, pinned ? { sha256 } : {});
      const start = performance.now();
      const loaded = await store.loadPNG(imageKey, bytes);
      const elapsed = performance.now() - start;
      assert.equal(loaded, true);
      if (i >= files.length) times.push(elapsed);
      assert.equal(store.info(imageKey).sha256, sha256);
      assert.equal(store.info(imageKey).state, "ready");
      keys.push(imageKey);
      if (keys.length > options.maxEntries) {
        assert.equal(store.info(keys.shift()).state, "expired");
      }
      assert.deepEqual(deck.ids, keys);
      assert.equal(deck.stats.cachedBytes, keys.reduce((sum, key) => sum + deck.info(key).bytes, 0));
      assert.ok(deck.stats.cachedBytes <= options.maxBytes);
      ui.invalidate();
      deck.begin();
      assert.equal(deck.draw(ui, imageKey), true);
      const ansi = ui.render();
      assert.ok(ansi.length > 0);
      const frame = hash(ansi);
      if (!expected.has(name)) expected.set(name, frame);
      assert.equal(frame, expected.get(name));
    },
    report() {
      const { decoded, reused, evictions, entries, cachedBytes } = deck.stats;
      assert.equal(decoded, files.length + (pinned ? 0 : rounds));
      assert.equal(reused, pinned ? rounds : 0);
      assert.equal(evictions, rounds + files.length - entries);
      times.sort((a, b) => a - b);
      const quantile = p => +times[Math.ceil(p * times.length) - 1].toFixed(4);
      return { decoded, reused, evictions, entries, cachedBytes, medianMs: quantile(.5), p95Ms: quantile(.95) };
    },
    async close() {
      await deck.destroy();
      ui.destroy();
      assert.equal(deck.stats.cachedBytes, 0);
    }
  };
}

const unpinned = await client(false);
const pinned = await client(true);
try {
  for (let i = 0; i < rounds + files.length; i++) {
    // Switch order across pairs so both clients see both inputs first.
    for (const app of i & 2 ? [pinned, unpinned] : [unpinned, pinned]) await app.load(i);
  }
  assert.equal(new Set(expected.values()).size, files.length);
  const { version } = JSON.parse(readFileSync(new URL("../bindings/js/package.json", import.meta.url), "utf8"));
  const sources = ["bench/captures.mjs", ...[
    "attachments.js", "captures.js", "image-worker.js", "image-cells.js", "pixels.js", "abi.js", "index.js", "tidal.wasm", "pixel.wasm",
  ].map(name => `bindings/js/${name}`)];
  const sha256 = Object.fromEntries(sources.map(path => [
    path, hash(readFileSync(new URL(`../${path}`, import.meta.url))),
  ]));
  console.log(JSON.stringify({
    version, sha256, node: process.version, platform: process.platform, arch: process.arch, options,
    notes: "Time covers CaptureStore.loadPNG only. Both modes use fresh keys and the same two files. Counts include the two warmups. Rendering and disk I/O are outside the timing.",
    fixtures: files.map(({ name, sha256, bytes }) => ({ name, sha256, length: bytes.length, ansi: expected.get(name) })),
    rounds, unpinned: unpinned.report(), pinned: pinned.report(),
  }, null, 2));
} finally {
  await Promise.all([unpinned.close(), pinned.close()]);
}

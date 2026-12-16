import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { getEventListeners } from "node:events";
import { test } from "node:test";
import { markAsUntransferable } from "node:worker_threads";
import { ImageDeck } from "tidal-kit/attachments";
import { rasterize } from "./image-cells.js";

const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGPgFlP8z8nJyQAABw0BXVapxQQAAAAASUVORK5CYII=", "base64");
const sha256 = createHash("sha256").update(png).digest("hex");
async function deck(t, options) {
  const result = await ImageDeck.create({ mode: "cells", ...options });
  t.after(() => result.destroy());
  return result;
}

test("latest-only navigation discards even running work but preserves ordinary loads", async t => {
  const d = await deck(t);
  const live = { latest: true };
  const frames = Array.from({length: 50}, (_, i) => d.loadPNG(String(i), png, live));
  assert.equal(d.stats.pending, 2);
  assert.deepEqual(await Promise.all(frames), [...Array(49).fill(false), true]);
  assert.deepEqual(d.ids, ["49"]);
  assert.equal(d.stats.superseded, 49);
  assert.equal(d.stats.decoded, 1);
  const fixed = d.loadPNG("capture", png);
  const a = d.loadPNG("a", png, live), b = d.loadPNG("b", png, live);
  assert.deepEqual(await Promise.all([fixed, a, b]), [true, false, true]);
  assert.deepEqual(d.ids, ["49", "capture", "b"]);
});

test("aborting active and queued loads preserves old pixels and releases subscriptions", async t => {
  const d = await deck(t);
  d.putRGB("asset", 1, 1, new Uint8Array(3));
  const stop = new AbortController(), {signal} = stop;
  const a = d.loadPNG("asset", png, {signal}), b = d.loadPNG("next", png, {signal});
  stop.abort();
  assert.deepEqual(await Promise.all([a, b]), [false, false]);
  const bytes = Uint8Array.from(png);
  assert.equal(await d.loadPNG("never", bytes, {signal, transfer: true}), false);
  assert.equal(bytes.length, png.length);
  assert.equal(getEventListeners(signal, "abort").length, 0);
  const next = new AbortController();
  assert.ok(await d.loadPNG("next", png, {signal: next.signal}));
  await assert.rejects(d.loadPNG("bad", Uint8Array.of(1), {signal: next.signal}), /PNG/);
  assert.equal(getEventListeners(next.signal, "abort").length, 0);
  next.abort();
  assert.equal(d.info("asset").bytes, 3);
  assert.equal(d.digest("next"), sha256);
  assert.equal(d.stats.superseded, 2);
  assert.equal(d.stats.pending, 0);
});

test("transfer detaches both queue slots and survives eviction during digest verification", async t => {
  const d = await deck(t, {maxEntries: 1});
  await d.loadPNG("source", png);
  const a = Uint8Array.from(png), b = Uint8Array.from(png);
  const active = d.loadPNG("active", a, {transfer: true, sha256});
  const queued = d.loadPNG("queued", b, {transfer: true, sha256});
  assert.equal(a.byteLength + b.byteLength, 0);
  d.remove("source");
  assert.deepEqual(await Promise.all([active, queued]), [true, true]);
  assert.equal(d.digest("queued"), sha256);
  assert.equal(d.stats.reused, 1);
  assert.equal(d.stats.decoded, 2);
  const wrong = Uint8Array.from(png);
  wrong[10] ^= 1;
  await assert.rejects(d.loadPNG("queued", wrong, {transfer: true, sha256}), {code: "PNG_DIGEST_MISMATCH"});
  assert.equal(wrong.length, 0);
  assert.equal(d.digest("queued"), sha256);
});

test("invalid transfer or flags never disturb a valid pending load", async t => {
  const d = await deck(t);
  const blocked = Uint8Array.from(png);
  markAsUntransferable(blocked.buffer);
  const waiting = d.loadPNG("keep", png, {latest: true});
  const jobs = [new Uint8Array(new SharedArrayBuffer(8)), png.subarray(1), blocked]
    .map(bytes => assert.rejects(d.loadPNG("invalid", bytes, {transfer: true, latest: true})));
  for (const options of [{signal: {}}, {transfer: 1}, {latest: 1}, {sha256: "no"}])
    jobs.push(assert.rejects(d.loadPNG("invalid", png, options), TypeError));
  await Promise.all(jobs);
  assert.equal(blocked.length, png.length);
  assert.ok(await waiting);
  assert.deepEqual(d.ids, ["keep"]);
});

test("destroy and supersession release both jobs and remove abort listeners", async t => {
  const d = await deck(t);
  const {signal} = new AbortController();
  const jobs = Array.from({length: 20}, (_, i) => d.loadPNG(String(i), Uint8Array.from(png),
    {signal, transfer: i % 2 === 0}));
  await d.destroy();
  assert.ok((await Promise.all(jobs)).every(result => result === false));
  assert.equal(d.stats.pending, 0);
  assert.equal(getEventListeners(signal, "abort").length, 0);
});

async function pattern(t, offset = 0) {
  const { PixelSurface } = await import("tidal-kit/pixels");
  const surface = await PixelSurface.create(512, 320);
  t.after(() => surface.destroy());
  const rgb = new Uint8Array(512 * 320 * 3);
  for (let i = 0; i < rgb.length; i++) rgb[i] = ((i * 5 ^ i >> 7) + offset) & 255;
  surface.writeRGB(rgb);
  return surface.encodePNG();
}

function drawCells(d, ids, width, redraw) {
  const fills = [];
  const ui = { width, height: 27, fill(x, y, w, h, ch, {fg, bg}) {
    fills.push(x, y, w, h, ch, fg, bg);
  }};
  d.begin({redraw});
  for (const id of ids) assert.ok(d.draw(ui, id));
  d.prepare(ui);
  return fills;
}

test("interactive drafts refine to exactly the manual cells across rapid resizes and two panes",
  {timeout: 5000}, async t => {
    const d = await deck(t, {maxVisible: 2});
    const bytes = await pattern(t);
    await d.loadPNG("a", bytes);
    await d.loadPNG("b", bytes, {sha256: d.digest("a")});
    const ids = ["a", "b"];
    const exact = drawCells(d, ids, 51);
    let wakes = 0, first;
    await new Promise(resolve => {
      const redraw = () => { if (++wakes === 2) resolve(); };
      for (let width = 52; width < 80; width++) drawCells(d, ids, width, redraw);
      first = drawCells(d, ids, 51, redraw);
    });
    assert.notDeepEqual(first, exact);
    assert.deepEqual(drawCells(d, ids, 51, assert.fail), exact);
    assert.equal(wakes, 2);
  });

test("zooming back to a cached cell layout needs neither a draft nor another wake", async t => {
  const d = await deck(t, {maxVisible: 1});
  assert.ok(await d.loadPNG("page", await pattern(t)));
  const small = drawCells(d, ["page"], 51);
  const large = drawCells(d, ["page"], 90);
  assert.deepEqual(drawCells(d, ["page"], 51, assert.fail), small);
  assert.deepEqual(drawCells(d, ["page"], 90, assert.fail), large);
});

test("live cell replacements arrive fully filtered, but a resize discards the old layout", {timeout: 5000}, async t => {
  const d = await deck(t);
  const first = await pattern(t), second = await pattern(t, 91);
  await d.loadPNG("live", first);
  const original = drawCells(d, ["live"], 57);
  drawCells(d, ["live"], 57, assert.fail);
  await d.loadPNG("live", second);
  const next = drawCells(d, ["live"], 57, assert.fail);
  assert.notDeepEqual(next, original);
  assert.deepEqual(next, drawCells(d, ["live"], 57));

  drawCells(d, ["live"], 57, assert.fail);
  const pending = d.loadPNG("live", first);
  drawCells(d, ["live"], 71);
  assert.ok(await pending);
  let draft;
  await new Promise(resolve => { draft = drawCells(d, ["live"], 71, resolve); });
  const exact = drawCells(d, ["live"], 71, assert.fail);
  assert.notDeepEqual(draft, exact);
  const reference = await deck(t, {progressive: false});
  await reference.loadPNG("live", first);
  assert.deepEqual(exact, drawCells(reference, ["live"], 71));
});

test("an evicted cell buffer cannot be reused while another history key owns it", async t => {
  const d = await deck(t, {maxEntries: 2});
  const source = await pattern(t);
  assert.ok(await d.loadPNG("live", source));
  const expected = Array.from({length: 5}, (_, i) => drawCells(d, ["live"], 67 + i));
  assert.ok(await d.loadPNG("pinned", source, {sha256: d.digest("live")}));
  d.putRGB("temporary", 1, 1, new Uint8Array(3)); // evicts live, keeps pinned
  d.remove("temporary");

  const {PixelSurface} = await import("tidal-kit/pixels");
  const solid = await PixelSurface.create(512, 320);
  t.after(() => solid.destroy());
  for (let i = 0; i < 5; i++) {
    solid.clear(0x002244 + i * 0x220000);
    assert.ok(await d.loadPNG("next", solid.encodePNG(), {transfer: true}));
    assert.ok(await d.loadPNG("pinned", source, {sha256: d.digest("pinned")}));
    // Changing the geometry rules out a hit on an old set of cell colors.
    assert.deepEqual(drawCells(d, ["pinned"], 67 + i), expected[i]);
    const fills = drawCells(d, ["next"], 67);
    assert.ok(fills.includes(0x002244 + i * 0x220000));
  }
  assert.equal(d.stats.decoded, 6);
});

test("a single-cell refinement can stop inside a quadrant without publishing partial colors", () => {
  const stop = new Int32Array(new SharedArrayBuffer(4));
  const rgb = Array(64 * 64 * 3).fill(77);
  // Trigger navigation during the first scanline, with no timing assumptions.
  Object.defineProperty(rgb, 3, {get() { Atomics.store(stop, 0, 1); return 77; }});
  Object.defineProperty(rgb, 32 * 64 * 3, {get() { assert.fail("read past cancellation"); }});
  assert.equal(rasterize({width: 64, height: 64, rgb}, 1, 1, 0, false, stop), undefined);
  assert.equal(Atomics.load(stop, 0), 1);
});

test("a new PNG preempts cell refinement without repainting retired geometry", async t => {
  const d = await deck(t);
  const bytes = await pattern(t);
  await d.loadPNG("image", bytes);
  drawCells(d, ["image"], 89, assert.fail);
  const changed = d.loadPNG("image", png, {latest: true});
  d.remove("image");
  assert.equal(await changed, false);
  assert.ok(await d.loadPNG("image", png, {latest: true}));
  assert.equal(d.digest("image"), sha256);
  assert.deepEqual(drawCells(d, ["image"], 89, assert.fail), drawCells(d, ["image"], 89));
});

test("a manual snapshot during refinement always renders full quality and suppresses the retired wake", async t => {
  const d = await deck(t);
  const bytes = await pattern(t);
  await d.loadPNG("a", bytes);
  const draft = drawCells(d, ["a"], 90, assert.fail);
  const exact = drawCells(d, ["a"], 90);
  assert.notDeepEqual(draft, exact);
  assert.ok(await d.loadPNG("next", png));
  assert.deepEqual(drawCells(d, ["a"], 90, assert.fail), exact);
});

test("visible cells and both ordinary PNG slots make progress during sustained prefetch", async t => {
  const d = await deck(t);
  const bytes = await pattern(t);
  await d.loadPNG("visible", bytes);
  const events = [];
  drawCells(d, ["visible"], 93, () => events.push("ready"));
  const input = Uint8Array.from(png);
  const jobs = ["first", "middle", "last"].map(id => d.loadPNG(id, input));
  assert.equal(d.stats.pending, 2);
  input.fill(0);
  assert.deepEqual(await Promise.all(jobs), [true, false, true]);
  assert.deepEqual(events, ["ready"]);
  assert.deepEqual(d.ids, ["visible", "first", "last"]);
  assert.equal(d.digest("first"), sha256);
  assert.equal(d.digest("last"), sha256);
});

test("progressive false opts into exact first paint even with runApp-style scheduling", async t => {
  const d = await deck(t, { progressive: false });
  const input = await pattern(t);
  await d.loadPNG("page", input);
  const first = drawCells(d, ["page"], 72, assert.fail);
  const reference = await deck(t);
  await reference.loadPNG("page", input);
  assert.deepEqual(first, drawCells(reference, ["page"], 72));
  await assert.rejects(ImageDeck.create({progressive: 1}), /progressive/);
});

test("monochrome samples cached RGB without a second Wasm upload and matches native cells", async t => {
  const { Tidal } = await import("tidal-kit");
  const { PixelSurface } = await import("tidal-kit/pixels");
  const d = await deck(t, {mode: "mono", background: 0x38538f});
  const source = await PixelSurface.create(1, 1);
  const ui = await Tidal.create(110, 40);
  t.after(() => { source.destroy(); ui.destroy(); });
  const input = await pattern(t);
  source.loadPNG(input);
  await d.loadPNG("page", input);
  for (const [cols, rows] of [[98, 37], [1, 22], [108, 1], [1, 1], [48, 19]]) {
    ui.clear();
    const pane = ui.region({x: 1, y: 1, width: cols, height: rows});
    source.drawTo(pane, {monochrome: true, background: 0x38538f});
    ui.render();
    d.draw(pane, "page");
    assert.equal(ui.render().length, 0);
  }
});

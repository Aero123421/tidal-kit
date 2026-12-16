import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { ImageDeck } from "tidal-kit/attachments";
import { CaptureStore } from "tidal-kit/captures";
import { SessionView, Transcript } from "tidal-kit/session";

const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGPgFlP8z8nJyQAABw0BXVapxQQAAAAASUVORK5CYII=", "base64");
const sha256 = createHash("sha256").update(png).digest("hex");

async function setup(t, maxEntries = 2) {
  const deck = await ImageDeck.create({mode:"cells", maxEntries});
  t.after(() => deck.destroy());
  return {deck, captures:new CaptureStore(deck)};
}

test("distinct captures bind a slot, entry and original PNG digest", async t => {
  const {deck, captures} = await setup(t);
  const log = new Transcript();
  const view = new SessionView(log, {deck, imageStatus: (_, key) => captures.status(key)});
  const a = captures.reserve(1);
  const b = captures.reserve(1, {sha256:sha256.toUpperCase()});
  assert.notEqual(a.imageKey, b.imageKey);
  assert.ok(Object.isFrozen(a));
  log.push({...a, id:"a", state:"running"});
  assert.equal(view.imageKey, a.imageKey);
  assert.equal(captures.status(a.imageKey), "Capture pending");
  const copy = Buffer.from(png);
  const work = captures.loadPNG(a.imageKey, copy);
  copy.fill(0);
  assert.equal(await captures.loadPNG(a.imageKey, copy), false);
  assert.equal(await work, true);
  assert.equal(captures.status(a.imageKey), undefined);
  const info = captures.info(a.imageKey);
  assert.ok(Object.isFrozen(info));
  assert.equal(info.sha256, sha256);
  assert.equal(captures.info(b.imageKey).sha256, sha256);
  assert.equal(log.push({id:"a", delta:"ok", state:"done"}).imageKey, a.imageKey);
  view.select(0);
  log.push({...b, id:"b"});
  assert.equal(await captures.loadPNG(b.imageKey, png), true);
  assert.equal(view.imageKey, a.imageKey);
  view.follow();
  assert.equal(view.imageKey, b.imageKey);
  assert.equal(await captures.loadPNG(b.imageKey, copy), false);
  assert.deepEqual(deck.ids, [a.imageKey,b.imageKey]);
  // Catch accidental deck ID reuse by the host before the next draw.
  deck.putRGB(a.imageKey,1,1,Buffer.alloc(3));
  assert.equal(captures.status(a.imageKey),"Capture expired");
});

test("evicted thumbnails can be restored only from matching original bytes", async t => {
  const {deck, captures} = await setup(t, 1);
  const a = captures.reserve(1).imageKey;
  const b = captures.reserve(2).imageKey;
  await captures.loadPNG(a,png);
  await captures.loadPNG(b,png);
  assert.equal(captures.status(a),"Capture expired");
  const restoring = captures.loadPNG(a,Buffer.of(1,2,3));
  assert.equal(captures.status(a),"Capture pending");
  assert.equal(await restoring,false);
  assert.match(captures.status(a),/SHA-256 mismatch/);
  assert.deepEqual(deck.ids,[b]);
  assert.equal(captures.info(a).sha256,sha256);
  assert.equal(await captures.loadPNG(a,png),true);
  assert.equal(captures.status(a),undefined);
  assert.equal(captures.status(b),"Capture expired");
  const missing = captures.reserve(1).imageKey;
  captures.expire(missing);
  assert.equal(await captures.loadPNG(missing,png),false);
  const invalid = captures.reserve(1).imageKey;
  await assert.rejects(captures.loadPNG(invalid,Buffer.of(3)), /PNG/);
  assert.equal(captures.info(invalid).state,"unavailable");
  assert.equal(await captures.loadPNG(invalid,png),false);
});

test("bounded metadata, clear during decode and disjoint store keys", async t => {
  const {deck, captures} = await setup(t);
  const small = new CaptureStore(deck, {maxEntries:1});
  const a = small.reserve(1);
  assert.notEqual(captures.reserve(1).imageKey, a.imageKey);
  const pending = small.loadPNG(a.imageKey,png);
  const b = small.reserve(1);
  assert.equal(small.size,1);
  assert.equal(small.info(a.imageKey),undefined);
  assert.equal(small.status(a.imageKey),"Capture expired");
  assert.equal(await pending,false);
  const second = small.loadPNG(b.imageKey,png);
  small.clear();
  const next = small.reserve(1);
  assert.notEqual(b.imageKey,next.imageKey);
  assert.equal(await second,false);
  assert.deepEqual(deck.ids,[]);
  assert.equal(await small.loadPNG(next.imageKey,png),true);
  small.clear();
  assert.equal(small.size,0);
  assert.equal(deck.stats.cachedBytes,0);
  for (const n of [0, -1, 65537, 1.1, "3"]) {
    assert.throws(() => new CaptureStore(deck,{maxEntries:n}),RangeError);
    assert.throws(() => small.reserve(n),RangeError);
  }
  for (const value of [null, "", "x".repeat(64), sha256 + "\n"])
    assert.throws(() => small.reserve(1,{sha256:value}),TypeError);
});

test("superseded worker jobs expire instead of staying pending", async t => {
  const {deck,captures} = await setup(t);
  const keys = Array.from({length:64}, () => captures.reserve(1).imageKey);
  const jobs = keys.map(key => captures.loadPNG(key,png));
  assert.equal(deck.stats.pending,2);
  assert.equal((await Promise.all(jobs)).filter(Boolean).length,2);
  for (const key of keys.slice(1,-1)) assert.equal(captures.status(key),"Capture expired");
  assert.deepEqual(deck.ids,[keys[0],keys.at(-1)]);
});

test("capture transfer hands off only the input bytes and retains the reserved digest", async t => {
  const {captures} = await setup(t);
  const key = captures.reserve(1, {sha256}).imageKey;
  const wrong = Uint8Array.from(png);
  wrong[0] ^= 1;
  const override = createHash("sha256").update(wrong).digest("hex");
  assert.equal(await captures.loadPNG(key, wrong, {transfer:true, sha256:override}), false);
  assert.equal(wrong.byteLength, 0);
  assert.match(captures.status(key), /SHA-256 mismatch/);
  assert.equal(captures.info(key).sha256, sha256);
  const owned = Uint8Array.from(png);
  assert.ok(await captures.loadPNG(key, owned, {transfer:true}));
  assert.equal(owned.byteLength, 0);
  assert.equal(captures.info(key).sha256, sha256);
});

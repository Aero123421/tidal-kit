import { test } from "node:test";
import { createHash } from "node:crypto";
import assert from "node:assert/strict";
import { ImageDeck } from "tidal-kit/attachments";
import { PixelSurface } from "tidal-kit/pixels";
import { Tidal } from "tidal-kit";
const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGPgFlP8z8nJyQAABw0BXVapxQQAAAAASUVORK5CYII=", "base64");
const sha256 = createHash("sha256").update(png).digest("hex");
async function deck(t, options) {
  const d = await ImageDeck.create(options);
  t.after(() => d.destroy());
  return d;
}
test("PNG matte and transactional replacement including clipping", async t => {
  const s = await PixelSurface.create(10, 3);
  t.after(() => s.destroy());
  assert.equal(s.loadPNG(png, {background:0x123456}), s);
  assert.deepEqual([...s.rgb()], [11,22,33,18,52,86]);
  assert.throws(() => s.loadPNG(png.slice(1)), /PNG/);
  s.clip(0,0,1,1,() => assert.throws(() => s.loadPNG(png), /clip/));
  assert.deepEqual([s.width,s.height,...s.rgb()], [2,1,11,22,33,18,52,86]);
  s.loadPNG(png, {maxWidth:1, maxHeight:1});
  assert.deepEqual([s.width,s.height], [1,1]);
  assert.equal(s.loadPNGExact(png, {background:0x123456}), s);
  assert.deepEqual([s.width,s.height,...s.rgb()], [2,1,11,22,33,18,52,86]);
  assert.throws(() => s.loadPNGExact(png.slice(1)), /PNG/);
  assert.equal(s.colorAt(1, 0), 0x123456);
});
test("PNG burst keeps active plus latest, including copied Buffer ownership", async t => {
  const d = await deck(t, {maxEntries:2});
  const input = Buffer.from(png);
  const jobs = Array.from({length:100}, (_,i) => d.loadPNG(String(i), input));
  assert.equal(d.stats.pending, 2);
  input.fill(0);
  assert.equal((await Promise.all(jobs)).filter(Boolean).length, 2);
  assert.deepEqual(d.ids, ["0","99"]);
  assert.equal(d.stats.superseded,98);
  assert.deepEqual(d.info("0"),{width:2,height:1,bytes:6});
  await assert.rejects(d.loadPNG("0", input),/PNG/);
  assert.deepEqual(d.ids, ["0","99"]);
  await d.loadPNG("100",png);
  assert.deepEqual(d.ids, ["99","100"]);
});
test("cache evicts by bytes, invalid replacement preserves the last image", async t => {
  const d = await deck(t, {maxBytes:9, maxInputBytes:128});
  d.putRGB("a",1,1,new Uint8Array(3));
  await d.loadPNG("b",png);
  d.putRGB("c",1,1,new Uint8Array(3));
  assert.deepEqual(d.ids, ["b","c"]);
  assert.throws(()=>d.putRGB("b",2,2,new Uint8Array(12)),/maxBytes/);
  await assert.rejects(d.loadPNG("b", Buffer.alloc(129)), /length/);
  assert.equal(d.stats.cachedBytes,9);
  const old = d.loadPNG("b",png);
  d.putRGB("b",1,1,Uint8Array.of(1,2,3));
  assert.equal(await old,false);
  assert.equal(d.info("b").bytes,3);
  const pending = d.loadPNG("b",png);
  d.remove("b");
  assert.equal(await pending,false);
  assert.equal(d.info("b"),undefined);
});

test("text stream does not retransmit images, failed writes trigger repair, disjoint panes clean up", async t => {
  const d = await deck(t, {mode:"kitty", maxVisible:2});
  const ui = await Tidal.create(90, 32);
  t.after(()=>ui.destroy());
  d.putRGB("a",200,200,new Uint8Array(120000).fill(68));
  d.putRGB("b",200,200,new Uint8Array(120000).fill(19));
  function draw() {
    d.begin();
    assert.ok(d.draw(ui,"a",{x:0,y:2,cols:40,rows:20}));
    assert.ok(d.draw(ui,"b",{x:45,y:2,cols:40,rows:20}));
  }
  draw();
  assert.throws(()=>d.draw(ui,"a"),/visible/);
  await assert.rejects(d.present(()=>{throw Error("closed")}),/closed/);
  draw();
  const stats = await d.present(()=>{});
  assert.ok(stats.sent>0 && stats.compressed>0);
  for(let i=0;i<100;i++){
    draw();
    ui.text(0,1,String(i));
    assert.ok(ui.render().length>0);
    assert.equal((await d.present(()=>assert.fail("Unexpected write"))).bytes,0);
  }
  d.invalidate();
  draw();
  assert.equal((await d.present(()=>{})).sent,stats.sent);
  d.begin();
  assert.equal((await d.present(()=>{})).deleted,stats.sent);
  await d.close(()=>assert.fail("Unexpected write"));
});
test("cell and monochrome paths use no Kitty packets or image sink", async t => {
  for(const mode of ["cells","mono"]) {
    const ui=await Tidal.create(16,6);
    t.after(()=>ui.destroy());
    const d=await deck(t,{mode});
    await d.loadPNG("image",png);
    d.begin();
    assert.ok(!d.draw(ui,"missing"));
    assert.ok(d.draw(ui,"image"));
    assert.ok(!new TextDecoder().decode(ui.render()).includes("\x1b_G"));
    assert.equal((await d.present(()=>assert.fail("Unexpected write"))).bytes,0);
  }
});
test("frozen frame survives eviction before a deferred write", async t => {
  const d=await deck(t,{maxEntries:1,mode:"kitty",compression:false});
  const ui=await Tidal.create(12,5);
  t.after(()=>ui.destroy());
  const bytes=Uint8Array.of(121,122,123);
  d.putRGB("a",1,1,bytes);
  bytes.fill(255);
  d.begin();
  d.draw(ui,"a");
  d.putRGB("b",1,1,bytes);
  const chunks=[];
  await d.present(chunk=>{ chunks.push(chunk); });
  assert.ok(Buffer.concat(chunks).includes("eXp7"));
});

test("unchanged PNG reuses decoded bytes per id, touches recency and respects replacements", async t => {
  const d = await deck(t, {mode:"cells", maxEntries:2});
  await d.loadPNG("a",png);
  await d.loadPNG("b",png);
  assert.ok(await d.loadPNG("a",Buffer.from(png)));
  assert.deepEqual(d.ids,["b","a"]);
  assert.equal(d.stats.decoded,2);
  assert.equal(d.stats.reused,1);
  await assert.rejects(d.loadPNG("a",png.subarray(0,png.length-5)),/PNG/);
  assert.ok(await d.loadPNG("a",png));
  assert.equal(d.stats.reused,2);
  d.putRGB("a",1,1,Uint8Array.of(0,0,0));
  await d.loadPNG("a",png);
  assert.equal(d.stats.decoded,3);
  assert.equal(d.info("a").width,2);
});

test("an in-flight cache hit survives eviction without dropping the queued image", async t => {
  const d = await deck(t,{mode:"kitty",maxEntries:2});
  await d.loadPNG("a",png);
  const a=d.loadPNG("a",png), b=d.loadPNG("b",png);
  d.putRGB("c",1,1,Uint8Array.of(1,2,3));
  d.putRGB("d",1,1,Uint8Array.of(4,5,6));
  assert.deepEqual(d.ids,["c","d"]);
  assert.deepEqual(await Promise.all([a,b]),[true,true]);
  assert.deepEqual(d.ids,["a","b"]);
  assert.equal(d.stats.decoded,3);
  assert.equal(d.stats.reused,0);
});

test("a pinned PNG must match before decode, cache reuse or replacement", async t => {
  const d = await deck(t,{mode:"cells"});
  const wrong = "0".repeat(64), mismatch = {code:"PNG_DIGEST_MISMATCH"};
  await assert.rejects(d.loadPNG("a",png,{sha256:"bad"}),TypeError);
  await assert.rejects(d.loadPNG("a",png,{sha256:wrong}),mismatch);
  assert.equal(d.digest("a"),undefined);
  assert.equal(d.stats.decoded,0);
  await d.loadPNG("a",png,{sha256:sha256.toUpperCase()});
  assert.equal(d.digest("a"),sha256);
  await assert.rejects(d.loadPNG("a",png,{sha256:wrong}),mismatch);
  await assert.rejects(d.loadPNG("a",png.subarray(0,4),{sha256}),mismatch);
  assert.equal(d.digest("a"),sha256);
  assert.equal(d.stats.reused,0);
  assert.equal(d.stats.decoded,1);
  d.putRGB("a",1,1,Uint8Array.of(0,0,0));
  assert.equal(d.digest("a"),undefined);
});

test("pinned captures reuse verified pixels across IDs with separate ownership and accounting", async t => {
  const d = await deck(t, {mode:"cells", maxBytes:12});
  const ui = await Tidal.create(4,2);
  t.after(() => ui.destroy());
  await d.loadPNG("first", png);
  d.draw(ui, "first");
  assert.ok(ui.render().length);

  const input = Buffer.from(png);
  const copy = d.loadPNG("second", input, {sha256:sha256.toUpperCase()});
  input.fill(0);
  assert.ok(await copy);
  assert.equal(d.digest("second"), sha256);
  assert.equal(d.stats.cachedBytes, 12);
  assert.equal(d.stats.decoded, 1);
  assert.equal(d.stats.reused, 1);

  // Overwrite the original's storage before drawing the copy for the first time.
  d.putRGB("first", 2, 1, new Uint8Array(6));
  assert.ok(d.draw(ui, "second"));
  assert.equal(ui.render().length, 0);
  assert.deepEqual(d.ids, ["second", "first"]);
  await assert.rejects(d.loadPNG("first", input, {sha256}), {code:"PNG_DIGEST_MISMATCH"});
  assert.equal(d.digest("first"), undefined);
  assert.equal(d.stats.reused, 1);
  assert.ok(await d.loadPNG("first", png, {sha256}));
  assert.equal(d.digest("first"), sha256);
  assert.ok(await d.loadPNG("third", png, {sha256}));
  assert.deepEqual(d.ids, ["first", "third"]);
  assert.equal(d.stats.evictions, 1);
  assert.equal(d.stats.cachedBytes, 12);
  assert.equal(d.stats.decoded, 1);
  assert.equal(d.stats.reused, 3);
});

test("evicting a pinned source decodes the owned input before the next queued capture", async t => {
  const d = await deck(t, {mode:"cells", maxEntries:1});
  await d.loadPNG("first", png, {sha256});
  const input = Buffer.from(png);
  const active = d.loadPNG("second", input, {sha256});
  const queued = d.loadPNG("third", input, {sha256});
  input.fill(0);
  d.putRGB("replacement", 2, 1, new Uint8Array(6));
  assert.deepEqual(d.ids, ["replacement"]);
  assert.deepEqual(await Promise.all([active, queued]), [true, true]);
  assert.deepEqual(d.ids, ["third"]);
  assert.equal(d.digest("third"), sha256);
  assert.equal(d.stats.decoded, 2);
  assert.equal(d.stats.reused, 1);
  assert.equal(d.stats.evictions, 3);
  assert.equal(d.stats.pending, 0);
});

test("pinned copies honor cancellation and latest-only waiting slots", async t => {
  const d = await deck(t, {mode:"cells"});
  await d.loadPNG("source", png);
  const active = d.loadPNG("active", png, {sha256});
  const waiting = d.loadPNG("waiting", png, {sha256});
  const latest = d.loadPNG("latest", png, {sha256});
  d.putRGB("active", 1, 1, new Uint8Array(3));
  assert.deepEqual(await Promise.all([active, waiting, latest]), [false, false, true]);
  assert.deepEqual(d.ids, ["source", "active", "latest"]);
  assert.equal(d.info("active").bytes, 3);
  assert.equal(d.stats.superseded, 2);
  assert.equal(d.stats.reused, 1);
  const removed = d.loadPNG("latest", png, {sha256});
  d.remove("latest");
  assert.equal(await removed, false);
  assert.equal(d.digest("latest"), undefined);
  assert.equal(d.stats.reused, 1);
});

test("manual Kitty frames bracket writes with cursor save and restore, including failed uploads", async t => {
  const d = await deck(t, { mode: "kitty", compression: false });
  const ui = await Tidal.create(18, 8);
  t.after(() => ui.destroy());
  d.putRGB("shot", 8, 8, new Uint8Array(192));
  const draw = () => { d.begin(); d.draw(ui, "shot"); };
  let wire = "";
  const write = chunk => { wire += Buffer.from(chunk).toString("ascii"); };
  draw();
  await assert.rejects(d.present(chunk => {
    write(chunk);
    if (wire.endsWith("\x1b\\") && wire.includes("a=T")) throw new Error("interrupted");
  }), /interrupted/);
  assert.ok(wire.endsWith("\x1b8\x1b[?2026l"));
  wire = "";
  draw();
  const result = await d.present(write);
  assert.equal(result.bytes, wire.length);
  assert.ok(wire.startsWith("\x1b[?2026h\x1b7") && wire.endsWith("\x1b8\x1b[?2026l"));
  draw();
  await d.present(assert.fail);
});

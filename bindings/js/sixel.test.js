import { test } from "node:test";
import assert from "node:assert/strict";
import { ImageDeck } from "tidal-kit/attachments";
import { Tidal } from "tidal-kit";
import { sixelPanes } from "./sixel.js";

// Independent parsing, including raster attributes, palette selection,
// plane carriage returns, band advancement, RLE and partial last bands.
function decode(wire) {
  const frames = [];
  for (const raw of wire.matchAll(/\x1b\[(\d+);(\d+)H\x1bP0;1;0q"1;1;(\d+);(\d+)([^\x1b]*)\x1b\\/g)) {
    const [, row, col, width, height, body] = raw;
    const w = Number(width), h = Number(height);
    const rgb = new Uint8Array(w * h * 3), coverage = new Uint8Array(w * h);
    const palette = [];
    let x = 0, y = 0, k = 0, p = 0;
    function number() {
      const start = p;
      while (body[p] >= "0" && body[p] <= "9") p++;
      assert.ok(p > start);
      return Number(body.slice(start, p));
    }
    while (p < body.length) {
      const ch = body[p++];
      if (ch === "#") {
        k = number();
        assert.ok(k < 256);
        if (body[p] === ";") {
          assert.equal(body.slice(p, p + 2), ";2");
          p += 2;
          palette[k] = [0, 1, 2].map(() => {
            assert.equal(body[p++], ";");
            const n = number();
            assert.ok(n <= 100);
            return Math.round(n * 255 / 100);
          });
        }
      } else if (ch === "$") x = 0;
      else if (ch === "-") { x = 0; y += 6; }
      else {
        const repeat = ch === "!" ? number() : 1;
        assert.ok(repeat > 0 && repeat <= 255 && x + repeat <= w);
        const bits = (ch === "!" ? body[p++] : ch).charCodeAt(0) - 63;
        assert.ok(bits >= 0 && bits < 64);
        for (let j = 0; j < 6; j++) if (bits & (1 << j)) {
          assert.ok(y + j < h);
          for (let a = 0; a < repeat; a++) {
            const i = (y + j) * w + x + a;
            assert.equal(coverage[i]++, 0);
            rgb.set(palette[k], 3 * i);
          }
        }
        x += repeat;
      }
    }
    assert.ok(coverage.every(v => v === 1));
    frames.push({ x: +col - 1, y: +row - 1, w, h, rgb, palette });
  }
  return frames;
}
const grid = { width: 200, height: 80 };
async function setup(t, opts = {}) {
  const deck = await ImageDeck.create({ mode: "sixel", ...opts });
  t.after(() => deck.destroy());
  return deck;
}
async function send(d, asyncOutput = false) {
  const blocks = [];
  let blocked = false;
  const stats = await d.present(async chunk => {
    assert.ok(!blocked, "overlapping sends");
    assert.ok(chunk.length <= 16384);
    blocked = true;
    if (asyncOutput) await new Promise(r => setImmediate(r));
    blocks.push(chunk);
    blocked = false;
  });
  const wire = Buffer.concat(blocks).toString("ascii");
  assert.equal(wire.length, stats.bytes);
  assert.ok(!wire.includes("\x1b_G"));
  return { wire, stats, blocks };
}
test("SIXEL explicitly configured cell sizes, origin, palette, long runs and odd heights", async t => {
  await assert.rejects(ImageDeck.create({mode:"sixel",cellWidth:257}), /cellWidth/);
  await assert.rejects(ImageDeck.create({mode:"sixel",cellHeight:0}), /cellHeight/);
  const d = await setup(t, {cellWidth:10,cellHeight:20});
  const data = Uint8Array.from({length: 601 * 13 * 3}, (_,i) =>
    Math.floor(i / 3) % 601 < 599 ? (i % 3 === 0 ? 255 : 0) : 255);
  d.putRGB("x",601,13,data);
  d.begin();
  d.draw(grid,"x",{x:7,y:3,cols:65,rows:5});
  const {wire,stats} = await send(d);
  const [frame] = decode(wire);
  assert.deepEqual([frame.x,frame.y,frame.w,frame.h], [9,5,601,13]);
  assert.deepEqual(frame.rgb,data);
  assert.match(wire,/!255/);
  assert.equal(stats.sent,1);
  assert.equal(d.stats.bytes,wire.length);
});
test("SIXEL shrinks by area and preserves source aspect", async t => {
  const d = await setup(t, {cellWidth:1,cellHeight:1});
  d.putRGB("box",4,2,Uint8Array.from({length:24}, (_,i)=>Math.floor(i/3)%2 ? 255 : 0));
  d.begin();
  d.draw(grid,"box",{x:4,y:2,cols:2,rows:3});
  const [frame] = decode((await send(d)).wire);
  assert.deepEqual([frame.x,frame.y,frame.w,frame.h],[4,3,2,1]);
  assert.ok(frame.rgb.every(v=>Math.abs(v-128)<=1));
});
test("SIXEL adaptive palette, bounded writes, unchanged reload, invalidation and failures", async t => {
  const d = await setup(t);
  const w = 321, h = 109;
  const pixels = Uint8Array.from({length:w*h*3}, (_,i) =>
    (Math.floor(i/3)%w * (i%3+3) + Math.floor(i/(w*3))*5) & 255);
  function draw() { d.begin(); d.draw(grid,"a"); }
  d.putRGB("a",w,h,pixels);
  draw();
  const { wire,blocks } = await send(d,true);
  const [frame] = decode(wire);
  assert.equal(frame.palette.length,256);
  assert.ok(blocks.length>2);
  const rmse = Math.sqrt(frame.rgb.reduce((e,x,i) => e + (x-pixels[i])**2,0)/pixels.length);
  assert.ok(rmse < 16, "RGB error " + rmse);
  draw();
  assert.equal((await send(d)).wire, "");
  d.putRGB("a",w,h,pixels);
  draw();
  assert.equal((await send(d)).wire, "");
  d.invalidate();
  draw();
  let count = 0;
  await assert.rejects(d.present(()=>++count < 2), /Await drain/);
  draw();
  const repaired = await send(d);
  assert.ok(repaired.wire.startsWith("\x1b\\"));
  assert.deepEqual(decode(repaired.wire)[0].rgb, frame.rgb);
});
test("SIXEL disjoint panes restore the text underlay before layout changes", async t => {
  const d = await setup(t), ui = await Tidal.create(80,24);
  t.after(()=>ui.destroy());
  d.putRGB("r",20,8,new Uint8Array(480).fill(255));
  const pane = x => d.draw(ui,"r",{x,y:1,cols:3,rows:1});
  d.begin();ui.clear();
  pane(1);
  assert.throws(()=>pane(2), /Overlapping/);
  pane(20);
  d.prepare(ui);
  ui.render();
  assert.equal(decode((await send(d)).wire).length,2);
  d.begin();pane(1);pane(20);d.prepare(ui);
  assert.equal(ui.render().length,0);
  assert.equal((await send(d)).wire,"");
  d.begin();pane(1);d.prepare(ui);
  assert.ok(ui.render().length > 0);
  const moved = await send(d);
  assert.equal(moved.stats.sent,1);
  assert.equal(moved.stats.deleted,2);
  assert.ok(!moved.wire.includes("X"));
  const out = [];
  await d.close(b=>out.push(b));
  assert.match(Buffer.concat(out).toString(),/\x1b\[2;2H\x1b\[3X/);
});
test("SIXEL standalone cleanup, immutable snapshots, cache retirement and moving",async t=>{
  const d=await setup(t,{maxEntries:1});
  d.putRGB("a",1,1,Uint8Array.of(0,0,255));
  d.begin();d.draw(grid,"a",{x:0,y:0,cols:1,rows:1});
  d.putRGB("b",1,1,Uint8Array.of(255,0,0));
  assert.deepEqual([...decode((await send(d)).wire)[0].rgb],[0,0,255]);
  d.begin();d.draw(grid,"b",{x:5,y:5,cols:1,rows:1});
  const moved=await send(d);
  assert.match(moved.wire,/^\x1b\[1;1H\x1b\[1X/);
  assert.deepEqual([...decode(moved.wire)[0].rgb],[255,0,0]);
  d.remove("b");d.begin();
  assert.equal((await send(d)).stats.deleted,1);
});
test("SIXEL bounds long axes, raster area and the bottom of the viewport", async t => {
  const d = await setup(t, { maxWidth: 3000, maxHeight: 1600, cellWidth: 16, cellHeight: 24 });
  d.putRGB("strip", 3000, 1, new Uint8Array(9000));
  d.begin();
  d.draw(grid, "strip");
  const [strip] = decode((await send(d)).wire);
  assert.equal(strip.w, 2048);
  d.putRGB("large", 1600, 1600, new Uint8Array(1600 * 1600 * 3));
  d.begin();
  d.draw(grid, "large");
  const wire = (await send(d)).wire;
  const [, width, height] = wire.match(/q"1;1;(\d+);(\d+)/);
  assert.equal(+width, Math.floor(Math.sqrt(1536 * 1024)));
  assert.equal(+width, +height);
  d.begin();
  d.draw(grid, "large", { y: grid.height - 1, rows: 1 });
  const [bottom] = decode((await send(d)).wire);
  assert.equal(bottom.y, grid.height - 1);
  assert.equal(bottom.h, 18);
});
test("SIXEL replaces a single image in place and replays all on invalidate", async t => {
  const d = await setup(t), ui = await Tidal.create(80,24);
  t.after(() => ui.destroy());
  const draw = () => {
    d.begin();
    ui.clear();
    d.draw(ui, "a", { x: 0, cols: 30 });
    d.draw(ui, "b", { x: 30, cols: 30 });
    d.prepare(ui);
    return ui.render().length;
  };
  d.putRGB("a", 1, 1, Uint8Array.of(0,0,255));
  d.putRGB("b", 1, 1, Uint8Array.of(255,0,0));
  assert.ok(draw());
  assert.equal((await send(d)).stats.sent, 2);
  d.putRGB("b", 1, 1, Uint8Array.of(0,255,0));
  assert.equal(draw(), 0);
  const {wire,stats} = await send(d);
  assert.equal(stats.sent, 1);
  assert.equal(stats.deleted, 0);
  assert.deepEqual([...decode(wire)[0].rgb], [0,255,0]);
  d.invalidate();
  assert.ok(draw());
  assert.equal((await send(d)).stats.sent, 2);
});

async function exactPanes(t, cell = { width: 8, height: 6 }) {
  const instantiate = WebAssembly.instantiate;
  let wasm, ctx;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    wasm = (await instantiate(...args)).exports;
    return { exports: { ...wasm, tidal_create(...params) { return ctx = wasm.tidal_create(...params); } } };
  });
  const ui = await Tidal.create(20, 8);
  t.after(() => ui.destroy());
  const bridge = sixelPanes(wasm, ctx, cell, () => ui.sizeRevision !== undefined);
  const flush = async () => {
    const chunks = [];
    await bridge.present(chunk => { chunks.push(chunk); });
    return Buffer.concat(chunks).toString("ascii");
  };
  return { wasm, ctx, ui, bridge, flush };
}

test("exact panes own fitted bytes, retire covered images and repair interrupted or overwritten graphics", async t => {
  const { wasm, ui, bridge, flush } = await exactPanes(t);
  const rgb = Uint8Array.of(255, 0, 0), second = Uint8Array.of(0, 0, 255);
  const draw = ({ x = 3, y = 5, overlay, hide, bg = 0, wide = 160 } = {}) => {
    bridge.begin(wide, 48);
    ui.clear();
    ui.text(0, 0, "Title");
    if (!hide) ui.drawRGB(1, 1, rgb, { x, y, width: 3, height: 2, background: bg, mode: "half", fit: "stretch" });
    ui.drawRGB(1, 1, second, { x: 10, y: 1, width: 2, height: 2, mode: "half", fit: "stretch" });
    overlay?.();
    bridge.prepare(ui);
    return Buffer.from(ui.render()).toString();
  };
  draw();
  rgb.fill(255);
  wasm.memory.grow(1);
  const first = decode(await flush());
  assert.deepEqual(first.map(p => [p.x, p.y, p.w, p.h]), [[3,5,24,12],[10,1,16,12]]);
  assert.ok(first[0].rgb.every((v, i) => v === (i % 3 ? 0 : 255)));
  assert.equal(draw(), "");
  const changed = decode(await flush());
  assert.equal(changed.length, 1);
  assert.ok(changed[0].rgb.every(v => v === 255));
  assert.equal(draw({ bg: 0x123456 }), "");
  assert.equal(await flush(), "");
  draw({ overlay: () => ui.text(0, 5, "👩‍💻") });
  assert.equal(decode(await flush()).length, 2);
  ui.invalidate();
  draw();
  assert.equal(decode(await flush()).length, 2);
  const moved = draw({ x: 4 });
  assert.match(moved, /Title/); // A full repaint restores the vacated cells.
  assert.equal(decode(await flush())[0].x, 4);
  const covered = draw({ overlay: () => ui.fill(3, 5, 3, 2, "X") });
  assert.match(covered, /XXX/);
  const remaining = decode(await flush());
  assert.deepEqual(remaining.map(p => p.x), [10]);
  draw({ hide: true });
  assert.equal(await flush(), "");
  draw({ y: 6 }); // No room for the final sixel band.
  assert.equal(ui.cellAt(3, 6).text, "▀");
  assert.equal(await flush(), "");
  draw({ wide: 65536 }); // Physical size outside the bridge range.
  assert.equal(ui.cellAt(10, 1).text, "▀");
  assert.equal(await flush(), "");
  draw();
  await assert.rejects(bridge.present(chunk => !chunk.includes("\x1bP")), /SIXEL writer/);
  draw();
  const repaired = await flush();
  assert.ok(repaired.startsWith("\x1b[?2026h\x1b7\x1b\\"));
  assert.equal(decode(repaired).length, 2);
  // Previewing an unchanged frame keeps both images queued for SIXEL.
  const preview = () => {
    assert.equal(ui.snapshot().split("\n")[5][3], "▀");
    assert.match(ui.snapshotSvg(), /#0000ff/);
    assert.equal(ui.cellAt(3, 5), null);
  };
  assert.equal(draw({ overlay: preview }), "");
  assert.equal(await flush(), "");
  rgb.set([0, 255, 0]);
  draw({ overlay: preview });
  const updated = decode(await flush());
  assert.equal(updated.length, 1);
  assert.equal(updated[0].x, 3);
  assert.ok(updated[0].rgb.every((v, i) => v === (i % 3 === 1 ? 255 : 0)));
  let cleanup = "";
  await bridge.close(chunk => { cleanup += chunk.toString("ascii"); });
  assert.ok(cleanup.includes("\x1b[6;4H\x1b[3X"));
  assert.ok(cleanup.includes("\x1b[2;11H\x1b[2X"));
});

test("SIXEL cuts share the original palette and replay only when the cut moves", async t => {
  const { wasm, ui, bridge, flush } = await exactPanes(t, { width: 7, height: 5 });
  const rgb = Uint8Array.from({ length: 70 * 25 * 3 }, (_, i) =>
    (Math.floor(i / 3) % 70 * (3 + i % 3) + Math.floor(i / 210) * 19) & 255);
  function draw(left, label) {
    bridge.begin(140, 40);
    ui.clear();
    ui.text(0, 0, "Title");
    ui.drawRGB(70, 25, rgb, { x: 2, y: 1, width: 10, height: 5, fit: "stretch" });
    if (left !== undefined) {
      ui.fill(left, 2, 4, 2, " ");
      ui.text(left, 2, label);
    }
    bridge.prepare(ui);
    return Buffer.from(ui.render()).toString();
  }
  draw();
  const [whole] = decode(await flush());
  assert.equal(whole.palette.length, 256);
  async function checkCut(left) {
    const frames = decode(await flush());
    assert.deepEqual(frames.map(p => [p.x, p.y, p.w, p.h]), [
      [2, 1, 70, 5], [2, 2, (left - 2) * 7, 10], [left + 4, 2, (8 - left) * 7, 10], [2, 4, 70, 10],
    ]);
    for (const part of frames) {
      assert.deepEqual(part.palette, whole.palette);
      for (let y = 0; y < part.h; y++) {
        const from = ((part.y - whole.y) * 5 + y) * whole.w + (part.x - whole.x) * 7;
        assert.deepEqual(part.rgb.subarray(y * part.w * 3, (y + 1) * part.w * 3),
          whole.rgb.subarray(from * 3, (from + part.w) * 3));
      }
    }
  }
  assert.match(draw(5, "A"), /Title/);
  wasm.memory.grow(1);
  await checkCut(5);
  const label = draw(5, "B");
  assert.match(label, /B/);
  assert.doesNotMatch(label, /Title/);
  assert.equal(await flush(), "");
  assert.match(draw(6, "B"), /Title/); // Same number of cuts, different blank cells.
  await checkCut(6);
  assert.match(draw(), /Title/);
  assert.deepEqual(decode(await flush()), [whole]);
});

test("SIXEL overlapping images send disjoint pixels and repair a cancelled crop", async t => {
  const { ui, bridge, flush } = await exactPanes(t);
  function draw() {
    bridge.begin(160, 48);
    ui.clear();
    ui.text(0, 0, "Title");
    ui.drawRGB(1, 1, Uint8Array.of(255, 0, 0), { x: 1, y: 1, width: 6, height: 2, fit: "stretch" });
    ui.drawRGB(1, 1, Uint8Array.of(0, 0, 255), { x: 3, y: 1, width: 2, height: 2, fit: "stretch" });
    ui.text(4, 1, "X");
    bridge.prepare(ui);
    return Buffer.from(ui.render()).toString();
  }
  draw();
  let sent = 0, last;
  await assert.rejects(bridge.present(chunk => {
    last = chunk.toString("ascii");
    if (last.includes("\x1bP") && ++sent === 2) throw new Error("cancelled");
  }), /cancelled/);
  assert.equal(last, "\x18\x1b\\\x1b8\x1b[?2026l");
  assert.match(draw(), /Title/);
  const frames = decode(await flush());
  assert.deepEqual(frames.map(p => [p.x, p.y, p.w, p.h]), [
    [1, 1, 16, 12], [5, 1, 16, 12], [3, 1, 8, 6], [3, 2, 16, 6],
  ]);
  for (const [i, part] of frames.entries())
    assert.ok(part.rgb.every((c, n) => c === (n % 3 === (i < 2 ? 0 : 2) ? 255 : 0)));
  assert.equal(draw(), "");
  assert.equal(await flush(), "");
  let cleanup = "";
  await bridge.close(chunk => { cleanup += chunk.toString("ascii"); });
  // Erase only the visible pieces, preserving the label at (4, 1).
  const erased = [...cleanup.matchAll(/\x1b\[(\d+);(\d+)H\x1b\[(\d+)X/g)];
  assert.deepEqual(erased.map(([, row, col, n]) => [+col - 1, +row - 1, +n]), [
    [1, 1, 2], [1, 2, 2], [5, 1, 2], [5, 2, 2], [3, 1, 1], [3, 2, 2],
  ]);
});

test("SIXEL accepts sixteen visible regions and falls back to cells on overflow or legacy Wasm", async t => {
  const { wasm, ctx, ui, bridge, flush } = await exactPanes(t);
  const legacy = sixelPanes({ ...wasm, _tidal_images_visible: undefined }, ctx,
    { width: 8, height: 6 }, () => true);
  function draw(panes, rows) {
    panes.begin(160, 48);
    ui.clear();
    ui.text(0, 0, "Title");
    ui.drawRGB(1, 1, Uint8Array.of(255, 0, 0), { y: 1, width: 16, height: rows, fit: "stretch", mode: "half" });
    for (let y = 0; y < rows; y++) {
      for (let x = y % 2; x < 16; x += 2) ui.text(x, y + 1, "*");
    }
    panes.prepare(ui);
    return Buffer.from(ui.render()).toString();
  }
  draw(bridge, 2);
  assert.equal(decode(await flush()).length, 16);
  assert.equal(ui.cellAt(1, 1).text, " ");
  assert.match(draw(bridge, 3), /Title/);
  assert.equal(ui.cellAt(1, 1).text, "▀");
  assert.equal(await flush(), "");
  draw(legacy, 2);
  assert.equal(ui.cellAt(1, 1).text, "▀");
  await legacy.present(assert.fail);
  await legacy.close(assert.fail);
});

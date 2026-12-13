import assert from "node:assert/strict";
import test from "node:test";
import { readFile } from "node:fs/promises";
import { inflateSync } from "node:zlib";
import { ImageDeck } from "./attachments.js";
import { fitKitty } from "./fit-kitty.js";
import { KittyPresenter, PixelSurface } from "./pixels.js";

const st = "\x1b\\";
const syncBegin = "\x1b[?2026h", syncEnd = "\x1b[?2026l";
const box = { cols: 28, rows: 14, x: 4, y: 3 };

async function create(t, width = 240, height = 120) {
  const s = await PixelSurface.create(width, height);
  t.after(() => s.destroy());
  return s;
}

// Decode the actual wire format, including compressed chunks, placements and
// deletions. Keep the previous frame in the emulated terminal across writes.
class Screen {
  images = new Map();
  chunks = [];
  #tile;
  write = bytes => {
    assert.ok(bytes instanceof Uint8Array && bytes.length < 4224);
    this.chunks.push(bytes);
    const cmd = Buffer.from(bytes).toString("ascii");
    if (cmd === syncBegin || cmd === "\x1b[H" || cmd === "\x1b[H" + syncEnd ||
      cmd === st || cmd === st + syncEnd) return;
    const [, row, col, params, payload] = cmd.match(
      /^(?:\x1b\[(\d+);(\d+)H)?\x1b_G([^;]+);([A-Za-z0-9+/=]*)\x1b\\$/);
    const keys = Object.fromEntries(params.split(",").map(part => part.split("=")));
    assert.equal(keys.q, "2");
    if (keys.a === "d") {
      assert.equal(keys.d, "I");
      this.images.delete(Number(keys.i));
      return;
    }
    if (keys.a === "T") {
      assert.equal(keys.C, "1");
      assert.equal(keys.f, "24");
      assert.equal(keys.p, "1");
      this.#tile = { keys, x: Number(col) - 1, y: Number(row) - 1, data: [] };
    }
    assert.ok(payload.length <= 4096 && payload.length % 4 === 0);
    const tile = this.#tile;
    tile.data.push(Buffer.from(payload, "base64"));
    if (keys.m === "1") return;
    assert.equal(keys.m, "0");
    const raw = Buffer.concat(tile.data);
    const { i, s, v, c, r, o } = tile.keys;
    const rgb = o === "z" ? inflateSync(raw) : raw;
    assert.equal(rgb.length, s * v * 3);
    this.images.set(Number(i), { rgb, w: +s, h: +v, cols: +c, rows: +r, x: tile.x, y: tile.y });
    this.#tile = undefined;
  };
  frame(width, height, where) {
    const rgb = new Uint8Array(width * height * 3);
    let area = 0;
    for (const tile of this.images.values()) {
      const x = (tile.x - (where.x ?? 0)) * width / where.cols;
      const y = (tile.y - (where.y ?? 0)) * height / where.rows;
      assert.ok(Number.isInteger(x) && x >= 0 && x + tile.w <= width);
      assert.ok(Number.isInteger(y) && y >= 0 && y + tile.h <= height);
      assert.equal(tile.w * where.cols, tile.cols * width);
      assert.equal(tile.h * where.rows, tile.rows * height);
      for (let j = 0; j < tile.h; j++) {
        rgb.set(tile.rgb.subarray(j * tile.w * 3, (j + 1) * tile.w * 3),
          ((y + j) * width + x) * 3);
      }
      area += tile.w * tile.h;
    }
    assert.equal(area, width * height);
    return rgb;
  }
  take() { return Buffer.concat(this.chunks.splice(0)).toString("ascii"); }
}

function noise(length) {
  const data = new Uint8Array(length);
  let seed = 437;
  for (let i = 0; i < length; i++) {
    seed ^= seed << 13;
    seed ^= seed >>> 17;
    seed ^= seed << 5;
    data[i] = seed & 255;
  }
  return data;
}

test("Kitty presenter reconstructs fractional cell scales, does no idle I/O and updates exact tiles", async t => {
  const s = await create(t, 252, 110);
  const screen = new Screen(), p = new KittyPresenter({ firstId: 1800 });
  s.writeRGB(noise(s.width * s.height * 3));
  const initial = await p.present(s, box, screen.write);
  const wire = screen.take();
  assert.equal(wire.length, initial.bytes);
  assert.equal(initial.sent, 4);
  assert.ok(wire.startsWith(syncBegin + "\x1b[4;5H"));
  assert.ok(wire.endsWith("\x1b[H" + syncEnd));
  assert.deepEqual(screen.frame(s.width, s.height, box), s.rgb());
  const idle = await p.present(s, box, screen.write);
  assert.deepEqual(idle, { tiles: 4, sent: 0, compressed: 0, bytes: 0, deleted: 0 });
  assert.equal(screen.take(), "");
  s.pixel(251, 109, 0x302010);
  const changed = await p.present(s, box, screen.write);
  assert.equal(changed.sent, 1);
  assert.match(screen.take(), /,i=1803,/);
  assert.deepEqual(screen.frame(s.width, s.height, box), s.rgb());
  s.pixel(125, 54, 0xff0000).pixel(126, 54, 0x00ff00).pixel(125, 55, 0x0000ff);
  assert.equal((await p.present(s, box, screen.write)).sent, 3);
  assert.deepEqual(screen.frame(s.width, s.height, box), s.rgb());
  const closed = await p.close(screen.write);
  assert.equal(closed.deleted, 4);
  assert.equal(screen.images.size, 0);
  assert.equal((await p.close(screen.write)).bytes, 0);
});

test("Kitty compression keeps exact RGB, including multi-packet zlib and incompressible tiles", async t => {
  const s = await create(t, 800, 480);
  const screen = new Screen(), p = new KittyPresenter({ compression: true, synchronized: false });
  const place = { cols: 80, rows: 24 };
  s.clear(0xfafaf5);
  for (let i = 0; i < 15; i++) s.rect(100, 90 + i * 20, 550, 8, { color: 0x313234 });
  const first = await p.present(s, place, screen.write);
  assert.equal(first.compressed, first.tiles);
  assert.equal(first.tiles, 24);
  assert.ok(first.bytes < s.width * s.height);
  assert.ok(!screen.take().includes("2026h"));
  assert.deepEqual(screen.frame(s.width, s.height, place), s.rgb());
  const data = noise(s.width * s.height * 3);
  s.writeRGB(data);
  const second = await p.present(s, place, screen.write);
  assert.equal(second.compressed, 0);
  assert.ok(!screen.take().includes("o=z"));
  assert.deepEqual(screen.frame(s.width, s.height, place), data);
  data.fill(0, 20000);
  s.writeRGB(data);
  const moved = { cols: 79, rows: 23, x: 3, y: 1 };
  s.resize(779, 407);
  s.writeRGB(data.subarray(0, s.width * s.height * 3));
  const third = await p.present(s, moved, screen.write);
  assert.equal(third.deleted, 24);
  assert.equal(third.tiles, 1);
  assert.equal(third.compressed, 1);
  assert.match(screen.take(), /o=z,q=2,m=1;/);
  assert.deepEqual(screen.frame(s.width, s.height, moved), s.rgb());
  await p.close(screen.write);
});

test("oversized compression candidates use bounded raw packets, with or without stride", async t => {
  const s = await create(t, 1600, 500);
  const screen = new Screen(), p = new KittyPresenter({ compression: true });
  const where = { cols: 28, rows: 3 };
  s.writeRGB(noise(s.width * s.height * 3));
  const stats = await p.present(s, where, screen.write);
  assert.equal(stats.tiles, 2);
  assert.equal(stats.compressed, 0);
  assert.deepEqual(screen.frame(s.width, s.height, where), s.rgb());
  const narrow = { cols: 13, rows: 3 };
  assert.equal((await p.present(s, narrow, screen.write)).compressed, 0);
  assert.deepEqual(screen.frame(s.width, s.height, narrow), s.rgb());
  await p.close(screen.write);
});

test("Kitty presenter holds an exact snapshot while draining and never queues a second frame", async t => {
  const s = await create(t);
  const p = new KittyPresenter({ compression: true }), screen = new Screen();
  s.clear(0x886644);
  const before = s.rgb();
  let open, started;
  const wait = new Promise(resolve => { open = resolve; });
  const writing = new Promise(resolve => { started = resolve; });
  const pending = p.present(s, box, async chunk => {
    started();
    await wait;
    screen.write(chunk);
  });
  s.resize(1, 1);
  await writing;
  await assert.rejects(p.present(s, box, screen.write), /busy/);
  await assert.rejects(p.close(screen.write), /busy/);
  assert.deepEqual(screen.chunks, []);
  open();
  await pending;
  assert.deepEqual(screen.frame(240, 120, box), before);
  const resized = await p.present(s, box, screen.write);
  assert.equal(resized.deleted, 4);
  assert.deepEqual(screen.frame(1, 1, box), s.rgb());
  const moved = await p.present(s, { ...box, y: box.y + 1 }, screen.write);
  assert.equal(moved.sent, 1);
  assert.equal(moved.deleted, 1);
  await p.close(screen.write);
});

test("interrupted packets retire only owned IDs and force a complete redraw on retry", async t => {
  const s = await create(t);
  const p = new KittyPresenter({ firstId: 4100 }), screen = new Screen();
  let remaining = 3;
  await assert.rejects(p.present(s, box, async bytes => {
    if (--remaining === 0) throw Error("partial write");
    screen.write(bytes);
  }), /partial write/);
  screen.take();
  const retried = await p.present(s, box, screen.write);
  assert.equal(retried.deleted, 1);
  assert.equal(retried.sent, 4);
  assert.ok(screen.take().startsWith(st + syncEnd + syncBegin + "\x1b_Ga=d,d=I,i=4100,"));
  assert.deepEqual(screen.frame(s.width, s.height, box), s.rgb());
  p.invalidate();
  assert.equal((await p.present(s, box, screen.write)).sent, 4);
  await assert.rejects(p.close(() => false), /drain/);
  const other = new KittyPresenter({ firstId: 4355 });
  await assert.rejects(other.present(s, box, screen.write), /reserved/);
  assert.equal((await p.close(screen.write)).deleted, 4);
  assert.equal((await other.present(s, box, screen.write)).sent, 4);
  await other.close(screen.write);
});

test("automatic ID ranges are disjoint and validation preserves prior placement", async t => {
  const s = await create(t, 8, 8);
  const p = new KittyPresenter({ maxPixels: 64 }), q = new KittyPresenter();
  const screen = new Screen();
  await p.present(s, box, screen.write);
  await q.present(s, box, screen.write);
  assert.equal(screen.images.size, 8);
  const ids = [...screen.images.keys()];
  assert.ok(Math.abs(ids[4] - ids[0]) >= 256);
  screen.take();
  for (const opts of [
    { firstId: 0 }, { firstId: 0xffffff01 }, { synchronized: 1 },
    { maxPixels: 0 }, { maxPixels: 8388609 }, { compression: "true" },
  ]) assert.throws(() => new KittyPresenter(opts));
  for (const invalid of [
    { cols: 0, rows: 1 }, { x: -1 }, { y: NaN }, { x: 8190 },
    { rows: 1.5 }, { cols: 1024, rows: 1025 },
  ]) await assert.rejects(p.present(s, { ...box, ...invalid }, screen.write), RangeError);
  s.resize(9, 8);
  await assert.rejects(p.present(s, box, screen.write), /maxPixels/);
  s.resize(8, 8);
  await assert.rejects(p.present(s, box, null), /writer/);
  assert.equal((await p.present(s, box, screen.write)).sent, 0);
  assert.equal(screen.take(), "");
  s.destroy();
  await assert.rejects(p.present(s, box, screen.write), /closed/);
  await p.close(screen.write);
  assert.equal(screen.images.size, 4);
  await q.close(screen.write);
  assert.equal(screen.images.size, 0);
});

test("agent previews reuse their image IDs across updates and release the full 256-tile range", async t => {
  const s = await create(t, 256, 128);
  const screen = new Screen();
  const p = new KittyPresenter({ firstId: 0xffffff00 });
  const large = { cols: 256, rows: 128 };
  const initial = await p.present(s, large, screen.write);
  assert.equal(initial.tiles, 256);
  assert.equal(screen.images.size, 256);
  assert.ok(screen.images.has(0xffffffff));
  screen.take();
  for (let i = 0; i < 100; i++) {
    s.pixel((i * 71) % 256, (i * 41) % 128, 0x031127 + i);
    const update = await p.present(s, large, screen.write);
    assert.equal(update.sent, 1);
    assert.equal(update.deleted, 0);
    assert.equal(screen.images.size, 256);
    assert.equal((await p.present(s, large, screen.write)).bytes, 0);
    screen.take();
  }
  assert.deepEqual(screen.frame(s.width, s.height, large), s.rgb());
  const small = await p.present(s, { cols: 1, rows: 1 }, screen.write);
  assert.equal(small.deleted, 256);
  assert.equal(screen.images.size, 1);
  assert.equal((await p.close(screen.write)).deleted, 1);
  assert.equal(screen.images.size, 0);
});

test("coprime 91 × 29 placement preserves every source pixel and compresses beyond 1 MiB", async t => {
  const s = await create(t, 1, 1);
  s.loadPNG(await readFile(new URL("../../examples/review/desktop.png", import.meta.url)));
  const screen = new Screen(), p = new KittyPresenter({ compression: true });
  const where = { x: 49, y: 5, cols: 91, rows: 29 };
  const first = await p.present(s, where, screen.write);
  assert.equal(first.tiles, 1);
  assert.equal(first.compressed, 1);
  assert.ok(first.bytes < 1_100_000, "unexpected full-frame expansion");
  assert.deepEqual(screen.frame(s.width, s.height, where), s.rgb());
  assert.equal((await p.present(s, where, screen.write)).bytes, 0);
  await p.close(screen.write);
});

test("large strided tiles stream in two passes, serialize writes and retry", async t => {
  // Each tile is 2,400,000 bytes. Over 1 MiB of noise followed by zeros
  // saves bytes but overflows the staging area, exercising the second pass.
  const s = await create(t, 2000, 800);
  const rgb = noise(2000 * 800 * 3);
  rgb.fill(0, 2000 * 400 * 3);
  s.writeRGB(rgb);
  const screen = new Screen(), p = new KittyPresenter({ compression: true });
  const where = { cols: 28, rows: 3 };
  let writes = 0, active = false;
  await assert.rejects(p.present(s, where, async bytes => {
    assert.equal(active, false);
    active = true;
    await new Promise(resolve => setImmediate(resolve));
    active = false;
    if (++writes === 16) throw Error("interrupted stream");
    screen.write(bytes);
  }), /interrupted stream/);
  assert.equal(writes, 16);
  screen.take();
  const retry = await p.present(s, where, screen.write);
  assert.equal(retry.deleted, 1);
  assert.equal(retry.tiles, 2);
  assert.equal(retry.compressed, 2);
  assert.equal(screen.take().length, retry.bytes);
  assert.deepEqual(screen.frame(s.width, s.height, where), rgb);
  s.pixel(1999, 799, 0x999999);
  const changed = await p.present(s, where, screen.write);
  assert.equal(changed.sent, 1);
  assert.equal(changed.compressed, 1);
  assert.deepEqual(screen.frame(s.width, s.height, where), s.rgb());
  await p.close(screen.write);
});

test("letterboxing keeps exact image grids and constrains both aspect error and shrinkage", () => {
  assert.deepEqual(fitKitty(800, 480, 80, 24), { w: 80, h: 24 });
  assert.deepEqual(fitKitty(1600, 960, 80, 24), { w: 80, h: 24 });
  for (const [width, height] of [[1280, 820], [390, 790], [4093, 997], [1, 8000], [1, 1], [8000, 1]]) {
    for (let cols = 1; cols <= 300; cols += 3) for (let rows = 1; rows <= 130; rows += 2) {
      const w = Math.max(1, Math.min(cols, Math.round(2 * rows * width / height)));
      const h = Math.max(1, Math.min(rows, Math.round(cols * height / (2 * width))));
      const next = fitKitty(width, height, cols, rows);
      assert.ok(next.w <= w && next.w >= w * .96 && w - next.w <= 3);
      assert.ok(next.h <= h && next.h >= h * .96 && h - next.h <= 1);
      if (next.w !== w || next.h !== h) {
        assert.ok(width % w !== 0 || height % h !== 0);
        const error = Math.abs(next.w * height / (2 * next.h * width) - 1);
        assert.ok(error <= .015 && error <= Math.abs(w * height / (2 * h * width) - 1) + .005);
      }
    }
  }
});

test("two real review captures stay tiled and responsive across terminal sizes", async t => {
  const desktop = await create(t, 1, 1), mobile = await create(t, 1, 1);
  desktop.loadPNG(await readFile(new URL("../../examples/review/desktop.png", import.meta.url)));
  mobile.loadPNG(await readFile(new URL("../../examples/review/mobile.png", import.meta.url)));
  const deck = await ImageDeck.create({ mode: "kitty", maxWidth: 1280, maxHeight: 960 });
  t.after(() => deck.destroy());
  for (const [cols, rows, left, right] of [
    [120, 33, 88, 28], [140, 36, 74, 24], [190, 38, 112, 36],
  ]) {
    let bytes = 0;
    for (const surface of [desktop, mobile]) {
      const screen = new Screen();
      const panel = surface === desktop ? left : right;
      const x = surface === desktop ? cols - 3 - left - right : cols - 1 - right;
      const { width, height } = surface;
      const { w, h } = fitKitty(width, height, panel, rows - 9);
      const where = { x: x + Math.floor((panel - w) / 2), y: 5 + Math.floor((rows - 9 - h) / 2),
        cols: w, rows: h };
      const show = () => {
        deck.begin();
        assert.ok(deck.draw({ width: cols, height: rows }, "capture",
          { x, y: 5, cols: panel, rows: rows - 9 }));
        return deck.present(screen.write);
      };
      const before = surface.rgb();
      deck.putRGB("capture", width, height, before);
      const initial = await show();
      bytes += initial.bytes;
      assert.ok(initial.sent > 1);
      assert.equal(initial.compressed, initial.sent);
      assert.deepEqual(screen.frame(width, height, where), before);
      assert.equal((await show()).bytes, 0);
      surface.rect(1, 1, 18, 8, { color: 0xa12345 });
      deck.putRGB("capture", width, height, surface.rgb());
      const delta = await show();
      assert.equal(delta.sent, 1);
      assert.ok(delta.bytes < initial.bytes / 2);
      assert.deepEqual(screen.frame(width, height, where), surface.rgb());
      surface.writeRGB(before);
      await deck.close(screen.write);
      assert.equal(screen.images.size, 0);
    }
    assert.ok(bytes < 1_500_000, "review pair unexpectedly expanded at " + cols + "x" + rows);
  }
});

test("raw RGB presenter snapshots before writing and reuses the unchanged baseline", async () => {
  const bytes = new Uint8ClampedArray(noise(128 * 48 * 3)), expected = new Uint8Array(bytes);
  const screen = new Screen(), p = new KittyPresenter();
  try {
    const upload = p.presentRGB(128, 48, bytes, box, screen.write);
    bytes.fill(0);
    assert.ok((await upload).sent > 0);
    assert.deepEqual(screen.frame(128, 48, box), expected);
    screen.take();
    assert.equal((await p.presentRGB(128, 48, expected, box, screen.write)).sent, 0);
    assert.equal(screen.take(), "");
    await assert.rejects(p.presentRGB(1, 1, expected, box, screen.write), /length/);
    await assert.rejects(p.presentRGB(1, 1, [1, 2, 3], box, screen.write), TypeError);
  } finally { await p.close(screen.write); }
});

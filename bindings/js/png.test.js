import test from "node:test";
import assert from "node:assert/strict";
import { deflateSync } from "node:zlib";
import { execFileSync } from "node:child_process";
import { mkdtempSync, existsSync, writeFileSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { PixelSurface } from "tidal-kit/pixels";
import { ImageDeck } from "tidal-kit/attachments";
import { Tidal } from "tidal-kit";
import { pairCaption, resizePrompt, reviewHints } from "./agent-starter.js";

test("review only advertises actions available for this image set and viewport", async t => {
  const ui = await Tidal.create(112, 24);
  t.after(() => ui.destroy());
  const row = state => reviewHints(ui, { files: 0, sidebar: 36, ...state });
  assert.equal(row({}), "Q quit   Z zoom");
  assert.equal(row({ files: 1 }), "Q quit   Z zoom   R reload");
  const pair = { files: 2, pair: true, sidebar: 0, follow: true };
  assert.equal(row(pair), "Q quit   ← → image   C single   Z zoom   F pin   R reload");
  assert.equal(row({ ...pair, pair: false, zoom: true, follow: false }),
    "Q quit   ← → image   C compare   Z restore   F follow   R reload");
  assert.match(row({ history: true }), /↑ ↓ history$/);
  ui.resize(71, 15);
  assert.equal(row({ files: 2, sidebar: 0 }), "Q quit   ← → image   R reload");
  ui.resize(38, 12);
  assert.equal(row({ sidebar: 0 }), "Q quit");
  const raw = execFileSync(process.execPath, [fileURLToPath(new URL("cli.js", import.meta.url)), "review", "--snapshot"]);
  assert.ok(raw.includes("Q quit   Z zoom"));
  for (const term of ["Following", "Pinned", "← → image", "F follow", "R reload", "↑ ↓ history"])
    assert.ok(!raw.includes(term), term);
});

test("an undersized review keeps the whole resize target or just the exit key", async t => {
  const ui = await Tidal.create(37, 1);
  t.after(() => ui.destroy());
  for (let width = 1; width <= 38; width++) {
    for (const height of [1, 2, 11]) {
      ui.resize(width, height);
      const rows = resizePrompt(ui);
      assert.ok(rows.length <= height && rows.every(line => ui.measure(line) <= width));
      assert.match(rows.at(-1), /Q( quit)?$/);
      if (width >= 7 || (width >= 5 && height > 1)) assert.ok(rows[0].includes("38×12"));
      else assert.deepEqual(rows, [width < 6 ? "Q" : "Q quit"]);
    }
  }
});

test("Review keeps whole dimensions in narrow comparison panes", async t => {
  const ui = await Tidal.create(144, 38);
  t.after(() => ui.destroy());
  const caption = cols => pairCaption(ui, cols, true, 2, "mobile.png", "390 × 790");
  assert.equal(caption(30), "▸ 2  mobile.png   390 × 790");
  assert.equal(caption(25), "▸ 2 mobile.png 390×790");
  assert.equal(caption(20), "▸ 2 mobile 390×790");
  const wide = pairCaption(ui, 22, false, 12, "双鯉の縦画面.png", "20 × 15 cells");
  assert.equal(wide, "  12 20×15 cells");
  assert.equal(pairCaption(ui, 22, true, 2, "縦画面.png", "20 × 15 cells"), "▸ 2 縦画面 20×15 cells");
  for (let cols = 20; cols <= 50; cols++) {
    assert.ok(ui.measure(caption(cols)) <= cols);
    assert.match(caption(cols), /390 *× *790$/);
  }
});

// Make independently checksummed test chunks on every supported Node 20+.
function chunk(tag, bytes) {
  const part = Buffer.alloc(12 + bytes.length);
  part.writeUInt32BE(bytes.length);
  part.write(tag, 4, "ascii");
  part.set(bytes, 8);
  let crc = -1;
  for (const byte of part.subarray(4, -4)) {
    crc ^= byte;
    for (let i = 0; i < 8; i++) crc = (crc >>> 1) ^ ((crc & 1) ? 0xedb88320 : 0);
  }
  part.writeUInt32BE(~crc >>> 0, part.length - 4);
  return part;
}

function png(w, h, { depth = 8, color = 0, interlace = 0, extra, data } = {}) {
  const hdr = Buffer.alloc(13);
  hdr.writeUInt32BE(w, 0);
  hdr.writeUInt32BE(h, 4);
  hdr[8] = depth;
  hdr[9] = color;
  hdr[12] = interlace;
  return Buffer.concat([Buffer.from("89504e470d0a1a0a", "hex"), chunk("IHDR", hdr),
    ...(extra ? [extra] : []), ...(data ? [chunk("IDAT", deflateSync(data))] : []),
    chunk("IEND", Buffer.alloc(0))]);
}

function fullPage() {
  const raw = Buffer.alloc(1281 * 9600);
  for (let i = 4800; i < 9600; i++) raw.fill(255, i * 1281 + 1, (i + 1) * 1281);
  return png(1280, 9600, { data: raw });
}

test("PNG export snapshots the whole surface and survives output reuse and destruction", async t => {
  const s = await PixelSurface.create(73, 29);
  t.after(() => s.destroy());
  s.gradient(0, 0, 73, 29, { top: 0x102542, bottom: 0x2f4678 });
  s.text(4, 3, "Sea", { bold: true });
  const original = s.rgb();
  let png;
  s.clip(2, 2, 1, 1, p => { png = p.encodePNG(); });
  assert.ok(png instanceof Uint8Array);
  assert.deepEqual([...png.subarray(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);
  assert.deepEqual([...png.subarray(24, 29)], [8, 2, 0, 0, 0]); // RGB8, non-interlaced
  assert.deepEqual(s.rgb(), original);
  const next = s.clear(0xaa1122).encodePNG();
  s.kitty(42, 5, 3);
  s.resize(1, 1);
  s.loadPNGExact(next);
  assert.equal(s.colorAt(72, 28), 0xaa1122);
  s.destroy();
  assert.throws(() => s.encodePNG(), /closed/);
  const copy = await PixelSurface.create(1, 1);
  t.after(() => copy.destroy());
  copy.loadPNGExact(png);
  assert.deepEqual([copy.width, copy.height], [73, 29]);
  assert.deepEqual(copy.rgb(), original);
});

test("PNG export reacquires Wasm memory and reports encoder failures and older modules", async t => {
  const instantiate = WebAssembly.instantiate;
  let mode = "grow";
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: {
      ...api,
      tidal_pixels_encode_png: mode === "legacy" ? undefined : ctx => {
        if (mode === "fail") return 0;
        const len = api.tidal_pixels_encode_png(ctx);
        api.memory.grow(1);
        return len;
      },
      tidal_pixels_output: ctx => mode === "missing" ? 0 : api.tidal_pixels_output(ctx),
    } };
  });
  const s = await PixelSurface.create(1, 1);
  t.after(() => s.destroy());
  const png = s.clear(0x503711).encodePNG();
  mode = "fail";
  assert.throws(() => s.encodePNG(), /Could not encode PNG/);
  mode = "missing";
  assert.throws(() => s.encodePNG(), /Missing PNG/);
  mode = "legacy";
  const old = await PixelSurface.create(1, 1);
  t.after(() => old.destroy());
  assert.throws(() => old.encodePNG(), /matching pixel.wasm/);
  assert.equal(old.loadPNGExact(png).colorAt(0, 0), 0x503711);
  assert.ok(old.kitty(1, 1, 1).length);
});

test("full-page thumbnail opt-in preserves the page bottom, aspect ratio and old ABI", async t => {
  const page = fullPage();
  const s = await PixelSurface.create(1, 1);
  t.after(() => s.destroy());
  s.clear(0xaa1234);
  assert.throws(() => s.loadPNG(page), /1280×9600.*8192.*allowTall/);
  assert.throws(() => s.loadPNGExact(page), /1280×9600.*original size/);
  assert.throws(() => s.loadPNG(page, { allowTall: 1 }), /boolean/);
  assert.throws(() => s.loadPNG(page, { allowTall: true, maxHeight: 8193 }), /height/);
  assert.throws(() => s.loadPNG(page, { allowTall: true, maxHeight: 8192 }), /pixels/);
  assert.deepEqual([...s.rgb()], [170, 18, 52]);
  const padded = Buffer.concat([Buffer.alloc(7), page]);
  s.loadPNG(padded.subarray(7), { allowTall: true });
  assert.deepEqual([s.width, s.height], [128, 960]);
  const rgb = s.rgb();
  assert.ok(rgb.subarray(0, rgb.length / 2).every(v => v === 0));
  assert.ok(rgb.subarray(rgb.length / 2).every(v => v === 255));

  const wasm = readFileSync(new URL("./pixel.wasm", import.meta.url));
  const { instance: { exports: abi } } = await WebAssembly.instantiate(wasm);
  const ctx = abi.tidal_pixels_create(2, 1);
  try {
    const ptr = abi.tidal_pixels_input(ctx, page.length);
    new Uint8Array(abi.memory.buffer, ptr, page.length).set(page);
    const args = [ctx, ptr, page.length, 1, 1, 0];
    assert.equal(abi.tidal_pixels_load_png(...args), 0);
    assert.equal(abi.tidal_pixels_load_png_status(...args, 0), 4);
    assert.equal(abi.tidal_pixels_load_png_status(...args, 2), 1);
    assert.equal(abi.tidal_pixels_width(ctx), 2);
    assert.equal(abi.tidal_pixels_load_png_status(...args, 1), 0);
    assert.equal(abi.tidal_pixels_width(ctx), 1);
    assert.equal(new Uint8Array(abi.memory.buffer, abi.tidal_pixels_data(ctx), 1)[0], 128);
  } finally { abi.tidal_pixels_destroy(ctx); }
});

test("PNG errors identify checked dimensions and unsupported features transactionally", async t => {
  const s = await PixelSurface.create(1, 1);
  t.after(() => s.destroy());
  s.clear(0x010203);
  for (const [input, expected] of [
    [png(8193, 1), /8193×1.*8192 px width/],
    [png(1, 32769), /1×32769.*32768 px height/],
    [png(1280, 14000), /1280×14000.*16,777,216 pixels/],
    [png(0xffffffff, 0xffffffff), /width/],
    [png(12, 34, { depth: 16 }), /12×34.*16-bit/],
    [png(12, 34, { color: 5 }), /12×34.*color type 5/],
    [png(12, 34, { interlace: 1 }), /12×34.*interlacing/],
    [png(12, 34, { extra: chunk("acTL", Buffer.alloc(8)) }), /12×34.*APNG/],
    [png(12, 34, { extra: chunk("XXYY", Buffer.alloc(0)) }), /12×34.*critical chunk/],
    [Buffer.alloc(16 * 1024 * 1024 + 1), /16 MiB/],
    [Buffer.alloc(1), /Invalid PNG/],
  ]) {
    assert.throws(() => s.loadPNG(input, { allowTall: true }), expected);
    assert.deepEqual([...s.rgb()], [1, 2, 3]);
  }
  const corrupt = png(1280, 14000);
  corrupt[30] ^= 1;
  assert.throws(() => s.loadPNG(corrupt, { allowTall: true }), /^Error: Invalid PNG data$/);
});

test("worker applies deck limits, recovers from error and reuses a tall thumbnail", async t => {
  await assert.rejects(ImageDeck.create({ allowTall: "true" }), /allowTall/);
  const small = await ImageDeck.create({ mode: "cells" });
  const deck = await ImageDeck.create({ mode: "cells", allowTall: true, maxWidth: 32, maxHeight: 80 });
  t.after(() => Promise.all([small.destroy(), deck.destroy()]));
  const page = png(2, 9600, { data: Buffer.alloc(3 * 9600) });
  await assert.rejects(small.loadPNG("shot", page), /2×9600.*allowTall/);
  await assert.rejects(deck.loadPNG("shot", png(1280, 14000)), /1280×14000.*pixels/);
  assert.ok(await deck.loadPNG("shot", page));
  assert.deepEqual(deck.info("shot"), { width: 1, height: 80, bytes: 240 });
  assert.ok(await deck.loadPNG("shot", page));
  assert.equal(deck.stats.reused, 1);
});

test("Review snapshot and HTML accept 1280×9600 and reject an oversized capture by slot", () => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-full-page-"));
  const cli = fileURLToPath(new URL("./cli.js", import.meta.url));
  const run = (...args) => execFileSync(process.execPath, [cli, "review", ...args], {
    encoding: "utf8", stdio: ["ignore", "pipe", "pipe"],
  });
  try {
    const image = join(scratch, "page.png"), out = join(scratch, "page.html");
    const page = fullPage();
    writeFileSync(image, page);
    assert.match(run("--snapshot", image), /PNG 1280 × 9600/);
    run("--html", out, image);
    const review = readFileSync(out, "utf8");
    assert.ok(review.includes('data-w="1280" data-h="9600"'));
    assert.match(review, /幅に合わせる/);
    assert.ok(review.includes("data:image/png;base64," + page.toString("base64")));
    const bad = join(scratch, "oversize.png"), failed = join(scratch, "failed.html");
    writeFileSync(bad, png(1280, 14000));
    for (const args of [["--snapshot"], ["--html", failed]]) {
      assert.throws(() => run(...args, image, bad), /Image 2.*PNG 1280×14000.*16,777,216 pixels/);
      assert.ok(!existsSync(failed));
    }
  } finally { rmSync(scratch, { recursive: true, force: true }); }
});

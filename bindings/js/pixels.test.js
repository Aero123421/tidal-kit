import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { Tidal } from "./index.js";
import { Gradient, ImageViewport, KittyPresenter, PixelSurface, PixelTrace, Transform, VectorPath } from "./pixels.js";

async function surface(t, w = 96, h = 48) {
  const ui = await PixelSurface.create(w, h);
  t.after(() => ui.destroy());
  return ui;
}

test("pixel module validates sizes, owns snapshots and survives a rejected resize", async t => {
  await assert.rejects(PixelSurface.create(8193, 1), RangeError);
  await assert.rejects(PixelSurface.create(4096, 2049), RangeError);
  await assert.rejects(PixelSurface.create(1, 1,
    await readFile(new URL("./tidal.wasm", import.meta.url))), /Pixels ABI/);
  const ui = await surface(t, 2, 1);
  assert.deepEqual([...ui.rgb()], [0, 0, 0, 0, 0, 0]);
  const bytes = new Uint8Array([4, 6, 8, 9, 10, 11]);
  ui.writeRGB(bytes);
  const frame = ui.rgb();
  bytes.fill(0);
  assert.equal(ui.colorAt(1, 0), 0x090a0b);
  for (const x of [1.5, -1, 2, NaN, 2 ** 32]) assert.throws(() => ui.colorAt(x, 0), RangeError);
  assert.throws(() => ui.colorAt(0, 1), RangeError);
  assert.deepEqual([...ui.rgb()], [4, 6, 8, 9, 10, 11]);
  assert.throws(() => ui.writeRGB(bytes.slice(1)), RangeError);
  assert.throws(() => ui.resize(0, 2), RangeError);
  ui.resize(2, 1);
  assert.deepEqual(ui.rgb(), frame);
  ui.resize(1, 2);
  assert.deepEqual(ui.rgb(), bytes);
  assert.equal(ui.colorAt(0, 1), 0);
  assert.throws(() => ui.colorAt(1, 0), RangeError);
  ui.destroy();
  ui.destroy();
  assert.deepEqual([...frame], [4, 6, 8, 9, 10, 11]);
  assert.throws(() => ui.rgb(), /closed/);
  assert.throws(() => ui.colorAt(0, 0), /closed/);
  assert.throws(() => ui.clear(), /closed/);
  assert.throws(() => ui.measure("wow"), /closed/);
});

test("nested clips use absolute positions, unwind after errors and bound recursion", async t => {
  const ui = await surface(t, 4, 1);
  ui.clear(0x012345);
  assert.throws(() => ui.clip(1, 0, 3, 1, panel => {
    panel.clip(0, 0, 2, 1, box => box.clear(0xfedcba));
    assert.throws(() => panel.resize(1, 1), /clip/);
    assert.throws(() => panel.destroy(), /clip/);
    assert.throws(() => panel.writeRGB(new Uint8Array(12)), /clip/);
    throw Error("paint failure");
  }), /paint failure/);
  ui.pixel(0, 0, 0xffffff);
  assert.deepEqual([...ui.rgb()], [255, 255, 255, 254, 220, 186, 1, 35, 69, 1, 35, 69]);
  const recurse = c => c.clip(0, 0, 1, 1, recurse);
  assert.throws(() => recurse(ui), /depth/);
  ui.resize(2, 2);
  assert.throws(() => ui.clip(0, 0, 2, 2, async () => {}), /synchronous/);
});

test("glass, glow, geometry, font metrics and compositing work together", async t => {
  const ui = await surface(t);
  const layer = await surface(t, 8, 8);
  ui.gradient(0, 0, 96, 48, { top: 0x111222, bottom: 0x222233 })
    .glow(24, 20, 26, { color: 0x60fed0 })
    .circle(46, 25, 14, { color: 0xe159a9 })
    .shadow(14, 8, 60, 34, { radius: 6 })
    .line(4, 4, 92, 44, { thickness: 1.5 });
  const original = ui.rgb();
  ui.glass(14, 8, 60, 34, { blur: 5, opacity: 0 });
  assert.notDeepEqual(ui.rgb(), original);
  ui.rect(15, 10, 40, 4, { color: 0x33ccff, opacity: 0.4 })
    .border(14, 8, 60, 34, { radius: 6 });
  const style = { bold: true, size: 14.5, tracking: 0.5 };
  const before = ui.rgb();
  const advance = ui.measure("Tidal", style);
  assert.ok(advance > 20);
  assert.equal(ui.text(16, 14, "Tidal", style), advance);
  assert.notDeepEqual(ui.rgb(), before);
  assert.ok(ui.measure("WWW") > ui.measure("iii"));
  layer.clear(0x6699cc);
  ui.composite(layer, 85, 4, 8, 8);
  const i = 3 * (6 * 96 + 88);
  assert.deepEqual([...ui.rgb().slice(i, i + 3)], [102, 153, 204]);
  layer.composite(layer, 0, 0, 8, 8);
  assert.deepEqual([...layer.rgb().slice(0, 3)], [102, 153, 204]);
});

// One TKA1 mask for 海 at size 16. Advance 8.25, offset (-1, 2).
function labelAtlas() {
  return Uint8Array.of(
    0x54, 0x4b, 0x41, 0x31, 0, 0, 1, 0,
    0x77, 0x6d, 0, 0, 28, 0, 0, 0, 3, 0, 2, 0, 255, 255, 2, 0, 16, 2, 16, 0,
    255, 128, 0, 0, 64, 255);
}

test("a surface copies its own atlas and uses it consistently across resizes and layers", async t => {
  const p = await surface(t, 8, 8);
  const builtin = p.metrics("海");
  assert.equal(builtin.missing, 1);
  const original = p.clear(0x123456).rgb();
  const bytes = Buffer.alloc(40).subarray(3, 37);
  bytes.set(labelAtlas());
  assert.equal(p.setAtlas(bytes), p);
  bytes.fill(0);
  assert.deepEqual(p.rgb(), original);
  const layer = p.layer(8, 8);
  t.after(() => layer.destroy());
  assert.deepEqual(layer.metrics("海"), builtin);
  const metrics = p.metrics("海");
  assert.ok(Object.isFrozen(metrics));
  assert.deepEqual(metrics, {
    advance: 8.25, baseline: Math.fround(16 * 0.864), left: -1, top: 2, right: 2, bottom: 4,
    fallback: 1, missing: 0,
  });
  assert.deepEqual(p.metrics("海", { bold: true }), metrics);
  assert.deepEqual(p.metrics("海", { size: 16.5 }), layer.metrics("海", { size: 16.5 }));
  p.resize(64, 32);
  assert.equal(p.measure("海"), metrics.advance);
  assert.equal(p.text(1, 0, "海"), metrics.advance);
  assert.equal(p.colorAt(0, 2), 0xffffff);
  assert.equal(p.colorAt(2, 2), 0);
  assert.equal(p.colorAt(2, 3), 0xffffff);
  const style = { bold: true, tracking: 0.5 };
  const mixed = p.metrics("A海月", style);
  assert.equal(mixed.fallback, 1);
  assert.equal(mixed.missing, 1);
  assert.equal(p.measure("A海月", style), mixed.advance);
  assert.equal(p.text(2, 0, "A海月", style), mixed.advance);
  const painted = p.rgb();
  assert.equal(p.clearAtlas(), p);
  assert.deepEqual(p.rgb(), painted);
  assert.deepEqual(p.metrics("海"), builtin);
  assert.equal(p.measure("海"), builtin.advance);
  assert.equal(metrics.advance, 8.25);
});

test("failed atlas replacements preserve the previous font and metrics validate input", async t => {
  const p = await surface(t);
  p.setAtlas(labelAtlas());
  for (const invalid of [null, undefined, [], new Uint16Array(17), Object.create(Uint8Array.prototype)])
    assert.throws(() => p.setAtlas(invalid), TypeError);
  for (const n of [0, 16 * 1024 * 1024 + 1])
    assert.throws(() => p.setAtlas(new Uint8Array(n)), RangeError);
  assert.throws(() => p.setAtlas(labelAtlas().subarray(0, 33)), /atlas/);
  assert.equal(p.measure("海"), 8.25);
  assert.equal(p.metrics("海海", { tracking: -64 }).advance, 0);
  assert.deepEqual(p.metrics(""), {
    advance: 0, baseline: Math.fround(16 * 0.864), left: 0, top: 0, right: 0, bottom: 0,
    fallback: 0, missing: 0,
  });
  assert.throws(() => p.metrics(5), TypeError);
  assert.throws(() => p.metrics("A", { bold: 1 }), TypeError);
  assert.throws(() => p.metrics("A", { size: NaN }), RangeError);
  assert.throws(() => p.metrics("A", { tracking: 65 }), RangeError);
  const full = "海".repeat(1365) + "A";
  assert.equal(p.metrics(full).fallback, 1365);
  for (const op of ["metrics", "measure"]) {
    assert.throws(() => p[op](full + "A"), RangeError);
    assert.throws(() => p[op]("海".repeat(4096)), RangeError);
  }
  p.destroy();
  assert.throws(() => p.metrics("海"), /closed/);
  assert.throws(() => p.setAtlas(labelAtlas()), /closed/);
  assert.throws(() => p.clearAtlas(), /closed/);
});

test("text metrics handle unaligned staging and memory growth, older modules still measure", async t => {
  const instantiate = WebAssembly.instantiate;
  let legacy = false;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: {
      ...api,
      tidal_pixels_input: (ctx, n) => api.tidal_pixels_input(ctx, n + 1) + 1,
      tidal_pixels_set_atlas: legacy ? undefined : api.tidal_pixels_set_atlas,
      tidal_pixels_metrics: legacy ? undefined : (...args) => {
        assert.equal(args.at(-1) % 4, 0);
        const status = api.tidal_pixels_metrics(...args);
        api.memory.grow(1);
        return status;
      },
    } };
  });
  const p = await surface(t);
  const full = "海".repeat(1365) + "A";
  assert.equal(p.setAtlas(labelAtlas()).metrics(full).fallback, 1365);
  legacy = true;
  const old = await surface(t);
  assert.equal(old.measure("Tidal"), old.text(0, 0, "Tidal"));
  assert.throws(() => old.metrics("Tidal"), /matching pixel.wasm/);
  assert.throws(() => old.setAtlas(labelAtlas()), /matching pixel.wasm/);
  assert.throws(() => old.clearAtlas(), /matching pixel.wasm/);
});

test("invalid inputs are rejected before touching pixels", async t => {
  const ui = await surface(t);
  const before = ui.rgb();
  for (const invalid of [
    () => ui.glow(0, 0, Infinity), () => ui.clear(-1),
    () => ui.rect(0, 0, -1, 2), () => ui.measure("A", { size: 400 }),
    () => ui.text(0, 0, "海".repeat(1366)), () => ui.pixel(2, 3, 0xffffff, 1.1),
    () => ui.line(0, 0, 1, NaN), () => ui.glass(0, 0, 10, 10, { blur: 2.5 }),
    () => ui.kitty(0, 1, 1), () => ui.removeKitty(2 ** 32),
    () => ui.text(0, 0, "A", { tracking: -100 }),
  ]) assert.throws(invalid, RangeError);
  assert.deepEqual(ui.rgb(), before);
});

test("blit writes opaque RGBA and reuses storage until resize", async t => {
  const ui = await surface(t, 2, 1);
  let creations = 0, recorded;
  const context = {
    createImageData(w, h) {
      creations++;
      return { data: new Uint8ClampedArray(4 * w * h) };
    },
    putImageData(image, x, y) { recorded = [x, y, ...image.data]; },
  };
  ui.clear(0x123456).pixel(1, 0, 0x123abc).blit(context, -3, 4);
  assert.deepEqual(recorded, [-3, 4, 0x12, 0x34, 0x56, 255, 0x12, 0x3a, 0xbc, 255]);
  ui.blit(context);
  assert.equal(creations, 1);
  ui.resize(1, 1);
  ui.blit(context);
  assert.equal(creations, 2);
});

test("Kitty encodes RGB24 across multiple chunks, independently owned through resize", async t => {
  const ui = await surface(t, 257, 18);
  ui.gradient(0, 0, 257, 18, { top: 0xabc123, bottom: 0x871233 });
  const expected = ui.rgb();
  const frame = ui.kitty(412, 10, 9);
  const deletion = ui.removeKitty(412);
  ui.resize(1, 1);
  assert.match(new TextDecoder().decode(deletion), /a=d,d=I,i=412,q=2/);
  const bytes = new TextDecoder().decode(frame);
  assert.ok(bytes.startsWith("\x1b_Ga=T,f=24,s=257,v=18,i=412,c=10,r=9,C=1,"));
  const chunks = bytes.split("\x1b\\").filter(Boolean);
  assert.ok(chunks.length > 1);
  const data = chunks.map((chunk, i) => {
    const [params, payload] = chunk.split(";");
    assert.ok(params.endsWith(i === chunks.length - 1 ? "m=0" : "m=1"));
    assert.ok(payload.length <= 4096);
    return Buffer.from(payload, "base64");
  });
  assert.deepEqual(new Uint8Array(Buffer.concat(data)), expected);
});

test("drawTo composes pixels with native text and preserves zero-cost idle diffs", async t => {
  const ui = await surface(t, 2, 2);
  const target = await Tidal.create(10, 2);
  t.after(() => target.destroy());
  ui.clear(0x00ff00).pixel(0, 0, 0xff0000);
  const draw = () => {
    target.clear();
    ui.drawTo(target, { width: 2, height: 1 });
    target.text(3, 0, "海風");
  };
  draw();
  const s = new TextDecoder().decode(target.render());
  assert.ok(s.includes("38;2;255;0;0;48;2;0;255;0m▀"));
  assert.ok(s.includes("海風"));
  draw();
  assert.equal(target.render().length, 0);
});

test("host rasterized masks support partial coverage, offsets and clips", async t => {
  const ui = await surface(t, 3, 1);
  const mask = new Uint8ClampedArray([0, 255, 128, 255]);
  ui.clip(0, 0, 2, 1, c => c.mask(mask, 4, 1, -1, 0, { color: 0xff0000 }));
  assert.deepEqual([...ui.rgb()], [255, 0, 0, 128, 0, 0, 0, 0, 0]);
  assert.throws(() => ui.mask(mask, 4, 2, 0, 0), RangeError);
});

test("monochrome uses density glyphs with the same luma weights as Zig", async t => {
  const s = await surface(t, 2, 2);
  const ui = await Tidal.create(2, 1);
  t.after(() => ui.destroy());
  ui.setMode("mono");
  s.clear(0).pixel(1, 0, 0xffffff).pixel(1, 1, 0xffffff).drawTo(ui, { monochrome: true });
  assert.match(new TextDecoder().decode(ui.render()), / @/);
  assert.throws(() => s.drawTo(ui, { monochrome: "yes" }), TypeError);
});

test("drawTo uses quadrants on request, automatically switching to monochrome", async t => {
  const s = await surface(t, 2, 2);
  const ui = await Tidal.create(2, 1);
  t.after(() => ui.destroy());
  s.clear().pixel(0, 0, 0xffffff).pixel(1, 1, 0xffffff);
  assert.equal(s.drawTo(ui, { width: 1, fit: "stretch", mode: "quadrants" }), s);
  assert.equal(ui.snapshot(), "▚ ");
  ui.setMode("mono");
  s.clear().pixel(1, 0, 0xffffff).pixel(1, 1, 0xffffff).drawTo(ui);
  assert.equal(ui.snapshot(), " @");
  assert.throws(() => s.drawTo(ui, { mode: "sixel" }), RangeError);
});

test("custom pixel hosts retain half blocks and ASCII without receiving private RGB bytes", async t => {
  const s = await surface(t, 2, 2);
  const output = [];
  const ui = {
    width: 2, height: 1,
    fill(x, y, width, height, ch, { fg, bg }) { output.push([ch, width, fg, bg]); },
    text(x, y, line) { output.push(line); },
    drawRGB() { assert.fail("only Tidal can borrow pixel views"); },
  };
  s.clear(0xffffff).drawTo(ui).drawTo(ui, { mode: "mono" });
  assert.deepEqual(output, [["▀", 2, 0xffffff, 0xffffff], "@@"]);
  assert.throws(() => s.drawTo(ui, { mode: "quadrants" }), /drawRGB/);
  assert.throws(() => s.clip(0, 0, 1, 1, async () => { throw Error("async"); }), /synchronous/);
});

test("custom hosts fit the clipped rectangle like Wasm, including one-sample axes", async t => {
  const image = await surface(t, 2, 2);
  const native = await Tidal.create(6, 4);
  const fallback = await Tidal.create(6, 4);
  t.after(() => { native.destroy(); fallback.destroy(); });
  const host = {
    width: fallback.width, height: fallback.height,
    fill: fallback.fill.bind(fallback),
    // Use the native monochrome ink so we can compare complete ANSI frames.
    text(x, y, line) { fallback.text(x, y, line, { fg: 0xffffff, bg: 0 }); },
  };
  image.clear(0xffffff).drawTo(host, { x: 5, y: 3, width: 4, height: 1, mode: "mono" });
  assert.ok(fallback.snapshot().endsWith("="));
  fallback.clear();

  for (const [w, h] of [[2, 2], [7, 5], [31, 1], [1, 31]]) {
    image.resize(w, h);
    image.writeRGB(Uint8Array.from({ length: w * h * 3 }, (_, i) => i * 53));
    for (const fit of ["contain", "cover", "stretch"]) {
      for (const mode of ["mono", "half"]) {
        const options = { x: 2, y: 1, width: 9, height: 8, fit, mode, background: 0x344958 };
        native.clear();
        fallback.clear();
        image.drawTo(native, options).drawTo(host, options);
        assert.deepEqual(fallback.render(), native.render(), `${w}x${h} ${fit} ${mode}`);
      }
    }
  }
});

test("standalone transforms use the same point, vector and inverse precision as paths", () => {
  const m = new Transform(0, -2, 4, 0, 7, -3);
  assert.deepEqual(m.point(3, 2), { x: 15, y: -9 });
  assert.deepEqual(m.vector(3, 2), { x: 8, y: -6 });
  assert.deepEqual(m.inverse().point(15, -9), { x: 3, y: 2 });
  assert.deepEqual(m.inverse().vector(8, -6), { x: 3, y: 2 });
  const cancel = new Transform(1000.5, 0, -1000);
  assert.equal(cancel.point(100.3, 100.3).x, 50.15625);
  assert.equal(cancel.vector(100.3, 100.3).x, Math.fround(50.15));
  assert.equal(new Transform().scale(2 ** -20).inverse().a, 1048576);
  assert.throws(() => m.point(NaN, 1), RangeError);
  assert.throws(() => m.vector(1, Infinity), RangeError);
  assert.throws(() => m.point(0, 262144), RangeError);
  assert.throws(() => m.vector(0, 262145), RangeError);
  assert.throws(() => new Transform().scale(2 ** -21).inverse(), RangeError);
  assert.throws(() => new Transform(1, 1, 1, 1 + 2 ** -30).inverse(), /Singular/);
  // Distinct f32 inputs whose inverse rounds both pairs of coefficients to equal magnitudes.
  assert.throws(() => new Transform(17, 17, 9, 9 + 2 ** -20).inverse(), /rank/);
});

test("bounds and nearest use device geometry, explicit closing edges and stable ties", async t => {
  const p = await surface(t);
  const move = p.path([["move", 100, 100]]);
  assert.equal(move.bounds({ thickness: 1 }), null);
  assert.equal(move.nearest(0, 0), null);
  const commands = [["move", 0, 0], ["line", 2, 0], ["line", 2, 2]];
  const transform = new Transform(2, 0, 0, 1, -1, 3);
  const open = p.path(commands);
  assert.deepEqual(open.nearest(1, 4, { transform }), { x: 1, y: 3, distance: 1, segment: 0, t: 0.5 });
  const closed = p.path([...commands, ["close"], ["move", 4, -1], ["line", 4, -1]]);
  const bounds = closed.bounds({ transform, thickness: 1.5 });
  assert.deepEqual([bounds.minX, bounds.minY, bounds.maxX, bounds.maxY], [-1.75, 1.25, 7.75, 5.75]);
  assert.equal(closed.bounds().contains(4, -1), true);
  assert.equal(closed.nearest(3, 3, { transform }).segment, 0);
  assert.deepEqual(closed.nearest(7, 1, { transform }), { x: 7, y: 2, distance: 1, t: 0, segment: 3 });
  p.clip(20, 20, 4, 4, () => {
    const hit = closed.nearest(0, 4, { transform });
    assert.equal(hit.segment, 2);
    assert.equal(hit.t, 0.7);
    assert.ok(Math.abs(hit.distance - Math.sqrt(0.2)) < 1e-14);
    assert.equal(hit.x, Math.fround(0.2));
    assert.equal(hit.y, Math.fround(3.6));
  });
  p.destroy();
  assert.equal(bounds.contains(-1.75, 5.75), true);
  assert.equal(bounds.contains(7.751, 3), false);
  assert.throws(() => closed.nearest(1, 2), /closed/);
});

test("reusable paths share geometry between transformed fills, strokes and hit tests", async t => {
  const p = await surface(t, 48, 32);
  const commands = [
    ["move", 3, 3], ["line", 17, 3], ["quadratic", 23, 4, 19, 13],
    ["cubic", 17, 18, 2, 19, 3, 3], ["close"],
    ["move", 7, 7], ["line", 11, 7], ["line", 11, 10], ["line", 7, 10], ["close"],
  ];
  const path = p.path(commands, { tolerance: 0.125 });
  commands[0][1] = 100;
  const scale = new Transform().scale(1.5, 1.25);
  const transform = scale.translate(4, 2);
  assert.deepEqual(transform, new Transform(1.5, 0, 0, 1.25, 4, 2));
  assert.equal(scale.tx, 0);
  assert.equal(path.contains(17, 12, { transform }), false);
  assert.equal(path.contains(17, 12, { transform, rule: "nonzero" }), true);
  assert.equal(path.containsStroke(9, 6, { transform, thickness: 1.75 }), true);
  const fill = { transform, rule: "evenodd", color: 0x64ced3, opacity: 178 / 255 };
  const stroke = { transform, thickness: 1.75, color: 0xffdf97, opacity: 211 / 255 };
  const pixel = (x, y) => [...p.rgb().subarray(3 * (48 * y + x), 3 * (48 * y + x + 1))];
  p.clear(0x172330).fillPath(path, fill);
  assert.deepEqual(pixel(17, 12), [23, 35, 48]);
  const inner = pixel(12, 9);
  assert.ok(inner[0] > 23 && inner[0] < 100 && inner[2] > 48 && inner[2] < 211);
  p.strokePath(path, stroke);
  assert.ok(pixel(10, 5)[0] > 100);
  const rendered = p.rgb();
  p.clear(0x172330).clip(10, 8, 5, 5, panel => {
    panel.fillPath(path, fill).strokePath(path, stroke);
    assert.equal(path.containsStroke(9, 6, stroke), true);
  });
  assert.deepEqual(pixel(10, 5), [23, 35, 48]);
  assert.deepEqual(pixel(12, 9), inner);
  p.resize(256, 256);
  p.measure("input staging");
  p.resize(48, 32);
  p.clear(0x172330).fillPath(path, fill).strokePath(path, stroke);
  assert.deepEqual(p.rgb(), rendered);
});

test("open paths close only for fill, round strokes keep device width after rotation", async t => {
  const p = await surface(t);
  const path = p.path([["move", 0, 0], ["line", 8, 0], ["line", 8, 8]]);
  assert.equal(path.contains(6, 3), true);
  assert.equal(path.containsStroke(4, 4), false);
  const transform = new Transform().scale(2).rotate(Math.PI / 2).followedBy(new Transform().translate(20, 8));
  const stroke = { transform, thickness: 2 };
  assert.equal(path.containsStroke(20, 7.25, stroke), true);
  assert.equal(path.containsStroke(21.5, 15, stroke), false);
  assert.equal(path.contains(14, 20, { transform }), true);
  p.strokePath(path, stroke);
  const frame = p.rgb();
  assert.equal(frame[3 * (p.width * 15 + 20)], 255);
  assert.equal(frame[3 * (p.width * 15 + 21)], 0);
});

test("elliptical arcs start contours and share transformed geometry for gradients and hits", async t => {
  const p = await surface(t, 40, 32);
  const ring = p.path([
    ["arc", 8, 8, 6, 4, 0, 2 * Math.PI], ["close"],
    ["arc", 8, 8, 2, 1.5, 0, -2 * Math.PI], ["close"],
  ]);
  const transform = new Transform().scale(2).translate(4, 3);
  const gradient = new Gradient({
    from: [0, 0], to: [40, 0], stops: [{ offset: 0, color: 0x00ffff }, { offset: 1, color: 0xffffff }],
  });
  const paint = { gradient, transform, rule: "nonzero" };
  const b = ring.bounds({ transform });
  assert.deepEqual([b.minX, b.minY, b.maxX, b.maxY], [8, 11, 32, 27]);
  assert.equal(ring.nearest(20, 11, { transform }).distance, 0);
  assert.equal(ring.contains(20, 19, paint), false);
  assert.equal(ring.contains(27, 19, paint), true);
  p.fillPath(ring, paint);
  assert.equal(p.colorAt(20, 19), 0);
  assert.equal(p.colorAt(27, 19), p.sampleGradient(gradient, 27.5, 19.5).color);
});

test("arc sweeps run clockwise, connect open contours and honor zero sweep", async t => {
  const p = await surface(t);
  const half = p.path([["arc", 24, 24, 18, 18, Math.PI, Math.PI]]);
  assert.equal(half.containsStroke(24, 6), true);
  assert.equal(half.containsStroke(24, 42), false);
  assert.equal(half.containsStroke(24, 24), false);
  const link = p.path([["move", 0, 8], ["arc", 8, 8, 4, 2, 0, 0]]);
  assert.equal(link.containsStroke(6, 8), true);
  assert.equal(link.bounds().maxX, 12);
  assert.equal(p.path([["arc", 8, 8, 4, 2, 0, 0]]).bounds(), null);
  for (const [rx, ry, sweep] of [[0, 1, 1], [2, -1, 1], [1e-100, 1, 1], [1, 1, 6.3], [1, 1, -6.3]])
    assert.throws(() => p.path([["arc", 2, 2, rx, ry, 0, sweep]]), RangeError);
  assert.throws(() => p.path([["arc", 1, 2, 3, 4, 5]]), TypeError);
  assert.throws(() => p.path([["arc", 1048576, 0, 1, 1, 0, 1]]), /compile path/);
});

test("path validation and surface ownership prevent stale or foreign handles", async t => {
  const p = await surface(t), other = await surface(t);
  const commands = [["move", 10, 0], ["line", 10, 10], ["line", 0, 10], ["close"]];
  const path = p.path(commands);
  const initial = p.rgb();
  assert.throws(() => new VectorPath(), TypeError);
  for (const bad of [[], Array(1025).fill(commands[0]), [["move", 1]], [["line", 3, 2]],
    [...commands, ["close"]], [...commands, ["line", 3, 4]], [["move", NaN, 0]], [["move", 0, 1048577]],
    [["spline", 0, 0]], [["move", 0, 0], ["cubic", 1e6, 0, 0, 1e6, 1e6, 1e6]],
  ]) assert.throws(() => p.path(bad, { tolerance: 0.001 }));
  for (const tolerance of [0, 0.0009, 4097, Infinity])
    assert.throws(() => p.path(commands, { tolerance }), RangeError);
  for (const thickness of [0, -1, Number.MIN_VALUE, 16385, NaN]) {
    assert.throws(() => path.containsStroke(0, 0, { thickness }), RangeError);
    assert.throws(() => p.strokePath(path, { thickness }), RangeError);
  }
  assert.throws(() => new Transform().rotate(Infinity), RangeError);
  assert.throws(() => path.contains(4, 4, { rule: "bad" }), RangeError);
  assert.throws(() => p.fillPath(path, { transform: {} }), TypeError);
  const overflow = { transform: new Transform().scale(1048576) };
  assert.throws(() => p.fillPath(path, overflow), /rejected/);
  assert.throws(() => path.contains(1, 1, overflow), RangeError);
  assert.throws(() => path.bounds(overflow), RangeError);
  assert.throws(() => path.nearest(0, 0, overflow), RangeError);
  assert.throws(() => path.nearest(1048577, 0), RangeError);
  assert.throws(() => path.bounds({ transform: {} }), TypeError);
  for (const thickness of [-1, 1e-100, NaN, 16385])
    assert.throws(() => path.bounds({ thickness }), RangeError);
  assert.throws(() => other.fillPath(path), /another/);
  assert.deepEqual(p.rgb(), initial);
  path.destroy();
  path.destroy();
  const replacement = p.path(commands);
  assert.throws(() => path.contains(1, 1), /closed/);
  assert.throws(() => path.bounds(), /closed/);
  assert.throws(() => p.strokePath(path), /closed/);
  p.fillPath(replacement);
  p.destroy();
  assert.throws(() => replacement.containsStroke(1, 1), /closed/);
  replacement.destroy();
  assert.throws(() => p.path(commands), /closed/);
});

test("a gradient owns its coordinates and stops and rejects invalid descriptors", () => {
  const from = [1, 0], to = [9, 0];
  const stops = [{ offset: 0, color: 0 }, { offset: 1, color: 0xffffff, opacity: 0.5 }];
  const gradient = new Gradient({ from, to, stops });
  from[0] = 20;
  to[0] = 30;
  stops[0].color = 42;
  stops.pop();
  assert.equal(gradient.kind, "linear");
  assert.equal(gradient.spread, "pad");
  assert.deepEqual(gradient.from, [1, 0]);
  assert.deepEqual(gradient.to, [9, 0]);
  assert.deepEqual(gradient.stops, [{ offset: 0, color: 0, opacity: 1 }, { offset: 1, color: 0xffffff, opacity: 0.5 }]);
  for (const item of [gradient, gradient.from, gradient.to, gradient.stops, ...gradient.stops])
    assert.ok(Object.isFrozen(item));
  const [start, end] = gradient.stops;
  for (const change of [
    { kind: "other" }, { spread: "tile" }, { from: [NaN, 1] }, { to: [1048577, 1] },
    { to: [1 + Number.EPSILON, 0] }, { stops: [start] }, { stops: Array(17).fill(start) },
    { stops: [end, start] }, { stops: [{ ...start, offset: -1 }, end] },
    { stops: [start, { ...end, offset: 1.1 }] }, { stops: [start, { ...end, color: 0x1000000 }] },
    { stops: [start, { ...end, opacity: null }] },
  ]) assert.throws(() => new Gradient({ ...gradient, ...change }), RangeError);
  assert.throws(() => new Gradient({ ...gradient, from: [1] }), TypeError);
  assert.throws(() => new Gradient({ ...gradient, stops: null }), TypeError);
});

test("gradient samples use continuous device coordinates, spread, hard edges and stop opacity", async t => {
  const p = await surface(t, 1, 1);
  const from = [2, 1], to = [10, 1];
  const stops = [
    { offset: 0, color: 0xff0000 },
    { offset: 0.5, color: 0x00ff00 },
    { offset: 0.5, color: 0x0000ff, opacity: 0.5 },
    { offset: 1, color: 0xff0000, opacity: 0 },
  ];
  const sample = (x, y, options) => p.sampleGradient(new Gradient({ from, to, stops, ...options }), x, y);
  assert.deepEqual(sample(-8, 4), { color: 0xff0000, opacity: 1 });
  assert.deepEqual(sample(6, 1), { color: 0x0000ff, opacity: 128 / 255 });
  assert.deepEqual(sample(8, 1), { color: 0x0000ff, opacity: 64 / 255 });
  assert.deepEqual(sample(2, -3, { kind: "radial" }), sample(6, 1));
  assert.deepEqual(sample(2, 5, { kind: "sweep" }), sample(4, 1));
  assert.deepEqual(sample(2, 1, { kind: "sweep" }), sample(2, 1));
  assert.deepEqual(sample(0, 1, { spread: "repeat" }), sample(8, 1));
  assert.deepEqual(sample(0, 1, { spread: "reflect" }), sample(4, 1));
  assert.deepEqual(p.rgb(), new Uint8Array(3));
});

test("gradient rectangles and transformed paths sample the same pixels through a clip", async t => {
  const p = await surface(t, 32, 24), other = await surface(t, 2, 2);
  const gradient = new Gradient({
    from: [0, 0], to: [32, 24],
    stops: Array.from({ length: 16 }, (_, i) => ({ offset: i / 15, color: 0x102030 + i * 0x0a0709 })),
  });
  const box = p.path([["move", 0, 0], ["line", 8, 0], ["line", 8, 8], ["line", 0, 8], ["close"]]);
  const transform = new Transform().scale(2).translate(8, 4);
  assert.equal(p.paintRect(8, 4, 16, 16, { gradient, radius: 6 }), p);
  assert.equal(p.colorAt(8, 4), 0);
  const point = p.sampleGradient(gradient, 17.5, 9.5);
  assert.equal(p.colorAt(17, 9), point.color);
  assert.deepEqual(other.sampleGradient(gradient, 17.5, 9.5), point);
  p.clear().clip(16, 0, 16, 24, ui => ui.fillPath(box, { gradient, transform, rule: "nonzero" }));
  assert.equal(p.colorAt(15, 9), 0);
  assert.equal(p.colorAt(17, 9), point.color);
  p.clear().strokePath(box, { gradient, transform, thickness: 4 });
  assert.equal(p.colorAt(17, 4), p.sampleGradient(gradient, 17.5, 4.5).color);
  assert.equal(p.colorAt(17, 9), 0);
  p.clear().paintRect(0, 0, 32, 24, { gradient, opacity: 0.5 });
  const dim = p.colorAt(17, 9);
  assert.notEqual(dim, point.color);
  p.clear().fillPath(box, { transform, gradient, opacity: 0.5 });
  assert.equal(p.colorAt(17, 9), dim);
  assert.throws(() => p.sampleGradient(gradient, Infinity, 0), RangeError);
  assert.throws(() => p.sampleGradient({ ...gradient }, 0, 0), /Expected a Gradient/);
  assert.throws(() => p.paintRect(0, 0, 1, 1, { gradient, radius: -1 }), RangeError);
  assert.throws(() => p.fillPath(box, { gradient, color: 0 }), /color or gradient/);
  assert.throws(() => p.strokePath(box, { gradient, transform: {} }), TypeError);
  assert.throws(() => other.fillPath(box, { gradient }), /another/);
  assert.throws(() => p.strokePath(box, { get gradient() { box.destroy(); return gradient; } }), /closed/);
  p.destroy();
  assert.throws(() => p.sampleGradient(gradient, 0, 0), /closed/);
});

test("gradient samples survive memory growth and older modules retain solid paths", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: {
      ...api,
      tidal_pixels_sample_gradient(...args) {
        const status = api.tidal_pixels_sample_gradient(...args);
        api.memory.grow(1);
        return status;
      },
    } };
  });
  const p = await surface(t, 8, 8);
  const gradient = new Gradient({
    from: [0, 0], to: [8, 0], stops: [{ offset: 0, color: 0xabcdef }, { offset: 1, color: 0 }],
  });
  assert.deepEqual(p.sampleGradient(gradient, 0, 0), { color: 0xabcdef, opacity: 1 });
  t.mock.restoreAll();
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: {
      ...api, tidal_pixels_sample_gradient: undefined, tidal_pixels_paint_rect: undefined,
      tidal_pixels_fill_gradient: undefined, tidal_pixels_stroke_gradient: undefined,
    } };
  });
  const older = await surface(t, 8, 8);
  const tri = older.path([["move", 0, 0], ["line", 8, 0], ["line", 8, 8]]);
  assert.throws(() => older.sampleGradient(gradient, 0, 0), /matching pixel.wasm/);
  assert.throws(() => older.paintRect(0, 0, 8, 8, { gradient }), /matching pixel.wasm/);
  assert.throws(() => older.fillPath(tri, { gradient }), /matching pixel.wasm/);
  assert.throws(() => older.strokePath(tri, { gradient }), /matching pixel.wasm/);
  older.gradient(0, 0, 8, 8, { top: 0, bottom: 1 }).fillPath(tri);
  assert.equal(older.colorAt(6, 1), 0xffffff);
});

test("path buffers survive memory growth, release once and tolerate older pixel modules", async t => {
  const instantiate = WebAssembly.instantiate;
  let created = 0, released = 0;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: {
      ...api,
      tidal_pixels_input(...args) {
        const ptr = api.tidal_pixels_input(...args);
        api.memory.grow(1);
        return ptr;
      },
      tidal_pixels_path_create(...args) {
        created++;
        const ptr = api.tidal_pixels_path_create(...args);
        api.memory.grow(1);
        return ptr;
      },
      tidal_pixels_path_bounds(...args) {
        const result = api.tidal_pixels_path_bounds(...args);
        api.memory.grow(1);
        return result;
      },
      tidal_pixels_path_destroy(ptr) {
        released++;
        api.tidal_pixels_path_destroy(ptr);
      },
    } };
  });
  const p = await surface(t);
  const commands = [["move", 0, 0], ["line", 10, 0], ["line", 10, 10]];
  const transform = new Transform().translate(20, 5);
  const first = p.path(commands), second = p.path(commands);
  first.destroy();
  for (let i = 0; i < 3; i++) {
    p.fillPath(second, { transform });
    assert.equal(second.contains(26, 7, { transform }), true);
    assert.equal(second.bounds({ transform }).minY, 5);
  }
  assert.equal(created, 2);
  assert.equal(released, 1);
  p.destroy();
  second.destroy();
  assert.equal(released, 2);
  t.mock.restoreAll();
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_pixels_path_bounds: undefined, tidal_pixels_path_nearest: undefined } };
  });
  const previous = (await surface(t)).path(commands);
  assert.equal(previous.contains(6, 2), true);
  assert.throws(() => previous.bounds(), /matching pixel.wasm/);
  assert.throws(() => previous.nearest(0, 0), /matching pixel.wasm/);
  t.mock.restoreAll();
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_pixels_path_create: undefined } };
  });
  const legacy = await surface(t, 1, 1);
  assert.throws(() => legacy.path(commands), /does not support paths/);
  assert.deepEqual([...legacy.clear(0x123456).rgb()], [18, 52, 86]);
});

test("viewport projection, pixel centers, anchored zoom and pan bounds survive resize", async t => {
  const source = await surface(t, 200, 100);
  const view = source.viewport(400, 400);
  assert.ok(view instanceof ImageViewport);
  assert.deepEqual([view.sourceWidth, view.sourceHeight, view.width, view.height], [200, 100, 400, 400]);
  assert.deepEqual([view.centerX, view.centerY, view.zoom, view.scale], [100, 50, 1, 2]);
  assert.deepEqual(view.pixelAt(0, 100), { x: 0, y: 0 });
  assert.deepEqual(view.pixelAt(399.5, 299.5), { x: 199, y: 99 });
  for (const [x, y] of [[-1, 100], [2, 99.999], [0, 300], [400, 100]]) assert.equal(view.pixelAt(x, y), null);
  assert.deepEqual(view.project(-1, 0.5), { x: -2, y: 101 });
  assert.deepEqual(view.unproject(-2, 101), { x: -1, y: 0.5 });
  assert.equal(view.resize(300, 150), view);
  const sourcePoint = view.unproject(91.2, 62.5);
  for (const zoom of [1.2, 4, 2.5, 9000, 4]) {
    view.zoomAt(zoom, 91.2, 62.5);
    const display = view.project(sourcePoint.x, sourcePoint.y);
    assert.ok(Math.abs(display.x - 91.2) < 1e-8 && Math.abs(display.y - 62.5) < 1e-8);
    assert.equal(view.zoom, Math.min(zoom, 8192));
  }
  view.moveTo(100, 50).drag(-10000, 10000);
  assert.deepEqual([view.centerX, view.centerY], [175, 12.5]);
  view.resize(1, 65535);
  assert.deepEqual([view.centerX, view.centerY, view.zoom], [175, 50, 4]);
  view.reset();
  assert.deepEqual([view.centerX, view.centerY, view.zoom], [100, 50, 1]);
});

test("layers and independently created destinations draw identical clipped views", async t => {
  const source = await surface(t, 2, 1);
  source.pixel(0, 0, 0xff0000).pixel(1, 0, 0x0000ff);
  const view = source.viewport(4, 4);
  const layer = source.layer(4, 4);
  t.after(() => layer.destroy());
  const other = await surface(t, 4, 4);
  const row = [255, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0, 255];
  const blank = Array(4).fill([1, 2, 3]).flat();
  assert.equal(layer.clear(0x010203).drawView(source, view), layer);
  assert.deepEqual([...layer.rgb()], [...blank, ...row, ...row, ...blank]);
  const expected = layer.clear(0x010203).rgb();
  expected.set([0, 0, 255], 3 * (4 + 1));
  layer.clip(1, 1, 1, 1, dst => dst.drawView(source, view, { x: -1, sampling: "nearest" }));
  assert.deepEqual(layer.rgb(), expected);
  for (const sampling of ["nearest", "linear", "auto"]) {
    for (const dest of [layer, other]) {
      dest.clear(0xaabbcc).drawView(source, view, { sampling, opacity: 0.75 });
    }
    assert.deepEqual(layer.rgb(), other.rgb());
  }
  source.destroy();
  // Shared instance, separate lifetime. The layer can become a new source.
  other.drawView(layer, layer.viewport(4, 4));
  assert.deepEqual(other.rgb(), layer.rgb());
});

test("invalid viewport changes and reentrant option getters cannot corrupt a surface", async t => {
  const source = await surface(t, 8, 5), dest = await surface(t, 8, 5);
  const view = source.viewport(23, 7).zoomAt(5, 6, 2);
  const snapshot = () => [view.width, view.height, view.centerX, view.centerY, view.zoom, view.scale];
  const before = snapshot(), pixels = dest.clear(0x123456).rgb();
  assert.throws(() => new ImageViewport(), /viewport/);
  assert.throws(() => source.layer(8192, 8192), RangeError);
  for (const size of [0, -1, 1.5, 65536, 2 ** 32 + 1]) {
    assert.throws(() => source.viewport(size, 4), RangeError);
    assert.throws(() => view.resize(5, size), RangeError);
  }
  for (const n of [NaN, Infinity, -1048577, 1048577, "4"]) {
    for (const call of [
      () => view.drag(n, 0), () => view.moveTo(1, n), () => view.zoomAt(1, n, 2),
      () => view.zoomAt(n, 0, 0), () => view.pixelAt(n, 1), () => view.project(0, n),
      () => view.unproject(n, 0), () => dest.drawView(source, view, { x: n }),
    ]) assert.throws(call, RangeError);
  }
  assert.deepEqual(snapshot(), before);
  assert.throws(() => source.drawView(source, view), /distinct/);
  assert.throws(() => dest.drawView(source, {}), TypeError);
  assert.throws(() => dest.drawView({}, view), TypeError);
  for (const options of [{ y: 0.5 }, { opacity: 1.1 }, { sampling: "fast" }])
    assert.throws(() => dest.drawView(source, view, options), RangeError);
  assert.throws(() => dest.drawView(source, view, { get x() { source.resize(2, 1); return 0; } }), /dimensions/);
  source.resize(8, 5);
  assert.throws(() => dest.drawView(source, view, { get opacity() { source.destroy(); return 1; } }), /closed/);
  assert.throws(() => view.reset(), /closed/);
  assert.throws(() => view.scale, /closed/);
  assert.throws(() => source.layer(2, 2), /closed/);
  assert.deepEqual(dest.rgb(), pixels);
});

test("viewport transfers survive memory growth and foreign copies are released on failure", async t => {
  const instantiate = WebAssembly.instantiate;
  let made = 0, freed = 0, fail = false, legacy = false, largestInput = 0;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    const grow = op => (...args) => {
      const result = op(...args);
      api.memory.grow(1);
      return result;
    };
    return { exports: {
      ...api,
      tidal_pixels_create(...args) { made++; return api.tidal_pixels_create(...args); },
      tidal_pixels_destroy(ptr) { freed++; api.tidal_pixels_destroy(ptr); },
      tidal_pixels_input: grow((ptr, size) => {
        largestInput = Math.max(largestInput, size);
        return api.tidal_pixels_input(ptr, size);
      }),
      tidal_pixels_view_drag: grow(api.tidal_pixels_view_drag),
      tidal_pixels_view_unproject: grow(api.tidal_pixels_view_unproject),
      tidal_pixels_view_init: legacy ? undefined : grow(api.tidal_pixels_view_init),
      tidal_pixels_draw_view: legacy ? undefined : (...args) => fail ? 0 : api.tidal_pixels_draw_view(...args),
    } };
  });
  const source = await surface(t, 100, 50);
  source.clear(0x123456);
  const layer = source.layer(20, 10);
  t.after(() => layer.destroy());
  const view = source.viewport(20, 10).zoomAt(2, 10, 5).drag(2, -1);
  assert.deepEqual(view.unproject(10, 5), { x: 45, y: 27.5 });
  layer.drawView(source, view).composite(source, 0, 0, 20, 10);
  assert.deepEqual([made, freed, largestInput], [2, 0, 56]);
  assert.deepEqual([...layer.rgb().slice(0, 3)], [18, 52, 86]);
  const other = await surface(t, 20, 10);
  fail = true;
  assert.throws(() => other.drawView(source, view), /rejected/);
  assert.deepEqual([made, freed], [4, 1]);
  fail = false;
  other.drawView(source, view);
  assert.deepEqual([made, freed], [5, 2]);
  assert.deepEqual(other.rgb(), layer.rgb());
  legacy = true;
  const old = await surface(t, 1, 1);
  assert.throws(() => old.viewport(2, 2), /does not support/);
  assert.throws(() => old.drawView(source, view), /does not support/);
  assert.deepEqual([...old.clear(0x123456).rgb()], [18, 52, 86]);
});

test("host callbacks may grow a sibling layer while rendering cells or capturing a frame", async t => {
  const source = await surface(t, 2, 4), sibling = source.layer(1, 1);
  t.after(() => sibling.destroy());
  source.clear(0xffffff);
  const rows = [];
  source.drawTo({
    width: 2, height: 2,
    text(x, y, line) {
      rows.push(line);
      if (!y) sibling.resize(1024, 1024);
    },
  }, { mode: "mono" });
  assert.deepEqual(rows, ["@@", "@@"]);
  const presenter = new KittyPresenter();
  const stats = await presenter.present(source, {
    get cols() { sibling.resize(2048, 1024); return 2; }, rows: 2,
  }, () => {});
  await presenter.close(() => {});
  assert.equal(stats.sent, 1);
  assert.throws(() => source.drawTo({
    width: 2, height: 2, fill() { source.resize(1, 1); },
  }), /resized/);
});

test("pixel traces stroke clipped signals without erasing the background or bridging gaps", async t => {
  const s = await surface(t, 11, 7);
  const extent = { min: 0, max: 1 };
  const values = Float32Array.of(7, 1, NaN, Infinity, -Infinity, 0, 7);
  const bg = 0x102030;
  s.clear(bg);
  const plot = s.trace(values.subarray(1, 6), { extent, x: 2, y: 1, width: 7, height: 5 });
  assert.ok(plot instanceof PixelTrace);
  assert.deepEqual(plot.point(0, 1), { x: 2.5, y: 1.5 });
  assert.deepEqual(plot.point(4, 0), { x: 8.5, y: 5.5 });
  assert.equal(plot.point(5, 0), null);
  assert.equal(plot.point(1, NaN), null);
  assert.equal(plot.point(2, 2), null);
  assert.equal(s.colorAt(2, 1), 0x69e1e5);
  assert.equal(s.colorAt(8, 5), 0x69e1e5);
  for (const [x, y] of [[2, 0], [9, 5], [5, 3]]) assert.equal(s.colorAt(x, y), bg);
  values.fill(0);
  const before = s.rgb();
  assert.equal(s.trace([], { extent }).point(0, 0), null);
  s.trace([1, 0], { extent, opacity: 0 });
  assert.deepEqual(s.rgb(), before);
  s.clear().clip(3, 0, 5, 7, p => p.clip(0, 2, 11, 3, q => {
    const clipped = q.trace([-1, 2], { extent, color: 0xffffff, opacity: 0.5, thickness: 1 });
    assert.deepEqual(clipped.point(0, 0), { x: 0.5, y: 6.5 });
  }));
  assert.equal(s.colorAt(5, 3), 0x808080);
  for (let y = 0; y < 7; y++) for (let x = 0; x < 11; x++)
    if (x < 3 || x > 7 || y < 2 || y > 4) assert.equal(s.colorAt(x, y), 0);
  assert.deepEqual(plot.point(4, 0), { x: 8.5, y: 5.5 });
  const flat = s.trace([8], { extent: { min: 8, max: 8 } });
  assert.deepEqual(flat.point(0, 8), { x: 5.5, y: 3.5 });
});

test("pixel points agree with Braille hits at sparse and dense odd and even cell pitches", async t => {
  const s = await surface(t);
  const ui = await Tidal.create(18, 4);
  t.after(() => ui.destroy());
  for (const pitch of [5, 8]) for (const count of [1, 9, 10, 16, 45, 72, 99, 531]) {
    const data = new Float32Array(count).fill(0.25);
    const cells = ui.trace(data, { x: 2, width: 9, extent: { min: -1, max: 1 } });
    const pixels = s.trace(data, { x: 3, width: pitch * 9, columns: cells.area.width, extent: cells.extent });
    for (let i = 0; i < count; i++) {
      const x = Math.floor(pixels.point(i, data[i]).x) - 3;
      const dot = (cells.area.x + Math.floor(x / pitch)) * 2 + Number(x % pitch >= Math.floor(pitch / 2));
      const hit = cells.dotAt(dot, 0);
      assert.ok(hit.first <= i && i < hit.end);
    }
  }
});

test("invalid pixel traces are atomic, including getters that reenter or destroy the surface", async t => {
  const s = await surface(t);
  const extent = { min: 0, max: 1 };
  const plot = s.trace([1, 0], { extent });
  const before = s.rgb();
  for (const options of [
    { x: -1 }, { y: 0.5 }, { width: 0 }, { height: 8193 }, { x: 8191, width: 2 },
    { columns: -1 }, { columns: 8193 }, { color: 0x1000000 }, { opacity: -1 },
    { thickness: 0 }, { thickness: 16.1 }, { thickness: 1e-55 }, { extent: null },
    { extent: { min: 2, max: 0 } }, { extent: { min: -Infinity, max: 0 } }, { extent: { min: 1, max: 1e90 } },
  ]) assert.throws(() => s.trace([0, 1], { extent, ...options }), RangeError);
  for (const values of [new Float32Array(1048577), new Uint8Array(2), [1e90], [0, "1"]])
    assert.throws(() => s.trace(values, { extent }));
  assert.throws(() => s.trace([1, 0]), RangeError);
  assert.throws(() => plot.point(-1, 1), RangeError);
  assert.throws(() => plot.point(0, null), TypeError);
  assert.deepEqual(s.rgb(), before);
  const values = [0, 1];
  Object.defineProperty(values, "1", { get() {
    s.trace(new Float32Array(403000), { extent, opacity: 0 });
    return plot.point(0, 1).x;
  } });
  s.trace(values, { extent, color: 0xff0000, thickness: 2 });
  assert.equal(s.colorAt(95, 24), 0xff0000);
  assert.throws(() => s.trace([0], { extent: { get min() { s.destroy(); return 0; }, max: 1 } }), /closed/);
  assert.throws(() => plot.point(0, 1), /closed/);
  assert.throws(() => s.trace([], { extent }), /closed/);
});

test("trace staging aligns the largest input and point queries reacquire memory after growth", async t => {
  const instantiate = WebAssembly.instantiate;
  let legacy = false;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    const grow = fn => (...args) => {
      const result = fn(...args);
      api.memory.grow(1);
      return result;
    };
    return { exports: { ...api,
      tidal_pixels_input: grow((ctx, n) => api.tidal_pixels_input(ctx, n + 1) + 1),
      tidal_pixels_trace: grow(api.tidal_pixels_trace),
      tidal_pixels_trace_point: legacy ? undefined : grow(api.tidal_pixels_trace_point),
    } };
  });
  const s = await surface(t, 1, 80);
  const values = new Float32Array(1048576).fill(NaN);
  values.set([79, NaN, 64, 9, NaN, 0], values.length - 6);
  const extent = { min: 0, max: 79 };
  const plot = s.trace(values, { extent, color: 0xffffff, thickness: 1 });
  assert.deepEqual(plot.point(values.length - 1, 0), { x: 0.5, y: 79.5 });
  for (let y = 0; y < 80; y++)
    assert.equal(s.colorAt(0, y), y === 0 || y === 79 || (y >= 15 && y <= 70) ? 0xffffff : 0);
  legacy = true;
  const old = await surface(t);
  assert.throws(() => old.trace([1], { extent }), /matching pixel.wasm/);
  assert.equal(old.colorAt(0, 0), 0);
});

test("pixel hint bars share the cell layout and hit only visible absolute pixels", async t => {
  const pixels = await surface(t, 320, 100);
  const ui = await Tidal.create(30, 4);
  t.after(() => ui.destroy());
  assert.equal(pixels.supportsHintBar, true);
  const items = [{ key: "A", label: "Open" }, { key: "Q", label: "Quit" }];
  const theme = ui.themePreset("harbor");
  for (const variant of ["minimal", "keycaps", "segmented", "floating", "toolbar"]) {
    const options = { variant, disabled: [1], selected: 0, separator: "|", theme, align: "center" };
    const plan = pixels.hintBar(items, { x: 5, y: 4, width: 305, ...options });
    assert.deepEqual(plan.cells, ui.measureHintBar(30, 4, items, options));
    assert.deepEqual(plan.area, { x: 5, y: 4, width: 305, height: 96 });
    const key = plan.rect(plan.cells.slots[0].key);
    assert.equal(key.width, 10);
    assert.equal(key.height, 24);
    assert.equal(plan.hit(key.x + 9, key.y + 23), 0);
    const disabled = plan.rect(plan.cells.slots[1].bounds);
    assert.equal(plan.hit(disabled.x, disabled.y), null);
    assert.equal(plan.hit(309, 4), null);
  }
  const reserved = pixels.hintBar([{ key: "A" }, { key: "B" }], { reserve: [4], width: 120, padding: 0 });
  assert.equal(reserved.cells.slots[1].key.x, 6);
  assert.equal(reserved.hit(30, 0), null);
  assert.equal(reserved.hit(60, 0), 1);
  pixels.clear(0x030405);
  let clipped;
  pixels.clip(15, 8, 105, 17, s => {
    clipped = s.hintBar(items, { x: 10, y: 2, cellWidth: 12, cellHeight: 26 });
  });
  assert.deepEqual(clipped.clip, { x: 15, y: 8, width: 105, height: 17 });
  assert.deepEqual(clipped.rect(clipped.cells.slots[0].key), { x: 10, y: 2, width: 12, height: 26 });
  assert.equal(clipped.hit(14, 8), null);
  assert.equal(clipped.hit(15, 8), 0);
  assert.equal(clipped.hit(15.5, 8), null);
  assert.equal(clipped.hit(15, 25), null);
  assert.equal(clipped.hit(90, 8), null);
  assert.equal(clipped.hit(119, 24), 1);
  assert.equal(clipped.hit(120, 24), null);
  assert.equal(pixels.colorAt(14, 8), 0x030405);
  assert.notEqual(pixels.colorAt(15, 8), 0x030405);
  assert.equal(pixels.colorAt(15, 25), 0x030405);
});

test("pixel hint bars distinguish fallback from empty success and invalid input without painting", async t => {
  const pixels = await surface(t, 200, 48);
  const items = [{ key: "Q", label: "Quit" }];
  const before = pixels.clear(0x112233).rgb();
  assert.equal(pixels.hintBar([...items, { key: "S", label: "保存" }]), null);
  assert.equal(pixels.hintBar(items, { cellWidth: 1, cellHeight: 1 }), null);
  assert.equal(pixels.hintBar(items, { width: 5 }).cells.shown, 0);
  assert.equal(pixels.hintBar([]).cells.shown, 0);
  for (const options of [{ x: 8192, width: 10 }, { y: -1 }, { height: 8193 }, { cellWidth: 0 },
    { cellHeight: 8193 }, { cellHeight: 2.5 }, { width: null }, { pressed: 1 }, { gap: 9000 },
    { reserve: [1, 2] }, { disabled: [1] }, { theme: { edge: -1 } }, { divider: { attrs: 64 } }, { separator: "海".repeat(349525) }])
    assert.throws(() => pixels.hintBar(items, options), RangeError);
  assert.deepEqual(pixels.rgb(), before);
  assert.throws(() => pixels.hintBar(items, { get width() { pixels.destroy(); return 200; } }), /closed/);
});

test("pixel bar stages large text at an unaligned address and survives memory growth", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api,
      tidal_pixels_input(ctx, n) { return api.tidal_pixels_input(ctx, n + 1) + 1; },
      tidal_pixels_hint_bar(...params) {
        const result = api.tidal_pixels_hint_bar(...params);
        api.memory.grow(1);
        return result;
      },
    } };
  });
  const pixels = await surface(t, 200, 48);
  const plan = pixels.hintBar([{ key: "K", label: "x".repeat((1 << 20) - 1), compact: "" }]);
  assert.equal(plan.cells.slots[0].compact, true);
  pixels.hintBar([]);
  assert.equal(plan.hit(0, 0), 0);
});

test("older pixel modules can still draw without hint bars", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_pixels_hint_bar: undefined } };
  });
  const pixels = await surface(t);
  assert.equal(pixels.supportsHintBar, false);
  assert.throws(() => pixels.hintBar([]), /matching pixel.wasm/);
  assert.equal(pixels.clear(0x112233).colorAt(0, 0), 0x112233);
});

test("presentHintBar paints clipped headless cells without touching the reusable surface", async t => {
  const pixels = await surface(t, 4, 2);
  const before = pixels.clear(0x102030).rgb();
  const ui = await Tidal.create(40, 8);
  t.after(() => ui.destroy());
  const pane = ui.region({ x: 2, y: 1, width: 32, height: 5 });
  const items = [{ key: "S", label: "保存" }, { key: "Q", label: "Quit" }];
  const opts = { variant: "floating", x: 2, y: 2, width: 99, height: 99 };
  const layout = pixels.presentHintBar(pane, items, opts);
  assert.deepEqual(layout, ui.measureHintBar(30, 3, items, opts));
  assert.match(ui.snapshot(), /保存/);
  assert.deepEqual(pixels.rgb(), before);
  const cells = ui.snapshot();
  assert.throws(() => pixels.presentHintBar(ui, items, { selected: 2 }), RangeError);
  assert.throws(() => pixels.presentHintBar({ hintBar() { assert.fail(); } }, items), TypeError);
  assert.throws(() => pixels.presentHintBar(ui, items, { get x() { pixels.destroy(); return 0; } }), /closed/);
  assert.equal(ui.snapshot(), cells);
});

test("presentHintBar uses full clipped rows, snapshots getters once, and retains cell text", async t => {
  const instantiate = WebAssembly.instantiate;
  const sizes = [], painted = [];
  let failResize = false, mismatch = false;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    if (api.tidal_pixels_version) return { exports: { ...api,
      tidal_pixels_resize(...args) { return failResize ? 0 : api.tidal_pixels_resize(...args); },
      tidal_pixels_hint_bar(...args) {
        const result = api.tidal_pixels_hint_bar(...args);
        if (mismatch) new DataView(api.memory.buffer).setUint32(args[8], 1, true);
        return result;
      },
    } };
    return { exports: { ...api,
      tidal_overlay_size(ctx, rect, out) {
        const cells = Array.from(new Uint32Array(api.memory.buffer, rect, 4));
        sizes.push(cells);
        api.memory.grow(1);
        new Uint32Array(api.memory.buffer, out, 4).set([cells[2] * 10, cells[3] * 24, 10, 24]);
        return 1;
      },
      tidal_overlay_rgb(ctx, rect, ptr, len, width, height, bg) {
        const area = Array.from(new Uint32Array(api.memory.buffer, rect, 4));
        painted.push({ area, width, height, bg, bytes: new Uint8Array(api.memory.buffer, ptr, len).slice() });
        return 1;
      },
    } };
  });
  const pixels = await surface(t, 1, 1);
  const ui = await Tidal.create(40, 8);
  t.after(() => ui.destroy());
  const area = ui.region({ x: 3, y: 2, width: 32 }).region({ x: 1 });
  let keys = 0, backgrounds = 0, origins = 0, iterations = 0;
  const items = [{ get key() { keys++; return "S"; }, label: "Save" }, { key: "Q", label: "Quit" }];
  const plan = pixels.presentHintBar(area, items, {
    get x() { origins++; return 1; }, y: 1, width: 100, height: 5,
    theme: { get bg() { backgrounds++; return 0x010203; } }, surface: { bg: 0x101112 },
    get disabled() { iterations++; return [1]; },
  });
  assert.deepEqual([keys, backgrounds, origins, iterations], [1, 1, 1, 1]);
  assert.deepEqual(sizes, [[5, 3, 30, 1]]);
  assert.deepEqual(painted, [{ area: sizes[0], width: 300, height: 24, bg: 0x101112, bytes: pixels.rgb() }]);
  assert.equal(plan.hit(plan.slots[1].key.x, 0), null);
  assert.match(ui.snapshot(), /Save/);

  pixels.clip(0, 0, 20, 10, p => p.presentHintBar(ui, items));
  assert.equal(pixels.presentHintBar(ui, []).shown, 0);
  assert.equal(sizes.length, 1);
  failResize = true;
  assert.equal(pixels.presentHintBar(ui, items).shown, 2);
  failResize = false;
  mismatch = true;
  assert.equal(pixels.presentHintBar(ui, items).shown, 2);
  mismatch = false;
  assert.equal(pixels.presentHintBar(ui, [{ key: "S", label: "保存" }]).shown, 1);
  assert.equal(painted.length, 1);
  assert.match(ui.snapshot(), /保存/);
  pixels.presentHintBar(ui, items, { theme: { bg: 0x010203 } });
  assert.equal(painted[1].bg, 0x010203);
  const theme = ui.themePreset("harbor");
  const split = pixels.presentHintBar(ui, items, { theme, variant: "segmented", separator: "", primary: 0, trailing: 1 });
  assert.equal(split.background, theme.surface);
  assert.equal(split.hit(ui.width - 1, 0), 1);
  assert.equal(painted[2].bg, theme.surface);
});

test("missing optional terminal or pixel symbols keep the cell path", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_overlay_size: undefined, tidal_overlay_rgb: undefined,
      tidal_pixels_hint_bar: undefined } };
  });
  const ui = await Tidal.create(20, 2), pixels = await surface(t);
  t.after(() => ui.destroy());
  assert.equal(pixels.presentHintBar(ui, [{ key: "Q", label: "Quit" }]).shown, 1);
  assert.match(ui.snapshot(), /Quit/);
  ui.destroy();
  assert.throws(() => pixels.presentHintBar(ui, []), /closed/);
});

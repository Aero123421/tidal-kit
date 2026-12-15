import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Tidal } from "./index.js";
import { TestScreen } from "./testing.js";
import { createViewer } from "./starter.js";
import { createPlayer, drawControls } from "./pixel-starter.js";
import { PixelSurface } from "./pixels.js";

test("a hidden image stops painting and scheduling frames without resetting the player", async t => {
  const surface = await PixelSurface.create(640, 360);
  t.after(() => surface.destroy());
  const original = Buffer.from(surface.rgb());
  const app = createPlayer(surface);
  const screen = await TestScreen.create({ ...app, width: 42, height: 2 });
  t.after(() => screen.close());
  await screen.render();
  assert.equal(app.animating(), false);
  screen.resize(42, 1);
  screen.press("3");
  assert.match((await screen.render(1)).text, /color 3.*Space pause/);
  assert.equal(app.animating(), false);
  assert.ok(original.equals(surface.rgb()));

  screen.resize(42, 12);
  assert.match((await screen.render()).text, /color 3.*Space pause/);
  assert.equal(app.animating(), true);
  const painted = Buffer.from(surface.rgb());
  assert.ok(!original.equals(painted));
  screen.resize(42, 2);
  await screen.render();
  assert.equal(app.animating(), false);
  screen.press(" ");
  screen.press("1");
  assert.match((await screen.render()).text, /color 1.*Space play/);
  assert.ok(painted.equals(surface.rgb()));
  screen.resize(42, 12);
  assert.match((await screen.render()).text, /color 1.*Space play/);
  assert.equal(app.animating(), false);
  assert.ok(!painted.equals(surface.rgb()));
});

test("pixel controls keep complete keys in place when playback changes", async t => {
  const ui = await Tidal.create(1, 1);
  t.after(() => ui.destroy());
  const row = (width, paused, theme) => {
    ui.resize(width, width % 3 + 1);
    ui.clear(0x071226);
    drawControls(ui, theme, paused);
    const lines = ui.snapshot().split("\n");
    assert.ok(lines.slice(0, -1).every(line => !line.trim()));
    return lines.at(-1).trimEnd();
  };
  for (let width = 1; width <= 96; width++) {
    const playing = row(width, false, 0);
    const paused = row(width, true, 2);
    assert.equal(playing.replace("pause", "play ").replace("color 1", "color 3"), paused);
    assert.match(playing, /Q( quit)?$/);
    assert.equal(playing.includes("Space pause"), width >= 13);
    assert.equal(playing.includes("1–3"), width >= 22);
    assert.equal(playing.includes("color 1"), width >= 30);
    assert.equal(playing.includes("Halo"), width >= 42);
  }
  assert.equal(row(42, false, 1), " Halo    1–3 color 2  Space pause  Q quit");
  assert.equal(row(24, true, 1), "1–3  Space play   Q quit");
  assert.equal(row(18, false, 2), "Space pause Q quit");
  assert.equal(row(13, false, 2), "Space pause Q");
  assert.equal(row(6, true, 2), "Q quit");
  assert.equal(row(1, true, 2), "Q");
});

async function viewer(t, { size = 4096, name, preset, mode = "rgb" } = {}) {
  const reads = [];
  const source = Buffer.from("0123456789ABCDEF");
  const app = createViewer(size, (at, n) => {
    assert.ok(at >= 0 && n > 0 && at + n <= size);
    reads.push([at, n]);
    return source.subarray(0, n);
  }, { name, preset });
  const screen = await TestScreen.create({ ...app, width: 24, height: 6, mode });
  t.after(() => screen.close());
  return { screen, reads, list: app.list };
}

test("growing the viewport never costs data, and every byte lines up with its heading", async t => {
  const { screen, reads } = await viewer(t);
  const heights = [5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 24];
  const previous = new Map();
  for (const width of [23, 24, 25, 28, 29, 30, 31, 36, 44, 45, 46, 47, 48, 56, 77, 78, 79, 80, 120]) {
    let above = 0;
    for (const height of heights) {
      const at = width + "×" + height;
      reads.length = 0;
      screen.resize(width, height);
      const { rows } = await screen.render();
      if (width < 24 || height < 6) {
        assert.match(rows[0], /^q Quit/, at);
        assert.equal(reads.length, 0, at);
        continue;
      }
      const first = height >= 10 ? 2 : 1;
      const bytes = width >= 78 ? 16 : width >= 45 ? 8 : 4;
      const ascii = width >= 29;
      assert.equal(reads.length, height - first - 1, at);
      const count = bytes * reads.length;
      assert.ok(count >= above && count >= (previous.get(height) ?? 0), at);
      above = count;
      previous.set(height, count);
      const body = rows[first], marker = body.indexOf("›");
      assert.ok(marker === 0 || marker === 1, at);
      assert.match(rows.at(-1), /↑↓ Move.+\? Help  q Quit *$/, at);
      const hex = body.indexOf("30 31");
      assert.equal(hex, marker + 12, at);
      if (first === 2) {
        assert.equal(rows[1].indexOf("Offset"), marker + 2, at);
        for (let i = 0; i < bytes; i++) {
          const x = hex + i * 3 + Number(i >= 8);
          assert.equal(parseInt(rows[1].slice(x, x + 2), 16), i, at);
          assert.equal(parseInt(body.slice(x, x + 2), 16), "0123456789ABCDEF".charCodeAt(i), at);
        }
        assert.equal(rows[1].search(/ASCII|Text/), body.indexOf("0123"), at);
      }
      for (const [i, pair] of reads.entries()) {
        assert.deepEqual(pair, [i * bytes, bytes], at);
        const line = rows[first + i];
        assert.equal(line.slice(marker + 2, marker + 10), (i * bytes).toString(16).padStart(8, "0"), at);
        assert.equal(line.includes("0123"), ascii, at);
      }
    }
  }
});

test("the last byte has a stable ASCII column, even after changing row size", async t => {
  const { screen, reads } = await viewer(t, { size: 33 });
  for (const width of [29, 45, 78, 80]) {
    screen.resize(width, 12);
    await screen.render();
    screen.press("end");
    const { rows } = await screen.render();
    const last = rows.find(line => line.includes("›"));
    assert.deepEqual(reads.at(-1), [32, 1]);
    assert.match(last, /› 00000020  30 +0 *$/);
    assert.equal(last.lastIndexOf("0"), rows[1].search(/ASCII|Text/));
  }
});

test("a four GiB file retains its exact byte anchor across keyboard, mouse and resize", async t => {
  const { screen, list, reads } = await viewer(t, { size: 2 ** 32 });
  await screen.render();
  screen.press("end");
  assert.match((await screen.render()).text, /› fffffffc/);
  assert.deepEqual(reads.at(-1), [2 ** 32 - 4, 4]);
  screen.resize(80, 24);
  assert.match((await screen.render()).text, /› fffffff0/);
  screen.resize(24, 6);
  assert.match((await screen.render()).text, /› fffffffc/);
  screen.press("home");
  screen.press("down");
  assert.match((await screen.render()).rows[2], /› 00000004/);
  screen.resize(80, 24);
  await screen.render();
  screen.resize(24, 6);
  assert.match((await screen.render()).rows[2], /› 00000004/);
  screen.dispatch({ type: "mouse", kind: "press", button: "wheel_down", x: 8, y: 3 });
  assert.equal(list.selected, 4);
  assert.match((await screen.render()).text, /› 00000010/);
  assert.throws(() => createViewer(2 ** 32 + 1, assert.fail), /4 GiB/);
});

test("help owns the screen until dismissed, including when a resize hides the view", async t => {
  const { screen, list } = await viewer(t);
  await screen.render();
  screen.press("q", { alt: true });
  screen.press("?", { ctrl: true });
  assert.ok(!screen.stopped);
  assert.doesNotMatch((await screen.render()).text, /File navigation/);
  screen.press("down");
  screen.press("?", { shift: true });
  screen.press("end");
  assert.match((await screen.render()).text, /PgUp\/PgDn   Home\/End/);
  screen.press("page_down");
  screen.dispatch({ type: "mouse", kind: "press", button: "wheel_down", x: 4, y: 2 });
  assert.equal(list.selected, 1);
  for (const kind of ["press", "release"])
    screen.dispatch({ type: "mouse", kind, button: "left", x: 10, y: 4 });
  assert.match((await screen.render()).rows[2], /› 00000004/);
  screen.press("?");
  screen.resize(80, 24);
  assert.match((await screen.render()).text, /Home\/End +Jump/);
  screen.resize(23, 5);
  assert.match((await screen.render()).text, /q Quit/);
  screen.press("end");
  screen.press("escape");
  screen.resize(24, 6);
  assert.match((await screen.render()).rows[2], /› 00000004/);
});

test("empty and undersized views offer Quit without reading the file", async t => {
  const { screen, reads } = await viewer(t, { size: 0 });
  await screen.render();
  screen.press("?");
  const { text } = await screen.render();
  assert.match(text, /Empty file/);
  assert.doesNotMatch(text, /Move|Help|Offset|navigation/);
  assert.match(text, /q Quit/);
  assert.equal(reads.length, 0);
  screen.resize(12, 3);
  assert.match((await screen.render()).text, /q Quit/);
  screen.press("q");
  assert.ok(screen.stopped);
});

test("monochrome and light themes retain a marker, and the title preserves whole graphemes", async t => {
  const name = "東京\u001b\n\u009b\u202e\u2028abcdef 観測ログへ\u309a.👩🏾‍💻.bin";
  for (const [mode, preset] of [["mono","harbor"], ["rgb","paper"], ["rgb","highContrastLight"]]) {
    const { screen } = await viewer(t, { name, mode, preset });
    const { rows } = await screen.render();
    assert.match(rows[0], /^….*へ\u309a\.👩🏾‍💻\.bin +4096 B/);
    assert.equal(screen.cellAt(0, 1).text, "›");
    assert.ok(screen.cellAt(0, 1).attrs & Attr.bold);
    assert.ok(screen.cellAt(2, 1).attrs & Attr.bold);
    if (mode !== "mono") {
      assert.notEqual(screen.cellAt(0, 1).bg, screen.cellAt(0, 2).bg);
      assert.notEqual(screen.cellAt(2, 1).fg, screen.cellAt(2, 1).bg);
    }
    screen.resize(80, 24);
    assert.match((await screen.render()).rows[0], /東京�{5}abcdef/);
  }
});

test("preview sizes reject invalid dimensions and preserve file options", async () => {
  const { previewArgs } = await import("./starter-preview.js");
  for (const args of [["0", "2"], ["1", "0"], ["1", "129"], ["257", "1"], ["1.5", "2"],
    ["-1", "2"], ["2"], ["2", "1e2"], ["001", "2"], ["80x24"]])
    assert.throws(() => previewArgs(["--preview", ...args], 80, 24), /--preview/);
  const args = ["--dark", "--preview", "100", "25", "--", "--preview"];
  assert.deepEqual(previewArgs(Object.freeze(args), 80, 24, { files: true }),
    { preview: true, width: 100, height: 25, args: ["--dark", "--", "--preview"] });
  assert.equal(previewArgs(["--", "--preview"], 80, 24, { files: true }).preview, false);
  assert.deepEqual(previewArgs(["--preview", "1.png"], 80, 24, { files: true }),
    { preview: true, width: 80, height: 24, args: ["1.png"] });
});

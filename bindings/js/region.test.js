import test from "node:test";
import assert from "node:assert/strict";
import { Tidal, Region, Focus, button, column, row, text, view } from "tidal-kit";
import { PixelSurface } from "tidal-kit/pixels";
import { ImageDeck } from "tidal-kit/attachments";

async function screen(t, width = 12, height = 4) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  ui.fill(0, 0, width, height, ".");
  return ui;
}

test("a local painter clips long text, leaving the next widget and its gap intact", async t => {
  const ui = await screen(t, 14, 1);
  ui.draw(row({ gap: 1 }, view((screen, bounds) => {
    const pane = screen.region(bounds);
    pane.clear();
    assert.equal(pane.text(0, 0, "CUSTOM DRAW OUTSIDE"), 5);
    assert.equal(pane.text(5, 0, "overflow"), 0);
    assert.equal(pane.text(0, 1, "overflow"), 0);
  }, { width: 5 }), text("ok")));
  assert.equal(ui.snapshot(), "CUSTO ok      ");
  assert.throws(() => new Region(), /ui.region/);
  assert.throws(() => ui.region({ width: -1 }), RangeError);
  assert.throws(() => ui.region().region({ x: 0.5 }), RangeError);
});

test("nested tree geometry, view bounds and control hits stay in screen coordinates", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 1, y: 1, width: 9, height: 2 }).region({ x: 2, width: 20 });
  assert.deepEqual([pane.x, pane.y, pane.width, pane.height], [3, 1, 7, 2]);
  let clicks = 0, paints = 0;
  const focus = new Focus();
  const tree = column({}, view((screen, bounds) => {
    paints++;
    assert.equal(screen, ui);
    assert.deepEqual([bounds.x, bounds.y, bounds.width], [4, 1, 6]);
    screen.region(bounds).fill(0, 0, 90, 90, "*");
  }, { height: 1 }), button("Go", { id: "go", onActivate() { clicks++; } }));
  const geometry = pane.inspect(tree, { x: 1 });
  assert.equal(paints, 0);
  assert.deepEqual(geometry[2], { kind: "button", id: "go", depth: 1, x: 4, y: 2, width: 6, height: 1 });
  pane.draw(tree, { x: 1, focus });
  assert.equal(paints, 1);
  assert.equal(ui.snapshot(), "............\n....******..\n....  Go  ..\n............");
  assert.deepEqual(focus.bounds(), { x: 4, y: 2, width: 6, height: 1 });
  assert.equal(focus.dispatch({ type: "mouse", kind: "press", button: "left", x: 3, y: 2 }), false);
  assert.equal(focus.dispatch({ type: "mouse", kind: "press", button: "left", x: 4, y: 2 }), true);
  assert.equal(clicks, 1);
  ui.render();
  pane.draw(tree, { x: 1, focus });
  assert.equal(ui.render().length, 0);
});

test("wide text never splits and overlapping an old glyph repairs both halves", async t => {
  const ui = await screen(t, 9, 3);
  const pane = ui.region({ x: 2, width: 5 });
  assert.equal(pane.text(0, 0, "海風月"), 4);
  assert.equal(pane.text(4, 0, "界"), 0);
  pane.fill(0, 1, 999, 1, "風");
  ui.text(1, 2, "海");
  ui.text(6, 2, "風");
  pane.fill(0, 2, 5, 1, "x");
  assert.equal(ui.snapshot(), "..海風...\n..風風 ..\n. xxxxx .");
});

test("Braille, panel, progress and clear stay clipped across resize and empty regions", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 4, y: 1, width: 4, height: 2 });
  pane.panel(0, 0, 200, 80);
  assert.equal(ui.snapshot().split("\n")[1], "....╭──╮....");
  pane.progress(1, 1, 80, 1);
  assert.equal(ui.snapshot().split("\n")[2], "....╰███....");
  pane.clear();
  pane.line(1000, 0, 0, 1000);
  assert.equal(ui.snapshot().split("\n")[1], "....    ....");
  pane.line(0, 0, 2000000000, 0);
  pane.line(0, 2000000000, 0, 4);
  assert.equal(ui.snapshot(), "............\n....⠉⠉⠉⠉....\n....⡇   ....\n............");
  ui.resize(3, 1);
  ui.text(0, 0, "abc");
  assert.equal(pane.width, 0);
  assert.equal(pane.height, 0);
  pane.clear();
  pane.draw(text("x"));
  pane.line(0, 0, 1, 1);
  pane.progress(0, 0, 1, 1);
  assert.equal(ui.snapshot(), "abc");
  ui.destroy();
  assert.throws(() => pane.clear(), /closed/);
});

test("nested regions place raw, pixel and Kitty output at the same offset", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 2, y: 1 }).region({ x: 1, y: 1, width: 1, height: 1 });
  const bytes = Uint8Array.of(255,255,255, 0,0,0, 0,0,0, 255,255,255);
  pane.drawRGB(2, 2, bytes, { fit: "stretch", width: 20 });
  assert.equal(ui.snapshot().split("\n")[2], "...▚........");
  ui.render();
  const pixels = await PixelSurface.create(2, 2);
  t.after(() => pixels.destroy());
  pixels.writeRGB(bytes).drawTo(pane, { mode: "quadrants", fit: "stretch" });
  pixels.drawTo(pane.region({ width: 0 }));
  assert.equal(ui.render().length, 0);
  const deck = await ImageDeck.create({ mode: "kitty" });
  t.after(() => deck.destroy());
  deck.putRGB("tile", 2, 2, bytes);
  deck.begin();
  assert.ok(deck.draw(pane, "tile"));
  const parts = [];
  await deck.present(chunk => { parts.push(chunk); });
  assert.match(Buffer.concat(parts).toString(), /\x1b\[3;4H\x1b_Ga=T/);
});

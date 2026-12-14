// Run from a clean consumer project with the packed npm release installed.
// No source-tree imports, terminal changes, network access or clipboard writes.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, stat } from "node:fs/promises";
import { Tidal, Focus, stack, button } from "tidal-kit";
import { SessionView, Transcript } from "tidal-kit/session";
import { CaptureStore } from "tidal-kit/captures";
import { ImageDeck } from "tidal-kit/attachments";

const key = (code, text = "") => ({ type:"key", code, text, alt:false, ctrl:false, shift:false });
async function screen(t, width = 90, height = 15) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  return ui;
}
function draw(ui, view) {
  view.draw(ui);
  ui.render();
  return ui.snapshot();
}

test("relative links in both core READMEs resolve inside the installed package", async () => {
  const base = new URL(".", import.meta.resolve("tidal-kit"));
  for (const guide of ["README.md", "README.ja.md"]) {
    const source = await readFile(new URL(guide, base), "utf8");
    const text = source.replace(/^`{3}.*?^`{3}/gms, "").replace(/`[^`\n]*`/g, "");
    for (const [, link] of text.matchAll(/\]\(([^#)\s]+)(?:#[^)\s]*)?\)/g)) {
      if (/^[a-z][a-z0-9+.-]*:/i.test(link)) continue;
      const file = new URL(link, base);
      assert.ok(file.href.startsWith(base.href), guide + " points outside the package: " + link);
      assert.ok((await stat(file)).isFile(), guide + " links to " + link);
    }
  }
});

test("01 a disabled foreground button blocks both click and Enter", async t => {
  const ui = await screen(t, 36, 8), focus = new Focus();
  let presses = 0;
  const run = button("Run job", {id:"execute", onActivate:() => presses++});
  ui.draw(stack({}, run, button("Waiting", {id:"wait", disabled:true})), {focus});
  ui.render();
  assert.match(ui.snapshot(), /Waiting/);
  assert.doesNotMatch(ui.snapshot(), /Run job/);
  const click = {type:"mouse", kind:"press", button:"left", x:18, y:4};
  focus.dispatch(click);
  focus.dispatch(key("enter"));
  assert.equal(presses, 0);
  ui.draw(run, {focus});
  ui.render();
  assert.match(ui.snapshot(), /Run job/);
  focus.dispatch(click);
  assert.equal(presses, 1);
});

test("02 reaching the body limit still commits final tool state", async t => {
  const ui = await screen(t), log = new Transcript();
  log.push({kind:"tool", id:"test", state:"running", text:"x".repeat(65532)});
  const end = log.push({id:"test", state:"error", delta:"2 failed\n"});
  assert.equal(end.state, "error");
  assert.equal(end.omittedBytes, 5);
  assert.equal(Buffer.byteLength(end.text), 65536);
  const output = draw(ui, new SessionView(log));
  assert.match(output, /error +truncated/);
  assert.match(output, /2 failed/);
});

test("03 following tracks the final reply after intervening tool calls", async t => {
  const ui = await screen(t), view = new SessionView(), log = view.transcript;
  log.push({id:"reply", agent:"Model", state:"running", text:"Start "});
  for (let i = 1; i <= 9; i++) log.push({agent:"Tool", kind:"tool", title:"Call " + i});
  draw(ui, view);
  log.push({id:"reply", state:"done", delta:"FINAL_RESULT"});
  assert.match(draw(ui, view), /FINAL_RESULT/);
  assert.ok(view.following);
  assert.equal(view.selected, log.at(0));
  assert.equal(log.at(-1).title, "Call 9");
});

test("04 copy before redraw uses the visible revision", async t => {
  const ui = await screen(t), copies = [];
  const view = new SessionView(new Transcript(), {onCopy: text => copies.push(text)});
  view.transcript.push({id:"a", text:"First"});
  assert.match(draw(ui, view), /First/);
  view.transcript.push({text:"Unpainted"});
  view.handle(key("char", "y"));
  assert.deepEqual(copies, ["First"]);
  view.transcript.push({id:"a", text:"Replacement"});
  view.handle(key("char", "y"));
  assert.deepEqual(copies, ["First"]);
});

test("05 diff gutters retain six-digit old and new line numbers", async t => {
  const ui = await screen(t), view = new SessionView();
  view.transcript.push({kind:"diff", text:"@@ -100001 +200001 @@\n-old\n+new"});
  const output = draw(ui, view);
  assert.match(output, /\b100001 +-old/);
  assert.match(output, /\b200001 +\+new/);
});

test("06 N and P move between pages of one entry", async t => {
  const ui = await screen(t), view = new SessionView();
  view.transcript.push({text:Array.from({length:40}, (_, i) =>
    i === 5 ? "A-needle" : i === 34 ? "B-needle" : "ln" + i).join("\n")});
  assert.ok(view.find("needle"));
  assert.match(draw(ui, view), /A-needle/);
  view.handle(key("char", "n"));
  assert.match(draw(ui, view), /B-needle/);
  view.handle(key("char", "p"));
  assert.match(draw(ui, view), /A-needle/);
});

test("07 two distinct captures on one slot preserve the pinned preview", async t => {
  const ui = await screen(t, 120, 32);
  const deck = await ImageDeck.create({mode:"cells", maxEntries:2});
  t.after(() => deck.destroy());
  const captures = new CaptureStore(deck);
  // snapshot() excludes colors. Check which verified image was actually
  // handed to the cell renderer, as well as the visible history selection.
  const drawn = [];
  const view = new SessionView(new Transcript(), {
    deck: {mode:deck.mode, draw(target, id, bounds) {
      drawn.push(id);
      return deck.draw(target, id, bounds);
    }},
    imageStatus: (_slot, id) => captures.status(id),
  });
  async function add(title, base64) {
    const png = Buffer.from(base64, "base64");
    const sha256 = createHash("sha256").update(png).digest("hex");
    const ref = captures.reserve(1, {sha256});
    view.transcript.push({title, ...ref});
    assert.ok(await captures.loadPNG(ref.imageKey, png));
    assert.equal(deck.digest(ref.imageKey), sha256);
    return ref.imageKey;
  }
  // Self-contained 2×1 and 1×1 PNG fixtures, with different pixels and hashes.
  const first = await add("Desktop",
    "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGPgFlP8z8nJyQAABw0BXVapxQQAAAAASUVORK5CYII=");
  assert.match(draw(ui, view), /Desktop/);
  view.select(0);
  const second = await add("Mobile",
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=");
  assert.notEqual(first, second);
  assert.notEqual(deck.digest(first), deck.digest(second));
  const pinned = draw(ui, view);
  assert.match(pinned, /Read +1 \/ 2/);
  assert.doesNotMatch(pinned, /No preview|Capture expired|Capture pending/);
  assert.equal(view.imageKey, first);
  assert.equal(deck.info(view.imageKey).width, 2);
  deck.remove(first);
  assert.match(draw(ui, view), /Capture expired/);
  view.follow();
  assert.doesNotMatch(draw(ui, view), /Capture expired|No preview/);
  assert.equal(view.imageKey, second);
  assert.equal(deck.info(view.imageKey).width, 1);
  assert.deepEqual(drawn, [first, first, second]);
});

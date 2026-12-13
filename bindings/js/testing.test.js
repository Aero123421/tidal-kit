import { test } from "node:test";
import assert from "node:assert/strict";
import { Tidal } from "./index.js";
import { TestScreen } from "./testing.js";
import { ImageDeck } from "./attachments.js";

test("snapshot is independent of ANSI diff state", async t => {
  const ui = await Tidal.create(6, 2);
  t.after(() => ui.destroy());
  ui.clear();
  ui.text(1, 0, "海e\u0301");
  ui.text(0, 1, "👩‍💻!");
  const expected = " 海e\u0301  \n👩‍💻!   ";
  assert.equal(ui.snapshot(), expected);
  assert.ok(ui.render().length);
  assert.equal(ui.snapshot(), expected);
  assert.equal(ui.render().length, 0);
  ui.destroy();
  assert.throws(() => ui.snapshot());
});

test("manual clock, normalized input, focus and resize", async t => {
  const events = [];
  let request;
  const s = await TestScreen.create({ width: 8, height: 2, mode: "mono",
    draw(ui, f) {
      request = f.redraw;
      ui.clear();
      ui.text(0, 0, f.focused ? "海" : "-");
      ui.text(0, 1, String(f.time));
    },
    onEvent(e) { events.push(e); },
  });
  t.after(() => s.close());
  assert.equal(s.pending, true);
  assert.deepEqual((await s.render()).rows, ["海      ", "0       "]);
  assert.equal(s.pending, false);
  request();
  assert.equal(s.pending, true);
  assert.equal((await s.render()).ansi.length, 0);
  s.press("page_down", { shift: true });
  s.press("🐋");
  s.paste("yes\n", true);
  s.dispatch({ type:"focus", focused:false });
  assert.equal(events[0].code, "page_down");
  assert.equal(events[0].shift, true);
  assert.equal(events[1].text, "🐋");
  assert.equal(events[2].truncated, true);
  s.resize(4, 2);
  assert.equal((await s.render(.25)).text, "-   \n0.25");
  s.dispatch({ type:"focus", focused:true });
  assert.equal((await s.render(.25)).time, .5);
  assert.throws(() => s.press("escapee"), RangeError);
  await assert.rejects(s.render(-1), RangeError);
  s.press("c", {ctrl:true});
  assert.equal(s.stopped, true);
  assert.equal(events.length, 5);
  await assert.rejects(s.render(), /stopped/);
  await s.close();
});

test("test host measures actual Kitty output, keeps deck owned by the caller", async () => {
  const deck = await ImageDeck.create({ mode:"kitty" });
  try {
    deck.putRGB("shot", 2, 1, Uint8Array.of(254,0,0,0,45,255));
    const s = await TestScreen.create({width:30,height:9,overlay:deck,draw(ui) {
      ui.clear();
      deck.draw(ui,"shot",{x:1,y:1,cols:6,rows:3});
    }});
    try {
      const first = s.render();
      assert.throws(() => s.press("j"), /busy/);
      assert.ok((await first).imageBytes > 0);
      assert.equal((await s.render()).imageBytes, 0);
      s.resize(40,9);
      assert.ok((await s.render()).imageBytes > 0);
    } finally { await s.close(); }
    assert.equal(deck.info("shot").width,2);
  } finally { await deck.destroy(); }
});

test("failed frames can be retried without advancing the clock", async t => {
  let fail = true;
  const s = await TestScreen.create({
    draw(ui) { if (fail) return Promise.reject(new Error("async")); ui.clear(); },
  });
  t.after(() => s.close());
  await assert.rejects(s.render(1), /synchronous/);
  assert.ok(s.pending);
  fail = false;
  const next = await s.render(.25);
  assert.equal(next.time,.25);
  assert.ok(next.ansi.length);
});

test("snapshots survive scratch reuse, resizing, and a UTF-8 frame larger than 1 MiB", async t => {
  const ui = await Tidal.create(65, 1);
  t.after(() => ui.destroy());
  ui.text(63, 0, "👨‍👩‍👧‍👦");
  const first = ui.snapshot();
  assert.equal(first, " ".repeat(63) + "👨‍👩‍👧‍👦");
  assert.equal(ui.measure("海".repeat(20000)), 40000);
  assert.equal(ui.snapshot(), first);

  // The grid no longer fits a worst-case scratch allocation. Exercise both
  // the exact-size retry and the temporary allocation above the retention cap.
  ui.resize(512, 200);
  ui.clear();
  const blank = Array(200).fill(" ".repeat(512)).join("\n");
  assert.equal(ui.snapshot(), blank);
  const row = "👨‍👩‍👧‍👦".repeat(256);
  for (let y = 0; y < 200; y++) assert.equal(ui.text(0, y, row), 512);
  const large = ui.snapshot();
  assert.ok(Buffer.byteLength(large) > 1 << 20);
  assert.equal(large, Array(200).fill(row).join("\n"));
  assert.equal(ui.snapshot(), large);
  ui.clear();
  assert.equal(ui.snapshot(), blank);
  ui.resize(4, 1);
  ui.text(0, 0, "e\u0301海!");
  assert.equal(ui.snapshot(), "e\u0301海!");
  assert.equal(first, " ".repeat(63) + "👨‍👩‍👧‍👦");
});

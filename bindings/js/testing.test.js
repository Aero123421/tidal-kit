import { test } from "node:test";
import assert from "node:assert/strict";
import { Attr, button, column, Focus, modal, stack, Tidal, view, ViewRecorder } from "./index.js";
import { LineEditor } from "./line-editor.js";
import { TestScreen } from "./testing.js";
import { ImageDeck } from "./attachments.js";
import { inputSequence, tagInput } from "./input.js";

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

test("SVG snapshots preserve text, optional Braille dots, output colors and the ANSI baseline", async t => {
  const ui = await Tidal.create(9, 1);
  t.after(() => ui.destroy());
  assert.ok(ui.supportsSnapshotSvg);
  ui.text(0, 0, "⠇<&>海e\u0301", { fg: 0x123456, bg: 0x987654, attrs: Attr.bold });
  const plain = ui.snapshot(), svg = ui.snapshotSvg();
  assert.match(svg, /^<svg .*viewBox="0 0 90 20"/);
  assert.match(svg, /font-weight="bold"/);
  assert.match(svg, /#123456/);
  assert.match(svg, /#987654/);
  assert.match(svg, /⠇&lt;&amp;&gt;/);
  assert.match(svg, /海.*e\u0301/s);
  const dots = ui.snapshotSvg({ vectorDots: true });
  assert.doesNotMatch(dots, /⠇/);
  assert.equal(dots.match(/<circle /g).length, 3);
  assert.ok(ui.render().length);
  assert.equal(ui.snapshotSvg({ vectorDots: false }), svg);
  assert.equal(ui.snapshot(), plain);
  assert.equal(ui.render().length, 0);
  ui.setMode("indexed");
  const projected = ui.indexedColor(0x123456).color.toString(16).padStart(6, "0");
  assert.ok(ui.snapshotSvg().includes("#" + projected));
  ui.setMode("mono");
  const mono = ui.snapshotSvg();
  assert.match(mono, /#ffffff/);
  assert.doesNotMatch(mono, /#123456|#987654/);
  for (const bad of [true, null, [], { vectorDots: 1 }, { vectorDots: "false" }])
    assert.throws(() => ui.snapshotSvg(bad), TypeError);
  ui.destroy();
  assert.equal(ui.supportsSnapshotSvg, false);
  assert.throws(() => ui.snapshotSvg(), /closed/);
});

test("SVG output checks lengths and releases temporary Wasm memory on success and failure", async t => {
  const instantiate = WebAssembly.instantiate;
  let fault, allocations = 0, frees = 0;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: w } = await instantiate(...args);
    return { exports: { ...w,
      tidal_snapshot_svg(ctx, dots, out, capacity) {
        if (fault === "limit") return (64 << 20) + 1;
        if (fault === "error") return -1;
        if (capacity > 1 << 20) {
          if (fault === "copy") return -1;
          if (fault === "short") return capacity - 1;
          w.memory.grow(1); // Detach views borrowed before the final write.
        }
        return w.tidal_snapshot_svg(ctx, dots, out, capacity);
      },
      tidal_alloc(n) {
        if (n > 1 << 20) {
          if (fault === "alloc") return 0;
          allocations++;
        }
        return w.tidal_alloc(n);
      },
      tidal_free(ptr, n) {
        if (n > 1 << 20) frees++;
        w.tidal_free(ptr, n);
      },
    } };
  });
  const ui = await Tidal.create(100, 40);
  t.after(() => ui.destroy());
  ui.fill(0, 0, 100, 40, "⣿");
  const capture = () => ui.snapshotSvg({ vectorDots: true });
  for (fault of ["limit", "error"]) assert.throws(capture, /SVG snapshot failed/);
  fault = "alloc";
  assert.throws(capture, /allocation failed/);
  assert.equal(allocations, 0);
  fault = "short";
  assert.throws(capture, /size changed/);
  assert.deepEqual([allocations, frees], [1, 1]);
  fault = "copy";
  assert.throws(capture, /SVG snapshot failed/);
  assert.deepEqual([allocations, frees], [2, 2]);
  fault = undefined;
  const large = capture();
  assert.ok(large.length > 1 << 20);
  assert.ok(large.trimEnd().endsWith("</svg>"));
  assert.deepEqual([allocations, frees], [3, 3]);
  ui.resize(1, 1);
  assert.match(ui.snapshotSvg(), /viewBox="0 0 10 20"/);
});

test("plain snapshots and rendering still work without the SVG export", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_snapshot_svg: undefined } };
  });
  const ui = await Tidal.create(2, 1);
  t.after(() => ui.destroy());
  ui.text(0, 0, "ok");
  assert.equal(ui.supportsSnapshotSvg, false);
  assert.throws(() => ui.snapshotSvg(), /matching tidal\.wasm.*tidal_snapshot_svg/);
  assert.equal(ui.snapshot(), "ok");
  assert.ok(ui.render().length);
});

test("TestScreen previews pending images as cells without consuming a placement or ANSI output", async t => {
  const deck = await ImageDeck.create({ mode: "kitty" });
  t.after(() => deck.destroy());
  // A red band above green produces half-block cells in the preview.
  const rgb = Uint8Array.from({ length: 96 * 48 * 3 }, (_, i) =>
    i % 3 === (i < 96 * 8 * 3 ? 0 : 1) ? 255 : 0);
  deck.putRGB("tile", 96, 48, rgb);
  let plain, svg, reference;
  for (const preview of [false, true]) {
    const screen = await TestScreen.create({ width: 12, height: 3, overlay: deck,
      draw(ui) {
        ui.clear();
        deck.draw(ui, "tile");
        ui.text(1, 1, "海⠇");
        if (preview) {
          plain = ui.snapshot();
          svg = ui.snapshotSvg();
        }
      },
    });
    try {
      const pending = screen.render();
      assert.throws(() => screen.snapshotSvg(), /busy/);
      const frame = await pending;
      assert.ok(frame.imageBytes > 0);
      if (preview) {
        assert.match(plain, /▀.*海/s);
        assert.match(svg, /#ff0000/);
        assert.match(svg, /#00ff00/);
        assert.match(svg, /海/);
        assert.deepEqual(frame.ansi, reference.ansi);
        assert.equal(frame.text, reference.text);
      } else reference = frame;
      assert.match(screen.snapshotSvg({ vectorDots: true }), /<circle /);
      assert.equal(screen.pending, false);
      const next = await screen.render();
      assert.equal(next.ansi.length, 0);
      assert.equal(next.imageBytes, 0);
    } finally {
      await screen.close();
    }
    assert.throws(() => screen.snapshotSvg(), /stopped/);
  }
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

test("headless assertions follow a wide caret across selection, focus and removal", async t => {
  const editor = new LineEditor({ value: "A海B" }), focus = new Focus();
  editor.select(2, 1);
  let visible = true;
  const screen = await TestScreen.create({ width: 9, height: 3, mode: "mono",
    draw(ui) {
      const next = button("Next", { id: "next" });
      const tree = visible ? column({}, view(editor, { id: "name", height: 1 }), next) : next;
      ui.region({ x: 2, y: 1 }).draw(tree, { focus });
    },
    onEvent(e) { focus.dispatch(e); },
  });
  t.after(() => screen.close());
  const first = screen.render();
  assert.throws(() => screen.cellAt(3, 1), /busy/);
  assert.throws(() => screen.textCursor, /busy/);
  assert.ok(new TextDecoder().decode((await first).ansi).endsWith("\x1b[2;4H"));
  assert.deepEqual(screen.textCursor, { x: 3, y: 1 });
  const cell = screen.cellAt(3, 1);
  assert.equal(cell.text, "海");
  assert.equal(cell.attrs, Attr.reverse | Attr.underline);
  assert.equal(screen.cellAt(4, 1).width, 0);
  assert.equal((await screen.render()).ansi.length, 0);
  screen.dispatch({ type: "focus", focused: false });
  assert.ok((await screen.render()).ansi.length);
  assert.equal(screen.cellAt(3, 1).attrs, Attr.underline);
  assert.equal((await screen.render()).ansi.length, 0);
  assert.equal(screen.textCursor, null);
  screen.dispatch({ type: "focus", focused: true });
  await screen.render();
  assert.deepEqual(screen.textCursor, { x: 3, y: 1 });
  screen.press("right");
  await screen.render();
  assert.deepEqual(screen.textCursor, { x: 5, y: 1 });
  screen.press("tab");
  await screen.render();
  assert.equal(focus.id, "next");
  assert.equal(screen.textCursor, null);
  assert.equal((await screen.render()).ansi.length, 0);
  screen.press("tab");
  await screen.render();
  assert.deepEqual(screen.textCursor, { x: 5, y: 1 });
  visible = false;
  await screen.render();
  assert.equal(screen.textCursor, null);
});

test("TestScreen composites Kitty attachment layers and falls back to cells on mono or older Wasm", async t => {
  const deck = await ImageDeck.create({mode: "kitty"});
  t.after(() => deck.destroy());
  deck.putRGB("tile", 96, 48, new Uint8Array(96 * 48 * 3).fill(255));
  let hidden = true;
  const options = { width: 12, height: 3, overlay: deck, draw(ui) {
    ui.clear();
    deck.draw(ui, "tile");
    if (hidden) ui.fill(0, 0, 12, 3, "!");
  } };
  const s = await TestScreen.create(options);
  assert.equal((await s.render()).imageBytes, 0);
  hidden = false;
  assert.ok((await s.render()).imageBytes > 0);
  await s.close();
  const mono = await TestScreen.create({ ...options, mode: "mono" });
  const frame = await mono.render();
  assert.equal(frame.imageBytes, 0);
  assert.match(frame.text, /@/);
  await mono.close();
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, _tidal_images_begin: undefined } };
  });
  const legacy = await TestScreen.create(options);
  assert.equal((await legacy.render()).imageBytes, 0);
  assert.equal(legacy.cellAt(0, 0).bg, 0xffffff);
  await legacy.close();
});

test("on-demand animation is scoped to one manual draw and uses the fastest request", async t => {
  let ask;
  const screen = await TestScreen.create({
    draw(ui, frame) {
      assert.equal(frame.reducedMotion, false);
      if (ask) { assert.equal(ask(), false); return; }
      ask = frame.requestFrame;
      for (const n of [0, 1.5, -1, 241, NaN, Infinity, "60"]) assert.throws(() => ask(n), RangeError);
      assert.ok(ask(1));
      assert.ok(ask());
      assert.ok(ask(120));
      assert.ok(ask(20));
    },
    overlay: {
      prepare() { assert.equal(ask(), false); },
      async present() {},
      async close() {},
    },
  });
  t.after(() => screen.close());
  const first = await screen.render();
  assert.equal(first.requestedFps, 120);
  assert.equal(first.time, 0);
  assert.equal(screen.pending, true);
  const last = await screen.render(1 / first.requestedFps);
  assert.equal(last.requestedFps, 0);
  assert.equal(last.time, 1 / 120);
  assert.equal(screen.pending, false);
  assert.equal(ask(), false);
  assert.equal(screen.pending, false);
});

test("manual frames honor focus and reduced motion without changing the clock", async t => {
  await assert.rejects(TestScreen.create({ reducedMotion: 1, draw() {} }), /boolean reducedMotion/);
  for (const reducedMotion of [true, false]) {
    let stop = false;
    const screen = await TestScreen.create({ reducedMotion, draw(ui, frame) {
      assert.equal(frame.reducedMotion, reducedMotion);
      if (stop) frame.stop();
      assert.equal(frame.requestFrame(), !stop && !reducedMotion && frame.focused);
    } });
    t.after(() => screen.close());
    screen.dispatch({ type: "focus", focused: false });
    assert.equal((await screen.render(1)).requestedFps, 0);
    assert.equal(screen.pending, false);
    screen.dispatch({ type: "focus", focused: true });
    const frame = await screen.render(2);
    assert.equal(frame.time, 3);
    assert.equal(frame.requestedFps, reducedMotion ? 0 : 60);
    assert.equal(screen.pending, !reducedMotion);
    stop = true;
    assert.equal((await screen.render()).requestedFps, 0);
    assert.equal(screen.pending, false);
  }
});

test("restyle preserves a pending Kitty pane and does not trigger a repeat upload", async t => {
  const deck = await ImageDeck.create({ mode: "kitty" });
  t.after(() => deck.destroy());
  deck.putRGB("tile", 96, 48, new Uint8Array(96 * 48 * 3).fill(255));
  const screen = await TestScreen.create({ width: 12, height: 3, overlay: deck, draw(ui) {
    ui.clear();
    deck.draw(ui, "tile");
    ui.restyle({ bg: 0x204060, opacity: 128, add: Attr.reverse });
    assert.equal(ui.cellAt(4, 1), null);
  } });
  try {
    assert.ok((await screen.render()).imageBytes > 0);
    assert.equal((await screen.render()).imageBytes, 0);
  } finally { await screen.close(); }
});

test("a manually resized TestScreen cannot confirm a stale focused button before render", async t => {
  const focus = new Focus();
  let actions = 0;
  const screen = await TestScreen.create({
    width: 12, height: 2,
    draw(ui) { ui.draw(button("Save", { id: "save", onActivate() { actions++; } }), { focus }); },
    onEvent(event) { focus.dispatch(event); },
  });
  t.after(() => screen.close());
  await screen.render();
  screen.resize(8, 1);
  screen.press("enter");
  assert.equal(actions, 0);
  await screen.render();
  screen.press("enter");
  assert.equal(actions, 1);
  await screen.close();
  focus.dispatch({ type: "key", code: "enter" });
  assert.equal(actions, 1);
});

test("close disposes once, after placements and before screen resources, even on failure", async () => {
  for (const failOverlay of [false, true]) {
    const steps = [];
    let draft, surface;
    const screen = await TestScreen.create({
      overlay: {
        present: assert.fail,
        async close() {
          steps.push("overlay");
          if (failOverlay) throw new Error("overlay failed");
        },
      },
      draw(ui) {
        surface = ui;
        draft = ui.textArea({ value: "海" });
        throw new Error("partial draw");
      },
      onDispose(ui) {
        assert.equal(ui, surface);
        steps.push(draft.value, ui.measure("海"));
        throw new Error("cleanup failed");
      },
    });
    await assert.rejects(screen.render(), /partial draw/);
    await assert.rejects(screen.close(), failOverlay ? /overlay failed/ : /cleanup failed/);
    await screen.close();
    assert.deepEqual(steps, ["overlay", "海", 2]);
    assert.equal(surface.sizeRevision, undefined);
  }
});

test("onDispose requires synchronous cleanup even when no frames have run", async () => {
  await assert.rejects(TestScreen.create({ draw: assert.fail, onDispose: false }), /onDispose/);
  let surface;
  const screen = await TestScreen.create({
    draw: assert.fail,
    async onDispose(ui) { surface = ui; throw Error("observed rejection"); },
  });
  await assert.rejects(screen.close(), /onDispose must be synchronous/);
  assert.equal(surface.sizeRevision, undefined);
  await screen.close();
});

test("focusedInput keeps redraw and focus notifications but rejects interrupted pastes", async t => {
  await assert.rejects(TestScreen.create({ draw() {}, focusedInput: "yes" }), /focusedInput/);
  const events = [];
  let redraw;
  const app = await TestScreen.create({
    focusedInput: true,
    draw(grid, frame) { redraw = frame.redraw; },
    onEvent(e) { events.push(e.focused ?? e.text); },
  });
  t.after(() => app.close());
  const delayed = () => {
    const paste = { type: "paste", text: "save", truncated: false };
    tagInput(paste, inputSequence());
    return paste;
  };
  await app.render();
  const interrupted = delayed();
  app.dispatch({ type: "focus", focused: false });
  await app.render();
  const hidden = delayed();
  app.press("enter");
  app.paste("save");
  assert.equal(app.pending, false);
  redraw();
  assert.equal(app.pending, true);
  app.dispatch({ type: "focus", focused: true });
  app.dispatch(interrupted);
  app.dispatch(hidden);
  app.dispatch(delayed());
  app.paste("visible");
  app.dispatch({ type: "focus", focused: false });
  app.press("c", { ctrl: true });
  assert.ok(app.stopped);
  assert.deepEqual(events, [false, true, "save", "visible", false]);
});

test("focusedInput tracks each mouse button separately across focus changes", async t => {
  const events = [];
  const app = await TestScreen.create({
    focusedInput: true, draw() {},
    onEvent(e) { if (e.type === "mouse") events.push(e.kind + " " + e.button); },
  });
  t.after(() => app.close());
  const mouse = (kind, button) => app.dispatch({ type: "mouse", kind, button, x: 0, y: 0 });
  mouse("release", "none");
  mouse("move", "right");
  mouse("press", "middle");
  app.dispatch({ type: "focus", focused: false });
  mouse("press", "right");
  mouse("press", "wheel_up");
  app.dispatch({ type: "focus", focused: true });
  mouse("release", "middle");
  mouse("move", "right");
  mouse("press", "left");
  mouse("press", "right");
  mouse("release", "left");
  mouse("move", "left");
  mouse("move", "right");
  mouse("release", "none");
  mouse("release", "right");
  assert.deepEqual(events, ["press middle", "press left", "press right", "release left", "move right", "release none"]);
  events.length = 0;
  mouse("press", "middle");
  mouse("move", "none");
  mouse("release", "middle");
  mouse("press", "left");
  app.resize(12, 2);
  mouse("release", "left");
  assert.deepEqual(events, ["press middle", "move none", "press left"]);
});

test("blur removes focus and press cues without changing modal history or arming a late release", async t => {
  const focus = new Focus(), recorder = new ViewRecorder(), actions = [];
  const action = id => button(id, { id, height: 1, activateOn: "release", onActivate() { actions.push(id); } });
  let open = false;
  const screen = await TestScreen.create({ width: 22, height: 6, mode: "mono",
    draw(ui) {
      const base = column({}, action("First"), action("Open"));
      ui.draw(open ? stack({}, base, modal({ id: "dialog", width: 16, height: 5 },
        action("Save"), action("Cancel"))) : base, { focus, recorder });
    },
    onEvent(e) { focus.dispatch(e); },
  });
  t.after(() => screen.close());
  await screen.render();
  screen.press("tab");
  open = true;
  await screen.render();
  for (const id of ["Save", "Cancel"]) {
    const { x, y } = focus.bounds(id);
    const pointer = { type: "mouse", button: "left", x, y };
    screen.dispatch({ ...pointer, kind: "press" });
    await screen.render();
    assert.equal(focus.pressedId, id);
    assert.ok(screen.cellAt(x, y).attrs & Attr.underline);
    screen.dispatch({ type: "focus", focused: false });
    screen.press("tab");
    screen.press("enter");
    assert.ok((await screen.render()).ansi.length);
    assert.equal(focus.id, id);
    assert.equal(focus.modalId, "dialog");
    assert.equal(focus.capturedId, undefined);
    assert.equal(screen.cellAt(x, y).attrs, 0);
    assert.ok(recorder.records.every(r => !r.focused && !r.captured && !r.pressed));
    screen.dispatch({ type: "focus", focused: true });
    screen.dispatch({ ...pointer, kind: "release" });
    await screen.render();
    assert.equal(screen.cellAt(x, y).attrs, Attr.bold | Attr.reverse);
    assert.equal(recorder.records[recorder.find(id)].focused, true);
    assert.deepEqual(actions, []);
  }
  screen.press("enter");
  assert.deepEqual(actions, ["Cancel"]);
  open = false;
  await screen.render();
  assert.equal(focus.id, "Open");
});

test("blur keeps scrolled editors in place and hides their carets even with a key-only router", async t => {
  const focus = new Focus(), line = new LineEditor({ value: "abcdefghij" });
  let area, custom;
  const screen = await TestScreen.create({ width: 6, height: 3, focusedInput: true,
    draw(ui) {
      area ??= ui.textArea({ value: "a\nb\nabcdefghij" });
      ui.draw(column({},
        view(line, { id: "line", height: 1 }),
        view(area, { id: "area", height: 1 }),
        view((_, bounds) => { custom = bounds.focused; }, { id: "custom", focusable: true, height: 1 })),
      { focus });
    },
    onEvent(e) { if (e.type !== "focus") focus.dispatch(e); },
  });
  t.after(() => screen.close());
  await screen.render();
  for (const editor of [line, area]) {
    screen.press("left");
    screen.paste("cut", true);
    const before = await screen.render(), cursor = screen.textCursor;
    assert.ok(cursor);
    assert.ok(screen.cellAt(cursor.x, cursor.y).attrs & Attr.reverse);
    screen.dispatch({ type: "focus", focused: false });
    screen.press("x");
    assert.equal((await screen.render()).text, before.text);
    assert.equal(screen.textCursor, null);
    assert.equal(screen.cellAt(cursor.x, cursor.y).attrs & Attr.reverse, 0);
    screen.dispatch({ type: "focus", focused: true });
    assert.equal((await screen.render()).text, before.text);
    assert.deepEqual(screen.textCursor, cursor);
    assert.equal(editor.canSubmit, false);
    screen.press("z");
    assert.ok(editor.value.endsWith("izj"));
    screen.press("tab");
    await screen.render();
  }
  for (const focused of [false, true]) {
    screen.dispatch({ type: "focus", focused });
    await screen.render();
    assert.equal(custom, focused);
    assert.equal(focus.id, "custom");
  }
});

test("VT reads share the live decoder, preserve split UTF-8 and expire Escape manually", async t => {
  const events = [];
  const s = await TestScreen.create({ draw() {}, onEvent(e) { events.push(e); }, maxPasteBytes: 4 });
  t.after(() => s.close());
  const frame = s.render();
  assert.throws(() => s.timeout(), /busy/);
  assert.throws(() => s.feed(Buffer.from("x")), /busy/);
  await frame;
  assert.throws(() => s.feed("x"), TypeError);
  s.timeout();
  s.feed(new Uint8Array());
  s.feed(Uint8Array.of(27));
  assert.equal(s.pending, false);
  s.timeout();
  s.timeout();
  assert.equal(s.pending, true);
  for (const byte of Buffer.from("東京\x1b[A\x1b[200~🦊x\x1b[201~!")) s.feed(Uint8Array.of(byte));
  assert.deepEqual(events.map(e => e.text || e.code), ["escape", "東", "京", "up", "🦊", "!"]);
  assert.equal(events[4].truncated, true);
  s.paste("unbounded");
  assert.equal(events.at(-1).truncated, false);
  assert.equal((await s.render()).time, 0);
  for (const maxPasteBytes of [-1, 1.5, 1048577])
    await assert.rejects(TestScreen.create({ draw() {}, maxPasteBytes }), /maxPasteBytes/);
});

test("a stale VT paste and adjacent CRLF never submit a replacement field", async t => {
  const focus = new Focus(), submitted = [], original = new LineEditor(), next = new LineEditor();
  let line = original;
  const s = await TestScreen.create({
    draw(ui) {
      ui.draw(view(line, { id: line === original ? "one" : "two",
        onSubmit() { submitted.push(line.value); } }), { focus });
    },
    onEvent(e) { focus.dispatch(e); },
  });
  t.after(() => s.close());
  const send = data => s.feed(Buffer.from(data));
  await s.render();
  send("\x1b[20");
  line = next;
  s.resize(40, 5);
  await s.render();
  send("0~OLD\x1b[201~\r\n!");
  assert.equal(next.value, "!");
  send("\x1b[200~");
  focus.invalidate();
  await s.render();
  send("OLD\x1b[201~\r\n");
  assert.deepEqual(submitted, []);
  send("\r"); // A later read may confirm.
  send("\x1b[200~new");
  s.resize(22, 3);
  await s.render();
  send("\x1b[201~\r");
  assert.deepEqual(submitted, ["!", "!new"]);
  assert.equal(original.value, "");
});

test("a split VT click belongs to the painted frame and a held press cancels on resize", async t => {
  const focus = new Focus(), clicked = [], cancelled = [];
  let id = "a";
  const s = await TestScreen.create({
    draw(ui) {
      ui.draw(column({},
        button("Run", { id, activateOn: "release", onActivate() { clicked.push(id); } }),
        button("Other", { id: "other", onActivate() { clicked.push("other"); } }),
      ), { focus });
    },
    onEvent(e) {
      if (e.cancelled) cancelled.push([e.x, e.y]);
      focus.dispatch(e);
    },
  });
  t.after(() => s.close());
  const down = "\x1b[<0;1;1M", up = "\x1b[<0;1;1m";
  const send = data => s.feed(Buffer.from(data));
  for (const change of ["startup", "resize", "replace", "focus"]) {
    send(down.slice(0, -1));
    if (change === "resize") s.resize(30, 4);
    if (change === "replace") { focus.invalidate(); id = "b"; }
    if (change === "focus") {
      s.dispatch({ type: "focus", focused: false });
      s.dispatch({ type: "focus", focused: true });
    }
    await s.render();
    send("M" + up + "\r\n");
    assert.deepEqual(clicked, [], change);
    assert.equal(focus.pressedId, undefined);
  }
  send(down.slice(0, -1));
  focus.focus("other");
  send("M" + up + "\r");
  assert.equal(focus.id, "other");
  assert.deepEqual(clicked, []);
  focus.focus("b");
  send(down.slice(0, -1));
  await s.render();
  send("M" + up);
  assert.deepEqual(clicked, ["b"]);
  send(down + "\x1b[<32;2;1M");
  s.resize(31, 4);
  assert.deepEqual(cancelled, [[1, 0]]);
  await s.render();
  send(up);
  send(down + up);
  assert.deepEqual(clicked, ["b", "b"]);
  send(down);
  s.dispatch({ type: "mouse", kind: "release", button: "left", x: 0, y: 0, cancelled: true });
  s.resize(32, 4);
  assert.deepEqual(cancelled, [[1, 0], [0, 0]]); // No duplicate after a direct release.
});

test("focusedInput guards incomplete raw paste across direct focus changes and inline ignores mice", async t => {
  const seen = [];
  const s = await TestScreen.create({ inlineRows: 1, focusedInput: true, draw() {},
    onEvent(e) { seen.push(e.focused ?? (e.text || e.code)); } });
  t.after(() => s.close());
  await s.render();
  s.feed(Buffer.from("\x1b[<0;1;1M\x1b[<0;1;1m\x1b[200~hidden"));
  s.dispatch({ type: "focus", focused: false });
  s.dispatch({ type: "focus", focused: true });
  s.feed(Buffer.from("\x1b[201~\r!\x1b[Ox\x1b[Iy"));
  assert.deepEqual(seen, [false, true, "!", false, true, "y"]);
});

test("VT decoding stops at Ctrl+C or stop(), rejects reentry and closes once", async () => {
  for (const quitOnCtrlC of [true, false]) {
    const seen = [];
    const s = await TestScreen.create({ draw() {}, quitOnCtrlC, onEvent(e, controls) {
      assert.throws(() => s.feed(Buffer.from("x")), /busy/);
      assert.throws(() => s.timeout(), /busy/);
      seen.push(e.text);
      if (e.ctrl) controls.stop();
    } });
    s.feed(Buffer.from("a\x03tail"));
    assert.deepEqual(seen, quitOnCtrlC ? ["a"] : ["a", "c"]);
    assert.ok(s.stopped);
    assert.throws(() => s.timeout(), /stopped/);
    await s.close();
    await s.close();
    assert.throws(() => s.feed(new Uint8Array()), /stopped/);
  }
});

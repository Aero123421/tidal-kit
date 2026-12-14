import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import test from "node:test";
import { TestScreen } from "../bindings/js/testing.js";
import { parseClock, quietHours } from "../examples/quiet-hours/picker.mjs";
import { layout } from "../examples/quiet-hours/view.mjs";

const defaults = { start: "22:30", end: "07:15", durationMinutes: 525, overnight: true };
const program = fileURLToPath(new URL("../examples/quiet-hours.mjs", import.meta.url));
const cli = (...args) => spawnSync(process.execPath, [program, ...args], { encoding: "utf8", timeout: 4000 });

test("English and Japanese guides show the same commands and actual return value", async t => {
  function examples(lang) {
    const file = new URL("../docs/QUIET-HOURS" + lang + ".md", import.meta.url);
    return readFileSync(file, "utf8").match(/```[\s\S]*?```/g);
  }
  const en = examples("");
  assert.deepEqual(en, examples(".ja"));
  const { app, screen } = await open(t);
  screen.press("enter");
  assert.ok(en.includes("```json\n" + JSON.stringify(app.accepted) + "\n```"));
});

async function open(t, options, initial) {
  const app = await quietHours(initial);
  t.after(() => app.destroy());
  let boxes;
  const screen = await TestScreen.create({ ...app, width: 96, height: 24, ...options,
    draw(ui) { app.draw(ui); boxes = layout(ui); },
  });
  t.after(() => screen.close());
  const frame = await screen.render();
  const mouse = (kind, x, y, extra) => screen.dispatch({ type: "mouse", kind, button: "left",
    x, y, ctrl: false, alt: false, shift: false, ...extra });
  function pointer(kind, minutes, fine = false) {
    const { dial, area } = boxes;
    const [x, y] = dial.at(minutes);
    const px = Math.floor((area.x + x / dial.width * area.width) * 12);
    const py = Math.floor((area.y + y / dial.height * area.height) * 24);
    mouse(kind, Math.floor(px / 12), Math.floor(py / 24), fine
      ? { pixel: { x: px, y: py, cellWidth: 12, cellHeight: 24 } } : {});
  }
  return { screen, frame, app, pointer, mouse };
}

test("strict HH:MM parsing and plain snapshots without a tty", () => {
  assert.equal(cli("-h").stdout, cli("--help").stdout);
  for (const value of ["24:00", "3:00", "18:60", "-1:23", "09:15\n", undefined]) {
    assert.equal(parseClock(value), null);
  }
  const p = cli("--start", "19:12", "--end", "02:09", "--snapshot", "18", "5");
  assert.equal(p.status, 0, p.stderr);
  assert.match(p.stdout, /19:12\n  End \+1d +02:09\n6 h 57 min/);
  assert.ok(!p.stdout.includes("\x1b"));
  for (const args of [["--start", "07:15"], ["--start", "2:45"], ["--images=sixel:0x24"], ["--snapshot", "1"],
    ["--svg", "7.5", "5"], ["--svg", "5", "0"], ["--svg", "8192", "129"], ["--svg", "18", "5", "--snapshot", "18", "5"]]) {
    const bad = cli(...args);
    assert.equal(bad.status, 1);
    assert.equal(bad.stdout, "");
    assert.match(bad.stderr, /^quiet-hours: /);
  }
});

test("wide and compact SVGs match the published cell views, including selected times", () => {
  for (const [cols, rows, name] of [["96", "24", "quiet-hours.svg"], ["18", "5", "quiet-hours-compact.svg"]]) {
    const p = cli("--svg", cols, rows);
    assert.equal(p.status, 0, p.stderr);
    assert.equal(p.stderr, "");
    assert.equal(p.stdout, readFileSync(new URL("../docs/" + name, import.meta.url), "utf8"));
    assert.ok(p.stdout.includes('viewBox="0 0 ' + (+cols * 10) + ' ' + (+rows * 20) + '"'));
    assert.ok(!p.stdout.includes("\x1b"));
    for (const label of ["22:30", "07:15", "8 h 45 min"]) assert.ok(p.stdout.includes(label));
  }
  const custom = cli("--start", "19:12", "--end", "02:09", "--svg", "18", "5");
  assert.equal(custom.status, 0, custom.stderr);
  assert.match(custom.stdout, /19:12.*02:09.*6 h 57 min/s);
});

test("resize across the dial threshold and reject an invisible confirmation", async t => {
  const { app, screen, frame } = await open(t);
  assert.equal(frame.requestedFps, 0);
  assert.equal((await screen.render()).ansi.length, 0);
  for (const [w, h] of [[17, 5], [18, 4], [1, 1], [18, 5], [44, 11], [57, 16], [78, 22], [142, 40]]) {
    screen.resize(w, h);
    const f = await screen.render();
    assert.ok(f.rows.every(line => [...line].length === w));
    if (w < 18 || h < 5) {
      screen.press("enter");
      assert.equal(screen.stopped, false);
    } else {
      for (const value of ["Quiet hours", "22:30", "07:15", "8 h 45 min", "Enter"]) assert.ok(f.text.includes(value));
    }
  }
  screen.resize(96, 24);
  assert.equal((await screen.render()).text, frame.text);
  screen.press("enter");
  assert.deepEqual(app.accepted, defaults);
});

test("mono keeps the interval, active endpoint and duration readable without artwork", async t => {
  const { app, screen, frame } = await open(t, { mode: "mono" });
  assert.doesNotMatch(frame.text, /[▀-▟]/);
  screen.press("tab");
  assert.match((await screen.render()).text, /› End · next day +07:15/);
  screen.press("right", { shift: true });
  screen.press("up");
  screen.press(" ");
  screen.press("enter");
  assert.deepEqual(app.accepted, { start: "08:16", end: "22:30", durationMinutes: 854, overnight: false });
});

test("mistyped or equal times block confirmation, even in the same packet", async t => {
  const { app, screen } = await open(t, { width: 18, height: 5 });
  for (const key of "2499") screen.press(key);
  screen.press("enter");
  assert.match((await screen.render()).text, /Invalid time/);
  screen.press("escape");
  screen.press("0");
  screen.press("enter");
  assert.match((await screen.render()).text, /0_:__/);
  for (const key of "715") screen.press(key);
  screen.press("enter");
  assert.match((await screen.render()).text, /Times must differ/);
  screen.press("left", { shift: true });
  screen.press("enter");
  assert.deepEqual(app.accepted, { start: "07:14", end: "07:15", durationMinutes: 1, overnight: false });
});

test("a clipboard range is atomic and one value replaces just the active endpoint", async t => {
  const { app, screen } = await open(t);
  for (const [text, truncated] of [["0100 – 12:60"], ["06:11-07:44", true], ["0203-0304-0506"]]) {
    screen.paste(text, truncated);
    screen.press("enter");
    const f = await screen.render();
    assert.match(f.text, /Invalid paste/);
    assert.ok(f.text.includes("22:30") && f.text.includes("07:15"));
  }
  screen.paste("2359 – 00:00\n");
  screen.press("tab");
  screen.paste("00:03");
  screen.press("enter");
  assert.deepEqual(app.accepted, { start: "23:59", end: "00:03", durationMinutes: 4, overnight: true });
});

for (const fine of [false, true]) {
  test("stationary thumb preserves minute precision, release alone can cross midnight " +
    (fine ? "in pixels" : "in cells"), async t => {
    const { app, screen, pointer } = await open(t, {}, { start: "23:32" });
    pointer("press", 1412, fine);
    pointer("release", 1412, fine);
    assert.match((await screen.render()).text, /23:32/);
    pointer("press", 1412, fine);
    pointer("release", 60, fine);
    screen.press("enter");
    assert.equal(app.accepted.overnight, false);
    assert.ok(Math.abs(parseClock(app.accepted.start) - 60) <= (fine ? 3 : 15));
  });
}

test("a press on the painted outer edge of a cell handle keeps its value", async t => {
  const { app, mouse, screen } = await open(t, {}, { start: "23:50" });
  mouse("press", 26, 2);
  mouse("release", 26, 2);
  screen.press("enter");
  assert.equal(app.accepted.start, "23:50");
});

test("blur, Escape, stale release and resize roll back a preview", async t => {
  const { app, screen, pointer } = await open(t);
  for (const mode of ["blur", "escape", "enter", "cancelled", "resize"]) {
    pointer("press", 1350);
    pointer("move", 240);
    assert.doesNotMatch((await screen.render()).text, /22:30/);
    if (mode === "enter") screen.press("enter");
    assert.equal(screen.stopped, false);
    if (mode === "blur") screen.dispatch({ type: "focus", focused: false });
    if (mode === "escape") screen.press("escape");
    if (mode === "cancelled") screen.dispatch({ type: "mouse", x: 5, y: 5, kind: "release",
      button: "left", ctrl: false, alt: false, shift: false, cancelled: true });
    if (mode === "resize") screen.resize(61, 15);
    assert.match((await screen.render()).text, /22:30/);
    pointer("release", 60);
    if (mode === "blur") screen.dispatch({ type: "focus", focused: true });
  }
  screen.press("enter");
  assert.deepEqual(app.accepted, defaults);
});

test("intervening paste or Tab cancels a pending footer confirmation", async t => {
  const { app, screen, mouse, frame } = await open(t);
  const x = frame.rows.at(-1).indexOf("Enter"), y = frame.rows.length - 1;
  mouse("press", x, y);
  screen.press("tab");
  mouse("release", x, y);
  assert.match((await screen.render()).text, /› End/);
  mouse("press", x, y);
  screen.paste("25:00");
  mouse("release", x, y);
  screen.press("enter");
  const invalid = await screen.render();
  assert.match(invalid.text, /Invalid paste/);
  assert.doesNotMatch(invalid.text, /Enter/);
  assert.match(invalid.text, /Esc Discard edit/);
  assert.equal(app.accepted, undefined);
});

test("no confirmation while blurred or between resize and draw", async t => {
  const { app, screen } = await open(t);
  screen.dispatch({ type: "focus", focused: false });
  screen.press("enter");
  assert.equal(screen.stopped, false);
  screen.dispatch({ type: "focus", focused: true });
  screen.resize(1, 1);
  screen.press("enter");
  assert.equal(screen.stopped, false);
  screen.resize(56, 12);
  await screen.render();
  screen.press("enter");
  assert.deepEqual(app.accepted, defaults);
});

test("field and footer hit spans target the displayed controls", async t => {
  const { app, screen, mouse, frame } = await open(t);
  const click = (x, y) => { mouse("press", x, y); mouse("release", x, y); };
  const y = frame.rows.findIndex(row => row.includes("End"));
  click(frame.rows[y].indexOf("End"), y);
  const hint = key => click(frame.rows.at(-1).indexOf(key), frame.rows.length - 1);
  hint("←");
  hint("↓");
  hint("Enter");
  assert.deepEqual(app.accepted, { start: "22:30", end: "06:10", durationMinutes: 460, overnight: true });
});

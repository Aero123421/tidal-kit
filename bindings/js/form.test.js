import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Focus, Tidal, themes, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const opts = { message: "検証中", status: "pending", minInput: 8 };
const line = (x, y, width) => ({ x, y, width, height: 1 });

async function screen(t) {
  const ui = await Tidal.create(20, 5);
  t.after(() => ui.destroy());
  ui.fill(0, 0, 20, 5, ".");
  return ui;
}

test("form rows return local cells and preserve input, siblings and caret across layout changes", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 1, width: 15 }).region({ x: 1, y: 1, height: 2 });
  const editor = new LineEditor({ value: "ada" });
  const focus = new Focus();
  const draw = () => pane.region(pane.formRow("名前", opts).input).draw(view(editor, { id: "name" }), { focus });
  ui.render();
  const plan = pane.measureFormRow(14, 2, "名前", opts);
  assert.deepEqual(plan, {
    label: line(2, 0, 4), input: line(0, 1, 14), message: line(8, 0, 6), marker: line(0, 0, 1),
    height: 3, stacked: true, labelClipped: false, messageClipped: false,
  });
  assert.equal(ui.measureFormRow(14, 0, "名前", opts).height, 3);
  assert.equal(ui.render().length, 0);
  assert.deepEqual(pane.formRow("名前", { ...opts, width: 100 }), plan);
  const dots = ".".repeat(20);
  assert.deepEqual(ui.snapshot().split("\n"), [dots, "..~ 名前  検証中....", dots, dots, dots]);
  draw();
  assert.deepEqual(focus.bounds(), line(2, 2, 14));
  assert.equal(focus.hit(3, 2), "name");
  assert.equal(focus.hit(3, 1), undefined);
  assert.deepEqual(ui.textCursor, { x: 5, y: 2 });
  ui.render();
  pane.formRow("名前", opts);
  assert.deepEqual(ui.textCursor, { x: 5, y: 2 });
  assert.equal(ui.render().length, 0);
  for (const kind of ["press", "release"])
    focus.dispatch({ type: "mouse", kind, button: "left", x: 3, y: 2 });
  focus.dispatch({ type: "key", code: "char", text: "!" });
  assert.equal(editor.value, "a!da");
  const wide = ui.formRow("名前", { ...opts, x: 2, y: 1, width: 15, height: 2 });
  assert.equal(ui.textCursor, null); // now under the help row
  assert.deepEqual(wide, {
    label: line(0, 0, 4), input: line(7, 0, 8), message: line(7, 1, 8), marker: line(5, 0, 1),
    height: 2, stacked: false, labelClipped: false, messageClipped: false,
  });
  assert.deepEqual(wide, ui.measureFormRow(15, 2, "名前", opts));
  ui.resize(1, 1);
  assert.equal(pane.formRow("名前", opts).height, 0);
  assert.equal(plan.input.width, 14);
});

test("aligned labels, light theme, stable validation geometry and tiny widths", async t => {
  const ui = await screen(t);
  const theme = themes.highContrastLight;
  const options = { theme, labelWidth: 5, minInput: 8, reserveMessage: true };
  const base = ui.formRow("A", options);
  assert.deepEqual(base.input, line(8, 0, 12));
  assert.equal(base.height, 2);
  ui.setTextCursor(10, 0);
  for (const [status, mark] of [["pending", "~"], ["valid", "+"], ["invalid", "!"], ["normal", " "]]) {
    const current = ui.formRow("名前", { ...options, status, message: "Check" });
    assert.deepEqual(current.input, base.input);
    assert.equal(ui.cellAt(6, 0).text, mark);
    assert.equal(ui.cellAt(6, 0).attrs, status === "normal" ? 0 : Attr.bold | (status === "invalid" ? Attr.reverse : 0));
    assert.equal(ui.cellAt(8, 1).fg, status === "invalid" ? theme.accent : theme.muted);
    assert.equal(ui.cellAt(1, 1).bg, theme.bg);
    assert.equal(ui.cellAt(8, 0).text, ".");
    assert.deepEqual(ui.textCursor, { x: 10, y: 0 });
  }
  const tiny = ui.formRow("名前", { ...opts, x: 18, width: 8, height: 1 });
  assert.deepEqual(tiny.input, line(0, 0, 2));
  assert.equal(tiny.marker.width, 0);
  assert.ok(tiny.messageClipped && tiny.labelClipped);
  assert.equal(ui.measureFormRow(0, 8192, "A").height, 0);
  assert.equal(ui.measureFormRow(16, 2, "海", { minInput: 0 }).stacked, true);
  assert.equal(ui.measureFormRow(17, 2, "海").stacked, false);
  assert.equal(ui.measureFormRow(8192, 3, "X", { labelWidth: 0xffffffff }).stacked, true);
});

test("form arguments are atomic, snapshots outlive scratch and option getters may resize or destroy", async t => {
  const ui = await screen(t);
  ui.render();
  for (const bad of [null, [], { status: "unknown" }, { minInput: -1 }, { labelWidth: 0x100000000 },
    { theme: 1 }, { theme: { muted: -1 } }, { reserveMessage: 1 }, { message: false }, { width: 3.5 },
    { message: "\udfff" }, { message: "海".repeat(350000) }, { message: "x".repeat(1 << 20) }])
    assert.throws(() => ui.formRow("x", bad));
  for (const label of [1, "\ud800", "a".repeat(1048577)]) assert.throws(() => ui.formRow(label));
  assert.throws(() => ui.measureFormRow(8193, 1, "x"), RangeError);
  assert.throws(() => ui.measureFormRow(1, -1, "x"), RangeError);
  const plan = ui.measureFormRow(15, 2, "名前", opts);
  ui.measureFormRow(8192, 0, "a", { message: "x".repeat((1 << 20) - 1) });
  assert.deepEqual(plan.input, line(7, 0, 8));
  assert.equal(ui.render().length, 0);
  const pane = ui.region({ x: 2 });
  const layout = pane.formRow("A", { get status() { ui.resize(3, 2); return "pending"; } });
  assert.deepEqual(layout.input, line(0, 1, 1));
  assert.throws(() => pane.formRow("A", { get message() { ui.destroy(); return ""; } }), /closed/);
  assert.throws(() => pane.measureFormRow(10, 1, "A"), /closed/);
});

test("the two-field guide keeps one click map and Tab order across a narrow resize", async () => {
  const { readFileSync } = await import("node:fs");
  const { execFileSync } = await import("node:child_process");
  const recipe = name => readFileSync(new URL(name, import.meta.url), "utf8")
    .split("```js\n").find(block => block.includes('const fields = ["From", "To"]')).split("\n```")[0];
  const source = recipe("README.md");
  assert.equal(source, recipe("README.ja.md"));
  async function drive(app) {
    const { TestScreen } = await import("tidal-kit/testing");
    const { strict: check } = await import("node:assert");
    const screen = await TestScreen.create({ ...app, width: 32, height: 6 });
    const click = id => {
      const { x, y } = focus.bounds(id);
      for (const kind of ["press", "release"])
        screen.dispatch({ type: "mouse", kind, button: "left", x, y });
    };
    try {
      await screen.render();
      check.equal(focus.id, "From");
      click("To");
      screen.paste("Kyoto");
      screen.press("enter");
      check.equal(screen.stopped, false);
      screen.press("tab");
      check.equal(focus.id, "From");
      screen.resize(15, 6);
      const { rows } = await screen.render();
      check.match(rows[4], /^Kyoto/);
      click("From");
      screen.paste("東京");
      screen.press("tab");
      check.equal(focus.id, "To");
      screen.resize(15, 1);
      await screen.render();
      screen.press("enter");
      check.equal(screen.stopped, false);
      screen.resize(32, 6);
      check.match((await screen.render()).rows[0], /From.*東京/);
      click("From");
      screen.press("enter");
      check.equal(screen.stopped, true);
    } finally { await screen.close(); }
  }
  const program = drive.toString() + "\n" + source.replace("await runApp(", "await drive(");
  execFileSync(process.execPath, ["--input-type=module", "-e", program], { cwd: new URL(".", import.meta.url) });
});

import test from "node:test";
import assert from "node:assert/strict";
import { Attr, DesignSystem, Tidal } from "tidal-kit";

async function screen(t) {
  const ui = await Tidal.create(96, 6);
  t.after(() => ui.destroy());
  ui.fill(0, 0, 96, 6, ".");
  return ui;
}

test("systems are immutable snapshots that can be copied to another screen", async t => {
  const ui = await screen(t), other = await screen(t);
  assert.ok(ui.supportsWorkspace);
  assert.throws(() => new DesignSystem(), TypeError);
  const options = { density: "spacious", insetCells: 0, theme: { ...ui.themePreset("paper") },
    styles: { title: { fg: 0x225599, add: Attr.italic, remove: Attr.bold } } };
  const system = ui.designSystem(options);
  assert.equal(system, ui.designSystem(system));
  assert.equal(ui.designSystem(), ui.designSystem());
  assert.deepEqual(ui.designSystem().theme, ui.themePreset("harbor"));
  assert.equal("insetCells" in ui.designSystem(), false);
  assert.equal("bg" in system.styles.title, false);
  assert.deepEqual(ui.designSystem().spacing(96), { inset: 1, gap: 2 });
  assert.deepEqual(system.spacing(1), { inset: 0, gap: 0 });
  assert.deepEqual(system.spacing(96), { inset: 0, gap: 3 });
  const expected = { fg: 0x225599, bg: system.theme.bg, attrs: Attr.italic };
  options.theme.bg = 0;
  options.styles.title.fg = 0;
  assert.deepEqual(system.style("title"), expected);
  for (const object of [system, system.theme, system.styles, system.styles.title])
    assert.ok(Object.isFrozen(object));
  for (const part of ["body", "title", "secondary", "accent", "rule", "row", "marker", "lineNumber",
    "match", "success", "warning", "danger", "field", "button", "tab", "header", "footer"]) {
    const customized = ui.designSystem({ styles: { [part]: { fg: 7, bg: 0, add: Attr.dim, remove: 63 } } });
    assert.deepEqual(customized.style(part, { hovered: true, disabled: true }), { fg: 7, bg: 0, attrs: Attr.dim });
  }
  ui.destroy();
  assert.throws(() => system.style("title"), /closed/);
  const local = other.designSystem(system);
  assert.notEqual(local, system);
  assert.deepEqual(local.style("title"), expected);
  other.workspaceHeading({}, { title: "Notes" }, system);
  assert.equal(other.cellAt(0, 0).fg, expected.fg);
});

test("measure in absolute cells and paint in nested local coordinates", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 1, width: 92 }).region({ x: 2, y: 1, height: 4 });
  assert.equal(pane.supportsWorkspace, true);
  const s = pane.designSystem({ gapCells: 0, styles: { header: { bg: 0x554433 } } });
  const area = { x: 3, y: 1, width: 79, height: 4 };
  assert.deepEqual(s.split(area), { list: area, detail: null });
  assert.deepEqual(s.split(area, { detailOnly: true }), { list: { ...area, width: 0 }, detail: area });
  assert.deepEqual(s.split({ ...area, width: 80 }), {
    list: { ...area, width: 32 }, detail: { ...area, x: 35, width: 48 },
  });
  const inside = pane.workspacePanel({}, "Notes", s);
  assert.deepEqual(inside, { x: 4, y: 2, width: 88, height: 2 });
  pane.workspaceHeading({ x: 1, y: 1, width: 88 }, { title: "é.md", context: "src/", meta: "1 of 9" }, s);
  assert.equal(ui.cellAt(5, 2).bg, 0x554433);
  assert.equal(ui.cellAt(4, 3).text, " ");
  const label = "report.2026.東京.annual.txt";
  const row = { label, match: ui.find(label, "東京"), meta: "22 KB", selected: true };
  const measured = s.measureRow({ ...inside, y: 3, width: 13, height: 1 }, row);
  assert.equal(measured.labelCells, ui.measure(label));
  assert.equal(measured.clipped, true);
  assert.equal(measured.meta.width, 0);
  assert.deepEqual(pane.workspaceRow({ x: 1, y: 2, width: 13 }, row, s), measured);
  assert.ok(ui.snapshot().includes("東京"));
  assert.equal(ui.cellAt(2, 1).text, ".");
  assert.equal(ui.cellAt(93, 1).text, ".");
  assert.equal(ui.cellAt(4, 5).text, ".");
  ui.resize(16, 3);
  assert.deepEqual(pane.workspaceRow({ y: 1 }, row, s), s.measureRow({ x: 3, y: 2, width: 13, height: 1 }, row));
});

test("UTF-8 offsets retain the whole combining sequence, flags and joined emoji", async t => {
  const ui = await screen(t);
  const s = ui.designSystem({ insetCells: 0, styles: { match: { fg: 0x123456 } } });
  for (const [glyph, query, width] of [["e\u0301", "e", 1], ["🇯🇵", "🇵", 2], ["👩‍💻", "💻", 2]]) {
    const label = "start:" + glyph + "after";
    const match = ui.find(label, query);
    assert.ok(match);
    const layout = ui.workspaceRow({ width }, { label, match }, s);
    assert.equal(layout.clipped, true);
    assert.equal(ui.cellAt(0, 0).text, glyph);
    assert.equal(ui.cellAt(0, 0).fg, 0x123456);
    assert.equal(ui.cellAt(width, 0).text, ".");
  }
});

test("invalid workspace data leaves cells and text cursor intact", async t => {
  const ui = await screen(t), s = ui.designSystem();
  const area = { x: 0, y: 0, width: 80, height: 6 };
  ui.setTextCursor(2, 0);
  const before = ui.snapshotSvg();
  for (const options of [null, [], { density: 0 }, { insetCells: -1 }, { gapCells: 8193 }, { styles: null },
    { styles: { typo: {} } }, { styles: { body: { opacity: 256 } } }, { styles: { field: { add: 64 } } },
    { styles: { rule: { fg: 0x1000000 } } }])
    assert.throws(() => ui.designSystem(options));
  assert.throws(() => s.style("text"), RangeError);
  assert.throws(() => s.style("body", { hovered: 1 }), TypeError);
  assert.throws(() => s.split({ ...area, x: 8192 }), RangeError);
  assert.throws(() => s.split(area, { minimum: 53 }), RangeError);
  assert.throws(() => s.split(area, { percent: 101 }), RangeError);
  assert.throws(() => s.split(area, { detailOnly: 1 }), TypeError);
  assert.throws(() => s.measureRow(area, { label: "a\n" }), RangeError);
  assert.throws(() => ui.workspaceHeading({}, { title: "a", context: "\r" }), RangeError);
  assert.throws(() => ui.workspacePanel({}, "x\n"), RangeError);
  assert.throws(() => ui.workspaceRow({}, { label: "海", match: { start: 1, end: 2 } }), RangeError);
  assert.throws(() => ui.workspaceRow({}, { label: "x", match: { start: 0, end: 2 } }), RangeError);
  assert.throws(() => ui.workspaceRow({}, { label: "海".repeat(350000) }), RangeError);
  assert.equal(ui.snapshotSvg(), before);
  assert.deepEqual(ui.textCursor, { x: 2, y: 0 });
  ui.workspaceRow({}, { label: "ok" });
  assert.equal(ui.textCursor, null);
});

test("reentrant options resolve before borrowing memory and clipping", async t => {
  const ui = await screen(t), region = ui.region({ x: 2 });
  const result = region.workspaceRow({}, {
    get label() { ui.text(0, 5, "x".repeat(20000)); ui.resize(8, 3); return "海"; },
    get meta() { ui.workspaceHeading({}, { title: "notes" }); return ""; },
  });
  assert.equal(result.label.width, 4);
  assert.equal(ui.cellAt(3, 0).text, "海");
  assert.throws(() => region.workspaceHeading({}, { get title() { ui.destroy(); return "closed"; } }), /closed/);
});

test("compact focus survives a full-width Unicode match without color", async t => {
  const ui = await screen(t), system = ui.designSystem({ density: "compact" });
  for (const label of ["海", "東京", "東京".repeat(6)]) {
    const width = label.length * 2, match = ui.find(label, label);
    const row = { label, match, selected: true, hovered: true };
    const before = ui.workspaceRow({ width }, row, system);
    const idle = Array.from({ length: width }, (_, x) => ui.cellAt(x, 0));
    assert.deepEqual(ui.workspaceRow({ width }, { ...row, focused: true }, system), before);
    for (const [x, cell] of idle.entries()) {
      assert.equal(cell.attrs, Attr.bold | Attr.reverse);
      assert.deepEqual(ui.cellAt(x, 0), { ...cell, attrs: cell.attrs | Attr.underline });
    }
  }
});

test("the job list guide preserves selection when the preview takes focus and drops metadata on narrow rows", async () => {
  const { readFileSync } = await import("node:fs");
  const { execFileSync } = await import("node:child_process");
  const recipe = (file, title) => readFileSync(new URL(file, import.meta.url), "utf8")
    .split("## " + title + "\n")[1].split("```js\n")[1].split("\n```")[0];
  const source = recipe("README.md", "Split a list and preview");
  assert.equal(source, recipe("README.ja.md", "一覧と詳細を画面幅に合わせる"));
  const program = source.replace("console.log(ui.snapshot());",
    "console.log(JSON.stringify([ui.snapshot(), ui.cellAt(1, 2), ui.cellAt(1, 1)]));");
  const output = execFileSync(process.execPath, ["--input-type=module", "-e", program],
    { cwd: new URL(".", import.meta.url), encoding: "utf8" });
  const frames = output.trim().split("\n").map(line => JSON.parse(line));
  assert.deepEqual(frames.map(([text]) => text.indexOf("\n")), [79, 80, 16]);
  for (const [text, marker, other] of frames) {
    assert.match(text, /Build.*\n│ Deploy/);
    assert.notEqual(marker.bg, other.bg);
  }
  assert.deepEqual(frames.map(([, marker]) => !!(marker.attrs & Attr.reverse)), [true, false, true]);
  assert.deepEqual(frames.map(([text]) => text.includes("Waiting for approval")), [false, true, false]);
  assert.deepEqual(frames.map(([text]) => /Deploy +42 s/.test(text)), [true, true, false]);
});

test("status facts compact by priority, preserve source indices and draw inside nested regions", async t => {
  const ui = await screen(t);
  const s = ui.designSystem({ gapCells: 1, insetCells: 6,
    styles: { success: { fg: 0x123456, add: Attr.italic }, secondary: { fg: 0xabcdef } } });
  const pane = ui.region({ x: 1, y: 1 }).region({ x: 2, y: 1, width: 15 });
  const facts = [{ text: "Ready", short: "R", part: "success", priority: 2 },
    { text: "東京", trailing: true, priority: 1 }, { text: "Log" }];
  const area = { x: 4, y: 2, width: 10, height: 2 };
  const slot = (x, width, form = "full") => ({ bounds: { x, y: 2, width, height: 1 }, form });
  const hidden = { form: "hidden", bounds: { x: 0, y: 0, width: 0, height: 0 } };
  ui.render();
  const measured = s.measureStatus(area, facts);
  assert.deepEqual(measured, [slot(4, 1, "short"), slot(10, 4), slot(6, 3)]);
  assert.equal(ui.render().length, 0);
  assert.deepEqual(pane.workspaceStatus({ x: 1, width: 10 }, facts, s), measured);
  assert.deepEqual(ui.cellAt(4, 2), { text: "R", width: 1, ...s.style("success") });
  assert.equal(ui.cellAt(10, 2).fg, 0xabcdef);
  assert.equal(ui.cellAt(4, 3).text, ".");
  assert.equal(ui.cellAt(14, 2).text, ".");
  assert.deepEqual(s.measureStatus({ ...area, width: 6 }, facts), [slot(4, 1, "short"), slot(6, 4), hidden]);
  assert.deepEqual(pane.workspaceStatus({ x: 1 }, facts, s), [slot(4, 5), slot(14, 4), slot(10, 3)]);
  assert.deepEqual(s.measureStatus({ ...area, height: 0 }, facts), [hidden, hidden, hidden]);
  assert.deepEqual(ui.workspaceStatus(area, [], s), []);
  assert.equal(ui.cellAt(4, 2).text, " ");
});

test("status reservations collapse together and measurement survives scratch growth", async t => {
  const ui = await screen(t), s = ui.designSystem({ gapCells: 1 });
  const facts = [{ text: "e\u0301", reserveCells: 3 }, { text: "👩🏽‍💻", reserveCells: 4 }, { text: "x" }];
  const draw = width => ui.workspaceStatus({ width }, facts, s);
  const wide = draw(10);
  assert.deepEqual(draw(9).map(slot => slot.bounds.x), [0, 2, 5]);
  const bound = { x: 0, y: 0, width: 8192, height: 1 };
  const full = Array(64).fill({ text: "海", priority: 255 });
  assert.equal(s.measureStatus(bound, full)[63].bounds.x, 189);
  const large = [{ text: "海".repeat(349525), short: "x" }];
  assert.equal(s.measureStatus(bound, large)[0].form, "short");
  assert.deepEqual(wide.map(slot => slot.bounds.x), [0, 4, 9]);
  assert.deepEqual(wide.map(slot => slot.bounds.width), [1, 2, 1]);
  const pane = ui.region({ x: 2 });
  const fresh = pane.workspaceStatus({}, [{ get text() { ui.resize(6, 2); return "海"; }, trailing: true }]);
  assert.deepEqual(fresh[0].bounds, { x: 4, y: 0, width: 2, height: 1 });
  assert.throws(() => s.measureStatus(bound, [{ get text() { ui.destroy(); return "x"; } }]), /closed/);
});

test("invalid status facts never change cells or cursor, including invisible facts", async t => {
  const ui = await screen(t);
  ui.setTextCursor(1, 0);
  const before = ui.snapshotSvg();
  for (const bad of [null, {}, Array(1), [{}], [null], [{ text: "x", short: null }], [{ text: "x", trailing: 1 }]])
    assert.throws(() => ui.workspaceStatus({}, bad), TypeError);
  for (const bad of [Array(65).fill({ text: "x" }), [{ text: "海".repeat(349525), short: "xx" }],
    ...["", " ", "a\tb", "a\n", "a\u007f", "a\u0080", "a\u2028", "a\u2029", "a\udfff"].map(text => [{ text }]),
    ...[{ part: "typo" }, { priority: 256 }, { priority: -1 }, { reserveCells: 8193 },
      { short: " " }, { short: "\r" }, { short: "\ud800" }].map(extra => [{ text: "x", ...extra }])])
    assert.throws(() => ui.workspaceStatus({ width: 1 }, bad), RangeError);
  assert.equal(ui.snapshotSvg(), before);
  assert.deepEqual(ui.textCursor, { x: 1, y: 0 });
});

test("older workspace modules still support rows without status facts", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_workspace_status: undefined } };
  });
  const ui = await screen(t);
  const s = ui.designSystem();
  assert.throws(() => ui.workspaceStatus({}, []), /matching/);
  assert.throws(() => s.measureStatus(ui.region(), []), /matching/);
  assert.equal(ui.workspaceRow({}, { label: "ok" }, s).labelCells, 2);
});

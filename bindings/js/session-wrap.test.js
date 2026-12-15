import { test } from "node:test";
import assert from "node:assert/strict";
import { Tidal } from "tidal-kit";
import { SessionView, Transcript } from "tidal-kit/session";
import { wrap } from "./session-wrap.js";

async function screen(t) {
  const ui = await Tidal.create(120, 32);
  t.after(() => ui.destroy());
  return ui;
}

const entry = (text, kind = "tool") => ({ seq: 1, text, kind });
const content = row => row.omittedText ?? row.spans.map(s => s.text).join("");
const source = rows => rows.map((r, i) => (i && r.first ? "\n" : "") + content(r)).join("");

function check(ui, body) {
  const { rows, w, gutter, entry } = body;
  assert.equal(source(rows), entry.text.replace(/\t/g, " "));
  for (const row of rows) {
    assert.ok(row.used <= w - gutter);
    assert.ok(row.gutter.length < (gutter || 1));
    if (!row.oversize) assert.equal(ui.measure(content(row)), row.used);
  }
}

test("incremental and fresh layout agree across Markdown edits, fences and diff counters", async t => {
  const ui = await screen(t);
  const cases = [
    ["message", ["# 判定\n", "**" + "答".repeat(60), "**", "\n~~~di", "ff\n@@ -9,2 +99,2 @@",
      "\n-元", "\n+新\n 確認\n~~", "~", " trailing", "\n~~~\n", "- [x] 完", "了"]],
    ["diff", ["@@ -1,2 +3,", "2 @@\n-旧", "版".repeat(130), "\n+新版", "\n 確認",
      "\n@@ -100001 +20", "0001 @@\n-old\n+new"]],
    ["tool", ["a".repeat(200), "\t", "か", "\u3099", "👩", "🏽", "‍", "💻", "🇯", "🇵",
      "日".repeat(120), "\n一行\n", "abc\n終"]],
    ["note", ["**", "x".repeat(210), "**", "\u0301", " *", "a", "*", "\n", "~~~", "\n# a\n~~~"]],
  ];
  for (const [kind, parts] of cases) for (const width of [1, 6, 34, 72]) {
    let previous, text = "";
    for (const part of parts) {
      text += part;
      const value = entry(text, kind);
      const body = wrap(ui, value, width, previous);
      assert.deepEqual(body.rows, wrap(ui, value, width).rows);
      check(ui, body);
      previous = body;
    }
  }
});

test("bounded segmentation agrees with the host at UTF-16 window boundaries", async t => {
  const ui = await screen(t);
  const segmenter = new Intl.Segmenter("ja", { granularity: "grapheme" });
  const mixed = "🇯🇵🇨🇦🇳👩🏽‍💻🏳️‍🌈ｶﾞか\u3099e\u0301葛\u{e0100}1️⃣👨‍👩‍👧‍👦한🧑🏻‍❤️‍💋‍🧑🏼";
  for (const prefix of [247, 252, 253, 254, 255, 256, 257]) {
    const text = "x".repeat(prefix) + mixed.repeat(25) + "\ufeff終";
    const breaks = new Set([...segmenter.segment(text)].map(s => s.index));
    const body = wrap(ui, entry(text), 13);
    check(ui, body);
    for (const row of body.rows) assert.ok(breaks.has(row.offset), "split cluster at " + row.offset);
  }
  const acrossSpan = wrap(ui, entry("**abc**\u0301xyz", "message"), 7);
  assert.equal(content(acrossSpan.rows[0]), "**abc**\u0301");
  assert.equal(acrossSpan.rows[0].spans[0].text, "**abc**\u0301");
});

test("a changed cluster can move back one row and a giant cluster never clips its neighbors", async t => {
  const ui = await screen(t);
  const before = wrap(ui, entry("abcdefg👩‍"), 3);
  const value = entry(before.entry.text + "💻");
  const after = wrap(ui, value, 3, before);
  assert.deepEqual(after.rows, wrap(ui, value, 3).rows);
  assert.equal(content(after.rows.at(-1)), "g👩‍💻");
  const giant = "a" + "\u0301".repeat(65000);
  const body = wrap(ui, entry("前" + giant + "後"), 28);
  check(ui, body);
  assert.equal(body.rows.length, 3);
  assert.equal(body.rows[1].omittedText, giant);
  assert.equal(body.rows[1].spans[0].text, "…");
  assert.ok(body.rows[1].oversize && body.rows[1].omitted);
  assert.equal(body.rows[2].spans[0].text, "後");
});

test("six through ten digits stay unambiguous, including counters and tab-separated hunk headers", async t => {
  const ui = await screen(t);
  const small = wrap(ui, entry("@@ -1 +2 @@\n a", "diff"), 42);
  const six = wrap(ui, entry(small.entry.text + "\n@@ -100001 +200001 @@\n-old\n+new", "diff"), 42, small);
  assert.equal(small.gutter, 12);
  assert.equal(six.gutter, 14);
  assert.equal(six.rows.at(-2).gutter.trim(), "100001");
  assert.equal(six.rows.at(-1).gutter.trim(), "200001");
  const value = entry("@@\t-999999999,2 +123456789,2 @@\n row1\n row2" + "水".repeat(20), "diff");
  const body = wrap(ui, value, 34);
  check(ui, body);
  assert.equal(body.gutter, 22);
  assert.ok(body.rows.some(r => r.gutter === "1000000000  123456790"));
  assert.equal(body.rows.at(-1).gutter, "");
  const narrow = wrap(ui, value, 33, body);
  assert.equal(narrow.gutter, 0);
  check(ui, narrow);
});

test("cache invalidates on revised source, kind, width and rolling prefix", async t => {
  const ui = await screen(t);
  const initial = entry(("**前**\n").repeat(12) + "最終");
  const old = wrap(ui, initial, 28);
  const same = wrap(ui, { ...initial, state: "done" }, 28, old);
  assert.equal(same.rows, old.rows);
  for (const [value,w] of [[entry(initial.text.replace("前", "後")),28], [entry(initial.text, "note"),28],
    [initial,29], [{ ...initial, omittedBytes: 100 },28], [{ ...initial, seq: 2 },28]]) {
    const result = wrap(ui, value, w, old);
    assert.deepEqual(result.rows, wrap(ui, value, w).rows);
    assert.notEqual(result.rows[0], old.rows[0]);
  }
});

test("rolling UTF-8 logs reuse complete lines across coalesced updates", async t => {
  const ui = await screen(t);
  for (const kind of ["tool", "message"]) for (const w of [1, 11, 72]) {
    const text = "👩🏽‍💻か\u3099\t🇯🇵\n\n**判定** e\u0301\n".repeat(8) + "尾";
    const log = new Transcript({ maxEntryBytes: Buffer.byteLength(text) });
    const id = "stream";
    let old = wrap(ui, log.push({ id, text, kind }), w);
    for (const delta of ["é", "中", "👩🏽‍", "💻", "\n".repeat(8), "か\u3099".repeat(10)]) {
      log.push({ id, delta });
      const value = log.push({ id, delta: "追記" });
      const body = wrap(ui, value, w, old);
      assert.deepEqual(body, wrap(ui, value, w));
      assert.ok(body.rows.some(row => old.rows.includes(row)));
      old = body;
    }
  }
});

test("rolling source respects fence state, diff counters and replacement text", async t => {
  const ui = await screen(t);
  for (const [kind, prefix, rest] of [
    ["message", "~~~js\n", "abc\n**plain**\n~~~\n"],
    ["message", "x", "~~~js\n**verbatim**\n~~~\n"],
    ["message", "前", "後\n~~~diff\n@@ -7,2 +8,2 @@\n abc\n-def\n+"],
    ["diff", "@@ -7,2 +8,2 @@\n", " abc\n-def\n+"],
    ["tool", "古", "first\nsecond\nlast"],
  ]) {
    const old = wrap(ui, entry(prefix + rest, kind), 40);
    const text = rest.replace("second", "changed") + "追記";
    const value = { ...entry(text, kind), omittedBytes: Buffer.byteLength(prefix) };
    assert.deepEqual(wrap(ui, value, 40, old), wrap(ui, value, 40));
  }
});

test("indexed pages distinguish a soft wrap from a new logical line", async t => {
  const ui = await screen(t);
  for (const [text, more, first] of [["日".repeat(4096), "字", false],
    ["a\n".repeat(4095) + "a", "\nb", true], ["a".repeat(8192), "b", false]]) {
    const exact = wrap(ui, entry(text), 2);
    assert.equal(exact.rows.length, 4096);
    assert.equal(source(exact.rows), text);
    const extra = wrap(ui, entry(text + more), 2, exact);
    assert.equal(extra.total, 4097);
    const end = extra.window(ui, 4095, 2).rows.at(-1);
    assert.equal(content(end), more.trim());
    assert.equal(end.first, first);
  }
});

test("appends remeasure the active tail, including after coalesced updates", async t => {
  const ui = await screen(t);
  const view = new SessionView();
  const log = view.transcript;
  const measure = ui.measure.bind(ui);
  let calls = 0, largest = 0;
  ui.measure = value => { calls++; largest = Math.max(largest, value.length); return measure(value); };
  for (const [id,kind,text] of [
    ["json", "tool", JSON.stringify({result: "判定".repeat(10200)})],
    ["paragraphs", "message", ("日".repeat(100) + "\n").repeat(203)],
    ["mixed", "message", "🌊か\u3099英".repeat(4500)],
  ]) {
    log.push({ id, kind, text });
    if (kind === "tool") view.toggle();
    view.draw(ui);
    ui.render();
    calls = largest = 0;
    for (const delta of ["追", "記", "👩‍", "💻"]) log.push({ id, delta });
    view.draw(ui);
    assert.ok(ui.render().length);
    assert.ok(calls < 100 && largest < 512, "measure calls " + calls + ", largest " + largest);
  }
});

test("indexed append replays a provisional line even when a grapheme shrinks it under the cap", async t => {
  const ui = await screen(t);
  const bulk = "a\n".repeat(4096);
  const initial = wrap(ui, entry(bulk + "x"), 3);
  const updated = wrap(ui, entry(bulk + "xy"), 3, initial);
  assert.equal(content(updated.window(ui, 4096, 1).rows.at(-1)), "xy");
  for (const prefix of ["a\n".repeat(4095), "a".repeat(4095 * 3)]) {
    const old = wrap(ui, entry(prefix + "g👩‍"), 3);
    assert.equal(old.total, 4097);
    const value = entry(prefix + "g👩‍💻");
    const after = wrap(ui, value, 3, old);
    assert.deepEqual(after.rows, wrap(ui, value, 3).rows);
  }
});

test("large entries keep one bounded page, row offsets and sparse parser state", async t => {
  const ui = await screen(t);
  const text = "\n".repeat(256 * 1024);
  const body = wrap(ui, entry(text), 28);
  assert.equal(body.total, text.length + 1);
  assert.equal(body.starts.byteLength, 4 * body.total);
  assert.ok(body.checkpoints.length <= Math.ceil(body.total / 128));
  for (const row of [0, 4090, 4100, 51000, body.total - 20, 8000, 0]) {
    const page = body.window(ui, row, 20);
    assert.equal(page, body.page);
    assert.ok(page.rows.length <= 64);
    assert.equal(page, body.window(ui, row, 15));
    assert.equal(source(page.rows.slice(row - page.start, row - page.start + 20)), "\n".repeat(19));
  }
});

test("distant pages recover fenced code, links and both hunk counters", async t => {
  const ui = await screen(t);
  const markdown = wrap(ui, entry("```js\n" + "x\n".repeat(5000) +
    "**verbatim**\n```\n[docs](https://example.org)", "message"), 40);
  const last = markdown.window(ui, 5001, 3).rows.slice(-3);
  assert.deepEqual(last.map(row => row.spans[0].kind), ["code", "fence", "link"]);
  const diff = wrap(ui, entry("@@ -30,5001 +50,5001 @@\n" + " context\n".repeat(5000) +
    "-old\n+new", "diff"), 40);
  const [left, right] = diff.window(ui, 5001, 2).rows.slice(-2);
  assert.equal(left.gutter.trim(), "5030");
  assert.equal(right.gutter.trim(), "5050");
  assert.equal(left.kind, "removed");
  assert.equal(right.kind, "added");
});

test("an indexed Unicode line remeasures only its provisional tail on append", async t => {
  const ui = await screen(t);
  let text = Array.from({ length: 5200 }, (_, i) => String.fromCharCode(0x4e00 + i) + "か\u3099").join("") + "👩‍";
  let body = wrap(ui, entry(text), 4);
  const measure = ui.measure.bind(ui);
  let calls = 0;
  ui.measure = s => { calls++; return measure(s); };
  for (const delta of ["💻", "!", "\nstart", " again"]) {
    body = wrap(ui, entry(text += delta), 4, body);
    assert.ok(body.window(ui, body.total - 10, 10).rows.length <= 64);
  }
  assert.ok(calls < 160, "measure calls " + calls);
  const fresh = wrap(ui, entry(text), 4);
  assert.deepEqual(body.starts, fresh.starts);
  const last = body.window(ui, body.total - 10, 10);
  assert.match(source(last.rows), /👩‍💻!\nstart again$/);
});

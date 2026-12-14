import { test } from "node:test";
import assert from "node:assert/strict";
import { Focus, Tidal, button, column, view } from "tidal-kit";
import { TestScreen } from "tidal-kit/testing";
import { Transcript, SessionView } from "tidal-kit/session";

const key = (code, options) => ({ type: "key", code, text: "", ...options });
const char = (text, options) => key("char", { text, ...options });
const paste = text => ({ type: "paste", text, truncated: false });
const mouse = (x, y, kind = "press", button = "left") => ({ type: "mouse", x, y, kind, button });

async function screen(t, width = 80, height = 16) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  return ui;
}

// Read the full frame produced by the real Wasm renderer, ignoring ANSI styles.
function frame(ui, view, bounds) {
  ui.invalidate();
  view.draw(ui, bounds);
  return Buffer.from(ui.render()).toString().replace(/\x1b\[[\d;?]*[a-zA-Z]/g, "");
}

test("agent events update a frozen snapshot in place by ID, accounting for UTF-8", () => {
  const log = new Transcript();
  const start = log.push({ id: "検索", agent: "調査班", kind: "tool", title: "資料", state: "waiting", image: 2 });
  const other = log.push({ text: "並行処理" });
  const update = log.push({ id: "検索", state: "running", delta: "進捗\r\n" });
  const done = log.push({ id: "検索", state: "done", delta: "完了🎉", image: null });
  assert.ok(Object.isFrozen(done));
  assert.equal(start.state, "waiting");
  assert.equal(update.image, 2);
  assert.equal(update.text, "進捗\n");
  assert.deepEqual(done, {
    id: "検索", seq: start.seq, agent: "調査班", kind: "tool", title: "資料", state: "done",
    image: undefined, text: "進捗\n完了🎉", bytes: Buffer.byteLength("検索調査班資料進捗\n完了🎉"),
  });
  assert.equal(log.length, 2);
  assert.equal(log.bytes, done.bytes + other.bytes);
  assert.equal(log.at(0), done);
  assert.equal(log.at(-1), other);
  assert.equal(log.get("検索"), done);
  const version = log.version;
  assert.equal(log.push({ id: "検索", delta: "" }), done);
  assert.equal(log.version, version);
});

test("ring wraps many times, forgets old IDs and never reuses a sequence after clear", () => {
  const log = new Transcript({ maxEntries: 3 });
  const first = log.push({ id: "先頭" });
  for (let i = 1; i <= 100; i++) log.push({ id: String(i), text: "行" + i });
  assert.equal(log.evicted, 98);
  assert.equal(log.length, 3);
  assert.equal(log.get("先頭"), undefined);
  assert.equal(log.indexOf(first.seq), -1);
  assert.equal(log.at(-4), undefined);
  assert.equal(log.at(3), undefined);
  for (let i = 0; i < 3; ++i) {
    assert.equal(log.at(i), log.get(String(i + 98)));
    assert.equal(log.indexOf(log.at(i).seq), i);
  }
  const last = log.at(-1);
  log.clear();
  assert.deepEqual([log.bytes, log.evicted, log.length], [0, 0, 0]);
  assert.equal(log.get(last.id), undefined);
  assert.ok(log.push({ id: last.id }).seq > last.seq);
  assert.equal(log.indexOf(last.seq), -1);
});

test("an oversized replacement cannot evict its own entry", () => {
  const log = new Transcript({ maxBytes: 12 });
  const entries = ["a", "b", "c"].map(id => log.push({ id, agent: "", text: "あ" }));
  const revision = log.version;
  assert.throws(() => log.push({ id: "b", text: "あ12345" }), RangeError);
  assert.equal(log.version, revision);
  assert.equal(log.evicted, 0);
  entries.forEach((entry, i) => assert.equal(log.at(i), entry));
  const changed = log.push({ id: "b", delta: "1234" });
  assert.equal(log.at(0), changed);
  assert.equal(log.at(1), entries[2]);
  assert.equal(log.get("a"), undefined);
  assert.equal(log.bytes, 12);
  assert.equal(log.evicted, 1);
  log.push({ id: "a", agent: "", text: "いろは" });
  assert.equal(log.evicted, 3);
  assert.equal(log.bytes, 10);
});

test("malformed events cannot mutate the log or inject terminal controls", () => {
  for (const options of [{ maxEntries: 0 }, { maxBytes: NaN }, { maxEntryBytes: 262145 }])
    assert.throws(() => new Transcript(options), RangeError);
  const log = new Transcript({ maxEntryBytes: 12 });
  const saved = log.push({ id: "a", agent: "a\nb", title: "c\td", text: "\u001b\t\r\ud800" });
  assert.deepEqual([saved.agent, saved.title, saved.text], ["a b", "c d", "�\t\n�"]);
  const revision = log.version;
  for (const record of [
    null, [], { id: "" }, { id: "\x00" }, { id: "\ud800" }, { kind: "invalid" },
    { state: "oops" }, { image: 0 }, { image: 1.5 }, { agent: 1 }, { text: "あ".repeat(5) },
    { delta: "x" }, { id: "a", delta: "x", text: "" }, { id: "a", delta: "x".repeat(262145) },
    { imageKey: "missing" }, { image: 1, imageKey: "" }, { image: 1, imageKey: "\n" },
  ]) assert.throws(() => log.push(record));
  assert.equal(log.version, revision);
  assert.equal(log.at(0), saved);
});

test("search wraps in both directions and selection uses UTF-8 byte limits including separators", () => {
  const log = new Transcript();
  assert.equal(log.find("abc"), -1);
  log.push({ agent: "開発", text: "か\u3099" });
  log.push({ title: "第二" });
  log.push({ text: "AがB" });
  assert.equal(log.find("開発", -1), 0);
  assert.equal(log.find("第二"), 1);
  assert.equal(log.find("が", 1, -1), 0);
  assert.equal(log.find("が", -1, -1), 2);
  assert.equal(log.find("aがb", 3), 2);
  assert.equal(log.find(""), -1);
  assert.throws(() => log.find("a", 0, 0), RangeError);
  assert.equal(log.selection(2, 1, 13), "第二\n\nAがB");
  assert.throws(() => log.selection(1, 2, 12), RangeError);
  assert.throws(() => log.selection(-1), RangeError);
});

test("pinning survives appends, refuses expired copy targets and recovers on draw", async t => {
  const ui = await screen(t);
  const log = new Transcript({ maxEntries: 3 });
  const copies = [];
  const view = new SessionView(log, { onCopy: text => copies.push(text) });
  assert.equal(view.index, -1);
  assert.equal(view.selection(), "");
  assert.match(frame(ui, view), /Waiting for events/);
  for (const text of ["甲", "乙", "丙"]) log.push({ text });
  assert.ok(view.following);
  assert.ok(view.handle(key("home")));
  view.handle(key("down", { shift: true }));
  frame(ui, view);
  view.handle(char("y"));
  assert.deepEqual(copies, ["甲\n\n乙"]);
  log.push({ text: "丁" });
  assert.equal(view.index, 0);
  assert.equal(view.selected.text, "乙");
  assert.throws(() => view.selection(), RangeError);
  view.handle(char("y"));
  assert.equal(copies.length, 1);
  log.push({ text: "戊" });
  assert.match(frame(ui, view), /Oldest retained entry/);
  assert.equal(view.selection(), "丙");
  log.clear();
  frame(ui, view);
  assert.ok(view.following);
  assert.equal(view.selected, undefined);
});

test("tool folding tracks streaming updates, errors and ID reuse", async t => {
  const ui = await screen(t);
  const log = new Transcript({ maxEntries: 1 });
  const view = new SessionView(log);
  log.push({ id: "run", kind: "tool", state: "running", title: "検査", text: "詳細" });
  assert.doesNotMatch(frame(ui, view), /詳細/);
  view.handle(key("enter"));
  assert.match(frame(ui, view), /詳細/);
  log.push({ id: "run", state: "done", delta: "あり" });
  assert.match(frame(ui, view), /詳細あり/);
  view.handle(char(" "));
  assert.ok(view.collapsed(view.selected));
  log.push({ text: "別の作業" });
  log.push({ id: "run", state: "error", kind: "tool", text: "失敗" });
  assert.match(frame(ui, view), /失敗/);
});

test("search mode consumes shortcuts, opens folded tools, repeats, cancels and returns to live", async t => {
  const ui = await screen(t);
  const view = new SessionView();
  view.transcript.push({ kind: "tool", text: "ログ\n".repeat(30) + "ここで検出Q" });
  view.transcript.push({ text: "検出q" });
  view.transcript.push({ text: "終端" });
  assert.ok(view.handle(char("/")));
  assert.equal(view.editing, "find");
  view.handle(paste("検出"));
  assert.ok(view.handle(char("q")));
  assert.match(frame(ui, view), /検出q/);
  view.handle(key("enter"));
  assert.equal(view.index, 0);
  assert.equal(view.query, "検出q");
  assert.match(frame(ui, view), /ここで検出Q/);
  view.handle(char("n"));
  assert.equal(view.index, 1);
  view.handle(char("p"));
  assert.equal(view.index, 0);
  view.handle(char("/"));
  view.handle(char("変更"));
  view.handle(key("escape"));
  assert.equal(view.query, "検出q");
  view.handle(key("escape"));
  assert.equal(view.query, "");
  view.handle(key("escape"));
  assert.ok(view.following);
  assert.equal(view.handle(key("escape")), false);
  assert.equal(view.find("該当なし"), false);
  assert.match(frame(ui, view), /No matches/);
});

test("composition handles Japanese input, cancellation and callback ownership", async t => {
  const ui = await screen(t);
  const log = new Transcript();
  assert.equal(new SessionView(log).handle(char(":")), false);
  const submitted = [];
  const view = new SessionView(log, { onSubmit: text => submitted.push(text) });
  log.push({ text: "最初" });
  assert.equal(view.handle(char("q")), false);
  assert.equal(view.handle(char("t", { ctrl: true })), false);
  view.handle(char(":"));
  view.handle(char("取消"));
  view.handle(key("escape"));
  view.handle(char(":"));
  assert.equal(view.editing, "compose");
  view.handle(char("画面"));
  view.handle(paste("を確認\n"));
  view.handle(char("q"));
  log.push({ text: "応答" });
  assert.equal(view.index, 0);
  assert.match(frame(ui, view), /画面を確認 q/);
  view.handle(key("enter"));
  assert.deepEqual(submitted, ["画面を確認 q"]);
  assert.equal(view.editing, "");
  assert.ok(view.following);
  assert.equal(view.index, 1);
  view.handle(char("t"));
  assert.equal(view.theme, "dark");
});

test("page keys first scroll a long message, then move across events", async t => {
  const ui = await screen(t, 44, 10);
  const view = new SessionView();
  view.transcript.push({ text: "前の記録" });
  view.transcript.push({ text: Array.from({ length: 12 }, (_, i) => "行-" + (i + 1)).join("\n") });
  assert.match(frame(ui, view), /9–12 \/ 12.*行-9.*行-12/);
  view.handle(key("page_up"));
  assert.match(frame(ui, view), /5–8 \/ 12.*行-5.*行-8/);
  view.handle(key("page_up"));
  assert.match(frame(ui, view), /1–4 \/ 12.*行-1.*行-4/);
  view.handle(key("page_down"));
  assert.match(frame(ui, view), /5–8 \/ 12/);
  view.handle(key("page_up"));
  view.handle(key("page_up"));
  assert.equal(view.index, 0);
  view.handle(key("end"));
  assert.ok(view.following);
  assert.match(frame(ui, view), /行-12/);
});

test("mouse coordinates use the viewport origin, reject stale targets and release on focus loss", async t => {
  const ui = await screen(t);
  const view = new SessionView(new Transcript({ maxEntries: 3 }));
  for (const text of ["一", "二", "三"]) view.transcript.push({ text });
  const box = { x: 5, y: 1, width: 50, height: 15 };
  frame(ui, view, box);
  assert.equal(view.handle(mouse(4, 3)), false);
  assert.ok(view.handle(mouse(10, 3)));
  assert.ok(view.handle(mouse(10, 9, "move")));
  assert.equal(view.selection(), "一\n\n二\n\n三");
  view.handle({ type: "focus", focused: false });
  assert.equal(view.handle(mouse(10, 3, "move")), false);
  assert.ok(view.handle(mouse(10, 9, "press", "wheel_up")));
  assert.equal(view.selection(), "二");
  assert.ok(view.handle(mouse(10, 3)));
  assert.equal(view.handle(mouse(10, 9, "move", "none")), false);
  assert.equal(view.handle(mouse(10, 9, "move")), false);
  assert.equal(view.handle(mouse(10, 9, "release", "none")), false);
  assert.equal(view.selection(), "一");
  assert.ok(view.handle(mouse(7, 3)));
  assert.ok(view.collapsed(view.selected));
  view.handle(mouse(7, 3, "release"));
  assert.equal(view.handle(mouse(10, 6, "move")), false);
  view.transcript.push({ text: "四" });
  assert.equal(view.handle(mouse(10, 3)), false);
});

test("Wasm frame shows Markdown, diff line numbers and no changes at idle", async t => {
  const ui = await screen(t, 80, 18);
  const log = new Transcript();
  const view = new SessionView(log, { title: "検証" });
  log.push({ text: "# 見出し\n**本文**\n```zig\nconst a = 1;\n```" });
  log.push({ kind: "diff", text: "@@ -7,2 +22,2 @@\n 確認\n-前\n+後" });
  const params = { subtitle: "整理中" };
  assert.match(frame(ui, view, params), /検証.*整理中.*見出し.*本文.*const a = 1;.*7 +22 +確認.*8 +-前.*23 \+後/);
  view.draw(ui, params);
  assert.equal(ui.render().length, 0);
  ui.resize(34, 16);
  const narrow = frame(ui, view);
  assert.match(narrow, /確認.*-前.*\+後/);
  assert.doesNotMatch(narrow, /23 +\+後/);
});

test("compact panes, border cases and resize avoid impossible line ranges", async t => {
  const ui = await screen(t, 48, 9);
  const view = new SessionView();
  view.transcript.push({ text: "一" });
  view.transcript.push({ text: "二" });
  for (const bounds of [{ x: -1 }, { y: 1.1 }, { width: 49 }, { height: 10 }])
    assert.throws(() => view.draw(ui, bounds), RangeError);
  for (const width of [0, 1, 33, 34, 48]) for (const height of [0, 1, 8, 9]) {
    const output = frame(ui, view, { width, height });
    assert.doesNotMatch(output, /(?:1–0|2–1) \/ 1/);
  }
  view.select(0);
  assert.doesNotMatch(frame(ui, view), /1–0 \/ 1/);
  ui.resize(1, 1);
  assert.match(frame(ui, view), /S/);
  ui.resize(34, 9);
  assert.match(frame(ui, view), /一/);
});

test("image deck belongs to the host and follows selection, pane visibility and zoom", async t => {
  const ui = await screen(t, 106, 16);
  const calls = [];
  const deck = {
    mode: "kitty",
    draw(target, id, rect) {
      assert.equal(target, ui);
      calls.push([id, rect]);
      return false;
    },
  };
  const view = new SessionView(undefined, { deck, imageLabel: n => "画像" + n });
  view.transcript.push({ text: "初期画像" });
  view.transcript.push({ text: "添付画像", image: 3 });
  view.image = 1;
  assert.match(frame(ui, view), /画像3.*Kitty.*No preview/);
  assert.deepEqual(calls.pop(), ["3", { x: 61, y: 4, cols: 43, rows: 9 }]);
  view.select(0);
  assert.equal(view.image, 1);
  view.handle(char("i"));
  frame(ui, view);
  assert.equal(calls.length, 0);
  view.handle(char("z"));
  const full = frame(ui, view, { x: 2, y: 1, width: 60, height: 12 });
  assert.doesNotMatch(full, /初期画像/);
  assert.deepEqual(calls.pop(), ["1", { x: 4, y: 5, cols: 56, rows: 5 }]);
  view.handle(key("escape"));
  assert.match(frame(ui, view, { width: 60 }), /初期画像/);
  assert.equal(calls.length, 0);
});

test("rendering a deep selection visits just the local window", async t => {
  const ui = await screen(t);
  const log = new Transcript({ maxEntries: 8192 });
  for (let i = 0; i < 5000; i++) log.push({ text: "イベント" + i });
  const view = new SessionView(log);
  view.select(3185);
  const at = log.at.bind(log);
  let reads = 0;
  log.at = index => { reads++; return at(index); };
  assert.match(frame(ui, view), /イベント3185/);
  assert.ok(reads < 100, "visited " + reads + " records for a 16-row viewport");
});

test("rejected queries preserve the previous search and leave the editor usable", async t => {
  const ui = await screen(t);
  const view = new SessionView();
  view.transcript.push({ text: "対象" });
  assert.ok(view.find("対象"));
  for (const invalid of ["x".repeat(1025), "字".repeat(342), "\r\n", "\u2028", "\ud800", "a\u200c", "b\u202ec"]) {
    assert.throws(() => view.find(invalid), RangeError);
    assert.equal(view.query, "対象");
  }
  view.transcript.push({ text: "another entry" });
  view.select(1);
  view.handle(char("/"));
  view.handle(paste("字".repeat(342)));
  assert.match(frame(ui, view), /Input rejected/);
  view.handle(key("enter"));
  assert.equal(view.query, "対象");
  assert.equal(view.index, 1);
  assert.equal(view.editing, "");
});

test("wrapped Japanese and emoji stay intact when resizing and replacing the renderer", async t => {
  const narrow = await screen(t, 34, 10);
  const wide = await screen(t, 80, 10);
  const view = new SessionView();
  const segment = "か\u3099🇯🇵👩🏽‍💻終";
  const full = "x".repeat(27) + segment;
  view.transcript.push({ text: full });
  const wrapped = frame(narrow, view);
  assert.ok(wrapped.includes(segment));
  assert.ok(!wrapped.includes(full));
  assert.ok(frame(wide, view).includes(full));
  wide.resize(34, 10);
  assert.equal(frame(wide, view), wrapped);
  narrow.destroy();
  assert.throws(() => view.draw(narrow), /closed/);
  assert.equal(frame(wide, view), wrapped);
});

test("copy errors remain local and oversized selections never invoke the callback", async t => {
  const ui = await screen(t);
  const log = new Transcript();
  log.push({ text: "本体" });
  let count = 0;
  const view = new SessionView(log, { onCopy() { count++; throw new Error("利用不可"); } });
  frame(ui, view);
  view.handle(char("y"));
  assert.match(frame(ui, view), /利用不可/);
  log.push({ text: "a".repeat(16385) });
  frame(ui, view);
  view.handle(char("y"));
  assert.match(frame(ui, view), /Selection too long/);
  assert.equal(count, 1);
  assert.ok(view.following);
});

test("CRLF can span deltas for one ID interleaved with other updates", () => {
  const log = new Transcript();
  log.push({ id: "a", delta: "甲\r" });
  log.push({ id: "b", delta: "\n乙" });
  log.push({ id: "a", delta: "" });
  log.push({ id: "a", state: "running" });
  log.push({ id: "a", delta: "\n丙\r" });
  log.push({ id: "a", delta: "丁\r\n" });
  assert.equal(log.get("a").text, "甲\n丙\n丁\n");
  assert.equal(log.get("b").text, "\n乙");
});

test("a search hit across a soft wrap scrolls to the matching lines", async t => {
  const ui = await screen(t, 34, 10);
  const view = new SessionView();
  view.transcript.push({ text: "冒頭\n".repeat(8) + "あ".repeat(13) + "東京" });
  assert.ok(view.find("東京"));
  assert.match(frame(ui, view), /あ{13}東 +京/);
});

test("live tail follows a delta past the 4096-row layout budget", async t => {
  const ui = await screen(t);
  const view = new SessionView();
  view.transcript.push({ id: "log", text: "a\n".repeat(4095) + "最終行" });
  const exact = frame(ui, view);
  assert.match(exact, /最終行/);
  assert.doesNotMatch(exact, /Split this entry/);
  view.transcript.push({ id: "log", delta: "\n追加" });
  assert.match(frame(ui, view), /4097.*最終行.*追加/);
});

test("a final delta retains the diagnostic, state and exact omission count on a small screen", async t => {
  const ui = await screen(t, 34, 9);
  const view = new SessionView();
  const log = view.transcript;
  const start = log.push({ id: "run", kind: "tool", state: "running", text: "x".repeat(65532) });
  const result = log.push({ id: "run", state: "error", delta: "2 failed\n" });
  assert.equal(result.seq, start.seq);
  assert.equal(result.state, "error");
  assert.equal(result.omittedBytes, 5);
  assert.equal(result.text, "x".repeat(65527) + "2 failed\n");
  assert.equal(log.bytes, 65536 + Buffer.byteLength("runAgent"));
  assert.match(frame(ui, view), /error +truncated 5 B.*2 failed/);
  view.handle(key("enter"));
  assert.match(frame(ui, view), /▸.*error +truncated/);
  assert.equal(log.push({ id: "run", state: "done" }).omittedBytes, 5);
  assert.equal(log.push({ id: "run", text: "reset" }).omittedBytes, undefined);
});

test("rolling deltas never split a scalar, exceed the shared budget, or evict their own ID", () => {
  const log = new Transcript({ maxBytes: 12, maxEntryBytes: 8 });
  const add = id => log.push({ id, agent: "", text: "あ" });
  add("a");
  const target = add("b"), last = add("c");
  const result = log.push({ id: "b", delta: "12345", state: "error" });
  assert.equal(result.seq, target.seq);
  assert.equal(log.at(-1), last);
  assert.equal(log.latest, result);
  assert.equal(log.evicted, 1);
  assert.equal(result.text, "12345");
  assert.equal(result.omittedBytes, 3);
  assert.equal(log.bytes, 10);
  const more = log.push({ id: "b", delta: "👩\uFEFF完\r" });
  assert.equal(more.text, "\uFEFF完\n");
  assert.equal(more.omittedBytes, 12);
  assert.equal(log.bytes, 12);
  assert.equal(log.push({ id: "b", delta: "\n" }), more);
  log.clear();
  assert.equal(log.latest, undefined);
  const tiny = new Transcript({ maxEntryBytes: 1 });
  assert.equal(tiny.push({ id: "s", delta: "完" }).text, "");
  assert.equal(tiny.get("s").omittedBytes, 3);
});

test("live follows effective updates, reading stays pinned and announces changes", async t => {
  const ui = await screen(t, 90, 15);
  const view = new SessionView();
  const log = view.transcript;
  log.push({ id: "reply", text: "Start ", state: "running" });
  for (let i = 1; i <= 9; i++) log.push({ kind: "tool", title: "Call " + i });
  const result = log.push({ id: "reply", delta: "FINAL_RESULT", state: "done" });
  assert.equal(view.selected, result);
  assert.match(frame(ui, view), /Live +1 \/ 10.*FINAL_RESULT/);
  view.select(5);
  const pinned = view.selected;
  log.push({ id: "reply", delta: "!" });
  assert.equal(view.selected, pinned);
  assert.match(frame(ui, view), /Updated +Read +6 \/ 10/);
  view.handle(key("end"));
  assert.match(frame(ui, view), /Live +1 \/ 10.*FINAL_RESULT!/);
  log.push({ id: "last", text: "later" });
  log.push({ id: "reply", delta: "" });
  assert.equal(view.selected.id, "last");
});

test("Y, Enter and mouse use the visible snapshot and reject stale revisions", async t => {
  const ui = await screen(t);
  const copies = [];
  const view = new SessionView(undefined, { onCopy: text => copies.push(text) });
  const log = view.transcript;
  const first = log.push({ id: "old", text: "First" });
  view.handle(char("y"));
  assert.deepEqual(copies, []);
  frame(ui, view);
  const second = log.push({ text: "Unpainted" });
  view.handle(char("y"));
  assert.deepEqual(copies, ["First"]);
  view.handle(key("enter"));
  assert.equal(view.collapsed(first), true);
  assert.equal(view.collapsed(second), false);
  frame(ui, view);
  log.push({ id: "old", text: "Changed" });
  assert.equal(view.handle(mouse(2, 2)), false);
  view.handle(key("enter"));
  assert.equal(view.collapsed(view.selected), true);
  view.handle(char("y"));
  assert.deepEqual(copies, ["First"]);
  assert.match(frame(ui, view), /Selection changed/);
  view.handle(char("y"));
  assert.deepEqual(copies, ["First", "Changed"]);
  frame(ui, view, { width: 18 });
  view.handle(char("y"));
  assert.equal(copies.length, 2);
});

test("Y rejects a range changed between draw and dispatch, including an interior replacement", async t => {
  const ui = await screen(t);
  const copies = [];
  const view = new SessionView(undefined, { onCopy: text => copies.push(text) });
  for (const id of ["a", "b", "c"]) view.transcript.push({ id, text: id });
  view.select(0);
  frame(ui, view);
  view.select(2, true);
  view.handle(char("y"));
  assert.deepEqual(copies, []);
  frame(ui, view);
  view.transcript.push({ id: "b", text: "new" });
  view.handle(char("y"));
  assert.deepEqual(copies, []);
  frame(ui, view);
  view.handle(char("y"));
  assert.deepEqual(copies, ["a\n\nnew\n\nc"]);
});

test("diff identification preserves every digit across large hunk boundaries", async t => {
  const ui = await screen(t, 90, 15);
  const view = new SessionView();
  view.transcript.push({ kind: "diff",
    text: "@@ -100001 +200001 @@\n-old\n+new\n@@ -999999999,2 +1,2 @@\n a\n b" });
  assert.match(frame(ui, view), /100001 +-old.*200001 +\+new.*1000000000 +2 +b/);
});

test("search advances by normalized occurrence, across entries, on resize and in reverse", async t => {
  const ui = await screen(t, 90, 15);
  const view = new SessionView();
  view.transcript.push({ text: "other-が" });
  view.transcript.push({ kind: "tool", text: Array.from({ length: 40 },
    (_, i) => i === 5 ? "A-か\u3099が" : i === 34 ? "B-が" : "line " + i).join("\n") });
  assert.ok(view.find("が"));
  assert.match(frame(ui, view), /A-.*L6 C3/);
  view.handle(char("n"));
  assert.match(frame(ui, view), /A-.*L6 C4/);
  view.handle(char("n"));
  assert.match(frame(ui, view), /B-が.*L35 C3/);
  ui.resize(34, 9);
  assert.match(frame(ui, view), /B-が.*L35 C3/);
  view.handle(char("n"));
  assert.equal(view.index, 0);
  view.handle(char("p"));
  assert.match(frame(ui, view), /B-が.*L35 C3/);
  view.handle(key("escape"));
  assert.equal(view.collapsed(view.selected), true);
  view.handle(key("escape"));
  assert.ok(view.following);
});

test("a source match beyond the styled row budget is visible at its actual position", async t => {
  const ui = await screen(t);
  const view = new SessionView();
  view.transcript.push({ text: "x\n".repeat(4096) + "needle" });
  assert.ok(view.find("needle"));
  assert.match(frame(ui, view), /needle.*L4097 C1/);
  assert.equal(view.find("Split this entry"), false);
});

test("capture keys are immutable deck addresses, separate from ordinals and fallback keys", async t => {
  const ui = await screen(t, 110, 16);
  const calls = [];
  let status;
  const deck = { mode: "cells", draw(_ui, key) { calls.push(key); return true; } };
  const view = new SessionView(undefined, { deck, imageLabel: (n, key) => n + "/" + key,
    imageStatus: (_slot, key) => key === "one" ? status : undefined });
  const log = view.transcript;
  view.setImage(2, "fallback");
  const first = log.push({ id: "a", image: 1, imageKey: "one" });
  assert.equal(first.bytes, Buffer.byteLength("aAgentone"));
  assert.equal(log.push({ id: "a", delta: "!" }).imageKey, "one");
  log.push({ image: 1, imageKey: "two" });
  view.select(0);
  assert.match(frame(ui, view), /1\/one/);
  assert.equal(calls.pop(), "one");
  status = "Expired";
  assert.match(frame(ui, view), /Expired/);
  assert.deepEqual(calls, []);
  view.select(1);
  frame(ui, view);
  assert.equal(calls.pop(), "two");
  view.select(0);
  log.push({ id: "a", image: 1 });
  assert.equal(view.imageKey, undefined);
  frame(ui, view);
  assert.equal(calls.pop(), "1");
  log.push({ id: "a", image: null });
  assert.equal(view.imageKey, "fallback");
  view.image = 3;
  assert.equal(view.imageKey, undefined);
  assert.throws(() => view.setImage(undefined, "orphan"), TypeError);
});

test("appending to a searched stream does not restart N at the first occurrence", async t => {
  const ui = await screen(t, 44, 10);
  const view = new SessionView();
  const log = view.transcript;
  log.push({ id: "a", kind: "tool", text: "検索", state: "running" });
  assert.ok(view.find("検索"));
  assert.match(frame(ui, view), /L1 C1/);
  log.push({ id: "a", delta: "\n".repeat(20) + "再検索", state: "done" });
  view.handle(char("n"));
  assert.match(frame(ui, view), /再検索.*L21 C2/);
  log.push({ id: "a", text: "置換" });
  assert.match(frame(ui, view), /Match changed/);
  view.handle(char("p"));
  assert.match(frame(ui, view), /No matches/);
});

test("mouse fold acts on the displayed search expansion", async t => {
  const ui = await screen(t);
  const view = new SessionView();
  view.transcript.push({ kind: "tool", text: "詳細" });
  view.find("詳細");
  assert.match(frame(ui, view), /詳細/);
  view.handle(mouse(2, 2));
  assert.equal(view.collapsed(view.selected), true);
  view.handle(key("escape"));
  assert.doesNotMatch(frame(ui, view), /詳細/);
});

test("pending and stale image references cannot expose pixels for an earlier capture", async t => {
  const ui = await screen(t, 100, 9);
  const deck = { mode: "cells", draw() { assert.fail("unverified image"); } };
  const view = new SessionView(undefined, { deck,
    imageStatus: () => "PNG 1280×9600 uses unsupported 16-bit samples" });
  view.transcript.push({ id: "a", image: 1, imageKey: "a" });
  assert.equal(view.imageCurrent, false);
  assert.match(frame(ui, view), /PNG 1280×9600 uses unsupported 16-bit.*samples/);
  assert.equal(view.imageCurrent, true);
  view.transcript.push({ id: "a", image: 1, imageKey: "b" });
  assert.equal(view.imageCurrent, false);
  view.handle(char("z"));
  assert.match(frame(ui, view), /Image changed/);
  assert.equal(view.imageCurrent, true);
});

test("tiny panes discard stale editor hit boxes and cancelled transcript drags", async t => {
  const ui = await screen(t, 50, 15);
  let submitted;
  const session = new SessionView(undefined, { onSubmit: text => { submitted = text; } });
  for (const text of ["one", "two", "three"]) session.transcript.push({ text });
  session.draw(ui);
  session.handle(mouse(5, 2));
  session.draw(ui, { width: 1, height: 1 });
  session.draw(ui);
  assert.equal(session.handle(mouse(5, 8, "move")), false);
  session.handle(char(":"));
  session.handle(paste("abc"));
  session.draw(ui);
  session.draw(ui, { width: 2, height: 1 });
  session.handle(mouse(9, 13));
  session.handle(paste("X"));
  session.handle(key("enter"));
  assert.equal(submitted, undefined);
  assert.equal(session.editing, "compose");
  assert.match(frame(ui, session), /Write +abc/);
  assert.equal(submitted, undefined);
  session.handle(key("enter"));
  assert.equal(submitted, "abc");
  session.draw(ui, { width: 30, height: 6 });
  assert.equal(session.handle(char(":")), false);
  assert.equal(session.handle(char("q")), false);
  session.handle(key("enter"));
  assert.equal(session.editing, "");
  assert.equal(submitted, "abc");
});

test("a rejected paste cannot submit the previous draft", async t => {
  const ui = await screen(t);
  const sent = [];
  const view = new SessionView(undefined, { onSubmit: text => sent.push(text) });
  view.handle(char(":"));
  view.handle(paste("original"));
  view.handle({ ...paste("partial"), truncated: true });
  view.handle(key("left"));
  view.handle(key("enter"));
  assert.match(frame(ui, view), /Input rejected/);
  assert.equal(view.editing, "compose");
  assert.deepEqual(sent, []);
  view.handle(char("a", { ctrl: true }));
  view.handle(paste("corrected"));
  view.handle(key("enter"));
  assert.equal(view.editing, "");
  assert.deepEqual(sent, ["corrected"]);
});

test("inactive chat leaves the caret to its focused sibling and restores its own draft", async t => {
  const history = new SessionView(undefined, { onSubmit: assert.fail });
  const focus = new Focus();
  let draft;
  const app = await TestScreen.create({
    width: 80, height: 18,
    draw(ui) {
      draft ??= ui.textArea({ value: "Note" });
      ui.draw(column({}, view(draft, { id: "note", height: 3 }),
        view(history, { id: "history", height: 12 }), button("Save", { id: "save" })), { focus });
    },
    onEvent(e) { focus.dispatch(e); },
  });
  t.after(() => app.close());
  await app.render();
  app.press("tab");
  app.press(":");
  app.paste("chat");
  await app.render();
  assert.deepEqual(app.textCursor, { x: 13, y: 13 });
  app.press("tab");
  await app.render();
  assert.equal(focus.id, "save");
  assert.equal(app.textCursor, null);
  app.press("tab");
  app.press("x");
  assert.match((await app.render()).text, /Write +chat/);
  assert.equal(draft.value, "Notex");
  assert.deepEqual(app.textCursor, { x: 5, y: 0 });
  app.press("tab");
  await app.render();
  assert.deepEqual(app.textCursor, { x: 13, y: 13 });
});

test("nested chat regions use absolute pointer hits for rows, folds and composition", async t => {
  const ui = await screen(t, 120, 32);
  const panel = ui.region({ x: 28, y: 10 }).region({ x: 2, y: 2, width: 68, height: 15 });
  let note;
  const history = new SessionView(undefined, { onSubmit: text => { note = text; } });
  for (const text of ["first", "second", "third"]) history.transcript.push({ text });
  const draw = () => history.draw(panel, { x: 1, y: 1 });
  draw();
  assert.equal(history.handle(mouse(8, 3)), false);
  assert.equal(history.selected.text, "third");
  assert.equal(history.handle(mouse(33, 15)), true);
  assert.equal(history.selected.text, "first");
  assert.equal(history.collapsed(history.selected), true);
  history.handle(mouse(33, 15, "release"));
  history.handle(char(":"));
  history.handle(paste("ac"));
  draw();
  history.handle(mouse(41, 25));
  history.handle(mouse(41, 25, "release"));
  history.handle(char("b"));
  history.handle(key("enter"));
  assert.equal(note, "abc");
});

test("a note targets the displayed capture through replacement, streaming and eviction", async t => {
  const ui = await screen(t);
  const log = new Transcript({ maxEntries: 3 });
  const sent = [];
  const chat = new SessionView(log, { onSubmit: text => sent.push([text, chat.draftTarget]) });
  const entry = log.push({ id: "screen", image: 1, imageKey: "a", text: "before" });
  chat.draw(ui);
  log.push({ id: "screen", image: 1, imageKey: "b" });
  chat.handle(char(":"));
  chat.handle(paste("first capture"));
  const target = chat.draftTarget;
  assert.ok(Object.isFrozen(target));
  assert.deepEqual(target, { seq: entry.seq, image: 1, imageKey: "a" });
  for (let i = 0; i < 2000; i++) {
    log.push({ id: String(i), text: "progress " + i });
    if (!(i % 25)) chat.draw(ui);
  }
  assert.equal(chat.draftTarget, target);
  chat.handle(key("enter"));
  assert.deepEqual(sent, [["first capture", target]]);
  assert.equal(chat.draftTarget, undefined);
  chat.handle(char(":"));
  chat.handle(key("escape"));
  assert.equal(chat.draftTarget, undefined);
});

test("composing from a zoomed preview uses the last visible image", async t => {
  const ui = await screen(t);
  const deck = { mode: "cells", draw() { return true; } };
  const chat = new SessionView(undefined, { deck, onSubmit: assert.fail });
  chat.transcript.push({ image: 1, imageKey: "original" });
  chat.draw(ui);
  chat.handle(char("z"));
  chat.draw(ui);
  chat.transcript.push({ image: 2, imageKey: "replacement" });
  chat.handle(char(":"));
  assert.equal(chat.draftTarget.imageKey, "original");
});

test("callback failures cannot double-submit, clear a draft or orphan a rejected promise", async t => {
  const ui = await screen(t);
  let attempts = 0;
  const chat = new SessionView(undefined, {
    onSubmit(text) {
      attempts++;
      assert.equal(text, "retry");
      if (attempts === 1) return Promise.reject(new Error("rejection"));
      if (attempts === 2) chat.handle(key("enter"));
    },
    async onCopy() { throw Error("rejection"); },
  });
  chat.transcript.push({ text: "original" });
  chat.draw(ui);
  chat.handle(char(":"));
  chat.handle(paste("retry"));
  assert.throws(() => chat.handle(key("enter")), /onSubmit must be synchronous/);
  assert.equal(chat.editing, "compose");
  assert.throws(() => chat.handle(key("enter")), /recursively/);
  assert.equal(attempts, 2);
  chat.handle(key("enter"));
  assert.equal(attempts, 3);
  assert.equal(chat.editing, "");
  chat.draw(ui);
  chat.handle(char("y"));
  assert.match(frame(ui, chat), /onCopy must be synchronous/);
});

test("image callbacks cannot leave a stale action target or asynchronous work", async t => {
  const ui = await screen(t, 110, 16);
  const log = new Transcript();
  log.push({ text: "image", image: 1 });
  const deck = { mode: "cells", draw() { return true; } };
  const fail = async () => { throw Error("rejection"); };
  for (const options of [{ imageLabel: fail }, { imageStatus: fail }, { deck: { ...deck, draw: fail } }]) {
    const chat = new SessionView(log, { deck, ...options });
    assert.throws(() => chat.draw(ui), /must be synchronous/);
    assert.equal(chat.imageCurrent, false);
  }
  const chat = new SessionView(log, { deck, imageStatus() { log.push({ text: "another" }); } });
  assert.throws(() => chat.draw(ui), /changed during image drawing/);
  assert.equal(chat.imageCurrent, false);
});

test("one retained tool result supports Home, End, paging, search and copy at 5001 lines", async t => {
  const ui = await screen(t, 34, 9);
  const copies = [];
  const view = new SessionView(undefined, { onCopy: s => copies.push(s) });
  const log = view.transcript;
  log.push({ id: "db", kind: "tool", state: "error", text: "opening\n" +
    ".\n".repeat(4093) + "check A\na\nb\nc\nd\n" + ".\n".repeat(900) + "check B" });
  assert.match(frame(ui, view), /check B/);
  view.handle(key("home"));
  assert.match(frame(ui, view), /opening/);
  const final = log.push({ id: "db", delta: "\nFATAL database unavailable" });
  assert.match(frame(ui, view), /opening/);
  view.handle(key("end"));
  assert.match(frame(ui, view), /error.*FATAL database unavailable/);
  view.handle(char("y"));
  assert.deepEqual(copies, [final.text]);
  assert.ok(view.find("check"));
  assert.match(frame(ui, view), /check A.*L4095 C1/);
  view.handle(key("page_down"));
  assert.match(frame(ui, view), /b +c +d/);
  view.handle(key("page_up"));
  assert.match(frame(ui, view), /check A/);
  view.handle(char("n"));
  assert.match(frame(ui, view), /check B.*L5000 C1/);
  view.handle(char("p"));
  assert.match(frame(ui, view), /check A.*L4095 C1/);
  assert.ok(view.find("fatal"));
  assert.match(frame(ui, view), /FATAL database unavailable.*L5001 C1/);
});

test("a normalized match spans the old cutoff on a single long line and survives reflow", async t => {
  const ui = await screen(t, 34, 9);
  const log = new Transcript({ maxEntryBytes: 256 * 1024 });
  const view = new SessionView(log);
  log.push({ kind: "tool", state: "error", text: "か\u3099" + "x".repeat(4096 * 28 - 4) +
    "東京" + "x".repeat(3500) + "END" });
  assert.match(frame(ui, view), /END/);
  assert.ok(view.find("東京"));
  assert.match(frame(ui, view), /東 +京.*L1 C114686/);
  assert.equal(ui.cellAt(4, 4).bg, 0xffdd88);
  assert.equal(ui.cellAt(4, 5).bg, 0xffdd88);
  ui.resize(110, 20);
  assert.match(frame(ui, view), /東京.*L1 C114686/);
  ui.resize(34, 9);
  assert.match(frame(ui, view), /東 +京.*L1 C114686/);
  view.handle(key("end"));
  assert.match(frame(ui, view), /END/);
});

test("session text stays readable on actual selection, diff and search backgrounds", async t => {
  const ui = await screen(t, 84, 28), log = new Transcript();
  log.push({ text: "# Status\n> note\n- list\n```js\nlet x = 1;\n```" });
  log.push({ kind: "tool", state: "error", text: "failed" });
  log.push({ state: "running", text: "checking" });
  log.push({ kind: "diff", text: "@@ -7,2 +22,2 @@\n context\n-removed\n+added" });
  for (const theme of ["light", "dark"]) {
    const session = new SessionView(log, { theme });
    const checked = new Set();
    function verify() {
      session.draw(ui);
      for (let y = 0; y < ui.height; y++) for (let x = 0; x < ui.width; x++) {
        const { text, fg, bg } = ui.cellAt(x, y);
        if (!text.trim() || text === "─") continue;
        const pair = fg + "/" + bg;
        if (checked.has(pair)) continue;
        checked.add(pair);
        for (const mode of ["rgb", "indexed"])
          assert.ok(ui.contrastRatio(fg, bg, mode) >= 4.5, theme + " " + mode + " " + pair + " " + text);
      }
    }
    verify();
    assert.match(ui.snapshot(), /-removed[\s\S]*\+added/);
    for (let i = 0; i < log.length; i++) { session.select(i); verify(); }
    session.find("removed");
    verify();
  }
});

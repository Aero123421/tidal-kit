import { test } from "node:test";
import assert from "node:assert/strict";
import { formatLine, MarkdownStream } from "tidal-kit/markdown";

const kind = row => row.spans[0]?.kind;
const concat = row => row.spans.map(s => s.text).join("");

test("inline source stays selectable and markup is inert", () => {
  const source = "- [x] **海** と *空* `a*b` [説明](doc(a).md) snake_case_name";
  const row = formatLine(source);
  assert.equal(concat(row), source);
  assert.deepEqual(row.spans.map(s => s.kind), [
    "list", "strong", "list", "emphasis", "list", "code", "list", "link", "list",
  ]);
  assert.equal(row.spans[7].text, "[説明](doc(a).md)");
  assert.equal(kind(formatLine("### 例")), "heading");
  assert.equal(kind(formatLine("  > 引用")), "quote");
  assert.equal(kind(formatLine("  21) 終了")), "list");
  assert.equal(kind(formatLine("---")), "meta");
  assert.equal(kind(formatLine("___")), "meta");
  assert.equal(kind(formatLine("``a ` b``")), "code");
  assert.equal(kind(formatLine("\\*text\\*")), "text");
  assert.equal(kind(formatLine("unfinished [name](abc")), "text");
  assert.equal(kind(formatLine("# title", undefined, "text")), "text");
  assert.equal(concat(formatLine("\x1b[31mOK\x07\t\x9b")), "\ufffd[31mOK\ufffd \ufffd");
  assert.throws(() => { row.spans[0].text = ""; }, TypeError);
});

test("fences retain exact marker and opening length, isolated between messages", () => {
  const first = formatLine("  ````Zig");
  assert.equal(first.state.language, "zig");
  assert.equal(first.state.size, 4);
  for (const body of ["# Heading", "```", "~~~~", "```` no", "    ````"]) {
    const result = formatLine(body, first.state);
    assert.equal(result.state, first.state);
    assert.equal(kind(result), "code");
  }
  const end = formatLine(" `````  ", first.state);
  assert.equal(kind(end), "fence");
  assert.equal(kind(formatLine("# 再開", end.state)), "heading");
  assert.equal(kind(formatLine("+new", first.state, "diff")), "added");
  assert.equal(first.state.language, "zig");
  assert.throws(() => { first.state.language = "diff"; }, TypeError);
});

test("diff mode counts old/new lines, ambiguous triple signs and no-newline markers", () => {
  const stream = new MarkdownStream({ mode: "diff" });
  assert.equal(stream.end("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -9,2 +8,3 @@ name\n same\n--- old\n" +
    "\\ No newline at end of file\n+++ new\n+added\n--- next\n+++ next\n@@ -0,0 +3 @@\n+b"), 13);
  const rows = stream.lines;
  assert.deepEqual(rows.map(kind), [
    "file", "file", "file", "hunk", "context", "removed", "meta", "added", "added", "file", "file", "hunk", "added",
  ]);
  assert.deepEqual(rows.slice(4,9).map(r => [r.oldLine, r.newLine]), [
    [9,8], [10,undefined], [undefined,undefined], [undefined,9], [undefined,10],
  ]);
  assert.equal(stream.at(-1).newLine, 3);
  assert.equal(stream.at(-1).oldLine, undefined);
  assert.equal(stream.at(-14), undefined);
  assert.equal(stream.at(13), undefined);
  assert.equal(stream.at(.5), undefined);
});

test("UTF-8 scalars, CRLF and fenced diff parse identically at every byte boundary", () => {
  const source = "### 日本語\r\n- **完了** 🇯🇵\r~~~diff\n@@ -3 +4 @@\r\n-🧑🏾‍🤝‍🧑🏻\n+ｶﾞ\n~~~\n> 戻る";
  const full = new MarkdownStream();
  full.end(source);
  assert.deepEqual(full.lines.map(kind), ["heading", "list", "fence", "hunk", "removed", "added", "fence", "quote"]);
  for (let split = 0; split <= source.length; split++) {
    const stream = new MarkdownStream();
    stream.push(source.slice(0, split));
    const pending = stream.pending;
    if (pending) assert.ok(!pending.text.includes("\ufffd"));
    stream.end(source.slice(split));
    assert.deepEqual(stream.lines, full.lines);
  }
  const bytes = Buffer.from(source);
  const stream = new MarkdownStream();
  for (const byte of bytes) {
    stream.push(Uint8Array.of(byte));
    const pending = stream.pending;
    assert.equal(pending, stream.pending);
    if (pending) assert.ok(!pending.text.includes("\ufffd"));
  }
  stream.end();
  assert.deepEqual(stream.lines, full.lines);
});

test("provisional previews never commit lexical or diff state", () => {
  const s = new MarkdownStream();
  s.push("```diff");
  assert.equal(kind(s.pending), "fence");
  s.push("\r");
  assert.equal(s.pending, undefined);
  s.push("\n@@ -1 +2 @@\n+");
  const partial = s.pending;
  assert.equal(partial.newLine, 2);
  s.push("new");
  assert.equal(s.pending.newLine, 2);
  assert.equal(partial.text, "+");
  assert.equal(s.pending.complete, false);
  s.push("\n-old\n```");
  assert.equal(s.at(-2).oldLine, 1);
  assert.equal(kind(s.pending), "fence");
  s.push(" not a close");
  assert.equal(kind(s.pending), "context");
  s.end("\n```\n**okay**");
  assert.equal(kind(s.at(-1)), "strong");
  assert.equal(s.at(-1).complete, true);
  assert.equal(s.pending, undefined);
  assert.equal(s.end(), 0);
  assert.throws(() => s.push("late"), /ended/);
});

test("bounded retention includes the pending line and preserves fence state through eviction", () => {
  const log = new MarkdownStream({ maxLines: 3, maxBytes: 12, maxLineBytes: 7 });
  assert.equal(log.push("~~~js\n1234\n6789\nabc"), 3);
  assert.equal(log.length, 3);
  assert.equal(log.retainedBytes, 11);
  assert.equal(log.droppedLines, 1);
  const saved = log.at(1);
  assert.equal(kind(log.pending), "code");
  log.push("de");
  assert.equal(log.at(0), saved);
  assert.equal(log.length, 2);
  assert.equal(log.retainedBytes, 9);
  log.push("\n~~~\n# a\n");
  assert.deepEqual(log.lines.map(kind), ["code", "fence", "heading"]);
  assert.deepEqual(log.lines.map(r => r.index), [3,4,5]);
  assert.equal(log.droppedLines, 3);
  assert.equal(log.committed, 6);
  log.reset();
  assert.deepEqual(log.lines, []);
  assert.equal(log.committed + log.droppedLines + log.retainedBytes, 0);
  assert.equal(log.ended, false);
  log.end("tail");
  assert.equal(log.at(0).index, 0);
});

test("oversize line uses one marker, cuts at UTF-8 boundary and resumes on next line", () => {
  const s = new MarkdownStream({maxLineBytes:5});
  s.push("日本");
  assert.equal(s.pending.text, "日…");
  assert.equal(s.pending.truncated, true);
  s.push("a".repeat(1_000_000));
  assert.equal(s.retainedBytes, 5);
  s.end("\r\n\n# hai\n");
  assert.deepEqual(s.lines.map(r => r.text), ["日…", "", "# hai"]);
  assert.equal(s.truncatedLines, 1);
  assert.equal(s.droppedLines, 0);
  assert.equal(s.at(-1).truncated, false);
  s.reset();
  assert.equal(s.truncatedLines, 0);
  s.push(new Uint8Array([0xf0,0x9f]));
  assert.equal(s.pending.text, "");
  s.end();
  assert.equal(s.at(0).text, "\ufffd");
  s.reset();
  s.end("a\ud800");
  assert.equal(s.at(0).text, "a\ufffd");
});

test("long single write, replacement semantics and ring rollover", () => {
  const line = "x".repeat(4095) + "🌊" + "水".repeat(4096) + "\ud800";
  const s = new MarkdownStream({ mode:"text", maxLines: 2, maxBytes: 50000, maxLineBytes: 20000 });
  s.push(line);
  s.push(Buffer.from(".\n"));
  assert.equal(s.at(0).text, line.toWellFormed() + ".");
  assert.equal(s.end("a\r\n".repeat(10000)), 10000);
  assert.equal(s.length, 2);
  assert.equal(s.retainedBytes, 2);
  assert.equal(s.droppedLines, 9999);
  assert.equal(s.at(-1).index, 10000);
});

test("bound parsing of unmatched brackets and highlighted output without discarding text", () => {
  for (const value of ["[".repeat(1 << 18), " __x__ ".repeat(6000), "*".repeat(10000)]) {
    const row = formatLine(value);
    assert.equal(concat(row), value);
    assert.ok(row.spans.length <= 128);
  }
  for (const option of [{maxLines:0}, {maxBytes:1.5}, {maxLineBytes:12,maxBytes:10}, {mode:"other"}])
    assert.throws(() => new MarkdownStream(option), RangeError);
  assert.throws(() => formatLine("x", undefined, "HTML"), RangeError);
  assert.throws(() => formatLine("x".repeat((1 << 20)+1)), RangeError);
  assert.throws(() => new MarkdownStream().push({}), TypeError);
});

// Internal SessionView layout. Rows can be shared between successive snapshots.
// No row keeps a reference to an earlier layout, renderer or transcript entry.
import { formatLine } from "./markdown.js";

const wrapLimit = 4096;
const wrapSegments = new Intl.Segmenter("ja", { granularity: "grapheme" });
const wrapEncoder = new TextEncoder();
const wrapDecoder = new TextDecoder("utf-8", { ignoreBOM: true });

// A substring can retain a whole obsolete log snapshot. Detach row fragments
// before caching, including a literal U+FEFF at the start of a wrapped row.
function wrapFragment(text, start, end) {
  return wrapDecoder.decode(wrapEncoder.encode(text.slice(start, end)));
}

// Avoid passing huge strings to older ICU/V8 segment iterators. Defer the
// last cluster of each window, including the whole cluster if the window
// lands inside a flag, combining sequence or ZWJ chain. Grow geometrically
// for one exceptionally long cluster, then return to small windows.
function* wrapClusters(text, from) {
  const size = 256;
  let window = size;
  while (from < text.length) {
    let end = Math.min(from + window, text.length);
    if (end < text.length && (text.charCodeAt(end - 1) & 0xfc00) === 0xd800) end--;
    const chunk = text.slice(from, end);
    let used = 0;
    for (const { segment, index } of wrapSegments.segment(chunk)) {
      if (end < text.length && index + segment.length === chunk.length) break;
      yield segment;
      used += segment.length;
      if (window > size) break;
    }
    from += used;
    window = used ? size : window * 2;
  }
}

// Keep the original five-column minimum. A nine-digit hunk can cross
// 1,000,000,000. Reserve both fields before wrapping any context lines.
function wrapGutter(text) {
  let max = 99999;
  const header = /^@@[ \t]-(\d{1,9})(?:,(\d{1,9}))?[ \t]\+(\d{1,9})(?:,(\d{1,9}))?[ \t]@@/gm;
  for (const [, a, left = "1", b, right = "1"] of text.matchAll(header))
    max = Math.max(max, +a + +left - 1, +b + +right - 1);
  return 2 * (String(max).length + 1);
}

// Format the provisional line again: a closing delimiter can restyle even
// its first row. Compare just the style runs (source prefix already checked).
function wrapStyles(line) {
  let end = 0;
  return line.spans.map(({ kind, text }) => ({ kind, end: end += text.length }));
}

function wrapSameStyles(a, b, until) {
  for (let i = 0; i < a.length; i++) {
    if (a[i].kind !== b[i]?.kind) return false;
    if (a[i].end >= until && b[i].end >= until) return true;
    if (a[i].end !== b[i].end) return false;
  }
  return false;
}

function wrapLine(ui, rows, widths, capacity, gutter, line, styles, start, base) {
  const text = line.spans.length === 1 ? line.spans[0].text : line.spans.map(s => s.text).join("");
  const field = gutter / 2 - 1;
  const numbers = gutter && !start
    ? [line.oldLine, line.newLine].map(n => String(n ?? "").padStart(field)).join(" ") : "";
  const next = offset => ({
    first: base + offset === 0, offset: base + offset, kind: styles[0]?.kind, gutter: offset ? "" : numbers,
    spans: [], used: 0,
  });
  let row = next(start);
  rows.push(row);
  if (rows.length > wrapLimit || !text.length) return;

  const tail = text.slice(start);
  if (styles.length === 1) {
    // Common short lines need just one call to the actual renderer.
    if (tail.length <= capacity) {
      const size = ui.measure(tail);
      if (size <= capacity) {
        row.used = size;
        row.spans.push({ kind: row.kind, text: wrapFragment(text, start, text.length) });
        return;
      }
    }
    if (/^[ -~]+$/.test(tail)) {
      while (true) {
        const end = Math.min(start + capacity, text.length);
        row.spans.push({ kind: row.kind, text: wrapFragment(text, start, end) });
        row.used = end - start;
        if (end === text.length) return;
        start = end;
        rows.push(row = next(start));
        if (rows.length > wrapLimit) return;
      }
    }
  }

  // Plain ASCII, Japanese syllables and ideographs in these ranges have no
  // grapheme continuations. Otherwise segment the *whole* line across styling
  // boundaries. A cluster takes the style of its first character.
  const simple = /^[ -~\u3000-\u3029\u3041-\u3096\u30a0-\u30ff\u4e00-\u9fff]+$/.test(tail);
  let index = start, run = 0;
  while (styles[run].end <= index) run++;
  const flush = () => {
    if (start < index) row.spans.push({ kind: styles[run].kind, text: wrapFragment(text, start, index) });
    start = index;
  };
  for (const cluster of simple ? tail : wrapClusters(text, start)) {
    let n = cluster.length === 1 && cluster.charCodeAt(0) < 128 ? 1 : widths.get(cluster);
    if (n === undefined) {
      n = ui.measure(cluster);
      if (widths.size < 256 && cluster.length <= 16) widths.set(cluster, n);
    }
    if (row.used && row.used + n > capacity) {
      flush();
      rows.push(row = next(index));
      if (rows.length > wrapLimit) return;
    }
    if (index >= styles[run].end) {
      flush();
      while (index >= styles[run].end) run++;
    }
    if (n > capacity) {
      // Never feed a partial grapheme to the renderer or silently clip it.
      row.omitted = row.oversize = true;
      row.omittedText = wrapFragment(text, index, index + cluster.length);
      row.spans.push({ kind: "meta", text: "…" });
      row.used = capacity;
      index += cluster.length;
      start = index;
    } else {
      row.used += n;
      index += cluster.length;
    }
  }
  flush();
}

export function wrap(ui, entry, w, old) {
  if (!Number.isInteger(w) || w < 1) throw new RangeError("Expected a positive wrap width");
  const { text, kind } = entry;
  const mode = kind === "diff" ? "diff" : kind === "tool" ? "text" : "markdown";
  const gutter = mode === "diff" && w >= 34 ? wrapGutter(text) : 0;
  const reuse = old && old.w === w && old.gutter === gutter && old.entry.seq === entry.seq &&
    old.entry.kind === kind && old.entry.omittedBytes === entry.omittedBytes && text.startsWith(old.entry.text);
  // With no mutable tail in view, appending cannot change the omitted rows.
  if (reuse && (text.length === old.entry.text.length || !old.tail))
    return { entry, w, gutter, rows: old.rows, tail: old.tail, truncated: old.truncated };

  const resume = reuse ? old.tail : undefined;
  let offset = resume?.offset ?? 0, state = resume?.state, tail;
  const rows = resume ? old.rows.slice(0, resume.index) : [];
  const widths = new Map();
  while (true) {
    const end = text.indexOf("\n", offset === resume?.offset ? old.entry.text.length : offset);
    // Replay two rows: the last grapheme can change width on append,
    // allowing it to move back onto the previous row. A tool line has no
    // inline syntax, so even the formatter can skip the unchanged prefix.
    const keep = resume && offset === resume.offset && old.rows.length > resume.index + 2
      ? old.rows.length - 2 : 0;
    const boundary = keep ? old.rows[keep].offset : 0;
    const base = mode === "text" ? boundary : 0;
    const line = formatLine(text.slice(offset + base, end < 0 ? text.length : end), state, mode);
    const styles = wrapStyles(line);
    tail = { offset, state, index: rows.length, styles };
    let start = 0;
    if (keep && (base || wrapSameStyles(resume.styles, styles, boundary))) {
      for (let i = resume.index; i < keep; i++) rows.push(old.rows[i]);
      start = boundary - base;
    }
    wrapLine(ui, rows, widths, w - gutter, gutter, line, styles, start, base);
    if (rows.length > wrapLimit) {
      const first = rows[wrapLimit - 1].first;
      rows.length = wrapLimit - 1;
      rows.push({ kind: "meta", first, omitted: true, gutter: "",
        spans: [{ text: "…  Split this entry to see more", kind: "meta" }] });
      // A provisional line crossing the cap can still change on append.
      // Otherwise the omitted region starts after a fixed prefix.
      if (end >= 0 || tail.index >= wrapLimit) tail = undefined;
      return { entry, w, gutter, rows, tail, truncated: true };
    }
    if (end < 0) return { entry, w, gutter, rows, tail, truncated: false };
    offset = end + 1;
    state = line.state;
  }
}

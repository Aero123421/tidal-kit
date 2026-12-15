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

function wrapLine(ui, add, widths, capacity, gutter, line, styles, start, base) {
  const text = line.spans.length === 1 ? line.spans[0].text : line.spans.map(s => s.text).join("");
  const field = gutter / 2 - 1;
  const numbers = gutter && !start
    ? [line.oldLine, line.newLine].map(n => String(n ?? "").padStart(field)).join(" ") : "";
  const next = offset => ({
    first: base + offset === 0, offset: base + offset, kind: styles[0]?.kind, gutter: offset ? "" : numbers,
    spans: [], used: 0,
  });
  let row = next(start);
  if (!add(row) || !text.length) return;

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
        if (!add(row = next(start))) return;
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
      if (!add(row = next(index))) return;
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

// Beyond the styled-row budget keep one UTF-16 offset per display row
// (at most one per input code unit plus the final empty line) and a parser
// checkpoint every 128 rows. Only the requested window needs styled spans.
class IndexedBody {
  constructor(ui, entry, w, gutter, mode, old) {
    this.entry = entry;
    this.w = w;
    this.gutter = gutter;
    this.mode = mode;
    const text = entry.text;
    const capacity = w - gutter;
    const starts = this.starts = new Uint32Array(text.length + 1);
    // The final logical line is provisional. Re-read it after an append,
    // including Markdown delimiters, hunk state and any changed graphemes.
    let { offset = 0, state, row = 0, blocks = 0 } = old?.tail ?? {};
    // Soft breaks are independent of inline styles. Replay the final two
    // rows of a long provisional line in case its last grapheme changes.
    const keep = old && old.total > row + 2 ? old.total - 2 : row;
    if (old) starts.set(old.starts.subarray(0, keep));
    const checkpoints = this.checkpoints = old ? old.checkpoints.slice(0, blocks) : [];
    const widths = new Map();
    const index = line => { starts[row++] = offset + line.offset; return true; };
    for (;;) {
      const end = text.indexOf("\n", offset);
      const value = text.slice(offset, end < 0 ? text.length : end);
      if (end < 0) this.tail = { offset, state, row, blocks: checkpoints.length };
      if (!checkpoints.length || row - checkpoints.at(-1).row >= 128)
        checkpoints.push({ row, offset, state });
      const from = keep > row ? old.starts[keep] - offset : 0;
      if (from) row = keep;
      const line = mode === "text" || (!value && !state?.hunk) ? undefined : formatLine(value, state, mode);
      if (value.length * 2 <= capacity || /^[ -~\t]*$/.test(value)) {
        // At most two cells per UTF-16 unit. Printable ASCII and tabs
        // (expanded to one space here) can be indexed arithmetically.
        starts[row++] = offset + from;
        for (let i = from + capacity; i < value.length; i += capacity) starts[row++] = offset + i;
      } else {
        const formatted = line ?? formatLine(value, state, mode);
        wrapLine(ui, index, widths, capacity, gutter, formatted, wrapStyles(formatted), from, 0);
      }
      if (end < 0) break;
      state = line?.state ?? state;
      offset = end + 1;
    }
    this.total = row;
  }

  // Search positions are NFC/lowercase UTF-16 offsets. Terminal rows break
  // at graphemes, so normalizing a prefix preserves the boundary length.
  normalized(row) {
    return this.entry.text.slice(0, this.starts[row]).normalize("NFC").toLowerCase().length;
  }
  locate(offset) {
    let lo = 0, hi = this.total;
    while (hi - lo > 1) {
      const mid = (lo + hi) >>> 1;
      if (this.normalized(mid) <= offset) lo = mid;
      else hi = mid;
    }
    return lo;
  }

  window(ui, first, count) {
    const old = this.page;
    if (old && first >= old.start && first + count <= old.start + old.rows.length) return old;
    const start = Math.max(0, first - Math.min(16, wrapLimit - count));
    const limit = Math.min(wrapLimit, Math.max(64, first + count - start));
    const rows = [], widths = new Map(), text = this.entry.text;
    const add = line => rows.push(line) <= limit;
    let { offset, state } = this.checkpoints.findLast(item => item.row <= start);
    while (rows.length < limit) {
      const end = text.indexOf("\n", offset);
      const line = formatLine(text.slice(offset, end < 0 ? text.length : end), state, this.mode);
      if (end < 0 || end >= this.starts[start]) {
        const from = Math.max(0, this.starts[start] - offset);
        wrapLine(ui, add, widths, this.w - this.gutter, this.gutter, line, wrapStyles(line), from, 0);
      }
      if (end < 0) break;
      state = line.state;
      offset = end + 1;
    }
    if (rows.length > limit) rows.pop();
    return this.page = { start, rows, index: this };
  }
}

// Skip building 4096 disposable styled rows for large logs.
function exceedsBudget(text, capacity) {
  if (text.length < wrapLimit) return false;
  if (text.length > wrapLimit * capacity && /^[ -~\t]+$/.test(text)) return true;
  let end = -1;
  for (let i = 0; i < wrapLimit; i++) {
    end = text.indexOf("\n", end + 1);
    if (end < 0) return false;
  }
  return true;
}

// A rolling UTF-8 budget can cut anywhere in the first surviving line.
// Rewrap that line and the provisional tail. Between them, complete lines
// have line-relative offsets, so they can survive the shift unchanged.
function rollingLines(old, entry, mode) {
  if (!old.rows || mode === "diff") return;
  const source = old.entry.text;
  let bytes = entry.omittedBytes - (old.entry.omittedBytes ?? 0);
  if (!(bytes > 0)) return;
  let cut = 0;
  while (bytes > 0 && cut < old.tail.offset) {
    const cp = source.codePointAt(cut);
    bytes -= cp < 128 ? 1 : cp < 2048 ? 2 : cp < 65536 ? 3 : 4;
    cut += cp < 65536 ? 1 : 2;
  }
  if (bytes !== 0 || !entry.text.startsWith(source.slice(cut))) return;
  const end = source.indexOf("\n", cut);
  if (end < 0 || end + 1 >= old.tail.offset) return;
  // Removing or exposing a fence may change the parser state. With no
  // possible opener through this line, both parsers start the next one
  // in base mode, even when later lines contain fenced diffs.
  if (mode === "markdown" && /`{3}|~{3}/.test(source.slice(0, end))) return;
  let row = 0;
  for (let pos = 0; pos <= end; pos = source.indexOf("\n", pos) + 1) {
    do { row++; } while (!old.rows[row].first);
  }
  return { row, offset: old.tail.offset - cut };
}

export function wrap(ui, entry, w, old) {
  if (!Number.isInteger(w) || w < 1) throw new RangeError("Expected a positive wrap width");
  const { text, kind } = entry;
  const mode = kind === "diff" ? "diff" : kind === "tool" ? "text" : "markdown";
  const gutter = mode === "diff" && w >= 34 ? wrapGutter(text) : 0;
  const compatible = old && old.w === w && old.gutter === gutter && old.entry.seq === entry.seq &&
    old.entry.kind === kind;
  const reuse = compatible && old.entry.omittedBytes === entry.omittedBytes && text.startsWith(old.entry.text);
  if (reuse && old instanceof IndexedBody) {
    const body = new IndexedBody(ui, entry, w, gutter, mode, old);
    return body.total > wrapLimit ? body : wrap(ui, entry, w);
  }
  if (!reuse && exceedsBudget(text, w - gutter)) return new IndexedBody(ui, entry, w, gutter, mode);
  if (reuse && text.length === old.entry.text.length)
    return { entry, w, gutter, rows: old.rows, tail: old.tail };

  const rolling = compatible && !reuse && rollingLines(old, entry, mode);
  const resume = reuse ? old.tail : undefined;
  let offset = resume?.offset ?? 0, state = resume?.state, tail;
  const rows = resume ? old.rows.slice(0, resume.index) : [];
  const widths = new Map();
  const add = line => rows.push(line) <= wrapLimit;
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
    wrapLine(ui, add, widths, w - gutter, gutter, line, styles, start, base);
    if (rows.length > wrapLimit) return new IndexedBody(ui, entry, w, gutter, mode);
    if (end < 0) return { entry, w, gutter, rows, tail };
    if (rolling && !offset) {
      if (rows.length + old.tail.index - rolling.row >= wrapLimit)
        return new IndexedBody(ui, entry, w, gutter, mode);
      for (let i = rolling.row; i < old.tail.index; i++) rows.push(old.rows[i]);
      offset = rolling.offset;
      state = old.tail.state;
    } else {
      offset = end + 1;
      state = line.state;
    }
  }
}

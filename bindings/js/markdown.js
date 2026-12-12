// Formatting does not execute Markdown, fetch URLs or emit terminal escapes.
// Spans retain delimiters for source selection. State is immutable, so a
// provisional line can be re-read without advancing a fence or diff counter.
const base = Object.freeze({
  text: Object.freeze({ mode: "text" }),
  diff: Object.freeze({ mode: "diff" }),
  markdown: Object.freeze({ mode: "markdown" }),
});
const limit = 1024 * 1024;
function modeState(mode) {
  if (mode !== "markdown" && mode !== "diff" && mode !== "text")
    throw new RangeError("Expected markdown, diff or text");
  return base[mode];
}
function span(text, kind) { return Object.freeze({ text, kind }); }
function row(text, kind, state, oldLine, newLine) {
  const spans = Object.freeze(text.length ? [span(text, kind)] : []);
  return Object.freeze({ spans, state, oldLine, newLine });
}

function diff(text, state) {
  // File headers can look exactly like added and removed lines. Consume
  // hunk counts before considering --- and +++ as path markers again.
  const { hunk } = state;
  const clear = hunk ? hunk.base : state;
  const start = /^@@ -(\d{1,9})(?:,(\d{1,9}))? \+(\d{1,9})(?:,(\d{1,9}))? @@/.exec(text);
  if (start) {
    const [, a, left = "1", b, right = "1"] = start;
    const next = Object.freeze({ base: clear, a: +a, left: +left, b: +b, right: +right });
    return row(text, "hunk", Object.freeze({ ...clear, hunk: next }));
  }
  if (text.startsWith("\\ ")) return row(text, "meta", state);
  const ch = text[0];
  if (hunk && (ch === " " || ch === "+" || ch === "-")) {
    const minus = Number(ch !== "+"), plus = Number(ch !== "-");
    const { a, b } = hunk;
    const left = hunk.left - minus, right = hunk.right - plus;
    if (left >= 0 && right >= 0) {
      const next = left || right ? Object.freeze({ ...clear, hunk: Object.freeze({
        base: clear, a: a + minus, left, b: b + plus, right,
      }) }) : clear;
      return row(text, ch === "+" ? "added" : ch === "-" ? "removed" : "context",
        next, minus ? a : undefined, plus ? b : undefined);
    }
  }
  const kind = /^(?:diff |Index: |--- |\+\+\+ )/.test(text) ? "file"
    : text.startsWith("@@") ? "hunk"
    : ch === "+" ? "added" : ch === "-" ? "removed"
    : /^(?:index |new file |deleted file |rename |copy |similarity |Binary files |old mode |new mode |={3})/.test(text)
      ? "meta" : "context";
  return row(text, kind, clear);
}

function inline(text, offset, plain, state) {
  // Bound all lookahead for failed delimiters together, even on a line
  // consisting exclusively of opening brackets. Never lose the plain tail.
  const spans = [];
  let start = 0, budget = 4 * text.length + 64;
  for (let i = offset; i < text.length && budget > 0 && spans.length < 126; ) {
    const ch = text[i];
    if (ch === "\\") { i += 2; continue; }
    if (ch !== "*" && ch !== "_" && ch !== "`" && ch !== "[") { i++; continue; }
    const before = i;
    const until = Math.min(text.length, i + 2048);
    let end = 0, kind;
    if (ch === "[") {
      kind = "link";
      let parens = 0;
      for (let j = i + 1; j < until && --budget > 0; j++) {
        if (text[j] === "\\") { j++; continue; }
        if (parens === 0) {
          if (text[j] === "[") break;
          if (text[j] === "]") {
            if (text[j + 1] !== "(") break;
            parens = 1;
            j++;
          }
        } else if (text[j] === "(") parens++;
        else if (text[j] === ")" && --parens === 0) { end = j + 1; break; }
      }
      i++;
    } else {
      while (text[i] === ch) i++;
      const n = i - before;
      const code = ch === "`";
      if (n > (code ? 8 : 2) || !code && text[i] === " ") continue;
      if (ch === "_" && before && /[a-zA-Z0-9]/.test(text[before - 1])) continue;
      kind = code ? "code" : n === 2 ? "strong" : "emphasis";
      for (let j = i; j < until && --budget > 0; j++) {
        if (!code && text[j] === "\\") { j++; continue; }
        if (text[j] !== ch) continue;
        let stop = j + 1;
        while (stop < until && text[stop] === ch && --budget > 0) stop++;
        if (stop - j === n && j > i && (code || text[j - 1] !== " ") &&
            !(ch === "_" && stop < text.length && /[a-zA-Z0-9]/.test(text[stop]))) {
          end = stop;
          break;
        }
        j = stop - 1;
      }
    }
    if (!end) continue;
    if (before > start) spans.push(span(text.slice(start, before), plain));
    spans.push(span(text.slice(before, end), kind));
    start = i = end;
  }
  if (start < text.length) spans.push(span(text.slice(start), plain));
  return Object.freeze({ spans: Object.freeze(spans), state });
}

function format(text, state, mode, truncated = false) {
  const initial = modeState(mode);
  if (state?.mode !== mode) state = initial;
  if (mode === "text") return row(text, mode, state);
  if (mode === "diff") return diff(text, state);

  const fence = /^ {0,3}(`{3,}|~{3,})/.exec(text);
  if (state.fence) {
    if (!truncated && fence && fence[1][0] === state.fence && fence[1].length >= state.size &&
        text.slice(fence[0].length).trim() === "") return row(text, "fence", initial);
    return state.language === "diff" || state.language === "patch"
      ? diff(text, state) : row(text, "code", state);
  }
  if (fence) {
    const info = text.slice(fence[0].length).trimStart();
    if (fence[1][0] !== "`" || !info.includes("`")) {
      const token = /^[a-zA-Z0-9._#+-]{1,32}/.exec(info);
      const language = token ? Array.from(token[0]).join("").toLowerCase() : "";
      return row(text, "fence", Object.freeze({
        mode, fence: fence[1][0], size: fence[1].length, language,
      }));
    }
  }
  if (/^ {0,3}(?:-{3,}|\*{3,}|_{3,}) *$/.test(text)) return row(text, "meta", state);
  const marker = /^ *(?:(#{1,6})(?: |$)|(>+) ?|((?:[-+*]|\d{1,9}[.)]) +(?:\[[ xX]\] +)?))/.exec(text);
  const kind = !marker ? "text" : marker[1] ? "heading" : marker[2] ? "quote" : "list";
  return inline(text, marker?.[0].length ?? 0, kind, state);
}

function clean(text) {
  return text.toWellFormed().replace(/[\x00-\x1f\x7f-\x9f]/g, ch => ch === "\t" ? " " : "\ufffd");
}

export function formatLine(line, state, mode = "markdown") {
  if (typeof line !== "string") throw new TypeError("Expected one string line");
  if (line.length > limit) throw new RangeError("Line too long");
  return format(clean(line), state, mode);
}

function bound(value, max, name) {
  if (!Number.isSafeInteger(value) || value < 1 || value > max) throw new RangeError(name);
  return value;
}
const encoder = new TextEncoder();

export class MarkdownStream {
  #mode;
  #ring;
  #capacity;
  #input;
  #scratch;
  #decoder = new TextDecoder("utf-8", { ignoreBOM: true });
  #used = 0;
  #cut = false;
  #cr = false;
  #high = "";
  #state;
  #preview;
  #first = 0;
  #count = 0;
  #bytes = 0;
  #committed = 0;
  #truncated = 0;
  #ended = false;

  constructor({ mode = "markdown", maxLines = 1024, maxBytes = 4 * limit,
    maxLineBytes = Math.min(maxBytes, 16384) } = {}) {
    this.#state = modeState(mode);
    this.#mode = mode;
    this.#capacity = bound(maxBytes, 64 * limit, "maxBytes");
    this.#input = new Uint8Array(bound(maxLineBytes, Math.min(maxBytes, limit), "maxLineBytes"));
    this.#ring = new Array(bound(maxLines, 100000, "maxLines"));
  }

  get mode() { return this.#mode; }
  get ended() { return this.#ended; }
  get committed() { return this.#committed; }
  get droppedLines() { return this.#committed - this.#count; }
  get truncatedLines() { return this.#truncated; }
  get retainedBytes() { return this.#bytes + this.#used; }
  get #partial() { return this.#used !== 0 || this.#high !== ""; }
  get length() { return this.#count + Number(this.#partial); }
  get pending() {
    if (!this.#partial) return undefined;
    return this.#preview ??= this.#line(false);
  }

  at(index) {
    if (!Number.isInteger(index)) return undefined;
    if (index < 0) index += this.length;
    if (index === this.#count) return this.pending;
    if (index < 0 || index >= this.#count) return undefined;
    return this.#ring[(this.#first + index) % this.#ring.length];
  }

  get lines() {
    return Array.from({ length: this.length }, (_, i) => this.at(i));
  }

  #line(complete) {
    // A preview can end in the middle of a scalar. Discard incomplete
    // trailing bytes from that view only; the original bytes remain buffered.
    const stream = !complete || this.#cut;
    let text = this.#decoder.decode(this.#input.subarray(0, this.#used), { stream });
    if (stream) this.#decoder.decode();
    text = clean(text) + (this.#cut ? "…" : "");
    const result = format(text, this.#state, this.#mode, this.#cut);
    return Object.freeze({ ...result, index: this.#committed, text, complete,
      truncated: this.#cut, bytes: this.#used });
  }

  #reserve() {
    while (this.#count && (this.#count === this.#ring.length || this.retainedBytes > this.#capacity)) {
      this.#bytes -= this.#ring[this.#first].bytes;
      this.#ring[this.#first] = undefined;
      this.#first = (this.#first + 1) % this.#ring.length;
      this.#count--;
    }
  }

  #commit() {
    this.#reserve();
    const row = this.#line(true);
    this.#state = row.state;
    this.#ring[(this.#first + this.#count++) % this.#ring.length] = row;
    this.#bytes += this.#used;
    this.#committed++;
    if (this.#cut) this.#truncated++;
    this.#preview = undefined;
    this.#used = 0;
    this.#cut = false;
  }

  #feed(bytes) {
    for (let i = 0; i < bytes.length; i++) {
      const code = bytes[i];
      if (this.#cr && code === 10) { this.#cr = false; continue; }
      this.#cr = code === 13;
      if (code === 10 || this.#cr) this.#commit();
      else if (this.#used < this.#input.length) this.#input[this.#used++] = code;
      else this.#cut = true;
    }
  }

  push(chunk) {
    if (this.#ended) throw new Error("Stream ended. Call reset() before writing.");
    if (typeof chunk !== "string" && !(chunk instanceof Uint8Array))
      throw new TypeError("Expected string or Uint8Array");
    if (!chunk.length) return 0;
    this.#preview = undefined;
    const previous = this.#committed;
    if (typeof chunk === "string") {
      // Keep string conversion bounded even for a giant chunk. Carry a
      // split high surrogate over to the next JS write like split UTF-8.
      this.#scratch ??= new Uint8Array(12288);
      let from = 0;
      if (this.#high) {
        const pair = (chunk.charCodeAt(0) & 0xfc00) === 0xdc00;
        this.#feed(encoder.encode(this.#high + (pair ? chunk[0] : "")));
        this.#high = "";
        from = Number(pair);
      }
      while (from < chunk.length) {
        let to = Math.min(from + 4096, chunk.length);
        if ((chunk.charCodeAt(to - 1) & 0xfc00) === 0xd800) {
          if (to === chunk.length) this.#high = chunk[to - 1];
          to--;
        }
        if (to === from) break;
        const { written } = encoder.encodeInto(chunk.slice(from, to), this.#scratch);
        this.#feed(this.#scratch.subarray(0, written));
        from = to;
        if (this.#high) break;
      }
    } else {
      this.#flushHigh();
      this.#feed(chunk);
    }
    if (this.#partial) this.#reserve();
    return this.#committed - previous;
  }

  #flushHigh() {
    if (this.#high) {
      this.#feed(encoder.encode(this.#high));
      this.#high = "";
    }
  }

  end(chunk) {
    if (this.#ended && chunk === undefined) return 0;
    const previous = this.#committed;
    if (chunk !== undefined) this.push(chunk);
    this.#flushHigh();
    if (this.#partial) this.#commit();
    this.#ended = true;
    return this.#committed - previous;
  }

  reset() {
    this.#ring.fill(undefined);
    this.#used = this.#first = this.#count = this.#bytes = this.#committed = this.#truncated = 0;
    this.#ended = this.#cut = this.#cr = false;
    this.#high = "";
    this.#state = base[this.#mode];
    this.#preview = undefined;
  }
}

// Stable sequence numbers let a reader stay on the same entry during eviction.
// Stored bytes refer to UTF-8 content, excluding JS object / map overhead.
const kinds = new Set(["message", "tool", "diff", "note"]);
const states = new Set(["waiting", "running", "done", "error"]);
const encoder = new TextEncoder();
const byteLen = s => typeof Buffer === "undefined" ? encoder.encode(s).length : Buffer.byteLength(s);
const limit = (v, max, label) => {
  if (!Number.isSafeInteger(v) || v < 1 || v > max) throw new RangeError(label);
  return v;
};
function checked(text, max, label, multiline = false) {
  if (typeof text !== "string") throw new TypeError(label);
  if (text.length > max || byteLen(text) > max) throw new RangeError(label);
  // The retained byte budget always describes valid UTF-8 content.
  text = text.toWellFormed();
  return multiline
    ? text.replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, "�")
    : text.replace(/[\x00-\x1f\x7f-\x9f]/g, " ");
}
function identifier(value, label) {
  if (value !== undefined && (typeof value !== "string" || !value || value.length > 128 ||
      /[\x00-\x1f\x7f-\x9f]/.test(value) || !value.isWellFormed())) throw new TypeError(label);
  return value;
}
export class Transcript {
  #latest;
  #slots;
  #pendingCR = new WeakSet();
  #ids = new Map();
  #start = 0;
  #length = 0;
  #next = 1;
  #bytes = 0;
  #maxBytes;
  #maxText;
  #dropped = 0;
  #version = 0;
  constructor({maxEntries = 4096, maxBytes = 4 * 1024 * 1024, maxEntryBytes = 65536} = {}) {
    this.#slots = new Array(limit(maxEntries, 65536, "maxEntries"));
    this.#maxBytes = limit(maxBytes, 64 * 1024 * 1024, "maxBytes");
    this.#maxText = Math.min(limit(maxEntryBytes, 256 * 1024, "maxEntryBytes"), maxBytes);
  }
  get latest() { return this.#latest; }
  get length() { return this.#length; }
  get bytes() { return this.#bytes; }
  get version() { return this.#version; }
  get evicted() { return this.#dropped; }
  at(index) {
    if (!Number.isInteger(index)) return undefined;
    if (index < 0) index += this.#length;
    if (index < 0 || index >= this.#length) return undefined;
    return this.#slots[(this.#start + index) % this.#slots.length];
  }
  get(id) { return this.#ids.get(id); }
  indexOf(seq) {
    const i = seq - (this.#next - this.#length);
    return Number.isSafeInteger(seq) && i >= 0 && i < this.#length ? i : -1;
  }
  clear() {
    this.#slots.fill(undefined);
    this.#ids.clear();
    this.#latest = undefined;
    this.#bytes = this.#length = this.#start = this.#dropped = 0;
    this.#version++;
  }
  #evict() {
    const head = this.at(0);
    if (head.id !== undefined) this.#ids.delete(head.id);
    this.#bytes -= head.bytes;
    this.#slots[this.#start] = undefined;
    this.#start = (this.#start + 1) % this.#slots.length;
    this.#length--;
    this.#dropped++;
  }
  push(record) {
    if (!record || typeof record !== "object" || Array.isArray(record)) throw new TypeError("record");
    const id = identifier(record.id, "id");
    const prev = this.#ids.get(id);
    const kind = record.kind ?? prev?.kind ?? "message";
    const state = record.state ?? prev?.state ?? "done";
    if (!kinds.has(kind) || !states.has(state)) throw new TypeError("kind or state");
    const agent = checked(record.agent ?? prev?.agent ?? "Agent", 128, "agent");
    const title = checked(record.title ?? prev?.title ?? "", 512, "title");
    const image = record.image === null ? undefined : record.image ?? prev?.image;
    if (image !== undefined) limit(image, 65536, "image");
    const imageKey = record.image === undefined && record.imageKey === undefined
      ? prev?.imageKey : identifier(record.imageKey, "imageKey");
    if (imageKey !== undefined && image === undefined) throw new TypeError("imageKey requires image");
    if (record.delta !== undefined && (id === undefined || record.text !== undefined))
      throw new TypeError("delta requires id and excludes text");
    let text;
    const leftCR = prev && this.#pendingCR.has(prev);
    const chunk = record.delta ?? record.text;
    if (record.delta !== undefined) {
      // Bound the incoming chunk separately from how much history is retained.
      const more = checked(record.delta, 256 * 1024, "delta", true);
      text = (prev?.text ?? "") + (leftCR && record.delta.startsWith("\n") ? more.slice(1) : more);
    } else text = record.text === undefined ? prev?.text ?? "" : checked(record.text, this.#maxText, "text", true);
    const metadata = byteLen(agent) + byteLen(title) + byteLen(id ?? "") + byteLen(imageKey ?? "");
    let content = byteLen(text);
    let omittedBytes = record.text === undefined ? prev?.omittedBytes ?? 0 : 0;
    // Plan evictions before committing anything. An in-place update may
    // reclaim older entries, never its own sequence or a newer entry.
    let available = this.#maxBytes - metadata;
    let evict = 0;
    if (prev) {
      available -= this.#bytes - prev.bytes;
      const pos = this.indexOf(prev.seq);
      while (available < Math.min(content, this.#maxText) && evict < pos)
        available += this.at(evict++).bytes;
    }
    const capacity = Math.min(this.#maxText, available);
    if (content > capacity) {
      if (record.delta === undefined || capacity < 0) throw new RangeError("Entry exceeds transcript budget");
      // A bounded rolling suffix keeps final diagnostics and state together.
      // Never create a replacement character by splitting a UTF-8 scalar.
      const encoded = encoder.encode(text);
      let cut = content - capacity;
      while (cut < content && (encoded[cut] & 0xc0) === 0x80) cut++;
      text = new TextDecoder("utf-8", {ignoreBOM:true}).decode(encoded.subarray(cut));
      content -= cut;
      omittedBytes = Math.min(Number.MAX_SAFE_INTEGER, omittedBytes + cut);
    }
    const bytes = content + metadata;
    // A producer can split CRLF across any two updates for the same id.
    const cr = chunk === undefined || record.delta === "" ? leftCR : chunk.endsWith("\r");
    if (prev && kind === prev.kind && state === prev.state && agent === prev.agent && title === prev.title &&
        text === prev.text && image === prev.image && imageKey === prev.imageKey &&
        omittedBytes === (prev.omittedBytes ?? 0)) {
      if (cr) this.#pendingCR.add(prev); else this.#pendingCR.delete(prev);
      return prev;
    }
    if (prev) {
      while (evict-- > 0) this.#evict();
      this.#bytes -= prev.bytes;
    } else {
      while (this.#length >= this.#slots.length || this.#bytes + bytes > this.#maxBytes) this.#evict();
    }
    const index = prev ? this.indexOf(prev.seq) : this.#length++;
    const entry = Object.freeze({seq: prev?.seq ?? this.#next++, id, kind, state, agent, title, text, image, bytes,
      ...(imageKey !== undefined && {imageKey}), ...(omittedBytes && {omittedBytes})});
    this.#latest = entry;
    if (cr) this.#pendingCR.add(entry);
    this.#slots[(this.#start + index) % this.#slots.length] = entry;
    this.#bytes += bytes;
    if (id !== undefined) this.#ids.set(id, entry);
    this.#version++;
    return entry;
  }
  find(query, from = 0, direction = 1) {
    if (!Number.isSafeInteger(from) || (direction !== 1 && direction !== -1)) throw new RangeError("search range");
    const term = checked(query, 1024, "query").normalize("NFC").toLowerCase();
    const n = this.#length;
    if (!term || !n) return -1;
    let i = (from % n + n) % n;
    for (let count = 0; count < n; count++) {
      const r = this.at(i);
      if ((r.agent + "\n" + r.title + "\n" + r.text).normalize("NFC").toLowerCase().includes(term)) return i;
      i = (i + direction + n) % n;
    }
    return -1;
  }
  selection(start, end = start, maxBytes = 16384) {
    limit(maxBytes, 4 * 1024 * 1024, "maxBytes");
    if (!this.at(start) || !this.at(end) || start < 0 || end < 0) throw new RangeError("Selection out of range");
    const parts = [];
    for (let i = Math.min(start,end); i <= Math.max(start,end); i++) {
      const item = this.at(i);
      const content = item.text || item.title;
      maxBytes -= byteLen(content) + (parts.length ? 2 : 0);
      if (maxBytes < 0) throw new RangeError("Selection too long");
      parts.push(content);
    }
    return parts.join("\n\n");
  }
}

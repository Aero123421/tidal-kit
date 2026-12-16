// The host owns the original bytes. Only the deck holds decoded thumbnails.
// Keys stay distinct across stores, clears, rotations and slot reuse.
export class CaptureStore {
  #deck;
  #loading = new WeakSet();
  #records = new Map();
  #prefix = "capture-" + crypto.randomUUID() + "-";
  #next = 1;
  #max;

  constructor(deck, {maxEntries = 4096} = {}) {
    if (!deck || !["digest", "loadPNG", "remove"].every(k => typeof deck[k] === "function"))
      throw new TypeError("Expected ImageDeck");
    if (!Number.isSafeInteger(maxEntries) || maxEntries < 1 || maxEntries > 65536)
      throw new RangeError("maxEntries");
    this.#deck = deck;
    this.#max = maxEntries;
  }

  get size() { return this.#records.size; }

  reserve(image, {sha256} = {}) {
    if (!Number.isSafeInteger(image) || image < 1 || image > 65536)
      throw new RangeError("image");
    if (sha256 !== undefined && (typeof sha256 !== "string" || !/^[a-f0-9]{64}$/i.test(sha256)))
      throw new TypeError("Expected a SHA-256 hex digest");
    const ref = Object.freeze({image, imageKey: this.#prefix + this.#next++});
    if (this.size === this.#max) this.remove(this.#records.keys().next().value);
    this.#records.set(ref.imageKey, {...ref, state:"pending", sha256:sha256?.toLowerCase()});
    return ref;
  }

  info(key) {
    const record = this.#records.get(key);
    if (!record) return;
    // A thumbnail may have left the deck before its transcript row expires.
    if (record.state === "ready" && this.#deck.digest(key) !== record.sha256)
      record.state = "expired";
    return Object.freeze({...record});
  }

  status(key) {
    const item = this.info(key);
    switch (item?.state) {
      case "ready": return;
      case "pending": return "Capture pending";
      case "unavailable": return item.reason || "PNG unavailable";
      default: return item?.reason || "Capture expired";
    }
  }

  // Superseded reads and I/O failures must not leave a permanent spinner.
  // Do not accept arbitrary future bytes for an expired unpinned record.
  expire(key, reason) {
    const record = this.#records.get(key);
    if (!record) return false;
    this.#deck.remove(key);
    this.#records.set(key, {image:record.image, imageKey:key, sha256:record.sha256,
      state:reason ? "unavailable" : "expired",
      reason:reason ? String(reason).slice(0, 128).replace(/[\x00-\x1f\x7f-\x9f]/g, " ") : undefined});
    return true;
  }

  async loadPNG(key, bytes, {transfer = false} = {}) {
    const record = this.info(key);
    if (!record || record.state === "ready" ||
        (record.state !== "pending" && !record.sha256)) return false;
    // Use record identity as a cancellation token even across clear + reserve.
    // Duplicate in-flight submissions for this key cannot replace the first.
    if (this.#loading.has(this.#records.get(key))) return false;
    const pending = {image:record.image, imageKey:key, state:"pending", sha256:record.sha256};
    this.#records.set(key, pending);
    this.#loading.add(pending);
    try {
      const committed = await this.#deck.loadPNG(key, bytes, {sha256:record.sha256, transfer});
      if (this.#records.get(key) !== pending) return false;
      if (!committed) { this.expire(key); return false; }
      const digest = this.#deck.digest(key);
      if (!digest || (pending.sha256 && pending.sha256 !== digest)) {
        this.expire(key, digest ? "Capture expired (SHA-256 mismatch)" : undefined);
        return false;
      }
      pending.sha256 = digest;
      pending.state = "ready";
      return true;
    } catch (error) {
      if (this.#records.get(key) !== pending) return false;
      if (error?.code === "PNG_DIGEST_MISMATCH") {
        this.expire(key, "Capture expired (SHA-256 mismatch)");
        return false;
      }
      this.expire(key, error?.message || "PNG unavailable");
      throw error;
    } finally {
      this.#loading.delete(pending);
    }
  }

  remove(key) {
    if (!this.#records.delete(key)) return false;
    this.#deck.remove(key);
    return true;
  }

  clear() {
    for (const key of this.#records.keys()) this.remove(key);
  }
}

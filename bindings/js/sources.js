// Files are selected by the host. Log records may reference numeric slots only.
import { open } from "node:fs/promises";
import { constants } from "node:fs";
const flags = constants.O_RDONLY | (constants.O_NONBLOCK ?? 0);

export function redrawLimit(value) {
  if (!/^[1-9]\d{0,2}$/.test(value) || +value > 240)
    throw new Error("Use --max-fps N with an integer from 1 to 240");
  return Number(value);
}

export function previewSize(value) {
  const size = /^([1-9]\d{0,3})x([1-9]\d{0,3})$/i.exec(value);
  if (!size || +size[1] > 1280 || +size[2] > 960)
    throw new Error("Use --preview-max WIDTHxHEIGHT in pixels, up to 1280x960");
  return [+size[1], +size[2]];
}

export function previewBounds(count, [width, height] = [1280, 960]) {
  return { maxWidth: count <= 4 ? width : Math.min(width, 800),
    maxHeight: count <= 4 ? height : Math.min(height, 540) };
}

export function sixelCells(arg) {
  const m = /^(\d{1,3})x(\d{1,3})$/i.exec(arg);
  if (!m || +m[1] < 1 || +m[2] < 1 || +m[1] > 256 || +m[2] > 256)
    throw new Error("Use --sixel WIDTHxHEIGHT in pixels per cell, for example 10x20");
  return { cellWidth: +m[1], cellHeight: +m[2] };
}

// through is a conservative upper bound for a mutable source, supplied by
// follow() when the producer did not record a digest. Never wait for a
// later version of the path to satisfy a historical event.
export async function readPNG(path, {through} = {}) {
  const file = await open(path, flags);
  try {
    const stat = await file.stat({bigint:true});
    if (!stat.isFile() || !stat.size || stat.size > 16 * 1024 * 1024)
      throw new Error("Expected a regular PNG of at most 16 MiB");
    if (through !== undefined && stat.mtimeNs > through)
      throw new Error("Capture expired (source changed)");
    const bytes = new Uint8Array(Number(stat.size));
    let pos = 0;
    while (pos < bytes.length) {
      const { bytesRead } = await file.read(bytes, pos, bytes.length - pos, pos);
      if (!bytesRead) throw new Error("File changed while reading");
      pos += bytesRead;
    }
    const after = await file.stat({bigint:true});
    if (after.size !== stat.size || after.mtimeNs !== stat.mtimeNs)
      throw new Error("File changed while reading");
    return bytes;
  } finally { await file.close(); }
}

const chunkSize = 64 * 1024;
const overlap = 1024;

// A long unfinished record may share its last KiB with a different run.
// Check its earlier bytes once, when the LF actually arrives. Never rescan
// a growing partial line on every idle poll or one-byte append.
async function samePrefix(file, position, expected) {
  const scratch = Buffer.allocUnsafe(Math.min(chunkSize, expected.length));
  for (let i = 0; i < expected.length;) {
    const { bytesRead } = await file.read(scratch, 0, Math.min(scratch.length, expected.length - i), position + i);
    if (!bytesRead || !scratch.subarray(0, bytesRead).equals(expected.subarray(i, i + bytesRead))) return false;
    i += bytesRead;
  }
  return true;
}

// Read a bounded piece per tick, retaining at most one unfinished record.
export function follow(path, accept, {maxLine = 8192, tailBytes = 0, reset, invalid} = {}) {
  const strict = new TextDecoder("utf-8", { fatal: true });
  const empty = Buffer.alloc(0);
  let offset = 0, device, inode, skipping = false, checkpoint = empty;
  let pending = empty, used = 0;
  const buffer = Buffer.alloc(chunkSize + overlap);
  return async () => {
    const file = await open(path, flags);
    try {
      const stat = await file.stat({bigint:true});
      if (!stat.isFile()) throw new Error("Expected a regular log");
      const size = Number(stat.size);
      if (!Number.isSafeInteger(size)) throw new RangeError("Log size");
      let restart = stat.dev !== device || stat.ino !== inode || size < offset;
      let bytesRead = 0;
      if (!restart) {
        // Refill after truncation can preserve inode, size and timestamps.
        // Read the overlap and any new bytes together, even at EOF.
        const n = checkpoint.length;
        const length = n + Math.min(chunkSize, size - offset);
        if (!length) return false;
        ({ bytesRead } = await file.read(buffer, 0, length, offset - n));
        if (bytesRead < n) return false; // concurrent shrink, re-stat next tick
        restart = !checkpoint.equals(buffer.subarray(0, n));
        if (!restart && used > n && buffer.subarray(n, bytesRead).includes(10)) {
          restart = !(await samePrefix(file, offset - used, pending.subarray(0, used - n)));
        }
      }
      if (restart) {
        if (inode !== undefined) reset?.();
        device = stat.dev; inode = stat.ino; offset = 0;
        pending = checkpoint = empty;
        used = 0;
        skipping = false;
        if (tailBytes && size > tailBytes) {
          offset = size - tailBytes;
          const prev = await file.read(buffer, 0, 1, offset - 1);
          skipping = prev.bytesRead !== 1 || buffer[0] !== 10;
        }
        if (offset === size) return false;
        ({ bytesRead } = await file.read(buffer, 0, Math.min(chunkSize, size - offset), offset));
      }

      // Keep this poll's file size and mtime paired, even on a growing log.
      const bytes = buffer.subarray(checkpoint.length, bytesRead);
      if (!bytes.length) return false;
      offset += bytes.length;
      checkpoint = Buffer.from(buffer.subarray(Math.max(0, bytesRead - overlap), bytesRead));
      let start = 0;
      for (let i = bytes.indexOf(10); i >= 0; i = bytes.indexOf(10, start)) {
        const length = used + i - start;
        if (!skipping && length > 0 && length <= maxLine) {
          const fragment = bytes.subarray(start, i);
          const line = used ? Buffer.concat([pending.subarray(0, used), fragment]) : fragment;
          let entry;
          try { entry = JSON.parse(strict.decode(line)); } catch {}
          if (entry && typeof entry === "object" && !Array.isArray(entry)) accept(entry, stat.mtimeNs);
          else invalid?.();
        } else if (!skipping && length > maxLine) invalid?.();
        skipping = false;
        used = 0;
        start = i + 1;
      }
      const needed = used + bytes.length - start;
      if (!skipping && needed > maxLine) {
        skipping = true;
        used = 0;
        invalid?.();
      }
      if (!skipping && start < bytes.length) {
        // Amortize tiny appends without allocating maxLine up front.
        if (needed > pending.length) {
          const next = Buffer.allocUnsafe(Math.min(maxLine, Math.max(needed, 2 * pending.length)));
          pending.copy(next, 0, 0, used);
          pending = next;
        }
        used += bytes.copy(pending, used, start);
      } else pending = empty;
      return offset < size;
    } finally { await file.close(); }
  };
}

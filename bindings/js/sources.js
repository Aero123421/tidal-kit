// Files are selected by the host. Log records may reference numeric slots only.
import { open } from "node:fs/promises";
import { constants } from "node:fs";
const flags = constants.O_RDONLY | (constants.O_NONBLOCK ?? 0);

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

// Read a bounded piece per tick, retaining at most one unfinished record.
export function follow(path, accept, {maxLine = 8192, tailBytes = 0, reset, invalid} = {}) {
  const strict = new TextDecoder("utf-8", { fatal: true });
  let offset = 0, inode, skipping = false, pending = Buffer.alloc(0);
  const buffer = Buffer.alloc(65536);
  return async () => {
    const file = await open(path, flags);
    try {
      const stat = await file.stat({bigint:true});
      if (!stat.isFile()) throw new Error("Expected a regular log");
      const size = Number(stat.size);
      if (!Number.isSafeInteger(size)) throw new RangeError("Log size");
      if (stat.ino !== inode || size < offset) {
        if (inode !== undefined) reset?.();
        inode = stat.ino; offset = 0; pending = Buffer.alloc(0); skipping = false;
        if (tailBytes && size > tailBytes) {
          offset = size - tailBytes;
          const prev = await file.read(buffer, 0, 1, offset - 1);
          skipping = prev.bytesRead !== 1 || buffer[0] !== 10;
        }
      }
      // Keep this poll's file size and mtime paired, even on a growing log.
      if (offset === size) return false;
      const { bytesRead } = await file.read(buffer, 0, Math.min(buffer.length, size - offset), offset);
      if (!bytesRead) return false;
      offset += bytesRead;
      const bytes = Buffer.concat([pending, buffer.subarray(0, bytesRead)]);
      let start = 0;
      for (let i = 0; i < bytes.length; i++) {
        if (bytes[i] !== 10) continue;
        if (!skipping && i > start && i - start <= maxLine) {
          let entry;
          try { entry = JSON.parse(strict.decode(bytes.subarray(start, i))); } catch {}
          if (entry && typeof entry === "object" && !Array.isArray(entry)) accept(entry, stat.mtimeNs);
          else invalid?.();
        } else if (!skipping && i - start > maxLine) invalid?.();
        skipping = false;
        start = i + 1;
      }
      if (!skipping && bytes.length - start > maxLine) { skipping = true; invalid?.(); }
      pending = skipping ? Buffer.alloc(0) : bytes.subarray(start);
      return offset < size;
    } finally { await file.close(); }
  };
}


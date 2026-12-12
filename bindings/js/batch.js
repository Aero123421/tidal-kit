// One contiguous bridge call. Pack into private storage before entering Wasm.
const batchEncoder = new TextEncoder();
function batchUint(n, maximum = 0x7fffffff) {
  if (!Number.isInteger(n) || n < 0 || n > maximum) throw new RangeError("Invalid draw record");
  return n;
}
export function submitBatch(wasm, ctx, records) {
  if (!Array.isArray(records) || records.length > 16384) throw new RangeError("Expected up to 16384 records");
  const count = records.length;
  if (!count) return;
  const tableSize = count * 36;
  const table = new DataView(new ArrayBuffer(tableSize));
  let size = 0;
  const strings = [];
  for (let i = 0; i < count; i++) {
    const r = records[i];
    let op, w, h = 0, value = 0;
    switch (r.op) {
      case "text": {
        op = 2;
        w = r.maxWidth ?? 8192;
        const text = r.value;
        if (typeof text !== "string" || text.length > 1048576 - size) throw new RangeError("Expected at most 1 MiB of text");
        const bytes = batchEncoder.encode(text);
        h = bytes.length;
        value = size;
        size += h;
        if (size > 1048576) throw new RangeError("Batch exceeds 1 MiB of text");
        strings.push(bytes);
        break;
      }
      case "fill": {
        op = 1; w = r.width; h = r.height;
        const ch = r.ch ?? " ";
        if (typeof ch !== "string" || !ch || ch.length !== (ch.codePointAt(0)>65535 ? 2 : 1))
          throw new RangeError("Expected one code point");
        value = ch.codePointAt(0);
        break;
      }
      case "line": op = 3; w = r.x1; h = r.y1; break;
      case "progress":
        op = 4; w = r.width;
        if (!Number.isFinite(r.value)) throw new RangeError("Expected a finite progress value");
        value = Math.round(Math.max(0,Math.min(1,r.value))*1000);
        break;
      default: throw new TypeError("Unknown draw record");
    }
    const fields = [op, batchUint(r.x), batchUint(r.y), batchUint(w), batchUint(h), value,
      batchUint(r.fg ?? (op>=3 ? 0x69e1e5 : 0xf2f1fc),0xffffff),
      batchUint(r.bg ?? 0x0b0e18,0xffffff), batchUint(r.attrs ?? 0,63)];
    for(let j=0;j<9;j++) table.setUint32(i*36+j*4,fields[j],true);
  }
  const total = tableSize + size;
  const ptr = wasm.tidal_alloc(total) >>> 0;
  if (!ptr) throw new Error("Batch allocation failed");
  try {
    const bytes = new Uint8Array(wasm.memory.buffer,ptr,total);
    bytes.set(new Uint8Array(table.buffer));
    let offset = tableSize;
    for(const data of strings){ bytes.set(data,offset); offset+=data.length; }
    if (!wasm.tidal_batch(ctx,ptr,count,ptr+tableSize,size)) throw new RangeError("Batch work limit exceeded");
  } finally {
    wasm.tidal_free(ptr,total);
  }
}

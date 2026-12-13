import { FilterIndex } from "tidal-kit";

function rejects(call: () => unknown) {
  try { call(); } catch (e) {
    if (e instanceof RangeError) return;
    throw e;
  }
  throw new Error("accepted 513 bytes");
}

export async function search(labels: Uint8Array[], queries: Uint8Array[], wasm: Uint8Array) {
  const index = await FilterIndex.create(labels, wasm);
  try {
    for (const query of queries) {
      if (query.length > 512) {
        rejects(() => index.filter(query));
        rejects(() => index.find(0, query));
        console.log("limit");
        continue;
      }
      const rows = index.filter(query), first = new Uint32Array([99]);
      if (index.filterInto(query, first) !== rows.length || first[0] !== (rows[0] ?? 99))
        throw new Error("bad bounded results");
      for (let start = 0; start <= labels.length; start++) {
        const expected = rows.filter(id => id >= start);
        const suffix = index.filter(query, start);
        if (suffix.length !== expected.length || suffix.some((id, i) => id !== expected[i]))
          throw new Error("wrong suffix IDs");
        first[0] = 99;
        if (index.filterInto(query, first, start) !== expected.length || first[0] !== (expected[0] ?? 99))
          throw new Error("bad bounded suffix");
      }
      console.log(Array.from(rows, i => {
        const hit = index.find(i, query);
        if (!hit) throw new Error("missing span");
        return `${i}:${hit.start}:${hit.end}`;
      }).join(" "));
    }
  } finally {
    index.destroy();
  }
}

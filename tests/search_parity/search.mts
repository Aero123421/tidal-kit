import { FilterIndex } from "tidal-kit";

export async function search(labels = [new Uint8Array()], queries = labels, wasm = new Uint8Array()) {
  const results = [];
  const index = await FilterIndex.create(labels, wasm);
  try {
    for (const query of queries) {
      if (query.length > 512) {
        for (const tryQuery of [() => index.filter(query), () => index.find(0, query)]) {
          try { tryQuery(); } catch (error) {
            if (error instanceof RangeError) continue;
            throw error;
          }
          throw new Error("accepted 513 bytes");
        }
        results.push("limit");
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
      results.push(Array.from(rows, i => {
        const hit = index.find(i, query);
        if (!hit) throw new Error("missing span");
        return `${i}:${hit.start}:${hit.end}`;
      }).join(" "));
    }
    return results;
  } finally {
    index.destroy();
  }
}

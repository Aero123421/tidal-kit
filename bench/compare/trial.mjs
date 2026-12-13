import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { performance } from "node:perf_hooks";
import { pathToFileURL } from "node:url";
import { columns, rows, fixture } from "./fixture.mjs";

const [engine, root, casesJSON, warmup, measured] = process.argv.slice(2);
const bg = 0x111827, fg = 0xf1f5f9;

async function createBuffer() {
  if (engine === "tidal") {
    const { Tidal } = await import(pathToFileURL(root + "/bindings/js/index.js"));
    const buffer = await Tidal.create(columns, rows);
    const style = { fg, bg };
    return {
      clear: () => buffer.clear(bg),
      write: (text, y) => buffer.text(0, y, text, style),
      snapshot: () => buffer.snapshot(),
      destroy: () => buffer.destroy(),
    };
  }

  assert.equal(engine, "opentui");
  const { ResourceContext, OptimizedBuffer, RGBA } = await import("@opentui/core");
  const owner = new ResourceContext({ objectCapacity: 16, renderCellsMax: columns * rows });
  const buffer = OptimizedBuffer.create(columns, rows, "unicode", { owner });
  const ink = RGBA.fromHex("#" + fg.toString(16));
  const paper = RGBA.fromHex("#" + bg.toString(16));
  const decoder = new TextDecoder("utf-8", { fatal: true });
  return {
    clear: () => buffer.clear(paper),
    write: (text, y) => buffer.drawText(text, 0, y, ink, paper),
    snapshot() {
      // OpenTUI terminates every row with LF. Tidal uses LF between rows.
      const text = decoder.decode(buffer.getRealCharBytes(true));
      return text.endsWith("\n") ? text.slice(0, -1) : text;
    },
    destroy() { buffer.destroy(); owner.destroy(); },
  };
}

const buffer = await createBuffer();
function repaint(lines) {
  buffer.clear();
  for (let y = 0; y < rows; y++) buffer.write(lines[y], y);
}

function trial(name) {
  const [kind, mode] = name.split("/");
  const { base, frames } = fixture(kind);
  const paint = kind === "scroll" ? repaint : lines => buffer.write(lines.at(-1), rows - 1);
  const capture = mode === "capture";
  const snapshots = new Array(frames.length);
  const digest = createHash("sha256");
  repaint(base);
  for (const frame of frames) {
    paint(frame.lines);
    const text = buffer.snapshot();
    assert.equal(text, frame.expected);
    digest.update(text + "\n");
  }

  let wallMs = 0, cpuUs = 0;
  for (let pass = -Number(warmup); pass < Number(measured); pass++) {
    repaint(base);
    const cpu = process.cpuUsage();
    const start = performance.now();
    for (let i = 0; i < frames.length; i++) {
      paint(frames[i].lines);
      if (capture) snapshots[i] = buffer.snapshot();
    }
    const elapsed = performance.now() - start;
    const used = process.cpuUsage(cpu);
    if (pass >= 0) {
      wallMs += elapsed;
      cpuUs += used.user + used.system;
    }
    if (capture) {
      for (let i = 0; i < frames.length; i++) assert.equal(snapshots[i], frames[i].expected);
    } else {
      assert.equal(buffer.snapshot(), frames.at(-1).expected);
    }
  }
  const count = frames.length * Number(measured);
  return { sha256: digest.digest("hex"), wallUs: wallMs * 1000 / count, cpuUs: cpuUs / count };
}

try {
  const results = {};
  for (const name of JSON.parse(casesJSON)) results[name] = trial(name);
  console.log(JSON.stringify({ engine, peakRssKiB: process.resourceUsage().maxRSS, results }));
} finally {
  buffer.destroy();
}

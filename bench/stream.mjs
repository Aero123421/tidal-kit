// node bench/stream.mjs [path/to/another/trusted/tidal-kit]
// Timed work includes Transcript.push, SessionView.draw and Tidal.render.
// No terminal, timers, image deck or I/O during samples.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

if (process.argv.length > 3) throw new Error("Usage: node bench/stream.mjs [trusted-kit-root]");
const js = process.argv[2] ? pathToFileURL(resolve(process.argv[2], "bindings/js") + "/")
  : new URL("../bindings/js/", import.meta.url);
const { Tidal } = await import(new URL("index.js", js));
const { SessionView } = await import(new URL("session.js", js));
const { version } = JSON.parse(await readFile(new URL("package.json", js), "utf8"));
const warmup = 4, samples = 24;
const ui = await Tidal.create(120, 32);
const round = n => +n.toFixed(3);
const records = Array.from({length: 1024}, (_, id) =>
  JSON.stringify({id, text: "今回の修正を実機で確認します。", ok: true}));

function run(kind, text, next) {
  const view = new SessionView();
  const log = view.transcript;
  log.push({ id: "stream", kind, text, state: "running" });
  if (kind === "tool") view.toggle();
  assert.equal(view.collapsed(view.selected), false);
  const times = [], bytes = [];
  let expected = text;
  for (let i = 0; i < warmup + samples; i++) {
    const start = performance.now();
    const delta = next(i);
    log.push({ id: "stream", delta });
    view.draw(ui);
    const ansi = ui.render();
    const elapsed = performance.now() - start;
    expected += delta;
    if (i >= warmup) {
      times.push(elapsed);
      bytes.push(ansi.length);
    }
  }
  assert.equal(view.selected.text, expected);
  assert.ok(bytes.every(n => n > 0), "each timed update should change the frame");
  times.sort((a,b) => a-b);
  bytes.sort((a,b) => a-b);
  const median = values => (values[samples / 2 - 1] + values[samples / 2]) / 2;

  // Keep counting overhead out of the timing. Measure one extra append.
  let measureCalls = 0;
  const measure = ui.measure;
  ui.measure = function(value) { measureCalls++; return measure.call(this, value); };
  try {
    log.push({ id: "stream", delta: next(warmup + samples) });
    view.draw(ui);
    assert.ok(ui.render().length > 0);
  } finally { ui.measure = measure; }
  return {
    startBytes: Buffer.byteLength(text), endBytes: Buffer.byteLength(expected), samples,
    medianMs: round(median(times)), p95Ms: round(times[Math.ceil(samples * 0.95) - 1]),
    medianAnsiBytes: median(bytes), nextUpdateMeasureCalls: measureCalls,
  };
}

try {
  const expandedTool = [100, 400, 800].map(count =>
    run("tool", "[" + records.slice(0, count).join(","), i => "," + records[count + i]));
  const shortReply = run("message", "## 結果\n**確認** ", () => "追記");
  const paragraphs = run("message", ("日".repeat(100) + "\n").repeat(203), () => "追記");
  const mixed = run("message", "か\u3099🇯🇵👩🏽‍💻e\u0301".repeat(1200), () => "👍🏽");
  console.log(JSON.stringify({ version, node: process.version, platform: process.platform, arch: process.arch,
    columns: ui.width, rows: ui.height, warmup, expandedTool, shortReply, paragraphs, mixed }, null, 2));
} finally { ui.destroy(); }

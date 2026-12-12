// Replay two local captures as a small agent session. No browser or model required.
import { mkdtemp, appendFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as wait } from "node:timers/promises";
import { start } from "../bindings/js/agent-starter.js";

const files = ["desktop", "mobile"].map(name => fileURLToPath(new URL("./review/" + name + ".png", import.meta.url)));
const steps = [
  { agent: "Browser", text: "双鯉   1280 × 820", image: 1 },
  { agent: "Browser", text: "縦画面に切り替え" },
  { agent: "Browser", text: "双鯉   390 × 790", image: 2 },
  { agent: "Review", text: "操作部の位置を見比べる" },
  { agent: "Review", text: "C で並べて表示   Z で拡大" },
];
const dir = await mkdtemp(join(tmpdir(), "tidal-review-"));
const file = join(dir, "run.jsonl");
const controller = new AbortController();
let replay;
try {
  await writeFile(file, "", { flag: "wx" });
  replay = (async () => {
    for (const step of steps) {
      await appendFile(file, JSON.stringify(step) + "\n");
      await wait(1450, undefined, {signal: controller.signal});
    }
  })().catch(err => err);
  await start(["--events", file, ...files, ...process.argv.slice(2)]);
} finally {
  controller.abort();
  const error = await replay;
  await rm(dir, {recursive:true, force:true});
  if (error && error.name !== "AbortError") throw error;
}

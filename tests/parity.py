"""Compare the C ABI from Python to the packaged JS + Wasm, byte for byte."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import Tidal

javascript = """
import { Tidal } from "./bindings/js/index.js";
import { createHash } from "node:crypto";
const sample = "한🧑🏻‍❤️‍💋‍🧑🏼";
const edge = await Tidal.create(4, 1);
if (edge.measure(sample) !== 4 || edge.text(0, 0, sample) !== 4 || edge.snapshot() !== sample)
  throw new Error("Wide glyph lost at the right edge");
edge.destroy();
const ui = await Tidal.create(80, 24);
const hashes = [];
const record = () => hashes.push(createHash("sha256").update(ui.render()).digest("hex"));
for (const mode of ["rgb","mono","indexed"]) {
  ui.setMode(mode);
  ui.clear();
  ui.panel(0,0,80,24);
  for (let i=0; i<30; i++) {
    ui.batch([
      {op:"fill",x:1,y:1,width:65,height:1},
      {op:"text",x:i+1,y:1,value:"潮 é #️⃣ 👩‍👩‍👧‍👦 한🧑🏻‍❤️‍💋‍🧑🏼",attrs:1},
      {op:"line",x:2,y:12,x1:128,y1:12+i,fg:0x4866aa},
      {op:"progress",x:1,y:21,width:70,value:i/40},
    ]);
    record();
    record();
  }
  ui.invalidate();
  record();
}
ui.destroy();
console.log(JSON.stringify(hashes));
"""

def main():
    output = subprocess.check_output(["node", "--input-type=module", "-e", javascript], cwd=ROOT)
    expected = json.loads(output)
    hashes = []
    sample = "한🧑🏻‍❤️‍💋‍🧑🏼"
    with Tidal(4, 1) as edge:
        assert edge.measure(sample) == edge.text(0, 0, sample) == 4
        assert edge.snapshot() == sample
    with Tidal(80, 24) as ui:
        def record():
            hashes.append(hashlib.sha256(ui.render()).hexdigest())
        for mode in ["rgb", "mono", "indexed"]:
            ui.set_mode(mode)
            ui.clear()
            ui.panel(0, 0, 80, 24)
            for i in range(30):
                with ui.commands() as draw:
                    draw.fill(1, 1, 65, 1)
                    draw.text(i+1, 1, "潮 é #️⃣ 👩‍👩‍👧‍👦 한🧑🏻‍❤️‍💋‍🧑🏼", attrs=1)
                    draw.line(2, 12, 128, 12+i, 0x4866aa)
                    draw.progress(1, 21, 70, i/40)
                record()
                record()
            ui.invalidate()
            record()
    assert len(hashes) == len(expected) == 183
    for i, (native, wasm) in enumerate(zip(hashes, expected)):
        assert native == wasm, (i, native, wasm)
    print("PASS 183 identical ANSI frames across native + Wasm, including idle frames")

if __name__ == "__main__":
    main()

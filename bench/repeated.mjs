// Repeated file notifications for an unchanged screenshot. Excludes disk I/O.
import { ImageDeck } from "../bindings/js/attachments.js";
import { Tidal } from "../bindings/js/index.js";
import { readFile } from "node:fs/promises";
import assert from "node:assert/strict";
const fixture = await readFile(new URL("../examples/review/desktop.png", import.meta.url));
const deck = await ImageDeck.create({mode:"kitty",maxWidth:1280,maxHeight:960});
const ui = await Tidal.create(120,40);
let imageBytes = 0;
async function frame() {
  assert.equal(await deck.loadPNG("screen", fixture), true);
  deck.begin();
  assert.ok(deck.draw(ui,"screen",{x:0,y:0,cols:88,rows:28}));
  deck.prepare?.(ui);
  ui.render();
  await deck.present(chunk=>{imageBytes += chunk.byteLength;});
}
try {
  await frame();
  const first = imageBytes;
  imageBytes = 0;
  const ticks=[];
  for (let i=0; i<60; i++) {
    const t=performance.now();await frame();ticks.push(performance.now()-t);
  }
  ticks.sort((a,b)=>a-b);
  const {decoded,reused} = deck.stats;
  assert.equal(imageBytes,0);
  if (reused!==undefined) {
    assert.equal(decoded,1);
    assert.equal(reused,60);
  }
  const pkg = JSON.parse(await readFile(new URL("../bindings/js/package.json",import.meta.url),"utf8"));
  console.log(JSON.stringify({version:pkg.version,node:process.version,platform:process.platform,arch:process.arch,
    fixtureBytes:fixture.length,firstImageBytes:first,repeatedFrames:ticks.length,
    repeatedImageBytes:imageBytes,decoded,reused:reused??0,
    medianMs:+ticks[29].toFixed(4),p95Ms:+ticks[56].toFixed(4)},null,2));
} finally {await deck.destroy();ui.destroy();}

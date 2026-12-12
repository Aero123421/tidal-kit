import test from "node:test";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";
import { appendFile, mkdtemp, rename, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { follow, readPNG, sixelCells } from "./sources.js";
import { SessionView } from "./session.js";

async function pathFor(t) {
  const dir = await mkdtemp(join(tmpdir(),"tidal-session-"));
  t.after(()=>rm(dir,{recursive:true,force:true}));
  return join(dir,"会話 1.jsonl");
}
test("follow preserves UTF-8 across chunks, skips one oversized row, and waits for LF",async t=>{
  const path=await pathFor(t);
  let invalid=0;
  const records=[], poll=follow(path,r=>records.push(r),{maxLine:65536,invalid(){invalid++;}});
  const prefix='{"text":"';
  await writeFile(path,prefix+"x".repeat(65535-prefix.length)+'鯉"}\n{"text":"次"}\n{"id":"p"}');
  assert.equal(await poll(),true);
  assert.equal(records.length,0);
  assert.equal(await poll(),false);
  assert.deepEqual(records,[{text:"次"}]);
  assert.equal(invalid,1);
  await appendFile(path,'\n');
  await poll();
  assert.deepEqual(records[1],{id:"p"});
  const accepted=[];
  const full=follow(path,r=>accepted.push(r),{maxLine:131072});
  await full();await full();
  assert.equal(accepted[0].text.at(-1),"鯉");
});
test("follow handles tail boundary, invalid UTF-8, oversized chunks, truncation and rotation",async t=>{
  const path=await pathFor(t);
  let invalid=0, resets=0;
  const a=[], row='{"id":"ok"}\n';
  const poll=follow(path,r=>a.push(r.id),{maxLine:64,tailBytes:2*row.length,invalid(){invalid++;},reset(){resets++;}});
  await writeFile(path,'{"id":"ignored"}\n'+row+row);
  await poll();
  assert.deepEqual(a,["ok","ok"]);
  await appendFile(path,Buffer.concat([Buffer.from('{"text":"'),Buffer.of(255),Buffer.from('"}\nnull\n'+ "A".repeat(160000)+"\n"+row)]));
  while(await poll()){}
  assert.equal(invalid,3);
  assert.equal(a.length,3);
  await writeFile(path,'{"id":"new"}\n');
  await poll();
  await rename(path,path+".old");
  await writeFile(path,'{"id":"a different value"}\n'+row);
  await poll();
  assert.deepEqual(a.slice(-2),["new","ok"]);
  assert.equal(resets,2);
});
test("source limits reject invalid dimensions and empty files",async t=>{
  for(const s of ["1","20x0","-1x5","257x11","50x20px"])assert.throws(()=>sixelCells(s));
  assert.deepEqual(sixelCells("10x20"),{cellWidth:10,cellHeight:20});
  const path=await pathFor(t);
  await writeFile(path,"");
  await assert.rejects(readPNG(path),/regular PNG/);
});
test("theme repaints reserved SIXEL regions exclusively",()=>{
  for (const mode of ["kitty","cells","sixel"]) {
    let invalidations=0;
    const view=new SessionView(undefined,{deck:{mode,invalidate(){invalidations++;}}});
    view.handle({type:"key",code:"char",text:"t"});
    assert.equal(invalidations,mode==="sixel"?1:0);
  }
});

test("log observation bounds a mutable image read unless explicitly pinned",async t=>{
  const path=await pathFor(t);
  await writeFile(path,'{"image":1}\n');
  let through;
  const poll=follow(path,(_,mtime)=>{ through=mtime; });
  await poll();
  assert.equal(typeof through,"bigint");
  assert.ok((await readPNG(path,{through})).length);
  await assert.rejects(readPNG(path,{through:through-1n}), /Capture expired/);
  assert.ok((await readPNG(path)).length);
});

test("session only accepts fixed slots, checks digests and preserves invalid attachments' tool states",async t=>{
  const path = await pathFor(t), slot = path + ".png";
  const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGPgFlP8z8nJyQAABw0BXVapxQQAAAAASUVORK5CYII=", "base64");
  const hash = createHash("sha256").update(png).digest("hex");
  await writeFile(slot,png);
  const snapshot = async (row,...options) => {
    await writeFile(path, JSON.stringify({kind:"tool", state:"error", text:"failure-kept", ...row})+"\n");
    const cli = fileURLToPath(new URL("./cli.js",import.meta.url));
    return execFileSync(process.execPath,[cli,"session","--snapshot","--events",path,slot,...options],
      {encoding:"utf8",stdio:["ignore","pipe","pipe"]});
  };
  const captured = await snapshot({image:1,imageKey:"outside",imageSHA256:hash});
  assert.ok(captured.includes("#" + hash.slice(0,8)));
  assert.doesNotMatch(captured,/outside|Capture pending|unavailable/);
  const stale = await snapshot({image:1,imageSHA256:"0".repeat(64)});
  assert.match(stale,/SHA-256 mismatch/);
  const live = await snapshot({image:1,imageSHA256:"0".repeat(64)},"--live-images");
  assert.match(live,/Live 会話/);
  assert.doesNotMatch(live,/mismatch/);
  for (const row of [{image:slot},{image:2},{image:1,imageSHA256:"oops"}]) {
    const bad = await snapshot(row);
    assert.match(bad,/1 bad image/);
    assert.match(bad,/failure-kept/);
    assert.match(bad,/error/);
    assert.doesNotMatch(bad,/Preview/);
  }
});

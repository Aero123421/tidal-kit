import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { Tidal } from "../../bindings/js/index.js";
import { Review } from "./review.mjs";
import { readEvents } from "./events.mjs";

const request = (id, text="久しぶり") => ({type:"request", id, action:"Update text", text});
const key = (view, k) => view.handle({type:"key", code:k.length === 1 ? "char" : k, text:k});
async function setup(t, w=96, h=16) {
  const ui = await Tidal.create(w,h);
  t.after(() => ui.destroy());
  const view = new Review();
  const draw = () => { view.draw(ui); return ui.snapshot(); };
  return {ui,view,draw};
}

test("decode split UTF-8, merge streamed history, keep request separate", async t => {
  const {view,draw} = await setup(t);
  const chunks = [{id:"x",text:"Part"},request("x"),{id:"x",delta:" two"}]
    .map(r => JSON.stringify(r) + "\r\n").join("");
  await readEvents([...Buffer.from(chunks)].map(byte => Buffer.from([byte])), view);
  assert.equal(view.ended,true);
  assert.match(draw(), /Part two/);
  assert.match(draw(), /久しぶり/);
  assert.throws(() => view.accept(request("x","other")));
  for (let i=0; i<4100; i++) view.accept({text:"new"});
  assert.equal(view.log.get("x"),undefined);
  assert.equal(view.current.id,"x");
});

test("invalid or unfinished input never yields a partial request", async () => {
  for (const chunk of [Buffer.alloc(131073), Buffer.from([255,10]),
    Buffer.from(JSON.stringify(request("x"))), Buffer.from("{}\n{\n")]) {
    const view = new Review();
    await assert.rejects(readEvents([chunk], view));
    assert.equal(view.pending.length,0);
  }
  const view = new Review();
  for (const bad of [request(""),request("x","a\x1b[2J"),request("x","a\u202eb"),
    {...request("x"), hidden:"ignore"}, {type:"withdraw",id:"missing"}])
    assert.throws(() => view.accept(bad));
  for (let i=0; i<64; i++) view.accept(request(String(i)));
  assert.throws(() => view.accept(request("extra")));
});

test("withdrawal during confirmation cannot redirect a decision to the next item", async t => {
  const {view,draw} = await setup(t);
  view.accept(request("one"));
  draw();
  key(view,"a");
  assert.equal(key(view,"enter"),undefined);
  assert.match(draw(), /Enter allow/);
  view.accept(request("two"));
  view.accept({type:"withdraw",id:"one"});
  assert.equal(key(view,"enter"),undefined);
  assert.throws(() => view.accept(request("one")));
  assert.match(draw(), /Withdrawn one/);
  key(view,"d");
  draw();
  assert.deepEqual(key(view,"enter"),{id:"two", decision:"deny"});
  assert.equal(key(view,"enter"),undefined);
  assert.throws(() => view.accept(request("two")));
});

test("review a long narrow request, cancel on resize, focus loss, paste or escape", async t => {
  const {view,draw,ui} = await setup(t,36,11);
  view.accept(request("a","Line\n".repeat(6)+"Last"));
  view.accept(request("b"));
  draw();
  key(view,"a");
  assert.match(draw(), /read to end/);
  for (let i=0;i<3;i++) { key(view,"page_down"); draw(); }
  assert.match(draw(), /Last/);
  for (const event of [{type:"paste",text:"a\r"},{type:"focus",focused:false},{type:"key",code:"escape"}]) {
    key(view,"a");
    assert.match(draw(), /Enter allow/);
    view.handle(event);
    assert.equal(key(view,"enter"),undefined);
    draw();
  }
  key(view,"a");
  draw();
  ui.resize(32,10);
  assert.match(draw(), /Resize/);
  assert.equal(key(view,"enter"),undefined);
  ui.resize(40,14);
  draw();
  key(view,"right");
  key(view,"a");
  assert.doesNotMatch(draw(), /Enter allow/);
  key(view,"tab");
  assert.match(draw(), /Review \(2\)/);
  key(view,"a");
  draw();
  assert.equal(key(view,"enter"),undefined);
  key(view,"tab");
  draw();
  key(view,"a");
  draw();
  assert.deepEqual(key(view,"enter"),{id:"b", decision:"allow"});
});

test("CLI snapshots consume a file or stdin and expose no ANSI or decisions", () => {
  const cli = fileURLToPath(new URL("../approvals.mjs",import.meta.url));
  const run = (args,input) => spawnSync(process.execPath,[cli,...args,"--snapshot","48","16"],{encoding:"utf8",input});
  const sample = run([]);
  assert.equal(sample.status,0,sample.stderr);
  assert.match(sample.stdout,/edit-17/);
  const stdin = run(["--events","-"],JSON.stringify(request("stdin"))+"\n");
  assert.equal(stdin.status,0,stdin.stderr);
  assert.match(stdin.stdout,/stdin/);
  assert.doesNotMatch(stdin.stdout,/\x1b|"decision"/);
  const invalid = run(["--events","-"],"{secret}\n");
  assert.equal(invalid.status,1);
  assert.equal(invalid.stdout,"");
  assert.doesNotMatch(invalid.stderr,/secret/);
});

test("six proposal lines and an uncut withdrawal receipt fit at minimum size", async t => {
  const {view,draw,ui} = await setup(t,36,11);
  const id = "x".repeat(24);
  view.accept(request(id));
  view.accept(request("next","one\ntwo\nthree\nfour\nfive"));
  view.accept({type:"withdraw",id});
  const rows = draw().split("\n");
  assert.match(rows[7],/four/);
  assert.ok(rows[8].includes("Withdrawn "+id));
  assert.match(rows[9],/read to end/);
  key(view,"a");
  assert.doesNotMatch(draw(),/Enter allow/);
  key(view,"down");
  assert.match(draw(),/five/);
  for (let h=12;h<=16;h++) {
    ui.resize(36,h);
    assert.match(draw(),/five/);
  }
});

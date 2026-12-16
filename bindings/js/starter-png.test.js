import test from "node:test";
import assert from "node:assert/strict";
import { appendFile, mkdtemp, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { ImageDeck } from "tidal-kit/attachments";
import { TestScreen } from "tidal-kit/testing";
import { start as review } from "./agent-starter.js";
import { start as session } from "./session-starter.js";

const row = image => JSON.stringify({agent:"Camera", image, text:"Frame " + image}) + "\n";

// Drive the real file readers, log poller and view. Hold each decoder submission
// until explicitly released or cancelled, independent of the machine's speed.
async function fixture(t) {
  const dir = await mkdtemp(join(tmpdir(), "tidal-load-"));
  t.after(() => rm(dir, {recursive:true, force:true}));
  const paths = [1,2,3,4].map(i => join(dir, i + ".png"));
  for (const [i,path] of paths.entries()) await writeFile(path, Buffer.alloc(24, i+1));
  const log = join(dir, "events.jsonl");
  const calls = [], waiting = [];
  t.mock.method(ImageDeck.prototype, "loadPNG", function (id, data, {signal, transfer}) {
    return new Promise((resolve, reject) => {
      const call = {id, slot:data[0], deck:this, signal, transfer, finish:() => resolve(false),
        ready:() => { this.putRGB(id, 1, 1, Uint8Array.of(201, 34, 5)); resolve(true); },
        fail:() => reject(new Error("Invalid PNG"))};
      signal?.addEventListener("abort", call.finish, {once:true});
      if (waiting.length) waiting.shift()(call);
      else calls.push(call);
    });
  });
  async function next(slot) {
    const call = calls.shift() ?? await new Promise(resolve => waiting.push(resolve));
    assert.equal(call.slot, slot);
    assert.equal(call.transfer, true);
    return call;
  }
  return {paths, log, next};
}

async function drive(app, fn) {
  const screen = await TestScreen.create({...app, width:140, height:36});
  try {
    await screen.render();
    await fn(screen);
    screen.press("q");
    assert.ok(screen.stopped);
  } finally { await screen.close(); }
}

test("review and session share PNG budgets, including the generated review sample", async () => {
  for (const start of [review, session]) {
    await assert.rejects(start(["--max-fps", "241"]), /--max-fps N/);
    await assert.rejects(start(["--preview-max", "480x0"]), /--preview-max WIDTHxHEIGHT/);
    await assert.rejects(start(["--preview-max"]), /--preview-max WIDTHxHEIGHT/);
    await start(["--cells", "--max-fps", "17", "--preview-max", "160x90"], app => {
      assert.equal(app.maxRedrawFps, 17);
      if (start === review)
        assert.deepEqual(app.overlay.info("0"), {width: 150, height: 90, bytes: 40500});
    });
  }
});

test("review follows a new frame during decode and preempts for the selected comparison", {timeout:5000}, async t => {
  const {paths, log, next} = await fixture(t);
  await writeFile(log, "");
  let last;
  await review(["--cells", "--events", log, "--compare", ...paths], app => drive(app, async screen => {
    const first = await next(1);
    await appendFile(log, row(4));
    const fourth = await next(4);
    assert.ok(first.signal.aborted);
    assert.match((await screen.render()).text, /Frame 4/);
    fourth.finish();
    const other = await next(3);
    screen.press("left");
    screen.press("left");
    await screen.render();
    last = await next(2);
    assert.ok(other.signal.aborted);
  }));
  assert.ok(last.signal.aborted);
});

test("live session prioritizes the recent slot and requeues interrupted work on navigation", {timeout:5000}, async t => {
  const {paths, log, next} = await fixture(t);
  await writeFile(log, row(1)+row(2)+row(3)+row(4));
  let last;
  await session(["--cells", "--events", log, "--live-images", ...paths], app => drive(app, async screen => {
    const fourth = await next(4);
    screen.press("up");
    await screen.render();
    const third = await next(3);
    assert.ok(fourth.signal.aborted);
    screen.press("end");
    await screen.render();
    last = await next(4);
    assert.ok(third.signal.aborted);
  }));
  assert.ok(last.signal.aborted);
});

test("a live refresh keeps its placement, elides identical uploads and removes failures", {timeout:5000}, async t => {
  const {paths, log, next} = await fixture(t);
  await writeFile(log, row(1));
  await session(["--kitty", "--events", log, "--live-images", ...paths], app => drive(app, async screen => {
    const first = await next(1);
    const {deck} = first;
    assert.match((await screen.render()).text, /Live PNG pending/);
    first.ready();
    await new Promise(resolve => setImmediate(resolve));
    assert.match((await screen.render()).text, /Live 1\.png/);
    const sent = deck.stats.sent;
    assert.ok(sent > 0);
    await appendFile(log, row(1));
    const identical = await next(1);
    const pending = await screen.render();
    assert.match(pending.text, /Updating 1\.png/);
    assert.doesNotMatch(pending.text, /Live PNG pending/);
    identical.ready();
    await new Promise(resolve => setImmediate(resolve));
    assert.match((await screen.render()).text, /Live 1\.png/);
    assert.equal(deck.stats.sent, sent);
    await appendFile(log, row(1));
    (await next(1)).fail();
    await new Promise(resolve => setImmediate(resolve));
    assert.match((await screen.render()).text, /Invalid PNG/);
    assert.equal(deck.info("1"), undefined);
  }));
});

test("session finishes observed capture bytes, then loads the selected capture ahead of older jobs", {timeout:5000}, async t => {
  const {paths, log, next} = await fixture(t);
  await writeFile(log, row(1)+row(2)+row(3)+row(4));
  await session(["--cells", "--events", log, ...paths], app => drive(app, async screen => {
    const fourth = await next(4);
    assert.equal(fourth.signal, undefined);
    screen.press("up");
    await screen.render();
    fourth.finish();
    const third = await next(3);
    assert.notEqual(third.id, fourth.id);
    third.finish();
    (await next(1)).finish();
    (await next(2)).finish();
  }));
});

test("a session log restart drops interrupted reads and queued previews from the old run", {timeout:5000}, async t => {
  const {paths, log, next} = await fixture(t);
  await writeFile(log, row(1)+row(4));
  await session(["--cells", "--events", log, "--live-images", ...paths], app => drive(app, async screen => {
    const fourth = await next(4);
    await writeFile(log, row(2)+row(3));
    const latest = await next(3);
    assert.ok(fourth.signal.aborted);
    const {text} = await screen.render();
    assert.match(text, /Frame 3/);
    assert.doesNotMatch(text, /Frame [14]/);
    latest.finish();
    await next(2);
  }));
});

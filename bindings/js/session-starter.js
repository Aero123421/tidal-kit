import { sampleEntries } from "./session-sample.js";
// Offline example. Only the caller supplies paths. A log may select a numbered slot.
import { basename } from "node:path";
import { Tidal, runApp } from "tidal-kit";
import { SessionView, Transcript } from "tidal-kit/session";
import { osc52 } from "tidal-kit/line-editor";
import { readPNG, follow, sixelCells } from "./sources.js";
import { isMain, previewArgs } from "./starter-preview.js";

export async function start(args = process.argv.slice(2)) {
  const { args: argv, preview, width, height } = previewArgs(args, 140, 36, { files: true });
  const paths = [];
  let previewWidth = 1280, previewHeight = 960, maxRedrawFps = 30;
  let events, cell, liveImages = false, snapshot = preview, mode = "auto", clipboard = false, theme = "light";
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--") {
      paths.push(...argv.slice(i + 1));
      break;
    }
    if (arg === "--events") {
      events = argv[++i];
      if (!events || events.startsWith("-")) throw new Error("Provide a JSONL file after --events");
    } else if (arg === "--max-fps") {
      const value = argv[++i];
      if (!/^[1-9]\d{0,2}$/.test(value) || Number(value) > 240)
        throw new Error("Use --max-fps N with an integer from 1 to 240");
      maxRedrawFps = Number(value);
    } else if (arg === "--preview-max") {
      const size = /^([1-9]\d{0,3})x([1-9]\d{0,3})$/i.exec(argv[++i]);
      if (!size || +size[1] > 1280 || +size[2] > 960)
        throw new Error("Use --preview-max WIDTHxHEIGHT in pixels, up to 1280x960");
      previewWidth = +size[1];
      previewHeight = +size[2];
    } else if (arg === "--snapshot") snapshot = true;
    else if (arg === "--dark" || arg === "--light") theme = arg.slice(2);
    else if (arg === "--cells") mode = process.env.NO_COLOR ? "mono" : "cells";
    else if (arg === "--sixel") { mode = "sixel"; cell = sixelCells(argv[++i]); }
    else if (arg === "--kitty") mode = "kitty";
    else if (arg === "--live-images") liveImages = true;
    else if (arg === "--clipboard") clipboard = true;
    else if (arg.startsWith("-")) throw new Error("Unknown session option");
    else paths.push(arg);
  }
  if (paths.length > 12) throw new Error("Provide up to 12 PNG paths");
  const deck = paths.length ? await (await import("tidal-kit/attachments")).ImageDeck.create({
    ...cell, allowTall: true, mode: snapshot ? "cells" : mode, maxEntries: 12, maxVisible: 1, maxBytes: 16*1024*1024,
    maxWidth: paths.length <= 4 ? previewWidth : Math.min(previewWidth, 800),
    maxHeight: paths.length <= 4 ? previewHeight : Math.min(previewHeight, 540),
    background: theme === "light" ? 0xf8f7f2 : 0x161917,
  }) : undefined;
  const captures = deck && events && !liveImages
    ? new (await import("tidal-kit/captures")).CaptureStore(deck) : undefined;
  const log = new Transcript(), jobs = new Map(), live = new Map();
  const names = paths.map(p => basename(p).slice(0, 128));
  let latest, wake = () => {}, copy, timer, polling, loading, reading, ended = false;
  let scanning = false, imageVersion = 0;
  let waiting = false, invalid = 0, badImages = 0, backlog = false, delay = 16;
  const view = new SessionView(log, {
    title: "Tidal   /   Session", theme, deck,
    imageLabel(slot, key) {
      const recent = view.selected?.image ? "" : "Recent ";
      const hash = key && captures.info(key)?.sha256;
      return recent + (key ? (hash ? "#" + hash.slice(0,8) + " " : "") : "Live ") + names[slot-1];
    },
    imageStatus(slot, key) {
      if (key) return reading?.key === key || jobs.get(slot)?.key === key
        ? "Capture pending" : captures.status(key);
      return live.get(slot)?.status;
    },
    onCopy: clipboard && !snapshot ? text => { copy = osc52(text); } : undefined,
    onSubmit(text) { log.push({agent:"You", kind:"note", title:"Local note", text}); },
  });

  // A mutable path cannot reconstruct unobserved intermediate events. Keep
  // at most one queued read per slot, plus the current read/decode.
  function enqueue(slot, key, through) {
    imageVersion++;
    const old = jobs.get(slot);
    if (old?.key) captures.expire(old.key);
    if (key && reading?.slot === slot && reading.through !== undefined)
      captures.expire(reading.key);
    const job = {slot, key, through};
    jobs.set(slot, job);
    if (!key) {
      job.status = "Live PNG pending";
      live.set(slot, job);
    }
  }

  function accept(record, modified) {
    // Never grant a log access to the host's deck namespace or filesystem.
    delete record.imageKey;
    const slot = record.image;
    let ref;
    if (slot != null) {
      try {
        if (!Number.isInteger(slot) || slot < 1 || slot > paths.length) throw new RangeError("Image slot");
        ref = captures?.reserve(slot, {sha256:record.imageSHA256});
        if (ref) record.imageKey = ref.imageKey;
      } catch {
        // Keep terminal tool states even if the attachment is malformed.
        record.image = null;
        badImages++;
      }
    }
    try {
      const prior = log.get(record.id);
      const entry = log.push(record);
      if (prior?.imageKey && prior.imageKey !== entry.imageKey) captures.remove(prior.imageKey);
      if (record.image) {
        latest = entry;
        enqueue(slot, ref?.imageKey, ref && !record.imageSHA256 ? modified : undefined);
      } else if (record.image === null && (slot != null || latest?.seq === entry.seq)) latest = undefined;
    } catch {
      if (ref) captures.remove(ref.imageKey);
      invalid++;
    }
  }

  const read = events && follow(events, accept, {
    maxLine: 131072, tailBytes: 4 * 1024 * 1024,
    reset() {
      log.clear(); view.follow(); view.setImage(undefined); latest = undefined;
      for (const slot of live.keys()) deck.remove(String(slot));
      live.clear(); jobs.clear(); captures?.clear();
      invalid = badImages = 0;
    },
    invalid() { invalid++; },
  });

  // A running decode may finish while follow() is closing the log handle.
  // Wait for its backlog decision before starting the next mutable read.
  function canLoad() { return jobs.size && !scanning && !ended && !backlog && !waiting; }
  async function drain() {
    while (canLoad()) {
      const job = jobs.values().next().value;
      const {slot, key, through} = job;
      jobs.delete(slot);
      const current = () => !ended && (key ? !!captures.info(key) : live.get(slot) === job);
      if (!current()) continue;
      try {
        reading = job;
        const data = await readPNG(paths[slot-1], {through});
        reading = undefined;
        if (!current()) continue;
        if (key) await captures.loadPNG(key, data);
        else job.status = await deck.loadPNG(String(slot), data) ? undefined : "PNG unavailable";
      } catch (error) {
        reading = undefined;
        if (!current()) continue;
        // Keep OS errors (which include local paths) out of the UI.
        const reason = error.code ? "PNG unavailable" : error.message;
        if (key) {
          if (captures.info(key).state !== "unavailable") captures.expire(key, reason);
        } else {
          deck.remove(String(slot));
          job.status = reason;
        }
      }
      if (current()) wake();
    }
  }
  function load() {
    if (!loading && canLoad())
      loading = drain().finally(() => { loading = undefined; });
  }
  function state() { return [log.version, imageVersion, invalid, badImages, waiting, backlog].join("/"); }
  async function tick() {
    const old = state();
    scanning = true;
    try { backlog = await read(); waiting = false; }
    catch { waiting = true; backlog = false; }
    scanning = false;
    const changed = old !== state();
    delay = backlog ? 1 : changed ? 16 : Math.min(150, Math.max(16, delay * 1.5));
    if (changed && !ended) wake();
  }
  function schedule(ms) {
    if (!read || ended) return;
    timer = setTimeout(() => {
      polling = tick().then(() => { load(); schedule(delay); });
    }, ms);
  }
  function draw(ui, frame) {
    wake = frame.redraw;
    const recent = view.following && latest && log.indexOf(latest.seq) >= 0 ? latest : undefined;
    view.setImage(recent?.image, recent?.imageKey);
    const status = [events ? (waiting ? "Waiting for log" : backlog ? "Reading log" : "JSONL") : "Sample replay"];
    if (invalid) status.push(invalid + " skipped");
    if (badImages) status.push(badImages + (badImages === 1 ? " bad image" : " bad images"));
    const liveStatus = live.get(view.image)?.status;
    const failure = view.imageKey ? captures.info(view.imageKey)?.state === "unavailable"
      : liveStatus && liveStatus !== "Live PNG pending";
    if (failure) status.push("PNG unavailable");
    view.draw(ui, {subtitle: status.join("   ·   ")});
  }
  try {
    if (!events) for (const entry of sampleEntries(paths.length)) accept(entry);
    if (snapshot) {
      // At most 64 chunks from a moving log, even if the producer never stops.
      if (read) for (let i=0; i<64; i++) { await tick(); if (!backlog) break; }
      if (backlog) {
        // Remaining records could refer to newer versions of every path.
        for (const job of jobs.values()) if (job.key) captures.expire(job.key);
      } else await drain();
      if (waiting) throw new Error("Cannot read session log");
      const ui = await Tidal.create(width, height);
      try { deck?.begin(); draw(ui, {redraw(){}}); process.stdout.write(preview ? ui.snapshot() : ui.render()); }
      finally { ui.destroy(); }
      return;
    }
    schedule(0); load();
    await runApp({ draw, interruptPaste:true, mouse:true, focusedInput:true, maxRedrawFps,
      overlay: {
        begin() { deck?.begin(); },
        prepare(ui) { deck?.prepare(ui); },
        invalidate() { deck?.invalidate(); },
        async present(write) {
          if (deck) await deck.present(write);
          if (copy) { const bytes=copy; copy=undefined; await write(bytes); }
        },
        async close(write) { await deck?.close(write); },
      },
      onEvent(e, {stop}) {
        if (view.handle(e) || e.type !== "key") return;
        const key = e.code === "char" ? e.text.toLowerCase() : e.code;
        if (key === "q" || key === "escape") stop();
        if (key === "r" && view.image != null) {
          const id = view.imageKey, item = id && captures.info(id);
          if (!view.imageCurrent) view.notify("Image changed · redraw");
          else if (jobs.has(view.image) || reading?.slot === view.image || item?.state === "pending") view.notify("PNG pending");
          else if (item?.state === "ready") view.notify("Capture fixed");
          else if (id && !item?.sha256) view.notify("Capture expired");
          else { enqueue(view.image, id); load(); }
        }
      },
    });
  } finally {
    ended = true;
    clearTimeout(timer);
    await polling;
    await deck?.destroy();
    await loading;
  }
}

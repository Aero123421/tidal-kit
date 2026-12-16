// Run 'tidal review [--events run.jsonl] first.png second.png'.
// The log can select a numbered file, never supply a new file path.
import { readPNG, follow, sixelCells, redrawLimit, previewSize, previewBounds } from "./sources.js";
import { basename } from "node:path";
import { Tidal, runApp } from "tidal-kit";
import { ImageDeck } from "tidal-kit/attachments";
import { PixelSurface } from "tidal-kit/pixels";
import { isMain, previewArgs } from "./starter-preview.js";

// A clipped measurement can turn 390 × 790 into a misleading 390 × 7.
// Keep the image number when the filename won't fit, including wide names.
export function pairCaption(ui, cols, active, number, name, measure) {
  const prefix = (active ? "▸ " : "  ") + number;
  const full = prefix + "  " + name + "   " + measure;
  if (ui.measure(full) <= cols) return full;
  const compact = measure.replace(" × ", "×");
  const short = prefix + " " + name + " " + compact;
  if (ui.measure(short) <= cols) return short;
  const stem = prefix + " " + name.replace(/\.png$/i, "") + " " + compact;
  return ui.measure(stem) <= cols ? stem : prefix + " " + compact;
}

// The sample has no files to switch or reload. Keep the remaining keys whole.
export function reviewHints(ui, { files, pair, zoom, sidebar, follow, history }) {
  const hints = ["Q quit"];
  if (files > 1) {
    hints.push("← → image");
    if (ui.width >= 72) hints.push(pair ? "C single" : "C compare");
  }
  if (zoom || pair || sidebar) hints.push(zoom ? "Z restore" : "Z zoom");
  if (follow != null) hints.push(follow ? "F pin" : "F follow");
  if (files) hints.push("R reload");
  if (history) hints.push("↑ ↓ history");
  while (hints.length && ui.measure(hints.join("   ")) > ui.width - 2) hints.pop();
  return hints.join("   ");
}

export function resizePrompt(ui) {
  for (const text of ["Resize to 38×12   Q quit", "38×12  Q quit", "38×12 Q"]) {
    if (ui.measure(text) <= ui.width) return [text];
  }
  const quit = ui.width >= 6 ? "Q quit" : "Q";
  return ui.height > 1 && ui.width >= 5 ? ["38×12", quit] : [quit];
}

export async function start(args = process.argv.slice(2), run = runApp) {
  const { args: argv, preview, width, height } = previewArgs(args, 110, 32, { files: true });
  const paths = [];
  let previewMax, maxRedrawFps = 120;
  let events, html, cell, snapshot = preview, compare = false, mode = "auto";
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--") {
      paths.push(...argv.slice(i + 1));
      break;
    }
    if (argv[i] === "--events") {
      events = argv[++i];
      if (!events || events.startsWith("-")) throw new Error("Provide a JSONL log after --events");
    } else if (argv[i] === "--max-fps") {
      maxRedrawFps = redrawLimit(argv[++i]);
    } else if (argv[i] === "--preview-max") {
      previewMax = previewSize(argv[++i]);
    } else if (argv[i] === "--html") {
      html = argv[++i];
      if (!html || !/\.html?$/i.test(html)) throw new Error("Use --html OUTPUT.html");
    } else if (argv[i] === "--compare") compare = true;
    else if (argv[i] === "--snapshot") snapshot = true;
    else if (argv[i] === "--cells") mode = process.env.NO_COLOR ? "mono" : "cells";
    else if (argv[i] === "--sixel") { mode = "sixel"; cell = sixelCells(argv[++i]); }
    else if (argv[i] === "--kitty") mode = "kitty";
    else if (argv[i].startsWith("-")) throw new Error("Unknown review option");
    else paths.push(argv[i]);
  }
  if (paths.length > 12) throw new Error("Provide up to 12 PNG paths");
  if (html) {
    if (snapshot || !paths.length) throw new Error("HTML export needs PNG paths and cannot use --snapshot");
    const { exportReview } = await import("./review-view.js");
    await exportReview(html, paths, readPNG);
    console.log("Created offline PNG comparison. Open the .html file in a browser.");
    return;
  }
  // Match runApp's monochrome fallback before building the pane captions.
  if (mode === "kitty" && (process.env.NO_COLOR || /^dumb$/i.test(process.env.TERM ?? ""))) mode = "mono";
  const deck = await ImageDeck.create({ ...cell, allowTall: true, mode: snapshot ? "cells" : mode, maxBytes: 16 * 1024 * 1024,
    ...previewBounds(paths.length, previewMax), background: 0xf9f8f3 });
  const names = paths.length ? paths.map(path => basename(path).slice(0, 128)) : ["Sample sheet"];
  const lines = [];
  let selected = 0, latest = 0, followLatest = true, zoom = false, wake = () => {}, offset = 0;
  const refresh = new Set(), failed = new Map();
  const originals = new Map();
  let loading, controller, draining, wide = false;
  let timer, reading, ended = false, logError = false, initialPoll = !!events;
  function note(who, what) {
    lines.push([String(who).slice(0, 48), String(what).slice(0, 512)]);
    if (lines.length > 120) lines.shift();
    if (offset) offset = Math.min(offset + 1, lines.length - 1);
    wake();
  }
  function receive(entry) {
    if (ended || typeof entry.agent !== "string") return;
    if (typeof entry.text === "string") note(entry.agent, entry.text);
    const n = entry.image;
    if (!Number.isInteger(n) || n < 1 || n > paths.length) return;
    refresh.add(n - 1);
    latest = n - 1;
    if (followLatest) selected = latest;
    wake();
  }
  const poll = events && follow(events, receive);
  async function tick() {
    if (poll) {
      try { await poll(); logError = false; }
      catch {
        if (!logError) note("Log", "Waiting for the selected JSONL file");
        logError = true;
      }
    }
  }
  function visiblePending() {
    if (refresh.has(selected)) return selected;
    if (wide && compare && !zoom) {
      const other = selected === names.length - 1 ? selected - 1 : selected + 1;
      if (refresh.has(other)) return other;
    }
  }
  // A single read/decode owns the input buffer. Interrupted paths go back
  // into the set once, coalescing any refreshes received in the meantime.
  function load() {
    if (ended || initialPoll || !refresh.size) return;
    const next = visiblePending();
    if (controller && next !== undefined && next !== loading && loading !== selected) controller.abort();
    if (!draining) draining = drain().finally(() => { draining = undefined; load(); });
  }
  async function drain() {
    while (refresh.size && !ended) {
      const i = (!snapshot ? visiblePending() : undefined) ?? refresh.values().next().value;
      controller = new AbortController();
      const {signal} = controller;
      refresh.delete(i);
      loading = i;
      wake();
      try {
        const bytes = await readPNG(paths[i]);
        if (signal.aborted) continue;
        const header = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
        // Save the original dimensions before transferring ownership to the worker.
        const size = bytes.length >= 24 ? [header.getUint32(16), header.getUint32(20)] : undefined;
        if (!await deck.loadPNG(String(i), bytes, {signal, transfer:true}) || signal.aborted) continue;
        originals.set(i, size);
        if (failed.delete(i)) note("Preview restored", names[i]);
        else wake();
      } catch (error) {
        if (signal.aborted) continue;
        // Only display bounded decoder or source diagnostics, never a path
        // from an OS error. Do not show the last image as this failed capture.
        const reason = /^(?:PNG |Invalid PNG|Expected a regular PNG|File changed while reading)/.test(error.message)
          ? error.message : "Cannot read PNG";
        if (failed.get(i) !== reason) note(names[i], reason);
        failed.set(i, reason);
        deck.remove(String(i));
        originals.delete(i);
        wake();
      } finally {
        if (signal.aborted && !ended) refresh.add(i);
        loading = controller = undefined;
      }
    }
  }
  function schedule(ms) {
    if (ended || !events) return;
    timer = setTimeout(() => {
      timer = undefined;
      reading = tick().then(() => {
        initialPoll = false;
        load();
        schedule(150);
      });
    }, ms);
  }
  function draw(ui, frame) {
    wake = frame.redraw;
    const w = ui.width, h = ui.height;
    const paper = 0xf9f8f3, ink = 0x202728, muted = 0x626863, accent = 0xa73314;
    const label = (x, y, str, maxWidth, fg = ink, bg = paper, attrs = 0) => {
      if (x < w && y < h && maxWidth > 0) ui.text(x, y, str, { maxWidth, fg, bg, attrs });
    };
    wide = w >= 72 && h >= 12;
    if (!snapshot) load();
    ui.clear(paper);
    if (w < 38 || h < 12) {
      resizePrompt(ui).forEach((text, y) => label(0, y, text, w));
      return;
    }
    const pair = compare && !zoom && names.length >= 2 && w >= 72;
    const sidebar = w >= (pair ? 128 : 76) && !zoom ? Math.min(38, Math.floor(w / 3)) : 0;
    const nameX = w < 52 ? 10 : 23;
    label(2, 1, w < 52 ? "Review" : "Tidal   /   Review", nameX - 2, ink, paper, 1);
    const follow = events && paths.length > 1 ? followLatest : undefined;
    label(nameX, 1, names[selected], w - nameX - (follow != null ? 15 : 2), accent, paper, 1);
    if (follow != null) label(w - 12, 1, follow ? "Following" : "Pinned", 10, muted);
    const refreshing = i => loading === i || refresh.has(i);
    const pending = i => refreshing(i) && !deck.info(String(i));
    const hasPng = !refreshing(selected) && originals.get(selected);
    const src = hasPng ? "   /   PNG " + hasPng.join(" × ") : "";
    const modeLabel = deck.mode === "kitty" ? "Kitty graphics" : deck.mode === "sixel" ? "SIXEL" :
      (deck.mode === "mono" ? "Mono preview" : "Cell preview");
    const hintMode = ["cells", "mono"].includes(deck.mode) && paths.length && w >= 80 ? "   /   Original PNG via --html review.html" : "";
    const reloading = refreshing(selected) && !pending(selected);
    const details = modeLabel + src;
    const summary = details.length + hintMode.length <= w - 4 ? details + hintMode
      : details.length <= w - 4 ? details : deck.mode + src;
    label(2, 2, reloading ? "Reloading · Previous preview" : summary, w - 4, reloading ? accent : muted);
    ui.fill(0, 3, w, 1, "─", { fg: 0xb8bab6, bg: paper });
    let history = false;
    if (sidebar) {
      const n = Math.min(names.length, Math.max(2, Math.floor((h - 10) * 0.45)));
      const start = Math.min(Math.max(selected - n + 1, 0), names.length - n);
      for (let i = 0; i < n; i++) {
        const idx = i + start, active = idx === selected;
        label(2, 5 + i, (active ? "▸ " : "  ") + (idx + 1) + "  " + names[idx],
          sidebar - 3, active ? accent : ink, paper, active ? 1 : 0);
      }
      const top = 6 + n;
      label(2, top, events ? "Activity" : "Images", sidebar - 3, ink, paper, 1);
      const count = Math.max(0, Math.floor((h - top - 4) / 2));
      history = count > 0 && lines.length > count;
      const end = Math.max(count, lines.length - offset);
      lines.slice(end - count, end).forEach(([who, what], j) => {
        label(2, top + j * 2 + 2, who, sidebar - 3, muted);
        label(2, top + j * 2 + 3, what, sidebar - 3);
      });
    }
    const x = sidebar + 1, width = w - sidebar - 2;
    function pane(i, left, cols) {
      const rect = { x: left, y: 5, cols, rows: h - 9 };
      if (pending(i)) label(left + 1, 6, "Loading…", cols - 2);
      else if (!deck.draw(ui, String(i), rect)) {
        const reason = failed.get(i) ?? "No preview";
        label(left + 1, 5, reason, cols - 2, accent);
        if (reason.length > cols - 2) label(left + 1, 6, reason.slice(cols - 2), cols - 2, accent);
        label(left + 1, 7, "R to retry", cols - 2);
      }
      const size = !pending(i) && deck.info(String(i));
      const dims = size ? size.width + " × " + size.height : "—";
      const measure = size && deck.mode !== "kitty"
        ? cols + " × " + rect.rows + " cells" : dims;
      const single = measure + "   /   " + deck.mode + "   /   " + (i + 1) + " of " + names.length;
      const text = size && refreshing(i) ? (cols < 28 ? "Reloading…" : "Reloading · Previous preview")
        : pair ? pairCaption(ui, cols, i === selected, i + 1, names[i], measure)
        : single.length <= cols ? single : measure + " / " + deck.mode + " / " + (i + 1) + "/" + names.length;
      label(left, h - 3, text, cols, pair && selected === i ? accent : muted);
    }
    if (pair) {
      // Keep pane order stable when focus moves between the two images.
      const a = Math.min(selected, names.length - 2), b = a + 1;
      const ratio = i => {
        const size = deck.info(String(i));
        return size ? size.width / size.height : 1;
      };
      const split = Math.max(20, Math.min(width - 22,
        Math.round((width - 2) * ratio(a) / (ratio(a) + ratio(b)))));
      // Avoid uploading a full first image against a temporary split.
      if (pending(a) || pending(b)) label(x + 1, 6, "Loading…", width - 2);
      else {
        pane(a, x, split);
        pane(b, x + split + 2, width - split - 2);
      }
    } else pane(selected, x, width);
    ui.fill(0, h - 1, w, 1, " ", { bg: ink });
    const hint = reviewHints(ui, { files: paths.length, pair, zoom, sidebar, follow, history });
    label(1, h - 1, hint, w - 2, paper, ink);
  }

  try {
    if (!paths.length) {
      const s = await PixelSurface.create(800, 480);
      try {
        s.clear(0xf1eee4).circle(573, 142, 90, {color: 0xc64725});
        for (let j = 0; j < 9; j++) {
          let old = 0;
          for (let x = 0; x < 804; x += 4) {
            const y = 356 + j * 13 - 110 * Math.sin(x / 206 + j * 0.06) - 30 * Math.sin(x / 59);
            if (x) s.line(x - 4, old, x, y, { thickness: 5, color: 0x173954 });
            old = y;
          }
        }
        s.text(46, 44, "Sample", { size: 35, bold: true, color: 0x173954 });
        if (previewMax && (previewMax[0] < s.width || previewMax[1] < s.height))
          await deck.loadPNG("0", s.encodePNG(), {transfer: true});
        else deck.putRGB("0", s.width, s.height, s.rgb());
        note("Sample", "Pass PNG paths to review");
      } finally { s.destroy(); }
    }
    paths.forEach((_, i) => refresh.add(i));
    if (snapshot) {
      await tick();
      await drain();
      if (failed.size) throw new Error([...failed].map(([i, reason]) => `Image ${i + 1} · ${reason}`).join("\n"));
      const ui = await Tidal.create(width, height);
      try { draw(ui, { redraw() {} }); process.stdout.write(preview ? ui.snapshot() : ui.render()); }
      finally { ui.destroy(); }
      return;
    }
    schedule(0);
    await run({ draw, interruptPaste: true, focusedInput: true, maxRedrawFps, overlay: deck, focus: true,
      onEvent(event, { stop }) {
        if (event.type !== "key") return;
        const k = event.code === "char" ? event.text.toLowerCase() : event.code;
        if (k === "q" || k === "escape") stop();
        if (k === "z") zoom = !zoom;
        if (k === "c" && names.length > 1) { compare = zoom || !compare; zoom = false; }
        if (k === "f") {
          followLatest = !followLatest;
          if (followLatest) { selected = latest; offset = 0; }
        }
        if (k === "r" && paths.length) { refresh.add(selected); wake(); }
        if (k === "up") offset = Math.min(offset + 1, Math.max(0, lines.length - 1));
        if (k === "down") offset = Math.max(offset - 1, 0);
        if (k === "left" || k === "right") {
          selected = (selected + (k === "left" ? -1 : 1) + names.length) % names.length;
          followLatest = false;
        }
      }
    });
  } finally {
    ended = true;
    clearTimeout(timer);
    controller?.abort();
    await deck.destroy();
    await Promise.all([reading, draining]);
  }
}

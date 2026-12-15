// Browse the declarations shipped in this checkout. The index has no generated files.
import { readFileSync, realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { Attr, Tidal, Viewport, runApp } from "../bindings/js/index.js";

const paper = 0x11161c, rail = 0x192129, focus = 0x293845;
const ink = 0xe2e8ef, muted = 0xa4b5c4, gold = 0xffc375, type = 0x80d3c8;

// These two headers keep prototypes at column zero. Collapse continuation
// lines, keep each explanatory paragraph and give each function a stable tag.
export function catalog() {
  const entries = [], spans = [];
  let text = "", bytes = 0;
  function append(value, style) {
    const start = bytes;
    bytes += Buffer.byteLength(value);
    if (style && bytes > start) spans.push({ start, end: bytes, bg: paper, ...style });
    text += value;
  }
  for (const name of ["tidal.h", "tidal_pixels.h"]) {
    const source = readFileSync(new URL("../include/" + name, import.meta.url), "utf8").replaceAll("\r\n", "\n");
    let lead = bytes, offset = 0;
    for (const chunk of source.split(/(\/\*[\s\S]*?\*\/)/)) {
      if (chunk.startsWith("/*")) {
        lead = bytes;
        const note = chunk.slice(2, -2).replace(/\n\s*\* ?/g, "\n").trim();
        for (const paragraph of note.split(/\n{2,}/))
          append(paragraph.replaceAll("\n", " ") + "\n\n", { fg: ink });
      } else {
        // An inline helper may start with a return expression ending in
        // ");". Never cross into its body when scanning a declaration.
        const prototype = /^(?:[a-z0-9_]+[ \t*]+)+(tidal_\w+)\s*\(([^;{}]*)\);/gm;
        for (const m of chunk.matchAll(prototype)) {
          const line = source.slice(0, offset + m.index).split("\n").length;
          const args = m[2].split(",").map(arg => arg.trim());
          const prefix = m[0].slice(0, m[0].indexOf(m[1]));
          const signature = prefix + m[1] + "(" + args.join(", ") + ");";
          const start = bytes + Buffer.byteLength(prefix);
          const finish = bytes + Buffer.byteLength(signature);
          entries.push({ name: m[1], file: name, line, lead, signature, start, end: start + m[1].length, finish });
          append(prefix, { fg: type });
          append(m[1], { fg: gold, tag: entries.length, attrs: Attr.underline });
          append("(" + args.join(", ") + ");\n\n", { fg: muted });
        }
      }
      offset += chunk.length;
    }
  }
  return { entries, spans, text };
}

export function reference(book, initial = "tidal_document_find") {
  const list = new Viewport();
  const { entries } = book;
  let doc, names, query, selected, body, first = 0, editing = false, matches = entries;
  let anchor, filter = "", rejected = false, accepted;
  let hitsCurrent = false, preferredRow;
  function choose(entry) {
    const index = matches.indexOf(entry);
    if (index < 0) return;
    list.select(index);
    preferredRow = list.selected - list.first;
    selected = entry;
    anchor = undefined;
    hitsCurrent = false;
  }
  function updateFilter() {
    const next = query.value;
    if (next === filter) return;
    hitsCurrent = false;
    filter = next;
    // One name per row. Deduplicate several hits within the same name.
    matches = entries;
    if (filter) {
      matches = [];
      let start = 0;
      for (;;) {
        const hits = names.find(filter, { start });
        for (const hit of hits) {
          const entry = entries[names.locate(hit.start).row];
          if (matches.at(-1) !== entry) matches.push(entry);
        }
        if (hits.length < 4096) break;
        start = hits.at(-1).end;
      }
    }
    list.fit(matches.length, list.rows);
    const current = matches.includes(selected) ? selected : matches[0];
    if (current) choose(current);
    else selected = undefined;
  }
  function reveal() {
    // A manual scroll pins a source byte across successive resizes.
    // A new selection follows the declaration and as much prose as fits.
    if (anchor !== undefined) first = doc.locate(anchor).row;
    else {
      const top = doc.locate(selected.lead).row;
      const row = doc.locate(selected.start).row;
      const last = doc.locate(selected.finish - 1).row;
      first = Math.min(row, Math.max(top, last + 1 - body.height));
      if (first > top && row - first < 3) first = row;
    }
    first = Math.min(first, Math.max(0, doc.rows - body.height));
  }
  function scroll(delta) {
    if (!selected) return;
    first = Math.min(Math.max(0, doc.rows - body.height), Math.max(0, first + delta));
    anchor = doc.row(first).start;
    hitsCurrent = false;
  }
  function draw(ui) {
    if (!doc) {
      doc = ui.document(book.text, 0);
      doc.setSpans(book.spans);
      names = ui.document(entries.map(e => e.name).join("\n"), 256);
      query = ui.textArea({ maxBytes: 128 });
      list.fit(entries.length, Math.max(1, ui.height - 4));
      choose(entries.find(e => e.name === initial) ?? entries[0]);
      preferredRow = Math.floor(list.rows / 2);
    }
    const w = ui.width, h = ui.height;
    ui.clear(paper);
    if (w < 28 || h < 6) {
      body = undefined;
      ui.text(0, 0, "28 x 6   Esc to quit", { bg: paper, fg: ink });
      return;
    }

    const side = w >= 76 ? Math.min(34, Math.floor(w / 3)) : 0;
    const left = side + (side ? 3 : 1);
    const width = Math.min(88, w - left - 1);
    body = { x: left, y: 3, width, height: h - 4 };
    list.fit(matches.length, body.height);
    list.place(list.selected, preferredRow);
    if (doc.width !== width) doc.reflow(width);
    if (selected) reveal();

    ui.fill(0, 0, w, 1, " ", { bg: rail });
    const counter = `${matches.length ? list.selected + 1 : 0} / ${matches.length}`;
    const title = !side && selected ? selected.name : "C reference";
    ui.text(1, 0, abbreviate(title, w - counter.length - 3), { fg: ink, bg: rail, attrs: Attr.bold });
    ui.text(w - counter.length - 1, 0, counter, { fg: muted, bg: rail });
    if (side && selected)
      ui.text(left, 0, `include/${selected.file}:${selected.line}`, { fg: type, bg: rail });
    ui.text(1, 1, "/", { fg: gold, bg: paper, attrs: Attr.bold });
    if (editing) {
      query.draw(ui, { x: 3, y: 1, width: w - 4, height: 1, theme: { bg: paper, fg: ink } });
    } else {
      ui.text(3, 1, filter || "Filter functions", { fg: filter ? ink : muted, bg: paper, maxWidth: (side || w) - 4 });
      if (side && selected) ui.text(left, 1, selected.name, { fg: gold, bg: paper, attrs: Attr.bold });
    }
    ui.fill(0, 2, w, 1, "─", { fg: 0x51606a, bg: paper });
    if (side) {
      ui.fill(side, 3, 1, body.height, "│", { fg: 0x51606a, bg: paper });
      for (let i = list.first; i < Math.min(list.first + list.rows, matches.length); i++) {
        const row = body.y + i - list.first;
        const active = i === list.selected;
        const bg = active ? focus : paper;
        ui.fill(0, row, side, 1, " ", { bg });
        if (active) ui.text(0, row, "›", { fg: gold, bg, attrs: Attr.bold });
        ui.text(2, row, abbreviate(matches[i].name.slice(6), side - 3), {
          fg: active ? ink : muted, bg, attrs: active ? Attr.bold : 0 });
      }
    }
    if (!selected) ui.text(left, body.y, "No match. Esc clears.", { fg: ink, bg: paper });
    else doc.draw(ui, { ...body, first, bg: paper, fg: ink, highlight: {
      start: selected.start, end: selected.end, fg: gold, bg: paper, attrs: Attr.bold | Attr.reverse,
    } });
    const keys = rejected ? ["Input rejected", "Esc clear", "Use at most 128 UTF-8 bytes"] :
      editing ? ["Enter done", "Esc clear", "↑↓ select"] :
      w < 42 ? ["↑↓", "/", "Enter print", "q"] :
      ["↑↓ select", "q quit", "/ filter", "Enter print", "PgUp/PgDn scroll", "Click a function"];
    const footer = keys.reduce((s, key) => s.length + key.length + 3 <= w ? s + (s ? "  " : "") + key : s, "");
    ui.fill(0, h - 1, w, 1, " ", { bg: rail });
    ui.text(1, h - 1, footer, { fg: rejected ? gold : ink, bg: rail });
    hitsCurrent = true;
  }

  function onEvent(e, { stop }) {
    if (!body) {
      if (e.type === "key" && (e.code === "escape" || e.text === "q")) stop();
      return;
    }
    if (e.type === "mouse") {
      if (e.cancelled || e.kind !== "press") return;
      // In a single read, a click can follow keys that changed the rows.
      if (e.button === "left" && !hitsCurrent) return;
      if (e.y === 1 && e.button === "left") {
        if (editing) {
          query.handle(e);
          query.cancelPointer();
        }
        editing = true;
        return;
      }
      if (e.y < body.y || e.y >= body.y + body.height) return;
      const row = e.y - body.y;
      if (e.x < body.x - 1) {
        if (e.button === "left") choose(matches[list.first + row]);
        else if (list.handle(e)) choose(matches[list.selected]);
      } else if (e.button === "left" && e.x >= body.x && e.x < body.x + body.width) {
        const tag = selected && doc.hit(e.x - body.x, first + row)?.tag;
        if (tag) {
          editing = rejected = false;
          query.value = "";
          updateFilter();
          choose(entries[tag - 1]);
        }
      } else if (e.button === "wheel_up" || e.button === "wheel_down") {
        scroll(e.button === "wheel_up" ? -3 : 3);
      }
      return;
    }
    if (e.type === "key") {
      if (e.code === "escape") {
        if (!editing && !filter) return stop();
        editing = rejected = false;
        query.value = "";
        return updateFilter();
      }
      if (e.code === "enter") {
        if (rejected) return;
        if (editing) editing = false;
        else if (selected) {
          accepted = selected.signature;
          stop();
        }
        return;
      }
      if (e.code === "page_up" || e.code === "page_down") {
        return scroll(Math.max(1, body.height - 1) * (e.code === "page_up" ? -1 : 1));
      }
      if (e.code === "tab") return;
      if ((!editing || e.code === "up" || e.code === "down") && list.handle(e)) {
        return choose(matches[list.selected]);
      }
      if (!editing) {
        if (e.text === "/") editing = true;
        if (e.text === "q") stop();
        return;
      }
    }
    if (e.type === "paste") {
      editing = true;
      e = { ...e, text: e.text.replace(/\s+/g, " ").trim() };
    }
    if (editing) {
      const effect = query.handle(e);
      if (effect === "rejected" || effect === "edited") rejected = effect === "rejected";
      updateFilter();
    }
  }
  return { draw, onEvent, mouse: true, focusedInput: true, interruptPaste: true, get accepted() { return accepted; } };
}

// C identifiers are ASCII. Preserve the suffix that distinguishes related APIs.
function abbreviate(name, width) {
  if (name.length <= width) return name;
  return name.slice(0, width - 9) + "…" + name.slice(-8);
}

async function main(args) {
  const usage = "node examples/reference.mjs [--snapshot COLS ROWS | --print] [tidal_function]";
  if (args[0] === "--help") return console.log(usage);
  const snapshot = args[0] === "--snapshot", print = args[0] === "--print";
  const [width, height] = snapshot ? args.slice(1, 3).map(Number) : [];
  args = args.slice(snapshot ? 3 : print ? 1 : 0);
  if (args.length > 1 || (snapshot && ![width, height].every(n => Number.isInteger(n) && n > 0))) throw Error(usage);
  const book = catalog();
  const name = args[0] || "tidal_document_find";
  const fn = book.entries.find(e => e.name === name);
  if (!fn) throw Error("Unknown function. Try tidal_document_find.");
  if (print) return console.log(fn.signature);
  const app = reference(book, name);
  if (snapshot) {
    const ui = await Tidal.create(width, height);
    try {
      app.draw(ui);
      console.log(ui.snapshot());
    } finally {
      ui.destroy();
    }
    return;
  }
  await runApp({ ...app, terminal: process.stdout.isTTY ? "stdio" : "stderr" });
  if (app.accepted) console.log(app.accepted);
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).catch(error => {
    console.error("reference: " + error.message);
    process.exitCode = 1;
  });
}

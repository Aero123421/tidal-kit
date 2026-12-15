// A read-only file viewer. The virtual list reads only the rows on screen.
import { closeSync, constants, fstatSync, openSync, readSync } from "node:fs";
import { basename } from "node:path";
import { fileURLToPath } from "node:url";
import { runApp, Tidal, Attr, Focus, Viewport, button, column, defaultTheme, modal,
  row, stack, text, view, virtualList } from "tidal-kit";
import { isMain, previewArgs } from "./starter-preview.js";

const hex = (n, digits) => n.toString(16).padStart(digits, "0");
const groups = bytes => Array.from(bytes, (b, i) => (i === 8 ? " " : "") + hex(b, 2)).join(" ");

// Keep the file extension and never cut through an emoji or combining mark.
function fileTitle(ui, name, width) {
  if (!ui || ui.measure(name) <= width) return name;
  const parts = ui.graphemes(name);
  let first = parts.length, room = width - 1;
  while (first && (room -= ui.measure(parts[first - 1])) >= 0) first--;
  return "…" + parts.slice(first).join("");
}

export function createViewer(size, read, { name = "Bytes", preset = "harbor" } = {}) {
  if (!Number.isSafeInteger(size) || size < 0 || size > 2 ** 32)
    throw Error("Choose a regular file of at most 4 GiB.");
  const focus = new Focus(), list = new Viewport();
  const title = name.replace(/[\p{Cc}\p{Bidi_Control}\u2028\u2029]/gu, "�") || "Bytes";
  const total = size + " B";
  let help = false, visible = false, stride = 0, offset = 0, preferredRow = 0;
  const close = () => { help = false; };

  function tree(width, height, ui) {
    visible = width >= 24 && height >= 6;
    if (!visible) return text("q Quit  24 × 6 minimum");
    const theme = ui?.themePreset(preset) ?? defaultTheme;
    const step = stride = width >= 78 ? 16 : width >= 45 ? 8 : 4;
    const ascii = width >= 29;
    const labels = groups(Array.from({ length: step }, (_, i) => i));
    const used = 12 + labels.length + (ascii ? 2 + step : 0);
    const paddingX = width - used >= 2 ? 1 : 0;
    const headings = size > 0 && height >= 10;
    list.fit(Math.ceil(size / step), height - (headings ? 3 : 2));
    list.place(Math.floor(offset / step), preferredRow);
    const lines = virtualList({ id: "bytes", pointer: true, count: list.count, viewport: list }, (i, active) => {
      const start = i * step;
      const bytes = read(start, Math.min(step, size - start));
      const plain = Array.from(bytes, b => b >= 32 && b < 127 ? String.fromCharCode(b) : "·").join("");
      return row({ bg: active ? theme.surface : theme.bg },
        text((active ? "› " : "  ") + hex(start, 8) + "  ", {
          fg: active ? theme.accent : theme.muted, attrs: active ? Attr.bold : 0,
        }),
        text(groups(bytes), { width: labels.length }),
        ...(ascii ? [text("  " + plain, { fg: theme.muted })] : []));
    });
    const hints = size ? [
      { key: "↑↓", label: "Move", priority: 2 },
      { key: "PgUp/PgDn", label: "Page" },
      { key: "Home/End", label: "Jump" },
      { key: "?", label: "Help", priority: 1 },
      { key: "q", label: "Quit", priority: 3 },
    ] : [{ key: "q", label: "Quit" }];
    const caption = !ascii ? "" : step === 4 ? "  Text" : "  ASCII";
    const page = column({ paddingX },
      row({ height: 1 },
        text(fileTitle(ui, title, width - 2 * paddingX - total.length - 1), { flex: 1, attrs: Attr.bold }),
        text(total, { fg: theme.muted })),
      ...(headings ? [text("  Offset    " + labels + caption, { fg: theme.muted })] : []),
      size ? lines : text("Empty file", { flex: 1 }),
      view((screen, bounds) => screen.region(bounds).hintBar(hints, {
        theme, keepGap: true, trailing: size ? 3 : 0,
      }), { height: 1 }));
    return stack({ theme }, page, ...(help ? [
      modal({ id: "help", width: 42, height: Math.min(height, 7), paddingX: 1, onDismiss: close },
        text("File navigation", { fg: theme.accent, attrs: Attr.bold }),
        text("↑↓ or wheel   Move"),
        ...(height < 7 ? [text("PgUp/PgDn   Home/End")] :
          [text("PgUp/PgDn     Page"), text("Home/End      Jump")]),
        button("Close  ↵", { id: "close", onActivate: close })),
    ] : []));
  }

  return {
    tree, list, mouse: true, interruptPaste: true, focusedInput: true,
    draw(ui) { ui.draw(tree(ui.width, ui.height, ui), { focus }); },
    onEvent(event, { stop }) {
      const before = list.selected;
      if (!focus.dispatch(event) && event.type === "key" && !event.ctrl && !event.alt) {
        if (event.text === "q") stop();
        else if (help && event.code === "escape") close();
        else if (!visible || !size || help) return;
        else if (event.text === "?") { help = true; focus.invalidate(); }
        else list.handle(event);
      }
      if (list.selected !== before) {
        offset = list.selected * stride;
        preferredRow = list.selected - list.first;
      }
    },
  };
}

export async function start(args = process.argv.slice(2)) {
  if (args.length === 1 && args[0] === "--check") return checkViewer();
  const { preview, width, height, args: rest } = previewArgs(args, 80, 24, { files: true });
  const snapshot = rest[0] === "--snapshot";
  args = snapshot ? rest.slice(1) : rest;
  if (args.length > 1 || args[0]?.startsWith("--"))
    throw Error("Usage: node main.js [--snapshot|--preview [WIDTH HEIGHT]] [FILE]");
  const path = args[0] ?? fileURLToPath(import.meta.url);
  const fd = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK);
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile()) throw Error("Expected a regular file.");
    const app = createViewer(stat.size, (at, length) => {
      const buf = Buffer.alloc(length);
      let used = 0;
      while (used < length) {
        const n = readSync(fd, buf, used, length - used, at + used);
        if (!n) throw Error("File changed while reading. Reopen the file.");
        used += n;
      }
      return buf;
    }, { name: basename(path) });
    if (!preview && !snapshot) return await runApp(app);
    const ui = await Tidal.create(width, height);
    try {
      app.draw(ui);
      if (preview) return process.stdout.write(ui.snapshot());
      console.log(JSON.stringify({ bytes: ui.render().length, visible: app.list.rows }));
    } finally { ui.destroy(); }
  } finally { closeSync(fd); }
}

async function checkViewer() {
  const { default: assert } = await import("node:assert/strict");
  const { TestScreen } = await import("tidal-kit/testing");
  let reads = 0;
  const app = createViewer(16_000_000, (at, n) => {
    reads++;
    return Buffer.from("Tidal\u001b".padEnd(16).slice(0, n));
  });
  const screen = await TestScreen.create({ ...app, width: 80, height: 24, mode: "mono" });
  try {
    const page = await screen.render();
    assert.equal(reads, 21);
    assert.match(page.rows[0], /Bytes.*16000000 B/);
    assert.match(page.rows[2], /› 00000000  54 69 64 61 6c 1b.*Tidal·/);
    screen.dispatch({ type: "mouse", kind: "press", button: "left", x: 27, y: 4 });
    assert.match((await screen.render()).rows[4], /› 00000020/);
    screen.press("?");
    assert.match((await screen.render()).text, /File navigation/);
    screen.press("down");
    screen.press("escape");
    assert.match((await screen.render()).rows[4], /› 00000020/);

    screen.resize(24, 6);
    const compact = await screen.render();
    assert.match(compact.text, /› 00000020/);
    assert.match(compact.rows[5], /q Quit/);
    screen.press("end");
    assert.match((await screen.render()).rows[4], /› 00f423fc/);
    screen.press("home");
    screen.press("down");
    assert.match((await screen.render()).rows[2], /› 00000004/);
    screen.resize(80, 24);
    await screen.render();
    screen.resize(24, 6);
    assert.match((await screen.render()).rows[2], /› 00000004/);
    screen.press("q");
    assert.ok(screen.stopped);
  } finally { await screen.close(); }
}

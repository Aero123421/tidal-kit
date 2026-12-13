// A read-only file viewer. The virtual list reads only the rows on screen.
import { closeSync, constants, fstatSync, openSync, readSync } from "node:fs";
import { runApp, Tidal, Attr, Focus, Viewport, button, column, modal,
  row, spacer, stack, text, virtualList } from "tidal-kit";

const theme = { accent: 0xffc375, muted: 0xa2b4c6, bg: 0x11161c, surface: 0x293845 };
const hex = (n, digits) => n.toString(16).padStart(digits, "0");
const groups = bytes => Array.from(bytes, (b, i) => (i === 8 ? " " : "") + hex(b, 2)).join(" ");

export function createViewer(size, read) {
  if (!Number.isSafeInteger(size) || size < 0 || size > 2 ** 32)
    throw Error("Choose a regular file of at most 4 GiB.");
  const focus = new Focus(), list = new Viewport();
  let help = false, visible = false, stride = 0, offset = 0, preferredRow = 0;
  const close = () => { help = false; };

  function tree(width, height) {
    visible = width >= 24 && height >= 6;
    if (!visible) return text("24 × 6 minimum  q quit");
    const compact = width < 48 || height < 14;
    const columns = width - (compact ? 0 : 2);
    const step = stride = columns >= 78 ? 16 : columns >= 45 ? 8 : 4;
    list.fit(Math.ceil(size / step), height - (compact ? 2 : 9));
    list.place(Math.floor(offset / step), preferredRow);
    const ascii = columns >= 29;
    const labels = groups(Array.from({ length: step }, (_, i) => i));
    const lines = virtualList({ id: "bytes", pointer: true, count: list.count, viewport: list }, (i, active) => {
      const start = i * step;
      const bytes = read(start, Math.min(step, size - start));
      const plain = Array.from(bytes, b => b >= 32 && b < 127 ? String.fromCharCode(b) : "·").join("");
      return row({ bg: active ? theme.surface : theme.bg },
        text((active ? "› " : "  ") + hex(start, 8) + "  ", {
          fg: active ? theme.accent : theme.muted, attrs: active ? Attr.bold : 0,
        }),
        text(groups(bytes), { width: labels.length }),
        ...(ascii ? [text("  " + plain, { fg: 0x8adbc6 })] : []));
    });
    const page = column({ gap: compact ? 0 : 1 },
      row({ height: 1 },
        text("Bytes", { fg: theme.accent, attrs: Attr.bold }),
        spacer(), text(size + " B", { fg: theme.muted })),
      ...(compact ? [] : [column({ height: 2 },
        text("  Offset    " + labels + "  ASCII", { fg: theme.muted }),
        text("─".repeat(columns), { fg: 0x425265 }))]),
      size ? lines : text("Empty file", { flex: 1 }),
      text(compact ? "↑↓  ? help  q quit" : "↑↓ move   Home/End   ? help   q quit", { fg: theme.muted }));
    return stack({ theme, padding: compact ? 0 : 1 }, page, ...(help ? [
      modal({ id: "help", width: 42, height: 6, paddingX: 1, onDismiss: close },
        text("File navigation", { fg: theme.accent, attrs: Attr.bold }),
        text("↑↓ or wheel   Move"),
        text("PgUp / PgDn   Page"),
        button("Close  ↵", { id: "close", onActivate: close })),
    ] : []));
  }

  return {
    tree, list, mouse: true, interruptPaste: true,
    draw(ui) { ui.draw(tree(ui.width, ui.height), { focus }); },
    onEvent(event, { stop }) {
      const before = list.selected;
      if (!focus.dispatch(event) && event.type === "key") {
        if (event.text === "q") stop();
        else if (!visible) close();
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
  const snapshot = args[0] === "--snapshot";
  if (snapshot) args = args.slice(1);
  if (args.length > 1 || args[0]?.startsWith("--"))
    throw Error("Usage: node main.js [--snapshot] [FILE]");
  const fd = openSync(args[0] ?? new URL(import.meta.url), constants.O_RDONLY | constants.O_NONBLOCK);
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
    });
    if (!snapshot) return await runApp(app);
    const ui = await Tidal.create(80, 24);
    try {
      app.draw(ui);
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
    assert.equal(reads, 15);
    assert.match(page.rows[1], /Bytes.*16000000 B/);
    assert.match(page.rows[6], /› 00000000  54 69 64 61 6c 1b.*Tidal·/);
    screen.dispatch({ type: "mouse", kind: "press", button: "left", x: 27, y: 8 });
    assert.match((await screen.render()).rows[8], /› 00000020/);
    screen.press("?");
    assert.match((await screen.render()).text, /File navigation/);
    screen.press("down");
    screen.press("escape");
    assert.match((await screen.render()).rows[8], /› 00000020/);

    screen.resize(24, 6);
    const compact = await screen.render();
    assert.match(compact.text, /› 00000020/);
    assert.match(compact.rows[5], /q quit/);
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

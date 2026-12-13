// Public starter. No dependencies beyond tidal-kit and Node.js 20+.
import { runApp, Tidal, Attr, Focus, Viewport, button, column, grid, modal,
  progress, row, spacer, stack, text, virtualList } from "tidal-kit";

const focus = new Focus();
const view = new Viewport();
let help = false;
const close = () => { help = false; };
const theme = { accent: 0x6aefe1, muted: 0x91a1bf, bg: 0x0c1120, surface: 0x222e44 };
const count = 1_000_000;
const samples = ["Horizon", "Orbit", "Studio", "Playground"];

export function dashboard(width, height) {
  const compact = width < 54 || height < 14;
  if (width < 24 || height < 6) return text("24 × 6 minimum  q quit");
  const page = column({ gap: compact ? 0 : 1 },
    row({ height: 1 },
      text("/// TIDAL", { fg: theme.accent, attrs: Attr.bold }),
      spacer(), text(width < 28 ? "1M rows" : "LOCAL  /  1M rows", { fg: theme.muted })),
    ...(compact ? [] : [
      grid({ columns: 2, gap: 2, height: 2 },
        column({}, text("Position"), progress((view.selected + 1) / count, { fg: theme.accent, bg: theme.surface })),
        column({}, text("Phase"), progress((view.selected % 100) / 99, { fg: 0xb495fa, bg: theme.surface }))),
    ]),
    virtualList({ count, viewport: view }, (i, active) =>
      row({ bg: active ? theme.surface : theme.bg, fg: active ? theme.accent : theme.muted },
        text(String(i + 1).padStart(8) + "   "),
        text(samples[i % samples.length], { flex: 1 }),
        ...(compact ? [] : [text(active ? "selected  " : "          ")]))),
    row({ height: 1 },
      text(compact ? "↑↓  ? help  q quit" : "↑↓ move    home/end    ? help    q quit", { fg: theme.muted })));
  return stack({ theme, padding: compact ? 0 : 1 }, page, ...(help ? [
    modal({ id: "help", width: 44, height: 7, paddingX: 1, onDismiss: close },
      text("Shortcuts", { fg: theme.accent, attrs: Attr.bold }),
      text("↑↓ / wheel     Move"),
      text("PgUp / PgDn    Jump one page"),
      spacer(),
      button("Close  ↵", { id: "close", onActivate: close })),
  ] : []));
}

// Use the same rendering and event handlers in the terminal and in tests.
const app = {
  interruptPaste: true,
  mouse: true,
  draw(ui) { ui.draw(dashboard(ui.width, ui.height), { focus }); },
  onEvent(event, { stop }) {
    if (focus.dispatch(event)) return;
    if (event.type === "key" && event.text === "?") help = true;
    else if (event.type === "key" && event.text === "q") stop();
    else view.handle(event);
  },
};

export async function start() {
  if (process.argv.includes("--snapshot")) {
    const ui = await Tidal.create(80, 24);
    try {
      app.draw(ui);
      console.log(JSON.stringify({ bytes: ui.render().length, visible: view.rows }));
    } finally { ui.destroy(); }
    return;
  }
  if (process.argv.includes("--check")) return checkDashboard();
  await runApp(app);
}

async function checkDashboard() {
  const { default: assert } = await import("node:assert/strict");
  const { TestScreen } = await import("tidal-kit/testing");
  const screen = await TestScreen.create({ ...app, width: 80, height: 24 });
  try {
    const page = await screen.render();
    assert.match(page.rows[1], /TIDAL.*1M rows/);
    assert.match(page.rows[3], /Position.*Phase/);
    assert.match(page.rows[6], /1 +Horizon +selected/);
    assert.match(page.rows[20], /15 +Studio/);
    screen.press("down");
    assert.match((await screen.render()).rows[7], /2 +Orbit +selected/);

    screen.press("?");
    assert.match((await screen.render()).text, /Shortcuts/);
    screen.press("down"); // Help owns the keyboard while open.
    screen.press("escape");
    const restored = await screen.render();
    assert.doesNotMatch(restored.text, /Shortcuts/);
    assert.match(restored.rows[7], /2 +Orbit +selected/);

    screen.resize(24, 6);
    const compact = await screen.render();
    assert.match(compact.rows[0], /TIDAL +1M rows/);
    assert.match(compact.rows[5], /q quit/);
    screen.press("end");
    assert.match((await screen.render()).rows[4], /1000000 +Playground/);
    screen.press("home");
    assert.match((await screen.render()).rows[1], /1 +Horizon/);
    screen.press("q");
    assert.ok(screen.stopped);
  } finally { await screen.close(); }
}

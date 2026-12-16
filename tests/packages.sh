#!/bin/sh
# Use npm_config_offline=true if the peers exist in npm's local cache.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
case "${1:-}" in
  --archives)
    # Exercise the exact packages in the extracted distribution.
    version=$(node -p 'require("./bindings/js/package.json").version')
    for package in tidal-kit tidal-kit-react tidal-kit-solid; do
      cp "dist/npm/$package-$version.tgz" "$tmp/"
    done
    ;;
  "")
    for name in js react solid; do
      (cd "bindings/$name" && npm pack --ignore-scripts --silent --pack-destination "$tmp")
    done
    ;;
  *) echo 'usage: sh tests/packages.sh [--archives]' >&2; exit 2 ;;
esac
cd "$tmp"
printf '%s\n' '{"private":true,"type":"module"}' > package.json
npm install --no-audit --no-fund --ignore-scripts ./*.tgz react@19.2.3 solid-js@1.9.20 @types/react@19.2.8 typescript@5.9.3 @types/node@22.20.8
# Bundlers can resolve both binary assets via package exports. Pass the
# resulting bytes explicitly, independent of the default relative URLs.
node --input-type=module <<'JS'
import { readFile } from "node:fs/promises";
import { Tidal } from "tidal-kit";
import { PixelSurface } from "tidal-kit/pixels";
import { bindTextInput } from "tidal-kit/browser-input";
if (typeof bindTextInput !== "function") throw Error("Missing browser input bridge");
const asset = name => readFile(new URL(import.meta.resolve(name)));
const ui = await Tidal.create(4, 2, await asset("tidal-kit/tidal.wasm"));
const pixels = await PixelSurface.create(2, 2, await asset("tidal-kit/pixel.wasm"));
pixels.clear(0x5588aa);
pixels.drawTo(ui);
if (!ui.render().length) throw Error("Empty asset-backed frame");
pixels.destroy();
ui.destroy();
JS
# Load just the documented static browser files, without process or network access.
mkdir browser
files='index.js abi.js input.js batch.js data-grid.js diff-view.js text-area.js picker.js tidal.wasm canvas.js pixels.js pixel.wasm'
for guide in README.md README.ja.md; do
  grep -Fxq "$files" "node_modules/tidal-kit/$guide"
done
for file in $files; do cp "node_modules/tidal-kit/$file" browser/; done
node --input-type=module <<'JS'
import assert from "node:assert/strict";
import { readFile, readdir } from "node:fs/promises";
import ts from "typescript";
// Browser bundlers resolve literal dynamic imports even inside Node-only
// branches. Any import outside the static browser set must be excluded.
const { browser } = JSON.parse(await readFile("node_modules/tidal-kit/package.json", "utf8"));
const files = new Set((await readdir("browser")).map(name => "./" + name));
for (const file of files) {
  if (!file.endsWith(".js")) continue;
  const source = await readFile("browser/" + file, "utf8");
  for (const { fileName } of ts.preProcessFile(source, true, true).importedFiles) {
    if (files.has(fileName)) assert.notEqual(browser[fileName], false, fileName);
    else assert.equal(browser[fileName], false, file + " brings " + fileName + " into a browser bundle");
  }
}
globalThis.process = undefined;
globalThis.fetch = url => ({ ok: true, arrayBuffer: () => readFile(url) });
const { Tidal, runApp } = await import("./browser/index.js");
await assert.rejects(runApp({ draw: assert.fail }), /requires a Node.js terminal/);
const { CanvasRenderer } = await import("./browser/canvas.js");
if (typeof CanvasRenderer.prototype.present !== "function") throw Error("Missing browser presenter");
const { PixelSurface, KittyPresenter } = await import("./browser/pixels.js");
assert.throws(() => new KittyPresenter({ compression: true }), /requires node:zlib/);
const screen = await Tidal.create(4, 2);
const note = screen.textArea({ value: "海" });
if (note.handle({ type: "paste", text: "\r次", truncated: false }) !== "edited")
  throw Error("Browser editor paste failed");
note.draw(screen);
if (note.value !== "海\n次" || !screen.snapshot().includes("次")) throw Error("Browser editor lost text");
note.destroy();
const choices = screen.picker(["sea", "海"], { multiple: true });
choices.handle({ type: "paste", text: "海", truncated: false });
const selected = choices.handle({ type: "key", code: "enter" });
if (selected.type !== "confirmed" || selected.indices[0] !== 1) throw Error("Browser picker failed");
choices.destroy();
const surface = await PixelSurface.create(2, 2);
surface.clear(0x55aaff);
surface.drawTo(screen);
if (!screen.render().length) throw Error("Empty browser frame");
surface.destroy();
screen.destroy();
JS
# A worker has no document, and a browser project need not have Node types.
cat > browser.mts <<'TS'
import { type Tidal, type MouseEvent } from "tidal-kit";
import { CanvasRenderer, type CanvasPoint } from "tidal-kit/canvas";
declare const ui: Tidal;
const ctx = new OffscreenCanvas(320, 160).getContext("2d")!;
const screen = new CanvasRenderer(ctx, { fontFamily: "monospace", fontScale: .7 });
const bytes: number = screen.present(ui);
const cell: CanvasPoint | null = screen.point(0, 0);
if (cell) {
    const event: MouseEvent = { ...cell, type: "mouse", kind: "press", button: "left",
      alt: false, ctrl: false, shift: false };
}
screen.invalidate();
TS
cat > input.mts <<'TS'
import { Focus } from "tidal-kit";
import { bindTextInput } from "tidal-kit/browser-input";
const detach = bindTextInput(document.createElement("textarea"), new Focus(), () => {});
detach();
TS
node_modules/.bin/tsc input.mts --strict --noEmit --exactOptionalPropertyTypes \
  --module NodeNext --target ES2022 --lib ES2022,DOM --typeRoots ./empty-types
for platform in DOM WebWorker; do
  node_modules/.bin/tsc browser.mts --strict --noEmit --exactOptionalPropertyTypes \
    --module NodeNext --target ES2022 --lib ES2022,$platform --typeRoots ./empty-types
done
# Build the bilingual browser examples and run their actual bindings after packing.
for adapter in react solid; do
  for guide in README.md README.ja.md; do
    awk '/^import [{] bindCanvasPointer, bindTextInput / { draft=1 }
      draft && /^```$/ { exit } draft' "node_modules/tidal-kit-$adapter/$guide" > "$adapter-$guide.tsx"
    test -s "$adapter-$guide.tsx"
  done
  cmp "$adapter-README.md.tsx" "$adapter-README.ja.md.tsx"
  mv "$adapter-README.md.tsx" "$adapter-draft.tsx"
done
cp "$root/tests/adapter-forms.tsx" "$root/tests/adapter-hosts.mjs" .
node_modules/.bin/tsc adapter-forms.tsx react-draft.tsx solid-draft.tsx --strict --exactOptionalPropertyTypes \
  --noUncheckedIndexedAccess --module NodeNext --target ES2022 --jsx react-jsx --lib ES2022,DOM --types react
node --test adapter-hosts.mjs
# Check the same packed adapters against the first supported peer when
# history is available. Never fetch Git objects or require them in an SDK.
peer=7928495c5b28f91a6332783d4a16f5ebc4cf3c80 # v2.0.0
if [ -z "${1:-}" ] && GIT_NO_LAZY_FETCH=1 git -C "$root" cat-file -e "$peer:bindings/js" 2>/dev/null; then
  (
    mkdir -p peer/node_modules/tidal-kit
    cp -R node_modules/tidal-kit-react node_modules/tidal-kit-solid peer/node_modules/
    cp react-draft.tsx solid-draft.tsx adapter-hosts.mjs peer/
    cd peer
    GIT_NO_LAZY_FETCH=1 git -C "$root" archive "$peer:bindings/js" | tar -xf - -C node_modules/tidal-kit
    ../node_modules/.bin/tsc react-draft.tsx solid-draft.tsx --strict --exactOptionalPropertyTypes \
      --noUncheckedIndexedAccess --module NodeNext --target ES2022 --jsx react-jsx --lib ES2022,DOM --types react
    node --test adapter-hosts.mjs
  )
fi
# Compile the shipped CLI recipe without browser globals, then run it headlessly.
awk '/^```ts$/ { recipe=1; next } recipe && /^```$/ { exit } recipe' node_modules/tidal-kit/README.md > query.mts
test -s query.mts
cp "$root/tests/image_parity/path.mts" .
node_modules/.bin/tsc query.mts path.mts node_modules/tidal-kit/pixels.d.ts --strict --module NodeNext --target ES2022 --lib ES2022 --types node \
  --exactOptionalPropertyTypes --noUncheckedIndexedAccess
node query.mjs --check
node path.mjs
# The cell and pixel APIs also work in hosts with just the ES2022 library.
cat > rgb.mts <<'TS'
import { FilterIndex, Split, Tidal, type MatchRange, type ImageMetrics, type RGBPlacement, type SplitOptions } from "tidal-kit";
import type { DataGrid, DataGridEffect, DataGridFrame, DataGridState } from "tidal-kit";
import type { TextArea, TextAreaEffect, TextAreaState } from "tidal-kit";
import { view, type Picker, type PickerEffect } from "tidal-kit";
import { PixelSurface } from "tidal-kit/pixels";
const ui = await Tidal.create(1, 1);
const target: ImageMetrics | null = ui.region().measureImage();
if (target?.kind !== "cells" || target.rasterWidth !== 4 || target.rasterHeight !== 8 ||
    ui.measureImage({ width: 0 }) !== null) throw Error("Image metrics failed");
const placement: RGBPlacement = { fit: "stretch", mode: "quadrants" };
const bytes = Uint8ClampedArray.of(255,255,255, 0,0,0, 0,0,0, 255,255,255);
ui.drawRGB(2, 2, bytes, placement);
if (ui.snapshot() !== "▚") throw Error("RGB draw failed");
ui.render();
const pixels = await PixelSurface.create(2, 2);
pixels.writeRGB(bytes).drawTo(ui, placement);
const png: Uint8Array = pixels.encodePNG();
pixels.clear().loadPNGExact(png);
if (pixels.rgb().some((v, i) => v !== bytes[i])) throw Error("PNG round trip failed");
pixels.destroy();
if (ui.render().length !== 0) throw Error("Pixel and RGB draws differ");
ui.resize(41, 10);
const draft: TextArea = ui.textArea({ value: "a海", maxBytes: 256 });
const effect: TextAreaEffect = draft.handle({ type: "key", code: "left", text: "",
  shift: true, ctrl: false, alt: false });
const mark: TextAreaState = draft.state;
if (effect !== "moved" || mark.selectionStart !== 1 || mark.selectionEnd !== 4)
  throw Error("Unexpected editor selection");
draft.insert("界");
draft.draw(ui.region({ x: 2, y: 1 }));
if (draft.value !== "a界" || ui.textCursor?.x !== 5) throw Error("Unexpected editor caret");
draft.destroy();
const choices: Picker = ui.picker(["海", "空"], { multiple: true });
choices.setChecked(1);
ui.draw(view(choices, { id: "places" }));
const choice: PickerEffect = choices.handle({ type: "key", code: "enter", text: "",
  shift: false, ctrl: false, alt: false });
if (choice.type !== "confirmed" || choice.indices[0] !== 1) throw Error("Picker confirmation failed");
choices.destroy();
const split = new Split();
const pane: SplitOptions = { initialPercent: 40, minFirst: 8, minSecond: 12, narrow: "second" };
split.layout(ui, pane).divider.clear(0x51e3c2);
split.handle({ type: "key", code: "right", text: "", shift: true, ctrl: false, alt: false }, true);
if (split.layout(ui.region(), pane).first.width !== 21) throw Error("Divider did not move");
const index = await FilterIndex.create(["海Kſ", "σ"]);
const row = index.append(Uint8Array.of(75, 83));
const hits = new Uint32Array(index.length);
const range: MatchRange | null = ui.region().find("海Kſ", "ks");
if (range?.start !== 3 || index.find(0, "ks")?.end !== 8 || index.filter("ς")[0] !== 1 ||
    index.filterInto("ks", hits) !== 2 || hits[1] !== row) throw Error("Unicode search failed");
index.clear();
index.destroy();
const table: DataGrid = ui.dataGrid({ rows: 1000000, widths: [6, 9], frozen: 1 });
table.select(10, 1);
const cancelled: import("tidal-kit").MouseEvent = {
  type: "mouse", kind: "release", button: "left", cancelled: true, x: 1, y: 2,
  shift: false, ctrl: false, alt: false,
};
if (table.handle(cancelled).type !== "ignored") throw Error("Unexpected grid cancellation");
table.cancelPointer();
const state: DataGridState = table.state;
const sort: DataGridEffect = table.handle({ type: "key", code: "char", text: "s",
  shift: false, ctrl: false, alt: false });
if (sort.type !== "sort" || sort.column !== 1 || state.rowEnd !== 11) throw Error("Grid input failed");
table.setRows(state.rows);
table.setSort(sort.column, sort.order);
const frame: DataGridFrame = table.draw(ui.region({ x: 2 }), {
  headers: ["ID", "Cost"], cell: (row, column) => String(row + column), alignments: ["left", "right"],
});
if (frame.body.x !== 2 || frame.end !== 11) throw Error("Grid layout failed");
table.withLayout(ui, ({ body }) => ui.region(body).clear());
table.destroy();
ui.resize(20, 3);
const heat: Uint32Array = ui.colorScale([0x102542, 0xffc447] as const, 101);
const bg = heat[83]!, fg = ui.ink(bg);
ui.text(0, 0, "CPU 83%", { bg, fg });
const ratio: number | null = ui.contrastRatio(fg, bg);
const details = "The CPU limit was exceeded for three consecutive checks.";
const body = ui.region({ y: 1 });
const options: import("tidal-kit").WrappedTextOptions = { wrap: "word", offset: 1 };
body.clear();
if (!ratio || ratio < 7 || body.wrappedHeight(details) !== 3 ||
    body.wrappedText(details, options) !== 2 || !ui.snapshot().includes("exceeded for three"))
  throw Error("Wrapped details or palette failed");
ui.destroy();
TS
node_modules/.bin/tsc rgb.mts --strict --module NodeNext --target ES2022 --lib ES2022 --typeRoots ./empty-types \
  --exactOptionalPropertyTypes --noUncheckedIndexedAccess
node rgb.mjs
cp "$root/tests/consumer.mjs" .
node --test consumer.mjs
# Compile the generated TypeScript starter using the parent project's pinned
# compiler. On Node 20 the runner also builds before executing the test.
node_modules/.bin/tidal init palette --typescript
(cd palette && npm install --offline --ignore-scripts --no-fund --no-audit &&
  npm run typecheck && npm run build && npm test)
node_modules/.bin/tidal init bytes
(cd bytes && npm install --offline --ignore-scripts --no-fund --no-audit && npm test)
node_modules/.bin/tidal init notebook --embed
(cd notebook && npm install --offline --ignore-scripts --no-fund --no-audit && npm test)
if [ "$(uname -s)" = "Linux" ]; then
  python3 "$root/tests/node_starters.py" "$tmp"
  python3 "$root/tests/notebook.py" "$tmp/notebook"
  python3 "$root/tests/node_hover.py"
fi
node --input-type=module <<'JS'
import { Tidal } from "tidal-kit";
import { PixelSurface } from "tidal-kit/pixels";
import { Button, Column, Progress, Text, createRoot, themes } from "tidal-kit-react";
import { createElement } from "react";
import { button, column, createSignal, mount, progress, text, themes as solidThemes } from "tidal-kit-solid";
import assert from "node:assert/strict";
const pixels = await PixelSurface.create(64, 40);
pixels.clear(0x101828).mask(Uint8Array.of(255), 1, 1, 0, 0, { color: 0xffaa22 });
assert.equal(pixels.rgb()[0], 255);
pixels.destroy();
const ui = await Tidal.create(48,8);
const root = createRoot(ui);
const [label] = createSignal("三日月");
root.render(createElement(Text, {}, label()));
assert.match(new TextDecoder().decode(ui.render()), /三日月/);
assert.equal(ui.render().length, 0);
ui.setMode("indexed");
root.render(createElement(Column, { theme: themes.highContrastLight },
  createElement(Text, {}, label()), createElement(Button, { id: "ok" }, "OK"),
  createElement(Progress, { value: 0.5 })));
assert.match(new TextDecoder().decode(ui.render()), /0;1;7;38;5;17;48;5;231m +OK/);
root.unmount();
const [theme, change] = createSignal(solidThemes.highContrastLight);
const solid = mount(ui, () => () => column({ theme: theme() },
  text(label()), button("OK", { id: "ok" }), progress(0.5)));
assert.equal(ui.render().length, 0, "adapters render identical themed controls");
change(solidThemes.highContrastDark);
solid.draw();
assert.match(new TextDecoder().decode(ui.render()), /0;1;7;38;5;123;48;5;16m +OK/);
solid.dispose();
ui.destroy();
JS
cp "$root/bindings/react/counter.tsx" react-demo.tsx
cp "$root/bindings/solid/counter.ts" solid-demo.ts
sed 's#../bindings/js/index.js#tidal-kit#g' "$root/examples/counter.mts" > core-demo.mts
echo 'import { PixelSurface } from "tidal-kit/pixels"; (await PixelSurface.create(100, 50)).clear().destroy();' > pixel-demo.mts
cat >> pixel-demo.mts <<'TS'
import { ImageDeck } from "tidal-kit/attachments";
import { KittyPresenter } from "tidal-kit/pixels";
import { Tidal, type AppOptions } from "tidal-kit";
// Browser builds can still supply precompiled modules.
declare const compiled: WebAssembly.Module;
Tidal.create(8, 8, compiled);
PixelSurface.create(8, 8, compiled);
const options: AppOptions = { draw() {}, wasm: compiled, images: "auto" };
const images = await ImageDeck.create({ mode: "cells", progressive: false });
const load = (png: Uint8Array, signal: AbortSignal): Promise<boolean> =>
  images.loadPNG("A", png, { latest: true, transfer: true, signal });
images.begin({redraw() {}});
const app: AppOptions = { overlay: images, maxRedrawFps: 30, draw(grid){ images.draw(grid, "A"); } };
import { SessionView, Transcript } from "tidal-kit/session";
import { LineEditor, osc52 } from "tidal-kit/line-editor";
import { MarkdownStream, formatLine } from "tidal-kit/markdown";
// @ts-expect-error The state brand is private and has no runtime export.
import { stateBrand } from "tidal-kit/markdown";
formatLine("continued", formatLine("heading").state);
const transcript = new Transcript({maxEntries: 512});
transcript.push({id:"1", text:"日本語"});
transcript.push({id:"1", delta:"テスト"});
const view = new SessionView(transcript, {deck:images, onCopy:osc52});
const session: AppOptions = { overlay: images, mouse: true, hover: true, draw(grid){ view.draw(grid); }, onEvent(e){ view.handle(e); } };
const pointer = { mouse: true, hover: true } satisfies
  import("tidal-kit-react").RenderOptions & NonNullable<Parameters<typeof import("tidal-kit-solid").render>[1]>;
const line = new LineEditor(), stream = new MarkdownStream();
const presenter = new KittyPresenter();
await presenter.presentRGB(1, 1, Uint8Array.of(1, 2, 3), { cols: 1, rows: 1 }, () => {});
await presenter.close(() => {});
import { view as coreView } from "tidal-kit";
import { view as solidView, themes as solidThemes } from "tidal-kit-solid";
import { View, createRoot, themes as reactThemes } from "tidal-kit-react";
const image = (grid: Tidal, bounds: import("tidal-kit").ViewBounds) =>
  grid.drawRGB(1, 1, Uint8Array.of(18, 52, 86), bounds);
const ui = await Tidal.create(4, 2), root = createRoot(ui);
root.render(View({ painter: image, theme: reactThemes.dusk }), { time: 1, delta: 0 });
solidView(image, { theme: solidThemes.highContrastDark });
line.draw(ui.region(), { theme: solidThemes.highContrastLight });
const pane = ui.region();
const opts: import("tidal-kit").AnsiLineOptions = { colors: "foreground", tabStop: 8 };
pane.ansiLine(0, 0, new Uint8Array([97]), { ...opts, maxWidth: pane.ansiWidth("a", opts) });
pane.setTextCursor(0, 0);
ui.clearTextCursor();
import { TestScreen } from "tidal-kit/testing";
import { CaptureStore } from "tidal-kit/captures";
import type { ImageStats } from "tidal-kit/attachments";
const captures = new CaptureStore(images);
const record = {title:"before",...captures.reserve(1)};
transcript.push(record);
coreView(view, {id:"session"});
solidView(view, {id:"session"});
View({id:"session",painter:view});
const oldStats: ImageStats = { entries:0,cachedBytes:0,pending:0,evictions:0,superseded:0,decoded:0,sent:0,bytes:0 };
const labels: Record<import("tidal-kit/attachments").ImageMode, string> = {
  auto:"自動",cells:"文字",mono:"白黒",kitty:"Kitty",sixel:"SIXEL"
};
const reused: number = images.stats.reused;
const screen = await TestScreen.create({ ...session, width:120, height: 24 });
screen.press("enter");
(await screen.render()).rows[0].trim();
const cursor: import("tidal-kit").TextCursor | null = screen.textCursor ?? pane.textCursor;
const cell: import("tidal-kit").Cell | null = screen.cellAt(1, 1) ?? pane.cellAt(0, 0);
const span: 0 | 1 | 2 = cell?.width ?? 0;
await screen.close();
await images.destroy();
TS
node_modules/.bin/tsc pixel-demo.mts --strict --noEmit --module NodeNext --target ES2022 --jsx react-jsx --types react core-demo.mts react-demo.tsx solid-demo.ts
node_modules/.bin/tidal doctor
node_modules/.bin/tidal review --snapshot >agent.ansi
test -s agent.ansi
node_modules/.bin/tidal session --dark --snapshot >session.ansi
node_modules/.bin/tidal session --max-fps 120 --dark --snapshot >session-fast.ansi
cmp session.ansi session-fast.ansi
grep -aq 'Gallery' session.ansi
node_modules/.bin/tidal init session --session
(cd session && npm install --offline --no-audit --no-fund --ignore-scripts && npm test > ../sample.txt)
grep -aq 'Gallery' sample.txt
node_modules/.bin/tidal init agent --agent
(cd agent && npm install --offline --no-audit --no-fund --ignore-scripts && npm test > ../starter.txt)
node_modules/.bin/tidal init demo
cd demo
npm install --offline --no-audit --no-fund --ignore-scripts
npm test
cd "$tmp"
node_modules/.bin/tidal init artwork --pixels
cd artwork
npm install --offline --no-audit --no-fund --ignore-scripts
npm test
node main.js --frame > preview.ppm
test "$(wc -c < preview.ppm)" -eq 691215

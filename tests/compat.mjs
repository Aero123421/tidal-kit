// Use function objects exported directly from Wasm. A JS trampoline could
// accept any signature and mask a breaking change in one of the renderers.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import * as ui from "../bindings/js/index.js";
import { ImageDeck } from "../bindings/js/attachments.js";
import { CanvasRenderer } from "../bindings/js/canvas.js";
import { PixelSurface, KittyPresenter } from "../bindings/js/pixels.js";

import { CaptureStore } from "../bindings/js/captures.js";
import { SessionView, Transcript } from "../bindings/js/session.js";
import { TestScreen } from "../bindings/js/testing.js";

const [client, wasmDir, expected] = process.argv.slice(2);
const load = async path => new WebAssembly.Module(await readFile(path));
const clientModule = await load(client);
const text = new WebAssembly.Instance(await load(join(wasmDir, "tidal.wasm"))).exports;
const pixels = new WebAssembly.Instance(await load(join(wasmDir, "pixel.wasm"))).exports;
const env = Object.create(null);
for (const { module, name, kind } of WebAssembly.Module.imports(clientModule)) {
  assert.equal(module, "env");
  assert.equal(kind, "function");
  const target = name.startsWith("tidal_pixels_") ? pixels : text;
  assert.equal(typeof target[name], "function", name);
  env[name] = target[name];
}
assert.deepEqual(Object.keys(env).sort(), JSON.parse(expected).sort());
new WebAssembly.Instance(clientModule, { env });
assert.equal(text.tidal_version(), 1);
assert.equal(pixels.tidal_pixels_version(), 1);
console.log("PASS Wasm ABI 1 typed imports", Object.keys(env).length);

function methods(object, required) {
  for (const key of required.split(" ")) {
    assert.equal(typeof object[key], "function", key);
  }
}
methods(ui, "box button column grid modal progress row runApp spacer stack text view virtualList");
assert.ok(ui.defaultTheme);
assert.deepEqual(ui.Attr, { bold: 1, dim: 2, italic: 4, underline: 8, reverse: 16, strike: 32 });
methods(ui.Tidal, "create");
methods(CanvasRenderer.prototype, "present invalidate point");
methods(ui.Tidal.prototype, "arrange textArea dataGrid");
methods(ui.TextArea.prototype, "destroy handle insert draw cancelPointer");
methods(ui.Tidal.prototype, "destroy measure resize clear fill text panel line progress drawRGB draw inspect batch setMode invalidate render renderInline snapshot snapshotSvg");
methods(ui.Focus.prototype, "focus next dispatch invalidate");
methods(CaptureStore.prototype, "reserve info status expire loadPNG remove clear");
methods(Transcript.prototype, "at get indexOf clear push find selection");
methods(SessionView.prototype, "setImage notify select follow selection collapsed toggle find handle draw");
methods(TestScreen, "create");
methods(TestScreen.prototype, "dispatch press paste render resize close");
methods(ui.Viewport.prototype, "fit select handle");
methods(PixelSurface, "create");
methods(PixelSurface.prototype, "loadPNG loadPNGExact encodePNG copyRGB setAtlas clearAtlas metrics");
methods(KittyPresenter.prototype, "present invalidate close");
methods(ImageDeck, "create");
methods(ImageDeck.prototype, "info digest loadPNG putRGB remove draw begin invalidate present close destroy");
methods(PixelSurface.prototype, "destroy resize clear pixel rect border gradient shadow glass circle glow line clip measure text rgb writeRGB composite mask blit kitty removeKitty drawTo");
for (const [type, fields] of [
  [ImageDeck, ["mode", "ids", "stats"]],
  [ui.Tidal, ["width", "height", "sizeRevision"]],
  [PixelSurface, ["width", "height"]],
  [ui.Focus, ["id", "modalId"]],
  [ui.Viewport, ["first", "selected", "rows", "count"]],
]) {
  for (const field of fields) assert.ok(field in type.prototype, field);
}
console.log("PASS public ESM members");

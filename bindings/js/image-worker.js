import { createHash } from "node:crypto";
import { parentPort } from "node:worker_threads";
import { PixelSurface } from "./pixels.js";
const surface = await PixelSurface.create(1, 1);
// Single-flight protocol. The main thread commits the result synchronously
// before issuing the next request. Never publish the shared view to callers.
let output;
parentPort.on("message", ({ bytes, options, previous, sha256 }) => {
  try {
    // Compare the owned input, never a caller-mutable view. The parent
    // retains just one digest per decoded image, not another copy of the PNG.
    const digest = createHash("sha256").update(bytes).digest("hex");
    if (sha256 !== undefined && digest !== sha256) {
      parentPort.postMessage({error: "PNG does not match the requested capture", code: "PNG_DIGEST_MISMATCH"});
      return;
    }
    if (digest === previous) {
      parentPort.postMessage({ unchanged: true, digest });
      return;
    }
    surface.loadPNG(bytes, options);
    const size = surface.width * surface.height * 3;
    if (!output || output.byteLength < size) output = new SharedArrayBuffer(size);
    const rgb = surface.copyRGB(new Uint8Array(output, 0, size));
    parentPort.postMessage({ digest, rgb, width: surface.width, height: surface.height });
  } catch (err) {
    parentPort.postMessage({ error: String(err.message ?? err) });
  }
});

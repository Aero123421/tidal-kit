import { rasterize } from "./image-cells.js";
import { createHash } from "node:crypto";
import { parentPort } from "node:worker_threads";
import { PixelSurface } from "./pixels.js";
const surface = await PixelSurface.create(1, 1);
// Single-flight protocol. The main thread commits the result synchronously
// before issuing the next request. Never publish the shared view to callers.
let output, returned;
parentPort.on("message", ({ bytes, options, previous, sha256, stop, preview, cells, spare, layout }) => {
  try {
    // A cancelled or digest-only request can still return a Kitty buffer.
    // Allow collection during idle periods, and consume the loan only once.
    if (spare instanceof ArrayBuffer) returned = new WeakRef(spare);
    if (Atomics.load(stop, 0)) return parentPort.postMessage({cancelled: true});
    if (preview) {
      const {item, cols, rows, background} = preview;
      const data = rasterize(item, cols, rows, background, false, stop);
      parentPort.postMessage({data}, data ? [data.buffer] : []);
      return;
    }
    // Compare the owned input, never a caller-mutable view. The parent
    // retains just one digest per decoded image, not another copy of the PNG.
    const digest = createHash("sha256").update(bytes).digest("hex");
    if (sha256 !== undefined && digest !== sha256) {
      parentPort.postMessage({error: "PNG does not match the requested capture", code: "PNG_DIGEST_MISMATCH"});
      return;
    }
    if (digest === previous) {
      // A pinned candidate may have been evicted during hashing.
      const moved = bytes.buffer instanceof ArrayBuffer;
      parentPort.postMessage({ unchanged: true, digest, bytes: moved ? bytes : undefined },
        moved ? [bytes.buffer] : []);
      return;
    }
    if (Atomics.load(stop, 0)) return parentPort.postMessage({cancelled: true});
    surface._loadPNGInterruptible(bytes, options, stop);
    if (Atomics.load(stop, 0)) return parentPort.postMessage({cancelled: true});
    const size = surface.width * surface.height * 3;
    // A large result belongs to one cache entry. Hand over its storage
    // directly instead of copying the whole thumbnail on the UI thread.
    if (size >= 256 * 1024) {
      // Cell refinement can later borrow these exact, immutable pixels.
      const available = cells ? spare : returned?.deref();
      returned = undefined;
      const buffer = available?.byteLength === size ? available
        : cells ? new SharedArrayBuffer(size) : new ArrayBuffer(size);
      const rgb = surface.copyRGB(new Uint8Array(buffer));
      const item = { digest, rgb, width: surface.width, height: surface.height, owned: true };
      // Limit eager filtering to the starters' preview budget. Full-size
      // rasters still get an immediate draft and interruptible refinement.
      if (cells && layout && size <= 3 * 1280 * 960) {
        const data = rasterize(item, layout.cols, layout.rows, options.background, false, stop);
        if (!data) return parentPort.postMessage({cancelled: true});
        parentPort.postMessage({...item, ready: {...layout, data}}, [data.buffer]);
      } else parentPort.postMessage(item, cells ? [] : [buffer]);
      return;
    }
    if (!output || output.byteLength < size) output = new SharedArrayBuffer(size);
    const rgb = surface.copyRGB(new Uint8Array(output, 0, size));
    parentPort.postMessage({ digest, rgb, width: surface.width, height: surface.height });
  } catch (err) {
    parentPort.postMessage({ error: String(err.message ?? err) });
  }
});

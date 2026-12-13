// Node's opt-in bridge between the shared renderer and the Kitty transport.
// Keep slots stable when an overlapping widget demotes an earlier pane.
import { KittyPresenter } from "./pixels.js";

const start = Buffer.from("\x1b[?2026h\x1b7");
const finish = Buffer.from("\x1b8\x1b[?2026l");
const maxPanes = 8, infoSize = 6 * 4;

export function imagePanes(wasm, ctx) {
  const slots = [];
  let collecting = false, pending;

  function end() {
    if (collecting) wasm._tidal_images_end(ctx);
    collecting = false;
  }

  function begin() {
    // Node exposes rows and columns but no physical pixel dimensions.
    collecting = !!wasm._tidal_images_begin(ctx, 0, 0);
    for (const slot of slots) if (slot) slot.box = undefined;
  }

  function prepare() {
    if (!collecting) return;
    const out = wasm.tidal_alloc(infoSize) >>> 0;
    try {
      // Ending the frame without taking any panes resolves them all as cells.
      if (!out) return;
      for (let i = 0; i < maxPanes; i++) {
        const ptr = wasm._tidal_images_at(ctx, i, out) >>> 0;
        if (!ptr) continue;
        const memory = wasm.memory.buffer;
        const info = new DataView(memory, out, infoSize);
        const width = info.getUint32(16, true), height = info.getUint32(20, true);
        if (!width || !height || width > 4096 || height > 4096 || width * height > 1048576)
          throw new RangeError("Invalid Wasm image dimensions");
        const length = width * height * 3;
        const slot = slots[i] ??= {
          presenter: new KittyPresenter({ compression: true, synchronized: false }),
        };
        slot.box = {
          x: info.getUint32(0, true), y: info.getUint32(4, true),
          cols: info.getUint32(8, true), rows: info.getUint32(12, true),
        };
        slot.width = width;
        slot.height = height;
        // Wasm may grow on render, and input can run between writes. Reuse
        // owned staging buffers, never a view into the grid's linear memory.
        if (slot.bytes?.length !== length) slot.bytes = new Uint8Array(length);
        slot.bytes.set(new Uint8Array(memory, ptr, length));
      }
    } finally {
      if (out) wasm.tidal_free(out, infoSize);
      end();
    }
  }

  async function present(write) {
    let started = false;
    // Save the cursor only if a presenter actually emits data. A clean
    // frame emits neither graphics nor cursor/synchronization sequences.
    async function send(chunk) {
      if (!started) {
        await write(start);
        started = true;
      }
      return write(chunk);
    }
    try {
      for (let i = 0; i < slots.length; i++) {
        const slot = slots[i];
        if (!slot) continue;
        if (slot.box) {
          await slot.presenter.presentRGB(slot.width, slot.height, slot.bytes, slot.box, send);
        } else {
          await slot.presenter.close(send);
          slots[i] = undefined;
        }
      }
    } finally {
      if (started) await write(finish);
    }
  }

  return {
    begin, prepare,
    present(write) { return pending = present(write); },
    invalidate() {
      for (const slot of slots) slot?.presenter.invalidate();
    },
    close(write) {
      end();
      for (const slot of slots) if (slot) slot.box = undefined;
      return pending = present(write);
    },
    // A disconnected output may skip or interrupt close(). Release local
    // ID reservations when the last write settles, without touching the TTY.
    abandon() {
      if (!pending || !slots.some(Boolean)) return;
      const release = () => Promise.all(slots.map(slot => slot?.presenter.close(() => {})));
      pending.then(release, release).catch(() => {});
    },
  };
}

// Node's opt-in bridge between the shared renderer and terminal graphics.
// Keep slots stable when an overlapping widget demotes an earlier pane.
import { gridPending, kittyDecks } from "./fit-kitty.js";
import { KittyPresenter } from "./pixels.js";

const start = Buffer.from("\x1b[?2026h\x1b7");
const finish = Buffer.from("\x1b8\x1b[?2026l");
// An interrupted DCS must end before cursor restoration or a text repaint.
const cancelSixel = Buffer.from("\x18\x1b\\\x1b8\x1b[?2026l");
const maxPanes = 8, maxClips = 16;

// Save the cursor only when an image or deletion actually reaches the
// writer. Idle frames emit neither graphics nor synchronization sequences.
export { imageFrame as kittyFrame };
export async function imageFrame(write, render, protocol = "Kitty") {
  let bytes = 0, completed = false;
  async function emit(chunk) {
    if (await write(chunk) === false) throw new Error(protocol + " writer returned false: await drain before resolving");
    bytes += chunk.length;
  }
  try {
    const send = async chunk => {
      if (!bytes) await emit(start);
      await emit(chunk);
    };
    const pending = gridPending.get(write);
    if (pending && protocol === "Kitty") KittyPresenter._interruptible(send, pending);
    await render(send);
    completed = true;
  } finally {
    if (bytes) await emit(!completed && protocol === "SIXEL" ? cancelSixel : finish);
  }
  return bytes;
}

// Only a first-party Kitty deck opts in. Manual decks and custom overlays
// retain their own transports. No public callback receives Wasm or its grid.
export function deckPanes(deck, wasm, ctx, mono, live) {
  const state = kittyDecks.get(deck);
  if (!state) return;
  const panes = !mono && wasm.tidal_draw_rgb && wasm._tidal_images_begin && wasm._tidal_images_at && wasm._tidal_images_end &&
    imagePanes(wasm, ctx, { compression: state.compression, stats: state.stats, live });
  return {
    begin(width, height) {
      deck.begin();
      if (panes && state.dirty) panes.invalidate();
      state.dirty = false;
      state.remaining = state.limit;
      state.mode = mono ? "mono" : panes ? "panes" : "cells";
      if (panes) panes.begin(width, height);
    },
    prepare() {
      state.mode = undefined;
      if (panes) panes.prepare();
    },
    invalidate() { state.mode = undefined; state.dirty = true; },
    present(write) { if (panes) return panes.present(write); },
    close(write) {
      state.mode = undefined;
      if (panes) return panes.close(write);
    },
    abandon() {
      state.mode = undefined;
      if (panes) panes.abandon();
    },
  };
}

// One owner per frame. Stage synchronously before the next allocation
// or draw can invalidate borrowed RGB and visibility metadata. Older Wasm
// falls back to cells for partially covered panes.
export function paneBatch(wasm, ctx, { live, exact = false }, stage) {
  const clipped = typeof wasm._tidal_images_visible === "function";
  const start = exact ? wasm._tidal_images_begin_exact : wasm._tidal_images_begin;
  const take = clipped ? wasm._tidal_images_visible : wasm._tidal_images_at;
  const infoSize = (clipped ? 7 + 4 * maxClips : 6) * 4;
  let collecting = false;

  function end() {
    if (collecting && (!live || live())) wasm._tidal_images_end(ctx);
    collecting = false;
  }

  function begin(width = 0, height = 0) {
    if (live && !live()) throw new Error("Tidal screen is closed");
    collecting = !!start(ctx, width, height);
  }

  function prepare() {
    if (!collecting) return;
    if (live && !live()) throw new Error("Tidal screen is closed");
    const out = wasm.tidal_alloc(infoSize) >>> 0;
    try {
      // Ending the frame without taking any panes resolves them all as cells.
      if (!out) return;
      for (let i = 0; i < maxPanes; i++) {
        const ptr = take(ctx, i, out) >>> 0;
        if (!ptr) continue;
        const memory = wasm.memory.buffer;
        const info = new DataView(memory, out, infoSize);
        const width = info.getUint32(16, true), height = info.getUint32(20, true);
        if (!width || !height || width > 4096 || height > 4096 || width * height > 1048576)
          throw new RangeError("Invalid Wasm image dimensions");
        const box = {
          x: info.getUint32(0, true), y: info.getUint32(4, true),
          cols: info.getUint32(8, true), rows: info.getUint32(12, true),
        };
        const count = clipped ? info.getUint32(24, true) : 0;
        if (count > maxClips) throw new RangeError("Invalid Wasm image clip count");
        stage(i, box, width, height, new Uint8Array(memory, ptr, width * height * 3), info, count);
      }
    } finally {
      if (out) wasm.tidal_free(out, infoSize);
      end();
    }
  }

  return { begin, prepare, end };
}

export function imagePanes(wasm, ctx, { compression = true, stats, live } = {}) {
  const slots = [];
  let pending;
  const batch = paneBatch(wasm, ctx, { live }, (i, box, width, height, rgb, info, count) => {
    const slot = slots[i] ??= {
      presenter: new KittyPresenter({ compression, synchronized: false }),
    };
    slot.box = box;
    slot.width = width;
    slot.height = height;
    if (count) {
      slot.clips ??= new Uint32Array(4 * maxClips);
      for (let j = 0; j < count * 4; j++) slot.clips[j] = info.getUint32(28 + 4 * j, true);
    }
    slot.visible = count ? slot.clips.subarray(0, count * 4) : undefined;
    if (slot.bytes?.length !== rgb.length) slot.bytes = new Uint8Array(rgb.length);
    slot.bytes.set(rgb);
  });

  async function present(write) {
    let sent = 0;
    const bytes = await imageFrame(write, async send => {
      for (let i = 0; i < slots.length; i++) {
        const slot = slots[i];
        if (!slot) continue;
        if (slot.box) {
          const result = await slot.presenter._presentRGB(slot.width, slot.height, slot.bytes, slot.box, send, slot.visible);
          sent += result.sent;
        } else {
          await slot.presenter.close(send);
          slots[i] = undefined;
        }
      }
    });
    if (stats) {
      stats.sent += sent;
      stats.bytes += bytes;
    }
  }

  return {
    begin(width, height) {
      batch.begin(width, height);
      for (const slot of slots) if (slot) slot.box = undefined;
    },
    prepare: batch.prepare,
    present(write) { return pending = present(write); },
    invalidate() {
      for (const slot of slots) slot?.presenter.invalidate();
    },
    close(write) {
      batch.end();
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

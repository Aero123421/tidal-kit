import { cellDecks, gridPending, kittyDecks, localGraphics, localKitty } from "./fit-kitty.js";
import { jobTerminal, streamOutput, ttyOutput } from "./tty-output.js";
// Single-owner Node session. Keyboard, pointer and paste use Zig's streaming decoder.
import { codes, buttons, kinds, syncResult, drawFrame, rowLimit, inputSequence, inputStarts, tagInput, focusedInputGate } from "./input.js";
const mods = m => ({ ctrl: !!(m & 1), alt: !!(m & 2), shift: !!(m & 4) });

function probeMode(wasm, stdout, env, measure, mousePixels) {
  const auto = mousePixels === "auto" && stdout.fd !== 2 && stdout.isTTY && localKitty(env);
  const mode = auto || mousePixels === "zero-based" ? 1 : mousePixels === "one-based" ? 2 : 0;
  if (!mode && !measure) return;
  if (["size", "reset", "step", "resize", "poll"].every(name => typeof wasm["_tidal_host_" + name] === "function"))
    return mode;
  if (measure || !auto) throw new Error("Cell measurement and pixel mouse require a matching tidal.wasm");
}

export function decoder(wasm, emit, limit, probe, notify, waitingForLayout) {
  const active = probe !== undefined;
  const size = (active ? wasm._tidal_host_size() : wasm.tidal_parser_size()) >>> 0;
  const capacity = active ? 64 : 24;
  const len = size + capacity;
  const ptr = wasm.tidal_alloc(len) >>> 0;
  if (!ptr) throw new Error("Input allocation failed");
  if (!(active ? wasm._tidal_host_reset(ptr, probe) : wasm.tidal_parser_reset(ptr))) {
    wasm.tidal_free(ptr, len);
    throw new Error("Input initialization failed");
  }
  const out = ptr + size;
  const advance = active ? wasm._tidal_host_step : wasm.tidal_parser_step;
  let view, bytes, used, truncated, started, pasting = false;
  let touched = false, reportLayout, reportWrite, received;
  // A leading U+FEFF belongs to the pasted text.
  const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
  // Rendering in an event handler may have grown memory.
  function refresh() {
    if (!view || view.buffer !== wasm.memory.buffer)
      view = new DataView(wasm.memory.buffer, out, capacity);
  }
  function step(action) {
    if (!advance(ptr, action, out)) return false;
    refresh();
    const type = view.getUint32(0, true), cp = view.getUint32(8, true);
    if (type === 5) {
      if (used < limit) bytes[used++] = cp;
      else truncated = true;
      return true;
    }
    const code = view.getUint32(4, true), flags = view.getUint32(12, true);
    switch (type) {
      case 1:
        emit({ type: "key", code: codes[code], text: code === 0 ? String.fromCodePoint(cp) : "", ...mods(flags) });
        break;
      case 2: {
        const event = { type: "mouse", button: buttons[code], kind: kinds[cp], x: view.getUint32(16, true),
          y: view.getUint32(20, true), ...mods(flags) };
        if (active && view.getUint32(32, true)) event.pixel = {
          x: view.getUint32(24, true), y: view.getUint32(28, true),
          cellWidth: view.getUint32(32, true), cellHeight: view.getUint32(36, true),
        };
        if (started != null && event.kind === "press" && event.button === "left") tagInput(event, started, received);
        emit(event, reportLayout, reportWrite);
        break;
      }
      case 3: emit({ type: "focus", focused: !!cp }); break;
      case 4:
        pasting = true;
        bytes ??= new Uint8Array(limit);
        used = 0;
        truncated = false;
        break;
      case 6: {
        pasting = false;
        // Even when full, consume through the terminator before handling keys.
        // Malformed bytes or a limit inside a scalar must never silently
        // change the command. Reuse the incomplete-paste rejection path.
        let text = "";
        try { text = utf8.decode(bytes.subarray(0, used)); }
        catch { truncated = true; }
        const event = { type: "paste", text, truncated };
        if (started != null || received != null) tagInput(event, started ?? undefined, received);
        started = undefined;
        emit(event);
        break;
      }
      case 7: notify(); break;
      default: throw new Error("Unknown input event");
    }
    return true;
  }
  // A byte and all its recovery events are indivisible. The session may
  // yield between bytes, while standalone decoder.feed remains synchronous.
  function feedPart(chunk, offset, exhausted, source) {
    if (!(chunk instanceof Uint8Array)) throw new TypeError("Input must be a byte stream");
    while (offset < chunk.length) {
      const byte = chunk[offset++];
      // Keep both the arrival time (a redraw can replace the owner while
      // earlier keys run) and the report start (after intentional Tabs).
      // ESCs in a paste, including false terminators, are literal data.
      if (byte === 27 && !pasting) {
        received = source?.received;
        started = waitingForLayout?.() ? null : inputSequence();
        reportLayout = source?.layout;
        reportWrite = source?.visible;
      }
      step(byte);
      while (step(256)) { /* drain false paste delimiters and UTF-8 recovery */ }
      if (exhausted?.()) break;
    }
    return offset;
  }
  return {
    get touched() { return touched; },
    resize(cols, rows) {
      if (!wasm._tidal_host_resize(ptr, cols, rows)) throw new Error("Invalid terminal size");
    },
    poll() {
      if (!wasm._tidal_host_poll(ptr, performance.now(), out)) throw new Error("Terminal probe failed");
      refresh();
      const width = view.getUint32(0, true), height = view.getUint32(4, true);
      const delay = view.getUint32(8, true), n = view.getUint32(16, true);
      touched ||= !!view.getUint32(12, true);
      if (n > 44) throw new Error("Invalid terminal probe");
      // The next input byte can reuse this scratch area while write awaits.
      return { delay, cellPixels: width && height ? Object.freeze({ width, height }) : undefined,
        wire: n ? new Uint8Array(view.buffer, out + 20, n).slice() : undefined };
    },
    feed(chunk) { feedPart(chunk, 0); },
    feedPart,
    get pasting() { return pasting; },
    // Typeahead begins on the first usable layout, after earlier keys like
    // Tab have run. The opening delimiter itself may still be incomplete.
    claimPaste() { if (started === null) started = inputSequence(); },
    timeout() { step(257); },
    destroy() { wasm.tidal_free(ptr, len); },
  };
}

// Focus can reject a paste only when it reaches the owner. Pair plain
// Enter reports with that result, without carrying it across reads.
export function adjacentPaste(read, event) {
  if (!read) return;
  if (event.type === "key" && event.code === "enter" && !event.ctrl && !event.alt && !event.shift)
    return read.paste;
  read.paste = event.type === "paste" ? inputStarts.get(event) : undefined;
}

// Shared by the terminal and the manually stepped host. Each host knows
// when a read ends and when its new grid has actually been presented.
export function terminalGestures(gate, onCancel) {
  let held, discard, stalePress = false;
  const release = event => event.kind === "release" && (event.button === "left" || event.button === "none");
  function cancelHold() {
    if (!held) return;
    const event = { ...held, kind: "release", cancelled: true };
    delete event.pixel;
    held = undefined;
    onCancel(event);
  }
  return {
    cancel(reset = false) {
      gate?.cancel();
      if (reset) stalePress = false;
      if (reset || !discard) discard = "cancelled";
      cancelHold();
    },
    ready() { stalePress = false; },
    acceptsInput(event, focused, raw = true) {
      const accepted = !gate || gate.accepts(event, focused);
      // A resize may already have cleared the held buttons. Even
      // an ignored release from an unseen click blocks Enter in this read.
      if (raw && discard === "unseen" && event.type === "mouse" && release(event)) {
        stalePress = true;
        discard = "cancelled";
        return false;
      }
      return accepted;
    },
    acceptsFrame(event, staleLayout, staleFrame, paste) {
      if (event.type === "key") return event.code !== "enter" || !(stalePress || paste?.stale);
      if (event.type !== "mouse") return true;
      const left = event.button === "left";
      const press = left && event.kind === "press";
      if (press) {
        stalePress = staleLayout || staleFrame;
        discard = stalePress ? "unseen" : undefined;
        if (discard) cancelHold();
      }
      // With focusedInput an unmarked release can belong to a fresh
      // middle or right press even after a left drag was cancelled.
      if (staleLayout) gate?.cancel();
      if (staleLayout || (discard && (left || (!gate && release(event))))) return false;
      if (left && !release(event) && (press || held)) held = event;
      return true;
    },
    // Directly injected releases and blur can also end a raw drag.
    beforeDispatch(event) {
      if (!held) return;
      if (event.type === "mouse" && release(event)) held = undefined;
      else if ((event.type === "focus" && !event.focused) ||
          (event.type === "mouse" && event.kind === "move" && event.button === "none")) {
        held = undefined;
        discard = "cancelled";
      }
    },
    afterDispatch(event) {
      // Identical pixels can belong to a replacement editor or dialog.
      if (event.type === "mouse" && inputStarts.get(event)?.stale) {
        held = undefined;
        stalePress = true;
        discard = "unseen";
      }
    },
  };
}

function modes(motion, focus, on, inlineRows) {
  const set = n => "\x1b[?" + n + (on ? "h" : "l");
  // Stop motion before turning off SGR coordinates to avoid legacy reports.
  const mouse = !motion ? "" : on ? set(1006) + set(motion) : set(motion) + set(1006);
  const reports = set(2004) + (focus ? set(1004) : "") + mouse;
  const screen = inlineRows ? "" : set(1049);
  return on
    ? screen + "\x1b[?25l\x1b[?7l" + reports
    : "\x1b[0m" + (inlineRows ? "\r\x1b[J" : "") + reports + "\x1b[?7h\x1b[?25h" + screen;
}

export async function runSession(ui, wasm, {
  draw, onEvent, mouse = false, hover = false, focus = false, focusedInput = false, fps = 0, maxPasteBytes = 65536,
  mode, quitOnCtrlC = true, animating, overlay, maxRedrawFps = 0, reducedMotion,
  signal, interruptPaste = false, terminalOutput = "auto", jobControl = false,
  images = "cells", sixelCell, measureCells = false, mousePixels = "off", inlineRows = 0,
}, host, ctx, stdout = host.stdout) {
  if (signal !== undefined && !(signal instanceof AbortSignal)) throw new TypeError("Expected AbortSignal");
  if (!["auto", "stream"].includes(terminalOutput)) throw new RangeError("terminalOutput");
  if (typeof interruptPaste !== "boolean") throw new TypeError("interruptPaste");
  if (typeof jobControl !== "boolean") throw new TypeError("jobControl");
  if (signal?.aborted) return;
  const inputGate = focusedInputGate(focusedInput);
  const maxRows = rowLimit(inlineRows, { mouse, hover, mousePixels, overlay, images });
  if (inlineRows) {
    if (host.platform === "win32") throw new Error("inlineRows is unsupported on Windows");
    if (typeof wasm.tidal_render_inline !== "function")
      throw new Error("inlineRows requires a matching tidal.wasm");
  }
  if (typeof hover !== "boolean") throw new TypeError("Expected boolean hover");
  if (hover && mouse !== true) throw new RangeError("hover requires mouse: true");
  if (typeof measureCells !== "boolean") throw new TypeError("Expected boolean measureCells");
  if (!["off", "auto", "zero-based", "one-based"].includes(mousePixels)) throw new RangeError("mousePixels");
  if (mousePixels !== "off" && mouse !== true) throw new RangeError("mousePixels requires mouse: true");
  const motion = hover ? 1003 : mouse ? 1002 : 0;
  if (!Number.isInteger(maxRedrawFps) || maxRedrawFps < 0 || maxRedrawFps > 240)
    throw new RangeError("maxRedrawFps must be 0..240");
  if (!Number.isInteger(fps) || fps < 0 || fps > 240)
    throw new RangeError("fps must be 0..240");
  if (!Number.isInteger(maxPasteBytes) || maxPasteBytes < 0 || maxPasteBytes > 1048576)
    throw new RangeError("maxPasteBytes must be 0..1048576");
  if (typeof draw !== "function") throw new TypeError("Expected draw(ui, frame)");
  if (animating !== undefined && typeof animating !== "function")
    throw new TypeError("Expected an animating() function");
  if (overlay && (typeof overlay.present !== "function" || typeof overlay.close !== "function"))
    throw new TypeError("Expected an overlay with present and close");
  const { env = {} } = host;
  let stdin = host.stdin;
  if (reducedMotion === undefined) {
    const enabled = /^(1|true|on|yes)$/i;
    reducedMotion = enabled.test(env.TIDAL_REDUCED_MOTION) || enabled.test(env.REDUCE_MOTION);
  }
  if (typeof reducedMotion !== "boolean") throw new TypeError("Expected boolean reducedMotion");
  const probe = probeMode(wasm, stdout, env, measureCells, mousePixels);
  const autoColor = env.NO_COLOR || /^dumb$/i.test(env.TERM ?? "") ? "mono"
    : env.WT_SESSION || /^(truecolor|24bit)$/i.test(env.COLORTERM ?? "") ? "rgb"
    : /-256color$/i.test(env.TERM ?? "") ? "indexed" : "rgb";
  if (!["auto", "cells", "kitty", "sixel"].includes(images)) throw new RangeError("Unknown images protocol");
  if (jobControl && (terminalOutput !== "auto" || inlineRows || overlay ||
      images !== "cells" || mousePixels !== "off" || measureCells))
    throw new Error("jobControl requires full-screen cells without overlays, probes or wrapped output");
  if (images === "kitty" && overlay) throw new Error("Kitty images require exclusive overlay ownership");
  let fixedCell;
  if (images === "sixel") {
    if (inlineRows || overlay || measureCells || mousePixels !== "off")
      throw new Error("SIXEL requires exclusive full-screen output without overlays or terminal probes");
    const { width, height } = sixelCell ?? {};
    if (![width, height].every(n => Number.isInteger(n) && n >= 1 && n <= 256))
      throw new RangeError("SIXEL requires sixelCell width and height in pixels, each 1..256");
    fixedCell = Object.freeze({ width, height });
  }
  const color = mode ?? autoColor;
  ui.setMode(color);
  let panes;
  if (fixedCell && color !== "mono") {
    if (!ctx || !wasm.tidal_draw_rgb || !wasm._tidal_images_begin_exact || !wasm._tidal_images_at ||
        !wasm._tidal_images_end || !wasm._tidal_images_repainted)
      throw new Error("SIXEL images require a matching tidal.wasm");
    const { sixelPanes } = await import("./sixel.js");
    if (signal?.aborted) return;
    panes = overlay = sixelPanes(wasm, ctx, fixedCell, () => ui.sizeRevision !== undefined);
  }
  if (kittyDecks.has(overlay)) {
    panes = await ui._deckPanes(overlay);
    if (signal?.aborted) return;
    if (panes) overlay = panes;
  }
  if (!inlineRows && color !== "mono" && !overlay &&
      (images === "kitty" || (images === "auto" && stdout.fd !== 2 && stdout.isTTY && localGraphics(env)))) {
    if (ctx && wasm._tidal_images_begin && wasm._tidal_images_at && wasm._tidal_images_end) {
      const { imagePanes } = await import("./image-panes.js");
      if (signal?.aborted) return;
      panes = overlay = imagePanes(wasm, ctx);
    } else if (images === "kitty") {
      throw new Error("Kitty images require a matching tidal.wasm");
    }
  }
  let focused = true, restartClock = false;
  const wasRaw = stdin.rawMode ?? !!stdin.isRaw;
  const wasFlowing = stdin.readableFlowing === true;
  let timer, idle, next, done = false, entered = false, resolve, reject;
  let suspended = false, transition;
  const finish = new Promise((ok, fail) => { resolve = ok; reject = fail; });
  const running = () => !done;
  const stop = () => {
    if (done) return;
    done = true;
    // Stop dispatch immediately. Let a callback that requested stop finish
    // (including the synchronous-return check) before reporting success.
    queueMicrotask(resolve);
  };
  const fail = error => {
    // A user stop may have settled finish before a queued stream write fails.
    if (done && stream) closeError ??= error;
    done = true;
    reject(error);
  };
  // An overlay owns one or more reserved image regions. Serialize text and
  // graphics, while continuing to dispatch input and coalescing redraw requests.
  let drawing, closed = false, blocked, closing = false, output, stream;
  const endDrain = () => { blocked?.(); blocked = undefined; };
  const abortOutput = () => { closed = true; endDrain(); };
  function waitWritable() {
    if (!stdout.writableNeedDrain || closed) return;
    return new Promise(resolve => { blocked = resolve; });
  }
  async function write(chunk) {
    if (stdout.writableNeedDrain && !closing) await waitWritable();
    if (closed || stdout.destroyed || !stdout.writable) throw new Error("Terminal output closed");
    if (output) await output.write(chunk);
    else if (stream) await stream.write(chunk);
    else if (!stdout.write(chunk) && !closing) await waitWritable();
    if (closed) throw new Error("Terminal output closed");
  }
  function invalidate() {
    if (done) return;
    try {
      ui.invalidate();
      sync(overlay?.invalidate?.());
      redraw();
    } catch (err) { fail(err); }
  }
  let pending = false, closeError, gate, earliest = 0, probeTimer, pollDue = false, paintedCell;
  const redraw = () => { pending = true; schedule(); };
  // Keep uploading while the frame-rate gate is closed. Only input (or a
  // resize) merits interrupting a transfer, never an animation redraw.
  let interactive = false, lastKey = -Infinity, retryImage;
  if (overlay) {
    let msPerByte = 0;
    gridPending.set(write, {
      ready: () => done || (interactive && performance.now() >= earliest),
      transferred(bytes, ms) {
        // Small writes can disappear into the PTY buffer in a single call.
        if (bytes >= 16384) msPerByte = ms / bytes;
      },
      hold(bytes) {
        // A tile that cannot be subdivided may monopolize a slow terminal
        // for hundreds of milliseconds. Wait for a break in typing before
        // committing to that chain. Mouse motion and idle frames never
        // extend the deadline. One timer covers all visible panes.
        const estimate = bytes * msPerByte;
        if (done || estimate < 32) return false;
        const delay = lastKey + Math.min(180, 40 + estimate) - performance.now();
        if (delay <= 0) return false;
        retryImage ??= setTimeout(redraw, Math.ceil(delay));
        return true;
      },
    });
  }
  function schedule() {
    if (done || suspended || (!pending && !pollDue)) return;
    if (next || gate || drawing || stdout.writableNeedDrain || !stdout.columns || !stdout.rows) return;
    const delay = pollDue ? 0 : earliest - performance.now();
    if (delay > 0) gate = setTimeout(reopen, Math.ceil(delay));
    else next = setImmediate(render);
  }
  function reopen() { gate = undefined; schedule(); }
  // Service protocol deadlines on the same writer as rendering. Never
  // wait for a response or start a second write while a frame drains.
  function notify() {
    if (done) return;
    clearTimeout(gate);
    gate = undefined;
    pollDue = true;
    schedule();
  }
  const drain = () => { endDrain(); schedule(); };
  function sync(result) {
    syncResult(result, "draw, onEvent and overlay begin/prepare/invalidate");
  }
  const controls = { stop, redraw };
  const start = performance.now();
  let last = start;

  // Before the first layout (and after resize) there is no reliable target
  // for input. Keep decoding so Ctrl+C and paste framing remain responsive.
  // At a stable size the hit map can change before its ANSI diff drains.
  // Guard only new left clicks while that write is outstanding.
  let writingGrid = false, writes = 0;
  let layout = 0, painted = -1;
  let queued = [], pasteUnits = 0;
  // A queued paste may only be rejected once Focus sees the next layout.
  // Link adjacent plain Enter events to its result without retaining the read.
  const afterPaste = new WeakMap();
  // A resize can reflow the prompt even when both heights exceed the cap.
  let physicalRows = ui.height;
  const wrongSize = () => ui.width !== stdout.columns || (inlineRows ? physicalRows : ui.height) !== stdout.rows;
  const gestures = terminalGestures(inputGate, event => {
    sync(onEvent(event, controls));
    redraw();
  });
  function resize() {
    if (done || suspended) return;
    if (probe !== undefined) {
      clearTimeout(probeTimer);
      try { parser.resize(stdout.columns, stdout.rows); } catch (err) { return fail(err); }
      notify();
    }
    if (wrongSize() || probe !== undefined) {
      layout++;
      try { gestures.cancel(); } catch (err) { return fail(err); }
    }
    interactive = true;
    invalidate();
  }
  function deliver(event, reportLayout, reportWrite) {
    if (inlineRows && event.type === "mouse") return; // Coordinates are window-relative.
    if (overlay && (event.type === "key" || event.type === "paste")) lastKey = performance.now();
    if (!onEvent) { interactive = true; return redraw(); }
    if (painted === layout && wrongSize()) resize();
    if (done) return;
    if (!gestures.acceptsFrame(event, painted !== layout || reportLayout !== layout,
        writingGrid || reportWrite !== writes, afterPaste.get(event))) return;
    interactive = true;
    gestures.beforeDispatch(event);
    if (painted !== layout) {
      if (event.type === "paste") pasteUnits += event.text.length;
      if (queued.length >= 4096 || pasteUnits > 1048576)
        throw new RangeError("Too much input waiting for the terminal to repaint");
      // A retained host may paint a newer focused frame before this queue
      // drains. Preserve the original ownership without changing raw events.
      if (!focused && event.type !== "focus") (inputStarts.get(event) ?? tagInput(event)).blurred = true;
      queued.push(event);
    } else {
      if (!count) deadline = performance.now() + 8;
      sync(onEvent(event, controls));
      gestures.afterDispatch(event);
      spent = ++count >= 1024 || performance.now() >= deadline;
    }
    redraw();
  }
  function publish(revision) {
    if (done || suspended || revision !== layout) return;
    if (wrongSize()) return resize();
    if (!reads[0]?.offset) gestures.ready();
    if (painted === layout) return;
    painted = revision;
    pump();
  }

  function render() {
    next = undefined;
    if (done || drawing) return;
    drawing = renderFrame();
    drawing.then(() => {
      drawing = undefined;
      schedule();
    }, fail);
  }
  async function renderFrame() {
    if (done || stdout.writableNeedDrain || !stdout.columns || !stdout.rows) return;
    try {
      const revision = layout;
      let cellPixels = fixedCell;
      if (probe !== undefined) {
        pollDue = false;
        const result = parser.poll();
        clearTimeout(probeTimer);
        if (result.delay) probeTimer = setTimeout(notify, result.delay);
        // A screen measurement can change the raster size. Pointer mode
        // acknowledgements and query timeouts alone need no new frame.
        cellPixels = result.cellPixels;
        if (cellPixels?.width !== paintedCell?.width || cellPixels?.height !== paintedCell?.height)
          pending = true;
        if (result.wire) {
          await write(result.wire);
          if (done || revision !== layout || pollDue) return;
          // Give fast replies a turn before generating and uploading a
          // full estimated image. A report wakes us immediately via notify.
          if (panes && !result.cellPixels) {
            gate = setTimeout(reopen, 16);
            return;
          }
        }
        if (!pending || performance.now() < earliest) return;
      }
      // An earlier input or redraw replaces the previous continuation.
      // Cancel it before any potentially slow grid or image transfer.
      clearTimeout(timer);
      clearTimeout(retryImage);
      retryImage = undefined;
      pending = interactive = false;
      paintedCell = cellPixels;
      if (inlineRows && physicalRows !== stdout.rows) ui.invalidate();
      physicalRows = stdout.rows;
      ui.resize(stdout.columns, Math.min(physicalRows, maxRows));
      const now = performance.now();
      if (maxRedrawFps) earliest = now + 1000 / maxRedrawFps;
      const delta = restartClock ? 0 : (now - last) / 1000;
      restartClock = false;
      if (panes && cellPixels) panes.begin(ui.width * cellPixels.width, ui.height * cellPixels.height);
      else if (cellDecks.has(overlay)) overlay.begin({redraw});
      else sync(overlay?.begin?.());
      const frame = { ...controls, time: (now - start) / 1000, delta, focused, reducedMotion };
      if (cellPixels) frame.cellPixels = cellPixels;
      const requested = drawFrame(ui, draw, frame, running);
      sync(overlay?.prepare?.(ui));
      if (!focused) ui._editorCursor();
      last = now;
      const bytes = inlineRows ? ui.renderInline() : ui.render();
      if (bytes.length) {
        writes++;
        writingGrid = true;
        try { await write(bytes); }
        finally { writingGrid = false; }
      }
      publish(revision);
      if (overlay && !done) await overlay.present(write);
      if ((fps || requested) && !done && !suspended) {
        const periodic = fps && focused && (!animating || syncResult(animating(), "animating"));
        const rate = focused ? Math.max(requested, periodic ? fps : 0) : 0;
        if (!rate) restartClock = true;
        else if (!pending && !done) {
          const delay = Math.max(1, Math.ceil(1000 / rate - (performance.now() - now)));
          timer = setTimeout(redraw, delay);
        }
      }
    } catch (err) {
      if (done && err.code === "TIDAL_DRAIN_TIMEOUT") abortOutput();
      else fail(err);
    }
  }

  const createParser = () => decoder(wasm, (event, reportLayout, reportWrite) => {
    if (done) return;
    if (quitOnCtrlC && event.type === "key" && event.ctrl && !event.alt && !event.shift && event.text === "c") {
      stop();
      return;
    }
    if (!gestures.acceptsInput(event, focused)) return;
    if (event.type === "focus") {
      focused = event.focused;
      if (focused) invalidate();
    }
    const paste = adjacentPaste(reads[0], event);
    if (paste) afterPaste.set(event, paste);
    deliver(event, reportLayout, reportWrite);
  }, maxPasteBytes, probe, notify, () => painted !== layout);
  let parser = createParser();

  // Keep a single ordered path for typeahead and live input. As in the
  // native loop, start charging callback time with the first delivery.
  const reads = [];
  let lastChunk = 0, expiry, expired = false, pollOnResume = false, escapeDue = false;
  let count, deadline, spent, continuation, pumping = false, paused = false;
  const exhausted = () => done || spent;
  function expireInput(loneEscape = false) {
    escapeDue = false;
    if (done || suspended) return;
    // During replay a UTF-8 or CSI continuation may still be in stdin.
    // Only a lone Escape is a complete key at its original deadline.
    if (paused && !loneEscape) { pollOnResume = true; return; }
    expired = true;
    pump();
  }
  function pollBeforeExpiry() {
    // A synchronous draw can keep libuv from reading an already queued
    // continuation until after the idle timer. Give stdin one poll turn.
    if (!done) expiry = setImmediate(expireInput);
  }
  function expireEscape() {
    // While replaying typeahead stdin is paused, so a poll cannot help.
    // On a live stream the ESC may begin a mouse or paste report that
    // arrived in full while a slow synchronous frame was rendering.
    if (paused) return expireInput(true);
    escapeDue = true;
    pollBeforeExpiry();
  }
  function input(chunk) {
    if (done || suspended) return;
    clearTimeout(idle);
    clearImmediate(expiry);
    // Only CSI ('[') or SS3 ('O') can continue a structured report.
    // Deliver an overdue Escape before any other key, without marking it Alt.
    if (escapeDue && chunk[0] !== 0x5b && chunk[0] !== 0x4f) expired = true;
    escapeDue = pollOnResume = false;
    reads.push({ chunk, offset: 0, layout: painted, visible: writingGrid ? -1 : writes,
      received: painted === layout ? inputSequence() : undefined });
    pump();
  }
  function pump() {
    if (done || suspended || pumping || continuation) return;
    pumping = true;
    count = 0;
    spent = false;
    try {
      // Replay only after publication. A second resize can put the tail
      // behind another layout. Claim an open paste after earlier Tabs.
      let i = 0;
      while (i < queued.length && painted === layout && !exhausted()) {
        if (wrongSize()) { resize(); break; }
        const event = queued[i++];
        if (event.type === "paste") pasteUnits -= event.text.length;
        deliver(event);
      }
      if (i) queued.splice(0, i);
      if (!queued.length && painted === layout) parser.claimPaste();
      if (expired && !exhausted()) {
        expired = false;
        parser.timeout();
      }
      while (reads.length && !exhausted()) {
        const read = reads[0], { chunk } = read;
        if (!read.offset && !paused && interruptPaste && quitOnCtrlC && parser.pasting &&
            performance.now() - lastChunk >= 500 && chunk.length === 1 && chunk[0] === 3) return stop();
        read.offset = parser.feedPart(chunk, read.offset, exhausted, read);
        if (read.offset < chunk.length) break;
        reads.shift();
        lastChunk = performance.now();
        // Suppress Enter after a discarded click for the whole read.
        if (!writingGrid && painted === layout) gestures.ready();
        if (!reads.length && !done && !parser.pasting) {
          const last = chunk.at(-1);
          idle = last === 0x1b ? setTimeout(expireEscape, 35)
            : setTimeout(pollBeforeExpiry, last >= 0x80 ? 500 : 35);
        }
      }
      if (done) return;
      if (spent) {
        if (!paused) stdin.pause();
        paused = true;
        continuation = setImmediate(() => { continuation = undefined; pump(); });
      } else if (paused) {
        paused = false;
        // A busy callback isn't evidence of a stalled paste transfer.
        if (parser.pasting) lastChunk = performance.now();
        if (pollOnResume) { pollOnResume = false; pollBeforeExpiry(); }
        pumping = false;
        stdin.resume();
      }
    } catch (err) { fail(err); }
    finally { pumping = false; }
  }

  const setup = modes(motion, focus || focusedInput, true, inlineRows);
  const reset = () => (parser.touched ? "\x1b[?1016l" : "") + modes(motion, focus || focusedInput, false, inlineRows);
  let job;
  function enterInput() {
    if (job) stdin = job.stream();
    stdin.on("error", fail).on("end", stop).on("close", stop);
    stdin.setRawMode(true);
  }
  function detachInput() {
    stdin.off("data", input).off("end", stop).off("close", stop);
  }
  function closeInput() {
    stdin.off("error", fail);
    if (job && stdin !== host.stdin) stdin.destroy();
  }
  function clearWork() {
    clearTimeout(timer);
    clearTimeout(retryImage);
    clearTimeout(idle);
    clearImmediate(expiry);
    clearImmediate(continuation);
    clearTimeout(probeTimer);
    clearImmediate(next);
    clearTimeout(gate);
    next = continuation = gate = undefined;
  }
  function suspend() {
    if (done || suspended) return;
    suspended = true;
    transition = switchJob().catch(fail);
  }
  async function switchJob() {
    clearWork();
    stdin.pause();
    gestures.cancel(true);
    // No queued keys, stale release or split sequence crosses a shell turn.
    reads.length = queued.length = pasteUnits = 0;
    expired = escapeDue = pollOnResume = paused = false;
    layout++;
    if (drawing) await drawing;
    if (done) return;
    if (!job.foreground()) throw new Error("Lost foreground before terminal suspend");
    stdin.setRawMode(false);
    if (done) return;
    entered = false;
    detachInput();
    closeInput();
    await output.write(reset(), true);
    if (done) return;
    await job.suspend(() => done);
    if (done) return;
    const old = parser;
    parser = createParser();
    old.destroy();
    enterInput();
    if (done) return;
    entered = true;
    job.discardInput();
    await output.write(setup);
    if (done) return;
    focused = restartClock = true;
    earliest = 0;
    suspended = false;
    invalidate();
    stdin.on("data", input);
    stdin.resume();
  }

  try {
    if (jobControl) job = jobTerminal(host, stdout);
    if (probe !== undefined) parser.resize(stdout.columns, stdout.rows);
    // Node skips WriteStream's resize event if a shrink and restore finish
    // in one turn. Repaint lost cells and refresh any font measurements.
    host.on("SIGWINCH", resize);
    output = ttyOutput(host, terminalOutput, stdout);
    if (job && !output) throw new Error("jobControl requires managed Linux terminal output");
    if (!output) stream = streamOutput(stdout);
    if (job) host.on("SIGTSTP", suspend);
    signal?.addEventListener("abort",stop,{once:true});
    host.on("SIGINT", stop).on("SIGTERM", stop).on("SIGHUP", stop);
    stdout.on("error", fail).on("close", stop).on("resize", resize).on("drain", drain);
    enterInput();
    if (done) return await finish; // setRawMode may emit an error synchronously.
    entered = true;
    const writer = output ?? stream;
    if (writer) {
      drawing = writer.write(setup);
      drawing.then(() => { drawing = undefined; redraw(); }, fail);
    } else stdout.write(setup);
    stdin.on("data", input);
    stdin.resume();
    redraw();
    await finish;
    if (stdout.destroyed) abortOutput();
  } finally {
    done = true;
    signal?.removeEventListener("abort",stop);
    output?.finish();
    clearWork();
    if (transition) await transition;
    // Finish a write already in flight before deleting images. A stopped
    // reader must not leave the input side in raw mode indefinitely.
    if (drawing) {
      let deadline;
      await Promise.race([drawing.catch(() => {}), new Promise(resolve => {
        deadline = setTimeout(() => { abortOutput(); resolve(); }, 350);
      })]);
      clearTimeout(deadline);
    }
    closing = true;
    if (entered && overlay && !closed && !stdout.destroyed && stdout.writable) {
      // A custom overlay may stall without ever calling write(). Bound its
      // cleanup too, and revoke the writer before returning terminal control.
      let deadline;
      try {
        await Promise.race([overlay.close(write), new Promise((_, reject) => {
          deadline = setTimeout(() => {
            abortOutput();
            reject(new Error("Overlay close timed out"));
          }, 350);
        })]);
      } catch (error) {
        if (error?.code === "TIDAL_DRAIN_TIMEOUT") abortOutput();
        else closeError ??= error;
      } finally { clearTimeout(deadline); }
    }
    const interrupted = closed;
    abortOutput();
    host.off("SIGINT", stop).off("SIGTERM", stop).off("SIGHUP", stop);
    host.off("SIGWINCH", resize);
    stdout.off("close", stop).off("resize", resize).off("drain", drain);
    detachInput();
    try {
      parser.destroy();
      if (entered && (!job || job.foreground())) {
        if (!wasFlowing) stdin.pause();
        else if (paused) stdin.resume();
        try { stdin.setRawMode(wasRaw); }
        finally {
          if (!stdout.destroyed && stdout.writable) {
            // A stalled receiver may have only a partial Kitty APC or
            // SIXEL DCS. Cancel it and leave synchronized output first.
            const repair = interrupted && panes ? "\x18\x1b\\\x1b[?2026l"
              : interrupted && output ? "\x18\x1b\\" : "";
            if (stream) {
              try { await stream.write(repair + reset(), true); }
              catch (error) { closeError ??= error; }
            } else if (!output) stdout.write(repair + reset());
            else {
              try { await output.write(repair + reset(), true); }
              catch (error) {
                if (error.code !== "TIDAL_DRAIN_TIMEOUT" && !interrupted) throw error;
              }
            }
          }
        }
      }
    } finally {
      if (job) host.off("SIGTSTP", suspend);
      closeInput();
      stdout.off("error", fail);
      panes?.abandon?.();
      output?.close();
      stream?.close();
    }
  }
  if (closeError) throw closeError;
}

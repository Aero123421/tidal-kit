// The screen owns the Wasm instance, grid handles and shared scratch buffer.
// Only JS values survive a callback. Drawing can grow memory or close the UI.
const gridToken = Symbol("DataGrid");
const gridEncoder = new TextEncoder();
const gridOrders = ["none", "ascending", "descending"];
const gridAlignments = ["left", "center", "right"];
const gridTextLimit = 16 << 20;

function gridUint(value, name, max = 0xffffffff, min = 0) {
  if (!Number.isInteger(value) || value < min || value > max)
    throw new RangeError(name + " must be an integer in " + min + ".." + max);
  return value;
}

function gridFlag(value) {
  if (typeof value !== "boolean") throw new TypeError("Expected a boolean");
  return Number(value);
}

function gridWrite(wasm, ptr, values) {
  const view = new DataView(wasm.memory.buffer, ptr, values.length * 4);
  for (let i = 0; i < values.length; i++) view.setUint32(4 * i, values[i], true);
}

function gridRead(wasm, ptr) {
  const view = new DataView(wasm.memory.buffer, ptr);
  return i => view.getUint32(4 * i, true);
}

function gridRect(at, i) {
  return { x: at(i), y: at(i + 1), width: at(i + 2), height: at(i + 3) };
}

export function createDataGrid(owner, options) {
  return new DataGrid(gridToken, owner, options);
}

export class DataGrid {
  #owner;
  #ptr;
  #columns;
  #revision;
  #drawing = false;

  constructor(token, owner, { rows = 0, widths, frozen = 0 } = {}) {
    if (token !== gridToken) throw new TypeError("Use ui.dataGrid({ rows, widths })");
    if (!owner.wasm.tidal_grid_create) throw new Error("DataGrid requires a matching tidal.wasm");
    if (!Array.isArray(widths) && !(widths instanceof Uint32Array))
      throw new TypeError("Expected an array of column widths");
    const columns = gridUint(widths.length, "columns", 256, 1);
    gridUint(rows, "rows");
    gridUint(frozen, "frozen", columns);
    const sizes = [];
    for (let i = 0; i < columns; i++) sizes.push(gridUint(widths[i], "width", 8192, 1));
    const ptr = owner.scratch(columns);
    gridWrite(owner.wasm, ptr, sizes);
    this.#ptr = owner.wasm.tidal_grid_create(rows, ptr, columns, frozen) >>> 0;
    if (!this.#ptr) throw new Error("Tidal grid allocation failed");
    this.#columns = columns;
    this.#owner = owner;
    owner.owned.add(this.#release);
  }

  #release = () => {
    const owner = this.#owner;
    if (!owner) return;
    this.#owner = undefined;
    owner.owned.delete(this.#release);
    owner.wasm.tidal_grid_destroy(this.#ptr);
    this.#ptr = 0;
  };

  destroy() { this.#release(); }

  #open(mutating = false) {
    if (!this.#owner) throw new Error("DataGrid is closed");
    if (mutating && this.#drawing) throw new Error("Cannot change DataGrid during a draw");
    return this.#owner;
  }

  get state() {
    const { wasm, scratch } = this.#open();
    const ptr = scratch(12);
    if (!wasm.tidal_grid_get_state(this.#ptr, ptr)) throw new Error("Cannot read grid state");
    const at = gridRead(wasm, ptr);
    return { rows: at(0), columns: at(1), frozen: at(2), row: at(3), column: at(4),
      rowStart: at(5), rowEnd: at(6), columnStart: at(7), columnEnd: at(8),
      sortColumn: at(10) ? at(9) : null, order: gridOrders[at(10)], dragging: !!at(11) };
  }

  cursorBounds() {
    const { wasm, scratch, revision } = this.#open();
    if (!wasm.tidal_grid_cursor_bounds) throw new Error("DataGrid.cursorBounds requires a matching tidal.wasm");
    if (this.#revision !== revision()) return null;
    const ptr = scratch(4);
    return wasm.tidal_grid_cursor_bounds(this.#ptr, ptr) ? gridRect(gridRead(wasm, ptr), 0) : null;
  }

  #change(method, ...args) {
    const { wasm } = this.#open(true);
    if (!wasm[method]) throw new Error("DataGrid operation requires a matching tidal.wasm");
    if (!wasm[method](this.#ptr, ...args)) throw new RangeError("Invalid grid operation");
  }
  setRows(rows) { this.#change("tidal_grid_set_rows", gridUint(rows, "rows")); }
  appendRows(additional) { this.#change("tidal_grid_append_rows", gridUint(additional, "additional")); }
  freeze(columns) { this.#change("tidal_grid_freeze", gridUint(columns, "frozen", this.#columns)); }
  select(row, column, extend = false) {
    this.#change("tidal_grid_select", gridUint(row, "row"), gridUint(column, "column"), gridFlag(extend));
  }
  setSort(column, order) {
    const value = gridOrders.indexOf(order);
    if (value < 0) throw new RangeError("Expected none, ascending or descending");
    this.#change("tidal_grid_set_sort", gridUint(column, "column"), value);
  }
  setWidth(column, width) {
    this.#change("tidal_grid_set_width", gridUint(column, "column"), gridUint(width, "width", 8192, 1));
  }
  width(column) {
    const { wasm } = this.#open();
    const width = wasm.tidal_grid_width(this.#ptr, gridUint(column, "column"));
    if (!width) throw new RangeError("Invalid grid column");
    return width;
  }

  cancelPointer() { this.cancelDrag(); }
  cancelDrag() { return this.#dispatch(undefined, true).type === "changed"; }

  handle(event) {
    return this.#dispatch(event, event.type === "mouse" && event.cancelled);
  }

  #dispatch(event, cancel) {
    if (cancel) {
      const { wasm } = this.#open(true);
      if (wasm.tidal_grid_cancel_drag)
        return { type: wasm.tidal_grid_cancel_drag(this.#ptr) ? "changed" : "ignored" };
      // On older modules send Escape only during a drag. An idle Escape
      // would also collapse a committed selection.
      if (!this.state.dragging) return { type: "ignored" };
      event = { type: "key", code: "escape" };
    }
    const words = this.#open(true).eventWords(event);
    const owner = this.#open(true);
    // A resize can arrive before the next draw. Retire the old pointer map.
    if (!cancel && this.#revision !== undefined && this.#revision !== owner.revision())
      this.#begin({ x: 0, y: 0, width: 0, height: 0 });
    const ptr = owner.scratch(9);
    gridWrite(owner.wasm, ptr, words);
    const result = owner.wasm.tidal_grid_event(this.#ptr, ptr, ptr + 24);
    const at = gridRead(owner.wasm, ptr + 24);
    switch (result) {
      case 0: return { type: "ignored" };
      case 1: return { type: "handled" };
      case 2: return { type: "changed" };
      case 3: return { type: "activate", row: at(0), column: at(1) };
      case 4: return { type: "sort", column: at(1), order: gridOrders[at(2)] };
      case 5: return { type: "resized", column: at(1), width: at(2) };
      default: throw new RangeError("Invalid grid event");
    }
  }

  #begin(area) {
    const owner = this.#open(), w = owner.wasm;
    // Four area words, 21 frame words, four words per visible span.
    const ptr = owner.scratch(25 + this.#columns * 4);
    gridWrite(w, ptr, [area.x, area.y, area.width, area.height]);
    if (!w.tidal_grid_begin(this.#ptr, owner.ctx, ptr, ptr + 16, ptr + 100, this.#columns))
      throw new Error("Tidal grid layout failed");
    this.#revision = owner.revision();
    const at = gridRead(w, ptr + 16);
    const spans = [];
    for (let i = 0; i < at(3); i++) {
      const p = 21 + i * 4, separator = at(p + 3);
      spans.push({ column: at(p), x: at(p + 1), width: at(p + 2),
        separator: separator === 0xffffffff ? null : separator });
    }
    return { ticket: at(0), frame: { first: at(1), end: at(2), frozen: at(4), spans,
      header: gridRect(at, 5), body: gridRect(at, 9), track: gridRect(at, 13), thumb: gridRect(at, 17) } };
  }

  draw(area, options) {
    return this.#draw(area, options);
  }

  withLayout(area, paint, bounds) {
    if (typeof paint !== "function") throw new TypeError("Expected a synchronous grid painter");
    return this.#draw(area, bounds, paint);
  }

  #current() {
    const owner = this.#open();
    if (this.#revision !== owner.revision()) throw new Error("Screen resized during grid draw");
    return owner;
  }

  #draw(area, options, paint) {
    const owner = this.#open(true);
    this.#drawing = true;
    try {
      const { ticket, frame } = this.#begin(owner.bounds(area, options));
      if (paint) {
        owner.syncResult(paint(frame), "Grid painter");
        const { wasm } = this.#current();
        if (!wasm.tidal_grid_commit(this.#ptr, ticket)) throw new Error("Grid frame expired");
      } else this.#paint(frame, ticket, options);
      return frame;
    } finally {
      this.#drawing = false;
    }
  }

  #paint(frame, ticket, { headers, cell, alignments, theme, focused = true }) {
    if (typeof cell !== "function") throw new TypeError("Expected a cell provider");
    if (headers !== undefined && (!Array.isArray(headers) || headers.length !== this.#columns))
      throw new RangeError("Expected one header per grid column");
    const focus = gridFlag(focused);
    const colors = this.#current().theme(theme);
    const style = [colors.bg, colors.fg, colors.muted, colors.edge, colors.accent, colors.surface];
    const align = [];
    if (alignments !== undefined) {
      if (!Array.isArray(alignments) || alignments.length !== this.#columns)
        throw new RangeError("Expected one alignment per grid column");
      for (let i = 0; i < this.#columns; i++) {
        const value = gridAlignments.indexOf(alignments[i]);
        if (value < 0) throw new RangeError("Expected left, center or right");
        align.push(value);
      }
    }

    // Finish all user code before borrowing shared memory. A provider may
    // measure text, draw a sibling grid or query this grid's selection.
    const labels = [];
    const owner = this.#current();
    let units = 0;
    const add = value => {
      if (typeof value !== "string") {
        owner.syncResult(value, "Grid cell provider");
        throw new TypeError("Grid labels must be strings");
      }
      this.#current();
      units += value.length;
      if (units > gridTextLimit) throw new RangeError("Grid labels exceed 16 MiB");
      labels.push(value);
    };
    if (frame.header.height)
      for (const span of frame.spans) add(headers === undefined ? "" : headers[span.column]);
    for (let row = frame.first; row < frame.end; row++)
      for (const span of frame.spans) add(cell(row, span.column));

    // One block: theme, optional alignments, count+1 byte offsets and UTF-8.
    // Small batches reuse screen scratch. Release oversized batches immediately.
    const w = this.#current().wasm;
    const table = (6 + align.length + labels.length + 1) * 4;
    const words = Math.ceil((table + Math.min(gridTextLimit, units * 3)) / 4);
    const size = words * 4 + 3;
    const large = size > 1048576;
    const base = large ? w.tidal_alloc(size) >>> 0 : owner.scratch(words);
    if (!base) throw new Error("Grid batch allocation failed");
    try {
      const ptr = Math.ceil(base / 4) * 4;
      gridWrite(w, ptr, style);
      gridWrite(w, ptr + 24, align);
      const offsets = ptr + 24 + align.length * 4;
      const view = new DataView(w.memory.buffer, offsets, (labels.length + 1) * 4);
      const data = ptr + table;
      const bytes = new Uint8Array(w.memory.buffer, data, size - 3 - table);
      let length = 0;
      view.setUint32(0, 0, true);
      for (let i = 0; i < labels.length; i++) {
        const { read, written } = gridEncoder.encodeInto(labels[i], bytes.subarray(length));
        if (read !== labels[i].length) throw new RangeError("Grid labels exceed 16 MiB");
        length += written;
        view.setUint32((i + 1) * 4, length, true);
      }
      if (!w.tidal_grid_paint(this.#ptr, owner.ctx, ticket, data, length, offsets, labels.length,
                              align.length ? ptr + 24 : 0, focus, ptr))
        throw new Error("Tidal grid paint failed");
    } finally {
      if (large) w.tidal_free(base, size);
    }
  }
}

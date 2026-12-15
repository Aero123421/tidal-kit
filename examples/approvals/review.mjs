import { SessionView, Transcript } from "../../bindings/js/session.js";

function check(ok) {
  if (!ok) throw new Error("Invalid event");
}

function field(value, max) {
  check(typeof value === "string" && value.trim() && value.isWellFormed() &&
    value.length <= max && !/[\p{Cc}\p{Bidi_Control}\p{Zl}\p{Zp}]/u.test(value.replaceAll("\n", "")));
  return value;
}

// Keep pending requests outside the evicting, editable transcript. Even after
// a withdrawal or decision, an ID cannot acquire a second meaning in this run.
export class Review {
  log = new Transcript();
  history = new SessionView(this.log, { title:"Session" });
  pending = [];
  seen = new Set();
  index = 0;
  offset = 0;
  inHistory = false;
  ended = false;
  status = "";
  #choice;
  #painted;
  #size;
  #last = 0;
  #page = 1;

  get current() { return this.pending[this.index]; }

  accept(record) {
    check(record && typeof record === "object" && !Array.isArray(record));
    const { type, id, action, text } = record;
    if (type === undefined) {
      check(Object.keys(record).every(k => ["agent","id","title","kind","text","delta","state"].includes(k)));
      this.log.push(record);
      return;
    }
    check(typeof id === "string" && /^[A-Za-z0-9._-]{1,24}$/.test(id));
    if (type === "withdraw") {
      check(Object.keys(record).length === 2);
      const i = this.pending.findIndex(r => r.id === id);
      // A cancellation may cross a decision already in flight.
      check(this.seen.has(id));
      if (i >= 0) this.#remove(i, "Withdrawn");
      return;
    }
    check(type === "request" && Object.keys(record).length === 4 &&
      !this.seen.has(id) && this.seen.size < 4096 && this.pending.length < 64);
    const body = field(action, 160) + "\n\n" + field(text, 16384);
    this.pending.push(Object.freeze({id, body}));
    this.seen.add(id);
  }

  #remove(i, label) {
    const [item] = this.pending.splice(i, 1);
    this.status = label + " " + item.id;
    if (i === this.index) {
      this.#choice = undefined;
      this.offset = 0;
    }
    if (i < this.index) this.index--;
    if (this.index >= this.pending.length) this.index = Math.max(0, this.pending.length - 1);
  }

  handle(e, stop) {
    if (e.type === "focus" || e.type === "paste") this.#choice = undefined;
    if (this.inHistory && this.history.editing) {
      this.history.handle(e);
      return;
    }
    if (e.type !== "key" || e.ctrl || e.alt) return;
    const key = e.code === "char" ? e.text.toLowerCase() : e.code;
    if (key === "q") return stop();
    if (key === "tab") {
      this.inHistory = !this.inHistory;
      this.#choice = this.#painted = undefined;
      return;
    }
    if (this.inHistory) {
      if (this.ended && !this.log.length) return;
      this.history.handle(e);
      return;
    }
    if (key === "escape") this.#choice = undefined;
    const item = this.current;
    if (!item || item !== this.#painted?.item) return;
    if (this.#choice) {
      // Require a new frame between choosing and confirming. An Enter in
      // the same read as A/D must never apply to an unseen prompt.
      if (key !== "enter" || this.#painted.choice !== this.#choice) return;
      const {decision} = this.#choice;
      this.#remove(this.index, decision === "allow" ? "Allowed" : "Denied");
      return { id:item.id, decision };
    }
    if (key === "left" || key === "right") {
      this.index = (this.index + (key === "left" ? -1 : 1) + this.pending.length) % this.pending.length;
      this.offset = 0;
      this.#painted = undefined;
    } else if (key === "a" || key === "d") {
      if (key === "d" || (this.#painted.offset === this.#last && this.offset === this.#last))
        this.#choice = {decision:key === "a" ? "allow" : "deny"};
    } else {
      const step = { up:-1, down:1, page_up:-this.#page, page_down:this.#page }[key];
      if (step && this.#painted.offset === this.offset) {
        this.offset = Math.max(0, Math.min(this.#last, this.offset + step));
      }
    }
  }

  draw(ui) {
    const {width:w, height:h} = ui;
    const [paper, ink, muted, accent, line] = this.history.theme === "dark"
      ? [0x161917, 0xe3e4de, 0xa4aaa1, 0xff9a6e, 0x464a44]
      : [0xf8f7f2, 0x232824, 0x636962, 0x9b421c, 0xc5c8bf];
    const size = w + "x" + h;
    if (this.#size !== size) {
      this.#choice = undefined;
      this.#size = size;
      this.offset = 0;
    }
    this.#painted = undefined;
    ui.fill(0, 0, w, h, " ", {bg:paper});
    const print = (x, y, text, fg=ink, attrs=0) =>
      ui.text(x, y, text, {fg, bg:paper, attrs, maxWidth:w-x-1});
    if (w < 36 || h < 11) {
      if (w > 1) print(0, 0, "Resize to 36 × 11  Q quit");
      return;
    }
    const split = w >= 96;
    const x = split ? Math.floor(w * .48) : 0;
    const count = this.pending.length;
    if (split || this.inHistory) {
      // At EOF, pin the latest update only if we were following. Keep a
      // reader's selection and search intact while input finishes.
      if (this.ended && this.history.following && this.log.length)
        this.history.select(this.history.index);
      if (this.ended && !this.log.length && !this.history.editing) {
        print(2, 0, "Session", ink, 1);
        print(2, 2, "No session records", muted);
      } else {
        this.history.draw(ui, { width:x || w, height:h-1, focused:this.inHistory });
      }
      if (this.ended && this.inHistory && !this.history.editing) {
        ui.fill(0, h-2, x || w, 1, " ", {bg:paper});
        const keys = (x || w) < 70 ? "↑↓ move / find  End latest Q quit" :
          "↑↓ move   Enter fold   / find   End latest   T theme   Q quit";
        print(2, h-2, this.log.length ? keys : "Q quit");
      }
      if (!this.inHistory) ui.fill(0, h-2, x, 1, " ", {bg:paper});
      if (split) ui.fill(x-1, 0, 1, h-1, "│", {fg:line, bg:paper});
    }
    const source = this.ended ? "Input ended" : "Input open";
    print(2, h-1, this.inHistory ? "Tab  Review (" + count + ")    " + source :
      "Tab Session  Q quit  " + source, accent);
    if (!split && this.inHistory) return;
    const item = this.current;
    const col = x + 2, width = w-x-4;
    print(col, 0, item ? "Request   " + (this.index+1) + " / " + count : "Requests", accent, 1);
    if (count > 1 && !this.inHistory && !this.#choice) print(w-12, 0, "← → switch", muted);
    // Keep the decision keys still when a receipt arrives. Short terminals
    // spend the two top margins and the lower rule on the proposal itself.
    const idRow = h < 14 ? 1 : 2;
    const top = idRow + (h < 15 ? 1 : 2);
    const lowerRule = h >= 13;
    const receipt = h - (lowerRule ? 4 : 3);
    if (idRow === 2) ui.fill(x, 1, w-x, 1, "─", {fg:line, bg:paper});
    // The line above Enter always belongs to the active decision. Keep
    // the latest receipt in memory so cancelling can reveal it again.
    if (this.#choice) {
      const verb = this.#choice.decision === "allow" ? "Allow" : "Deny";
      print(col, receipt, verb + " " + item.id + "?", ink, 1);
    } else if (this.status) {
      print(this.status.length > width ? x+1 : col, receipt, this.status, muted);
    }
    if (!item) {
      print(col, 3, this.ended ? "No pending requests" : "Waiting for requests…");
      return;
    }
    print(col, idRow, item.id, ink, 1);
    this.#page = receipt-top;
    const total = ui.wrappedHeight(item.body, width, {wrap:"glyph"});
    this.#last = Math.max(0, total-this.#page);
    if (this.#last) {
      const position = (this.offset+this.#page) + "/" + total;
      if (item.id.length + position.length < width) print(w-2-position.length, idRow, position, muted);
    }
    ui.wrappedText(item.body, {x:col, y:top, width, height:this.#page, wrap:"glyph",
      offset:this.offset, fg:ink, bg:paper});
    if (this.inHistory) return;
    this.#painted = {item, choice:this.#choice, offset:this.offset};
    if (lowerRule || (!this.status && !this.#choice)) ui.fill(x, h-3, w-x, 1, "─", {fg:line, bg:paper});
    if (this.#choice) {
      print(col, h-2, this.#choice.decision === "allow" ? "Enter allow    Esc cancel" : "Enter deny    Esc cancel", accent, 1);
    } else {
      print(col, h-2, this.offset < this.#last ? "↓ read to end    D deny" :
        "A allow    D deny" + (this.#last ? "    ↑ review" : ""), ink, 1);
    }
  }
}

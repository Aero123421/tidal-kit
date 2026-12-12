// The host owns the data, terminal and image cache. This module owns the screen.
import { Focus, column, text, view } from "tidal-kit";
import { SessionView, Transcript } from "tidal-kit/session";
import { CaptureStore } from "tidal-kit/captures";

export function createReview({ deck, onNote }) {
  const log = new Transcript({ maxEntries: 512 });
  const captures = new CaptureStore(deck, { maxEntries: 512 });
  const focus = new Focus();
  let count = 0;
  const session = new SessionView(log, {
    deck, title: "Review",
    imageStatus: (_, key) => captures.status(key),
    onSubmit(body) {
      const { image, imageKey } = session.selected ?? {};
      const note = log.push({ kind: "note", agent: "You", text: body, image, imageKey });
      count++;
      onNote?.({ text: note.text, image, sha256: captures.info(imageKey)?.sha256 });
    },
  });
  return {
    log,
    async addCapture(slot, title, bytes) {
      const ref = captures.reserve(slot);
      try {
        if (!await captures.loadPNG(ref.imageKey, bytes)) throw new Error("Capture unavailable");
        log.push({ ...ref, agent: "Browser", title, text: "Z zoom    : add a note" });
      } catch (err) {
        captures.remove(ref.imageKey);
        throw err;
      }
    },
    app: {
      overlay: deck, mouse: true, interruptPaste: true,
      draw(ui) {
        const dark = session.theme === "dark";
        const theme = { fg: dark ? 0xf3efe5 : 0x272b26, bg: dark ? 0x242923 : 0xebece5 };
        ui.draw(column({theme},
          text("  Notebook    " + count + (count === 1 ? " note" : " notes"), { height: 1 }),
          view(session, { id: "session", flex: 1 }),
        ), { focus });
      },
      onEvent(e, { stop }) {
        if (focus.dispatch(e)) return;
        if (e.type === "key" && e.text === "q" && !e.alt && !e.ctrl) stop();
      },
    },
  };
}

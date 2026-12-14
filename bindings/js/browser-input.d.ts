import type { Focus } from "./index.js";

/** Bind an empty, labelled textarea to an editor in a Focus tree. The app
 * owns DOM and Tidal focus, navigation between fields, and the visible value.
 * The textarea holds preedit text only. Returns an idempotent detach function. */
export declare function bindTextInput(
  target: HTMLTextAreaElement,
  focus: Focus,
  redraw: () => void,
  options?: { /** Defaults to 65536 UTF-8 bytes, maximum 1048576. */ maxPasteBytes?: number },
): () => void;

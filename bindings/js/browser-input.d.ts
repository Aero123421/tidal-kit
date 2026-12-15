import type { Focus, TextArea } from "./index.js";
import type { LineEditor } from "./line-editor.js";

/** Bind an empty, labelled textarea to an editor in a Focus tree. The app
 * owns DOM and Tidal focus, navigation between fields, and the visible value.
 * The textarea holds preedit text only. Returns an idempotent detach function. */
export declare function bindTextInput(
  target: HTMLTextAreaElement,
  focus: Focus,
  redraw: () => void,
  options?: {
    /** Defaults to 65536 UTF-8 bytes, maximum 1048576. */
    maxPasteBytes?: number;
    /** Opt in to browser copy and cut for these specific editors only.
     * Never include a password field. Defaults to no clipboard output. */
    clipboard?: readonly (LineEditor | TextArea)[];
  },
): () => void;

/** Bind the renderer's HTML canvas to a Focus tree. The host controls DOM
 * focus, touch-action and backing size. Detach cancels a held drag.
 * Enable hover with Focus({ buttonHover: true }) to redraw caption changes
 * even on unhandled moves. Pointer leave clears the cue and preserves capture.
 * Unhandled wheel events and Ctrl/Cmd+wheel stay with the browser. A
 * TextArea keeps vertical wheel input when its content exceeds its height. */
export declare function bindCanvasPointer(
  canvas: HTMLCanvasElement,
  renderer: import("./canvas.js").CanvasRenderer,
  focus: Focus,
  redraw: () => void,
  options?: { /** Also send unpressed pointer motion. Default false. */ hover?: boolean },
): () => void;
